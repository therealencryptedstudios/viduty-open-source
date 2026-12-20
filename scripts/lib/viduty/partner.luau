-- One officer assigned to the player, independent of Dispatch's vehicles and crews.
local Locations = require("viduty/location_approach")
local Settings = require("viduty/settings")
local Util = require("viduty/util")

local Partner = {}
local PASSENGER, DRIVER = 0, -1
local FOLLOW_TASK, PAUSE_TASK, RUNNING_MAX = 68, 138, 2
local BOARD_MS, RETRY_MS = 6500, 1500
local DOOR_FORWARD, STALL_MS = 0.3, 2000
local LOAD_MS, FIND_MS = 10000, 3000
local PAVEMENT_TRIES, ARRIVAL_TRIES = 6, 12
local KEEP_SECONDS = 40
local EXIT_EVERY, EXIT_TRIES = 8, 4 -- finish_exit looks (about 0.5 s apart)
local FOLLOW_M = math.clamp(tonumber(Settings.partner_follow_m) or 2, 1, 5)
local RECALL_M = math.clamp(tonumber(Settings.partner_recall_m) or 70, 40, 200)
local RADIO_MS = math.clamp(tonumber(Settings.partner_radio_gap_s) or 15, 5, 60) * 1000

function Partner.new(ctx)
	local call, units, events = ctx.call, ctx.units, ctx.events
	local valid, position, dist = units.valid, units.position, units.dist
	local on = events.on_local or events.on
	local access = Locations.access(call)
	local partner = {}
	local agency, patrol, last_car
	local shift, target, departing
	local now, next_poll = 0, 0

	function partner.active()
		return shift ~= nil
	end

	function partner.owns(person)
		return person ~= nil and ((shift ~= nil and shift.ped == person) or (departing ~= nil and departing.ped == person))
	end

	function partner.status()
		return if shift then shift.state else "Solo"
	end

	local function transition(s, state, goal)
		if s.state == state and s.goal == goal then return false end
		if state ~= "Approaching" and state ~= "Boarding" and state ~= "Checking door" then s.route = nil end
		ctx.log("partner: " .. s.state .. " -> " .. state)
		s.state, s.goal = state, goal
		s.retry, s.pace, s.best, s.stalled = 0, nil, nil, now
		return true
	end

	-- Chatter gives way to Dispatch. Only a transmission that actually started
	-- counts towards the cooldown. Drop stale updates instead of queuing them.
	local function report(clip)
		local s = shift
		if Settings.partner_radio ~= false and s and s.ped and s.order == "follow" and now >= s.radio_at then
			s.report = { clip = clip, expires = now + 10000, retry = now }
		end
	end

	on("police.radio_said", function(p)
		if shift and type(p) == "table" and p.who == "Partner" then
			shift.report, shift.radio_at = nil, now + RADIO_MS
		end
	end)

	local function watch(p, mode)
		local person = ctx.person_of(p)
		if not shift or not person or #person ~= 16 or person == shift.owner or not ctx.available(person) then return end
		if target and target.person == person and target.mode == "stop" and mode ~= "run" then return end
		target = { person = person, mode = mode }
	end

	local function forget(p)
		if target and ctx.person_of(p) == target.person then target = nil end
	end

	on("police.agency", function(p)
		if type(p) == "table" then agency = p.key end
	end)
	on("police.patrol_car", function(p)
		if type(p) == "table" and type(p.car) == "string" and #p.car == 32 then patrol = Util.from_hex(p.car) end
	end)
	on("police.pulled_over", function(p)
		if not shift then return end
		watch(p, "stop")
		if target and target.person == ctx.person_of(p) and type(p.car) == "string" and #p.car == 32 then
			target.car = Util.from_hex(p.car)
			report("ch_u_trafficstop")
		end
	end)
	on("police.call_arrive", function() report("ch_u_onscene") end)
	on("police.call_end", function()
		if shift and shift.report and shift.report.clip == "ch_u_onscene" then shift.report = nil end
	end)
	on("police.order", function(p) watch(p, "watch") end)
	on("police.high_risk", function(p)
		if type(p) == "table" and p.on then watch(p, "stop") end
	end)
	on("police.resist", function(p)
		if type(p) == "table" then watch(p, if p.how == "flee" then "run" else "watch") end
	end)
	on("police.stop_over", function(p)
		if target and target.mode == "stop" then forget(p) end
	end)
	on("police.pursuit", function(p)
		if type(p) ~= "table" then return end
		if p.on or p.how == "lost" then
			forget(p)
		elseif p.how == "driver out" then
			watch(p, "run")
		end
	end)
	on("police.pursuit_lost", function(p)
		if type(p) == "table" and p.on then forget(p) end
	end)
	for _, name in { "hold", "arrested", "released", "let_go", "booked", "escaped", "chase_off", "unhold", "drop" } do
		on("police." .. name, forget)
	end

	local function vehicle(ped)
		local ok, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, true, false)
		if not ok or type(riding) ~= "boolean" then return nil, false end
		if not riding then return nil, true end
		local read, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
		if not read or not valid(car) then return nil, false end
		local seated, yes = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, car)
		return car, seated and yes == true
	end

	local function stopped(car)
		local ok, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		return ok and type(speed) == "number" and speed <= 1
	end

	local function leave(ped, car)
		call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,h,u64,i32->", ped, car, 0, string.rep("\0", 16), 0, 0)
	end

	local function distance(a, b)
		local x, y, z = position(a)
		local u, v, w = position(b)
		if not (x and y and z and u and v and w) then return math.huge end
		return math.sqrt((x-u)^2 + (y-v)^2 + (z-w)^2)
	end

	local function driveable(car)
		if not valid(car) then return false end
		local ok, yes = call("VEHICLE::IS_VEHICLE_DRIVEABLE", "h,b,b->b", car, false, false)
		return ok and yes == true
	end

	local function can_return(me, car)
		if not driveable(car) or not stopped(car) then return false end
		local ok, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, DRIVER)
		return ok and (driver == me or not valid(driver))
	end

	local function return_car(me)
		for _, car in { last_car, patrol } do
			if can_return(me, car) and distance(me, car) <= 45 then return car end
		end
		return nil
	end

	local function release_model(s)
		if s.loading then
			call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", s.model)
			s.loading = false
		end
	end

	-- A create request returns a result code, not a handle. Never adopt a nearby
	-- officer who was present before the request or guess between two matches.
	local function find_created(s)
		if s.ambiguous then return nil end
		local found, complete = units.officers_near(s.point, s.models)
		if not complete then return nil end
		local match
		for ped in found do
			if s.before[ped] or ped == s.owner or not ctx.available(ped) then continue end
			local x, y, z = position(ped)
			if x and y and z and math.abs(z - s.point[3]) < 3 and dist(x, y, s.point[1], s.point[2]) <= 4 then
				if match then
					s.ambiguous = true
					return nil
				end
				match = ped
			end
		end
		return match
	end

	-- Ending a shift while moving must not make the passenger step out at speed.
	-- Kept until they're out: the game can drop the order (a door blocked, the car
	-- nudged), so it's given again every EXIT_EVERY looks, EXIT_TRIES times at most.
	function partner.finish_exit()
		local pending = departing
		if not pending then return end
		local ped, car = pending.ped, pending.car
		if valid(ped) and valid(car) then
			local current, known = vehicle(ped)
			if not known then return end
			if current == car then
				if not stopped(car) then return end
				pending.wait = (pending.wait or 0) - 1
				if pending.wait > 0 then return end
				if (pending.tries or 0) < EXIT_TRIES then
					leave(ped, car)
					pending.tries, pending.wait = (pending.tries or 0) + 1, EXIT_EVERY
					return
				end
				ctx.log("partner: the passenger stayed in the car after " .. EXIT_TRIES .. " asks")
			end
		end
		departing = nil
	end

	function partner.clear(why)
		local s = shift
		if why == "off duty" then last_car, patrol, agency = nil, nil, nil end
		if not s then return end
		shift, target = nil, nil
		local ped = s.ped or (s.before and find_created(s))
		release_model(s)
		if ped and valid(ped) then
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
			local ok, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
			if ok and dead == false then
				local car, known = vehicle(ped)
				if car then
					departing = { ped = ped, car = car }
					partner.finish_exit()
				elseif known and not car then
					call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 0)
				end
			end
		end
		events.emit("police.partner", {})
		ctx.log("partner: cleared (" .. why .. ")")
	end

	local function fail(why, message)
		partner.clear(why)
		ctx.line(message or "No partner available. Try again outside near a road.")
	end

	-- Search one candidate per poll, starting behind the camera.
	local function approach(me, attempt, recovering)
		local x, y, z = position(me)
		local ok, _, _, yaw = call("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", 2)
		if not (x and y and z) then return nil, nil, "missing position" end
		if not ok or type(yaw) ~= "number" or not (math.abs(yaw) < 100) then
			local read, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", me)
			if not read or not fx or not fy then return nil, nil, "missing direction" end
			yaw = math.atan2(-fx, fy)
		end
		local point, why
		if attempt <= PAVEMENT_TRIES then
			local angle = yaw + ((attempt % 3) - 1) * 0.69
			local radius = if attempt <= 3 then 18 else 11
			point = access.walkable(x + math.sin(angle) * radius, y - math.cos(angle) * radius, z, 6)
			if not point then return nil, nil, "no pavement behind you" end
		else
			local pair = (attempt - PAVEMENT_TRIES - 1) // 2
			local angle = yaw + (if pair == 0 then 0 elseif pair == 1 then 1.25 else -1.25)
			local along = if pair == 0 then 0 elseif pair == 1 then 8 else -8
			point, why = access.roadside(x + math.sin(angle) * 14, y - math.cos(angle) * 14, z,
				if attempt % 2 == 1 then 1 else -1, along)
			if not point then return nil, nil, why end
		end
		local d = dist(x, y, point[1], point[2])
		if not (d >= 5 and d <= 30 and math.abs(point[3] - z) <= 3) then return nil, nil, "out of range" end
		local behind = (point[1] - x) * math.sin(yaw) - (point[2] - y) * math.cos(yaw)
		if (recovering or attempt <= PAVEMENT_TRIES) and behind < 6 then return nil, nil, "in view" end
		local occupied = access.occupied(point)
		if occupied or (occupied == nil and not units.no_vehicles_near(point, 3)) then
			return nil, nil, "occupied"
		end
		return point, math.atan2(point[1] - x, y - point[2])
	end

	local function load(s, model)
		release_model(s)
		s.model = model
		s.loading = call("STREAMING::REQUEST_MODEL", "u64->", model)
		s.deadline = now + LOAD_MS
		if not s.loading then fail("model request failed") end
	end

	local function spawn(s)
		if s.before then
			local ped = find_created(s)
			if not ped then
				if s.ambiguous or now >= s.deadline then fail("officer not identified") end
				return
			end
			s.ped, s.before = ped, nil
			units.show_officer(ped, "Partner", 1, s.model)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
			call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", ped, KEEP_SECONDS)
			s.keep_at = now + KEEP_SECONDS * 500
			release_model(s)
			events.emit("police.partner", { person = Util.to_hex(ped) })
			transition(s, "Joining")
			ctx.line("Your partner is on duty.")
			return
		end
		if not s.loading then
			local model, alt, woman = ctx.officer(s.owner, agency)
			s.alt, s.woman = alt, woman
			load(s, model)
			return
		end
		local ok, ready = call("STREAMING::HAS_MODEL_LOADED", "u64->b", s.model)
		if not ok or not ready then
			if s.alt and s.alt ~= s.model and now >= s.deadline - LOAD_MS/2 then
				load(s, s.alt)
				s.alt = nil
			elseif now >= s.deadline then
				fail("model load timeout")
			end
			return
		end
		local car, known = vehicle(s.owner)
		if not known or (car and not stopped(car)) then
			if now >= s.deadline then fail("player moving", "Stop the car and request a partner again.") end
			return
		end
		if s.retries == 0 then s.attempt += 1 end
		local point, heading, why = approach(s.owner, s.attempt)
		if not point then
			s.retries = 0
			if s.attempt == PAVEMENT_TRIES then ctx.log("partner: " .. why .. ", checking the roadside") end
			if s.attempt >= ARRIVAL_TRIES then
				fail("no safe arrival point: " .. why, "No clear space nearby. Move a few steps and try again.")
			end
			return
		end
		s.point, s.models = point, { [string.upper(s.model)] = true }
		local before, complete = units.officers_near(point, s.models)
		if not complete then
			if s.retries < 2 then
				s.retries += 1
				return
			end
			fail("could not check nearby officers")
			return
		end
		local sent, result = call("VISE::_CREATE_PED", "u64,v3,f32->i32", s.model, point[1], point[2], point[3], heading)
		if sent and result == 0 and s.retries < 2 then
			s.retries += 1
			return
		end
		if not sent or result ~= 1 then
			fail("officer creation failed")
			return
		end
		s.before, s.deadline = before, now + FIND_MS
		ctx.log(string.format("partner: %s arrival on try %d at %.1f, %.1f, %.1f",
			if s.attempt > PAVEMENT_TRIES then "roadside" else "pavement", s.attempt, point[1], point[2], point[3]))
	end

	local function passenger_available(car)
		local ok, count = call("VEHICLE::GET_VEHICLE_MAX_NUMBER_OF_PASSENGERS", "h->i32", car)
		if not ok or type(count) ~= "number" or count < 1 then return false end
		local checked, free = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", car, PASSENGER)
		return checked and free == true
	end

	local function task_ended(ped, task)
		local ok, status = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", ped, task, false)
		return ok and type(status) == "number" and status > RUNNING_MAX
	end

	-- As in the prisoner escort, a passenger with no task can step right back out.
	local function pause(s, state, car)
		local changed = transition(s, state, car)
		if not changed and now < s.retry then return end
		if changed or now >= s.renew or task_ended(s.ped, PAUSE_TASK) then
			call("TASK::TASK_PAUSE", "h,i32->", s.ped, 60000)
			s.renew = now + 55000
		end
		s.retry = now + RETRY_MS
	end

	local function walk(s, goal, state, gap, fast)
		local d = distance(s.ped, goal)
		if d == math.huge then return end
		local changed = transition(s, state, goal)
		if not s.best or d < s.best - 1 or d < gap + 2 then
			s.best, s.stalled = d, now
		end
		local speed = 0
		if goal == s.owner then
			local ok, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", goal)
			if ok and type(v) == "number" then speed = v end
		end
		local pace = if fast or speed >= 4.6 or d > gap + 9 or (s.pace == 3 and (d > gap + 6 or speed > 4.1)) then 3
			elseif speed > 2.2 or d > gap + 3 or (s.pace == 2 and (d > gap + 1.5 or speed > 1.7)) then 2 else 1
		local retry = false
		if not changed and now >= s.retry then
			if fast then
				retry = d > gap + 1
			else
				retry = task_ended(s.ped, FOLLOW_TASK) or now - s.stalled >= 5000
			end
			s.retry = now + RETRY_MS
		end
		if not changed and s.pace == pace and not retry then return end
		if fast then
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", s.ped, goal, -1, gap, 3.0)
			if changed then ctx.speak(s.ped, "chase", true, s.woman) end
		else
			call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->",
				s.ped, goal, -1.1, -gap, 0.0, pace, -1, 1.0, false, false, true, false, false)
		end
		s.pace, s.retry = pace, now + (if fast then 3500 else RETRY_MS)
	end

	local function regroup(s, me)
		if now < s.recall_at then return false end
		local d = distance(s.ped, me)
		if d < RECALL_M or d == math.huge then
			s.misses = 0
			return false
		end
		s.recall_at = now + 2000
		local ok, visible = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", s.ped)
		if not ok or visible ~= false then
			s.misses = 0
			return false
		end
		s.misses += 1
		if s.misses < 3 then return false end
		local point = approach(me, (s.misses - 3) % ARRIVAL_TRIES + 1, true)
		if not point then return false end
		local moved = call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->",
			s.ped, point[1], point[2], point[3], false, false, false, 0.0)
		if moved then
			transition(s, "Regrouping")
			s.misses, s.recall_at = 0, now + 15000
		end
		return moved
	end

	local function vehicle_bounds(car)
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
		if ok and type(model) == "string" then
			local lo, hi = buffer.create(16), buffer.create(16)
			if call("MISC::GET_MODEL_DIMENSIONS", "u64,buf,buf->", model, lo, hi) then
				local width = (buffer.readf32(hi, 0) - buffer.readf32(lo, 0)) / 2
				local front, rear = buffer.readf32(hi, 4), buffer.readf32(lo, 4)
				if width >= 0.65 and width <= 2 and front > 1 and front < 8 and rear < -1 and rear > -8 then
					return width, front, rear
				end
			end
		end
		return 1, 2.8, -2.8
	end

	local function relative_position(ped, car): (number?, number?, number?)
		local x, y, z = position(car)
		local px, py, pz = position(ped)
		local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", car)
		if not (ok and x and y and z and px and py and pz and fx and fy) then return nil, nil, nil end
		local length = math.sqrt(fx * fx + fy * fy)
		if not (length > 0.5 and length < 1.5) then return nil, nil, nil end
		local dx, dy = px - x, py - y
		return (dx * fy - dy * fx) / length, (dx * fx + dy * fy) / length, math.abs(pz - z)
	end

	local function near_door(route, side, along)
		return side >= math.max(0.8, route.width - 0.15) and side <= route.width + 1.5
			and math.abs(along - DOOR_FORWARD) <= 1.25
	end

	local function crossing(route, via)
		return if via == 1 then route.front + 1.45 else route.rear - 1.45
	end

	local function preferred_end(route, side, along)
		local via = if along > (route.front + route.rear) / 2 then 1 else -1
		if side < 0 then
			local edge = route.width + 1.1
			if access.crossing_clear(route.car, -edge, edge, crossing(route, via)) == false
				and access.crossing_clear(route.car, -edge, edge, crossing(route, -via)) == true then
				return -via
			end
		end
		return via
	end

	-- Keep crossing once the bumper is clear. Small corrections by the game's
	-- pathfinder must not send the officer back to the driver's corner.
	local function waypoint(route, side, along)
		local outside = route.width + 1.1
		if side >= route.width + 0.25 or (side >= route.width and math.abs(along) <= 1.9)
			or (route.step == "door" and side >= route.width) then
			local offset = route.door_offset or 0
			return "door", route.width + (if offset == 0 then 0.75 else 1), DOOR_FORWARD + offset
		end
		local front = route.via == 1
		local y = crossing(route, route.via)
		local clear = if front then along >= route.front + 0.45 else along <= route.rear - 0.45
		if clear or route.step == "across" or side >= 0 then
			return "across", outside, y
		end
		return "around", -outside, y
	end

	local function send_to_point(ped, car, x, y, follow)
		-- A follow task can remain active without moving when its target is
		-- parked. Use the same small walking area as roadside stops first.
		if not follow then
			local ok, wx, wy, wz = call("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", "h,v3->v3", car, x, y, 0.0)
			if ok and wx and wy and wz and call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->",
				ped, wx, wy, wz, 0.5, 0.3, 10.0, false) then
				return
			end
		end
		call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->",
			ped, car, x, y, 0.0, 2.0, -1, 0.5, false, false, true, false, false)
	end

	local function approach_door(s, car, route, side, along)
		transition(s, "Approaching", car)
		route.via = route.via or preferred_end(route, side, along)
		local step, x, y = waypoint(route, side, along)
		local remaining = dist(side, along, x, y)
		if step == route.step then
			if remaining <= route.best - 0.2 then
				route.best, route.progress = remaining, now
			end
			if now - route.progress < STALL_MS then return end
			if step == "door" then
				-- A kerb or prop can block a single walking target without blocking the door.
				route.door_offset = if (route.door_offset or 0) > 0 then -0.55 else 0.55
			elseif route.follow then
				route.via = -route.via
				route.step = nil
			end
			step, x, y = waypoint(route, side, along)
			remaining = dist(side, along, x, y)
		end
		route.follow = route.step == step and not route.follow
		route.step, route.best, route.progress = step, remaining, now
		send_to_point(s.ped, car, x, y, route.follow)
		ctx.log(string.format("partner: %s via %s, %.1f m to point (%s)", step,
			if route.via == 1 then "front" else "rear", remaining, if route.follow then "offset" else "walk"))
	end

	local function board(s, car)
		if not stopped(car) then
			pause(s, "Waiting for a stop")
			return
		end
		if s.order == "follow" and regroup(s, s.owner) then return end
		local side, along, height = relative_position(s.ped, car)
		if not (side and along and height and math.abs(side) < 1000 and math.abs(along) < 1000 and height < 1.6) then
			pause(s, "Waiting for access")
			return
		end
		if not s.route or s.route.car ~= car then
			local width, front, rear = vehicle_bounds(car)
			s.route = { car = car, width = width, front = front, rear = rear, tries = 0, blocked = 0 }
		end
		local route = s.route
		if s.state == "Boarding" and s.goal == car and now < s.retry then
			if side < 0.25 or math.abs(along - DOOR_FORWARD) > 1.9 then
				route.step = nil
				approach_door(s, car, route, side, along)
				return
			end
			-- A reserved seat can read busy while the officer is still walking.
			local ok, occupant = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, PASSENGER)
			if not ok or not valid(occupant) or occupant == s.ped then return end
			pause(s, "Seat occupied")
			ctx.line("Your partner needs the front passenger seat.")
			return
		end
		if not passenger_available(car) then
			if s.state ~= "Seat occupied" then ctx.line("Your partner needs the front passenger seat.") end
			pause(s, "Seat occupied")
			return
		end
		if not near_door(route, side, along) then
			route.blocked = 0
			approach_door(s, car, route, side, along)
			return
		end
		if s.state == "Checking door" and now < s.retry then return end
		local clear = access.crossing_clear(car, route.width, route.width + 0.9, DOOR_FORWARD)
		if not clear then
			pause(s, "Checking door", car)
			route.step = nil
			route.blocked = if clear == false then route.blocked + 1 else 0
			if route.blocked == 3 then ctx.line("Passenger door blocked. Your partner will keep trying.") end
			return
		end
		transition(s, "Boarding", car)
		route.blocked = 0
		route.tries += 1
		route.step = nil
		ctx.log(string.format("partner: passenger door, %.2f m right, %.2f m forward (try %d)", side, along, route.tries))
		local sent = call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", s.ped, car, BOARD_MS, PASSENGER, 1.5, 0)
		s.retry = now + (if sent then BOARD_MS + 500 else RETRY_MS)
	end

	local function assist(s, me)
		if not target then return false end
		local who = target.person
		if not valid(who) or not ctx.available(who) or distance(me, who) > (if target.mode == "run" then 65 else 22) then
			target = nil
			return false
		end
		local ok, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", who)
		if not ok or dead ~= false then
			target = nil
			return false
		end
		if target.mode == "run" then
			local car, known = vehicle(who)
			if not known then return false end
			if car then
				target = nil
				return false
			end
			walk(s, who, "In pursuit", 2, true)
			return true
		end
		local anchor = if valid(target.car) then target.car else who
		local separation = distance(s.ped, me)
		if separation > 6 or separation < 1.3 or distance(me, anchor) > 9 or distance(s.ped, who) > 8 then
			walk(s, me, "Assisting", 2.5, false)
		elseif transition(s, "Watching", who) or now >= s.retry then
			local x, y, z = position(who)
			if x then call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", s.ped, x, y, z, 3000) end
			s.retry = now + 3000
		end
		return true
	end

	local function move(s, me)
		local car, player_ready = vehicle(me)
		local aboard, ready = vehicle(s.ped)
		if not player_ready or not ready then return end
		local pending = s.report
		if pending and now >= pending.retry then
			if now >= pending.expires or (pending.clip == "ch_u_trafficstop" and (not target or target.mode ~= "stop")) then
				s.report = nil
			elseif distance(s.ped, me) <= 20 then
				pending.retry = now + 2000
				events.emit("police.chatter", { parts = { { who = "Partner", clips = { pending.clip } } } })
			end
		end
		if car then
			local ok, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, DRIVER)
			if not ok then return end
			if driver == me then
				last_car = car
			elseif not aboard then
				pause(s, "Waiting")
				return
			end
		end
		if s.order == "return" and (car or not can_return(me, s.car)) then
			s.order, s.car = "follow", nil
		end
		local wanted = if s.order == "wait" then nil elseif s.car then s.car elseif driveable(car) then car else nil
		if aboard then
			if aboard == wanted or not stopped(aboard) then
				pause(s, "Riding", aboard)
			elseif transition(s, "Getting out", aboard) or now >= s.retry then
				leave(s.ped, aboard)
				s.retry = now + BOARD_MS
			end
		elseif s.order == "wait" then
			pause(s, "Waiting")
		elseif wanted then
			board(s, wanted)
		elseif car then
			pause(s, "Waiting")
		elseif not regroup(s, me) and not assist(s, me) then
			walk(s, me, "Following", FOLLOW_M, false)
		end
	end

	function partner.tick(me, time)
		local s = shift
		if not s or time < next_poll then return end
		now = time
		next_poll = now + (if s.state == "Riding" or s.state == "Waiting" then 500 else 200)
		if not valid(me) or me ~= s.owner then
			partner.clear("player changed")
			return
		end
		local read, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", me)
		local checked, cuffed = call("TASK::IS_PED_CUFFED", "h->b", me)
		if (read and dead) or (checked and cuffed) then
			partner.clear("player unavailable")
			return
		end
		if not s.ped then
			spawn(s)
			return
		end
		if not valid(s.ped) then
			fail("lost officer", "Your partner is no longer available.")
			return
		end
		local ok, down = call("ENTITY::IS_ENTITY_DEAD", "h->b", s.ped)
		if not ok then return end
		if down then
			fail("officer down", "Officer down. Your partner is out of service.")
			return
		end
		if now >= s.keep_at then
			call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", s.ped, KEEP_SECONDS)
			s.keep_at = now + KEEP_SECONDS * 500
		end
		if not s.hurt and now >= s.health_at then
			s.health_at = now + 2000
			if ctx.health_share(s.ped) < ctx.hurt then
				s.hurt = true
				ctx.line("Your partner is hurt.")
			end
		end
		move(s, me)
	end

	function partner.rows(me)
		local rows = {}
		local function add(kind, words, reason)
			table.insert(rows, { key = "partner_order", kind = kind, words = words, off = reason ~= nil, why = reason })
		end
		local s = shift
		if not s then
			add("request", "Request partner")
		else
			if s.ped then
				add("follow", "Follow me", if s.order == "follow" then "Already following you." else nil)
				add("wait", "Wait here", if s.order == "wait" then "Already waiting." else nil)
				add("return", "Return to vehicle", if s.order == "return" then "Already assigned to the car."
					elseif not return_car(me) then "No stopped patrol car nearby." else nil)
			end
			add("dismiss", if s.ped then "Dismiss partner" else "Cancel request")
		end
		table.insert(rows, { key = "back", words = "Back" })
		return rows
	end

	function partner.order(me, kind)
		local s = shift
		if kind == "request" then
			if s or not valid(me) then return end
			partner.finish_exit()
			local car, known = vehicle(me)
			if departing then
				ctx.line("Your last partner is still getting out.")
				return
			end
			if not known or (car and not stopped(car)) then
				ctx.line("Stop before requesting a partner.")
				return
			end
			shift = { owner = me, state = "Requested", order = "follow", attempt = 0, retries = 0, misses = 0,
				recall_at = 0, radio_at = 0, health_at = 0 }
			ctx.log("partner: requested")
			ctx.line("Requesting a partner.")
		elseif s and kind == "dismiss" then
			if valid(s.ped) then
				local car, known = vehicle(s.ped)
				if not known or (car and not stopped(car)) then
					ctx.line("Stop before dismissing your partner.")
					return
				end
			end
			partner.clear("dismissed")
			ctx.line("You're back on solo patrol.")
		elseif s and s.ped then
			if kind == "return" then
				local car = return_car(me)
				if not car then
					ctx.line("No patrol car nearby.")
					return
				end
				s.car = car
			elseif kind == "wait" or kind == "follow" then
				s.car = nil
			else
				return
			end
			s.order, s.report = kind, nil
			ctx.line(if kind == "wait" then "Partner: Waiting here." elseif kind == "return" then "Partner: Returning to the car."
				else "Partner: With you.")
		end
		next_poll = 0
	end

	return partner
end

return Partner
