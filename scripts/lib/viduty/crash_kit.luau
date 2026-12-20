-- viDuty: the crash scene kit (require("viduty/crash_kit"); CrashKit.new(ctx)), for scene.luau's
-- crash calls (devboard mxp6gfwybu4, 2026-12-16). At the wreck a prompt lays lit cones from the
-- boot: a taper from the kerb behind the wreck out round its far side, so traffic coming up
-- keeps to the open lane; the traffic itself is held back by backup.luau's scene traffic
-- (police.scene_traffic {car, on}). The cones go when the tow takes the car or the call ends.
-- Cones: the checkpoint's (prop_am_roadcone_light_01a, else prop_am_roadcone_01a), made with
-- VISE::_CREATE_OBJECT, found with OBJECT::GET_CLOSEST_OBJECT_OF_TYPE, collision off, deleted
-- with OBJECT::DELETE_OBJECT, all as checkpoint.luau does live. Each cone's height is the ground
-- under it (MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD, as location_approach.luau), else the
-- wreck's own ground.
--
-- k.lay(car) -> (n, why)   lay the cones behind that car (n asked for)
-- k.poll()				 every scene poll: finds the cones as they come
-- k.clear(why)			 take them up
-- k.active()			   cones are out (or asked for)

local MODELS = { "prop_am_roadcone_light_01a", "prop_am_roadcone_01a" }
local BACK_M = { 4.5, 8.5, 12.5, 16.5, 20.5, 24.5 } -- each cone this far behind the wreck's middle
local SIDE_NEAR = -1.6 -- the nearest cone this far to the wreck's left (traffic passes on its left)
local SIDE_FAR = 1.4 -- the furthest back this far to its right (the kerb side)
local FIND_RADIUS = 0.8
local FIND_POLLS = 12

local CrashKit = {}

function CrashKit.new(ctx: any)
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local k = {}
	local model: string? = nil
	local spots: { { number } } = {}
	local cones: { [number]: string } = {}
	local polls = 0
	local car: string? = nil

	local function pick_model(): boolean
		if model ~= nil then return true end
		for _, name in MODELS do
			local m = vise.mm3_64(name)
			local ok, known = call("STREAMING::IS_MODEL_VALID", "u64->b", m)
			if ok and known == true then
				model = m
				return true
			end
		end
		return false
	end

	local function ground(x: number, y: number, z: number): number?
		local height, normal = buffer.create(4), buffer.create(12)
		local ok, found = call("MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD", "v3,buf,buf->b", x, y, z + 2.5, height, normal)
		if ok and found == true then
			local gz = buffer.readf32(height, 0)
			if gz == gz and math.abs(gz - z) <= 3 then return gz end
		end
		return nil
	end

	local function ask(): number
		local m = model
		if m == nil then return 0 end
		local n = 0
		for _, p in spots do
			local ok, q = call("VISE::_CREATE_OBJECT", "u64,v3,b->i32", m, p[1], p[2], p[3], false)
			if ok and q == 1 then n += 1 end
		end
		return n
	end

	local function find(i: number): string?
		local p, m = spots[i], model
		if p == nil or m == nil then return nil end
		for _, mission in { true, false } do
			local ok, h = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", p[1], p[2], p[3], FIND_RADIUS, m, 0, mission)
			local mine = false
			for _, o in cones do mine = mine or o == h end
			if ok and type(h) == "string" and not mine and vise.native.handle_valid(h) then
				return h
			end
		end
		return nil
	end

	function k.active(): boolean
		return #spots > 0
	end

	function k.lay(c: string): (number, string?)
		if #spots > 0 then return 0, "the cones are out already" end
		if not pick_model() then return 0, "the game has no cone model" end
		local cx, cy, cz = ctx.position(c)
		local ok_h, hd = call("ENTITY::GET_ENTITY_HEADING", "h->f32", c)
		if cx == nil or not ok_h or type(hd) ~= "number" then return 0, "can't read the car" end
		local base = ground(cx, cy, cz) or (cz - 0.6)
		local h = math.rad(hd)
		local fx, fy = -math.sin(h), math.cos(h)
		local rx, ry = math.cos(h), math.sin(h)
		-- Which side the road's middle is (the nearest road node, as checkpoint.luau finds it):
		-- the taper opens toward it. Live 2026-12-16 a car parked against a median got its cones
		-- on the grass. No node near: the wreck is taken to be at the right kerb.
		local mirror = 1
		local npos, ndir = buffer.create(16), buffer.create(4)
		local ok_n, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b", cx, cy, cz, npos, ndir, 1)
		if ok_n and found == true then
			local nx, ny, nz = buffer.readf32(npos, 0), buffer.readf32(npos, 4), buffer.readf32(npos, 8)
			if nx == nx and math.abs(nz - cz) < 6 and math.sqrt((nx - cx) ^ 2 + (ny - cy) ^ 2) < 25 then
				local lat = (cx - nx) * rx + (cy - ny) * ry -- the car's offset from the road node, to its right
				if lat < -0.5 then mirror = -1 end
				log(string.format("crash kit: the wreck is %.1f m %s of the road node", math.abs(lat), if lat < 0 then "left" else "right"))
			end
		end
		for i, b in BACK_M do
			local t = (i - 1) / (#BACK_M - 1)
			local side = (SIDE_NEAR + (SIDE_FAR - SIDE_NEAR) * t) * mirror
			local x, y = cx - fx * b + rx * side, cy - fy * b + ry * side
			table.insert(spots, { x, y, ground(x, y, base) or base })
		end
		car, polls, cones = c, 0, {}
		local n = ask()
		log(string.format("crash kit: %d cone(s) asked for behind the wreck (heading %.0f)", n, hd))
		return n, nil
	end

	function k.poll()
		if #spots == 0 then return end
		local missing = 0
		for i = 1, #spots do
			if cones[i] == nil then
				local h = find(i)
				if h ~= nil then
					cones[i] = h
					call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", h, false, false, false)
				else
					missing += 1
				end
			end
		end
		polls += 1
		if missing > 0 and polls == FIND_POLLS then
			log(string.format("crash kit: %d cone(s) not found after %d polls: asked again", missing, polls))
			ask()
		elseif missing == 0 and polls < 1000 then
			log(string.format("crash kit: all %d cones out after %d poll(s)", #spots, polls))
			polls = 1000
		end
	end

	function k.clear(why: string)
		if #spots == 0 then return end
		local n = 0
		for _, h in cones do
			if vise.native.handle_valid(h) then
				call("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(h))
				n += 1
			end
		end
		spots, cones, car = {}, {}, nil
		log(string.format("crash kit: %d cone(s) taken up (%s)", n, why))
	end

	return k
end

return CrashKit
