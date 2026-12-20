-- viDuty: traffic held back at the car a chase stopped (require("viduty/scene_traffic");
-- SceneTraffic.new(ctx)), run by backup.luau. Live 2026-12-15 (user): "when i stop a car in
-- pursuit the traffic builds up and starts ramming us. they should be held back and pull to
-- the side a bit to let any emergency traffic/tow trucks etc through".
--
-- Every SCAN_EVERY polls, the cars within WATCH_M of the scene whose way ahead runs into it
-- (one of the scene's standing cars - the stopped car, the units', yours - at most ALONG_MAX_M
-- ahead of them and within LANE_M of the line ahead) are halted HOLD_BACK_M short of the first
-- (VEHICLE::_BRING_VEHICLE_TO_HALT_MS with no end: the hold a traffic stop and the DUI
-- checkpoint use live; the ones behind them queue by themselves). Once still, a held car eases
-- ASIDE_M to its right, the kerb side (traffic on the right): TASK_VEHICLE_DRIVE_TO_COORD at a
-- crawl, straight at the spot (traffic.luau's drive), then halted there again, so the lane
-- beside it stays open for the units, the ambulance and the tow truck. Never held: police,
-- ambulances and fire (the game's class 18, or its law-enforcement flag), script cars (mission
-- entities: the units', a call's), cars ctx.skip names, yours, a cop at the wheel.
-- When the scene is over (st.clear) or a car has been held HOLD_MAX polls, the halt ends and
-- the driver drives on (TASK_VEHICLE_DRIVE_WANDER, as a traffic stop's let-go). Every native
-- here is one viDuty already calls live (traffic.luau, checkpoint.luau).
--
-- ctx: call, log, vise, position(entity) -> (x, y, z), skip(car) -> boolean, aside (boolean:
-- ease held cars to the kerb).
-- st.poll(me, blockers)  every backup poll while the scene is on; blockers[1] is the stopped
--                        car (the scene's middle), then the units' cars and yours
-- st.clear(why)          the scene is over: every held car drives on
-- st.count()             how many cars are held

local SceneTraffic = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT: the vehicle type (as traffic.luau)
local EMERGENCY_CLASS = 18 -- the game's police / emergency vehicle class (traffic.luau's POLICE_CLASS)
local WATCH_M = 70.0 -- cars this near the scene are looked at
local ALONG_MAX_M = 65.0 -- a standing car this far ahead of them at most
local LANE_M = 3.2 -- and this near the line ahead of them: their lane runs into the scene
local HOLD_BACK_M = 14.0 -- they stop this far short of it
local COMING_V = 1.0 -- held only when moving this fast, or already this near (stuck at it):
local STUCK_M = 30.0
local SCAN_EVERY = 2 -- polls between scans (1 s)
local HOLD_AGAIN = 20 -- polls (10 s): the halt given again
local HALT_MS = -1 -- no end, until STOP_BRINGING_VEHICLE_TO_HALT (traffic.luau's hold)
local ASIDE_M = 2.4 -- a held car eases this far to its right
local ASIDE_AHEAD_M = 5.0 -- and this far on
local ASIDE_V = 2.0 -- m/s
local ASIDE_AFTER = 4 -- polls still before it eases over
local ASIDE_POLLS = 12 -- 6 s for it; then held where it is
local ASIDE_SAFE_M = 8.0 -- easing over, never nearer the scene than this
local ASIDE_LANE_M = 4.5 -- (the lane checked for that, a little wider)
local REACHED_M = 1.5
local STILL_V = 0.4
local HOLD_MAX = 600 -- polls (5 min): let go
local MAX_HELD = 14
local WANDER_V, WANDER_FLAGS = 12.0, 0x104083 -- the game's normal careful driving (traffic.luau)
local FOLLOW_FLAGS = 0x36 -- traffic.luau's drive_to flags
local STRAIGHT_M = 30.0 -- straight at the spot, not along the road's nodes

type Held = {
	driver: string,
	polls: number,
	again: number,
	step: string, -- hold, aside
	eased: boolean,
	aside: number,
	tx: number, ty: number,
}

function SceneTraffic.new(ctx: any)
	local call: Call = ctx.call
	local log: (string) -> () = ctx.log
	local vise = ctx.vise
	local position = ctx.position
	local st = {}
	local held: { [string]: Held } = {}
	local count = 0
	local polls = 0

	local function valid(h: string?): boolean
		return h ~= nil and vise.native.handle_valid(h)
	end

	local function finite(v: any): boolean
		return type(v) == "number" and v == v and v > -1e9 and v < 1e9
	end

	local function cars_near(x: number, y: number, z: number, r: number): { string }
		local list: { string } = {}
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return list
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, r, set, VEHICLES) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, (if ok_n then n else 0) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if ok_item then
					local ok_car, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
					if ok_car and valid(car) then
						table.insert(list, car)
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return list
	end

	-- The person at the wheel of an ordinary road car (not police, an ambulance, a script's
	-- car, a cop or you), or nil.
	local function ambient_driver(car: string, me: string): string?
		local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
		if not ok_d or not valid(driver) or driver == me then
			return nil
		end
		local _, mission = call("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", car)
		if mission == true then
			return nil
		end
		local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
		if law == true then
			return nil
		end
		local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
		if ok_c and class == EMERGENCY_CLASS then
			return nil
		end
		local _, cop = call("PED::_IS_PED_A_COP", "h->b", driver)
		if cop == true then
			return nil
		end
		return driver
	end

	-- How far ahead of the car the first of the scene's standing cars is, within lane_m of
	-- the line ahead of it, or nil (its way doesn't run into the scene).
	local function blocked_at(car: string, blockers: { string }, lane_m: number): number?
		local x, y = position(car)
		local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", car)
		if x == nil or y == nil or not ok or not finite(fx) or not finite(fy) then
			return nil
		end
		local rx, ry = fy, -fx -- its right
		local best: number? = nil
		for _, b in blockers do
			if b ~= car and valid(b) then
				local bx, by = position(b)
				if bx ~= nil and by ~= nil then
					local along = (bx - x) * fx + (by - y) * fy
					local lat = (bx - x) * rx + (by - y) * ry
					if along > 0 and along <= ALONG_MAX_M and math.abs(lat) <= lane_m and (best == nil or along < best) then
						best = along
					end
				end
			end
		end
		return best
	end

	local function speed(car: string): number
		local ok, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		return if ok and finite(v) then v else 0
	end

	local function halt(car: string, stop_m: number)
		call("VEHICLE::_BRING_VEHICLE_TO_HALT_MS", "h,f32,i32,b,b->", car, math.max(1.0, stop_m), HALT_MS, false, false)
	end

	local function let_go(car: string, h: Held, why: string)
		held[car] = nil
		count -= 1
		if not valid(car) then
			return
		end
		call("VEHICLE::STOP_BRINGING_VEHICLE_TO_HALT", "h->", car)
		if valid(h.driver) then
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", h.driver, car, WANDER_V, WANDER_FLAGS, false)
		end
		log(string.format("scene traffic: a car let go (%s; held %.0f s)", why, h.polls * 0.5))
	end

	function st.count(): number
		return count
	end

	function st.clear(why: string)
		if count == 0 then
			return
		end
		local n = count
		for car, h in held do
			let_go(car, h, why)
		end
		log(string.format("scene traffic: %d car(s) drive on: %s", n, why))
	end

	function st.poll(me: string, blockers: { string })
		polls += 1
		local scene = blockers[1]
		if scene == nil or not valid(scene) then
			return
		end
		-- The ones held: kept held, eased over once still.
		for car, h in held do
			if not valid(car) or not valid(h.driver) then
				held[car] = nil
				count -= 1
				continue
			end
			h.polls += 1
			if h.polls > HOLD_MAX then
				let_go(car, h, "held 5 minutes")
				continue
			end
			if h.step == "aside" then
				h.aside += 1
				local x, y = position(car)
				local near = blocked_at(car, blockers, ASIDE_LANE_M)
				local reached = x ~= nil and y ~= nil and math.sqrt((x - h.tx) ^ 2 + (y - h.ty) ^ 2) <= REACHED_M
				if reached or h.aside >= ASIDE_POLLS or (near ~= nil and near < ASIDE_SAFE_M) then
					halt(car, 1.0)
					h.step, h.again = "hold", 0
					log(string.format("scene traffic: a car eased over (%s after %.1f s)",
						if reached then "at the spot" elseif near ~= nil and near < ASIDE_SAFE_M then "too near the scene" else "time up",
						h.aside * 0.5))
				end
			else
				h.again += 1
				if h.again >= HOLD_AGAIN then
					halt(car, 1.0)
					h.again = 0
				end
				if ctx.aside ~= false and not h.eased and h.polls >= ASIDE_AFTER and speed(car) < STILL_V then
					h.eased = true
					local x, y, z = position(car)
					local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", car)
					local near = blocked_at(car, blockers, ASIDE_LANE_M)
					if x ~= nil and y ~= nil and z ~= nil and ok and finite(fx) and finite(fy)
						and (near == nil or near - ASIDE_AHEAD_M >= ASIDE_SAFE_M) then
						h.tx, h.ty = x + fx * ASIDE_AHEAD_M + fy * ASIDE_M, y + fy * ASIDE_AHEAD_M - fx * ASIDE_M
						call("VEHICLE::STOP_BRINGING_VEHICLE_TO_HALT", "h->", car)
						call("TASK::TASK_VEHICLE_DRIVE_TO_COORD", "h,h,v3,f32,i32,u32,i32,f32,f32->", h.driver, car, h.tx, h.ty, z,
							ASIDE_V, 0, 0, FOLLOW_FLAGS, 1.0, STRAIGHT_M)
						h.step, h.aside = "aside", 0
						log(string.format("scene traffic: a car eases to the kerb (%.1f m to its spot; forward %.2f %.2f)",
							math.sqrt((h.tx - x) ^ 2 + (h.ty - y) ^ 2), fx, fy))
					end
				end
			end
		end
		if polls % SCAN_EVERY ~= 0 or count >= MAX_HELD then
			return
		end
		local sx, sy, sz = position(scene)
		if sx == nil or sy == nil or sz == nil then
			return
		end
		local standing: { [string]: boolean } = {}
		for _, b in blockers do
			standing[b] = true
		end
		for _, car in cars_near(sx, sy, sz, WATCH_M) do
			if held[car] == nil and not standing[car] and count < MAX_HELD and not ctx.skip(car) then
				local along = blocked_at(car, blockers, LANE_M)
				if along ~= nil and (speed(car) >= COMING_V or along <= STUCK_M) then
					local driver = ambient_driver(car, me)
					if driver ~= nil then
						held[car] = { driver = driver, polls = 0, again = 0, step = "hold", eased = false, aside = 0, tx = 0, ty = 0 }
						count += 1
						halt(car, along - HOLD_BACK_M)
						log(string.format("scene traffic: a car held %.0f m short of the scene (%d held)", math.max(0, along - HOLD_BACK_M), count))
					end
				end
			end
		end
	end

	return st
end

return SceneTraffic
