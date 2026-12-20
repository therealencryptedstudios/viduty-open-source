-- viDuty call kit: what a remade call's people can see and hear of you. The game reads
-- behind Brain.notice (callkit_brain.luau): where you are, your car, its lights and siren,
-- your gun, your shots, and whether the map is between you and them.
-- All natives here are live elsewhere in the mod (the probe: world.luau and traffic.luau;
-- siren and lights: display.luau; IS_PED_SHOOTING: presence.luau; the car: backup.luau).
local Brain = require("viduty/callkit_brain")
local Util = require("viduty/util")

local Sense = {}

Sense.CLOSE_M = Brain.CLOSE_M -- an officer this close is noticed with no line of sight (footsteps, a door)
Sense.AIM_M = 20.0 -- your gun counts as "on them" within this, in view, with you facing them
Sense.AIM_DOT = 0.82 -- about 35 degrees either side
Sense.SHOT_S = 10.0 -- a shot of yours is "shots nearby" for this long
local GUN = 4 -- IS_PED_ARMED flags: a gun
local PROBE = "SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE"

export type You = {
	me: string, x: number, y: number, z: number,
	car: string?, -- the car you're in
	police_car: boolean, -- it's a law enforcement vehicle
	lights: boolean, siren: boolean,
	gun: boolean, -- a gun in your hands
	fx: number, fy: number, -- the way you face
	shot_ago: number, -- seconds since your last shot
}

function Sense.new(ctx: any)
	local call, position, secs = ctx.call, ctx.position, ctx.secs
	local s = {}
	local hit, at, normal, entity = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
	local last_shot = -math.huge
	s.probes = 0

	-- Whether the map (walls, a building) leaves the line between two points clear. A probe
	-- that fails counts as clear, as in world.luau.
	function s.clear(ax: number, ay: number, az: number, bx: number, by: number, bz: number, ignore: string): boolean
		s.probes += 1
		local ok, handle = call(PROBE, "v3,v3,i32,h,i32->i32", ax, ay, az, bx, by, bz, 1, ignore, 7)
		if not ok or type(handle) ~= "number" then
			return true
		end
		buffer.writeu32(hit, 0, 0)
		local ok_r, status = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32", handle, hit, at, normal, entity, false)
		if not ok_r or status ~= 2 or buffer.readu32(hit, 0) == 0 then
			return true
		end
		-- A hit right at the far end (the ground at their feet, a kerb) still leaves it in view.
		local hx, hy = buffer.readf32(at, 0), buffer.readf32(at, 4)
		return hx == hx and hy == hy and (hx - bx) ^ 2 + (hy - by) ^ 2 < 1.5 ^ 2
	end

	-- Every tick while a call runs: a shot is only readable in the frame it's fired.
	function s.tick(me: string)
		local ok, shooting = call("PED::IS_PED_SHOOTING", "h->b", me)
		if ok and shooting == true then
			last_shot = secs()
		end
	end

	function s.you(me: string): You?
		local x, y, z = position(me)
		if x == nil or y == nil or z == nil then
			return nil
		end
		local you: You = { me = me, x = x, y = y, z = z, car = nil, police_car = false, lights = false, siren = false,
			gun = false, fx = 0, fy = 1, shot_ago = secs() - last_shot }
		local ok_in, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, true, false)
		if ok_in and riding == true then
			local ok_c, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
			if ok_c and type(car) == "string" and ctx.vise.native.handle_valid(car) then
				you.car = car
				local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
				local _, lights = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", car)
				you.lights = lights == true
				you.siren = Util.siren_heard(call, car, you.lights)
				you.police_car = law == true or you.lights or you.siren or car == ctx.patrol_car()
			end
		else
			local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", me, GUN)
			you.gun = armed == true
		end
		local ok_h, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
		if ok_h and type(h) == "number" then
			you.fx, you.fy = -math.sin(h), math.cos(h) -- (headings are radians in this game)
		end
		return you
	end

	-- What someone at (x, y, z) gets of you: the cues for Brain.notice, how far you are, and
	-- whether you're in their view. One probe at most, and none when you're out of every range.
	-- more.indoors: they're inside a building (shorter reach through the windows); then the
	-- way they face counts, unless more.glancing (they're looking round just now).
	function s.cues(you: You, ped: string, x: number, y: number, z: number,
		more: { ordered: boolean?, warned: boolean?, indoors: boolean?, glancing: boolean? }?): (any, number, boolean)
		local d = math.sqrt((you.x - x) ^ 2 + (you.y - y) ^ 2 + (you.z - z) ^ 2)
		local c: any = { ordered = more ~= nil and more.ordered == true, warned = more ~= nil and more.warned == true }
		local indoors = more ~= nil and more.indoors == true
		local behind = false
		if indoors and not (more ~= nil and more.glancing == true) then
			local ok_h, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
			if ok_h and type(h) == "number" then
				local dx, dy = you.x - x, you.y - y
				local len = math.max(math.sqrt(dx * dx + dy * dy), 0.1)
				behind = (dx * -math.sin(h) + dy * math.cos(h)) / len < -0.2
			end
		end
		c.indoors, c.behind = indoors, behind
		if you.siren then
			c.siren_m = d
		end
		if you.shot_ago <= Sense.SHOT_S then
			c.shots_m = d
		end
		local reach = if you.car == nil then math.max(Brain.reach("foot", indoors, behind), if behind then 0 else Sense.AIM_M)
			elseif you.lights then Brain.reach("lights", indoors, behind)
			elseif you.police_car then Brain.reach("car", indoors, behind) else 0
		local view = false
		if d <= Sense.CLOSE_M and you.car == nil then
			view = true
		elseif d <= reach then
			view = s.clear(x, y, z + 0.6, you.x, you.y, you.z + 0.6, ped)
		end
		if view then
			if you.car == nil then
				c.foot_m = d
				if you.gun and not behind and d <= Sense.AIM_M and d > 0.1 then
					local dot = ((x - you.x) * you.fx + (y - you.y) * you.fy) / math.max(math.sqrt((x - you.x) ^ 2 + (y - you.y) ^ 2), 0.1)
					c.aimed = dot >= Sense.AIM_DOT
				end
			elseif you.lights then
				c.lights_m = d
			elseif you.police_car then
				c.car_m = d
			end
		end
		return c, d, view
	end

	return s
end

return Sense
