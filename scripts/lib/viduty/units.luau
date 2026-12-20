-- viDuty: units that come to you (require("viduty/units"); Units.new(ctx)):
-- a car and its crew, put on a road out of sight, driven to you, the crew
-- out on foot; following you when you move on; and sent away again. Used by
-- lib/viduty/backup.luau for every unit on the radio menu, and by Dispatch
-- for officers already at a scene. What the crew do once there is the
-- caller's.
--
-- The car: VISE::_CREATE_VEHICLE (as the patrol car, lib/viduty/patrol.luau)
-- on the nearest road to a point about SPAWN_M behind your car (else behind
-- you, else to a side, else ahead), facing your way. The crew:
-- VISE::_CREATE_PED beside the car, found by model among the people who
-- weren't there before, made visible (as vise-menu does for the people it
-- makes: alpha reset, visible, high priority), then seated.
--
-- Getting to you fast (2026-12-11: the first build took 26 to 45 s at 8 to
-- 14 m/s, and you said so):
--   * the driver is the best the game has (ability, aggressiveness, racing
--     modifier 1.0), the drive task takes short cuts, changes lanes and (Code
--     3) uses the oncoming lane, and its cruise speed is set again once it
--     runs;
--   * the car starts rolling (SET_VEHICLE_FORWARD_SPEED), so there is no
--     slow pull-away;
--   * a unit still over REPLACE_MIN_M away after REPLACE_POLLS on the road
--     is put on a road about REPLACE_BACK_M behind you, when you can't see
--     its car. So a unit is with you in about half a minute at worst.
-- While you drive, the unit follows your car (TASK_VEHICLE_FOLLOW); when you
-- stop it parks behind your car, a little to the traffic side, each further
-- unit behind the one before. On foot with no car near, it parks on the road
-- by you, or stops short of you.
--
-- Lights: Code 3 = lights and siren on the way; Code 2 = neither. On scene:
-- lights on, siren quiet. The switch is the one Lightbar uses
-- (_SET_VEHICLE_SPECIAL_LIGHTS; SET_VEHICLE_SIREN alone showed nothing live),
-- and what the game says about lights and sound goes to the log.
--
-- Nothing here is deleted (deletes need a game script): a unit sent away
-- drives off and the game clears it like any car once you're far.
-- Natives: the spawn and seat ones are used live in patrol.luau and arrest.
-- Traced clean (no script-thread lookups) on 2026-12-11: the lights,
-- visibility, cruise speed, racing modifier, forward speed, follow, on-screen
-- and coords/heading natives used below. ENTITY::SET_ENTITY_AS_MISSION_ENTITY
-- looks up a script thread: never called.

local Util = require("viduty/util")
local Prof = require("viduty/prof")
local ChaseBrain = require("viduty/unit_chase_brain")
local FIT_PER_POLL = 40 -- look items a unit's car gets a poll
local Units = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

Units.POLICE_CAR = "0xBF0A70C52349C98F" -- vise-validate: model-hash (stanierg2)
Units.POLICE_PRESET = 0x2CA274DE -- its police look (patrol.luau)
Units.AMBULANCE = "0x3B0670BEA7102573" -- vise-validate: model-hash (ambulance, Declasse; tools/radio/vehicles.tsv)
Units.RIOT = "0x0BB9FDEFC4BDE3DB" -- vise-validate: model-hash (riot: the police's armoured van, class 18 by itself)
-- Officers: the game's Hamlet dispatch police (s_m_x_ha_policedispatch_00,
-- s_f_x_ha_policedispatch_00; census 2026-12-09). Medics: its medical staff
-- (s_m_x_aa_medicalstaff_00, s_f_x_aa_medicalstaff_00; VISE's ped catalog).
-- Tactical: s_m_x_aa_armoredswat_00, s_m_x_aa_lightarmoredswat_00 (the same catalog).
Units.OFFICERS = { "0x14D45C85EF35F23E", "0xCD6DE0990EEE91C2" } -- vise-validate: model-hash
Units.MEDICS = { "0x7462BBDCEB2B8C3B", "0x8EB4DCF5D5E5A2D4" } -- vise-validate: model-hash
Units.SWAT = { "0xE30935864A8FDB5A", "0xF3DE794C9BFD8990" } -- vise-validate: model-hash

local CREATE_CAR = "VISE::_CREATE_VEHICLE"
local CREATE_PED = "VISE::_CREATE_PED"
local NODE = "PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING"
local DRIVE = "TASK::TASK_VEHICLE_DRIVE_TO_COORD"
local ANY_ROAD = 1
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT type
local GUN = 4 -- IS_PED_ARMED flags: a gun
-- Crews come unarmed. The one give that is safe from a VISE tick:
-- WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED "h,u32,u32->" (ped, collection, reason; traced for
-- resist.luau; the game skips a ped without an inventory). The collections are the game's
-- own loadouts (data/ai/loadouts.meta, read 2026-12-14; the hash is joaat of the lower-case
-- name, looked up by binary search at 0x011CF810):
--   lo_police_officer  the patrol officer's: pistol (holstered), stun gun, flashlight
--   lo_cop_shotgun     pistol and a pump shotgun, the shotgun in hand
--   lo_swat_heli       tactical pistol and a carbine, the carbine in hand (no flashbangs)
-- The give is queued, so what a crew member carries is read on later polls (GUN_LOOKS),
-- never in the poll of the give: before 2026-12-14 it was read at once and always said "no
-- gun". A holstered pistol is not IS_PED_ARMED either: GET_BEST_PED_WEAPON says what they
-- own. The single-weapon gives need a script thread (freeze): never used.
local GUN_SETS: { [string]: number } = { officer = 0xADBC0C67, shotgun = 0x57E18848, tactical = 0x762C7A39 }
-- 2026-12-15, seen live: that collection give lands on nobody from a VISE script, not even
-- the player. VISE::_GIVE_ITEM_TO_PED (newer VISE) gives one item with the script's task
-- token, as vise-menu does: each set's weapons as single items, one a poll (vise-menu gives
-- a kit one at a time too). A swap in the same carry slot replaces, so one item a slot.
-- A VISE without the native still gets the collection give.
local GIVE_ITEM = "VISE::_GIVE_ITEM_TO_PED"
-- The Coil Shocker (the game's taser, equipment.luau) first: best_gun never picks it, so a
-- fight draws the gun; backup.luau draws it for a runner (user 2026-12-15: "tackling or tasing").
local SHOCKER = 0xF591E1D5
local GUN_ITEMS: { [string]: { number } } = {
	officer = { SHOCKER, 0x5875B5DC }, -- Coil Shocker, Klose K17 service pistol
	shotgun = { SHOCKER, 0x5875B5DC, 0x3A7F4DE1 }, -- the Shocker, Klose K17, Shrewsbury Drifter pump shotgun
	tactical = { 0x362C337E, 0x298D4E30 }, -- Girardi ES9 pistol, Duke 556 carbine
}
local GUN_IN_HAND: { [string]: number } = { shotgun = 0x3A7F4DE1, tactical = 0x298D4E30 } -- drawn once given
local GUN_AMMO = 240 -- rounds of each given gun's ammo
local GIVE_RETRIES = 6 -- polls an item the game didn't take is offered again
local LOADOUT = 0x066532DD -- joaat("LoadOut"): the reason the game's scripts pass
local UNARMED = 0x5595784F
local NO_INVENTORY = 0xFFFFFFFF -- _INVENTORY_GET_INVENTORY_ID_FROM_PED: none
local GUN_LOOKS = { 2, 6, 14 } -- polls after the give at which the crew's guns are read back
local GUN_TRIES = 4 -- gives per seat: one that hasn't landed by the last look is given again
local SPAWN_M = 90.0 -- the car is put on a road about this far from you
local SPAWN_MIN_M, SPAWN_MAX_M = 45.0, 170.0 -- a road node outside this is no good
local NEAR_ROAD_MIN_M = 20.0 -- the last try: the road nearest you, if at least this far
local SCENE_ROAD_M = 40.0 -- a unit parked at a scene: a road at most this far from it
local FIND_M = 12.0 -- a new car or person is looked for this close to where it was asked
local LOAD_POLLS = 20 -- polls (10 s) for models to load and the create queue to take them
local FIND_POLLS = 20 -- polls (10 s) for the car or the crew to appear
local CREW_SIDE_M = 3.0 -- the crew are asked for this far to the car's right
-- Driving flags (the game's drive task reads GTA V's bits; 0x400, reverse,
-- is the one its handler sets itself): StopForPeds 0x2, SwerveAroundAllCars
-- 0x4, SteerAroundPeds 0x10, SteerAroundObjects 0x20, UseShortCutLinks
-- 0x40000, ChangeLanesAroundObstructions 0x80000; Code 3 adds
-- DriveIntoOncomingTraffic 0x200. Never StopForCars or StopAtLights.
local CALM_FLAGS = 0xC0036
local FAST_FLAGS = 0xC0236
-- The last stretch (a parking spot, a spot round a stopped car): StopForCars 0x1 and
-- SteerAroundStationaryCars 0x8 too, slowly (live 2026-12-15: units rammed your car and
-- each other's at the car a chase stopped).
local CLOSE_FLAGS = 0xC003F
local CHASE_FLAGS = CALM_FLAGS -- after a fleeing car or behind yours (see HUNT_V)
local WANDER_FLAGS = 0x36 -- driving off: as any careful driver
local FAST_V = 34.0 -- m/s asked for on the way, Code 3
local CALM_V = 20.0 -- Code 2
local FOLLOW_V = 40.0 -- behind your moving car
local LEAVE_V = 14.0
local LAUNCH_FAST_V, LAUNCH_CALM_V = 12.0, 8.0 -- the car starts at this speed
local LAUNCH_MIN_M = 50.0 -- when it has at least this far to go
local CLOSE_M = 30.0 -- nearer than this: straight to its parking spot
local CLOSE_V = 7.0
local STOP_M = 8.0 -- the drive task's stop range on the way
local CLOSE_STOP_M = 3.0 -- and into its parking spot
local THERE_M = 18.0 -- a fixed point: this close and at rest: there
local AT_DOOR_M = 10.0 -- or this close, moving or not
local PARK_AT_M = 6.0 -- its parking spot: this close and slow: there
local PARK_REST_M = 14.0 -- or this close and at rest
local PARK_NEAR_M = 25.0 -- or this close and at rest for PARK_REST_POLLS (something in the way)
local PARK_REST_POLLS = 4
local PARK_BACK_M = 9.0 -- behind your car's middle
local PARK_GAP_M = 8.0 -- each further unit, behind the one before
local PARK_SIDE_M = 1.5 -- towards the traffic side (the left: they drive on the right here)
local CAR_NEAR_M = 45.0 -- your car this close to you: units park behind it
local ROAD_NEAR_M = 30.0 -- on foot: a road this close is where they park
local ROAD_CLEAR_M = 7.0 -- but not a spot this close to you
local DRIVING_V = 4.0 -- you in a car faster than this: units follow rather than park
local FOLLOW_GAP_M = 12 -- kept behind your car
local AIM_AGAIN_M = 20.0 -- its target moved this far: aimed again
local AIM_AGAIN_CLOSE_M = 5.0 -- when it's close
local AIM_EVERY = 20 -- polls (10 s): aimed again anyway (a task the game dropped)
local STUCK_POLLS = 6 -- at rest this long away from you: it backs out
local STUCK_WALK_BACKS, STUCK_WALK_M = 3, 60.0 -- after this many back-outs this close, it parks and the crew walks
local REVERSE_MS = 2000
local REPLACE_POLLS = 40 -- polls (20 s) on the road and still far: moved up
local REPLACE_MIN_M = 70.0
local REPLACE_BACK_M = 45.0 -- to a road about this far behind you
local REPLACE_LO_M, REPLACE_HI_M = 25.0, 90.0
local REPLACE_SEEN_M = 200.0 -- a car you can see is only moved from further than this
local NEAR_ENOUGH_POLLS = 80 -- polls (40 s) on the road and within REPLACE_MIN_M: that'll do
-- Driving away from you (live 2026-12-11: put 71 m away, it drove off to 105 m first, 27 s
-- to come): after AWAY_POLLS on the road and AWAY_M further than its closest, moved up too.
local AWAY_POLLS = 12 -- polls (6 s)
local AWAY_M = 20.0
local LIGHT_TRIES = 3 -- times the lights are switched again when the game says they're off
local BOARD_POLLS = 16 -- polls (8 s) for the crew to get back in before they're seated
local LEAVE_BOARD_POLLS = 30
local LEAVE_M = 160.0 -- a unit sent away this far from you is done with
local LEAVE_POLLS = 120 -- or after this long (60 s)
local KEEP_S, KEEP_EVERY = 40.0, 40 -- crew kept from the game's cleanup, renewed every 40 polls
local ENTER_WARP_MS = 20000 -- the game seats them after this long
local SPAWN_S = 4 -- about how long a unit takes to be on the road
-- A car chase (units.chase): a backup unit this close to the fleeing car gets the game's
-- own chase task, TASK_VEHICLE_CHASE "h,h,i32->" (driver, their car, 0) with
-- SET_TASK_VEHICLE_CHASE_IDEAL_PURSUIT_DISTANCE "h,f32->" (as the game's getaway-driver
-- script does). Both handlers traced 2026-12-11 (no current-script reads); the chase is
-- script task 203 (0xCB in its give path; pause 138 and follow 68 read the same way).
-- 2026-12-15 live: the task given the fleeing CAR ended 0.5 s after every give (4 of 4);
-- the game's own scripts give it the ped to chase, so the fleeing car's driver is the
-- target now (the car only when no driver is found).
-- The chase task held (0 drops in a 61 s chase) but ran at its own gentle pace (a median
-- 9 m/s against the fleeing car's 18-28): it gets HUNT_V as its cruise speed too, and is
-- kept to 250 m (it was 150 m; units past it switched to following and back).
local CHASE_M = 250.0
local CHASE_GAP_M = 8.0
local CHASE_TASK = 203
local CHASE_AGAIN_POLLS = 6 -- the chase ended: given again at most this often (3 s)
-- Since 2026-12-14 a unit in a car chase goes for the fleeing car itself, wherever you
-- are (before, it trailed your car until it happened to be near theirs). Near the fleeing
-- car: the game's chase task; further off, or once that task has ended at once
-- CHASE_FAILS_MAX times (it was never seen to hold live): TASK_VEHICLE_FOLLOW on the fleeing
-- car, the task that keeps units behind your own car. A unit that falls well behind you
-- both is moved up sooner than outside a chase. The fleeing car at rest with a unit by it:
-- that unit stops there and its crew get out (backup.luau gives them their jobs).
local CHASE_FAILS_MAX = 2
local PIT_POLLS = 12 -- a PIT try lasts at most this long (6 s)
-- Falling behind in a car chase: the unit's engine power was raised every frame
-- (VEHICLE::SET_VEHICLE_CHEAT_POWER_INCREASE "h,f32->", BOOST 1.6 from 60 m behind). Off
-- since 2026-12-15 (user: units "rubber band after some time", crash easily): boost_tick
-- stays, nothing turns it on.
local BOOST = 1.6
-- 2026-12-18 (user: units "too slow, or too far back"; live the primary sat 55-80 m back at the
-- runner's pace): a primary or secondary over CATCH_UP_M past its gap gets CATCH_UP_BOOST and
-- FAST_FLAGS (oncoming lanes to get past traffic) until it's back in.
local CATCH_UP_M, CATCH_UP_BOOST = 15.0, 1.45 -- (35 and 1.3 the first evening: still 60-90 m back)
-- 2026-12-18 later (user: "still don't catch up fast enough"; live they held 21-24 m/s 60-130 m back
-- with FAST_FLAGS while the runner did 27-30): catching up, they drive with the runner's own wild
-- style (pursuit.luau STYLE_WILD, 30+ m/s live), asked CATCH_UP_V, and over CATCH_UP_FAR_M back a
-- bigger boost.
local CATCH_UP_FLAGS, CATCH_UP_V = 0x18023C, 45.0
local CATCH_UP_FAR_M, CATCH_UP_FAR_BOOST = 60.0, 1.8
-- After the fleeing car (2026-12-15, user: units "drive like shit, crash super easily, get
-- in the way"): a little over a runner's pace (pursuit.luau aims 27-33 m/s), on their own
-- side of the road (CHASE_FLAGS: CALM_FLAGS, no oncoming lanes; FAST_FLAGS until then).
local JOB_HOLD_S = 8.0 -- the chase brain's job for a unit is kept at least this long (see chase_think)
local HUNT_V = 36.0 -- m/s asked for after the fleeing car (46 until 2026-12-15)
local HUNT_GAP_M = 9 -- kept behind it
local HUNT_AIM_EVERY = 12 -- polls (6 s): the follow is given again anyway
local HUNT_BEHIND_M = 120.0 -- this much further from the fleeing car than you are: behind (60 until 2026-12-15)
local HUNT_REPLACE_POLLS = 40 -- polls (20 s) on the road and still behind: moved up (8 s until 2026-12-15)
local RUNNER_REST_V = 2.5 -- m/s: the fleeing car is at rest (a nudged one rolls a little)
local RUNNER_STOP_M = 30.0 -- a unit this close to it then stops there
local RUNNER_NEAR_M = 60.0 -- or this close and itself at rest (it can't get nearer)
local RUNNER_REST_POLLS = 3
-- Boxing the fleeing car in (user 2026-12-14: "they don't make any attempt to block the
-- vehicle in"): once it's slow, each unit near it drives to its own spot round it instead
-- of at its middle: in front, beside it on the side away from you, behind that side. The
-- spot behind it is yours. With it at rest and the unit at its spot: there.
local BOX_V = 9.0 -- m/s: the fleeing car slower than this
-- ... for this many polls in a row, unless it's at rest (2026-12-15: a runner held to 6-10
-- m/s with you on its bumper had units cutting in to spots round a car still on the move)
local BOX_SLOW_POLLS = 6
local BOX_NEAR_M = 70.0 -- a unit this close to it boxes it in
local BOX_THERE_M = 4.5 -- this close to its spot, itself slow, the car at rest: there
local BOX_SLOTS = { "front", "side", "rear", "rear2", "rear3" }
local BOX_POINTS = { -- metres along the car's forward and toward the far side
	front = { 6.5, 0.6 },
	side = { 0.4, 3.4 },
	rear = { -5.5, 2.6 },
	-- Units past the first three: in a line further back (live 2026-12-15, a fourth unit with
	-- no spot kept following the stopped car at chase speed into it).
	rear2 = { -13.0, 2.0 },
	rear3 = { -20.0, 2.0 },
}
-- You right behind the fleeing car (user: "they get in your way"): a unit that isn't
-- ahead of you follows your car instead of pushing in between you and them.
local LEAD_M = 35.0 -- you this close to the fleeing car lead (45 until 2026-12-18)
local LEAD_OFF_M = 60.0 -- (85 until 2026-12-18) ... and lead until you're this far back (live 2026-12-15 units switched
-- between your car and theirs every few seconds as you closed and dropped back round 45 m)
local MODE_HOLD_POLLS = 12 -- behind you / after them: kept at least 6 s
local AHEAD_OF_YOU_M = 15.0 -- a unit this much nearer to it than you is ahead: it stays on them
local CONVOY_GAP_M = 24 -- (14 until 2026-12-15: units on your bumper at chase speed)
-- A search (a runner you lost; backup.luau): from point to point inside the search circle.
local ROAM_NEXT_M = 30.0 -- this close to its point: the next one
local ROAM_AIM_EVERY = 50 -- polls (25 s): a new point anyway

export type Unit = {
	kind: string, -- "backup", "transport", "ems", "scene"
	name: string, -- its call sign, for the log and the screen
	car_model: string,
	preset: number?,
	look: { number }?, -- mod items after the preset (Util.fit_look)
	fit: any, -- its Util.LookJob while the look goes on
	crew_models: { string },
	crew_alt: { string }?, -- per seat, a model to use instead if that seat's won't load
	seats: { number }, -- each crew member's seat: -1 driver, 0 front passenger, 1 and 2 behind
	code3: boolean, -- lights and siren on the way
	phase: string, -- "spot", "load", "car", "crew", "drive", "there", "board", "leaving", "gone"
	polls: number, -- in this phase
	age: number, -- polls since asked
	tries: number, -- spawn spot tries
	x: number, y: number, z: number, heading: number, -- where the car is put
	car: string?,
	crew: { string? }, -- by slot
	asked: number, -- crew members asked for so far (one a poll, see make_one)
	before: { [string]: boolean },
	target: { x: number, y: number, z: number }?, -- where it drives to
	mode: string, -- the drive it has: "", "road", "close", "follow"
	follow_car: string?,
	lane_age: number?, -- age it last fell in behind you or left that (MODE_HOLD_POLLS)
	box_slow: number?, -- polls the fleeing car has been slow (BOX_SLOW_POLLS)
	aimed_poll: number,
	tune: number, -- polls until the running task's speed is set again (0: none)
	launch: boolean, -- start rolling with that
	rest: number, -- polls at rest while driving
	backing: number, -- polls left backing out
	backs: number,
	road_polls: number, -- polls on the road since it was put down
	closest: number, -- the nearest it has been to you since it was put down
	moved: number, -- times it was moved up
	held: boolean, -- a move-up was put off: you could see its car
	speed: number, -- its car's, at the last poll
	dist: number, -- to where it's going, at the last poll
	lights: string, -- what the game last said about its lights and sound
	light_tries: number,
	at: { x: number, y: number, z: number }?, -- fixed point to drive to (nil: you)
	place: { x: number, y: number, z: number }?, -- put the car on the road by this point, parked (no drive)
	from: { x: number, y: number, z: number }?, -- put the car on the road by this point, then drive as usual
	response_slot: number?,
	no_move_up: boolean, -- never moved up nearer you (a car passing on its own call)
	why: string?, -- why it ended, when it did
	driving_off: boolean, -- sent away, all aboard and given the drive off
	arrivals: number, -- times it got to you
	guns: { string }?, -- per seat, its gun set (a GUN_SETS key); nil: the officer's for every seat
	gun_at: { number }, -- per seat, the unit's age when its guns were given
	gun_best: { number }, -- per seat, the item the game last said is its best weapon (0: none)
	gun_tries: { number }, -- per seat, gives so far
	gun_set: string?, -- the weapon set last given (gives again use it)
	gun_queue: { [number]: { number } }, -- per seat, items still to give (one a poll)
	gun_fails: { [number]: number }, -- per seat, polls the next item wasn't taken
	gun_ready: { [number]: boolean }, -- per seat, ammo set (and the long gun drawn) once a gun landed
	at_once: boolean, -- `at` is for one stop only (units.go_to)
	runner_rest: number, -- polls the car it chases has been at rest near it
	chase_fails: number, -- times the game's chase task ended as soon as it was given
	job: any?, -- the chase brain's job for it (unit_chase_brain.luau)
	job_poll: number?, -- the poll it got that job
	pit_poll: number?, -- in a PIT: the poll it began
	pit_heading: number?, -- the fleeing car's heading then
	follow_gap: number?, -- the gap it was last told to keep behind the fleeing car
	chase_retry: number, -- the age from which the chase task may be given (again)
	boost: boolean, -- in a chase and behind: engine power raised every frame (units.boost_tick)
	boost_far: boolean?, -- ... and far behind: the bigger boost
	follow_fast: boolean?, -- the follow given with the catch-up style
	chase_ended: boolean, -- it has ended before, in this chase
	box: string?, -- its spot round the fleeing car when boxing it in: "front", "side", "rear"
	roam: { x: number, y: number, z: number, r: number }?, -- a search circle it drives round (units.roam)
	data: any, -- the caller's
}

export type You = {
	x: number, y: number, z: number,
	fx: number, fy: number, -- the way you face
	in_car: boolean,
	car: string?, -- your car, when it's near: the one you're in, else the last one
	car_near: boolean,
	cx: number, cy: number, cz: number, cfx: number, cfy: number,
	v: number, -- your car's speed while you're in it
	driving: boolean,
}

function Units.new(ctx: { call: Call, log: (string) -> (), vise: any, ped_type: () -> number? })
	local log, vise = ctx.log, ctx.vise
	-- Lag hunt (2026-12-17): any one game call of the units that takes SLOW_CALL_MS or more
	-- goes to the log by name, e.g. "units: slow call VISE::_GIVE_ITEM_TO_PED 91 ms".
	local SLOW_CALL_MS = 8
	local perf = if type(vise) == "table" and type(vise.perf) == "table" and type(vise.perf.now_ms) == "function" then vise.perf.now_ms else nil
	local raw_call = ctx.call
	local call: Call = raw_call
	if perf ~= nil then
		call = function(name: string, sig: string, ...: any)
			local from = perf()
			local function done(...: any)
				local took = perf() - from
				if took >= SLOW_CALL_MS then
					log(string.format("units: slow call %s %d ms", name, math.floor(took)))
				end
				return ...
			end
			return done(raw_call(name, sig, ...))
		end :: any
	end
	local list: { Unit } = {}
	local chase_car: string? = nil -- the fleeing car in a car chase (units.chase)
	-- The air unit's target (backup.luau sets it each poll: the chase car, someone running,
	-- a threat; nil = you). It orbits the target and, at night, lights it up.
	local air_target: string? = nil
	local AIR_ORBIT_M, AIR_HEIGHT_M = 70.0, 70.0
	local interceptor: Unit? = nil
	local intercept_until = 0
	local missing: string? = nil -- a create native this VISE doesn't have
	local polls = 0
	-- Lag (2026-12-16 live): making a crew and giving guns cost 80-180 ms a poll when all
	-- of it ran at once. Now one heavy step a poll: a car, one officer, or one gun.
	local heavy_poll = -1
	local function heavy_free(): boolean
		if heavy_poll == polls then
			return false
		end
		heavy_poll = polls
		return true
	end
	local last_car: string? = nil -- the car you were last in
	local units = {}
	units.arm = true -- settings: backup_arm (backup.luau sets it)
	units.chase_task = true -- settings: backup_chase: the game's own chase task near the fleeing car
	-- The chase brain (unit_chase_brain.luau; settings pursuit_unit_brain, _pit, _tools): each
	-- unit its own job in a car chase. backup.luau sets on_job (the radio's words for a new
	-- job) and on_ask (the units ask for spikes or a roadblock).
	units.chase_brain = true
	units.pit = true
	units.tools = true
	units.on_job = nil :: ((string, string, string) -> ())?
	units.on_ask = nil :: ((string) -> boolean)?
	local chase_from = 0 -- the poll the chase began
	local last_pit = -1000 -- the poll the last PIT began
	local asked: { [string]: boolean } = {}
	local runner_view: any = nil -- the fleeing car this poll, as the brain sees it
	local last_heading: number? = nil

	local function position(entity: string): (number?, number?, number?)
		local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
		if ok and type(x) == "number" then
			return x, y, z
		end
		return nil, nil, nil
	end
	units.position = position

	local function valid(h: string?): boolean
		return h ~= nil and vise.native.handle_valid(h)
	end
	units.valid = valid

	local function alive(p: string?): boolean
		if not valid(p) then
			return false
		end
		local ok, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
		return ok and dead == false
	end

	local function dist(ax: number, ay: number, bx: number, by: number): number
		return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
	end
	units.dist = dist

	local function finite(v: number): boolean
		return v == v and math.abs(v) < 1e6
	end

	local function seated(ped: string, car: string): boolean
		local ok, yes = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, car)
		return ok and yes == true
	end

	-- Entities of `kind` (people or vehicles) within FIND_M of a point whose
	-- model is one of `models`, as a set (the game's list in an itemset, made
	-- and destroyed within this call).
	local function near(kind: number?, x: number, y: number, z: number, models: { [string]: boolean }): ({ [string]: string }, boolean)
		local found: { [string]: string } = {}
		if kind == nil then
			return found, false
		end
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return found, false
		end
		local complete = false
		local getter = if kind == VEHICLES then "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM" else "MISC::_GET_PED_FROM_INDEXED_ITEM"
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, FIND_M, set, kind) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			complete = ok_n and type(n) == "number" and n >= 0
			for i = 0, (if complete then n else 0) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if not ok_item then complete = false end
				if ok_item then
					local ok_e, e = call(getter, "i32->h", item)
					if not ok_e then complete = false end
					if ok_e and valid(e) then
						local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", e)
						if not ok_m then complete = false end
						if ok_m and type(model) == "string" and models[string.upper(model)] then
							found[e] = string.upper(model)
						end
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return found, complete
	end

	function units.officers_near(point, models)
		return near(ctx.ped_type(), point[1], point[2], point[3], models)
	end

	function units.no_vehicles_near(point, radius: number): boolean
		local made, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not made then return false end
		local listed = call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32",
			point[1], point[2], point[3], radius, set, VEHICLES)
		local read, count = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return listed and read and count == 0
	end

	local function model_set(models: { string }): { [string]: boolean }
		local s = {}
		for _, m in models do
			s[string.upper(m)] = true
		end
		return s
	end

	-- People of one model within FIND_M of a point (k9.luau finds its dog with it).
	function units.peds_near(x: number, y: number, z: number, model: string): { string }
		local list = {}
		for ped in near(ctx.ped_type(), x, y, z, model_set({ model })) do
			table.insert(list, ped)
		end
		return list
	end

	local function present(name: string, sig: string): boolean
		-- Model 0 is refused before anything happens (an error from the native);
		-- a VISE without it can't resolve the name.
		local ok, err = pcall(vise.native.call, name, sig, "0x0000000000000000", 0, 0, 0, 0)
		return ok or string.find(tostring(err), "resolve", 1, true) == nil
	end

	-- A road node by a point: its position, and its heading (turned to face
	-- (to_x, to_y) when given: the road runs both ways).
	local function road(x: number, y: number, z: number, to_x: number?, to_y: number?): (number?, number?, number?, number?)
		local pos, dir = buffer.create(16), buffer.create(4)
		local ok, found = call(NODE, "v3,buf,buf,u32->b", x, y, z, pos, dir, ANY_ROAD)
		if not ok or found ~= true then
			return nil, nil, nil, nil
		end
		local nx, ny, nz = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
		local h = buffer.readf32(dir, 0)
		if not (finite(nx) and finite(ny) and finite(nz) and finite(h)) then
			return nil, nil, nil, nil
		end
		-- Heading 0 faces +y, forward is (-sin, cos).
		if to_x ~= nil and to_y ~= nil and (-math.sin(h)) * (to_x - nx) + math.cos(h) * (to_y - ny) < 0 then
			h += math.pi
		end
		return nx, ny, nz, h
	end

	-- You, this poll: where you are, your car, whether you're driving.
	local function you(me: string): You?
		local x, y, z = position(me)
		local ok_f, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", me)
		if x == nil or y == nil or z == nil or not ok_f or type(fx) ~= "number" or type(fy) ~= "number" then
			return nil
		end
		local s: You = { x = x, y = y, z = z, fx = fx, fy = fy, in_car = false, car = nil, car_near = false,
			cx = x, cy = y, cz = z, cfx = fx, cfy = fy, v = 0, driving = false }
		local riding = false
		local ok_in, inside = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, true, false)
		if ok_in and inside == true then
			local ok_car, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
			if ok_car and valid(car) then
				last_car = car
				riding = true
			end
		end
		local car = last_car
		if car ~= nil and not valid(car) then
			last_car, car = nil, nil
		end
		if car ~= nil then
			for _, u in list do
				if u.car == car then
					car = nil -- one of ours: nothing parks behind itself
					break
				end
			end
		end
		if car ~= nil then
			local cx, cy, cz = position(car)
			local ok_cf, cfx, cfy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", car)
			if cx ~= nil and cy ~= nil and cz ~= nil and ok_cf and type(cfx) == "number" and type(cfy) == "number"
				and dist(cx, cy, x, y) <= CAR_NEAR_M then
				s.car, s.car_near, s.in_car = car, true, riding
				s.cx, s.cy, s.cz, s.cfx, s.cfy = cx, cy, cz, cfx, cfy
				if riding then
					local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
					s.v = if type(v) == "number" then v else 0
					s.driving = s.v > DRIVING_V
				end
			end
		end
		return s
	end
	units.you = you

	-- Your patrol car, before you've sat in it (police.patrol_car).
	function units.your_car(car: string)
		if valid(car) and last_car == nil then
			last_car = car
		end
	end

	-- Lights and sound for where it is: on the way (Code 3 only), on scene
	-- (lights, no sound), leaving (off). Switched when its phase changes
	-- (`force`), and again (LIGHT_TRIES times) when the game says they're not
	-- as asked. What the game says goes to the log when it changes.
	local function light_up(u: Unit, why: string, force: boolean)
		local car = u.car
		if not valid(car) then
			return
		end
		local on, sound = u.code3, u.code3
		if (u.data and u.data.unmarked) or u.phase == "leaving" or u.phase == "gone" then
			on, sound = false, false
		elseif u.phase == "there" then
			on, sound = true, false
		end
		if force then
			u.light_tries = 0
		end
		local _, lit = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", car)
		local heard = Util.siren_heard(call, car, lit == true)
		local wrong = lit ~= on or (on and heard ~= sound)
		if force or (wrong and u.light_tries < LIGHT_TRIES) then
			if not force then
				u.light_tries += 1
			end
			call("VEHICLE::_SET_VEHICLE_AI_CAN_USE_SIREN", "h,b->", car, on)
			call("VEHICLE::SET_VEHICLE_SIREN", "h,b->", car, on)
			call("VEHICLE::_SET_VEHICLE_SPECIAL_LIGHTS", "h,b->", car, on)
			call("VEHICLE::SET_VEHICLE_HAS_MUTED_SIRENS", "h,b->", car, not sound)
			call("AUDIO::SET_SIREN_WITH_NO_DRIVER", "h,b->", car, on)
			if on and sound then
				-- The siren's sound checks who drives (live 2026-12-18: lights, no sound with the
				-- desk officers at the wheel). This flag (audio 0x18, the same setter as the two above;
				-- with true it does nothing else, traced 2026-12-18) skips that check.
				call("AUDIO::SET_SIREN_BYPASS_MP_DRIVER_CHECK", "h,b->", car, true)
			end
			_, lit = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", car)
			heard = sound and lit == true -- (just set: not asked, see Util.siren_heard)
		end
		local now = string.format("asked lights %s, siren %s; the game says lights %s, siren sound %s",
			if on then "on" else "off", if on and sound then "on" else "off", tostring(lit), tostring(heard))
		if now ~= u.lights then
			u.lights = now
			log(string.format("units: %s lights (%s): %s", u.name, why, now))
		end
	end

	-- The guns each crew member was given as items (VISE::_GIVE_ITEM_TO_PED), in give order.
	-- Seen live 2026-12-15: a given gun is owned and carried (HAS_PED_GOT_WEAPON,
	-- IS_PED_CARRYING_WEAPON) but GET_BEST_PED_WEAPON still says 0, so they are read by item.
	local given: { [string]: { number } } = {}

	-- The best weapon a person owns (an item id; 0: none), holstered or not: the game's
	-- pick, else the last gun given that they still own (the long gun before the pistol).
	local function best_gun(ped: string): number
		local _, best = call("WEAPON::GET_BEST_PED_WEAPON", "h,b,b->u32", ped, false, false)
		if type(best) == "number" and best ~= 0 and best ~= UNARMED then
			return best
		end
		local items = given[ped]
		if items ~= nil then
			for k = #items, 1, -1 do
				if items[k] ~= SHOCKER then
					local _, has = call("WEAPON::HAS_PED_GOT_WEAPON", "h,u32,i32,b->b", ped, items[k], 0, false)
					if has == true then
						return items[k]
					end
				end
			end
		end
		return 0
	end
	units.best_gun = best_gun

	-- Their best weapon into their hands. 0: they own none.
	function units.draw(ped: string): number
		local best = best_gun(ped)
		if best ~= 0 then
			call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, best, true, 0, false, false, 4)
		end
		return best
	end

	units.SHOCKER = SHOCKER
	-- They carry the Shocker (given with their guns).
	function units.has_shocker(ped: string): boolean
		local _, has = call("WEAPON::HAS_PED_GOT_WEAPON", "h,u32,i32,b->b", ped, SHOCKER, 0, false)
		return has == true
	end

	-- What's in their hand now (an item id; 0: nothing).
	local in_hand_buf = buffer.create(8)
	function units.in_hand(ped: string): number
		buffer.fill(in_hand_buf, 0, 0)
		local ok, found = call("WEAPON::GET_CURRENT_PED_WEAPON", "h,buf,i32,b->b", ped, in_hand_buf, 0, false)
		return if ok and found == true then buffer.readu32(in_hand_buf, 0) else 0
	end

	function units.holster(ped: string)
		call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, UNARMED, true, 0, false, false, 4)
	end

	-- A gun in their hands now (IS_PED_ARMED: a holstered one doesn't count).
	local function gun_out(ped: string): boolean
		local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", ped, GUN)
		return armed == true
	end
	units.gun_out = gun_out

	-- Does this crew member own a gun (as far as the game has said)?
	function units.has_gun(u: Unit, i: number): boolean
		local ped = u.crew[i]
		if not valid(ped) then
			return false
		end
		if (u.gun_best[i] or 0) ~= 0 then
			return true
		end
		local best = best_gun(ped :: string)
		u.gun_best[i] = best
		return best ~= 0 or gun_out(ped :: string)
	end

	-- A crew member's guns: one of the game's police loadouts (GUN_SETS), as single items
	-- (GUN_ITEMS) when this VISE can give them. Gives are queued by the game, so the
	-- read-back is on later polls (gun_looks).
	local no_item_give = false -- this VISE has no GIVE_ITEM

	-- The next queued item for a seat; the looks start once the last one is taken.
	local function give_next(u: Unit, i: number)
		local queue = u.gun_queue[i]
		local ped = u.crew[i]
		if queue == nil or #queue == 0 or not valid(ped) then
			u.gun_queue[i] = nil
			return
		end
		local ok, taken = call(GIVE_ITEM, "h,u32,i32->i32", ped, queue[1], 1)
		if not ok then
			no_item_give = true
			u.gun_queue[i] = nil
			log(string.format("units: %s crew %d: this VISE has no %s; the set instead", u.name, i, GIVE_ITEM))
			local hash = GUN_SETS[u.gun_set or "officer"] or GUN_SETS.officer
			call("WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED", "h,u32,u32->", ped, hash, LOADOUT)
			u.gun_at[i] = u.age
			return
		end
		if taken ~= 1 then
			u.gun_fails[i] = (u.gun_fails[i] or 0) + 1
			if u.gun_fails[i] >= GIVE_RETRIES then
				log(string.format("units: %s crew %d: the game didn't take item 0x%08X (%d tries); skipped", u.name, i, queue[1], u.gun_fails[i]))
				table.remove(queue, 1)
				u.gun_fails[i] = 0
			end
		else
			local list = given[ped :: string] or {}
			if table.find(list, queue[1]) == nil then
				table.insert(list, queue[1])
			end
			given[ped :: string] = list
			table.remove(queue, 1)
			u.gun_fails[i] = 0
		end
		if #queue == 0 then
			u.gun_queue[i] = nil
			u.gun_at[i] = u.age
		end
	end

	function units.give_guns(u: Unit, i: number, set: string?, why: string)
		local ped = u.crew[i]
		local name = if set ~= nil and GUN_SETS[set] ~= nil then set else "officer"
		if not valid(ped) then
			return
		end
		local _, inventory = call("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->u32", ped)
		u.gun_tries[i] = (u.gun_tries[i] or 0) + 1
		u.gun_set = set
		u.gun_ready[i] = nil
		u.gun_at[i] = nil
		local how
		if no_item_give then
			call("WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED", "h,u32,u32->", ped, GUN_SETS[name], LOADOUT)
			u.gun_at[i] = u.age
			how = string.format("the %s set 0x%08X", name, GUN_SETS[name])
		else
			u.gun_queue[i] = table.clone(GUN_ITEMS[name])
			u.gun_fails[i] = 0
			local items = {}
			for _, item in GUN_ITEMS[name] do
				table.insert(items, string.format("0x%08X", item))
			end
			how = string.format("the %s set as items %s", name, table.concat(items, " "))
		end
		log(string.format("units: %s crew %d guns (%s, give %d): %s asked for; inventory %s", u.name, i, why, u.gun_tries[i], how,
			if type(inventory) ~= "number" then "unread" elseif inventory == NO_INVENTORY then "NONE (the game gives nothing without one)"
			else string.format("0x%08X", inventory)))
		-- (the give itself: gun_looks, one gun a poll)
	end

	-- A gun landed: ammo for each of the set's guns they own, and the long gun into their
	-- hands (a holstered pistol stays holstered until a fight draws it).
	local function gun_landed(u: Unit, i: number, ped: string)
		u.gun_ready[i] = true
		local name = if u.gun_set ~= nil and GUN_ITEMS[u.gun_set] ~= nil then u.gun_set else "officer"
		local filled = 0
		for _, item in GUN_ITEMS[name] do
			local _, has = call("WEAPON::HAS_PED_GOT_WEAPON", "h,u32,i32,b->b", ped, item, 0, false)
			if has == true then
				local _, ammo = call("WEAPON::GET_PED_AMMO_TYPE_FROM_WEAPON", "h,u32->u32", ped, item)
				if type(ammo) == "number" and ammo ~= 0 then
					call("WEAPON::SET_PED_AMMO_BY_TYPE", "h,u32,i32,u32->", ped, ammo, GUN_AMMO, 0)
					filled += 1
				end
			end
		end
		local long = GUN_IN_HAND[name]
		if long ~= nil then
			call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, long, true, 0, false, false, 4)
		end
		log(string.format("units: %s crew %d armed: ammo for %d gun(s)%s", u.name, i, filled,
			if long ~= nil then string.format(", 0x%08X in hand", long) else ""))
	end

	-- What the crew carry, a few polls after each give (once each: the log shows whether
	-- the game's loadouts reach people VISE made).
	local function gun_looks(u: Unit)
		-- Guns once the whole crew is made (they don't hold up the making), one a poll.
		if u.phase ~= "load" and u.phase ~= "car" and u.phase ~= "crew" then
			for i in u.gun_queue do
				if not heavy_free() then
					break
				end
				give_next(u, i)
			end
		end
		for i, ped in u.crew do
			local at = u.gun_at[i]
			if at ~= nil and valid(ped) then
				local since = u.age - at
				if table.find(GUN_LOOKS, since) ~= nil then
					local best = best_gun(ped :: string)
					u.gun_best[i] = best
					local _, held = call("WEAPON::IS_PED_ARMED", "h,i32->b", ped, 7)
					log(string.format("units: %s crew %d guns %.0f s after the give: best weapon 0x%08X, in hand: a gun %s, anything %s",
						u.name, i, since / 2, best, tostring(gun_out(ped :: string)), tostring(held == true)))
					if best ~= 0 and not u.gun_ready[i] then
						gun_landed(u, i, ped :: string)
					end
					-- Not landed by the last look: give again (the crew may not have been ready).
					if best == 0 and since == GUN_LOOKS[#GUN_LOOKS] and (u.gun_tries[i] or 0) < GUN_TRIES then
						units.give_guns(u, i, u.gun_set, "again")
					end
				end
			end
		end
	end

	-- A new crew member: made visible as vise-menu does for the people it
	-- makes, and what the game says about them, to the log.
	function units.show_officer(ped: string, name: string, i: number, model: string)
		local _, was = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)
		call("ENTITY::RESET_ENTITY_ALPHA", "h->", ped)
		call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", ped, true)
		call("ENTITY::_ENSURE_ENTITY_IS_HIGH_PRIORITY", "h,b,b->", ped, true, true)
		local _, now = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)
		-- Live 2026-12-11: crews read alpha 0 after the reset where you read 255 (see-through?):
		-- fully opaque on purpose. SET_ENTITY_ALPHA "h,i32,b->" (handle +0, alpha +0x10, skin
		-- +0x18), handler 0x03C12E30: native lock, handle null-checked; d6 trace as the reset's.
		local _, reset_alpha = call("ENTITY::GET_ENTITY_ALPHA", "h->i32", ped)
		call("ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", ped, 255, false)
		local _, alpha = call("ENTITY::GET_ENTITY_ALPHA", "h->i32", ped)
		log(string.format("units: %s crew %d (model %s): the game says visible %s, then %s; alpha %s after the reset, %s after setting 255",
			name, i, model, tostring(was), tostring(now), tostring(reset_alpha), tostring(alpha)))
	end

	local function show(u: Unit, ped: string, i: number)
		units.show_officer(ped, u.name, i, u.crew_models[i])
		-- Police carry guns; medics, firefighters and tow or coroner crews don't.
		if units.arm and u.kind ~= "ems" and u.kind ~= "fire" and u.kind ~= "recovery" then
			units.give_guns(u, i, if u.guns ~= nil then u.guns[i] else nil, "new")
		end
	end

	-- The crew as the game sees them now (when they get out).
	local function crew_seen(u: Unit, why: string)
		for i, ped in u.crew do
			if valid(ped) then
				local _, vis = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)
				local _, screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", ped)
				local _, alpha = call("ENTITY::GET_ENTITY_ALPHA", "h->i32", ped)
				log(string.format("units: %s crew %d %s: the game says visible %s, on your screen %s, alpha %s",
					u.name, i, why, tostring(vis), tostring(screen), tostring(alpha)))
			end
		end
	end

	-- Asks for a unit. Returns it at once (phase "spot"); poll() moves it on.
	-- spec: kind, name?, car_model, preset?, crew_models, seats, code3, at?, place?, from?, no_move_up?, data?
	-- (from = {x, y, z}: put on the road nearest that point, then it drives to `at` or you as usual;
	-- no_move_up = true: never moved up nearer you, it just drives. Both for the living world's cars.)
	function units.order(spec: any): Unit?
		if missing ~= nil then
			log("units: no " .. spec.kind .. " (this VISE has no " .. missing .. ")")
			return nil
		end
		local u: Unit = {
			kind = spec.kind, name = if type(spec.name) == "string" then spec.name else spec.kind,
			car_model = spec.car_model, preset = spec.preset, look = spec.look, fit = nil, crew_models = spec.crew_models, crew_alt = spec.crew_alt,
			seats = spec.seats, code3 = spec.code3 == true, phase = "spot", polls = 0, age = 0, tries = 0,
			x = 0, y = 0, z = 0, heading = 0, car = nil, crew = {}, asked = 0, before = {}, target = nil, mode = "",
			follow_car = nil, aimed_poll = 0, tune = 0, launch = false, rest = 0, backing = 0, backs = 0,
			road_polls = 0, closest = math.huge, moved = 0, held = false, speed = 0, dist = SPAWN_M, lights = "", light_tries = 0,
			at = spec.at, place = spec.place, from = spec.from, response_slot = spec.response_slot, no_move_up = spec.no_move_up == true, why = nil, driving_off = false, arrivals = 0, data = spec.data,
			guns = spec.guns, gun_at = {}, gun_best = {}, gun_tries = {}, gun_queue = {}, gun_fails = {}, gun_ready = {}, at_once = false, runner_rest = 0, chase_fails = 0, chase_retry = 0, boost = false, chase_ended = false,
			box = nil, roam = nil,
		}
		table.insert(list, u)
		log(string.format("units: %s asked for (%s, %d crew, %s)", u.name, u.kind, #u.crew_models,
			if u.code3 then "Code 3" else "Code 2"))
		return u
	end

	local function finish(u: Unit, why: string)
		if u.phase ~= "gone" then
			u.phase, u.why = "gone", why
			log(string.format("units: %s done: %s", u.name, why))
			for _, m in u.crew_models do
				call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", m)
			end
			call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", u.car_model)
		end
	end
	units.finish = finish

	-- The spawn spot: a road node near a point SPAWN_M from you, behind first.
	local function spot(u: Unit, s: You): boolean
		if u.kind == "air" then
			u.x, u.y, u.z, u.heading = s.x - s.fx * 140, s.y - s.fy * 140, s.z + 125, math.atan2(-s.fx, s.fy)
			u.dist = 140
			return true
		end
		local f = u.from
		if u.place == nil and f ~= nil and u.tries == 0 then
			-- A road by a given point, then the usual drive; none there: the usual spot.
			u.tries += 1
			local nx, ny, nz, h = road(f.x, f.y, f.z, nil, nil)
			if nx ~= nil and ny ~= nil and nz ~= nil and h ~= nil and dist(nx, ny, f.x, f.y) <= SCENE_ROAD_M then
				u.x, u.y, u.z, u.heading = nx, ny, nz + 0.5, h
				u.dist = dist(nx, ny, s.x, s.y)
				log(string.format("units: %s on a road %.0f m from the point it was asked from", u.name, dist(nx, ny, f.x, f.y)))
				return true
			end
			log(string.format("units: %s: no road within %d m of the point it was asked from; the usual spot", u.name, SCENE_ROAD_M))
			u.tries = 0
			u.from = nil
		end
		local p = u.place
		if p ~= nil and (p :: any).exact == true then
			-- Parked exactly here, facing (place.heading): the spike strip unit at the roadside.
			u.x, u.y, u.z, u.heading = p.x, p.y, p.z + 0.5, (p :: any).heading or 0.0
			log(string.format("units: %s parked at the spot it was given", u.name))
			return true
		end
		if p ~= nil then
			-- Parked at a scene: the road by it, else next to it.
			u.tries += 1
			local nx, ny, nz, h = road(p.x, p.y, p.z, nil, nil)
			if nx ~= nil and ny ~= nil and nz ~= nil and h ~= nil and dist(nx, ny, p.x, p.y) <= SCENE_ROAD_M then
				u.x, u.y, u.z, u.heading = nx, ny, nz + 0.5, h
				log(string.format("units: %s parked on a road %.0f m from the scene", u.name, dist(nx, ny, p.x, p.y)))
				return true
			end
			u.x, u.y, u.z, u.heading = p.x + 6.0, p.y, p.z + 0.5, 0.0
			log(string.format("units: %s parked next to the scene (no road within %d m)", u.name, SCENE_ROAD_M))
			return true
		end
		u.tries += 1
		-- Behind your car (the road you're on), behind you, left, right, ahead; then the road nearest you.
		local fx, fy = s.fx, s.fy
		if u.response_slot ~= nil then
			local direction = (u.response_slot - 1) * math.pi / 4 + (u.tries - 1) * math.pi / 7
			local radius = SPAWN_M + (u.tries - 1) * 10
			local nx, ny, nz, h = road(s.x + math.cos(direction) * radius, s.y + math.sin(direction) * radius, s.z, s.x, s.y)
			if nx ~= nil and ny ~= nil and nz ~= nil and h ~= nil and math.abs(nz - s.z) < 12 then
				local distance = dist(nx, ny, s.x, s.y)
				local taken = false
				for _, other in list do
					if other ~= u and other.phase ~= "spot" and other.phase ~= "gone"
						and dist(nx, ny, other.x, other.y) < 16 then taken = true; break end
				end
				if not taken and distance >= SPAWN_MIN_M and distance <= SPAWN_MAX_M then
					u.x, u.y, u.z, u.heading, u.dist = nx, ny, nz + 0.5, h, distance
					return true
				end
			end
			if u.tries >= 6 then finish(u, "no separate approach road found") end
			return false
		end
		local dirs = { { -s.cfx, -s.cfy }, { -fx, -fy }, { -fy, fx }, { fy, -fx }, { fx, fy } }
		local d = dirs[u.tries]
		local lx, ly = if d ~= nil then s.x + d[1] * SPAWN_M else s.x, if d ~= nil then s.y + d[2] * SPAWN_M else s.y
		local nx, ny, nz, h = road(lx, ly, s.z, s.x, s.y)
		if nx ~= nil and ny ~= nil and nz ~= nil and h ~= nil then
			local m = dist(nx, ny, s.x, s.y)
			local lo = if d ~= nil then SPAWN_MIN_M else NEAR_ROAD_MIN_M
			if m >= lo and m <= SPAWN_MAX_M then
				u.x, u.y, u.z, u.heading = nx, ny, nz + 0.5, h
				u.dist = m
				log(string.format("units: %s on a road %.0f m from you (try %d)", u.name, m, u.tries))
				return true
			end
		end
		if d == nil then
			-- No road around: behind you, off road.
			u.x, u.y, u.z, u.heading = s.x - fx * 40.0, s.y - fy * 40.0, s.z + 0.5, math.atan2(-fx, fy)
			u.dist = 40
			log(string.format("units: %s: no road found, behind you off the road", u.name))
			return true
		end
		return false
	end

	local function load_tick(u: Unit)
		local all = true
		local ok_c, car_ok = call("STREAMING::HAS_MODEL_LOADED", "u64->b", u.car_model)
		all = ok_c and car_ok == true
		for i, m in u.crew_models do
			local ok_p, ped_ok = call("STREAMING::HAS_MODEL_LOADED", "u64->b", m)
			all = all and ok_p and ped_ok == true
			-- Half the wait gone and this seat's model still not loaded: its other model.
			local alt = if u.crew_alt ~= nil then u.crew_alt[i] else nil
			if not (ok_p and ped_ok == true) and alt ~= nil and alt ~= m and u.polls >= LOAD_POLLS // 2 then
				u.crew_models[i] = alt
				call("STREAMING::REQUEST_MODEL", "u64->", alt)
				log(string.format("units: %s crew %d: model %s didn't load; %s instead", u.name, i, m, alt))
			end
		end
		if not all then
			if u.polls >= LOAD_POLLS then
				finish(u, "the models did not load in time")
			end
			return
		end
		if not heavy_free() then
			return
		end
		u.before = near(VEHICLES, u.x, u.y, u.z, model_set({ u.car_model }))
		local ok, r = call(CREATE_CAR, "u64,v3,f32->i32", u.car_model, u.x, u.y, u.z, u.heading)
		if not ok then
			missing = CREATE_CAR
			finish(u, "this VISE has no " .. CREATE_CAR)
		elseif r == 1 then
			u.phase, u.polls = "car", 0
		elseif r ~= 0 or u.polls >= LOAD_POLLS then
			finish(u, string.format("the game didn't take the car (%s)", tostring(r)))
		end
	end

	-- The next crew member, beside the car. One a poll (2026-12-19 live: VISE::_CREATE_PED
	-- took 12-96 ms each, and two in one poll made frames of 60-120 ms).
	local function make_one(u: Unit)
		local i = u.asked + 1
		local m = u.crew_models[i]
		if m == nil then
			return
		end
		u.asked = i
		local rx, ry = math.cos(u.heading), math.sin(u.heading) -- the car's right
		local off = CREW_SIDE_M + (i - 1) * 1.5
		call(CREATE_PED, "u64,v3,f32->i32", m, u.x + rx * off, u.y + ry * off, u.z, u.heading)
	end

	local function car_tick(u: Unit)
		local nearby = near(VEHICLES, u.x, u.y, u.z, model_set({ u.car_model }))
		for car in nearby do
			if not u.before[car] then
				u.car = car
				if u.preset ~= nil then
					call("VEHICLE::_APPLY_VEHICLE_PRESET_BY_HASH", "h,u32->", car, u.preset)
				end
				if u.look ~= nil then
					local job, why = Util.fit_look(call, car, u.look)
					u.fit = job
					if job == nil then
						log(string.format("units: %s's look: %s", u.name, tostring(why)))
					end
				end
				call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", car, true, true, false)
				if u.kind == "air" then call("VEHICLE::SET_HELI_BLADES_FULL_SPEED", "h->", car) end
				-- The crew next: those of their models here already are not them.
				u.before = near(ctx.ped_type(), u.x, u.y, u.z, model_set(u.crew_models))
				make_one(u)
				heavy_free()
				u.phase, u.polls = "crew", 0
				log(string.format("units: %s car there after %d poll(s)", u.name, u.age))
				return
			end
		end
		if u.polls >= FIND_POLLS then
			finish(u, "the car did not appear")
		end
	end

	local function crew_tick(u: Unit)
		local car = u.car
		if not valid(car) then
			finish(u, "the car is gone")
			return
		end
		if u.asked < #u.crew_models and u.polls < FIND_POLLS and heavy_free() then
			make_one(u)
		end
		local nearby = near(ctx.ped_type(), u.x, u.y, u.z, model_set(u.crew_models))
		for ped, model in nearby do
			if not u.before[ped] and table.find(u.crew, ped) == nil then
				for i, m in u.crew_models do
					if u.crew[i] == nil and string.upper(m) == model then
						u.crew[i] = ped
						show(u, ped, i)
						call("PED::SET_PED_INTO_VEHICLE", "h,h,i32->", ped, car, u.seats[i])
						call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
						call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", ped, KEEP_S)
						break
					end
				end
			end
		end
		local n = 0
		for i = 1, #u.crew_models do
			if u.crew[i] ~= nil then
				n += 1
			end
		end
		if n == #u.crew_models or (u.polls >= FIND_POLLS and u.crew[1] ~= nil) then
			local sitting = 0
			for _, ped in u.crew do
				if valid(ped) and seated(ped :: string, car :: string) then
					sitting += 1
				end
			end
			log(string.format("units: %s crew found %d of %d; the game says %d sit in the car", u.name, n, #u.crew_models, sitting))
			local driver = u.crew[1]
			if valid(driver) then
				call("PED::SET_DRIVER_ABILITY", "h,f32->", driver, 1.0)
				call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", driver, if u.code3 then 1.0 else 0.6)
				call("PED::SET_DRIVER_RACING_MODIFIER", "h,f32->", driver, 1.0)
			end
			u.phase, u.polls = if u.place ~= nil then "there" else "drive", 0
			u.aimed_poll, u.road_polls, u.launch = -AIM_EVERY, 0, u.place == nil
			u.closest = math.huge
			if u.kind ~= "air" then light_up(u, if u.place ~= nil then "at the scene" else "setting off", true) end
		elseif u.polls >= FIND_POLLS then
			finish(u, "no driver appeared")
		end
	end

	-- Its place among the units that park by you (0: nearest your car).
	local function slot(u: Unit): number
		local n = 0
		for _, o in list do
			if o == u then
				break
			end
			if o.at == nil and o.place == nil and o.phase ~= "gone" and o.phase ~= "leaving" then
				n += 1
			end
		end
		return n
	end

	-- Where it parks: behind your car to the traffic side; on foot, on the
	-- road by you, else short of you on its way in. (cx, cy): its car now.
	local function parking(u: Unit, s: You, cx: number, cy: number): (number, number, number)
		local n = slot(u)
		local back = PARK_BACK_M + n * PARK_GAP_M
		if s.car_near then
			return s.cx - s.cfx * back - s.cfy * PARK_SIDE_M, s.cy - s.cfy * back + s.cfx * PARK_SIDE_M, s.cz
		end
		local nx, ny, nz, h = road(s.x, s.y, s.z, nil, nil)
		if nx ~= nil and ny ~= nil and nz ~= nil and h ~= nil then
			local m = dist(nx, ny, s.x, s.y)
			if m <= ROAD_NEAR_M and m >= ROAD_CLEAR_M then
				local along = n * PARK_GAP_M
				return nx + math.sin(h) * along, ny - math.cos(h) * along, nz
			end
		end
		local m = dist(cx, cy, s.x, s.y)
		if m < 1.0 then
			return s.x, s.y, s.z
		end
		return s.x + (cx - s.x) / m * back, s.y + (cy - s.y) / m * back, s.z
	end

	-- true: the driver has the drive order (false: no crew or car, or the task failed).
	local function drive(u: Unit, x: number, y: number, z: number, close: boolean): boolean
		local driver, car = u.crew[1], u.car
		if not valid(driver) or not valid(car) then
			return false
		end
		local v = if close then CLOSE_V elseif u.code3 then FAST_V else CALM_V
		local ok = call(DRIVE, "h,h,v3,f32,i32,u32,i32,f32,f32->", driver, car, x, y, z,
			v, 0, 0, if close then CLOSE_FLAGS elseif u.code3 then FAST_FLAGS else CALM_FLAGS, if close then CLOSE_STOP_M else STOP_M,
			if close then CLOSE_M + 10 else 0.0)
		u.target, u.mode, u.aimed_poll = { x = x, y = y, z = z }, if close then "close" else "road", u.age
		u.follow_car = nil
		u.tune = if close then 0 else 1
		return ok == true
	end

	local function follow(u: Unit, s: You)
		local driver, car = u.crew[1], u.car
		if not valid(driver) or not valid(car) or s.car == nil then
			return
		end
		call("TASK::TASK_VEHICLE_FOLLOW", "h,h,h,f32,i32,i32,b->", driver, car, s.car, FOLLOW_V,
			if u.code3 then FAST_FLAGS else CALM_FLAGS, FOLLOW_GAP_M, false)
		if u.mode ~= "follow" then
			log(string.format("units: %s is following your car (%.0f m behind)", u.name, u.dist))
		end
		u.target, u.mode, u.aimed_poll, u.follow_car = { x = s.x, y = s.y, z = s.z }, "follow", u.age, s.car
		u.tune = 1
	end

	-- Still far after REPLACE_POLLS on the road: onto a road behind you, if
	-- you can't see its car. true: moved.
	local function move_up(u: Unit, s: You, d: number): boolean
		local car = u.car :: string
		local _, seen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", car)
		if seen == true and d < REPLACE_SEEN_M then
			if not u.held then
				u.held = true
				log(string.format("units: %s is %.0f m away after %.0f s, but you can see it: left to drive", u.name, d, u.road_polls / 2))
			end
			u.road_polls -= 6
			return false
		end
		local bx, by = if s.car_near then -s.cfx else -s.fx, if s.car_near then -s.cfy else -s.fy
		for _, dir in { { bx, by }, { -by, bx }, { by, -bx } } do
			local nx, ny, nz, h = road(s.x + dir[1] * REPLACE_BACK_M, s.y + dir[2] * REPLACE_BACK_M, s.z, s.x, s.y)
			if nx ~= nil and ny ~= nil and nz ~= nil and h ~= nil then
				local m = dist(nx, ny, s.x, s.y)
				if m >= REPLACE_LO_M and m <= REPLACE_HI_M then
					call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", car, nx, ny, nz + 0.5, false, false, false, 0.0)
					call("ENTITY::SET_ENTITY_HEADING", "h,f32->", car, h)
					u.moved += 1
					log(string.format("units: %s moved up (%d): it was %.0f m away after %.0f s on the road; now on a road %.0f m from you",
						u.name, u.moved, d, u.road_polls / 2, m))
					u.road_polls, u.held, u.rest, u.backing = 0, false, 0, 0
					u.closest = math.huge
					u.target, u.mode, u.launch = nil, "", false
					return true
				end
			end
		end
		u.road_polls -= 10 -- no road there: again in 5 s
		return false
	end

	local function arrive(u: Unit, d: number, why: string)
		local driver = u.crew[1]
		if valid(driver) then
			call("TASK::CLEAR_PED_TASKS", "h,b->", driver, false)
		end
		u.phase, u.polls, u.mode, u.target = "there", 0, "", nil
		u.arrivals += 1
		if u.at_once then
			u.at, u.at_once = nil, false -- units.go_to: from here on it follows you again
		end
		log(string.format("units: %s there after %.0f s (%s; %.0f m from its spot, %.1f m/s; moved up %d time(s))",
			u.name, u.age / 2, why, d, u.speed, u.moved))
		light_up(u, "on scene", true)
	end

	-- A search: the next point inside the circle, on a road; never "there".
	local function roam_tick(u: Unit, d: number)
		local r = u.roam :: any
		if u.mode == "roam" and u.target ~= nil and d > ROAM_NEXT_M and u.age - u.aimed_poll < ROAM_AIM_EVERY then
			return
		end
		for _ = 1, 4 do
			local a = math.random() * math.pi * 2
			local m = math.sqrt(math.random()) * r.r
			local nx, ny, nz = road(r.x + math.cos(a) * m, r.y + math.sin(a) * m, r.z)
			if nx ~= nil and ny ~= nil and nz ~= nil and math.abs(nz - r.z) <= 25 then
				if drive(u, nx, ny, nz, false) then
					u.mode = "roam"
					log(string.format("units: %s searching: on to a point %.0f m from the middle of the search", u.name,
						dist(nx, ny, r.x, r.y)))
					return
				end
			end
		end
		u.aimed_poll = u.age -- no road found: again in a while
	end

	-- Its spot round the fleeing car (BOX_POINTS); the side away from you.
	local function box_point(u: Unit, s: You, runner: string, rx: number, ry: number): (number?, number?)
		local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", runner)
		if not ok or type(fx) ~= "number" or type(fy) ~= "number" or not finite(fx) or not finite(fy) then
			return nil, nil
		end
		local n = math.sqrt(fx * fx + fy * fy)
		if n < 0.1 then
			return nil, nil
		end
		fx, fy = fx / n, fy / n
		local gx, gy = fy, -fx -- its right
		-- The far side from you; its left (the driver's door) when you're right behind it.
		local side = if (s.x - rx) * gx + (s.y - ry) * gy < -1.0 then 1 else -1
		if u.box == nil then
			local taken: { [string]: boolean } = {}
			for _, o in list do
				if o ~= u and o.box ~= nil and o.phase == "drive" then
					taken[o.box] = true
				end
			end
			for _, k in BOX_SLOTS do
				if not taken[k] then
					u.box = k
					break
				end
			end
			if u.box == nil then
				return nil, nil -- every spot taken: it stops behind as before
			end
		end
		local pt = BOX_POINTS[u.box :: string]
		return rx + fx * pt[1] + gx * pt[2] * side, ry + fy * pt[1] + gy * pt[2] * side
	end

	-- The fleeing car slow and this unit near it: to its spot round it. true: handled.
	local function box_tick(u: Unit, s: You, runner: string, rx: number, ry: number, rz: number, rv: number,
		cx: number, cy: number, v: number, d: number): boolean
		u.box_slow = if rv < BOX_V then (u.box_slow or 0) + 1 else 0
		if u.kind ~= "backup" or rv >= BOX_V or d > BOX_NEAR_M or (u.mode ~= "box" and rv >= RUNNER_REST_V and (u.box_slow or 0) < BOX_SLOW_POLLS) then
			if u.mode == "box" then
				u.mode = "" -- it's off again: the chase below takes over at once
			end
			return false
		end
		local bx, by = box_point(u, s, runner, rx, ry)
		if bx == nil or by == nil then
			return false
		end
		local bd = dist(cx, cy, bx, by)
		u.dist = bd
		if rv < RUNNER_REST_V and bd <= BOX_THERE_M and v < 2.0 then
			u.runner_rest += 1
			if u.runner_rest >= 2 then
				u.runner_rest = 0
				arrive(u, bd, "boxing the fleeing car in (" .. tostring(u.box) .. ")")
				return true
			end
		else
			u.runner_rest = 0
		end
		local t = u.target
		if u.mode ~= "box" or t == nil or dist(t.x, t.y, bx, by) > 3.0 or u.age - u.aimed_poll >= 6 then
			local first = u.mode ~= "box"
			if drive(u, bx, by, rz, true) then
				u.mode = "box"
				if first then
					log(string.format("units: %s boxing the fleeing car in: its spot is %s (%.0f m off, the car at %.1f m/s)",
						u.name, tostring(u.box), bd, rv))
				end
			end
		end
		return true
	end

	-- You right behind the fleeing car and this unit not ahead of you: it follows your car.
	local function convoy_tick(u: Unit, s: You, rx: number, ry: number, rv: number, d: number): boolean
		local yours = dist(s.x, s.y, rx, ry)
		local settled = u.age - (u.lane_age or -1000) < MODE_HOLD_POLLS
		local stay
		if not s.driving or s.car == nil or rv < BOX_V then
			stay = false
		elseif u.mode == "convoy" then
			stay = settled or (yours <= LEAD_OFF_M and d >= yours - AHEAD_OF_YOU_M)
		else
			stay = not settled and yours <= LEAD_M and d >= yours - AHEAD_OF_YOU_M
		end
		if not stay then
			if u.mode == "convoy" then
				u.mode, u.lane_age = "", u.age
			end
			return false
		end
		if u.mode ~= "convoy" or u.follow_car ~= s.car or u.age - u.aimed_poll >= HUNT_AIM_EVERY then
			local driver, car = u.crew[1], u.car
			call("TASK::TASK_VEHICLE_FOLLOW", "h,h,h,f32,i32,i32,b->", driver, car, s.car, HUNT_V, CHASE_FLAGS, CONVOY_GAP_M, false)
			if u.mode ~= "convoy" then
				u.lane_age = u.age
				log(string.format("units: %s falls in behind you (you're %.0f m from the fleeing car, it's %.0f m)", u.name, yours, d))
			end
			u.target, u.mode, u.aimed_poll, u.follow_car = { x = s.x, y = s.y, z = s.z }, "convoy", u.age, s.car
			u.tune = 1
		end
		return true
	end

	-- The chase brain's job for this unit, driven. true: handled.
	local function job_tick(u: Unit, runner: string, rz: number, rv: number, cx: number, cy: number, d: number): boolean
		local job = u.job :: any
		local driver, car = u.crew[1], u.car
		local r = runner_view
		u.boost = false -- (a primary or secondary far back: on again below)
		if job.job == "unstick" then
			if u.backing == 0 then
				u.backs += 1
				u.backing = 3
				u.mode, u.target = "", nil
				call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", driver, car, if u.backs % 2 == 0 then 13 else 14, REVERSE_MS)
			end
			return true
		elseif job.job == "primary" or job.job == "secondary" then
			local gap = job.gap or HUNT_GAP_M
			local behind = d > gap + CATCH_UP_M
			u.boost = behind
			u.boost_far = d > gap + CATCH_UP_FAR_M
			if u.mode ~= "hunt" or u.follow_car ~= runner or u.follow_gap ~= gap or u.follow_fast ~= behind or u.age - u.aimed_poll >= HUNT_AIM_EVERY then
				call("TASK::TASK_VEHICLE_FOLLOW", "h,h,h,f32,i32,i32,b->", driver, car, runner, if behind then CATCH_UP_V else HUNT_V, if behind then CATCH_UP_FLAGS else CHASE_FLAGS, math.floor(gap), false)
				u.target, u.mode, u.aimed_poll, u.follow_car, u.follow_gap, u.follow_fast = { x = r.x, y = r.y, z = rz }, "hunt", u.age, runner, gap, behind
				u.tune = 1
			end
			return true
		elseif job.job == "parallel" or job.job == "cutoff" then
			local px, py = ChaseBrain.point(r, job)
			if px == nil or py == nil then
				return false
			end
			local t = u.target
			if u.mode == job.job and t ~= nil and dist(t.x, t.y, px, py) <= 35 and u.age - u.aimed_poll < 8 then
				return true
			end
			local nx, ny, nz = road(px, py, rz)
			if nx == nil or ny == nil or nz == nil or math.abs(nz - rz) > 12 then
				return false -- no road there: it follows the car meanwhile
			end
			local close = job.job == "cutoff" and dist(cx, cy, nx, ny) <= CLOSE_M
			if drive(u, nx, ny, nz, close) then
				u.mode = job.job
				u.tune = if close then 0 else 1
			end
			return true
		elseif job.job == "pit" then
			-- At the corner just behind it, a little faster than it, aimed where it will be.
			local lead = rv * 0.6
			local px, py = ChaseBrain.pit_point(r, job.side or 1)
			px, py = px + r.fx * lead, py + r.fy * lead
			call(DRIVE, "h,h,v3,f32,i32,u32,i32,f32,f32->", driver, car, px, py, rz, rv + 4.0, 0, 0, FAST_FLAGS, 0.0, 0.0)
			u.target, u.mode, u.aimed_poll, u.follow_car = { x = px, y = py, z = rz }, "pit", u.age, nil
			u.tune = 0
			return true
		end
		return false
	end

	-- The chase brain, once a poll: what each backup unit in the chase does now.
	local function chase_think()
		local runner = chase_car
		if not units.chase_brain or runner == nil or not valid(runner) then
			runner_view, last_heading = nil, nil
			return
		end
		local rx, ry = position(runner)
		local ok_f, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", runner)
		local _, rspeed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", runner)
		local _, heading = call("ENTITY::GET_ENTITY_HEADING", "h->f32", runner)
		if rx == nil or ry == nil or not ok_f or type(fx) ~= "number" or type(fy) ~= "number" or not finite(fx) or not finite(fy) then
			runner_view = nil
			return
		end
		local n = math.sqrt(fx * fx + fy * fy)
		if n < 0.1 then
			runner_view = nil
			return
		end
		local turn = 0
		if type(heading) == "number" and last_heading ~= nil then
			local dh = (heading - last_heading + 540) % 360 - 180
			turn = dh / 0.5 -- degrees a second (a poll is 0.5 s)
		end
		last_heading = if type(heading) == "number" then heading else nil
		local r = { x = rx, y = ry, v = if type(rspeed) == "number" then rspeed else 0, fx = fx / n, fy = fy / n, turn = turn, people = 0 }
		runner_view = r
		local views = {}
		local by_name: { [string]: Unit } = {}
		for _, u in list do
			if u.kind == "backup" and u.phase == "drive" and u.at == nil and u ~= interceptor and valid(u.car) then
				local cx, cy = position(u.car)
				if cx ~= nil and cy ~= nil then
					by_name[u.name] = u
					table.insert(views, { name = u.name, x = cx, y = cy, v = u.speed or 0, job = if u.job ~= nil then u.job.job else nil,
						job_s = (polls - (u.job_poll or polls)) * 0.5, rest_s = u.rest * 0.5,
						pit_s = if u.pit_poll ~= nil then (polls - u.pit_poll) * 0.5 else nil })
				end
			end
		end
		local you_pos = units.you_view
		local plan = ChaseBrain.plan({
			runner = r,
			you = you_pos or { x = 0, y = 0, driving = false },
			units = views,
			chase_s = (polls - chase_from) * 0.5,
			pit = units.pit,
			since_pit_s = (polls - last_pit) * 0.5,
			tools = units.tools,
			spikes_asked = asked.spikes == true,
			roadblock_asked = asked.roadblock == true,
		})
		for name, job in plan.jobs do
			local u = by_name[name]
			if u == nil then
				continue
			end
			local was = if u.job ~= nil then u.job.job else nil
			if job.job == "pit" and u.pit_poll == nil then
				u.pit_poll, u.pit_heading, last_pit = polls, heading, polls
			end
			-- A job is kept JOB_HOLD_S (each new job is a new drive order: live 2026-12-18 units
			-- swapped every 1-3 s, primary/convoy/parallel, and crawled), unless it must change.
			local forced = job.job == "box" or job.job == "unstick" or job.job == "pit" or job.job == "primary"
				or was == "pit" or was == "box" or was == "unstick" or was == "convoy" -- (you fell back: a unit takes the lead at once)
			if was ~= nil and was ~= job.job and not forced and (polls - (u.job_poll or polls)) * 0.5 < JOB_HOLD_S then
				continue
			end
			if was ~= job.job then
				u.job_poll = polls
				log(string.format("units: %s: %s (%s)", u.name, job.job, job.why))
				if units.on_job ~= nil then
					units.on_job(u.name, job.job, job.why)
				end
				if was == "pit" or was == "unstick" then
					u.mode, u.target = "", nil -- the next order is given at once
				end
			end
			u.job = job
			-- A PIT ends after PIT_POLLS, or once it has spun.
			if u.pit_poll ~= nil then
				local spun = type(heading) == "number" and type(u.pit_heading) == "number"
					and math.abs((heading - u.pit_heading + 540) % 360 - 180) >= 70
				if spun or polls - u.pit_poll >= PIT_POLLS or job.job ~= "pit" then
					log(string.format("units: %s: PIT %s", u.name, if spun then "worked: it spun" else "missed"))
					if spun and units.on_job ~= nil then
						units.on_job(u.name, "pit_done", "it spun")
					end
					u.pit_poll, u.pit_heading = nil, nil
					u.job = { job = "primary", why = "after the PIT", gap = ChaseBrain.PRIMARY_GAP_M }
				end
			end
		end
		if plan.ask ~= nil and not asked[plan.ask] then
			asked[plan.ask] = true
			local ok = units.on_ask ~= nil and units.on_ask(plan.ask)
			log(string.format("units: the units ask for %s (%.0f s into the chase)%s", plan.ask, (polls - chase_from) * 0.5,
				if ok then "" else ": not sent"))
		end
	end

	local function drive_tick(u: Unit, s: You)
		local car, driver = u.car, u.crew[1]
		if not valid(car) or not alive(driver) then
			finish(u, "the car or its driver is gone")
			return
		end
		local cx, cy = position(car :: string)
		if cx == nil or cy == nil then
			return
		end
		local _, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		local v = if type(speed) == "number" then speed else 0
		u.speed = v
		u.road_polls += 1
		local runner = chase_car
		if u == interceptor then
			if runner == nil or not valid(runner) or u.age >= intercept_until then
				interceptor = nil
			elseif u.mode == "intercept" and u.age - u.aimed_poll < 6 then
				return
			else
				local x, y, z = position(runner)
				local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", runner)
				if x ~= nil and y ~= nil and z ~= nil and ok and type(fx) == "number" and type(fy) == "number"
					and finite(fx) and finite(fy) and dist(cx, cy, x, y) <= CHASE_M then
					local nx, ny, nz = road(x + fx * 55, y + fy * 55, z)
					if nx ~= nil and ny ~= nil and nz ~= nil and math.abs(nz - z) <= 8 then
						local dx, dy = nx - x, ny - y
						if dx * fx + dy * fy >= 20 and math.abs(dx * fy - dy * fx) <= 18 then
							local aimed = u.mode == "intercept" and u.target ~= nil and dist(nx, ny, u.target.x, u.target.y) <= 15
							if not aimed and drive(u, nx, ny, nz, dist(cx, cy, nx, ny) <= CLOSE_M) then
								u.mode, u.tune = "intercept", 0
								aimed = true
							end
							if aimed then
								u.aimed_poll = u.age
								return
							end
							-- The drive order failed: not an intercept; the normal drive below takes over.
							u.mode = ""
						end
					end
				end
				interceptor = nil
				vise.events.emit("police.intercept_failed", { name = u.name })
			end
		end
		-- A car chase: a backup unit goes for the fleeing car itself.
		local hunt = false
		local rx, ry, rz, rv = nil, nil, nil, 0
		if runner ~= nil and not valid(runner) then
			chase_car, runner = nil, nil
		end
		if runner ~= nil and u.kind == "backup" and u.at == nil then
			rx, ry, rz = position(runner)
			local _, rspeed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", runner)
			rv = if type(rspeed) == "number" then rspeed else 0
			hunt = rx ~= nil and ry ~= nil and rz ~= nil
		end
		local following = u.at == nil and s.driving and not hunt and u.roam == nil
		local tx, ty, tz
		if u.at ~= nil then
			tx, ty, tz = u.at.x, u.at.y, u.at.z
		elseif u.roam ~= nil and not hunt then
			local t = u.target or u.roam :: any
			tx, ty, tz = t.x, t.y, t.z
		elseif hunt then
			tx, ty, tz = rx :: number, ry :: number, rz :: number
		elseif following then
			tx, ty, tz = s.x, s.y, s.z
		else
			tx, ty, tz = parking(u, s, cx, cy)
		end
		local d = dist(cx, cy, tx, ty)
		u.dist = d
		-- The task that runs: its speed set again, and the car rolling.
		if u.tune > 0 then
			u.tune -= 1
			if u.tune == 0 and u.mode ~= "close" and u.mode ~= "" then
				local top = if u.mode == "hunt" and u.follow_fast then CATCH_UP_V elseif u.mode == "hunt" or u.mode == "convoy" or u.mode == "chase" or u.mode == "parallel" then HUNT_V elseif u.mode == "follow" then FOLLOW_V elseif u.code3 then FAST_V else CALM_V
				call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", driver, top)
				if u.launch then
					u.launch = false
					if v < 6.0 and d > LAUNCH_MIN_M then
						call("VEHICLE::SET_VEHICLE_FORWARD_SPEED", "h,f32,b->", car, if u.code3 then LAUNCH_FAST_V else LAUNCH_CALM_V, false)
					end
				end
			end
		end
		if u.polls % 4 == 0 then
			light_up(u, "on the way", false)
			log(string.format("units: %s %s, %.0f m, %.1f m/s", u.name,
				if hunt then "after the fleeing car (" .. (if u.mode == "chase" then "the game's chase" else "following it") .. ")"
				elseif following then "following you" else "on the way", d, v))
		end
		if hunt then
			-- The fleeing car at rest with this unit by it: the chase has stopped here.
			if rv < RUNNER_REST_V and (d <= RUNNER_STOP_M or (d <= RUNNER_NEAR_M and u.rest >= RUNNER_REST_POLLS)) then
				u.runner_rest += 1
				if u.runner_rest >= RUNNER_REST_POLLS then
					u.runner_rest = 0
					arrive(u, d, "by the fleeing car, which has stopped")
					return
				end
			else
				u.runner_rest = 0
			end
		elseif not following then
			local there
			if u.at ~= nil then
				there = d <= AT_DOOR_M or (d <= THERE_M and v < 1.5)
			else
				there = (d <= PARK_AT_M and v < 3.0) or (d <= PARK_REST_M and v < 1.0)
					or (d <= PARK_NEAR_M and u.rest >= PARK_REST_POLLS)
					or (d <= REPLACE_MIN_M and u.road_polls >= NEAR_ENOUGH_POLLS)
			end
			if there then
				arrive(u, d, if u.at ~= nil then "at the place" elseif s.car_near then "behind your car" else "by you")
				return
			end
		end
		if u.backing > 0 then
			u.backing -= 1
			if u.backing == 0 then
				u.target = nil
			end
			return
		end
		if v < 1.0 then
			u.rest += 1
			if u.rest >= STUCK_POLLS and d > PARK_NEAR_M and u.backs >= STUCK_WALK_BACKS and d <= STUCK_WALK_M then
				-- Live 2026-12-16 a K9 car backed out 16 times 36 m away: close enough, the crew walks.
				arrive(u, d, "stuck nearby; the crew walks the rest")
				return
			end
			if u.rest >= STUCK_POLLS and d > PARK_NEAR_M then
				u.rest, u.backs = 0, u.backs + 1
				u.backing = 4
				call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", driver, car, if u.backs % 2 == 0 then 13 else 14, REVERSE_MS)
				log(string.format("units: %s stuck %.0f m away; backing out (%d)", u.name, d, u.backs))
				return
			end
		else
			u.rest = 0
		end
		if d < u.closest then
			u.closest = d
		end
		if u.roam ~= nil and not hunt then
			roam_tick(u, d)
			return
		end
		if hunt and box_tick(u, s, runner :: string, rx :: number, ry :: number, rz :: number, rv, cx, cy, v, d) then
			return
		end
		local brained = hunt and units.chase_brain and u.job ~= nil and runner_view ~= nil
		if hunt and (not brained or u.job.job == "convoy") and convoy_tick(u, s, rx :: number, ry :: number, rv, d) then
			return
		end
		if brained and job_tick(u, runner :: string, rz :: number, rv, cx, cy, d) then
			return
		end
		local away = u.road_polls >= AWAY_POLLS and d > u.closest + AWAY_M and d > REPLACE_HI_M
		if hunt then
			-- In a chase only a unit well behind you both is moved up, and sooner.
			local yours = dist(s.x, s.y, tx, ty)
			if not u.no_move_up and u.road_polls >= HUNT_REPLACE_POLLS and d > yours + HUNT_BEHIND_M and d > REPLACE_MIN_M then
				if move_up(u, s, d) then
					return
				end
			end
		elseif not u.no_move_up and ((u.road_polls >= REPLACE_POLLS and d > REPLACE_MIN_M) or away) then
			if away and not u.held then
				log(string.format("units: %s is driving away from you (%.0f m, it was %.0f m)", u.name, d, u.closest))
			end
			if move_up(u, s, d) then
				return
			end
		end
		-- A car chase: near the fleeing car, the game's chase; further off, or when that
		-- task won't hold, following the fleeing car as units follow yours.
		if hunt then
			local target: string = runner :: string
			if d <= CHASE_M and u.chase_fails < CHASE_FAILS_MAX and units.chase_task and not units.chase_brain then
				if u.mode == "chase" then
					local ok_s, status = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", driver, CHASE_TASK, false)
					if ok_s and type(status) == "number" and status > 2 then
						-- The game dropped it: it follows the car meanwhile (never left without a
						-- task), and the chase is tried again in a while.
						local held = u.age - u.aimed_poll
						if held <= 2 then
							u.chase_fails += 1
						end
						log(string.format("units: %s: the game's chase task ended %.1f s after it was given%s", u.name, held / 2,
							if held <= 2 then string.format(" (%d of %d before it only follows the car)", u.chase_fails, CHASE_FAILS_MAX) else ""))
						u.mode, u.chase_retry, u.chase_ended = "", u.age + CHASE_AGAIN_POLLS, true
					end
				elseif u.age >= u.chase_retry then
					local _, them = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", target, -1)
					local whom = if valid(them) then them :: string else target
					if call("TASK::TASK_VEHICLE_CHASE", "h,h,i32->", driver, whom, 0) then
						call("TASK::SET_TASK_VEHICLE_CHASE_IDEAL_PURSUIT_DISTANCE", "h,f32->", driver, CHASE_GAP_M)
						log(string.format("units: %s chasing the fleeing car (%.0f m from it, %.1f m/s; after %s)%s", u.name,
							d, v, if whom ~= target then "its driver" else "the car, no driver found",
							if u.chase_ended then "; the chase had ended, given again" else ""))
						u.mode, u.aimed_poll, u.tune, u.follow_car = "chase", u.age, 1, nil
						u.target = { x = tx, y = ty, z = tz }
					else
						u.chase_fails = CHASE_FAILS_MAX
					end
				end
				if u.mode == "chase" then
					return
				end
			end
			if u.mode ~= "hunt" or u.follow_car ~= target or u.age - u.aimed_poll >= HUNT_AIM_EVERY then
				call("TASK::TASK_VEHICLE_FOLLOW", "h,h,h,f32,i32,i32,b->", driver, car, target, HUNT_V, CHASE_FLAGS, HUNT_GAP_M, false)
				if u.mode ~= "hunt" then
					log(string.format("units: %s is after the fleeing car (%.0f m from it, %.1f m/s)", u.name, d, v))
				end
				u.target, u.mode, u.aimed_poll, u.follow_car = { x = tx, y = ty, z = tz }, "hunt", u.age, target
				u.tune = 1
			end
			return
		end
		if following then
			if u.mode ~= "follow" or u.follow_car ~= s.car or u.age - u.aimed_poll >= AIM_EVERY then
				follow(u, s)
			end
			return
		end
		local t = u.target
		local close = d <= CLOSE_M
		local want = if close then "close" else "road"
		if t == nil or u.mode ~= want or dist(t.x, t.y, tx, ty) > (if close then AIM_AGAIN_CLOSE_M else AIM_AGAIN_M)
			or u.age - u.aimed_poll >= AIM_EVERY then
			drive(u, tx, ty, tz, close)
		end
	end

	-- The crew get out (there); the caller tasks them on foot.
	function units.out(u: Unit)
		for _, ped in u.crew do
			if valid(ped) then
				call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", ped, 0, 0)
			end
		end
		crew_seen(u, "getting out")
	end

	-- The first of the crew who can drive takes the wheel. false: nobody can.
	local function pick_driver(u: Unit): boolean
		for i = 1, #u.crew_models do
			local ped = u.crew[i]
			if alive(ped) then
				if i ~= 1 then
					u.crew[1], u.crew[i] = u.crew[i], u.crew[1]
					u.crew_models[1], u.crew_models[i] = u.crew_models[i], u.crew_models[1]
					log(string.format("units: %s: crew %d takes the wheel", u.name, i))
				end
				return true
			end
		end
		return false
	end

	local function board(u: Unit)
		local car = u.car
		if not valid(car) then
			return
		end
		for i, ped in u.crew do
			if alive(ped) and not seated(ped :: string, car :: string) then
				call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
				call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, UNARMED, true, 0, false, false, 4) -- put away
				call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", ped, car, ENTER_WARP_MS, u.seats[i], 2.0, 0)
			end
		end
	end

	-- All aboard? Those still out after `late` polls are seated by the game.
	local function aboard(u: Unit, late: number): boolean
		local car = u.car :: string
		local all = true
		for i, ped in u.crew do
			if alive(ped) and not seated(ped :: string, car) then
				if u.polls >= late then
					call("PED::SET_PED_INTO_VEHICLE", "h,h,i32->", ped, car, u.seats[i])
				else
					all = false
				end
			end
		end
		return all
	end

	-- On scene, and you've moved on: the crew get back in and it comes after you.
	function units.recall(u: Unit, why: string)
		if u.phase ~= "there" or u.at ~= nil or u.place ~= nil then
			return
		end
		if not valid(u.car) or not pick_driver(u) then
			finish(u, "nobody left to drive")
			return
		end
		log(string.format("units: %s coming after you: %s", u.name, why))
		u.phase, u.polls = "board", 0
		board(u)
	end

	-- A unit parked at a scene becomes one that follows you.
	function units.release(u: Unit)
		u.place = nil
	end

	local function board_tick(u: Unit)
		if not valid(u.car) or not alive(u.crew[1]) then
			finish(u, "the car or its driver is gone")
			return
		end
		if aboard(u, BOARD_POLLS) then
			u.phase, u.polls, u.mode, u.target = "drive", 0, "", nil
			u.road_polls, u.rest, u.backing, u.held = 0, 0, 0, false
			u.closest = math.huge
			u.aimed_poll = -AIM_EVERY
			log(string.format("units: %s crew aboard, coming after you", u.name))
			light_up(u, "coming after you", true)
		end
	end

	local function leave_player_car(ped: string, car: string)
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
		if seated(ped, car) then
			call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,h,u64,i32->", ped, car, 0, string.rep("\0", 16), 0, 0)
		end
	end

	function units.hand_over(u: Unit): (boolean, string?)
		if u.kind ~= "crew" or u.phase ~= "there" or u.data.handoff ~= nil or not valid(u.car) then
			return false, "Wait for the crew vehicle to park before taking over."
		end
		local car = u.car :: string
		local ok, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		if not ok or type(speed) ~= "number" or speed > 1 then
			return false, "Wait for the vehicle to come to a stop."
		end
		local driver = u.crew[1]
		local seat_ok, occupant = call("0x8F49AC9944BF22DD", "h,i32->h", car, -1)
		if not seat_ok or (valid(occupant) and occupant ~= driver) then
			return false, "The driver seat is occupied."
		end
		if valid(driver) then leave_player_car(driver :: string, car) end
		u.data.handoff, u.data.handoff_poll = "waiting", 0
		return true, nil
	end

	function units.move_passengers(u: Unit, board: boolean): (number, string?)
		if u.kind ~= "crew" or u.data.handoff ~= "ready" or not valid(u.car) then
			return 0, "Take over the crew vehicle first."
		end
		local car = u.car :: string
		local ok, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		if not ok or type(speed) ~= "number" or speed > 1 then
			return 0, "Stop the vehicle before moving its crew."
		end
		local cx, cy, cz = position(car)
		local sent = 0
		for i = 2, #u.seats do
			local ped, seat = u.crew[i], u.seats[i]
			if alive(ped) and seat >= 0 then
				local officer = ped :: string
				if board and not seated(officer, car) then
					local px, py, pz = position(officer)
					local checked, free = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", car, seat)
					if checked and free == true and cx ~= nil and cy ~= nil and cz ~= nil and px ~= nil
						and py ~= nil and pz ~= nil and dist(cx, cy, px, py) <= 18 and math.abs(cz - pz) < 4
					then
						if call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", officer, car, 6000, seat, 1.0, 0) then
							sent += 1
						end
					end
				elseif not board and seated(officer, car) then
					leave_player_car(officer, car)
					sent += 1
				end
			end
		end
		return sent, nil
	end

	-- Sends a unit away: crew back in, then it drives off. `why` for the log.
	function units.dismiss(u: Unit, why: string)
		if u.phase == "leaving" or u.phase == "gone" then
			return
		end
		if u.kind == "air" then
			u.phase, u.polls, u.why = "leaving", 0, why
			return
		end
		if u.kind == "crew" and u.data.handoff ~= nil then
			if valid(u.car) then
				for _, ped in u.crew do
					if valid(ped) then leave_player_car(ped :: string, u.car :: string) end
				end
				call("VEHICLE::SET_VEHICLE_HAS_BEEN_OWNED_BY_PLAYER", "h,b->", u.car, false)
			end
			finish(u, why)
			return
		end
		if not valid(u.car) or not valid(u.crew[1]) then
			finish(u, why) -- nothing on the road yet
			return
		end
		log(string.format("units: %s sent away: %s", u.name, why))
		u.phase, u.polls, u.why = "leaving", 0, why
		pick_driver(u)
		board(u)
		light_up(u, "leaving", true)
	end

	local function leaving_tick(u: Unit, s: You)
		local car, driver = u.car, u.crew[1]
		local cx, cy = nil, nil
		if valid(car) then
			cx, cy = position(car :: string)
		end
		if cx == nil or cy == nil or (u.polls > 4 and dist(cx, cy, s.x, s.y) > LEAVE_M) or u.polls >= LEAVE_POLLS then
			finish(u, u.why or "sent away")
			return
		end
		if u.driving_off or not alive(driver) then
			return
		end
		if aboard(u, LEAVE_BOARD_POLLS) then
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", driver, car, LEAVE_V, WANDER_FLAGS, false)
			u.driving_off = true
			log(string.format("units: %s driving off", u.name))
		end
	end

	local function air_tick(u: Unit, s: You)
		if not valid(u.car) or not alive(u.crew[1]) then
			finish(u, "air unit unavailable")
			return
		end
		local pilot = u.crew[1]
		local x, y = position(u.car :: string)
		if x == nil or y == nil then return end
		u.dist = dist(x, y, s.x, s.y)
		if u.phase == "leaving" then
			if u.polls == 1 then
				call("TASK::_TASK_HELI_GO_TO_COORD", "h,v3,f32->", pilot, x + 450, y + 450, s.z + 140, 38.0)
			elseif u.polls >= 35 or u.dist > 400 then
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", pilot, false)
				finish(u, "air unit cleared")
			end
			return
		end
		-- Over the target (else you): a lower, tighter orbit when there's someone to watch.
		local cx, cy, cz, r, h = s.x, s.y, s.z, 90.0, 100.0
		local t = air_target
		if t ~= nil and valid(t) then
			local tx, ty, tz = position(t)
			if tx ~= nil and ty ~= nil and tz ~= nil then
				cx, cy, cz, r, h = tx, ty, tz, AIR_ORBIT_M, AIR_HEIGHT_M
			end
		end
		if t ~= u.data.air_on then
			u.data.air_on = t
			u.data.air_since = u.polls
			log(string.format("units: %s over %s", u.name, if t ~= nil then "the suspect" else "you"))
		end
		local every = if t ~= nil then 6 else 14
		if u.polls == 1 or (u.polls - (u.data.air_since or 0)) % every == 0 then
			local phase = math.floor(u.polls / every) * math.pi / (if t ~= nil then 3 else 2)
			call("TASK::_TASK_HELI_GO_TO_COORD", "h,v3,f32->", pilot,
				cx + math.cos(phase) * r, cy + math.sin(phase) * r, cz + h, if t ~= nil then 34.0 else 26.0)
		end
		-- The searchlight at night (19:00-06:00): the game's AI aims it (canBeUsedByAI).
		if u.polls % 10 == 1 then
			local ok_h, hour = call("CLOCK::GET_CLOCK_HOURS", "->i32")
			local night = ok_h and type(hour) == "number" and (hour >= 19 or hour < 6)
			if night ~= u.data.light then
				u.data.light = night
				call("VEHICLE::SET_VEHICLE_SEARCHLIGHT", "h,b,b,b->", u.car, night, true, false)
				log(string.format("units: %s searchlight %s", u.name, if night then "on" else "off"))
			end
		end
	end
	function units.set_air_target(p: string?)
		air_target = p
	end

	-- Every poll (half a second) on duty: moves each unit on. `me`: your ped.
	-- Lag hunt (2026-12-16): each unit's step this poll that took SLOW_STEP_MS or more, e.g.
	-- "2-Adam-12 crew 120 ms" (backup.luau logs them with a slow tick). VISE's clock: whole ms.
	units.slow_steps = {} :: { string }
	local SLOW_STEP_MS = 5
	-- (2026-12-19: VISE's fine clock when viduty.luau set it up; vise.stats made a table a read)
	local function ms_now(): number?
		if Prof.on() then
			return Prof.now()
		end
		local ok, st = pcall(function() return vise.stats() end)
		return if ok and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms else nil
	end
	-- Each step's time is also a piece of viduty.luau's cost lines: "units <phase>".
	local step_keys: { [string]: string } = {}
	local function step_key(phase: string): string
		local key = step_keys[phase]
		if key == nil then
			key = "units " .. phase
			step_keys[phase] = key
		end
		return key
	end
	function units.poll(me: string?)
		polls += 1
		table.clear(units.slow_steps)
		local poll_from = ms_now()
		local s = if me ~= nil then you(me) else nil
		units.you_view = if s ~= nil then { x = s.x, y = s.y, driving = s.driving and s.car ~= nil } else nil
		chase_think()
		local you_to = ms_now()
		if poll_from ~= nil and you_to ~= nil then
			Prof.piece("units finding you", you_to - poll_from)
		end
		if poll_from ~= nil and you_to ~= nil and you_to - poll_from >= SLOW_STEP_MS then
			table.insert(units.slow_steps, string.format("finding you %.0f ms", you_to - poll_from))
		end
		for i = #list, 1, -1 do
			local u = list[i]
			if u.phase == "gone" then
				for _, ped in u.crew do
					if ped ~= nil then
						given[ped] = nil
					end
				end
				table.remove(list, i)
				continue
			end
			u.polls += 1
			u.age += 1
			local look_from = ms_now()
			gun_looks(u)
			local guns_to = ms_now()
			if u.fit ~= nil then
				local done = u.fit.step(FIT_PER_POLL)
				if done ~= nil then
					u.fit = nil
					log(string.format("units: %s's look: %s", u.name, done))
				end
			end
			local fit_to = ms_now()
			if look_from ~= nil and guns_to ~= nil and fit_to ~= nil then
				Prof.piece("units guns and looks", fit_to - look_from)
				if guns_to - look_from >= SLOW_STEP_MS then
					table.insert(units.slow_steps, string.format("%s guns %.0f ms", u.name, guns_to - look_from))
				end
				if fit_to - guns_to >= SLOW_STEP_MS then
					table.insert(units.slow_steps, string.format("%s outfit %.0f ms", u.name, fit_to - guns_to))
				end
			end
			if s == nil then
				continue
			end
			local step_from, step_phase = ms_now(), u.phase
			if u.phase == "spot" then
				if u.tries == 0 and not (present(CREATE_CAR, "u64,v3,f32->i32") and present(CREATE_PED, "u64,v3,f32->i32")) then
					missing = if present(CREATE_CAR, "u64,v3,f32->i32") then CREATE_PED else CREATE_CAR
					finish(u, "this VISE has no " .. missing)
				elseif spot(u, s) then
					call("STREAMING::REQUEST_MODEL", "u64->", u.car_model)
					for _, m in u.crew_models do
						call("STREAMING::REQUEST_MODEL", "u64->", m)
					end
					u.phase, u.polls = "load", 0
				end
			elseif u.phase == "load" then
				load_tick(u)
			elseif u.phase == "car" then
				car_tick(u)
			elseif u.phase == "crew" then
				crew_tick(u)
			elseif u.kind == "air" and (u.phase == "drive" or u.phase == "leaving") then
				air_tick(u, s)
			elseif u.phase == "drive" then
				drive_tick(u, s)
			elseif u.phase == "board" then
				board_tick(u)
			elseif u.phase == "leaving" then
				leaving_tick(u, s)
			end
			local step_to = ms_now()
			if step_from ~= nil and step_to ~= nil then
				Prof.piece(step_key(step_phase), step_to - step_from)
			end
			if step_from ~= nil and step_to ~= nil and step_to - step_from >= SLOW_STEP_MS then
				table.insert(units.slow_steps, string.format("%s %s%s %.0f ms", u.name, step_phase,
					if u.phase ~= step_phase then " -> " .. u.phase else "", step_to - step_from))
			end
			if u.phase ~= "gone" and polls % KEEP_EVERY == 0 then
				for _, ped in u.crew do
					if valid(ped) then
						call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", ped, KEEP_S)
					end
				end
			end
		end
		local poll_to = ms_now()
		if poll_from ~= nil and poll_to ~= nil and poll_to - poll_from >= SLOW_STEP_MS then
			table.insert(units.slow_steps, string.format("all units %.0f ms", poll_to - poll_from))
		end
	end

	-- "en route", "on scene", "in pursuit", "following", "leaving".
	function units.status(u: Unit): string
		if u == interceptor and u.mode == "intercept" then
			return "intercepting"
		end
		if u.phase == "there" then
			return "on scene"
		elseif u.kind == "air" and u.phase == "drive" and (u.dist or math.huge) <= AIR_ORBIT_M + AIR_HEIGHT_M + 30 then
			-- Circling over you (live 2026-12-16 it said "en route: 139 m" the whole time).
			return "overhead"
		elseif u.phase == "leaving" or u.phase == "gone" then
			return "leaving"
		elseif u.phase == "drive" and (u.mode == "chase" or u.mode == "hunt") then
			return "in pursuit"
		elseif u.phase == "board" or u.mode == "follow" or u.arrivals > 0 then
			return "following"
		end
		return "en route"
	end

	-- About how many seconds until it's with you (0: it is).
	function units.eta(u: Unit): number
		if u.phase == "there" then
			return 0
		end
		local cruise = if u.code3 then 16.0 else 11.0
		if u.phase ~= "drive" then
			return math.ceil(SPAWN_S + u.dist / cruise)
		end
		local e = u.dist / math.max(u.speed, cruise)
		if u.dist > REPLACE_MIN_M then
			e = math.min(e, math.max(0, REPLACE_POLLS - u.road_polls) / 2 + REPLACE_BACK_M / cruise)
		end
		return math.max(1, math.ceil(e))
	end

	-- The units still going.
	function units.all(): { Unit }
		return list
	end

	-- Off duty: every unit is sent away.
	-- The fleeing car in a car chase (nil: none): backup units near it chase it.
	-- It goes somewhere else from now on: what was counted towards a move-up or a back-out
	-- on the way to the last place starts again (else a unit that was 10 m behind the fleeing
	-- car reads as "driving away" the moment it's sent elsewhere).
	local function retarget(u: Unit)
		u.closest, u.road_polls, u.rest, u.backing, u.held = math.huge, 0, 0, 0, false
	end

	function units.chase(car: string?)
		if car ~= chase_car then
			interceptor = nil
			chase_from, last_pit, runner_view, last_heading = polls, polls - 1000, nil, nil
			table.clear(asked)
			for _, u in list do
				u.job, u.job_poll, u.pit_poll, u.pit_heading = nil, nil, nil, nil
			end
			log(if car ~= nil then "units: a car chase: backup units go for the fleeing car" else "units: no car chase")
			for _, u in list do
				u.runner_rest, u.chase_fails, u.chase_retry, u.chase_ended, u.box = 0, 0, 0, false, nil
				if car ~= nil then
					u.roam = nil -- the chase is back on: no more searching
				end
				if car == nil and (u.mode == "chase" or u.mode == "hunt" or u.mode == "box" or u.mode == "convoy") then
					u.mode, u.target, u.follow_car = "", nil, nil -- its next drive order is given at once
					u.aimed_poll = -AIM_EVERY
				end
				if u.kind == "backup" then
					retarget(u)
				end
			end
		end
		chase_car = car
	end

	function units.chase_car(): string?
		return chase_car
	end

	-- Every frame: units behind in a chase keep their engine boost (see BOOST).
	function units.boost_tick()
		if chase_car == nil then
			return
		end
		for _, u in list do
			if u.boost and valid(u.car) then
				call("VEHICLE::SET_VEHICLE_CHEAT_POWER_INCREASE", "h,f32->", u.car, if u.boost_far then CATCH_UP_FAR_BOOST else CATCH_UP_BOOST)
			end
		end
	end

	-- Lights and siren from now on (a chase), or back to quiet.
	function units.set_code3(u: Unit, on: boolean, why: string)
		if u.code3 ~= on then
			u.code3 = on
			if u.phase ~= "gone" and u.phase ~= "leaving" and valid(u.car) then
				light_up(u, why, true)
			end
		end
	end

	-- A unit on the road stops where it is and counts as there (the chase ended by it).
	-- false: it wasn't driving.
	function units.arrive_now(u: Unit, why: string): boolean
		if u.phase ~= "drive" or not valid(u.car) then
			return false
		end
		arrive(u, u.dist, why)
		return true
	end

	-- A unit on the road drives to this point and stops there, once; after that it is a
	-- unit that follows you again. false: it wasn't driving.
	function units.go_to(u: Unit, x: number, y: number, z: number, why: string): boolean
		if u.phase ~= "drive" or u.place ~= nil then
			return false
		end
		u.at, u.at_once = { x = x, y = y, z = z }, true
		u.mode, u.target, u.follow_car, u.aimed_poll = "", nil, nil, -AIM_EVERY
		retarget(u)
		log(string.format("units: %s drives to a point and stops there: %s", u.name, why))
		return true
	end

	-- A search: the unit drives from point to point inside this circle (lights, no siren)
	-- until units.roam(u, nil) or a new chase. A parked unit is called back in first.
	function units.roam(u: Unit, area: { x: number, y: number, z: number, r: number }?, why: string)
		u.roam = area
		if area ~= nil then
			u.mode, u.target, u.follow_car, u.aimed_poll = "", nil, nil, -AIM_EVERY
			retarget(u)
			log(string.format("units: %s searches %.0f m round %.0f, %.0f: %s", u.name, area.r, area.x, area.y, why))
			if u.phase == "there" and u.at == nil and u.place == nil then
				if valid(u.car) and pick_driver(u) then
					u.phase, u.polls = "board", 0
					board(u)
				end
			end
		elseif u.mode == "roam" then
			u.mode, u.target, u.aimed_poll = "", nil, -AIM_EVERY
		end
	end

	function units.intercept_name(): string?
		return if interceptor ~= nil and interceptor.phase == "drive" then interceptor.name else nil
	end

	function units.cancel_intercept()
		interceptor = nil
	end

	function units.order_intercept(): string?
		local runner = chase_car
		if runner == nil or not valid(runner) then
			return nil
		end
		local rx, ry = position(runner)
		if rx == nil or ry == nil then
			return nil
		end
		local best: Unit? = nil
		local best_distance = CHASE_M
		for _, u in list do
			if u.kind == "backup" and u.phase == "drive" and u.at == nil and valid(u.car)
				and alive(u.crew[1]) and not (u.data and (u.data.prisoner ~= nil or u.data.tactical)) then
				local cx, cy = position(u.car :: string)
				if cx ~= nil and cy ~= nil then
					local distance = dist(cx, cy, rx, ry)
					if distance < best_distance then
						best, best_distance = u, distance
					end
				end
			end
		end
		if best == nil then
			return nil
		end
		interceptor, intercept_until = best, best.age + 60
		return best.name
	end

	function units.clear(why: string)
		chase_car, interceptor = nil, nil
		for _, u in list do
			units.dismiss(u, why)
		end
	end

	return units
end

return Units
