-- viDuty: spike strips (require("viduty/spikes"); Spikes.new(ctx)), run by
-- backup.luau. In a car chase the radio's "Spike strip" row sends a unit
-- ahead of the runner: the strip goes across their road some seconds ahead
-- of them (AHEAD_S at their speed), the unit's car parks past it at the side
-- with its lights on and the officer gets out. A runner whose middle crosses
-- the strip close enough to its middle loses its front tyres, then its rear
-- ones as the back wheels roll over. A runner that goes round it, turns off
-- or never comes is a miss. Either way the officer pulls the strip a moment
-- later (so your car and the other units don't run over it) and the unit
-- clears.
--
-- The strip is the game's own model (names from the NotHGM
-- gta6-hash-database: prop_am_ld_stinger_01a, prop_am_ld_spike_strip_01a;
-- which one the game's police lay isn't known yet), asked for with
-- VISE::_CREATE_OBJECT as a static prop (it stays exactly where it's put,
-- as the NEST camera does), found with OBJECT::GET_CLOSEST_OBJECT_OF_TYPE,
-- turned across the road with ENTITY::SET_ENTITY_HEADING and deleted with
-- OBJECT::DELETE_OBJECT (both live in nest_wear). Each piece's collision is
-- off (ENTITY::SET_ENTITY_COLLISION "h,b,b,b->" false, false, false, as
-- nest_wear does live): with it on, a car flung the pieces and the game's own
-- strip burst every car that drove over it, your units too (live 2026-12-14).
-- Only the runner's tyres go, burst by the crossing check below. The tyres:
-- VEHICLE::SET_VEHICLE_TYRE_BURST "h,i32,b,f32->" (live in scene.luau).
-- Its handler and impl, decompiled 2026-12-14: no script-thread reads; the
-- wheel number goes through the game's table at .rdata 0x66CEA50 (0 left
-- front, 1 right front, 2/3 middle, 4 left rear, 5 right rear) and a wheel
-- the car doesn't have is skipped. The impl only damages the tyre by the f32;
-- the bool ("on the rim") adds the burst itself. With it false nothing showed
-- live (the bursts seen before came from the game's own strip), so it's true.
--
-- s.plan(runner)  where a strip would go: { x, y, z, h, fx, fy, d } or nil + why
-- s.lay(plan, sign, runner)  asks for the strip there (the unit's sign for the lines)
--
-- The game's strip model is one short piece (about 1 m, lying along its own
-- y axis: seen live 2026-12-14), so the strip is PIECES of them end to end
-- across the road, each turned TURN from the road's heading.
-- s.tick()        every tick: the crossing check while it's down
-- s.poll()        every backup poll (half a second): finding it, a miss, pulling it
-- s.state()       "none", "asking", "down", "hit", "missed", "pulled", "failed"
-- s.clear(why)    the chase ended, off duty: pulled now
-- s.officer(ped, car)  the unit is there: its officer kneels to lay the strip
--                 and steps back by the car; after a hit or a miss walks over and
--                 kneels again, and the strip goes as their hand reaches the road.
--                 The kneel is the game's clip for picking a bag up off the ground
--                 (gameplay@interaction_prop@pickup@med_duffle@default@stand@rh@ground,
--                 "base", 2.6 s: name from the florinida research library), played
--                 with clips.luau as arrest does. No officer (not there yet): the
--                 strip is pulled PULL_S after a hit or a miss, as before.
-- Out: police.map.set / police.map.clear {owner = "spikes"} (the strip's mark).

local Settings: any = require("viduty/settings")
local Clips = require("viduty/clips")

local Spikes = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

export type Plan = { x: number, y: number, z: number, h: number, fx: number, fy: number, d: number }

local MODELS = { "prop_am_ld_stinger_01a", "prop_am_ld_spike_strip_01a" }
local AHEAD_S = 7 -- the strip goes this many seconds ahead of the runner, at their speed
local AHEAD_MIN_M, AHEAD_MAX_M = 170, 360
local ROAD_ALIGN = 0.7 -- the road there runs this close to the runner's way (cosine)
local JUMP_M = 60 -- a step longer than this between two ticks isn't a drive (a reload, a teleport)
local LIFT = 0.03 -- the strip's origin above the road node
local FIND_S = 6 -- a strip not found by then is asked for again (once)
local WAIT_S = 45 -- a strip the runner never gets to is pulled after this
local PULL_S = 2.5 -- after a hit or a miss, the officer pulls it this much later
local PASSED_M = 25 -- the runner was within MISS_NEAR_M and is now this much further away: past it
local MISS_NEAR_M = 45
local TURNED_M = 140 -- this much further away than when it went down: they took another road
local REAR_TICKS = 8 -- the rear tyres go this many ticks after the front ones
local TYRES_FRONT, TYRES_REAR = { 0, 1 }, { 4, 5 }
local BURST = 1000.0
local ON_RIM = Settings.spikes_on_rim ~= false
-- Degrees added to the road's heading to lie each piece across it (settings.luau:
-- spikes_turn). At 0 the piece lay along the road (live 2026-12-14).
local TURN = math.rad(if type(Settings.spikes_turn) == "number" then Settings.spikes_turn else 90)
-- Pieces end to end across the road, and the step from one to the next (settings.luau:
-- spikes_pieces, spikes_piece_m).
local PIECES = math.clamp(math.floor(if type(Settings.spikes_pieces) == "number" then Settings.spikes_pieces else 5), 1, 9)
local PIECE_M = math.clamp(if type(Settings.spikes_piece_m) == "number" then Settings.spikes_piece_m else 1.1, 0.3, 4)
-- A car whose middle crosses within this of the strip's middle is hit (a tyre reaches its end).
local HALF_M = PIECES * PIECE_M / 2 + 0.4
local FIND_RADIUS = math.max(0.3, PIECE_M * 0.45) -- each piece is looked for at its own spot
local NODE = "PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING"
local MAP_ID = "spikes"
local KNEEL_DICT_NAME = "gameplay@interaction_prop@pickup@med_duffle@default@stand@rh@ground"
local ONCE = 0x8010 -- clip flags: playing, removed when it ends (as arrest)
local REACH_M = 1.7 -- the officer kneels once this close to the piece
local WALK_S = 10 -- a walk not done by then: they kneel where they are
local LAY_S = 2.6 -- the clip's length
local GRAB_S = 1.2 -- the strip goes this far into the pickup kneel (the hand is at the road)
local OUT_WAIT_S = 12 -- after a hit or a miss, an officer still in the car is waited for this long

function Spikes.new(ctx: {
	call: Call,
	log: (string) -> (),
	vise: any,
	line: (string) -> (),
	valid: (string?) -> boolean,
	position: (string) -> (number?, number?, number?),
})
	local call, log, vise, line = ctx.call, ctx.log, ctx.vise, ctx.line
	local valid, position = ctx.valid, ctx.position
	local s = {}

	local state = "none"
	local plan: Plan? = nil
	local sign = ""
	local runner: string? = nil
	local model: string? = nil
	local model_name = ""
	local objs: { [number]: string } = {} -- the pieces found, by number
	local queued: { [number]: boolean } = {} -- the pieces the game took a request for
	local tries = 0
	local asked_ok = false -- the last request was taken by the game
	local timeouts = 0 -- requests taken that never came
	local t = 0 -- seconds in this state
	local ticks = 0
	local rear_at = -1
	local prev: { number }? = nil -- the runner's last position (ticks)
	local nearest = math.huge
	local start_d = 0
	local pull_why = ""
	-- The unit's officer (s.officer) and what they do: "none", "out" (getting out),
	-- "to_lay", "laying", "wait", "to_pull", "pulling", "back".
	local kneel_dict, kneel_clip = vise.joaat(KNEEL_DICT_NAME), vise.joaat("base")
	local clips = Clips.new(call, log, Settings.spikes_kneel ~= false)
	local officer: string? = nil
	local unit_car: string? = nil
	local step = "none"
	local step_t = 0

	local function finite(v: any): boolean
		return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
	end

	local function dist(ax: number, ay: number, bx: number, by: number): number
		return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
	end

	local function set_state(now: string)
		state, t = now, 0
	end

	-- The first strip model the game knows.
	local function pick_model(): boolean
		if model ~= nil then
			return true
		end
		local want = if type(Settings.spikes_model) == "string" then { Settings.spikes_model } else MODELS
		for _, name in want do
			local m = vise.mm3_64(name)
			local ok, known = call("STREAMING::IS_MODEL_VALID", "u64->b", m)
			if ok and known == true then
				model, model_name = m, name
				log("spikes: the strip model is " .. name .. " (" .. tostring(m) .. ")")
				return true
			end
			log("spikes: the game doesn't know the model " .. name)
		end
		return false
	end

	function s.state(): string
		return state
	end

	function s.busy(): boolean
		return state == "asking" or state == "down" or state == "hit" or state == "missed"
	end

	function s.plan(car: string): (Plan?, string?)
		local x, y, z = position(car)
		local ok_f, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", car)
		local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		if x == nil or y == nil or z == nil or not ok_f or not finite(fx) or not finite(fy) then
			return nil, "Dispatch can't see where the suspect is heading."
		end
		local n = math.sqrt(fx * fx + fy * fy)
		if n < 0.1 then
			return nil, "Dispatch can't see where the suspect is heading."
		end
		fx, fy = fx / n, fy / n
		local speed = if finite(v) then v else 0
		local d = math.clamp(speed * AHEAD_S, AHEAD_MIN_M, AHEAD_MAX_M)
		for _, k in { 1.0, 0.8, 1.2, 0.65 } do
			local pos, dir = buffer.create(16), buffer.create(4)
			local ok, found = call(NODE, "v3,buf,buf,u32->b", x + fx * d * k, y + fy * d * k, z, pos, dir, 1)
			if ok and found == true then
				local nx, ny, nz = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
				local h = buffer.readf32(dir, 0)
				if finite(nx) and finite(ny) and finite(nz) and finite(h) and math.abs(nz - z) <= 10 then
					local dx, dy = nx - x, ny - y
					-- Headings are radians; forward is (-sin, cos).
					local rfx, rfy = -math.sin(h), math.cos(h)
					local align = rfx * fx + rfy * fy
					if dx * fx + dy * fy >= d * k * 0.6 and math.abs(align) >= ROAD_ALIGN then
						if align < 0 then
							h += math.pi
							rfx, rfy = -rfx, -rfy
						end
						return { x = nx, y = ny, z = nz, h = h, fx = rfx, fy = rfy, d = dist(nx, ny, x, y) }, nil
					end
				end
			end
		end
		return nil, "No road ahead of the suspect to set the strip up on."
	end

	-- Piece i's middle: the strip's middle is the plan's point, across the road is (cos h, sin h).
	local function piece_at(p: Plan, i: number): (number, number)
		local off = (i - (PIECES + 1) / 2) * PIECE_M
		return p.x + math.cos(p.h) * off, p.y + math.sin(p.h) * off
	end

	local function found(): number
		local n = 0
		for _ in objs do
			n += 1
		end
		return n
	end

	-- Asks for every piece not asked for (or not found) yet.
	local function ask(): boolean
		local p = plan
		if p == nil or not pick_model() then
			return false
		end
		tries += 1
		local taken, refused = 0, 0
		for i = 1, PIECES do
			if not queued[i] and objs[i] == nil then
				local px, py = piece_at(p, i)
				local ok, q = call("VISE::_CREATE_OBJECT", "u64,v3,b->i32", model, px, py, p.z + LIFT, false)
				if ok and q == 1 then
					queued[i] = true
					taken += 1
				else
					refused += 1
				end
			end
		end
		asked_ok = refused == 0
		log(string.format("spikes: strip asked for (try %d: %d piece(s) queued, %d not taken) at %.1f, %.1f, %.1f, heading %.2f, %.0f m ahead of the runner",
			tries, taken, refused, p.x, p.y, p.z, p.h, p.d))
		return asked_ok
	end

	function s.lay(p: Plan, unit_sign: string, car: string): boolean
		if s.busy() then
			return false
		end
		plan, sign, runner = p, unit_sign, car
		officer, unit_car, step, step_t = nil, nil, "none", 0
		objs, queued, tries, timeouts, prev, nearest, start_d, rear_at = {}, {}, 0, 0, nil, math.huge, p.d, -1
		set_state("asking")
		if not ask() then
			-- Every spawn slot busy: poll asks again.
			log("spikes: the game didn't take the strip yet; asking again soon")
		end
		return true
	end

	-- Piece i, at its own spot (one already found for another piece doesn't count).
	local function find(i: number): string?
		local p = plan
		if p == nil or model == nil then
			return nil
		end
		local px, py = piece_at(p, i)
		for _, mission in { true, false } do
			local ok, h = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", px, py, p.z + LIFT, FIND_RADIUS, model, 0, mission)
			local mine = false
			for _, o in objs do
				mine = mine or o == h
			end
			if ok and type(h) == "string" and not mine and vise.native.handle_valid(h) then
				local got, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", h)
				if got and type(m) == "string" and string.upper(m) == string.upper(model :: string) then
					return h
				end
			end
		end
		return nil
	end

	local function remove()
		for _, h in objs do
			if vise.native.handle_valid(h) then
				call("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(h))
			end
		end
		objs, queued = {}, {}
		vise.events.emit("police.map.clear", { owner = "spikes" })
	end

	-- How many of the calls the game took ("2 of 2").
	local function burst(tyres: { number }): string
		local car = runner
		if car == nil or not valid(car) then
			return "the runner's car is gone"
		end
		local n = 0
		for _, w in tyres do
			local ok = call("VEHICLE::SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", car, w, ON_RIM, BURST)
			if ok then
				n += 1
			end
		end
		return string.format("%d of %d call(s) taken, on the rim %s", n, #tyres, tostring(ON_RIM))
	end

	local function set_step(now: string)
		step, step_t = now, 0
	end

	local function on_foot(): boolean
		local ok, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", officer, false, true, false)
		return ok and riding == false
	end

	-- The piece nearest the officer (the strip's near end, coming from the kerb).
	local function near_piece(): (string?, number)
		local ox, oy = position(officer :: string)
		if ox == nil or oy == nil then
			return nil, math.huge
		end
		local best: string?, best_d = nil, math.huge
		for _, h in objs do
			local x, y = position(h)
			if x ~= nil and y ~= nil then
				local d = dist(ox, oy, x, y)
				if d < best_d then
					best, best_d = h, d
				end
			end
		end
		return best, best_d
	end

	local function walk_to(h: string, speed: number, stop: number)
		call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", officer, h, -1, stop, speed)
	end

	-- The kneel, where they stand, facing the strip's middle (along the strip: across the road).
	local function kneel(): boolean
		local o, p = officer :: string, plan
		local at = clips.place(o)
		if at == nil or p == nil then
			return false
		end
		local dx, dy = p.x - at.x, p.y - at.y
		if math.sqrt(dx * dx + dy * dy) > 0.1 then
			at.deg = math.deg(math.atan2(-dx, dy)) % 360 -- forward is (-sin, cos)
		end
		return clips.play(o, kneel_dict, kneel_clip, ONCE, at)
	end

	-- Walking to the strip ("to_lay", "to_pull"): kneels once there, or after WALK_S where
	-- they are; with no clip (not in the game, never loads) it goes on without one.
	local function walk_poll(next_step: string)
		local h, d = near_piece()
		if h == nil then
			set_step("wait")
			return
		end
		if d > REACH_M and step_t < WALK_S then
			return
		end
		local ready = clips.ready(kneel_dict, true)
		if ready == "ready" and kneel() then
			log(string.format("spikes: the officer kneels by the strip (%s, %.1f m from the end, after %.1f s)",
				if next_step == "laying" then "laying it" else "pulling it", d, step_t))
			set_step(next_step)
		elseif ready == "missing" or step_t >= WALK_S + 4 then
			log(string.format("spikes: the officer is by the strip with no kneel (clip %s)", ready))
			set_step(next_step)
		end
	end

	local function back_to_car()
		if unit_car ~= nil and valid(unit_car) then
			walk_to(unit_car :: string, 1.0, 2.5)
		end
	end

	-- Pulled now (the chase ended, off duty) or after PULL_S (a hit, a miss).
	local function pull(why: string)
		remove()
		log("spikes: strip pulled: " .. why)
		set_state("pulled")
	end

	function s.officer(ped: string, car: string?)
		officer, unit_car = ped, car
		set_step("out")
		clips.ready(kneel_dict, true) -- loading while they get out
		log("spikes: the unit is there; its officer gets out to the strip")
	end

	-- Every poll: what the officer does (the pull itself is decided in s.poll).
	local function officer_poll()
		if step == "none" then
			return
		end
		step_t += 0.5
		if officer == nil or not valid(officer) then
			officer, step = nil, "none"
			return
		end
		if step == "out" then
			if not on_foot() then
				return
			end
			if state == "down" then
				local h = near_piece()
				if h ~= nil then
					walk_to(h, 1.0, 1.0)
					set_step("to_lay")
				end
			elseif state == "hit" or state == "missed" then
				set_step("wait") -- s.poll sends them to pull it
			end
		elseif step == "to_lay" then
			if state == "down" then
				walk_poll("laying")
			else
				set_step("wait")
			end
		elseif step == "laying" then
			if step_t >= LAY_S then
				back_to_car()
				set_step("wait")
			end
		elseif step == "to_pull" then
			walk_poll("pulling")
		elseif step == "back" then
			if step_t >= 1 then
				back_to_car()
				officer, step = nil, "none"
			end
		end
	end

	function s.clear(why: string)
		if state == "asking" or state == "down" or state == "hit" or state == "missed" then
			pull(why)
		end
		if step ~= "none" then
			set_step("back")
		end
		-- A strip that came after its request was given up is found and deleted by the next lay.
		runner = nil
	end

	local function miss(why: string, say: string)
		log("spikes: missed: " .. why)
		line(sign .. ": " .. say)
		pull_why = "after a miss"
		set_state("missed")
	end

	-- Every tick while it's down: did the runner's middle cross it?
	function s.tick()
		ticks += 1
		if state == "hit" and rear_at > 0 and ticks >= rear_at then
			rear_at = -1
			log("spikes: the rear tyres burst (" .. burst(TYRES_REAR) .. ")")
			return
		end
		if state ~= "down" then
			return
		end
		local p, car = plan, runner
		if p == nil or car == nil or not valid(car) then
			return
		end
		local x, y, z = position(car)
		if x == nil or y == nil or z == nil then
			return
		end
		local last = prev
		prev = { x, y, z }
		if last == nil or dist(x, y, last[1], last[2]) > JUMP_M then
			return
		end
		-- Along the road from the strip, before and after this tick.
		local a = (last[1] - p.x) * p.fx + (last[2] - p.y) * p.fy
		local b = (x - p.x) * p.fx + (y - p.y) * p.fy
		if (a < 0) == (b < 0) or a == b then
			return
		end
		local f = a / (a - b)
		local cx, cy = last[1] + (x - last[1]) * f, last[2] + (y - last[2]) * f
		-- Right of the road is (cos h, sin h).
		local side = (cx - p.x) * math.cos(p.h) + (cy - p.y) * math.sin(p.h)
		local up = math.abs(z - p.z)
		if math.abs(side) <= HALF_M and up <= 3 then
			local took = burst(TYRES_FRONT)
			rear_at = ticks + REAR_TICKS
			log(string.format("spikes: HIT: the runner crossed %.1f m from the strip's middle (%.1f m up); front tyres burst (%s)", side, up, took))
			line(sign .. ": Spikes hit! The suspect's tyres are out.")
			pull_why = "after the hit"
			set_state("hit")
		else
			miss(string.format("crossed %.1f m from the strip's middle (%.1f m up)", side, up), "Suspect went round the spikes.")
		end
	end

	-- Every backup poll (half a second).
	function s.poll()
		t += 0.5
		officer_poll()
		if state == "failed" then
			-- One that comes late after all: deleted, so it doesn't lie on the road for good.
			if t <= 20 then
				for i = 1, PIECES do
					local h = find(i)
					if h ~= nil then
						objs[i] = h
					end
				end
				local n = found()
				if n > 0 then
					remove()
					log(string.format("spikes: %d strip piece(s) came late; deleted", n))
				end
			end
			return
		end
		if state == "asking" then
			if not asked_ok then
				-- Every spawn slot was busy: asked again each poll for a little while.
				if tries < 6 then
					ask()
				else
					log("spikes: the game never took the strip")
					line(sign .. ": Couldn't get the strip down in time.")
					set_state("failed")
				end
				return
			end
			local p = plan :: Plan
			for i = 1, PIECES do
				if objs[i] == nil and queued[i] then
					local h = find(i)
					if h ~= nil then
						objs[i] = h
						call("ENTITY::SET_ENTITY_HEADING", "h,f32->", h, p.h + TURN)
						-- Nothing hits it: no car flings it, and the game's strip stings nobody.
						call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", h, false, false, false)
					end
				end
			end
			local n = found()
			local function down()
				log(string.format("spikes: the strip is down after %.1f s (%d of %d piece(s) of %s, %.1f m apart), across the road",
					t, n, PIECES, model_name, PIECE_M))
				vise.events.emit("police.map.set", { id = MAP_ID, kind = "point", x = p.x, y = p.y, z = p.z, name = "Spike strip",
					owner = "spikes", seconds = WAIT_S + 15 })
				line(sign .. ": Spikes are down.")
				set_state("down")
			end
			if n == PIECES then
				down()
			elseif t >= FIND_S then
				timeouts += 1
				if timeouts < 2 then
					-- The pieces that never came are asked for again, once.
					for i = 1, PIECES do
						if objs[i] == nil then
							queued[i] = false
						end
					end
					ask()
					t = 0
				elseif n > 0 then
					down() -- with the pieces that came
				else
					log("spikes: the strip never came")
					line(sign .. ": Couldn't get the strip down in time.")
					set_state("failed")
				end
			end
			return
		end
		if state == "down" then
			local p, car = plan :: Plan, runner
			if car == nil or not valid(car) then
				pull("the runner's car is gone")
				return
			end
			local x, y = position(car)
			if x == nil or y == nil then
				return
			end
			local d = dist(x, y, p.x, p.y)
			nearest = math.min(nearest, d)
			if t >= WAIT_S then
				miss(string.format("the runner never came (%.0f s, nearest %.0f m)", t, nearest), "Suspect never came through. Pulling the strip.")
			elseif nearest <= MISS_NEAR_M and d - nearest >= PASSED_M then
				miss(string.format("the runner got within %.0f m and is now %.0f m away", nearest, d), "Suspect went past the strip.")
			elseif d - start_d >= TURNED_M then
				miss(string.format("the runner is %.0f m away, %.0f m further than when it went down", d, d - start_d),
					"Suspect turned off before the spikes. Pulling the strip.")
			end
			return
		end
		if state == "hit" or state == "missed" then
			if step == "none" then
				if t >= PULL_S then
					pull(pull_why)
				end
			elseif step == "out" then
				if t >= OUT_WAIT_S then
					pull(pull_why .. ", the officer still in the car")
					set_step("back")
				end
			elseif step == "wait" or step == "to_lay" or step == "laying" then
				-- (a strip still being laid when it's hit: the officer turns to pull it)
				local h = near_piece()
				if h == nil then
					pull(pull_why)
					set_step("back")
				else
					walk_to(h, 2.0, 1.0)
					set_step("to_pull")
				end
			elseif step == "pulling" then
				if step_t >= GRAB_S then
					pull(pull_why .. ", by the officer")
					set_step("back")
				end
			elseif step == "to_pull" and t >= PULL_S + WALK_S + 8 then
				pull(pull_why .. ", the officer never got to it")
				set_step("back")
			end
		end
	end

	return s
end

return Spikes
