-- viDuty: traffic stops (feature 5). On duty in a police car with the lights
-- on (the game's own siren control), the car ahead is picked (a yellow blip
-- on it) and a tap of D-pad down (T on a keyboard) pulls it over: it brakes,
-- moves off the road to the right and stops. Another tap stops it at once;
-- the lights off lets it go. Stopped, a tap in your car has it follow your
-- lead to another spot: move over and it moves over, slow down and it slows;
-- a tap, getting out, or both at rest stops it there. Lights on alone stop
-- nobody (they did until 0.1.0-dev.2: every chase stopped a car). D-pad down
-- is backup.luau's on duty (a hold is the Dispatch panel): a tap comes here as
-- police.traffic_press while police.traffic_wants says a press is wanted. Once it's stopped its driver counts as stopped: Interact (or Order) on them opens
-- the talk list with the driver's rows: Check licence, Run the plate, Order out
-- of the car, Let them drive off, Give a ticket, Breath test, Search the car
-- (lib/viduty/roadside.luau). Some cars are stolen, and
-- some of those run. Task natives are given once per change, never every
-- tick: the task pool int3s when full.
--
-- Works with the other scripts through vise.events only (handles as hex):
--   in:  police.duty {on}                     on or off duty (police_duty)
--        police.let_go / police.released {person}  the driver let go: drive on
--        police.arrested {person}             the driver arrested: the stop ends
--        police.traffic_pick {button, person}  licence / plate / out / search / breath (police_talk;
--                                             search and breath also on foot: lib/viduty/roadside.luau)
--        police.charges {person, charges}     police_duty's answer to police.charges_ask
--        police.id {person, text, name}       police_duty's answer to police.id_ask
--        afk.pullover {stolen?, run?, when?}  AFK runs: stop the nearest passing car
--                                             (stolen / run force the rolls; run may be
--                                             "wanted" or "suspended", when "walkup")
--        police.plate_known {plate, stolen, owner}  the police computer's answer to police.plate_ask
--        police.suspect_car {car, person, on, run?, stolen?, charge?, licence?}  the living world: a car from
--                                             a crime on the road (on) or not (off); stopped by
--                                             your lights, it runs / is stolen as said, charge added
--        afk.pullover {ending}                AFK runs: the chase on now ends that way (pursuit.luau)
--   out: police.pulled_over {person, car, plate, model?}  a driver stopped (police_duty holds them)
--        police.plate_ask {plate, car}        a new stop's plate: has the police computer run it?
--        police.plate_run {person, car, plate, model?, owner, stolen}  "Run the plate" answered
--        police.licence_run {person, status}  "Check licence" answered: valid, expired or suspended
--        police.driver {person, on}           a seated stopped driver (police_talk rows)
--        police.out_of_car {person}           ordered out and out: hands up (police_duty)
--        police.drop {person}                 you left them behind: let go (police_duty)
--        police.id_ask {person}               the driver's ID and name, for the answers
--        police.charge {person, what}         a charge (stolen car, suspended licence, a car search's
--                                             find, driving under the influence)
--        police.charges_ask {person}          the charges on them: cause to search the car
--        police.notify {title, body}          an answer in the hint box (police_duty)
--        police.escaped {person}              a runner got away
--        police.pursuit {person, car, on, plate, how?}  a car chase began (on) or ended any way at all (off):
--                                             backup joins it; how (off): caught, blocked, crashed,
--                                             gave up, lost, driver out, off duty
--        police.pursuit_lost {person, car, x, y, z, radius, on}  a search for a runner you lost (pursuit.luau)
--        police.backup_ask {kind, code3}      a chase asks for a patrol unit (pursuit.luau)
--        police.map.set / police.map.clear    the search area (pursuit.luau)
--        police.high_risk {person, car, on}   a high-risk stop's commands began or ended: backup covers
--        police.rows {person, rows?}          a high-risk stop's own talk rows (police_talk)
--        police.talk_hold {person}            a car search under way: their talk list stays away
--        police.wait_at {person, at, x, y, z} a car search: the driver waits at the back of their car (police_duty)
--        police.profile {person, warrant}     a wanted runner's warrant (their ID shows it)

return function(vise: any)
local Hud = require("viduty/hud")
local Radio = require("viduty/radio")
local Util = require("viduty/util")
local Prof = require("viduty/prof")
local Pace = require("viduty/pace")
local Kit = require("viduty/kit")
local Patrol = require("viduty/patrol")
local Roadside = require("viduty/roadside")
local HighRisk = require("viduty/highrisk")
local Pursuit = require("viduty/pursuit")
local Settings: any = require("viduty/settings")
local Radar = require("viduty/radar")
local Checkpoint = require("viduty/checkpoint")
local Handheld = require("viduty/handheld_radar")
local Cars: { [string]: { string } } = require("viduty/radio_cars")

local POLL_MS = 500
local AHEAD_M = 40.0 -- the scan's centre: this far ahead of your car
local SCAN_M = 50.0 -- and this wide: further than a car is picked, for the log of a miss
local PICK_M = 35.0 -- the car ahead: at most this far
-- In your lane before the nearest: a metre to the side counts as LANE_WEIGHT
-- ahead, and a car over SIDE_PICK_M + SIDE_PICK_SLOPE a metre ahead off your
-- line isn't the car ahead.
local SIDE_PICK_M, SIDE_PICK_SLOPE, LANE_WEIGHT = 4.0, 0.15, 3.0
local FRONT_DOT = 0.85 -- in front of you (cosine)
local SAME_WAY_DOT = 0.5 -- going your way (cosine)
-- Following your lead: a drive task at a point LOOK_S seconds on at the asked
-- speed (LOOK_MIN to LOOK_MAX m, so the task isn't braking for its point), the way
-- that takes them back to your line (plus the offset they had when the lights
-- went on) SIDE_M on. They drive there on the road until you're under
-- ROAD_MIN m/s or ROAD_SIDE_M off their line, then straight at the point
-- (so you can lead them off their lane) for the rest of the stop: straight at
-- a point from the start they braked hard; on the road whenever asked over
-- 8 m/s they never left their lane. Your way is smoothed
-- (SMOOTH of the new heading each poll) so your own steering doesn't swing
-- them past the line. Nearer than CLOSE_M less of that pull (none at
-- CLOSE_MIN_M): close up the line runs into your own car, and they stopped
-- for it.
-- Speed: yours x (1 + GAP_GAIN x (GAP_M - gap) / GAP_M), K_MIN to K_MAX of
-- it, so they stop when you stop; nearer than GAP_M at least yours + CLOSE_PUSH per
-- metre too near, so they pull away when you creep up on them. Asked to slow
-- by at most DECEL, from their own speed when the lights go on. A new speed alone goes to the
-- running task (SET_DRIVE_TASK_CRUISE_SPEED, traced clean); a new task only
-- when the way is RETASK_DEG off or they're half way to the point (at most once a poll: task natives int3
-- when the task pool is full).
-- You under HOLD_BELOW m/s: a stopping task (STOPPING_M stop range, at
-- max(STOP_MIN_M, v^2 / (2 x BRAKE)) m on their own way), no halt; on again
-- from RESUME_ABOVE. Stopped (D-pad right, or you get out): the same task,
-- then the game's halt once it has ended: a halt over a running drive task
-- left the car stuck when let go. A car at rest under
-- SETTLE_BELOW m/s whose task hasn't ended (it stopped short of the point) has
-- its tasks cleared (CLEAR_PED_TASKS, not the at-once kind, so they should
-- stay seated: not seen live on a driver yet); held after STOPPING_POLLS
-- anyway. D-pad right in your car once they've stopped: they follow your
-- lead again (moved on from a spot you didn't like). (Lights on, they pull
-- over by themselves first: see AUTO_PULL.)
local GAP_M, GAP_GAIN, K_MIN, K_MAX = 12.0, 1.0, 0.5, 1.5
local CLOSE_PUSH = 0.5 -- m/s per metre nearer than GAP_M
local CLOSE_M, CLOSE_MIN_M = 8.0, 2.0
local ROAD_MIN, ROAD_SIDE_M = 9.0, 2.5 -- on the road until you're under this (m/s) or this far off their line (m)
local DECEL = 2.5 -- m/s^2
local HOLD_BELOW, RESUME_ABOVE = 1.0, 2.0 -- your speed, m/s
local SMOOTH = 0.75 -- live 15:4x 0.5 with SIDE_M 15: up to 7 m off your line through your turns
local SIDE_M, SIDE_ERR_MAX = 10.0, 8.0 -- at most 8 m off it: about 39 degrees
local LOOK_S, LOOK_MIN, LOOK_MAX = 4.0, 40.0, 90.0
local RETASK_DEG = 4.0
local CRUISE_STEP = 0.5 -- m/s
local FOLLOW_STOP_M = 1.0 -- the follow task's stop range
local STOPPING_M, STOP_MIN_M, BRAKE = 2.0, 6.0, 4.0
-- You stop with them over PARK_SIDE_M off your line: they drive on to your line, PARK_MERGE m
-- further on than they are, at PARK_SPEED: a traffic stop position.
local PARK_SIDE_M, PARK_MERGE, PARK_SPEED = 1.0, 8.0, 4.0
local STOPPING_POLLS = 6
local SETTLE_BELOW = 0.5 -- m/s
-- You at rest and they at rest, asked to stop, for REST_POLLS polls: that is
-- the stop, without D-pad right or getting out.
local REST_POLLS = 3
-- Lights on: they pull over by themselves (led, a stop took 12-29 s live and
-- they swung 3-7 m off line). Over PULL_TURN_V: on the road first (a wander
-- task, its speed down by PULL_DECEL): bends are followed, and a straight
-- task at speed brakes hard (live 15:1x). Then a drive task straight at a
-- point PULL_FAR x past the pull-over spot (the task's own slowing for its
-- point is a crawl), over to the side by PULL_M on (PULL_SLOPE m a metre
-- over), slowed by its speed alone to PULL_END_V at the spot PULL_STRAIGHT_M
-- further. Within PULL_NEAR_M of the side: one more task, along the road. At
-- PULL_END_V their tasks are cleared; the halt a poll later. At rest: held.
-- The side, right of their line, on the PULL_LINES across the spot: the
-- road's right edge (IS_POINT_ON_ROAD; the game's road ends at the lane
-- line), then ground probes (KERB_UP_M up, DROP_M down, no ground: a kerb)
-- and one probe across PULL_SWEEP_UP_M over the ground (a wall, a parked
-- car). Clear: the car's middle PULL_OFF_M past the edge; else PULL_KERB_M
-- short of what's there. No edge, a bend, or under PULL_NEAR_M to go: they
-- stop in their lane (the wander task slowed). Natives: the RE notes.
local AUTO_PULL = true -- false: lights on and they follow your lead at once
local PULL_DECEL, PULL_TURN_V, PULL_END_V, PULL_SLOW_MIN, PULL_BAND = 3.5, 8.0, 2.5, 5.0, 0.75
local PULL_M, PULL_STRAIGHT_M, PULL_SLOPE, PULL_FAR, PULL_NEAR_M = 20.0, 6.0, 6.0, 3.0, 0.4
local PULL_ALONG_M, PULL_LINE_M = 60.0, 500.0 -- the second task's point; straight at a point this near (always)
local PULL_OVER_M, PULL_MAX_POLLS, PULL_SLOW_EXTRA = 10.0, 40, 6 -- past the spot, or this long: stopped anyway
local PULL_LINES = { -6.0, -2.0, 2.0 } -- m from the spot along the road: the car's length
local SCAN_STEP_M, SIDE_MAX_M = 0.5, 12.0
local PULL_OFF_M, PULL_KERB_M, PULL_PROBE_IN_M, PULL_SIDE_MAX = 1.2, 1.3, 0.5, 8.0
local PROBE = "SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE"
local PROBE_RESULT = "SHAPETEST::GET_SHAPE_TEST_RESULT" -- frees the result: read each probe once
local PROBE_MAP, PROBE_SOLID, PROBE_OPTIONS = 1, 19, 7 -- the map; the map, vehicles and objects
local PROBE_UP_M, PROBE_DOWN_M = 3.0, 5.0 -- from this far above their height to this far below
local KERB_UP_M, DROP_M, PULL_SWEEP_UP_M = 0.06, 0.3, 0.6
-- A car at rest over REST_SIDE_M off your line isn't the car ahead while
-- you're over PASSING_V (live 21:1x: one parked 2.9 m left, you at 34 m/s).
local REST_SIDE_M, PASSING_V = 1.5, 8.0
local STRAIGHT_M = 100.0 -- the drive task drives straight at a point this near (0: on the road)
-- Driving flags (the game's DF_ table, same bits as GTA V): StopForPeds 0x2,
-- SwerveAroundAllCars 0x4, SteerAroundPeds 0x10, SteerAroundObjects 0x20. Not
-- StopForCars 0x1: with it they braked to 3-5 m/s whenever your own car was
-- within about 10 m, whatever speed they were asked (live 15:1x to 15:5x).
local FOLLOW_FLAGS = 0x36
local FOLLOW_LINE_EVERY = 4 -- polls: a line on how it's going
local FIRST_LINES = 6 -- and one every poll this long after they start following
-- The press: the key (settings traffic_key, T; nothing in the game or vise-mnk uses T),
-- read every frame so a quick press isn't missed between polls, or a tap of D-pad down
-- from backup.luau (police.traffic_press). D-pad right / left and F9 / F10 until
-- 0.1.0-dev.2: the game's own D-pad buttons (talk, headlights, radio) and the runner's
-- F9 (its performance panel) and F10 (its settings menu) took them too.
local PRESS_KEY: string = if type(Settings.traffic_key) == "string" and Settings.traffic_key ~= "" then string.upper(Settings.traffic_key) else "T"
local PRESS = "{tap D-pad down|press " .. PRESS_KEY .. "}"
local PRESS_CAP = "{Tap D-pad down|Press " .. PRESS_KEY .. "}"
local TARGET_BLIP = "traffic:target" -- map.luau id of the car a press would pull over
local TARGET_LINE_POLLS = 8 -- a new pick's line at most this often (4 s)
local STICKY_M = 10.0 -- the car already picked wins over one this much nearer the middle
-- Stopped, they're held by the game's halt with no end, until
-- STOP_BRINGING_VEHICLE_TO_HALT. (A wait task, TASK_VEHICLE_TEMP_ACTION -1,
-- held a car let go: 0.0 m/s 6 s after its wander task, live 13:5x.)
local HOLD_M, HOLD_MS = 2.0, -1
local RELEASED_POLLS = 120 -- a car let go isn't stopped again for 60 s
local LEAVING_LOGS = { [2] = true, [6] = true, [12] = true } -- polls after a car drives on: a line on how it's going
-- A car let go that hasn't moved (live 2026-12-11: 6 s at 0 m/s with its
-- wander task running, backup officers on foot round it): at these polls it
-- is got going again. First the wander task once more, steering round people
-- instead of waiting for them; then backing out a little first.
local UNSTICK_AT = { [4] = "again", [9] = "back", [15] = "again", [21] = "back" }
local UNSTICK_M, UNSTICK_V = 4.0, 0.5 -- at rest, and moved less than this since the last look: stuck
-- WANDER_FLAGS without stopping for cars (1) and people (2); with FOLLOW_FLAGS'
-- swerving round cars (4) and steering round people (0x10) and things (0x20).
local UNSTICK_FLAGS = 0x1040B4
local UNSTICK_BACK_MS = 1500
local LEAVING_POLLS, LEAVING_STUCK_POLLS = 12, 26 -- how long a car that drove on is watched
local GREET_M = 4.5 -- on foot this near the stopped driver: they speak
local unstick_logged = false -- a line before the first try in a session
-- Where a driver waits while you search their car: behind it on the kerb
-- side, WAIT_BACK_M behind its middle and WAIT_SIDE_M to its right (the boot
-- is searched from 2.9 m behind the middle, straight back; the user's ask
-- 2026-12-11: "they should get out and walk to the back of their car").
local WAIT_BACK_M, WAIT_SIDE_M = 4.2, 1.3
local kneeling: { [string]: boolean } = {} -- high-risk drivers held on their knees: they stay down

-- A driver out of their car on foot gets back in once nothing else holds
-- them (an ambient driver's own AI; live 2026-12-11 03:5x twice, after the
-- walk to your car ended and between high-risk commands). So their car is
-- locked while they're out, and unlocked before they're sent back to it.
-- VEHICLE::SET_VEHICLE_DOORS_LOCKED "h,i32->" and GET_VEHICLE_DOOR_LOCK_STATUS
-- "h->i32" (handlers traced 2026-12-11: only the native lock; cells: handle,
-- then the int at +0x10). Doors the search opens open all the same.
local LOCK_OUT = true -- false: their car stays unlocked
local DOORS_LOCKED, DOORS_UNLOCKED = 2, 1
local locked: { [string]: boolean } = {}
local function save_locked()
	local list = {}
	for car in locked do
		table.insert(list, Util.to_hex(car))
	end
	if #list == 0 then
		vise.storage.remove("locked_cars")
	else
		vise.storage.set("locked_cars", table.concat(list, ","))
	end
end
local function lock_car(car: string, on: boolean, why: string)
	if not LOCK_OUT or not vise.native.handle_valid(car) or on == (locked[car] == true) then
		return
	end
	local ok = pcall(vise.native.call, "VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", car, if on then DOORS_LOCKED else DOORS_UNLOCKED)
	locked[car] = if on then true else nil
	save_locked()
	local ok_s, status = pcall(vise.native.call, "VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS", "h->i32", car)
	vise.log(string.format("police_traffic: their car %s (%s): call %s, lock status read back %s", if on then "locked" else "unlocked", why,
		if ok then "ok" else "failed", if ok_s then tostring(status) else "?"))
end
-- Off duty and on a reload: every car locked for a stop is unlocked.
local function unlock_all(why: string)
	local list = vise.storage.get("locked_cars")
	if type(list) == "string" then
		for hex in string.gmatch(list, "[^,]+") do
			locked[Util.from_hex(hex)] = true
		end
	end
	for car in locked do
		if vise.native.handle_valid(car) then
			pcall(vise.native.call, "VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", car, DOORS_UNLOCKED)
		end
	end
	if next(locked) ~= nil then
		vise.log("police_traffic: unlocked the stopped cars (" .. why .. ")")
	end
	locked = {}
	save_locked()
end
local LEAVE_M = 80.0 -- drive this far from a stopped car and it drives on
local ESCAPE_M = 250.0 -- a runner this far away got away
local LINE_EVERY = 4 -- the chase line, every this many polls
local LOG_EVERY = 10 -- the chase's log line, every this many polls (5 s)
local STOLEN_ONE_IN = 8
local RUN_ONE_IN = 3 -- of the stolen ones
-- Other runners, of all drivers: wanted (1 in 6) or suspended (1 in 12), and 1
-- in 3 of those run. Half of all runners don't stop at all; the rest stop and
-- drive off when you walk up within BOLT_M.
local WANTED_RUN_ONE_IN = 18
local SUSPENDED_RUN_ONE_IN = 36
local WARRANTS = { "unpaid fines", "failure to appear", "theft", "assault", "burglary" } -- as police_duty's
local BOLT_M = 8.0
-- A runner gets the game's own flee task, from you, as the game's scripts
-- for a partner driving you away from the police give their driver
-- (drivebyplayer: TASK_FLEE_PED). The game does the driving; the flee
-- attribute keeps them in the car. (Tries 1 to 3, live 16:2x to 16:5x: a
-- drive task to a point away from you was slow, 9 to 19 m/s, and kept coming
-- to rest; "this is still really shit".)
local FLEE_TASK = 55 -- GET_SCRIPT_TASK_STATUS id
local STAY_IN_CAR = 4 -- SET_PED_FLEE_ATTRIBUTES mask: BF_DisableExitVehicle
-- A runner at rest for STUCK_POLLS (the game's flee driving didn't get it
-- free) backs out: the game's reverse-and-turn action for REVERSE_MS, left
-- and right in turn, then the flee task again. (Live 16:4x: one sat at
-- 0.0 m/s after a crash until the old at-rest rule stopped it; "they should
-- TRY to keep going".)
local STUCK_POLLS = 6
local REVERSE_MS, REVERSE_POLLS = 2000, 4
local REVERSE_LEFT, REVERSE_RIGHT = 13, 14 -- TASK_VEHICLE_TEMP_ACTION actions
-- Caught is blocked in: your car within RAM_M of them and them under
-- RAM_SPEED for RAM_POLLS, long enough for one try at backing out and going
-- again. A poll not blocked takes one off the count (a wriggle doesn't start
-- it again). Live 16:2x with 3 m/s for 2 polls: one gave up at 2.3 m/s after
-- a bump ("cars give up way too easy").
local RAM_M, RAM_SPEED, RAM_POLLS = 8.0, 2.0, 10
-- Or the car is finished: WRECK_TRIES tries in a row with no speed over
-- FREE_SPEED since the first, and at rest again.
local WRECK_TRIES, FREE_SPEED = 4, 5.0
-- A runner drives as well as the game lets a driver (ability 1, 0 to 1), half as
-- hard (aggressiveness RUN_AGGRESSION), in a car with RUN_BOOST percent more top
-- speed (the game takes -99 to 100), back to 0 when the chase ends.
local RUN_BOOST = 10.0 -- (25 until 2026-12-15: wild at speed)
local RUN_AGGRESSION = 0.5 -- the driver's aggressiveness on the run (1.0 until 2026-12-15)
local EXPIRED_ONE_IN = 8
local SUSPENDED_ONE_IN = 12
local HIGH_RISK = true -- false: stolen cars and caught runners are ordinary walk-up stops
local DRIVE_SPEED = 15.0
local WANDER_FLAGS = 0x104083 -- the game's normal careful driving
local POLICE_CLASS = 18
local NOT_ROAD_CLASSES = { [13] = true, [14] = true, [15] = true, [16] = true, [21] = true }
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT: the vehicle type
local AFK_SEARCH_M = 300.0 -- AFK runs only: the save spot is off the main roads
local KEEP_S = 300.0
local DRIVE_TASK, LEAVE_TASK, WANDER_TASK = 204, 53, 207 -- GET_SCRIPT_TASK_STATUS ids (far cars ignore tasks)
local OUT_RETRY, OUT_GIVE_UP = 14, 30 -- polls: give the leave task again, then they stay seated
-- Out of the seat, they're only out once their leave task has ended (it closes
-- the door behind them): a task given before that cut it short, and they went
-- back to the door (live 2026-12-11, "they tried the door"). At most this many
-- polls past the seat.
local OUT_SETTLE_POLLS = 6
local OWNERS = { "Maria Delgado", "Tyrone Banks", "Ashley Moreno", "Kevin Tran", "Denise Holloway",
	"Luis Ortega", "Brittany Shaw", "Marcus Webb", "Gloria Reyes", "Dale Whitaker" }

local function log(message: string)
	vise.log("police_traffic: " .. message)
end

-- A log line before each of the chase's one-off native calls (its start and
-- its end), so a hang shows which call it was. Nothing every poll: the chase
-- line (LINE_EVERY) says how it goes, and VISE drops lines after a burst.
local function step(what: string)
	log("step: " .. what)
end

local warned: { [string]: boolean } = {}
local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
	local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
	if not ok then
		if not warned[name] then
			warned[name] = true
			log(name .. " failed: " .. tostring(a))
		end
		return false, nil, nil, nil
	end
	return true, a, b, c
end

local to_hex, from_hex = Util.to_hex, Util.from_hex
local hud = Hud.new(call, log, vise)
local function status_text(t: string)
	vise.events.emit("police.line", { text = t })
end
-- The duty kit (feature 6): the uniform on duty, own clothes off duty.
local kit = Kit.new({ call = call, log = log, status = status_text, vise = vise })
local patrol = Patrol.new({ call = call, log = log, status = status_text, vise = vise })

type Stop = {
	car: string,
	driver: string,
	armed: boolean?, -- a runner with a gun (pursuit_brain: shoots back)
	shooters: { string }?, -- armed passengers (a robbery's crew in the getaway)
	state: string, -- pulling, settling (a poll before the halt), following, stopping (after a confirm), stopped, running, giving_up, out
	polls: number,
	left: number?, -- out: polls since they left the seat
	still: number,
	rest: number, -- polls you have both been at rest while following
	rammed: number, -- running: the blocked-in count
	reversing: number, -- running: polls left of backing out
	tries: number, -- running: tries at backing out in a row
	boosted: boolean, -- their car's top speed is turned up
	run_why: string?, -- stolen, wanted, suspended: why they run (nil: they don't)
	bolt: boolean, -- stops first, drives off when you walk up
	halted: boolean,
	plate: string,
	radar_reading: string?,
	speeding: any?,
	radared: boolean?,
	stolen: boolean,
	warrant: string?, -- what a wanted driver is wanted for
	licence: string?, -- valid, expired, suspended: rolled at the first check
	licence_preset: string?, -- what that check will say (the plate reader read it off the owner)
	owner: string?,
	leave_m: number, -- this far away and the stop ends (farther for a far AFK pick)
	lead: string?, -- your car (nil: an AFK pick, stopped where it is)
	ox: number, oy: number, -- pulling over: where they began to pull in
	aim: number, in_m: number, pull_m: number, -- that far right of their line, by that far on; the spot
	slow_polls: number, -- pulling over: on the road at most this long
	side: number, -- following: their offset right of your line, kept
	dx: number, dy: number, -- following: your way, smoothed
	mode: string, -- following: driving, stopping (a stopping task given); pulling: slowing, lane, in, along
	asked: number, -- following: the speed they were last asked for
	lights: boolean, -- following: your lights were on last poll
	since: number, -- following: the poll they began following
	waited: number, -- stopping: polls since the confirm
	settled: boolean, -- stopping: a task at their own spot given
	tasked: boolean, -- driving: a follow task given since the last stop
	parking: boolean, -- stopping: on their way to your line in front of you
	road: boolean, -- driving: that task drives on the road
	off_road: boolean, -- you slowed or led them aside: straight at the point from now on
	ux: number, uy: number, gx: number, gy: number, gv: number, -- that task's way, point and speed
	note: string, -- following: how it's going, for the log
	why: string, -- stopping: what confirmed it
	z: number,
	risk: string?, -- a high-risk stop: "pending" or "caught" (starts at the next poll), "on"
	top: number?, -- a runner: the car's top speed as the game estimates it, m/s
	engine_off: boolean?, -- a high-risk stop turned the engine off for good: on again before they drive
	greeted: boolean?, -- they've said their first words to you at the window
	pursuit: boolean?, -- police.pursuit was sent with on = true and not yet with on = false
	peak: number?, -- a runner: the fastest seen
	chase: any?, -- a runner: lib/viduty/pursuit.luau's own (how they drive, which way, how it ends)
	bailing: number?, -- a runner getting out to run on foot: polls since
	gave: number?, -- a runner who gave up: the poll they did
	end_how: string?, -- how the chase ended, for police.pursuit off
	known_owner: string?, -- the police computer's owner for this plate
}

type Leaving = { car: string, driver: string, plate: string, polls: number, x: number, y: number, kicks: number, back: number,
	lx: number, ly: number } -- lx, ly: where it was at the last look for a stuck car

local on_duty = false
local stop: Stop? = nil
local plate_known: any = nil -- police.plate_known, answered during police.plate_ask
local suspect_cars: { [string]: { person: string, stolen: boolean?, run: any, charge: string?, licence: string?, armed: boolean?,
	shooters: { string }? } } = {} -- police.suspect_car
-- High-risk stops (lib/viduty/highrisk.luau): made once run() exists. The
-- plate run, for a stolen car's high-risk stop: plate() once it exists.
local hr: any = nil
local plate_check = function(_s: Stop) end
local siren_was = false
local in_police_car = false -- last poll: in a police car (getting in with the lights on stops nobody)
local polls_now = 0
local released: { [string]: number } = {} -- car -> the poll it may be stopped again
local leaving: Leaving? = nil
local pending: { { event: string, p: any } } = {}
local id_answer: { text: string, name: string? }? = nil
local press: { confirm: string?, end_stop: string? } = {} -- a press since the last poll (T, or a tap of D-pad down; D-pad left ends a stop)
local target: string? = nil -- the car a press would pull over (lights on, no stop)
local target_line = -100 -- the poll its line was last shown
local wants_was: string? = nil -- police.traffic_wants, as last sent
local my_car: string? = nil -- the police car you're in (last poll)

local function position(entity: string): (number?, number?, number?)
	local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
	if ok and type(x) == "number" then
		return x, y, z
	end
	return nil, nil, nil
end

local function forward(entity: string): (number?, number?)
	local ok, x, y = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", entity)
	if ok and type(x) == "number" and type(y) == "number" then
		local len = math.sqrt(x * x + y * y)
		if len > 0.001 then
			return x / len, y / len
		end
	end
	return nil, nil
end

local function task_status(person: string, task: number): string
	local ok, status = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", person, task, false)
	return if ok then tostring(status) else "?"
end

local function read_speed(entity: string): number?
	local ok, s = call("ENTITY::GET_ENTITY_SPEED", "h->f32", entity)
	return if ok and type(s) == "number" then s else nil
end

local function speed(entity: string): number
	return read_speed(entity) or 0
end

local function radar_reading(car: string): string?
	if Settings.traffic_radar ~= true then
		return nil
	end
	return Radar.format(read_speed(car), Settings.traffic_radar_metric == true)
end

local function player_ped(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and vise.native.handle_valid(ped) then
		return ped
	end
	return nil
end

local radio = Radio.new(call, log, vise, player_ped)

-- The game's crime name for the dispatcher's call-out on this stop, nil when none fits.
local function crime_of(s: Stop): string?
	if s.stolen then
		return "crime_theft_vehicle"
	elseif s.warrant == "assault" then
		return "crime_assault"
	elseif s.warrant == "theft" or s.warrant == "burglary" then
		return "crime_robbery"
	end
	return nil
end

local function seated(person: string): boolean
	local ok, yes = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", person, false, true, false)
	return ok and yes == true
end

local function distance(a: string, b: string): number?
	local ax, ay, az = position(a)
	local bx, by, bz = position(b)
	if ax == nil or ay == nil or az == nil or bx == nil or by == nil or bz == nil then
		return nil
	end
	return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2 + (az - bz) ^ 2)
end

-- Events only the mod's own parts send take none of VISE's 64 subscriptions (bus.luau listen_local).
local on_local = vise.events.on_local or vise.events.on

-- Car search, drink-driving and walking back to the car (lib/viduty/roadside.luau).
local charges_answer = ""
on_local("police.charges", function(p: any)
	if type(p) == "table" and type(p.charges) == "string" then
		charges_answer = p.charges
	end
end)
local roadside = Roadside.new({
	call = call,
	log = log,
	vise = vise,
	seated = seated,
	near = distance,
	status = status_text,
	position = position,
	forward = forward,
	me = player_ped,
	storage = vise.storage,
	-- short: the notice is a card (its two lines hold only that), the body in the tip box.
	notify = function(title: string, body: string, short: string?)
		vise.events.emit("police.notify", { title = title, body = body, kind = if short ~= nil then "call" else nil, short = short })
	end,
	say = function(line: string)
		radio.say(line, nil)
	end,
	-- They go and wait at the back of their car while you search it (police_duty
	-- walks them there and holds them). False: they're held kneeling, or the
	-- car's place can't be read.
	wait = function(driver: string, car: string): boolean
		if kneeling[driver] then
			return false
		end
		local x, y, z = position(car)
		local fx, fy = forward(car)
		if x == nil or y == nil or z == nil or fx == nil or fy == nil then
			return false
		end
		local wx, wy = x - fx * WAIT_BACK_M + fy * WAIT_SIDE_M, y - fy * WAIT_BACK_M - fx * WAIT_SIDE_M
		vise.events.emit("police.wait_at", { person = to_hex(driver), at = to_hex(car), x = wx, y = wy, z = z })
		log(string.format("the driver is sent to wait at the back of their car, kerb side (%.1f m behind it, %.1f m to its right)",
			WAIT_BACK_M, WAIT_SIDE_M))
		return true
	end,
	-- Sobriety tests: police_duty leaves them be (no stand-still, no sending back) this long.
	busy = function(driver: string, ms: number)
		vise.events.emit("police.busy", { person = to_hex(driver), ms = ms })
	end,
	-- Their talk list stays away while you search round the car.
	hold = function(driver: string)
		vise.events.emit("police.talk_hold", { person = to_hex(driver) })
	end,
	-- Something serious comes out of the car and they run: police_duty's resist.
	resist = function(driver: string, how: string)
		vise.events.emit("police.resist_now", { person = to_hex(driver), how = how })
	end,
	charge = function(person: string, what: string)
		vise.events.emit("police.charge", { person = to_hex(person), what = what })
	end,
	charges = function(person: string): string
		charges_answer = ""
		vise.events.emit("police.charges_ask", { person = to_hex(person) })
		return charges_answer
	end,
	-- Their car is locked while they're out of it, unlocked to go back.
	lock = function(car: string, on: boolean, why: string)
		lock_car(car, on, why)
	end,
	drive_on = function(driver: string, car: string, plate: string)
		lock_car(car, false, "they drive on")
		released[car] = polls_now + RELEASED_POLLS
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", driver, false)
		call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", driver, car, DRIVE_SPEED, WANDER_FLAGS, false)
		-- Watched like any car that drives on: one that stays put is got going.
		local x, y = position(car)
		if x ~= nil and y ~= nil then
			leaving = { car = car, driver = driver, plate = plate, polls = 0, x = x, y = y, kicks = 0, back = 0, lx = x, ly = y }
		end
	end,
})
require("viduty/hub").roadside = roadside -- conversations read and set a driver's stop record (convo.luau)

-- The vehicles within r of a point: the game's entity list in an itemset,
-- made and destroyed within this call (as for people elsewhere).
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
				if ok_car and vise.native.handle_valid(car) then
					table.insert(list, car)
				end
			end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return list
end

-- Your patrol car (police.patrol_car) counts as police even when the game
-- doesn't count it (Key Lento's white car, 2026-12-11).
local patrol_hex: string? = nil
local function is_police_car(car: string): boolean
	if patrol_hex ~= nil and to_hex(car) == patrol_hex then
		return true
	end
	local ok, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
	if ok and law == true then
		return true
	end
	local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
	return ok_c and class == POLICE_CLASS
end

-- A person driving a road car that isn't police, or nil and why not.
local function stoppable_driver(car: string, me: string): (string?, string?)
	if is_police_car(car) then
		return nil, "police"
	end
	local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
	if not ok_c or NOT_ROAD_CLASSES[class] then
		return nil, "not a road car"
	end
	local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
	if not ok_d or not vise.native.handle_valid(driver) or driver == me then
		return nil, "no driver"
	end
	local ok_h, human = call("PED::IS_PED_HUMAN", "h->b", driver)
	local ok_dead, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", driver)
	if not ok_h or human ~= true or not ok_dead or dead == true then
		return nil, "no living driver"
	end
	return driver, nil
end

-- A DUI checkpoint where you stand (checkpoint.luau): its cones, the car held at the line.
local checkpoint = Checkpoint.new({ call = call, log = log, vise = vise, line = status_text, position = position,
	seated = seated, cars_near = cars_near,
	driver_of = function(car: string, me: string): string?
		local driver = stoppable_driver(car, me)
		return driver
	end,
	emit = function(name: string, p: any) vise.events.emit(name, p) end })

-- The car ahead of yours: in front, going your way, in your lane before the
-- nearest. Third: where the cars in front are and why each isn't it (the
-- nearest three), for the log.
local function car_ahead(me: string, mine: string, prefer: string?): (string?, string?, string)
	local x, y, z = position(mine)
	local fx, fy = forward(mine)
	if x == nil or y == nil or z == nil or fx == nil or fy == nil then
		return nil, nil, "your car has no position"
	end
	local best, best_driver, best_score = nil, nil, math.huge
	local fast = speed(mine) > PASSING_V
	local others: { { d: number, text: string } } = {}
	for _, car in cars_near(x + fx * AHEAD_M, y + fy * AHEAD_M, z, SCAN_M) do
		local cx, cy = position(car)
		local tx, ty = forward(car)
		if car ~= mine and cx ~= nil and cy ~= nil and tx ~= nil and ty ~= nil then
			local dx, dy = cx - x, cy - y
			local d = math.sqrt(dx * dx + dy * dy)
			local along = dx * fx + dy * fy
			local lat = dx * fy - dy * fx -- right of your line
			if along > 1 then
				local driver, why = nil, nil
				if d >= PICK_M then
					why = "too far"
				elseif along / d <= FRONT_DOT or math.abs(lat) > SIDE_PICK_M + SIDE_PICK_SLOPE * along then
					why = "too far to the side"
				elseif tx * fx + ty * fy <= SAME_WAY_DOT then
					why = "not going your way"
				elseif fast and math.abs(lat) > REST_SIDE_M and speed(car) < HOLD_BELOW then
					why = "at rest beside your lane"
				elseif (released[car] or 0) > polls_now then
					why = "stopped a moment ago"
				else
					driver, why = stoppable_driver(car, me)
				end
				local score = along + LANE_WEIGHT * math.abs(lat) - (if car == prefer then STICKY_M else 0)
				if driver ~= nil and score < best_score then
					best, best_driver, best_score = car, driver, score
				end
				table.insert(others, { d = d, text = string.format("%.0f m ahead, %.1f m %s: %s", along, math.abs(lat),
					if lat < 0 then "left" else "right", why or "can be stopped") })
			end
		end
	end
	table.sort(others, function(a, b)
		return a.d < b.d
	end)
	local texts = {}
	for i = 1, math.min(#others, 3) do
		table.insert(texts, others[i].text)
	end
	return best, best_driver, if #texts == 0 then "no car in front within 90 m" else table.concat(texts, "; ")
end

-- AFK runs: the nearest moving car with a driver, any direction.
local function passing_car(me: string): (string?, string?)
	local x, y, z = position(me)
	if x == nil or y == nil or z == nil then
		return nil, nil
	end
	local best, best_driver, best_d = nil, nil, AFK_SEARCH_M
	local cars = cars_near(x, y, z, AFK_SEARCH_M)
	local moving, driven = 0, 0
	for _, car in cars do
		local cx, cy, cz = position(car)
		if cx ~= nil and cy ~= nil and cz ~= nil and speed(car) > 2 and (released[car] or 0) <= polls_now then
			moving += 1
			local d = math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2 + (cz - z) ^ 2)
			local driver = stoppable_driver(car, me)
			if driver == nil and moving <= 5 then
				local _, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
				local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
				local _, seat_m1 = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
				local _, seat_0 = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, 0)
				local _, human = call("PED::IS_PED_HUMAN", "h->b", seat_m1)
				log(string.format("AFK: moving vehicle %d m: class %s, law %s, seat -1 %s (human %s), seat 0 %s", math.floor(d),
					tostring(class), tostring(law), tostring(vise.native.handle_valid(seat_m1)), tostring(human),
					tostring(vise.native.handle_valid(seat_0))))
			end
			if driver ~= nil then
				driven += 1
				if d < best_d then
					best, best_driver, best_d = car, driver, d
				end
			end
		end
	end
	log(string.format("AFK: %d vehicle(s) within %d m, %d moving, %d of those with someone to stop", #cars, AFK_SEARCH_M, moving, driven))
	return best, best_driver
end

-- A plate made from the car's handle (no native gives the real one): the
-- same car shows the same plate for the whole stop.
local make_plate = Util.plate_for

local function id_of(person: string): (string?, string?)
	id_answer = nil
	vise.events.emit("police.id_ask", { person = to_hex(person) })
	local a = id_answer
	id_answer = nil
	if a == nil then
		return nil, nil
	end
	return a.text, a.name
end

local function charge(person: string, what: string)
	vise.events.emit("police.charge", { person = to_hex(person), what = what })
end

-- The hold on a stopped car: the game's halt, with no end.
local function hold(s: Stop)
	if s.halted then
		call("VEHICLE::STOP_BRINGING_VEHICLE_TO_HALT", "h->", s.car)
	end
	call("VEHICLE::_BRING_VEHICLE_TO_HALT_MS", "h,f32,i32,b,b->", s.car, HOLD_M, HOLD_MS, false, false)
	s.halted = true
end

-- Ends the hold (or the 60 s halt).
local function unhold(s: Stop)
	if s.halted then
		s.halted = false
		if vise.native.handle_valid(s.car) then
			call("VEHICLE::STOP_BRINGING_VEHICLE_TO_HALT", "h->", s.car)
		end
	end
end

local function drive_on(s: Stop)
	unhold(s)
	released[s.car] = polls_now + RELEASED_POLLS
	if vise.native.handle_valid(s.driver) and seated(s.driver) and vise.native.handle_valid(s.car) then
		if s.engine_off then
			s.engine_off = false
			call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", s.car, true, true, false)
		end
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", s.driver, false)
		call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", s.driver, s.car, DRIVE_SPEED, WANDER_FLAGS, false)
		local x, y = position(s.car)
		if x ~= nil and y ~= nil then
			leaving = { car = s.car, driver = s.driver, plate = s.plate, polls = 0, x = x, y = y, kicks = 0, back = 0, lx = x, ly = y }
		end
	end
end

-- A line at LEAVING_LOGS polls after a car drives on: how fast, how far.
local function leaving_tick()
	local l = leaving
	if l == nil then
		return
	end
	l.polls += 1
	if not vise.native.handle_valid(l.car) then
		leaving = nil
		return
	end
	if LEAVING_LOGS[l.polls] then
		local x, y = position(l.car)
		local moved = if x ~= nil and y ~= nil then math.sqrt((x - l.x) ^ 2 + (y - l.y) ^ 2) else -1
		local ok_h, halting = call("VEHICLE::IS_VEHICLE_BEING_BROUGHT_TO_HALT", "h->b", l.car)
		log(string.format("driving off (%s): after %.1f s %.1f m/s, %.1f m from where it stood, driver seated %s, wander task %s, halt %s",
			l.plate, l.polls * POLL_MS / 1000, speed(l.car), moved, tostring(seated(l.driver)),
			task_status(l.driver, WANDER_TASK), if ok_h then tostring(halting) else "?"))
	end
	-- Backed out a little: forwards again.
	if l.back > 0 then
		l.back -= 1
		if l.back == 0 and seated(l.driver) then
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", l.driver, l.car, DRIVE_SPEED, UNSTICK_FLAGS, false)
		end
	end
	local how = UNSTICK_AT[l.polls]
	if how ~= nil and l.back == 0 and seated(l.driver) then
		local x, y = position(l.car)
		local moved = if x ~= nil and y ~= nil then math.sqrt((x - l.lx) ^ 2 + (y - l.ly) ^ 2) else 99
		local v = speed(l.car)
		l.lx, l.ly = x or l.lx, y or l.ly
		if moved < UNSTICK_M and v < UNSTICK_V then
			l.kicks += 1
			if not unstick_logged then
				unstick_logged = true
				log("driving off: first try at getting a car going (engine read, hold off, engine on, task)")
			end
			local ok_e, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", l.car)
			call("VEHICLE::STOP_BRINGING_VEHICLE_TO_HALT", "h->", l.car)
			call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", l.car, true, true, false)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", l.driver, false)
			if how == "back" then
				call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", l.driver, l.car, if l.kicks % 2 == 0 then REVERSE_LEFT else REVERSE_RIGHT,
					UNSTICK_BACK_MS)
				l.back = 4
			else
				call("TASK::CLEAR_PED_TASKS", "h,b->", l.driver, false)
				call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", l.driver, l.car, DRIVE_SPEED, UNSTICK_FLAGS, false)
			end
			log(string.format("driving off (%s): still there after %.1f s (%.1f m, %.1f m/s, engine running %s, wander task %s): %s (try %d)",
				l.plate, l.polls * POLL_MS / 1000, moved, v, if ok_e then tostring(running) else "?", task_status(l.driver, WANDER_TASK),
				if how == "back" then "backing out a little first" else "the drive-off task again, steering round people", l.kicks))
		elseif l.kicks > 0 then
			-- Under way: the game's normal careful driving again.
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", l.driver, l.car, DRIVE_SPEED, WANDER_FLAGS, false)
			log(string.format("driving off (%s): moving after try %d (%.1f m, %.1f m/s)", l.plate, l.kicks, moved, v))
			l.kicks = -1 -- said once
		end
	end
	if l.polls >= (if l.kicks > 0 then LEAVING_STUCK_POLLS else LEAVING_POLLS) then
		leaving = nil
	end
end

-- Car pursuits (lib/viduty/pursuit.luau): the driving, the calls, the endings, the search.
local resume_chase: (Stop) -> boolean = function(_s: Stop): boolean
	return false
end
-- Backup units where they are (backup.luau's police.unit, every poll): the pursuit brain
-- turns away from one ahead.
local unit_spots: { [string]: { x: number, y: number, at: number } } = {}
on_local("police.unit", function(p: any)
	if type(p) ~= "table" or type(p.name) ~= "string" then
		return
	end
	if p.status == "gone" or type(p.x) ~= "number" or type(p.y) ~= "number" then
		unit_spots[p.name] = nil
	else
		unit_spots[p.name] = { x = p.x, y = p.y, at = polls_now }
	end
end)

local pursuit = Pursuit.new({
	units = function(): { any }
		local list = {}
		for name, u in unit_spots do
			if polls_now - u.at <= 6 then
				table.insert(list, u)
			else
				unit_spots[name] = nil
			end
		end
		return list
	end,
	call = call,
	log = log,
	status = status_text,
	position = position,
	speed = speed,
	seated = seated,
	distance = distance,
	task_status = task_status,
	vise = vise,
	radio = radio,
	crime_of = crime_of,
	to_hex = to_hex,
	wander_flags = WANDER_FLAGS,
	stream = Roadside.stream,
	resume = function(s: any): boolean
		return resume_chase(s)
	end,
	released = function(s: any)
		released[s.car] = polls_now + RELEASED_POLLS
	end,
})

-- The chase is over: the car's top speed and the driver's leave to get out, back.
local function unboost(s: Stop)
	pursuit.stop(s)
	if s.pursuit then
		-- For the backup part: its units stop chasing this car.
		s.pursuit = false
		vise.events.emit("police.pursuit", { person = to_hex(s.driver), car = to_hex(s.car), on = false, plate = s.plate,
			how = s.end_how or "caught" })
	end
	if s.boosted then
		s.boosted = false
		step("top speed back")
		call("VEHICLE::MODIFY_VEHICLE_TOP_SPEED", "h,f32->", s.car, 0.0)
		step("stay-in-car attribute off")
		call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", s.driver, STAY_IN_CAR, false)
		step("chase settings cleared")
	end
end

local function end_stop(why: string)
	local s = stop
	if s == nil then
		return
	end
	stop = nil
	if hr ~= nil then
		hr.stop(why)
	end
	if s.pursuit and s.end_how == nil then
		s.end_how = if why == "off duty" then "off duty" elseif string.find(why, "gone", 1, true) ~= nil then "lost" else "caught"
	end
	unhold(s)
	unboost(s)
	if s.state == "stopped" then
		vise.events.emit("police.driver", { person = to_hex(s.driver), on = false })
	end
	vise.events.emit("police.stop_over", { person = to_hex(s.driver), why = why }) -- viDuty's own screens
	log("the stop ended: " .. why)
end

local function stopped(s: Stop, again: boolean?, gave_up: boolean?)
	s.state = "stopped"
	s.still = 0
	hold(s)
	if not again then
		vise.events.emit("police.pulled_over", { person = to_hex(s.driver), car = to_hex(s.car), plate = s.plate,
			model = radio.describe(s.car), radar = s.radar_reading })
	end
	vise.events.emit("police.driver", { person = to_hex(s.driver), on = true, speeding = s.speeding, car = to_hex(s.car) })
	if again then
		return
	end
	if HIGH_RISK and (s.stolen or s.run_why ~= nil) then
		-- A stolen car, or a driver who ran: commands from a distance.
		s.risk = if gave_up then "caught" else "pending"
	end
	status_text(if gave_up then "They've given up. Walk up and press Interact on the driver."
		elseif s.lead ~= nil then "They've stopped. Walk up and press Interact on the driver, or " .. PRESS .. " in your car to lead them to another spot."
		else "They've stopped. Walk up and press Interact on the driver.")
	local drove = if s.risk == nil and not gave_up then roadside.drove(s.driver) else nil
	if drove ~= nil then
		status_text(drove)
	end
	local me = player_ped()
	log(string.format("the car stopped (plate %s%s; %d m from you)", s.plate, if s.stolen then ", stolen" else "",
		math.floor(if me ~= nil then distance(me, s.car) or -1 else -1)))
end

local function flee_task(s: Stop, me: string)
	-- The brain drives to its escape point instead (pursuit.luau), when it's on.
	if pursuit.drive_task(s, me) then
		return
	end
	step("flee task")
	call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", s.driver, me, 0, 0)
	step("flee task given")
	if s.chase ~= nil then
		s.chase.last_tune = nil -- a new task: pursuit.luau turns its driving up again at once
	end
end

-- note: what just happened, in place of "They're driving off!" (one line shows at a time).
-- again: a runner you lost and found again (no new charge; the dispatcher's update).
local function run(s: Stop, bolted: boolean, note: string?, again: boolean?)
	if hr ~= nil then
		hr.stop("they're running") -- its prompt goes (a walk-up bolter)
	end
	if s.engine_off then
		s.engine_off = false
		call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", s.car, true, true, false)
	end
	s.state = "running"
	s.polls = 0
	s.still = 0
	s.rammed = 0
	s.reversing = 0
	s.tries = 0
	s.bailing = nil
	step("run: events blocked")
	call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", s.driver, true)
	step("run: stay-in-car attribute on")
	call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", s.driver, STAY_IN_CAR, true)
	step("run: driver ability")
	call("PED::SET_DRIVER_ABILITY", "h,f32->", s.driver, 1.0)
	step("run: driver aggressiveness")
	call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", s.driver, RUN_AGGRESSION)
	step("run: top speed up")
	call("VEHICLE::MODIFY_VEHICLE_TOP_SPEED", "h,f32->", s.car, RUN_BOOST)
	s.boosted = true
	local me = player_ped()
	if me ~= nil then
		pursuit.start(s, me, again) -- (first: the brain's driver, if it's on, before the drive task)
		flee_task(s, me)
	end
	if not again then
		charge(s.driver, "evading police")
		roadside.learned(s.driver, "evaded")
	end
	-- For the backup part: its units join the chase until this is sent with on = false.
	s.pursuit = true
	s.end_how = nil
	vise.events.emit("police.pursuit", { person = to_hex(s.driver), car = to_hex(s.car), on = true, plate = s.plate })
	status_text((if note ~= nil then note elseif bolted then "They're driving off!" else "The car isn't stopping!")
		.. " Chase it and block the car in until they give up.")
	radio.say("chase_start", s.driver)
	if again then
		radio.dispatch({ pursuit.clip("found", "update") :: string }, radio.after_you)
	else
		radio.pursuit(s.car, function()
			radio.report("street", s.car, s.driver, crime_of(s))
		end)
	end
	step("run: the car's top speed estimate")
	local ok_top, top = call("VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED", "h->f32", s.car)
	s.top = if ok_top and type(top) == "number" then top else nil
	log(string.format("a car is running (%s; %s; %s, top speed %s m/s with the chase's +%d%%)", tostring(s.run_why),
		if bolted then "drove off" else "never stopped", radio.describe(s.car) or "car unknown",
		if s.top ~= nil then string.format("%.1f", s.top) else "?", RUN_BOOST))
end

-- A runner done with the car (a wreck, or it got nowhere): out, to run on foot.
-- TASK_LEAVE_ANY_VEHICLE flags: DontWaitForCarToStop (bit 4) and DontCloseDoor
-- (bit 5) in the game's enter/exit flag table.
local BAIL_FLAGS = 48
local BAIL_RETRY, BAIL_GIVE_UP = 6, 12 -- polls: the leave task again, then they stay where they are
local BAIL_STOP_M = 8.0 -- a hard stop first: live (10:0x) a driver told out at 11 m/s stayed in for 6 s
local function bail(s: Stop, why: string)
	s.end_how = "driver out"
	unboost(s) -- the stay-in-car attribute off first
	step("bail: brake, then leave task")
	-- Their driving task goes first (a halt over a running task leaves the car stuck), then the
	-- car is braked to a stop as the getaway does, and they get out while it's still rolling.
	call("TASK::CLEAR_PED_TASKS", "h,b->", s.driver, false)
	call("VEHICLE::_BRING_VEHICLE_TO_HALT_MS", "h,f32,i32,b,b->", s.car, BAIL_STOP_M, HOLD_MS, false, false)
	call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", s.driver, 0, BAIL_FLAGS)
	s.bailing = 0
	status_text(why .. " They're getting out to run!")
	local clip = if string.find(why, "wrecked", 1, true) ~= nil then pursuit.clip("crashed") else nil
	if clip ~= nil then
		radio.dispatch({ clip }, 0)
	end
	log(string.format("the runner bails out (%s) %.1f s into the chase", why, s.polls * POLL_MS / 1000))
end

-- Caught in the car: blocked in, a wreck they stay in, or one that got nowhere.
local function caught(s: Stop, why: string, line: string?)
	log(string.format("the runner is caught (%s; %.1f s into the chase)", why, s.polls * POLL_MS / 1000))
	-- Their task goes first: a halt over a running one leaves the car stuck later.
	step("clearing the runner's tasks")
	call("TASK::CLEAR_PED_TASKS", "h,b->", s.driver, false)
	unboost(s)
	stopped(s, false, true)
	if line ~= nil then
		status_text(line)
	end
	radio.say("caught", s.driver)
	radio.dispatch({ if line ~= nil and string.find(line, "wrecked", 1, true) ~= nil then pursuit.clip("crashed", "caught") :: string
		else "caught" }, radio.after_you)
end

-- They've had enough: they brake and pull over, then it's a stop (high-risk).
local GIVE_UP_STOP_M, GIVE_UP_POLLS = 30.0, 20
local function give_up(s: Stop)
	s.end_how = "gave up"
	step("give up: clearing tasks")
	call("TASK::CLEAR_PED_TASKS", "h,b->", s.driver, false)
	unboost(s)
	call("VEHICLE::_BRING_VEHICLE_TO_HALT_MS", "h,f32,i32,b,b->", s.car, GIVE_UP_STOP_M, HOLD_MS, false, false)
	s.halted = true
	s.state = "giving_up"
	s.gave = s.polls
	status_text("They've had enough: they're pulling over.")
	local clip = pursuit.clip("gave_up")
	if clip ~= nil then
		radio.dispatch({ clip }, 0)
	end
end

-- A runner you lost, seen again: the chase is back on (not while another stop is).
resume_chase = function(s: Stop): boolean
	if stop ~= nil or not on_duty or not vise.native.handle_valid(s.car) or not seated(s.driver) then
		return false
	end
	stop = s
	run(s, false, "There they are!", true)
	return true
end

hr = HighRisk.new({
	call = call,
	log = log,
	status = status_text,
	position = position,
	seated = seated,
	distance = distance,
	vise = vise,
	storage = vise.storage,
	stream = Roadside.stream,
	-- Their car is locked while they're out of it.
	lock = function(car: string, on: boolean, why: string)
		lock_car(car, on, why)
	end,
	-- They step out: the halt hold ends, and their rows are the ones on foot.
	release_car = function()
		local s = stop
		if s ~= nil then
			unhold(s)
			s.state = "risk"
			vise.events.emit("police.driver", { person = to_hex(s.driver), on = false })
		end
	end,
	-- They floor it: police_duty lets go of them first, as for a walk-up bolter.
	bolt = function(note: string?)
		local s = stop
		if s ~= nil then
			vise.events.emit("police.drop", { person = to_hex(s.driver) })
			vise.events.emit("police.driver", { person = to_hex(s.driver), on = false })
			unhold(s)
			run(s, true, note)
		end
	end,
	finish = function(why: string)
		end_stop(why)
	end,
	-- Down on their knees: police_duty takes them as stopped, kneeling.
	kneel = function(driver: string)
		kneeling[driver] = true
		vise.events.emit("police.out_of_car", { person = to_hex(driver), kneel = true })
	end,
	-- They run or fight once out: police_duty's resist module takes over.
	resist = function(driver: string, how: string)
		roadside.stay_away(driver) -- police_duty says released: no walk back to the car
		vise.events.emit("police.resist_now", { person = to_hex(driver), how = how })
	end,
	say = function(line: string, by: string?)
		if by ~= nil then
			-- An officer gives the command: their voice (backup.luau).
			vise.events.emit("police.officer_say", { by = to_hex(by), line = line })
		else
			radio.say(line, nil)
		end
	end,
	-- Their talk list while the commands run (nil: the usual rows again).
	rows = function(driver: string, rows: { any }?)
		vise.events.emit("police.rows", { person = to_hex(driver), rows = rows })
	end,
	on_foot = function(me: string): boolean
		return not seated(me)
	end,
	-- "Deal with them as a normal stop": seated, the stop goes on as any
	-- other; out of the car, they're taken as ordered out.
	call_off = function()
		local s = stop
		if s == nil then
			return
		end
		if s.state == "risk" then
			local driver = s.driver
			vise.events.emit("police.out_of_car", { person = to_hex(driver) })
			end_stop("the driver is out")
			roadside.out(driver)
		else
			-- One line shows at a time: their first words go with it.
			s.greeted = true
			local greeting = roadside.greet(s.driver)
			status_text("A normal stop from here: Interact on the driver." .. (if greeting ~= nil then " Driver: " .. greeting else ""))
		end
	end,
	engine_off = function()
		local s = stop
		if s ~= nil then
			s.engine_off = true
		end
	end,
	-- For the backup part: its officers on scene cover the car while this runs.
	cover = function(on: boolean, driver: string, car: string)
		vise.events.emit("police.high_risk", { person = to_hex(driver), car = to_hex(car), on = on })
	end,
	card = function(title: string, short: string, body: string)
		if vise.events.emit("police.notify", { title = title, body = body, kind = "call", short = short }) == 0 then
			status_text(body)
		end
	end,
})

local function drive_to(s: Stop, x: number, y: number, v: number, stop_m: number, straight_m: number)
	call("TASK::TASK_VEHICLE_DRIVE_TO_COORD", "h,h,v3,f32,i32,u32,i32,f32,f32->", s.driver, s.car, x, y, s.z,
		v, 0, 0, FOLLOW_FLAGS, stop_m, straight_m)
end

-- A task that brings them to a stop on their own way (see STOPPING_M); at
-- their own spot if they've already stopped, so it ends at once.
local function stop_task(s: Stop)
	local cx, cy, cz = position(s.car)
	local fx, fy = forward(s.car)
	if cx == nil or cy == nil or cz == nil or fx == nil or fy == nil then
		return
	end
	local v = speed(s.car)
	local ahead = if v < HOLD_BELOW then 0 else math.max(STOP_MIN_M, v * v / (2 * BRAKE))
	s.z = cz
	drive_to(s, cx + fx * ahead, cy + fy * ahead, math.max(v, HOLD_BELOW), STOPPING_M, STRAIGHT_M)
	s.mode, s.tasked, s.parking = "stopping", false, false
end

-- One poll of waiting for the stopping task: true once it has ended (or after
-- STOPPING_POLLS, when the halt goes on anyway).
local function stopping_step(s: Stop): boolean
	s.waited += 1
	local status = task_status(s.driver, DRIVE_TASK)
	if status ~= "0" and status ~= "1" and status ~= "?" then
		return true
	end
	local v = speed(s.car)
	if not s.settled and v < SETTLE_BELOW then
		-- At rest short of the point: their tasks cleared (they stay seated).
		s.settled = true
		log(string.format("following: stopped short (status %s); their tasks cleared", status))
		call("TASK::CLEAR_PED_TASKS", "h,b->", s.driver, false)
		return false
	end
	if s.waited >= STOPPING_POLLS then
		log(string.format("following: the stopping task didn't end (status %s, %.1f m/s); held anyway", status, v))
		return true
	end
	return false
end

-- One poll of following your lead (see LOOK_S).
local function follow_tick(s: Stop)
	local lead = s.lead :: string
	local px, py = position(lead)
	local fx, fy = forward(lead)
	local cx, cy, cz = position(s.car)
	if px == nil or py == nil or fx == nil or fy == nil or cx == nil or cy == nil or cz == nil then
		return
	end
	local dx, dy = s.dx * (1 - SMOOTH) + fx * SMOOTH, s.dy * (1 - SMOOTH) + fy * SMOOTH
	local len = math.sqrt(dx * dx + dy * dy)
	if len > 0.001 then
		dx, dy = dx / len, dy / len
	else
		dx, dy = fx, fy
	end
	s.dx, s.dy, s.z = dx, dy, cz
	local rx, ry = dy, -dx -- right of your way
	local along = (cx - px) * dx + (cy - py) * dy
	local lat = (cx - px) * rx + (cy - py) * ry
	local mine = speed(lead)
	if s.mode == "driving" and mine < HOLD_BELOW then
		if math.abs(lat) > PARK_SIDE_M then
			local ahead = along + PARK_MERGE
			log(string.format("following: parking in front of you (%.0f m ahead, %.1f m right of your line; to %.0f m ahead)", along, lat, ahead))
			drive_to(s, px + dx * ahead, py + dy * ahead, PARK_SPEED, STOPPING_M, STRAIGHT_M)
			s.mode, s.tasked, s.parking = "stopping", false, true
		else
			stop_task(s)
		end
	elseif s.mode == "stopping" and mine >= RESUME_ABOVE then
		s.mode, s.tasked, s.asked = "driving", false, speed(s.car)
	end
	local want = mine * math.clamp(1 + GAP_GAIN * (GAP_M - along) / GAP_M, K_MIN, K_MAX)
	if along < GAP_M then
		want = math.max(want, mine + CLOSE_PUSH * (GAP_M - along))
	end
	local v = math.max(want, s.asked - DECEL * POLL_MS / 1000)
	if mine < ROAD_MIN or math.abs(s.side - lat) > ROAD_SIDE_M then
		s.off_road = true
	end
	if s.mode == "driving" then
		s.asked = v
		local pull = math.clamp((along - CLOSE_MIN_M) / (CLOSE_M - CLOSE_MIN_M), 0, 1)
		local err = math.clamp(s.side - lat, -SIDE_ERR_MAX, SIDE_ERR_MAX) * pull
		local ux, uy = dx * SIDE_M + rx * err, dy * SIDE_M + ry * err
		local n = math.sqrt(ux * ux + uy * uy)
		ux, uy = ux / n, uy / n
		local look = math.clamp(LOOK_S * v, LOOK_MIN, LOOK_MAX)
		local road = not s.off_road
		if not s.tasked or ux * s.ux + uy * s.uy < math.cos(math.rad(RETASK_DEG))
			or (s.gx - cx) * ux + (s.gy - cy) * uy < look / 2 then
			local tx, ty = cx + ux * look, cy + uy * look
			drive_to(s, tx, ty, v, FOLLOW_STOP_M, if road then 0 else STRAIGHT_M)
			s.tasked, s.road, s.ux, s.uy, s.gx, s.gy, s.gv = true, road, ux, uy, tx, ty, v
		elseif math.abs(v - s.gv) > CRUISE_STEP then
			call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", s.driver, v)
			s.gv = v
		end
	end
	s.note = string.format("%s, %.0f m ahead, %.1f m right of your line (kept %.1f), you %.1f m/s, them %.1f m/s, asked %.1f",
		if s.mode == "driving" and s.road then "on the road" elseif s.mode == "driving" then "straight" elseif s.parking then "parking" else s.mode,
		along, lat, s.side, mine, speed(s.car), if s.mode == "driving" then v else 0)
end

local function finite(v: number): boolean
	return v == v and math.abs(v) < 1e6
end

-- One probe from a to b: how far along it the hit is, and the hit's height (nil: no hit).
local probe_hit, probe_at, probe_normal, probe_entity = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
local function probe(car: string, ax: number, ay: number, az: number, bx: number, by: number, bz: number, flags: number): (number?, number?)
	local ok, handle = call(PROBE, "v3,v3,i32,h,i32->i32", ax, ay, az, bx, by, bz, flags, car, PROBE_OPTIONS)
	if not ok or type(handle) ~= "number" then
		return nil, nil
	end
	buffer.writeu32(probe_hit, 0, 0)
	local ok_r, status = call(PROBE_RESULT, "i32,buf,buf,buf,buf,b->i32", handle, probe_hit, probe_at, probe_normal, probe_entity, false)
	if not ok_r or status ~= 2 or buffer.readu32(probe_hit, 0) == 0 then
		return nil, nil
	end
	local hx, hy, hz = buffer.readf32(probe_at, 0), buffer.readf32(probe_at, 4), buffer.readf32(probe_at, 8)
	if not (finite(hx) and finite(hy) and finite(hz)) then
		return nil, nil
	end
	return math.sqrt((hx - ax) ^ 2 + (hy - ay) ^ 2 + (hz - az) ^ 2), hz
end

-- Where the middle of the car should end up, right of their line (from x, y
-- going ux, uy), around the spot d m on (nil: no place found, they stop in
-- their lane), and a note for the log (see PULL_LINES).
local function pull_side(car: string, x: number, y: number, z: number, ux: number, uy: number, d: number): (number?, string)
	local rx, ry = uy, -ux
	local side: number? = nil
	local notes = {}
	for _, off in PULL_LINES do
		local qx, qy = x + ux * (d + off), y + uy * (d + off)
		local last: number? = nil
		local lat = 0
		while lat <= SIDE_MAX_M do
			local ok, on = call("PATH::IS_POINT_ON_ROAD", "v3->b", qx + rx * lat, qy + ry * lat, z)
			if not ok or on ~= true then
				break
			end
			last = lat
			lat += SCAN_STEP_M
		end
		if last == nil then
			return nil, string.format("%.0f m: their line is off the road", d + off)
		elseif lat > SIDE_MAX_M then
			table.insert(notes, string.format("%.0f m: no edge", d + off))
		else
			local edge = last + SCAN_STEP_M / 2
			local from = math.max(edge - PULL_PROBE_IN_M, 0)
			local reach = edge + PULL_OFF_M + PULL_KERB_M
			local at: number? = nil
			local what = "clear"
			local _, prev = probe(car, qx + rx * from, qy + ry * from, z + PROBE_UP_M, qx + rx * from, qy + ry * from, z - PROBE_DOWN_M, PROBE_MAP)
			if prev == nil then
				at, what = from, "no ground"
			else
				local hit = probe(car, qx, qy, prev + PULL_SWEEP_UP_M, qx + rx * reach, qy + ry * reach, prev + PULL_SWEEP_UP_M, PROBE_SOLID)
				if hit ~= nil then
					at, what = hit, "something in the way"
				end
				local w = from + SCAN_STEP_M
				while w <= reach and (at == nil or w < at) do
					local _, gz = probe(car, qx + rx * w, qy + ry * w, z + PROBE_UP_M, qx + rx * w, qy + ry * w, z - PROBE_DOWN_M, PROBE_MAP)
					if gz == nil or gz - prev >= KERB_UP_M or prev - gz >= DROP_M then
						at = w - SCAN_STEP_M / 2
						what = if gz == nil then "no ground" else string.format("a step of %+.2f m", gz - prev)
						break
					end
					prev = gz
					w += SCAN_STEP_M
				end
			end
			local here = if at ~= nil then at - PULL_KERB_M else edge + PULL_OFF_M
			if side == nil or here < side then
				side = here
			end
			table.insert(notes, string.format("%.0f m: edge %.1f, %s%s", d + off, edge, what, if at ~= nil then string.format(" at %.1f", at) else ""))
		end
	end
	return if side ~= nil then math.clamp(side, 0, PULL_SIDE_MAX) else nil, table.concat(notes, "; ")
end

-- Their tasks cleared: the halt goes on a poll later (not over a running task).
local function pull_end(s: Stop, why: string)
	log(string.format("pulling over: stopping there (%s) after %.1f s; %s", why, (s.polls - s.since) * POLL_MS / 1000, s.note))
	call("TASK::CLEAR_PED_TASKS", "h,b->", s.driver, false)
	s.state = "settling"
end

-- Slow enough: straight at the far point through the spot off the road, or
-- on in their lane (see AUTO_PULL).
local function pull_in(s: Stop)
	local x, y, z = position(s.car)
	local fx, fy = forward(s.car)
	local v = speed(s.car)
	local n = if fx ~= nil and fy ~= nil then math.sqrt(fx * fx + fy * fy) else 0
	if x == nil or y == nil or z == nil or fx == nil or fy == nil or n < 0.5 or v < HOLD_BELOW then
		pull_end(s, "at rest")
		return
	end
	fx, fy = fx / n, fy / n
	local in_m = math.max(PULL_M, (v * v - PULL_END_V ^ 2) / (2 * PULL_DECEL))
	local aim, note = pull_side(s.car, x, y, z, fx, fy, in_m + PULL_STRAIGHT_M)
	if aim ~= nil and aim * PULL_SLOPE > in_m then
		-- Further over than that way allows: further on, and looked at there.
		in_m = aim * PULL_SLOPE
		local there, note_there = pull_side(s.car, x, y, z, fx, fy, in_m + PULL_STRAIGHT_M)
		aim, note = if there ~= nil then math.min(there, aim) else nil, note_there
	end
	if aim == nil or aim < PULL_NEAR_M then
		if s.mode ~= "slowing" then
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", s.driver, s.car, v, WANDER_FLAGS, false)
		end
		s.mode, s.asked = "lane", v
		log(string.format("pulling over: stopping in their lane (%.1f m/s; %s)", v, note))
		return
	end
	s.mode, s.ox, s.oy, s.ux, s.uy, s.z = "in", x, y, fx, fy, z
	s.aim, s.in_m, s.pull_m = aim, in_m, in_m + PULL_STRAIGHT_M
	s.asked = math.max(v, PULL_SLOW_MIN)
	s.gv = s.asked
	drive_to(s, x + (fx * in_m + fy * aim) * PULL_FAR, y + (fy * in_m - fx * aim) * PULL_FAR, s.asked, FOLLOW_STOP_M, PULL_LINE_M)
	log(string.format("pulling over: %.1f m to the right over %.0f m (%.1f m/s; %s)", aim, in_m, v, note))
end

-- Lights on: they pull over by themselves (see AUTO_PULL).
local function pull_begin(s: Stop)
	local v = speed(s.car)
	s.state, s.since, s.rest, s.lights, s.note = "pulling", s.polls, 0, true, ""
	if v < HOLD_BELOW then
		log("pulling over: at rest, held where it is")
		stopped(s)
		return
	end
	status_text("They're pulling over. " .. PRESS_CAP .. " to stop them now, or turn your lights off to let them go.")
	if v > PULL_TURN_V + PULL_BAND then
		local step_v = PULL_DECEL * POLL_MS / 1000
		s.mode, s.asked = "slowing", v - step_v
		s.slow_polls = math.ceil((v - PULL_TURN_V) / step_v) + PULL_SLOW_EXTRA
		call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", s.driver, s.car, s.asked, WANDER_FLAGS, false)
	else
		pull_in(s)
	end
end

-- One poll of pulling over.
local function pull_tick(s: Stop)
	local cx, cy, cz = position(s.car)
	if cx == nil or cy == nil or cz == nil then
		return
	end
	local v = speed(s.car)
	local t = s.polls - s.since
	s.rest = if v < SETTLE_BELOW then s.rest + 1 else 0
	if s.mode == "slowing" or s.mode == "lane" then
		local slowing = s.mode == "slowing"
		local done = if slowing then v <= PULL_TURN_V + PULL_BAND or t >= s.slow_polls else v <= PULL_END_V + PULL_BAND or t >= PULL_MAX_POLLS
		local want = math.max(if slowing then PULL_TURN_V else PULL_END_V, s.asked - PULL_DECEL * POLL_MS / 1000)
		if not done and want ~= s.asked then
			s.asked = want
			call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", s.driver, want)
		end
		s.note = string.format("%s, %.1f m/s, asked %.1f", if slowing then "slowing on the road" else "stopping in their lane", v, s.asked)
		if not done then
			log("pulling over: " .. s.note)
		elseif slowing then
			pull_in(s)
		else
			pull_end(s, "in their lane")
		end
		return
	end
	local along = (cx - s.ox) * s.ux + (cy - s.oy) * s.uy
	local lat = (cx - s.ox) * s.uy - (cy - s.oy) * s.ux
	local want = math.clamp(math.sqrt(PULL_END_V ^ 2 + 2 * PULL_DECEL * math.max(s.pull_m - along, 0)), PULL_END_V, s.asked)
	s.asked = want
	s.note = string.format("%s, %.0f of %.0f m on, %.1f of %.1f m over, %.1f m/s, asked %.1f",
		if s.mode == "in" then "pulling in" else "straightening", along, s.pull_m, lat, s.aim, v, want)
	if v <= PULL_END_V + PULL_BAND and (s.mode == "along" or along >= s.pull_m) then
		pull_end(s, "at the spot")
	elseif along >= s.pull_m + PULL_OVER_M then
		pull_end(s, "past the spot")
	elseif s.rest >= REST_POLLS then
		pull_end(s, "at rest")
	elseif t >= PULL_MAX_POLLS then
		pull_end(s, "taking too long")
	elseif s.mode == "in" and (lat >= s.aim - PULL_NEAR_M or along >= s.in_m) then
		local off = s.aim - lat
		s.mode, s.z, s.gv = "along", cz, want
		drive_to(s, cx + s.ux * PULL_ALONG_M + s.uy * off, cy + s.uy * PULL_ALONG_M - s.ux * off, want, FOLLOW_STOP_M, PULL_LINE_M)
		log("pulling over: over, straightening; " .. s.note)
	else
		if math.abs(want - s.gv) > CRUISE_STEP then
			call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", s.driver, want)
			s.gv = want
		end
		log("pulling over: " .. s.note)
	end
end

-- Stopped, and you press in your car: they follow your lead again.
local function lead_again(s: Stop, why: string)
	unhold(s)
	vise.events.emit("police.driver", { person = to_hex(s.driver), on = false })
	local ok_s, siren = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", s.lead)
	s.state, s.mode, s.tasked, s.rest = "following", "driving", false, 0
	s.asked, s.lights, s.since = speed(s.car), ok_s and siren == true, s.polls
	log(string.format("following again (%s)", why))
	follow_tick(s)
	status_text("Lead them again. " .. PRESS_CAP .. " to stop them there, or turn your lights off to let them go.")
end

local function let_them_go(s: Stop, why: string)
	drive_on(s)
	end_stop("you let them go (" .. why .. ")")
	status_text("You let them go.")
end

-- lead: your car, for them to follow (nil: an AFK pick, stopped where it is).
local function begin(car: string, driver: string, why: string, force: any, lead: string?)
	local stolen = math.random(STOLEN_ONE_IN) == 1
	if type(force) == "table" and type(force.stolen) == "boolean" then
		stolen = force.stolen
	end
	local run_why: string? = if stolen and math.random(RUN_ONE_IN) == 1 then "stolen" else nil
	if run_why == nil and math.random(WANTED_RUN_ONE_IN) == 1 then
		run_why = "wanted"
	end
	if run_why == nil and math.random(SUSPENDED_RUN_ONE_IN) == 1 then
		run_why = "suspended"
	end
	local walkup = math.random(2) == 1
	if type(force) == "table" then
		if type(force.run) == "boolean" then
			run_why, walkup = if stolen and force.run then "stolen" else nil, false
		elseif force.run == "wanted" or force.run == "suspended" or force.run == "evading" then
			run_why, walkup = force.run, false -- evading: a car from a crime (police.suspect_car)
		end
		if force.when == "walkup" then
			walkup = true
		end
	end
	local observed, speeding
	local clocked = if type(force) == "table" then force.radar else nil
	if clocked ~= nil then
		observed, speeding = clocked.speed, clocked.violation
	elseif lead ~= nil and Settings.traffic_radar == true then
		observed = read_speed(car)
		local ok, limit = call("VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE", "h,b->f32", car, false)
		if ok and type(limit) == "number" then
			speeding = Radar.citation(observed, limit, Settings.traffic_radar_metric == true)
		end
	end
	local s: Stop = {
		car = car,
		driver = driver,
		state = "following",
		polls = 0,
		still = 0,
		rest = 0,
		rammed = 0,
		reversing = 0,
		tries = 0,
		boosted = false,
		run_why = run_why,
		bolt = run_why ~= nil and walkup,
		halted = false,
		plate = make_plate(car),
		radar_reading = if clocked ~= nil then clocked.text else Radar.format(observed, Settings.traffic_radar_metric == true),
		radared = clocked ~= nil,
		speeding = speeding,
		stolen = stolen,
		leave_m = LEAVE_M,
		ox = 0,
		oy = 0,
		aim = 0,
		in_m = 0,
		pull_m = 0,
		slow_polls = 0,
		side = 0,
		dx = 0,
		dy = 1,
		mode = "driving",
		asked = 0,
		lights = true,
		since = 0,
		waited = 0,
		settled = false,
		tasked = false,
		parking = false,
		road = false,
		off_road = false,
		ux = 0,
		uy = 1,
		gx = 0,
		gy = 0,
		gv = 0,
		note = "",
		why = "",
		z = 0,
	}
	-- The police computer may have run this plate already (the car ahead): its facts win, so the
	-- two agree. It answers police.plate_ask in the same call with police.plate_known. A forced
	-- roll (an AFK test, a crime from the living world) stays as forced.
	if type(force) ~= "table" or type(force.stolen) ~= "boolean" then
		plate_known = nil
		vise.events.emit("police.plate_ask", { plate = s.plate, car = to_hex(car) })
		local k: any = plate_known
		plate_known = nil
		if type(k) == "table" and (k.plate == nil or k.plate == s.plate) then
			if type(k.owner) == "string" then
				s.known_owner = k.owner
			end
			if type(k.stolen) == "boolean" and k.stolen ~= s.stolen then
				s.stolen = k.stolen
				if not k.stolen and s.run_why == "stolen" then
					s.run_why, s.bolt = nil, false
				end
				stolen, run_why = s.stolen, s.run_why
			end
			log(string.format("the police computer knew plate %s: %s", s.plate, if s.stolen then "stolen" else "not stolen"))
		end
	end
	stop = s
	-- Armed? A crime's car says (a robbery's crew); otherwise pursuit.luau rolls it.
	local sc = suspect_cars[car]
	if sc ~= nil and (sc.armed or sc.shooters ~= nil) then
		s.armed, s.shooters = sc.armed, sc.shooters
	end
	roadside.began(driver, car, s.plate, stolen, run_why, why == "a DUI checkpoint")
	local me = player_ped()
	local d = if me ~= nil then distance(me, car) else nil
	if d ~= nil then
		s.leave_m = math.max(LEAVE_M, d + 30)
	end
	call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", driver, KEEP_S)
	radio.say("pull_over", s.driver)
	radio.stop(s.car, s.plate)
	log(string.format("pulling over a car (%s; %.1f m/s%s%s)", why, speed(car), if s.stolen then "; stolen" else "",
		if run_why == nil then "" elseif s.bolt then "; " .. run_why .. ", will drive off when you walk up" else "; " .. run_why .. ", won't stop"))
	if run_why == "wanted" then
		s.warrant = WARRANTS[math.random(#WARRANTS)]
		vise.events.emit("police.profile", { person = to_hex(driver), warrant = s.warrant })
	end
	if run_why ~= nil and not s.bolt then
		run(s, false)
		return
	end
	call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", driver, true)
	if lead == nil then
		stopped(s)
		return
	end
	s.lead = lead
	local px, py = position(lead)
	local fx, fy = forward(lead)
	local cx, cy = position(car)
	if px ~= nil and py ~= nil and fx ~= nil and fy ~= nil and cx ~= nil and cy ~= nil then
		s.side = (cx - px) * fy - (cy - py) * fx
		s.dx, s.dy = fx, fy
	end
	s.asked = speed(car)
	press.confirm = nil
	if AUTO_PULL then
		pull_begin(s)
		return
	end
	follow_tick(s)
	status_text("Lead them to the side: they follow your car. " .. PRESS_CAP .. " to stop them there, or turn your lights off to let them go.")
end

local function watch(me: string, s: Stop)
	if not vise.native.handle_valid(s.car) or not vise.native.handle_valid(s.driver) then
		end_stop("the car or driver is gone")
		return
	end
	local ok_dead, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", s.driver)
	if ok_dead and dead == true then
		end_stop("the driver is dead")
		return
	end
	local d = distance(me, s.car) or 0
	s.polls += 1
	if s.state == "giving_up" then
		if speed(s.car) < 1.5 or s.polls - (s.gave or 0) >= GIVE_UP_POLLS then
			caught(s, string.format("gave up, %.0f m from you", d))
		end
		return
	end
	if s.state == "running" then
		local v = speed(s.car)
		if not seated(s.driver) then
			-- Out of the car: theirs is a foot chase now (resist.luau's: Order puts a runner on the ground).
			status_text(if s.bailing ~= nil then "They've bailed out! Chase them on foot and press Order when you're close."
				else "They're out of the car and running! Chase them on foot and press Order when you're close.")
			radio.say("foot", s.driver)
			radio.dispatch({ "foot" }, radio.after_you, function()
				radio.report("person", nil, s.driver, crime_of(s))
			end)
			local driver = s.driver
			s.end_how = s.end_how or "driver out"
			end_stop(string.format("the runner left the car %.1f s into the chase (%.0f m from you)", s.polls * POLL_MS / 1000, d))
			vise.events.emit("police.resist_now", { person = to_hex(driver), how = "flee" })
			return
		end
		if s.bailing ~= nil then
			s.bailing += 1
			if s.bailing == BAIL_RETRY then
				call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", s.driver, 0, BAIL_FLAGS)
			elseif s.bailing >= BAIL_GIVE_UP then
				caught(s, "didn't get out to run", "They're staying in the car. Walk up and press Interact on the driver.")
			end
			return
		end
		local ending = pursuit.drive(s, me, d, v)
		if ending == "lost" then
			s.end_how = "lost"
			if pursuit.lose(s, me) then
				released[s.car] = math.huge -- not stopped again by your lights while the search is on
				radio.say("lost", s.driver)
				end_stop(string.format("lost them %d m away: a search", math.floor(d)))
			else
				status_text("They got away.")
				vise.events.emit("police.escaped", { person = to_hex(s.driver), car = s.car })
				end_stop(string.format("the runner got away (%d m)", math.floor(d)))
			end
			return
		elseif ending == "bail" then
			bail(s, "Their car is wrecked!")
			return
		elseif ending == "crashed" then
			s.end_how = "crashed"
			caught(s, "a wreck", "Their car is wrecked. Walk up and press Interact on the driver.")
			return
		elseif ending == "give_up" then
			give_up(s)
			return
		end
		s.rammed = if d < RAM_M and v < RAM_SPEED and seated(me) then s.rammed + 1 else math.max(s.rammed - 1, 0)
		local backing = s.reversing > 0
		if not backing then
			s.still = if v < 1 then s.still + 1 else 0
			if v >= FREE_SPEED then
				s.tries = 0
			end
		end
		local finished = not backing and s.still >= STUCK_POLLS and s.tries >= WRECK_TRIES
		if finished and pursuit.bails(s) then
			bail(s, "Their car is stuck!")
			return
		end
		if s.rammed >= RAM_POLLS or finished then
			s.end_how = "blocked"
			caught(s, string.format("%s; %.0f m from you, %.1f m/s", if finished then string.format("the car got nowhere in %d tries", s.tries)
				else "blocked in", d, v))
			return
		end
		if backing then
			-- Nothing replaces the backing out; off again when it's over.
			s.reversing -= 1
			if s.reversing == 0 then
				flee_task(s, me)
			end
		elseif s.still >= STUCK_POLLS then
			s.still = 0
			s.tries += 1
			s.reversing = REVERSE_POLLS
			step("backing-out action")
			call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", s.driver, s.car, if s.tries % 2 == 1 then REVERSE_LEFT else REVERSE_RIGHT, REVERSE_MS)
			log(string.format("the runner is at rest %.1f s into the chase (%.0f m from you): backing out, try %d", s.polls * POLL_MS / 1000, d, s.tries))
		else
			-- The flee task ended (police_duty clears a let-go driver's tasks, or the game ended it): again.
			local status = if pursuit.owns(s) then "1" else task_status(s.driver, FLEE_TASK)
			if status ~= "0" and status ~= "1" then
				flee_task(s, me)
				log(string.format("the runner's flee task had ended (status %s) %.1f s into the chase: given again", status, s.polls * POLL_MS / 1000))
			end
		end
		if s.polls % (LINE_EVERY * 4) == 0 then
			radio.chase(s.driver)
		end
		s.peak = math.max(s.peak or 0, v)
		if s.polls % LINE_EVERY == 0 then
			-- "chase": viDuty's own pursuit screen shows the distance, and leaves this line out
			vise.events.emit("police.line", { text = pursuit.line(s, d), what = "chase" })
		end
		if s.polls % LOG_EVERY == 0 then
			local my_v = speed(me)
			log(string.format("chase: %d m from you, them %.1f m/s (peak %.1f, top %s), you %.1f m/s, blocked %d of %d, tries %d, flee task %s%s%s",
				math.floor(d), v, s.peak, if s.top ~= nil then string.format("%.0f", s.top) else "?", my_v, s.rammed, RAM_POLLS, s.tries,
				if pursuit.owns(s) then "off (" .. pursuit.mode(s) .. ")" else task_status(s.driver, FLEE_TASK), if backing then ", backing out" else "",
				pursuit.log_line(s, d, v, my_v)))
		end
		return
	end
	if s.state == "out" then
		if not seated(s.driver) then
			s.left = (s.left or 0) + 1
			local leaving = task_status(s.driver, LEAVE_TASK)
			if (leaving == "0" or leaving == "1") and s.left < OUT_SETTLE_POLLS then
				return -- still getting out (the door): nothing new for them yet
			end
			log(string.format("the driver is out of the seat and done getting out (leave task %s, %.1f s after the seat)",
				leaving, s.left * POLL_MS / 1000))
			vise.events.emit("police.out_of_car", { person = to_hex(s.driver) })
			lock_car(s.car, true, "the driver is out")
			end_stop("the driver is out")
			roadside.out(s.driver) -- a search waiting for this; a drunk one stumbles
		elseif s.polls == OUT_RETRY then
			log(string.format("still seated (%d m away, leave task %s): asking again", math.floor(d), task_status(s.driver, LEAVE_TASK)))
			call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", s.driver, 0, 0)
		elseif s.polls >= OUT_GIVE_UP then
			-- They stay in their seat: the stop goes on (talk to them again).
			log(string.format("didn't get out (%d m away, leave task %s); still stopped", math.floor(d), task_status(s.driver, LEAVE_TASK)))
			stopped(s, true)
			status_text("They won't get out. Talk to them again.")
		end
		return
	end
	if d > s.leave_m then
		if s.state == "stopped" or s.state == "risk" then
			-- police_duty lets them go at once (their tasks cleared), then they drive on.
			vise.events.emit("police.drop", { person = to_hex(s.driver) })
			drive_on(s)
			end_stop("you drove away")
		else
			drive_on(s)
			end_stop("you drove away before they stopped")
		end
		return
	end
	if s.state == "stopped" and s.bolt and d < BOLT_M and not seated(me) then
		-- You're walking up: they drive off. police_duty lets go of them first.
		s.bolt = false
		vise.events.emit("police.drop", { person = to_hex(s.driver) })
		vise.events.emit("police.driver", { person = to_hex(s.driver), on = false })
		unhold(s)
		run(s, true)
		return
	end
	if (s.risk == "pending" or s.risk == "caught") and s.state == "stopped" then
		-- A stolen car (the plate run says so first) or a driver who ran.
		local caught = s.risk == "caught"
		s.risk = "on"
		if s.stolen and s.owner == nil then
			plate_check(s)
		end
		hr.start(s.car, s.driver, s.lead, me, if s.stolen then "The car is reported stolen." else "They ran from you.",
			if s.stolen then "Stolen car: stay back" else "They ran: stay back", caught, s.bolt)
	end
	if hr.active(s.driver) then
		-- The loudspeaker commands; a press gives the next one too.
		if press.confirm ~= nil then
			hr.press()
		end
		press.confirm = nil
		hr.poll(me)
		return
	end
	if s.state == "risk" then
		end_stop("the high-risk commands ended") -- the driver or car went
		return
	end
	if s.state == "stopped" then
		local again = press.confirm
		press.confirm = nil
		if again ~= nil and s.lead ~= nil then
			local ok_car, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
			if ok_car and car == s.lead then
				lead_again(s, again)
				return
			end
		end
		-- You walk up to their window: what they say, and how.
		if not s.greeted and d < GREET_M and not seated(me) and (distance(me, s.driver) or 99) < GREET_M then
			s.greeted = true
			local greeting = roadside.greet(s.driver)
			-- Said out loud as a subtitle by the talk part (police.speak); the line only without it.
			if greeting ~= nil and vise.events.emit("police.speak", { person = to_hex(s.driver), what = "window" }) == 0 then
				status_text("Driver: " .. greeting)
			end
		end
		-- The talk list opens on the driver's Interact prompt only, as on foot.
		-- Opening it by itself at the window caught the presses of walking up:
		-- the stick moved the highlight and the run button picked a row.
	elseif s.state == "settling" then
		log(string.format("pulling over: held (%.1f m/s, drive task %s, wander task %s)", speed(s.car),
			task_status(s.driver, DRIVE_TASK), task_status(s.driver, WANDER_TASK)))
		stopped(s)
	elseif s.state == "pulling" then
		-- Your lights off lets them go (read here, before any new task for them).
		local cancel: string?, confirm = nil, press.confirm
		local ok_s, siren = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", s.lead)
		if ok_s then
			local lights = siren == true
			if cancel == nil and confirm == nil and s.lights and not lights then
				cancel = "lights off"
			end
			s.lights = lights
		end
		if cancel ~= nil then
			let_them_go(s, cancel :: string)
		elseif confirm ~= nil then
			log(string.format("pulling over: stopping now (%s) after %.1f s; %s", confirm, (s.polls - s.since) * POLL_MS / 1000, s.note))
			s.state, s.why, s.waited, s.settled = "stopping", confirm :: string, 0, false
			stop_task(s)
		else
			pull_tick(s)
		end
		press.confirm = nil
	elseif s.state == "stopping" then
		if stopping_step(s) then
			log(string.format("following: stopped (%s), %d polls after it, %.1f m/s", s.why, s.waited, speed(s.car)))
			stopped(s)
		end
	elseif s.state == "following" then
		local ok_car, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
		local confirm = press.confirm
		if confirm == nil and ok_car and car ~= s.lead then
			confirm = "you got out"
		end
		if s.mode == "stopping" and speed(s.lead :: string) < SETTLE_BELOW and speed(s.car) < SETTLE_BELOW then
			s.rest += 1
		else
			s.rest = 0
		end
		if confirm == nil and s.rest >= REST_POLLS then
			confirm = "you both stopped"
		end
		-- Your lights off lets them go (read here, before any new task for them).
		local cancel: string? = nil
		local ok_s, siren = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", s.lead)
		if ok_s then
			local lights = siren == true
			if cancel == nil and confirm == nil and s.lights and not lights then
				cancel = "lights off"
			end
			s.lights = lights
		end
		if cancel ~= nil then
			let_them_go(s, cancel :: string)
		elseif confirm ~= nil then
			-- Stopped once their drive task has ended (see STOPPING_M).
			log(string.format("following: stopping (%s) after %.1f s; %s", confirm, s.polls * POLL_MS / 1000, s.note))
			s.state, s.why, s.waited, s.settled = "stopping", confirm :: string, 0, false
			if s.mode == "driving" then
				stop_task(s)
			elseif stopping_step(s) then
				stopped(s)
			end
		else
			follow_tick(s)
			if s.polls - s.since <= FIRST_LINES or s.polls % FOLLOW_LINE_EVERY == 0 then
				log("following: " .. s.note)
			end
		end
		press.confirm = nil
	end
end

local function licence(s: Stop)
	local text, _ = id_of(s.driver)
	if s.licence == nil then
		s.licence = if s.licence_preset ~= nil then s.licence_preset
			elseif s.run_why == "suspended" or math.random(SUSPENDED_ONE_IN) == 1 then "suspended"
			elseif math.random(EXPIRED_ONE_IN) == 1 then "expired" else "valid"
		if s.licence == "suspended" then
			charge(s.driver, "driving while suspended")
		end
	end
	local words = if s.licence == "valid" then "Licence: valid."
		elseif s.licence == "expired" then "Licence: expired."
		else "Licence: suspended. Charge: driving while suspended."
	local signs = roadside.signs(s.driver) -- had a drink: you notice
	if signs ~= nil then
		words ..= " " .. signs
	end
	vise.events.emit("police.notify", { title = "Licence", body = (if text ~= nil then text .. " " else "") .. words })
	vise.events.emit("police.licence_run", { person = to_hex(s.driver), status = s.licence, signs = signs })
	radio.dispatch({ "licence_" .. s.licence }, 0)
	log("licence checked: " .. s.licence)
end

local function plate(s: Stop)
	local first = s.owner == nil
	if first then
		local _, name = id_of(s.driver)
		s.owner = s.known_owner or (if s.stolen or name == nil then OWNERS[math.random(#OWNERS)] else name)
		if s.stolen then
			charge(s.driver, "car theft")
			roadside.learned(s.driver, "stolen")
		end
	end
	-- The dispatcher reads the plate back; a stolen one is then called out by the game's own.
	radio.plate(s.car, s.stolen == true, if first and s.stolen then function()
		radio.report("vehicle", s.car, s.driver, "crime_theft_vehicle")
	end else nil)
	local what = radio.describe(s.car) -- "2019 Bravado Buffalo", when the model is a known one
	local body = string.format("Plate %s: %sregistered to %s.", s.plate, if what ~= nil then what .. ", " else "", s.owner :: string)
	body ..= if s.stolen then " Reported stolen. Charge: car theft." else " No reports."
	if s.radar_reading ~= nil then
		body ..= " Radar at stop: " .. s.radar_reading .. "."
		if s.speeding ~= nil then body ..= " " .. s.speeding.evidence .. "." end
	end
	vise.events.emit("police.notify", { title = "Plate check", body = body })
	vise.events.emit("police.plate_run", { person = to_hex(s.driver), car = to_hex(s.car), plate = s.plate, model = what,
		owner = s.owner, stolen = s.stolen == true })
	log("plate run: " .. (if s.stolen then "stolen" else "clean"))
end
plate_check = plate

-- quiet: the caller has said why already (one line shows at a time).
local function order_out(s: Stop, quiet: boolean?)
	if s.state ~= "stopped" then
		return
	end
	unhold(s)
	s.state = "out"
	s.polls = 0
	s.left = nil
	vise.events.emit("police.driver", { person = to_hex(s.driver), on = false })
	call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", s.driver, 0, 0)
	if not quiet then
		status_text("They're getting out.")
	end
	log("ordered out of the car")
end

local function handle(e: { event: string, p: any })
	local p = e.p
	local event = e.event
	if event == "police.duty" then
		local now = type(p) == "table" and p.on == true
		kit.duty(now)
		patrol.duty(now)
		if now ~= on_duty then
			on_duty = now
			siren_was = false
			in_police_car = false
			if not now then
				roadside.off() -- a search under way: its prompt goes, the doors shut
				checkpoint.stop("off duty")
				unlock_all("off duty")
				pursuit.clear("off duty")
			end
			if not now and stop ~= nil then
				-- police_duty has let a stopped driver go by now (tasks cleared):
				-- whoever is still seated drives on.
				drive_on(stop :: Stop)
				end_stop("off duty")
			end
		end
		return
	end
	-- AFK runs end a chase with afk.pullover {ending} (one event name for both: VISE's 64 subscriptions).
	if event == "afk.pullover" and type(p) == "table" and type(p.ending) == "string" then
		event = "afk.pursuit"
	end
	if event == "afk.pullover" then
		local me = player_ped()
		local old = stop
		if on_duty and old ~= nil then
			-- AFK runs: a stop the last run left open (scripts not reloaded) ends.
			lock_car(old.car, false, "AFK: a new test stop")
			end_stop("AFK: a new test stop")
		end
		if on_duty and stop == nil and me ~= nil then
			local car, driver = passing_car(me)
			if car ~= nil and driver ~= nil then
				begin(car, driver, "AFK test", p, nil)
			else
				log("AFK: no passing car with a driver within reach")
			end
		end
		return
	end
	if event == "police.checkpoint" then
		-- The radio's DUI checkpoint row (backup.luau): up where you stand, or down.
		if type(p) == "table" and p.on == true then
			local me = player_ped()
			if me ~= nil and on_duty then
				local ok, why = checkpoint.start(me)
				if not ok then
					status_text(why or "Can't set up a checkpoint here.")
				end
			end
		elseif checkpoint.active() then
			checkpoint.stop("taken down")
			status_text("Checkpoint down.")
		end
		return
	end
	if event == "police.roadblock" then
		-- A roadblock ahead of the runner (roadblock.luau, from backup.luau): they give up at the
		-- sight of it, or they're stuck at it.
		local s = stop
		if s ~= nil and s.state == "running" and type(p) == "table" and type(p.person) == "string"
			and from_hex(p.person) == s.driver then
			if p.how == "give_up" then
				log("roadblock: the runner gives up at the sight of it")
				give_up(s)
			elseif p.how == "stopped" then
				s.end_how = "blocked"
				caught(s, "stopped at the roadblock", "They're stuck at the roadblock! Get over there.")
			end
		end
		return
	end
	if event == "afk.pursuit" then -- (afk.pullover with an ending)
		-- AFK runs: the chase on now ends this way at the next poll (pursuit.luau's endings:
		-- "lost", "bail", "crashed", "give_up"), as no AFK run can drive a chase.
		local s = stop
		if s ~= nil and s.state == "running" and s.chase ~= nil and type(p) == "table" and type(p.ending) == "string" then
			s.chase.force = p.ending
			log("AFK: the chase is made to end: " .. p.ending)
		end
		return
	end
	-- Breath test and car search, seated or (after the stop) on foot; a
	-- driver let go on foot walks back to their car.
	if type(p) == "table" and type(p.person) == "string" then
		local who = from_hex(p.person)
		local current = stop
		local here = current ~= nil and current.driver == who
		-- (by: an officer giving the stop's commands, backup.luau; else you)
		local by = if type(p.by) == "string" then from_hex(p.by) else nil
		if event == "police.traffic_pick" and type(p.button) == "string" and hr.active(who)
			and hr.pick(p.button, by, if type(p.by_name) == "string" then p.by_name else nil) then
			return
		elseif event == "police.traffic_pick" and (p.button == "search" or p.button == "breath" or p.button == "sober") then
			local in_seat = current ~= nil and here and current.state == "stopped"
			if roadside.pick(p.button, who, in_seat) == "out" and current ~= nil and in_seat then
				order_out(current, true) -- the search's line says so
			end
			return
		elseif (event == "police.let_go" or event == "police.released") and not here then
			roadside.let_go(who)
			return
		elseif event == "police.arrested" then
			roadside.learned(who, "arrested") -- cuffed: a find in their car doesn't make them run
		end
	end
	local s = stop
	if s == nil or type(p) ~= "table" or type(p.person) ~= "string" or from_hex(p.person) ~= s.driver then
		return
	end
	if event == "police.traffic_pick" then
		if p.button == "licence" then
			licence(s)
		elseif p.button == "plate" then
			plate(s)
		elseif p.button == "out" then
			order_out(s)
		end
	elseif event == "police.let_go" or event == "police.released" then
		-- Not a runner: police_duty lets go of one that drives off, and says so.
		if s.state ~= "running" and s.state ~= "giving_up" then
			drive_on(s)
			end_stop("let go")
		end
	elseif event == "police.arrested" then
		end_stop("arrested")
	end
end

for _, event in { "police.duty", "police.let_go", "police.released", "police.arrested", "police.traffic_pick", "afk.pullover" } do
	vise.events.on(event, function(p: any)
		table.insert(pending, { event = event, p = p })
	end)
end
-- From the radio (backup.luau), handled at the next poll: a roadblock's outcome
-- (roadblock.luau) and the DUI checkpoint row (checkpoint.luau). Both requests come from inside viDuty.
for _, event in { "police.roadblock", "police.checkpoint" } do
	on_local(event, function(p: any)
		table.insert(pending, { event = event, p = p })
	end)
end
-- A backup unit searching for a runner you lost has eyes on the car (backup.luau).
on_local("police.unit_spotted", function(p: any)
	if type(p) == "table" and type(p.car) == "string" then
		pursuit.spotted(p.car, if type(p.by) == "string" then p.by else "a unit", stop ~= nil)
	end
end)

-- The K9 unit (k9.luau, from backup.luau): where the dog smells drugs in the stopped car,
-- answered in the same call (p.spot; nil: none), and its alert, which is cause to search.
on_local("police.k9_sniff", function(p: any)
	if type(p) == "table" and type(p.person) == "string" then
		p.spot = roadside.k9_scent(from_hex(p.person))
	end
end)
on_local("police.k9_alert", function(p: any)
	if type(p) == "table" and type(p.person) == "string" then
		roadside.k9_alert(from_hex(p.person))
	end
end)

on_local("police.patrol_car", function(p: any)
	if type(p) == "table" and type(p.car) == "string" then
		patrol_hex = p.car
	end
end)
-- The police computer's answer to police.plate_ask (in the same call).
on_local("police.plate_known", function(p: any)
	if type(p) == "table" then
		plate_known = p
	end
end)
-- The living world's cars from crimes on the road: stopped by your lights, they run or are stolen as said.
on_local("police.suspect_car", function(p: any)
	if type(p) ~= "table" or type(p.car) ~= "string" then
		return
	end
	local car = from_hex(p.car)
	if p.on == true and type(p.person) == "string" then
		suspect_cars[car] = { person = from_hex(p.person), stolen = if type(p.stolen) == "boolean" then p.stolen else nil,
			run = if p.run == true or p.run == "wanted" or p.run == "suspended" then p.run
				elseif p.run == false then false else nil, -- (false: they won't run; nil: the stop's own roll)
			charge = if type(p.charge) == "string" then p.charge else nil,
			licence = if p.licence == "suspended" or p.licence == "expired" then p.licence else nil,
			armed = p.armed == true, shooters = nil :: { string }? }
		if type(p.shooters) == "table" then
			local list = {}
			for _, h in p.shooters do
				if type(h) == "string" then
					table.insert(list, from_hex(h))
				end
			end
			suspect_cars[car].shooters = list
		end
		-- chase = true: the car is fleeing right now (a robbery's getaway speeding off in
		-- front of you): a pursuit at once, no lights needed. Not while another stop is on.
		if p.chase == true and stop == nil then
			local driver = from_hex(p.person)
			if vise.native.handle_valid(car) and vise.native.handle_valid(driver) then
				begin(car, driver, "a getaway car fleeing a crime", { stolen = suspect_cars[car].stolen == true, run = "evading" }, nil)
				if stop ~= nil and stop.driver == driver and suspect_cars[car].charge ~= nil then
					charge(driver, suspect_cars[car].charge :: string)
				end
			end
		end
	else
		suspect_cars[car] = nil
	end
end)
on_local("police.id", function(p: any)
	if type(p) == "table" and type(p.text) == "string" then
		id_answer = { text = p.text, name = if type(p.name) == "string" then p.name else nil }
	end
end)

if not vise.native.available() then
	log("natives are not available, the mod does nothing")
	return
end

-- Every frame while following: the buttons, so a quick press isn't missed.
local input = vise.input
local function down(read: string, name: string): boolean
	local f = if input ~= nil then input[read] else nil
	if type(f) ~= "function" then
		return false
	end
	local ok, v = pcall(f, name)
	return ok and v == true
end
-- D-pad left during a stop ends it (the screens' "End stop"; live 2026-12-11 it
-- did nothing): VISE's pad and the game's actions for that button, on foot
-- (game menu, script pad, frontend) and in the car (uikit.luau's read). Not
-- while a list, the computer or the Dispatch panel is up (D-pad left is their
-- "back"), nor for a press that began while one was.
local LEFT_READS = { 0xAD7FCC5B, 0x1AF81D9E, 0xA65EBAB4, 0x540B2C5C }
local ui_up = { list = false, computer = false, panel = false }
local left_was, left_swallow = false, false
local function left_down(): boolean
	local ok_p, pad = pcall(function() return input ~= nil and input.pad_is_down("DPAD_LEFT") end)
	if ok_p and pad == true then
		return true
	end
	for _, h in LEFT_READS do
		local ok, d = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, h)
		if ok and d == true then
			return true
		end
	end
	return false
end
local function read_left()
	if stop == nil then
		left_was, left_swallow = false, false
		return
	end
	local d = left_down()
	if ui_up.list or ui_up.computer or ui_up.panel then
		left_swallow = left_swallow or d
	elseif left_swallow and not d then
		left_swallow = false
	elseif d and not left_was and not left_swallow then
		press.end_stop = "D-pad left"
	end
	left_was = d
end
-- A menu that closes swallows the D-pad left press held then: the talk list's
-- "End" closes it on the press, before this part's tick reads the button, and
-- that same press ended the stop (live 2026-12-12). A press that isn't down
-- clears at the next read.
local function ui_set(key: string, p: any)
	local open = type(p) == "table" and p.open == true
	if ui_up[key] and not open then
		left_swallow = true
	end
	ui_up[key] = open
end
on_local("police.list", function(p: any)
	ui_set("list", p)
end)
on_local("police.computer_state", function(p: any)
	ui_set("computer", p)
end)
on_local("police.radio_panel", function(p: any)
	ui_set("panel", p)
end)

on_local("police.traffic_press", function(p: any)
	if on_duty and press.confirm == nil then
		press.confirm = if type(p) == "table" and type(p.by) == "string" then p.by else "D-pad down"
	end
end)

-- The car a press would pull over: a blip on it, and its line when the pick changes.
local function car_words(car: string): string
	local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
	local e = if ok and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] else nil
	return if e ~= nil then "the " .. e[2] else "the car"
end
-- The radar reading the pick's line shows: shown again while the same car is
-- picked once its speed has moved this much (2.2 m/s, about 5 mph).
local RADAR_REFRESH_MPS = 2.2
local target_reading: string? = nil
local target_speed: number? = nil
local function show_target(car: string)
	target_line = polls_now
	target_speed = if Settings.traffic_radar == true then read_speed(car) else nil
	target_reading = radar_reading(car)
	status_text(PRESS_CAP .. " to pull over " .. car_words(car) .. " ahead"
		.. (if target_reading ~= nil then " (" .. target_reading .. ")" else "") .. ".")
end
local function mark(car: string?)
	if car == target then
		-- Same car: its line again only when the radar reading has moved on.
		if car ~= nil and target_speed ~= nil and polls_now - target_line >= TARGET_LINE_POLLS then
			local now_speed = read_speed(car)
			if now_speed ~= nil and math.abs(now_speed - target_speed) >= RADAR_REFRESH_MPS
				and Radar.format(now_speed, Settings.traffic_radar_metric == true) ~= target_reading then
				show_target(car)
			end
		end
		return
	end
	target = car
	if car == nil then
		target_speed, target_reading = nil, nil
		vise.events.emit("police.map.clear", { id = TARGET_BLIP })
		return
	end
	vise.events.emit("police.map.set", { id = TARGET_BLIP, kind = "point", entity = to_hex(car), name = "Pull over", owner = "traffic" })
	if polls_now - target_line >= TARGET_LINE_POLLS then
		show_target(car)
	else
		target_speed, target_reading = nil, nil -- no line shown for this pick: nothing to refresh
	end
end

-- What a press would do now, for backup.luau (police.traffic_wants {wants}): it sends
-- D-pad down taps here only while this isn't nil.
local function wants_now(): string?
	local s = stop
	if s ~= nil then
		if hr.active(s.driver) then
			return "loudspeaker"
		elseif s.state == "pulling" then
			return "stop_now"
		elseif s.state == "following" then
			return "stop_here"
		elseif s.state == "stopped" and s.lead ~= nil and my_car == s.lead then
			return "lead"
		end
		return nil
	end
	return if target ~= nil then "pull_over" else nil
end
local function tell_wants()
	local w = if on_duty then wants_now() else nil
	if w ~= wants_was then
		wants_was = w
		vise.events.emit("police.traffic_wants", { wants = w })
	end
end

local handheld = Handheld.new({
	call = call,
	vise = vise,
	driver = stoppable_driver,
	status = status_text,
	metric = function() return Settings.traffic_radar_metric == true end,
	dispatch = function(me, reading)
		if stop ~= nil then
			status_text("Finish the current traffic stop before calling another unit.")
			return false
		end
		local range = distance(me, reading.car)
		if stoppable_driver(reading.car, me) ~= reading.driver or range == nil or range > 125 then
			status_text("Dispatch lost the clocked driver. Take a new reading.")
			return false
		end
		if (released[reading.car] or 0) > polls_now then
			status_text("That vehicle was just released.")
			return false
		end
		begin(reading.car, reading.driver, "handheld radar " .. reading.violation.evidence, { radar = reading }, nil)
		if stop == nil then return false end
		vise.events.emit("police.backup_ask", { kind = "patrol", code3 = stop.pursuit == true,
			person = to_hex(reading.driver), radar = true })
		return true
	end,
})

on_local("police.radar_unit_ready", function(p)
	local s = stop
	if s == nil or not s.radared or s.state ~= "stopped" or type(p) ~= "table" or type(p.person) ~= "string"
		or from_hex(p.person) ~= s.driver or s.speeding == nil then return end
	if s.risk ~= nil or s.run_why ~= nil or s.warrant ~= nil or s.stolen then
		s.radared = false
		status_text("The patrol unit has located the driver. Use the existing arrest interaction if warranted.")
		return
	end
	local evidence = s.speeding
	s.speeding, s.radared = nil, false
	vise.events.emit("police.ticket", { person = to_hex(s.driver), offence = "Speeding",
		amount = evidence.amount, evidence = evidence.evidence })
	vise.events.emit("police.let_go", { person = to_hex(s.driver) })
	status_text("The patrol unit issued a speeding citation for " .. evidence.evidence .. ".")
end)

on_local("police.equipment_pick", function(p)
	if not on_duty or type(p) ~= "table" or p.kind ~= "gear" or p.id ~= "handheld_radar" then return end
	local me = player_ped()
	if me ~= nil then handheld.toggle(me) end
end)

-- The key, every frame on duty (a press waits for the next poll). D-pad down taps come
-- from backup.luau as police.traffic_press, sent only while we want one.
vise.on_tick(function(dt)
	Prof.call("traffic radio", radio.tick)
	if stop ~= nil then
		pursuit.launch_tick(stop)
	end
	local read = if ui_up.list or ui_up.computer or ui_up.panel then nil else down
	local me = if on_duty and handheld.active() then player_ped() else nil
	handheld.tick(me, (tonumber(dt) or 0) * 1000, read)
	if on_duty and press.confirm == nil and down("just_pressed", PRESS_KEY) then
		press.confirm = PRESS_KEY
	end
	if on_duty then
		read_left()
	end
end)
local first = true
vise.on_tick(function()
	while true do
		if first then
			first = false
			hr.clean() -- a loudspeaker prompt a reload left
			roadside.clean() -- and a search's
			unlock_all("a reload") -- and cars locked for a stop
			pursuit.clear("a reload") -- and a pursuit's search area
			vise.events.emit("police.ask_stopped", {}) -- police_duty answers with police.duty
			log("loaded")
		end
		-- At its turn: the heavier jobs take a frame each (pace.luau).
		while not Pace.turn("traffic") do
			vise.wait(0)
		end
		local pass_t0 = Prof.begin()
		polls_now += 1
		if polls_now % RELEASED_POLLS == 0 then
			for car, until_poll in released do
				if until_poll <= polls_now then
					released[car] = nil
				end
			end
		end
		while #pending > 0 do
			handle(table.remove(pending, 1))
		end
		local t_piece = Prof.now()
		leaving_tick()
		roadside.poll()
		hud.notice_tick(POLL_MS)
		Prof.span("traffic leaving, roadside", t_piece)
		Prof.call("traffic kit poll", kit.poll)
		Prof.call("traffic patrol poll", patrol.poll)
		local me = if on_duty then player_ped() else nil
		Prof.state.stop = stop ~= nil
		if me ~= nil then
			Prof.call("traffic kit", kit.tick, me)
			Prof.call("traffic patrol", patrol.tick, me)
			local s = stop
			local ended_by = press.end_stop
			press.end_stop = nil
			if s ~= nil and ended_by ~= nil and s.state ~= "running" and s.state ~= "giving_up" and not hr.active(s.driver) then
				-- As the talk list's "Let go": every part closes the stop its own way.
				log("end stop pressed (" .. ended_by .. "): let go")
				vise.events.emit("police.let_go", { person = to_hex(s.driver) })
			end
			if s ~= nil then
				watch(me, s)
				press.confirm = nil -- a press during a stop is that stop's, used or not
			end
			Prof.call("traffic pursuit", pursuit.poll, me, stop ~= nil)
			if checkpoint.active() then
				-- You walked up to the car held at the checkpoint: an ordinary stop, already stopped.
				local cp_car, cp_driver = checkpoint.poll(me, stop ~= nil)
				if cp_car ~= nil and cp_driver ~= nil and stop == nil then
					checkpoint.handed(cp_car)
					begin(cp_car, cp_driver, "a DUI checkpoint", nil, nil) -- no lead car: stopped at once
				end
			end
			local ok_car, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
			if ok_car and vise.native.handle_valid(car) and is_police_car(car) then
				local ok_s, siren = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", car)
				local on = ok_s and siren == true
				in_police_car, my_car = true, car
				if stop == nil then
					local pressed = press.confirm
					press.confirm = nil
					if on then
						local t_ahead = Prof.now()
						local pick, driver, seen = car_ahead(me, car, target)
						Prof.span("traffic car ahead", t_ahead)
						if pressed ~= nil then
							mark(nil)
							if pick ~= nil and driver ~= nil then
								log(string.format("pull over pressed (%s): cars in front: %s", pressed, seen))
								local wanted = suspect_cars[pick]
								if wanted ~= nil and wanted.person == driver then
									-- A car from a crime on the road (the living world): it runs or is stolen as said.
									begin(pick, driver, "you pulled over a suspect car", { stolen = wanted.stolen,
										run = if wanted.run == true and wanted.stolen ~= true then "evading" else wanted.run }, car)
									if wanted.charge ~= nil then
										charge(driver, wanted.charge)
									end
									if wanted.licence ~= nil and stop ~= nil and stop.driver == driver then
										stop.licence_preset = wanted.licence -- the plate reader's hit: the owner's licence
									end
								else
									begin(pick, driver, "you pulled them over", nil, car)
								end
							else
								status_text("No car ahead to pull over.")
								log(string.format("pull over pressed (%s): no car ahead (%s)", pressed, seen))
							end
						else
							mark(if driver ~= nil then pick else nil)
						end
					else
						mark(nil)
						if pressed ~= nil then
							status_text("Turn your lights on, then " .. PRESS .. " to pull over the car ahead.")
						end
					end
				else
					mark(nil)
				end
				siren_was = on
			else
				in_police_car, my_car = false, nil
				siren_was = false
				press.confirm = nil
				mark(nil)
			end
		else
			press.confirm = nil
			mark(nil)
		end
		tell_wants()
		Prof.finish("traffic poll", pass_t0)
		Pace.done()
		vise.wait(POLL_MS)
	end
end)
end
