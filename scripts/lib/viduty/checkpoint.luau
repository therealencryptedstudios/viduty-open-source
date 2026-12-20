-- viDuty: DUI checkpoints (require("viduty/checkpoint"); Checkpoint.new(ctx)), run by
-- traffic.luau. On foot by a road, the radio's "DUI checkpoint here" row (backup.luau,
-- police.checkpoint {on = true}) sets one up where you stand: lit cones down the middle of
-- the lane on your side of the road and two at its kerb make a checkpoint lane, and the cars
-- coming down it are stopped at the line by you, one at a time
-- (VEHICLE::_BRING_VEHICLE_TO_HALT_MS, the hold a traffic stop uses). The ones behind queue
-- by themselves. Walk up to the held driver: it becomes an ordinary traffic stop, already
-- stopped (traffic.luau: greeting, licence, breath test, sobriety tests, search, arrest);
-- "Let them go" waves them on. When that stop is over the next car comes up to the line.
-- The row again (police.checkpoint {on = false}), off duty, or WALKED_OFF_M away: it comes
-- down (the cones go, a held car drives on).
--
-- The lane: a road node near you (PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING, as the spike
-- strip). Live 2026-12-15 it answers only within about 20 m of a node, and a straight road's
-- nodes can be 40 m or more apart, so it is asked where you stand and on two rings round you
-- (SEARCH_RINGS), and the road is the line through a node along its heading: the node nearest
-- you whose line passes within ROAD_NEAR_M of you. Your side of that line is the lane checked; with traffic on the right, the cars in it
-- drive the way whose right is your side. Headings are radians: forward (-sin h, cos h),
-- right (cos h, sin h). The node is taken as the road's middle, the lane LANE_M to its side.
-- The cones: the game's own (prop_am_roadcone_light_01a, else prop_am_roadcone_01a; names from
-- the NotHGM gta6-hash-database), VISE::_CREATE_OBJECT static props found by
-- OBJECT::GET_CLOSEST_OBJECT_OF_TYPE, collision off and deleted with OBJECT::DELETE_OBJECT,
-- all as spikes.luau does live.
--
-- c.start(me) -> (ok, why)  set one up where you stand
-- c.stop(why)               take it down
-- c.active()                one is up
-- c.poll(me, busy)          every traffic poll: the cones, the next car, the hold; returns a
--                           car and driver when you walk up to the held driver (traffic begins
--                           the stop) - busy: a stop is on, nothing new is held
-- c.handed(car)             traffic began the stop for that car: not held again
-- Out: police.checkpoint_state {on}, police.map.set / police.map.clear {owner = "checkpoint"}.

local Checkpoint = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

local MODELS = { "prop_am_roadcone_light_01a", "prop_am_roadcone_01a" }
local NODE = "PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING"
local ROAD_NEAR_M = 12 -- the road's middle line this close to you, else no checkpoint
local SEARCH_RINGS = { 15, 30 } -- the node lookup asked on these rings round you (8 points each)
local NODE_ALONG_M = 60 -- a node further along the road than this isn't used (bends)
local LANE_M = 2.0 -- the lane's middle this far from the road's middle
local LINE_BACK_M = 3.0 -- the stop line this far before where you stood (the way the cars come)
local CONE_STEP_M = 4.0
local CONES_MIDDLE = 6 -- down the middle of the road, from the line back
local MIDDLE_SIDE_M = 0.3 -- their place across the road (from the road's middle, your side)
local KERB_SIDE_M = 4.1 -- the two at the kerb
local LIFT = 0.0
local FIND_RADIUS = 0.6
local FIND_POLLS = 12 -- cones not found by then are asked for again (once)
local WATCH_M = 45 -- cars this far from the line are looked at
local COMING_M = 40 -- a car this far before the line, in the lane, coming: held
local LANE_LO, LANE_HI = 0.3, 4.3 -- the lane, across (from the road's middle, your side)
local ALIGN = 0.7 -- the car points this close to the lane's way (cosine)
local HOLD_MS = 60000
local HOLD_AGAIN_POLLS = 40 -- the hold asked again this often
local PASSED_M = 6 -- a held car this far past the line got away: not held any more
local WALK_UP_M = 3.6 -- you this close to the held driver, on foot: the stop begins
local WALKED_OFF_M = 150
local DONE_S = 120 -- a car that had its stop isn't held again for this long
local POLL_S = 0.5
local MAP_ID = "checkpoint"

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Checkpoint.new(ctx: {
	call: Call,
	log: (string) -> (),
	vise: any,
	line: (string) -> (),
	position: (string) -> (number?, number?, number?),
	seated: (string) -> boolean,
	cars_near: (number, number, number, number) -> { string },
	driver_of: (string, string) -> string?,
	emit: (string, any) -> (),
})
	local call, log, vise, line, position = ctx.call, ctx.log, ctx.vise, ctx.line, ctx.position
	local c = {}

	local up = false
	local model: string? = nil
	local model_name = ""
	-- The lane: the stop line's middle (sx, sy, sz), the lane's way (fx, fy) and its right (rx, ry),
	-- and the road's middle at the line (mx, my).
	local sx, sy, sz, fx, fy, rx, ry, mx, my = 0, 0, 0, 0, 1, 1, 0, 0, 0
	local spots: { { number } } = {} -- each cone's x, y, z
	local cones: { [number]: string } = {}
	local asked: { [number]: boolean } = {}
	local find_polls = 0
	local retried = false
	local all_out = false -- logged once every cone is found
	local held: string? = nil
	local held_driver: string? = nil
	local held_polls = 0
	local done: { [string]: number } = {} -- car -> seconds since its stop began
	local cars_held = 0

	local function pick_model(): boolean
		if model ~= nil then
			return true
		end
		for _, name in MODELS do
			local m = vise.mm3_64(name)
			local ok, known = call("STREAMING::IS_MODEL_VALID", "u64->b", m)
			if ok and known == true then
				model, model_name = m, name
				log("checkpoint: the cone model is " .. name)
				return true
			end
			log("checkpoint: the game doesn't know the model " .. name)
		end
		return false
	end

	local function ask_cones()
		local m = model
		if m == nil then
			return
		end
		local taken = 0
		for i, p in spots do
			if cones[i] == nil and not asked[i] then
				local ok, q = call("VISE::_CREATE_OBJECT", "u64,v3,b->i32", m, p[1], p[2], p[3] + LIFT, false)
				if ok and q == 1 then
					asked[i] = true
					taken += 1
				end
			end
		end
		log(string.format("checkpoint: %d cone(s) asked for", taken))
	end

	local function find(i: number): string?
		local p, m = spots[i], model
		if p == nil or m == nil then
			return nil
		end
		for _, mission in { true, false } do
			local ok, h = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", p[1], p[2], p[3] + LIFT, FIND_RADIUS, m, 0, mission)
			local mine = false
			for _, o in cones do
				mine = mine or o == h
			end
			if ok and type(h) == "string" and not mine and vise.native.handle_valid(h) then
				local got, mm = call("ENTITY::GET_ENTITY_MODEL", "h->u64", h)
				if got and type(mm) == "string" and string.upper(mm) == string.upper(m) then
					return h
				end
			end
		end
		return nil
	end

	local function remove_cones()
		for _, h in cones do
			if vise.native.handle_valid(h) then
				call("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(h))
			end
		end
		cones, asked = {}, {}
	end

	local function release(why: string)
		local car = held
		if car ~= nil then
			if vise.native.handle_valid(car) then
				call("VEHICLE::STOP_BRINGING_VEHICLE_TO_HALT", "h->", car)
			end
			log("checkpoint: a held car let go (" .. why .. ")")
		end
		held, held_driver, held_polls = nil, nil, 0
	end

	function c.active(): boolean
		return up
	end

	function c.start(me: string): (boolean, string?)
		if up then
			return false, "A checkpoint is already up."
		end
		if ctx.seated(me) then
			return false, "Get out of the car to set up a checkpoint."
		end
		local px, py, pz = position(me)
		if px == nil or py == nil or pz == nil then
			return false, "Can't set up a checkpoint here."
		end
		local points: { { number } } = { { px, py } }
		for _, r in SEARCH_RINGS do
			for k = 0, 7 do
				local a = k * math.pi / 4
				table.insert(points, { px + math.cos(a) * r, py + math.sin(a) * r })
			end
		end
		local nx: number?, ny, nz, h, best_d = nil, 0, 0, 0, math.huge
		local any = false
		local seen: { string } = {} -- each node found, for the log
		for _, q in points do
			local pos, dir = buffer.create(16), buffer.create(4)
			local ok, found = call(NODE, "v3,buf,buf,u32->b", q[1], q[2], pz, pos, dir, 1)
			if ok and found == true then
				any = true
				local x, y, z = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
				local hh = buffer.readf32(dir, 0)
				if finite(x) and finite(y) and finite(z) and finite(hh) then
					local lat = (px - x) * math.cos(hh) + (py - y) * math.sin(hh)
					local along = (px - x) * -math.sin(hh) + (py - y) * math.cos(hh)
					local d = math.sqrt((px - x) ^ 2 + (py - y) ^ 2)
					if #seen < 6 then
						table.insert(seen, string.format("(%.0f,%.0f,%.0f h %.2f: across %.1f along %.1f)", x, y, z, hh, lat, along))
					end
					if math.abs(z - pz) > 6 then
						d = math.huge -- another level (a bridge)
					end
					if math.abs(lat) <= ROAD_NEAR_M and math.abs(along) <= NODE_ALONG_M and d < best_d then
						nx, ny, nz, h, best_d = x, y, z, hh, d
					end
				end
			end
		end
		if nx == nil then
			log(string.format("checkpoint: no road line within %d m of %.1f, %.1f, %.1f; nodes: %s", ROAD_NEAR_M, px, py, pz,
				if any then table.concat(seen, " ") else "none"))
			return false, if any then "Stand by the road to set up a checkpoint." else "No road here for a checkpoint."
		end
		-- Your side of the road's middle is the lane: its cars drive the way whose right is your side.
		local lat = (px - (nx :: number)) * math.cos(h) + (py - ny) * math.sin(h)
		if lat < 0 then
			h += math.pi
		end
		fx, fy, rx, ry = -math.sin(h), math.cos(h), math.cos(h), math.sin(h)
		local along = (px - (nx :: number)) * fx + (py - ny) * fy - LINE_BACK_M
		mx, my = (nx :: number) + fx * along, ny + fy * along
		sx, sy, sz = mx + rx * LANE_M, my + ry * LANE_M, nz
		spots = {}
		for k = 0, CONES_MIDDLE - 1 do
			local b = k * CONE_STEP_M
			table.insert(spots, { mx + rx * MIDDLE_SIDE_M - fx * b, my + ry * MIDDLE_SIDE_M - fy * b, nz })
		end
		for k = 0, 1 do
			local b = k * CONE_STEP_M
			table.insert(spots, { mx + rx * KERB_SIDE_M - fx * b, my + ry * KERB_SIDE_M - fy * b, nz })
		end
		up, cones, asked, find_polls, retried, done, cars_held, all_out = true, {}, {}, 0, false, {}, 0, false
		held, held_driver, held_polls = nil, nil, 0
		if pick_model() then
			ask_cones()
		end
		ctx.emit("police.map.set", { id = MAP_ID, kind = "point", x = sx, y = sy, z = sz, name = "DUI checkpoint", owner = MAP_ID })
		ctx.emit("police.checkpoint_state", { on = true })
		log(string.format("checkpoint: up at %.1f, %.1f, %.1f, the lane's way %.2f rad", sx, sy, sz, h))
		line("Checkpoint up. Cars in this lane stop at the cones: walk up to each driver.")
		return true, nil
	end

	function c.stop(why: string)
		if not up then
			return
		end
		up = false
		release(why)
		remove_cones()
		ctx.emit("police.map.clear", { owner = MAP_ID })
		ctx.emit("police.checkpoint_state", { on = false })
		log(string.format("checkpoint: down (%s); %d car(s) stopped there", why, cars_held))
	end

	function c.handed(car: string)
		if car == held then
			held, held_driver, held_polls = nil, nil, 0 -- traffic's stop holds it now
		end
		done[car] = 0
		cars_held += 1
	end

	-- Where a car is from the stop line: along the lane (below 0: before it) and across the road
	-- from its middle (your side positive).
	local function place_of(e: string): (number?, number?)
		local x, y = position(e)
		if x == nil or y == nil then
			return nil, nil
		end
		return (x - sx) * fx + (y - sy) * fy, (x - mx) * rx + (y - my) * ry
	end

	local function coming(car: string): boolean
		local ok, cfx, cfy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", car)
		return ok and finite(cfx) and finite(cfy) and cfx * fx + cfy * fy >= ALIGN
	end

	function c.poll(me: string, busy: boolean): (string?, string?)
		if not up then
			return nil, nil
		end
		local px, py = position(me)
		if px ~= nil and py ~= nil and math.sqrt((px - sx) ^ 2 + (py - sy) ^ 2) > WALKED_OFF_M then
			c.stop("you left it")
			line("Checkpoint down: you left it.")
			return nil, nil
		end
		for car, t in done do
			done[car] = t + POLL_S
			if t > DONE_S then
				done[car] = nil
			end
		end
		-- The cones: found and laid flat on the road, collision off (spikes.luau's way).
		if model ~= nil and #spots > 0 then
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
			if missing == 0 and not all_out then
				all_out = true
				log(string.format("checkpoint: all %d cones out after %d poll(s)", #spots, find_polls))
			end
			if missing > 0 then
				find_polls += 1
				if find_polls >= FIND_POLLS and not retried then
					retried = true
					asked = {}
					for i, h in cones do
						asked[i] = h ~= nil
					end
					ask_cones()
				end
			end
		end
		-- The held car: still there, not past the line; you walking up to it begins the stop.
		local car = held
		if car ~= nil then
			local driver = held_driver
			local along = place_of(car)
			if not vise.native.handle_valid(car) or driver == nil or not vise.native.handle_valid(driver)
				or along == nil or along > PASSED_M then
				release("gone or past the line")
				return nil, nil
			end
			held_polls += 1
			if held_polls % HOLD_AGAIN_POLLS == 0 then
				call("VEHICLE::_BRING_VEHICLE_TO_HALT_MS", "h,f32,i32,b,b->", car, math.max(1.0, -along), HOLD_MS, false, false)
			end
			if px ~= nil and py ~= nil and not ctx.seated(me) then
				local dx, dy = position(driver)
				if dx ~= nil and dy ~= nil and math.sqrt((px - dx) ^ 2 + (py - dy) ^ 2) <= WALK_UP_M then
					return car, driver
				end
			end
			return nil, nil
		end
		if busy then
			return nil, nil
		end
		-- The next car: the one nearest the line, in the lane, coming.
		local best: string?, best_driver: string?, best_along = nil, nil, -math.huge
		for _, e in ctx.cars_near(sx, sy, sz, WATCH_M) do
			if done[e] == nil then
				local along, lat = place_of(e)
				if along ~= nil and lat ~= nil and along < 1.0 and along > -COMING_M and lat >= LANE_LO and lat <= LANE_HI
					and along > best_along and coming(e) then
					local driver = ctx.driver_of(e, me)
					if driver ~= nil then
						best, best_driver, best_along = e, driver, along
					end
				end
			end
		end
		if best ~= nil then
			held, held_driver, held_polls = best, best_driver, 0
			call("VEHICLE::_BRING_VEHICLE_TO_HALT_MS", "h,f32,i32,b,b->", best, math.max(1.0, -best_along), HOLD_MS, false, false)
			log(string.format("checkpoint: a car held %.0f m before the line", -best_along))
			line("A car is stopping at the checkpoint. Walk up to the driver.")
		end
		return nil, nil
	end

	return c
end

return Checkpoint
