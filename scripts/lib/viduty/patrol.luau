-- viDuty: the duty kit, part 2: your patrol car (require("viduty/patrol");
-- Patrol.new(ctx)). Driven by lib/viduty/agency.luau: start(agency) on duty,
-- stop(why) off duty, loaded(on, agency) once a load knows the duty state,
-- poll(me) every poll. Emits police.patrol_car {car (hex handle), road,
-- agency, model} when your car is there (also when a reload finds it again).
--
-- The car is your agency's own (lib/viduty/agencies.luau: the game's police
-- model and the preset that gives it that agency's livery and lights). Once a
-- shift, going on duty on foot, it is put on the nearest road
-- (PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING, facing the road's way; ALONG_M
-- along it when you stand on it), or a few metres to your right, facing your
-- way, when no road is within ROAD_M. It comes through VISE::_CREATE_VEHICLE:
-- the model is streamed in first (STREAMING::REQUEST_MODEL, then
-- HAS_MODEL_LOADED), the game's create queue takes the request, and the car
-- appears a few ticks later; it is found by its model near the spot among the
-- cars that weren't there before, and given the preset, keys and a running
-- engine. Read back: the game's law check and its class, in the log.
-- Your car from before is used again when it's still within REUSE_M (a new
-- shift, a reload: its handle is kept in storage and checked by model).
-- Going on duty in a vehicle gives no car; a restart on duty gives a new one.
-- Off duty: its lights and siren go off, the engine stops, it is no longer
-- yours, and the game clears it like any parked car once you're away (a
-- script can only delete what a game script made). Its handle is kept, so the
-- next shift takes it again when it's still there.
-- Natives: the streaming three are traced clean (2026-12-09-duty-kit-re.md
-- section 4.3); the road node, preset, keys, engine and lights natives are
-- traced clean and used live (this file since 2026-12-09, units.luau).

local Patrol = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
export type Ctx = { call: Call, log: (string) -> (), status: (string) -> (), vise: any, owner: string? }

local CREATE = "VISE::_CREATE_VEHICLE"
local NODE = "PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING"
local ANY_ROAD = 1 -- node type
local LOOK_M = 6.0 -- the road is looked for from this far ahead of you
local ROAD_M = 40.0 -- a road further away than this: parked beside you instead
local CLEAR_M, ALONG_M = 5.0, 8.0 -- a road node this close to you: the car goes this far along the road
local SIDE_M, AHEAD_M = 4.0, 2.0 -- no road: the car goes to your right, a little ahead
local FIND_M = 12.0 -- the new car is looked for this close to the spot
local REUSE_M = 150.0 -- your car from before, this close: yours again
local LOAD_POLLS = 20 -- polls (10 s) for the model to stream in and the queue to take it
local FIND_POLLS = 20 -- polls (10 s) for the car to appear
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT type

type Order = {
	phase: string, -- "load", then "find"
	polls: number,
	model: string,
	preset: number?,
	look: { number }?, -- mod items after the preset (Util.fit_look)
	x: number,
	y: number,
	z: number,
	heading: number, -- radians
	px: number, -- where you were
	py: number,
	lx: number, -- where the road is looked for from
	ly: number,
	lz: number,
	probed: boolean, -- the create native is there and the spot is settled
	road: boolean,
	before: { [string]: boolean }, -- cars of the model near the spot before the request
}

local Util = require("viduty/util")
local hex, unhex = Util.to_hex, Util.from_hex

-- An older caller (lib/viduty/traffic.luau ran the car until 2026-12-11)
-- gets one that does nothing: lib/viduty/agency.luau runs it now.
local function idle()
	return {
		duty = function(_now: boolean) end,
		poll = function() end,
		tick = function(_me: string) end,
	}
end

function Patrol.new(ctx: Ctx)
	if ctx.owner ~= "agency" then
		return idle()
	end
	local call, log, status, vise = ctx.call, ctx.log, ctx.status, ctx.vise
	local storage = vise.storage
	local agency: any = nil
	local manual = false
	local want = false -- a car is owed this shift
	local no_native = false -- this VISE can't create vehicles
	local order: Order? = nil
	local car: string? = nil -- your patrol car
	local fitting: Util.LookJob? = nil -- its look going on, a few items a poll
	local FIT_PER_POLL = 50
	local car_model: string? = nil
	local p = {}

	local function position(entity: string): (number?, number?, number?)
		local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
		if ok then
			return x, y, z
		end
		return nil, nil, nil
	end

	local function model_of(entity: string): string?
		local ok, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entity)
		return if ok and type(m) == "string" then m else nil
	end

	-- The cars of a model within FIND_M of a point, as a set of handles.
	local function cars_near(model: string, x: number, y: number, z: number): { [string]: boolean }
		local cars: { [string]: boolean } = {}
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return cars
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, FIND_M, set, VEHICLES) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, (if ok_n then n else 0) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if ok_item then
					local ok_v, v = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
					if ok_v and vise.native.handle_valid(v) and model_of(v) == model then
						cars[v] = true
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return cars
	end

	-- Off duty: the car is left for the game to clear.
	local function retire(c: string?, why: string)
		if c == nil or not vise.native.handle_valid(c) then
			return
		end
		call("VEHICLE::SET_VEHICLE_SIREN", "h,b->", c, false)
		call("VEHICLE::_SET_VEHICLE_SPECIAL_LIGHTS", "h,b->", c, false)
		local ok_me, me = call("PLAYER::PLAYER_PED_ID", "->h")
		local _, in_it = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", if ok_me then me else c, c)
		if in_it ~= true then
			call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", c, false, true, true)
		end
		call("VEHICLE::SET_VEHICLE_HAS_BEEN_OWNED_BY_PLAYER", "h,b->", c, false)
		log(string.format("patrol car: left (%s): lights off%s, no longer yours", why, if in_it == true then "" else ", engine off"))
	end

	local function announce(c: string, road: boolean, again: boolean)
		if car ~= c then retire(car, "replaced by the selected patrol vehicle") end
		car = c
		car_model = model_of(c)
		storage.set("car", hex(c))
		storage.set("car_model", car_model or "")
		local preset = if agency ~= nil and type(agency.car) == "table" then agency.car.preset else nil
		storage.set("car_preset", if type(preset) == "number" then preset else -1)
		-- The lightbar (a separate mod) takes it as an emergency vehicle even
		-- when the game doesn't count it as police (Key Lento's white car).
		vise.events.emit("lightbar.emergency_vehicle", { car = hex(c) })
		vise.events.emit("police.patrol_car", { car = hex(c), road = road, agency = if agency ~= nil then agency.key else nil,
			model = car_model, again = again })
	end

	-- Ends this shift's order; logs why when it gave up.
	local function finish(why: string?)
		if order ~= nil then
			call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", (order :: Order).model)
		end
		order = nil
		want = false
		if why ~= nil then
			log("patrol car: none, " .. why)
			if manual then status("Patrol car unavailable: " .. why .. ".") end
		end
		manual = false
	end

	-- Your car from before, when it's still there (same model) and near.
	local function car_from_before(me: string): string?
		local kept, kept_model = storage.get("car"), storage.get("car_model")
		if type(kept) ~= "string" or type(kept_model) ~= "string" or #kept ~= 32 then
			return nil
		end
		local c = unhex(kept)
		if not vise.native.handle_valid(c) or model_of(c) ~= kept_model then
			return nil
		end
		local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", c)
		if dead == true then
			return nil
		end
		-- Another model or preset than this agency's car now (2026-12-11: Key
		-- Lento's black Lowline became the white Montagne; a car whose preset
		-- changed keeps the old look, so it's left too): a new one.
		local function bare(m: string): string
			return string.upper((string.gsub(m, "^0[xX]", "")))
		end
		local spec = if agency ~= nil and type(agency.car) == "table" then agency.car else nil
		if spec ~= nil and type(spec.model) == "string" and (bare(kept_model) ~= bare(spec.model)
			or storage.get("car_preset") ~= (if type(spec.preset) == "number" then spec.preset else -1)) then
			log(string.format("patrol car: your car from before isn't this shift's %s %s: a new one", agency.short, spec.name))
			return nil
		end
		local x, y, z = position(me)
		local cx, cy, cz = position(c)
		if x == nil or y == nil or z == nil or cx == nil or cy == nil or cz == nil then
			return nil
		end
		local d = math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2 + (cz - z) ^ 2)
		if d > REUSE_M then
			log(string.format("patrol car: your car from before is %.0f m away: a new one", d))
			return nil
		end
		return c
	end

	-- Yours: the agency's look, the keys, the engine running.
	local function dress(c: string, preset: number?, look: { number }?)
		if preset ~= nil then
			call("VEHICLE::_APPLY_VEHICLE_PRESET_BY_HASH", "h,u32->", c, preset)
		end
		if look ~= nil then
			local job, why = Util.fit_look(call, c, look)
			fitting = job
			log("patrol car: its look: " .. (if job ~= nil then #look // 2 .. " items going on" else tostring(why)))
		end
	end

	local function make_yours(c: string, preset: number?, look: { number }?)
		dress(c, preset, look)
		call("VEHICLE::SET_VEHICLE_HAS_BEEN_OWNED_BY_PLAYER", "h,b->", c, true)
		call("VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED", "h,b->", c, false)
		call("VEHICLE::_SET_VEHICLE_NEEDS_KEYS", "h,b->", c, false)
		-- Those three alone still left hotwiring (live 2026-12-09): the engine
		-- is left running, so there's nothing to hotwire.
		call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", c, true, true, false)
	end

	local function start(me: string)
		local ok_in, inside = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, true, false, false)
		if not ok_in then
			return
		end
		local before = car_from_before(me)
		if before ~= nil then
			make_yours(before, nil)
			log("patrol car: your car from before, still near: yours again")
			status("Your patrol car is where you left it.")
			announce(before, true, true)
			manual, want = false, false
			return
		end
		if inside == true then
			finish("you went on duty in a vehicle")
			return
		end
		local x, y, z = position(me)
		local ok_f, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", me)
		if x == nil or y == nil or z == nil or not ok_f or type(fx) ~= "number" or type(fy) ~= "number" then
			return
		end
		local spec = agency.car
		-- Facing (fx, fy); your right is (fy, -fx). Heading 0 faces +y, and
		-- the forward vector is (-sin h, cos h).
		order = {
			phase = "load",
			polls = 0,
			model = spec.model,
			preset = spec.preset,
			look = spec.look,
			x = x + fy * SIDE_M + fx * AHEAD_M,
			y = y - fx * SIDE_M + fy * AHEAD_M,
			z = z + 0.5,
			heading = math.atan2(-fx, fy),
			px = x,
			py = y,
			lx = x + fx * LOOK_M,
			ly = y + fy * LOOK_M,
			lz = z,
			probed = false,
			road = false,
			before = {},
		}
		call("STREAMING::REQUEST_MODEL", "u64->", spec.model)
		log(string.format("patrol car: asked for a %s %s (%s, preset %s) at %.1f, %.1f, %.1f", agency.short, spec.name, spec.model,
			if spec.preset ~= nil then string.format("%08X", spec.preset) else "none", x, y, z))
	end

	-- Whether this VISE has the create native. Model 0 is refused before anything
	-- happens (an error from the native); a VISE without it can't resolve the name.
	local function create_present(): boolean
		local ok, err = pcall(vise.native.call, CREATE, "u64,v3,f32->i32", "0x0000000000000000", 0, 0, 0, 0)
		return ok or string.find(tostring(err), "resolve", 1, true) == nil
	end

	local function finite(v: number): boolean
		return v == v and math.abs(v) < 1e6
	end

	-- Moves the spot onto the nearest road, if there's one within ROAD_M.
	local function road(o: Order)
		local pos, dir = buffer.create(16), buffer.create(4)
		local ok, found = call(NODE, "v3,buf,buf,u32->b", o.lx, o.ly, o.lz, pos, dir, ANY_ROAD)
		local why = "the road search failed" -- (call() has logged why)
		if ok and found == true then
			local nx, ny, nz = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
			local h = buffer.readf32(dir, 0)
			local d = math.sqrt((nx - o.px) ^ 2 + (ny - o.py) ^ 2)
			if not (finite(nx) and finite(ny) and finite(nz) and finite(h)) then
				why = "the road search gave no usable spot"
			elseif d > ROAD_M then
				why = string.format("the nearest road is %.1f m away", d)
			else
				if d < CLEAR_M then
					nx, ny = nx - math.sin(h) * ALONG_M, ny + math.cos(h) * ALONG_M
					log(string.format("patrol car: on the road you're on, %.0f m along it (heading %.2f)", ALONG_M, h))
				else
					log(string.format("patrol car: on a road %.1f m away (heading %.2f)", d, h))
				end
				o.x, o.y, o.z, o.heading, o.road = nx, ny, nz + 0.5, h, true
				return
			end
		elseif ok then
			why = "the game found no road"
		end
		log("patrol car: " .. why .. ", parked beside you")
	end

	local function load_tick(o: Order)
		local ok_l, loaded = call("STREAMING::HAS_MODEL_LOADED", "u64->b", o.model)
		if not ok_l or loaded ~= true then
			if o.polls >= LOAD_POLLS then
				finish("the model did not load in time")
			end
			return
		end
		if not o.probed then
			o.probed = true
			if not create_present() then
				no_native = true
				finish("this VISE has no " .. CREATE)
				return
			end
			road(o)
		end
		o.before = cars_near(o.model, o.x, o.y, o.z)
		local ok, r = call(CREATE, "u64,v3,f32->i32", o.model, o.x, o.y, o.z, o.heading)
		if not ok then
			no_native = true
			finish("this VISE has no " .. CREATE)
		elseif r == 1 then
			log(string.format("patrol car: the game took the request after %d poll(s)", o.polls))
			o.phase, o.polls = "find", 0
		elseif r == 0 then
			if o.polls >= LOAD_POLLS then
				finish("the game's create queue stayed busy")
			end
		else
			finish(string.format("the game refused the request (%s)", tostring(r)))
		end
	end

	local function find_tick(o: Order)
		for c in cars_near(o.model, o.x, o.y, o.z) do
			if not o.before[c] then
				local cx, cy, cz = position(c)
				local d = if cx ~= nil and cy ~= nil and cz ~= nil
					then math.sqrt((cx - o.x) ^ 2 + (cy - o.y) ^ 2 + (cz - o.z) ^ 2)
					else -1
				make_yours(c, o.preset, o.look)
				local _, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", c)
				local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", c)
				local _, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", c)
				log(string.format(
					"patrol car: there after %d poll(s), %.1f m from the spot; %s %s, law enforcement %s, class %s, engine running %s",
					o.polls, d, agency.short, agency.car.name, tostring(law), tostring(class), tostring(running)
				))
				status(string.format("Your %s car is parked %s.", agency.short, if o.road then "on the road nearby" else "beside you"))
				announce(c, o.road, false)
				finish(nil)
				return
			end
		end
		if o.polls >= FIND_POLLS then
			finish("the car did not appear near the spot")
		end
	end

	-- On duty with this agency: a car is owed (once a shift).
	function p.start(a: any)
		agency = a
		if not no_native then
			want = true
		end
	end

	function p.select(a: any): (boolean, string?)
		if no_native then return false, "This VISE runtime cannot request patrol vehicles." end
		if order ~= nil or want or fitting ~= nil then return false, "A patrol vehicle is already being prepared." end
		agency, want, manual = a, true, true
		return true, nil
	end

	function p.stop(why: string)
		if order ~= nil then
			finish("you went off duty first")
		end
		want = false
		retire(car, why)
		car = nil
		fitting = nil
		manual = false
	end

	-- After a load on duty: your car is found again when it's still there
	-- (a reload); else (a restart) a new one is owed.
	function p.loaded(on: boolean, a: any)
		agency = a
		if not on then
			return
		end
		local ok_me, me = call("PLAYER::PLAYER_PED_ID", "->h")
		local before = if ok_me and vise.native.handle_valid(me) then car_from_before(me) else nil
		if before ~= nil then
			log("patrol car: still there after a reload")
			announce(before, true, true)
			return
		end
		want = not no_native
	end

	-- Every poll: moves an order on, or starts this shift's.
	function p.poll(me: string)
		local f = fitting
		if f ~= nil then
			local done = f.step(FIT_PER_POLL)
			if done ~= nil then
				fitting = nil
				log("patrol car: its look: " .. done)
			end
		end
		local o = order
		if o ~= nil then
			o.polls += 1
			if o.phase == "load" then
				load_tick(o)
			else
				find_tick(o)
			end
			return
		end
		if want and agency ~= nil then
			start(me)
		end
	end

	-- AFK runs: another patrol car, where you stand now.
	vise.events.on("afk.patrol_again", function(_p: any)
		storage.remove("car")
		want = agency ~= nil and not no_native
	end)

	function p.car(): string?
		return car
	end

	return p
end

return Patrol
