-- viDuty: car pursuits. How a runner drives, what you hear and see on the
-- way, and how a chase ends. traffic.luau owns the stop and calls in here:
--   p.start(s, me, again)  the runner's flee task was just given: their driving
--                          is turned up, a unit is asked for (once a chase)
--   p.drive(s, me, d, v)   every poll while they run; nil, or how it ends:
--                          "lost" (out of reach: the search begins), "bail"
--                          (they jump out and run), "crashed" (they stay in a
--                          wreck), "give_up" (they pull over)
--   p.bails(s)             a car that got nowhere: true if they'd rather run on foot
--   p.lose(s, me)          the search begins round where you lost them
--   p.poll(me, busy)       every poll: the search; seen again -> ctx.resume(s)
--   p.spotted(car, by, busy)  a backup unit has eyes on the car: seen again
--   p.stop(s)              the chase is over: their driving back to normal
--   p.clear(why)           off duty, a reload: the search and its map area go
--   p.line(s, d)           the chase's words for the line at the bottom
--
-- Driving: the game's own getaway scripts (bankrobberygetaway, drivebyai: which
-- natives they call, from rage.tools' scripts.json) give their driver the flee
-- task and then TASK::SET_DRIVE_TASK_DRIVING_STYLE, SET_DRIVE_TASK_CRUISE_SPEED,
-- VEHICLE::SET_VEHICLE_IS_RACING and PED::SET_PED_KEEP_TASK. The style is
-- written straight into the drive flags of the vehicle task the flee runs
-- (its handler, 2026-12-11), so it goes on from the poll after the flee task
-- and again every TUNE_POLLS (a flee task given again makes a new one).
-- Before this the flee task drove at 9 to 16 m/s with you close behind (user
-- play 2026-12-11 01:45): it stopped for cars and lights like anyone else.
-- Natives new here, traced 2026-12-11 with tools/re/calltrace.ps1 to depth 4
-- (the native lock only, no current-script reads), signatures from the handlers'
-- cells: TASK::SET_DRIVE_TASK_DRIVING_STYLE "h,u32->", SET_DRIVE_TASK_CRUISE_SPEED
-- "h,f32->", VEHICLE::SET_VEHICLE_IS_RACING
-- "h,b->", PED::SET_PED_KEEP_TASK "h,b->", VEHICLE::IS_VEHICLE_DRIVEABLE
-- "h,b,b->b", VEHICLE::GET_VEHICLE_ENGINE_HEALTH "h->f32". Not used:
-- PATH::GET_STREET_NAME_AT_COORD (a callee reads the current-script slot): the
-- game's own dispatcher names the street (its law report).
--
-- Events (handles as hex):
--   out: police.backup_ask {kind = "patrol", code3 = true}  a unit for the chase (backup.luau)
--        police.map.set / police.map.clear {owner = "traffic"}  the search area (map.luau)
--        police.resist_now {person, how = "flee"}  sent by traffic when a runner is out on foot
--        police.pursuit_lost {person, car, x, y, z, radius, on}  a search began (on) or ended
--        police.escaped {person, car}  sent here when a search runs out

local Settings: any = require("viduty/settings")
-- The pursuits' own dispatcher lines (tools/night/traffic/make_pursuit_lines.py; radio.luau adds
-- them to its list): a line is only asked for once its clips are there.
local ok_lengths, Lengths = pcall(require, "viduty/radio_lines_pursuit")

local Pursuit = {}

local function setting(name: string, default: any): any
	local v = Settings[name]
	if type(v) == type(default) then
		return v
	end
	return default
end

local DRIVING = setting("pursuit_fast_driving", true) -- false: the game's ordinary flee driving
local SPEED = setting("pursuit_speed", 30) -- m/s a runner aims for (each one within SPEED_SPREAD of it)
local SEARCH = setting("pursuit_search", true) -- false: out of reach is got away
local SEARCH_S = setting("pursuit_search_s", 120)
local ASK_BACKUP = setting("pursuit_backup", true)
local CALLS = setting("pursuit_calls", true)

local POLL_S = 0.5
local SPEED_SPREAD = 0.1
-- The driving style and speed again every poll (a re-given flee task: at once). Live 2026-12-15
-- (user: "super slow or super fast, no in-between"): with you close behind, runners crawled at
-- 6-10 m/s between tunes every 2 s; the flee task's own drive (9-16 m/s) seems to come back
-- whenever it plans a new way, so the pace is now put back every 0.5 s.
local TUNE_POLLS = 1
-- Well ahead of you they ease off a little (EASE_PART of their pace): fewer wrecks at speed,
-- and a chase you can win back.
local EASE_M, EASE_PART = 110.0, 0.85
-- Off the line (devboard 2026-12-15: runners from a stop reached only 10-19 m/s early on;
-- live chases took 15-20 s to pass 20 m/s): for its first LAUNCH_POLLS the fleeing car's
-- engine power is raised every frame, VEHICLE::SET_VEHICLE_CHEAT_POWER_INCREASE "h,f32->"
-- (traced 2026-12-15, used live on backup units the same night: no faults).
local LAUNCH_POLLS = 16 -- 8 s
local LAUNCH_BOOST = 1.5
-- Drive flags (the game's DF_ names, bits from its flag table; 0 to 6 as in
-- the game before it): swerve round all cars (2), steer round parked cars (3),
-- people (4) and things (5), short cuts (19), change lanes round a blockage
-- (20). No stopping for cars (0), people (1) or lights (7). A wild runner also
-- drives into oncoming traffic (9). Off the road to get round (8) went (2026-12-15: runners
-- at 40+ m/s "going crazy and crashing into loads of stuff").
local STYLE_FAST = 0x18003C
local STYLE_WILD = 0x18023C
local WILD_ONE_IN = 5
-- Out of reach: farther than LOSE_M for LOSE_POLLS, or ESCAPE_M at once.
local LOSE_M, LOSE_POLLS, ESCAPE_M = 170.0, 6, 250.0
-- Wrecked: not driveable, or the engine under CRASH_PART of a new one. Live (08:4x) GTA VI's engine
-- health reads 1 for a sound car (a part of 1), not GTA V's 1000: the scale is taken from the
-- first reading of the chase (over 1.5: out of 1000).
local CRASH_PART = 0.12
local CHECK_POLLS = 2 -- the wreck check every 1 s
local BAIL_ONE_IN = 2 -- of those who wreck or get stuck, 1 in this many stay in the car (the rest run)
-- Giving up: 1 in GIVE_UP_ONE_IN runners has had enough after GIVE_UP_S
-- (rolled), if you're within GIVE_UP_NEAR_M then; later if you aren't.
local GIVE_UP_ONE_IN = 3
local GIVE_UP_S = { 70, 160 }
local GIVE_UP_NEAR_M = 45.0
-- Direction calls: a new way they go, held DIR_HOLD polls, at most every CALL_GAP.
local DIR_POLLS, DIR_MIN_M, DIR_HOLD, CALL_GAP = 4, 5.0, 3, 24
local STREET_POLLS = 60 -- the game's dispatcher names the street every 30 s (a crime it knows)
-- The search: a circle SEARCH_R round a spot AHEAD_M on from where they were
-- lost (JITTER_M off it), seen within SPOT_M; it moves to them every
-- RECENTRE_POLLS if they're over RECENTRE_PART of the radius from its middle.
local SEARCH_R, AHEAD_M, JITTER_M, SPOT_M = 220.0, 60.0, 45.0, 45.0
local RECENTRE_POLLS, RECENTRE_PART = 60, 0.7
local CALM_POLLS, CALM_SPEED = 16, 14.0 -- 8 s after you lose them they drive normally
local MAP_ID = "pursuit_search"
local FLEE_TASK = 55

local DIRS8 = { "north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west" }
local DIRS4 = { "north", "east", "south", "west" }

export type Ctx = {
	call: (string, string, ...any) -> (boolean, any, any, any),
	log: (string) -> (),
	status: (string) -> (),
	position: (string) -> (number?, number?, number?),
	speed: (string) -> number,
	seated: (string) -> boolean,
	distance: (string, string) -> number?,
	task_status: (string, number) -> string,
	vise: any,
	radio: any,
	crime_of: (any) -> string?,
	to_hex: (string) -> string,
	wander_flags: number,
	stream: (string) -> ((n: number?) -> number), -- own random numbers (roadside.luau's): the shared sequence stays the caller's
	resume: (any) -> boolean, -- the runner seen again: the chase is back on (false: a stop is on)
	released: (any) -> (), -- the search is over: the car may be stopped again later
}

-- A pursuit line whose clips are there (lib/viduty/radio_lines_pursuit.luau: any voice's list).
local function have_clip(name: string): boolean
	if not ok_lengths or type(Lengths) ~= "table" then
		return false
	end
	for voice, clips in Lengths do
		if voice ~= "variants" and type(clips) == "table" and clips[name] ~= nil then
			return true
		end
	end
	return false
end

local function compass(dx: number, dy: number): (string, string, number)
	-- North is +y, east +x in the game's world.
	local deg = math.deg(math.atan2(dx, dy)) % 360
	return DIRS8[math.floor((deg + 22.5) / 45) % 8 + 1], DIRS4[math.floor((deg + 45) / 90) % 4 + 1], deg
end

function Pursuit.new(ctx: Ctx)
	local p = {}
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local emit = vise.events.emit
	local firsts: { [string]: boolean } = {}
	local asked = false -- a unit asked for in this chase (again: not again)
	local search: any = nil

	-- The first call of a batch of natives this session: a line before (a hang shows which batch)
	-- and one after with how each went. Later calls: nothing.
	local function before(key: string, what: string): boolean
		if firsts[key] then
			return false
		end
		firsts[key] = true
		log("pursuit: first " .. what .. "...")
		return true
	end
	local function after(key: string, ...: any)
		log("pursuit: first " .. key .. ": " .. table.concat({ ... }, ", "))
	end
	local function said(ok: boolean, name: string, extra: string?): string
		return name .. " " .. (if ok then "ok" else "FAILED") .. (extra or "")
	end


	-- Their driving, turned up (the game's getaway recipe), at most every TUNE_POLLS.
	local function tune(s: any, c: any, d: number?): boolean
		if not DRIVING or not ctx.seated(s.driver) then
			return false
		end
		local status = ctx.task_status(s.driver, FLEE_TASK)
		if status ~= "1" then
			return false -- backing out, or not running yet: next time
		end
		local new = before("tune", "getaway driving (TASK::SET_DRIVE_TASK_DRIVING_STYLE, _CRUISE_SPEED)")
		local ok1 = call("TASK::SET_DRIVE_TASK_DRIVING_STYLE", "h,u32->", s.driver, c.style)
		local pace = if d ~= nil and d > EASE_M then c.cruise * EASE_PART else c.cruise
		local ok2 = call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", s.driver, pace)
		if new then
			after("getaway driving", said(ok1, "style", string.format(" (0x%X)", c.style)),
				said(ok2, "cruise", string.format(" (%.0f m/s)", c.cruise)))
		end
		c.tuned += 1
		return true
	end

	function p.start(s: any, me: string, again: boolean?)
		local c = s.chase
		if c == nil then
			local rand = ctx.stream(s.car .. s.driver .. "pursuit")
			local wild = rand(WILD_ONE_IN) == 1
			c = {
				rand = rand,
				polls = 0, tuned = 0, far = 0, hist = {}, dir = nil, dir4 = nil, held = 0, called = -CALL_GAP,
				style = if wild then STYLE_WILD else STYLE_FAST,
				wild = wild,
				cruise = SPEED * (1 + (rand() * 2 - 1) * SPEED_SPREAD),
				bails = rand(BAIL_ONE_IN) ~= 1,
				give_up = if rand(GIVE_UP_ONE_IN) == 1 then (GIVE_UP_S[1] + rand() * (GIVE_UP_S[2] - GIVE_UP_S[1])) / POLL_S else nil,
			}
			s.chase = c
			asked = false
		else
			-- Found again: which way they go is learned afresh.
			c.hist, c.far, c.held, c.dir4 = {}, 0, 0, nil
		end
		if DRIVING and ctx.seated(s.driver) then
			local new = before("racing", "racing car (VEHICLE::SET_VEHICLE_IS_RACING, PED::SET_PED_KEEP_TASK)")
			local ok_r = call("VEHICLE::SET_VEHICLE_IS_RACING", "h,b->", s.car, true)
			local ok_k = call("PED::SET_PED_KEEP_TASK", "h,b->", s.driver, true)
			if new then
				after("racing car", said(ok_r, "racing"), said(ok_k, "kept task"))
			end
			c.racing = true
		end
		log(string.format("pursuit: %s: %s driver, aims for %.0f m/s, %s, %s", if again then "on again" else "begins",
			if c.wild then "a wild" else "a fast", c.cruise, if c.bails then "runs on foot if the car is done" else "stays in a wreck",
			if c.give_up ~= nil then string.format("gives up after %.0f s", c.give_up * POLL_S) else "never gives up"))
		if ASK_BACKUP and not asked then
			asked = true
			local n = emit("police.backup_ask", { kind = "patrol", code3 = true })
			log("pursuit: a unit asked for (" .. tostring(n) .. " listener(s))")
		end
	end

	-- Which way they're going, over the last DIR_POLLS polls.
	local function heading(s: any, c: any)
		local x, y = ctx.position(s.car)
		if x == nil or y == nil then
			return
		end
		table.insert(c.hist, { x, y })
		if #c.hist > DIR_POLLS + 1 then
			table.remove(c.hist, 1)
		end
		local o = c.hist[1]
		local dx, dy = x - o[1], y - o[2]
		if #c.hist < DIR_POLLS + 1 or dx * dx + dy * dy < DIR_MIN_M * DIR_MIN_M then
			return
		end
		local d8, d4 = compass(dx, dy)
		c.dir = d8
		c.vx, c.vy = dx, dy
		if d4 ~= c.dir4 then
			c.dir4, c.held = d4, 0
		else
			c.held += 1
		end
		if CALLS and c.held == DIR_HOLD and c.polls - c.called >= CALL_GAP and d4 ~= c.said4 then
			c.called, c.said4 = c.polls, d4
			local clip = "heading_" .. d4
			if have_clip(clip) then
				ctx.radio.dispatch({ clip }, 0)
			end
			log(string.format("pursuit: heading %s (%s)%s", d8, d4, if have_clip(clip) then ", called" else ""))
		end
	end

	function p.drive(s: any, me: string, d: number, v: number): string?
		local c = s.chase
		if c == nil then
			return nil
		end
		c.polls += 1
		if c.force ~= nil then
			local ending = c.force -- an AFK test's (traffic.luau's afk.pullover {ending})
			c.force = nil
			return ending
		end
		-- At the first poll their flee task runs, again every TUNE_POLLS, and at once after
		-- traffic gives the flee task again (it clears last_tune: a new task has the old style).
		if c.last_tune == nil or c.polls - c.last_tune >= TUNE_POLLS then
			if tune(s, c, d) then
				c.last_tune = c.polls
			end
		end
		heading(s, c)
		if CALLS and c.polls % STREET_POLLS == 0 then
			local crime = ctx.crime_of(s)
			if crime ~= nil then
				ctx.radio.report("street", s.car, s.driver, crime)
			end
		end
		-- Out of reach.
		c.far = if d > LOSE_M then c.far + 1 else 0
		if d > ESCAPE_M or c.far >= LOSE_POLLS then
			return "lost"
		end
		-- A wreck.
		if c.polls % CHECK_POLLS == 0 then
			local new = before("wreck", "wreck check (VEHICLE::IS_VEHICLE_DRIVEABLE, GET_VEHICLE_ENGINE_HEALTH)")
			local ok_d, driveable = call("VEHICLE::IS_VEHICLE_DRIVEABLE", "h,b,b->b", s.car, false, false)
			local ok_e, engine = call("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", s.car)
			if new then
				after("wreck check", said(ok_d, "driveable", " (" .. tostring(driveable) .. ")"), said(ok_e, "engine", " (" .. tostring(engine) .. ")"))
			end
			local part: number? = nil
			if ok_e and type(engine) == "number" then
				if c.engine_full == nil then
					c.engine_full = if engine > 1.5 then 1000.0 else 1.0
				end
				part = engine / (c.engine_full :: number)
				c.engine = part
			end
			if (ok_d and driveable == false) or (part ~= nil and part < CRASH_PART) then
				log(string.format("pursuit: their car is wrecked (driveable %s, engine %s) %.1f s in", tostring(driveable),
					tostring(engine), c.polls * POLL_S))
				return if c.bails then "bail" else "crashed"
			end
		end
		-- Had enough.
		if c.give_up ~= nil and c.polls >= c.give_up then
			if d < GIVE_UP_NEAR_M then
				log(string.format("pursuit: they give up %.1f s in, %.0f m from you at %.1f m/s", c.polls * POLL_S, d, v))
				return "give_up"
			end
			c.give_up += 20 -- you're not close enough to make them: later
		end
		return nil
	end

	-- Every frame while they run: the launch boost (LAUNCH_POLLS).
	function p.launch_tick(s: any)
		local c = s.chase
		if c ~= nil and DRIVING and c.polls < LAUNCH_POLLS and s.state == "running" then
			call("VEHICLE::SET_VEHICLE_CHEAT_POWER_INCREASE", "h,f32->", s.car, LAUNCH_BOOST)
		end
	end

	function p.bails(s: any): boolean
		local c = s.chase
		return c ~= nil and c.bails
	end

	-- The chase's words for the line at the bottom.
	function p.line(s: any, d: number): string
		local c = s.chase
		if c ~= nil and c.dir ~= nil then
			return string.format("Chase: %d m, heading %s.", math.floor(d), c.dir)
		end
		return string.format("Chase: %d m.", math.floor(d))
	end

	-- The chase line for the log, every few seconds: how fast they and you go.
	function p.log_line(s: any, d: number, v: number, my_v: number): string
		local c = s.chase
		if c == nil then
			return ""
		end
		return string.format(", heading %s, aims %.0f, tuned %d, engine %s", c.dir or "?", c.cruise, c.tuned,
			if c.engine ~= nil then string.format("%.0f%%", c.engine * 100) else "?")
	end

	function p.stop(s: any)
		local c = s.chase
		if c ~= nil and c.racing then
			c.racing = false
			if vise.native.handle_valid(s.car) then
				call("VEHICLE::SET_VEHICLE_IS_RACING", "h,b->", s.car, false)
			end
			if vise.native.handle_valid(s.driver) then
				call("PED::SET_PED_KEEP_TASK", "h,b->", s.driver, false)
			end
		end
	end

	local function area(sr: any)
		emit("police.map.set", { id = MAP_ID, kind = "area", x = sr.x, y = sr.y, z = sr.z, radius = SEARCH_R,
			name = "Search area", owner = "traffic", seconds = SEARCH_S + 10 })
	end

	local function end_search(why: string, got_away: boolean)
		local sr = search
		if sr == nil then
			return
		end
		search = nil
		emit("police.map.clear", { owner = "traffic" })
		local s = sr.s
		emit("police.pursuit_lost", { person = ctx.to_hex(s.driver), car = ctx.to_hex(s.car), on = false })
		if got_away then
			emit("police.escaped", { person = ctx.to_hex(s.driver), car = s.car })
		end
		ctx.released(s)
		log(string.format("pursuit: the search ended (%s) after %.0f s", why, sr.polls * POLL_S))
	end

	function p.lose(s: any, me: string): boolean
		local x, y, z = ctx.position(s.car)
		if not SEARCH or x == nil or y == nil or z == nil then
			return false
		end
		local c = s.chase or {}
		local rand = c.rand or ctx.stream(s.car .. "search")
		local vx, vy = c.vx or 0, c.vy or 0
		local len = math.sqrt(vx * vx + vy * vy)
		local cx, cy = x, y
		if len > 0.1 then
			cx, cy = x + vx / len * AHEAD_M, y + vy / len * AHEAD_M
		end
		local a = rand() * math.pi * 2
		local j = rand() * JITTER_M
		cx, cy = cx + math.cos(a) * j, cy + math.sin(a) * j
		search = { s = s, x = cx, y = cy, z = z, polls = 0, rand = rand }
		-- Kept from the game's cleanup through the search (traffic.luau keeps them 300 s from the stop).
		call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", s.driver, SEARCH_S + 60)
		area(search)
		emit("police.pursuit_lost", { person = ctx.to_hex(s.driver), car = ctx.to_hex(s.car), x = cx, y = cy, z = z,
			radius = SEARCH_R, on = true })
		ctx.status(if c.dir ~= nil then string.format("You've lost them, heading %s. Search the area on your map.", c.dir)
			else "You've lost them. Search the area on your map.")
		ctx.radio.dispatch({ if have_clip("search_on") then "search_on" else "lost" }, 0)
		log(string.format("pursuit: lost them %.0f m away, heading %s: a search %.0f m round %.0f, %.0f (%.0f m from where they were) for %d s",
			ctx.distance(me, s.car) or -1, c.dir or "?", SEARCH_R, cx, cy, math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2), SEARCH_S))
		return true
	end

	function p.poll(me: string, busy: boolean)
		local sr = search
		if sr == nil then
			return
		end
		sr.polls += 1
		local s = sr.s
		if not vise.native.handle_valid(s.car) or not vise.native.handle_valid(s.driver) then
			ctx.status("They got away.")
			end_search("they're gone", true)
			return
		end
		if sr.polls == CALM_POLLS and ctx.seated(s.driver) then
			-- Lying low: they drive like anyone else now.
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", s.driver, false)
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", s.driver, s.car, CALM_SPEED, ctx.wander_flags, false)
			log("pursuit: out of sight, they drive normally now")
		end
		local d = ctx.distance(me, s.car)
		if d ~= nil and d < SPOT_M and not busy then
			log(string.format("pursuit: seen again %.0f m away, %.0f s into the search", d, sr.polls * POLL_S))
			end_search("seen again", false)
			if ctx.resume(s) then
				return
			end
		end
		if sr.polls % RECENTRE_POLLS == 0 then
			local x, y, z = ctx.position(s.car)
			if x ~= nil and y ~= nil and z ~= nil and math.sqrt((x - sr.x) ^ 2 + (y - sr.y) ^ 2) > SEARCH_R * RECENTRE_PART then
				local a = sr.rand() * math.pi * 2
				local j = sr.rand() * JITTER_M
				sr.x, sr.y, sr.z = x + math.cos(a) * j, y + math.sin(a) * j, z
				area(sr)
				ctx.status("A caller has seen the car: the search area moves.")
				log(string.format("pursuit: the search area moves to them (%.0f, %.0f)", sr.x, sr.y))
			end
		end
		if sr.polls * POLL_S >= SEARCH_S then
			ctx.status("They got away. Every unit has the car's description.")
			end_search("time's up", true)
		end
	end

	-- The dispatcher's line for a moment of the chase: the pursuit's own clip once it's made, else `old`.
	function p.clip(name: string, old: string?): string?
		return if have_clip(name) then name else old
	end

	function p.searching(): boolean
		return search ~= nil
	end

	-- A backup unit searching with you has eyes on the car (backup.luau): as if you'd seen
	-- it again. false: not the car searched for, no search, or another stop is on.
	function p.spotted(car_hex: string, by: string, busy: boolean): boolean
		local sr = search
		if sr == nil or busy or ctx.to_hex(sr.s.car) ~= car_hex then
			return false
		end
		log(string.format("pursuit: %s has eyes on them, %.0f s into the search", by, sr.polls * POLL_S))
		end_search("seen again by " .. by, false)
		return ctx.resume(sr.s)
	end

	function p.clear(why: string)
		if search ~= nil then
			end_search(why, false)
		end
		emit("police.map.clear", { owner = "traffic" })
	end

	return p
end

return Pursuit
