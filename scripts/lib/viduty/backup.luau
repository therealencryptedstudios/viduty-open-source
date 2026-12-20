-- viDuty: the radio (require("viduty/backup"); Backup.new(ctx)), run by the
-- Dispatch part: tick() every tick on duty.
--
-- The radio: double-tap D-pad down (the game's own button reads, so any controller
-- the game takes works) or press F5 (settings.luau: radio_key). It opens the
-- Dispatch panel (lib/viduty/radiopanel.luau), drawn on the left of the
-- screen: your controls stay yours, so it works while you drive or run. D-pad
-- up / down move, right chooses, left goes back (or closes it); the
-- keyboard's arrows are the D-pad. It closes by itself after 20 s untouched,
-- and stays away while the police computer or a talk list is up. Without
-- VISE's UI kit it falls back to the game's own list (lib/viduty/listmenu.luau:
-- A chooses, B closes). The radio never cancels anything by itself:
-- sending a unit back is a row you choose.
--   Patrol unit          a patrol car, two officers (up to three units)
--   Tactical team        the armoured van, four tactical officers
--   Prisoner transport   takes someone you cuffed (a booking, with the sheet)
--   Ambulance            medics for someone hurt near you, or for you
--   Response: Code 3 / Code 2   lights and siren, or quiet (for every unit asked after)
--   Units on call        each unit with its status; choosing one sends it back
--   Cancel all units
-- A row that can't be used now is greyed and says why when you choose it.
-- The row that fits what's going on is the one highlighted: transport with a
-- prisoner near, the ambulance with someone hurt near, else the patrol unit.
--
-- Every unit has a call sign. From the call to the end: a card with its name
-- and how it's responding, the dispatcher's line, a line counting its
-- distance and time down, "on scene", what its crew are doing, and "clear"
-- when it goes. Units stay with you: when you move on they get back in and
-- come after you (and follow your car in a chase); they leave when you send
-- them, when their job is done, or two minutes after the last person you
-- were dealing with is dealt with.
--
-- Officers on scene: one covers the person (or car) you've stopped while one
-- stays with you; they draw on someone armed, fight someone who fights
-- (fists against fists), run after a runner and put them on the ground for
-- you, and stand guard over a prisoner. The tactical team covers everyone at
-- gunpoint. They say so in the game's police lines.
--
-- Someone in your custody who gets hurt: their health, and what the game
-- says hurt them, go to the log (an arrested person died in the first live
-- test and nothing said why).
--
-- Events (handles as hex): in: police.order, police.driver {person, on},
-- police.resist {person, how}, police.hold / police.arrested / police.unhold,
-- police.let_go / police.released / police.booked / police.escaped,
-- police.in_car {person, on}, police.duty {on}, police.patrol_car {car},
-- police.pursuit {car, on} (a car chase: units follow you; near the fleeing car they
-- chase it with the game's chase driving, settings backup_chase), police.high_risk
-- {person, on} (a high-risk stop: officers by you, guns on the car), police.list
-- {open} (the talk list: the radio menu stays away), police.hint_state {up}.
-- Out: police.hand_over {person} (police_arrest lets go of them), police.unhold,
-- police.drop (police_duty releases them), police.booked, police.charges_ask,
-- police.notify (a unit's card, the booking sheet), police.line, police.radio
-- {line, say}, police.list {open, by = "radio"} (the game's list, when the panel can't be
-- drawn), police.hint_ask. The panel says police.radio_panel {open}; in:
-- police.computer_state {open} (the panel closes and stays away).
-- For other parts (a call's "call for backup", a pursuit, the map, tests):
--   in:  police.backup_ask {kind = "patrol" | "tactical" | "transport" | "ems" (or
--        "ambulance") | "cancel_all", code3?, person?}: as if that row of the radio
--        menu were chosen; person (hex) = the one hurt (ems) or in cuffs (transport),
--        else whoever fits near you.
--        police.call_start {id} / police.call_end {id} (callouts): a call is on, for
--        the radio's "Code 4" row.
--   out: police.code4_ask {} (the radio's "Code 4: clear the call" row; callouts do
--        the rest), police.computer {open = true, by = "radio"} (its "Police
--        computer" row; the computer part opens or says why not), police.duty_set
--        {on = false} (its last row, "Go off duty"; duty.luau answers it like F8).
--   out: police.unit {name, kind, what, status, car, eta, dist, code3, x, y}:
--        a unit's status changed ("en route", "on scene", "following",
--        "leaving", "gone"); also every 5 s while it moves (for a map blip).

local Units = require("viduty/units")
local Partner = require("viduty/partner")
local Clips = require("viduty/clips")
local SceneTraffic = require("viduty/scene_traffic")
local Down = require("viduty/down")
local Recovery = require("viduty/recovery")
local ListMenu = require("viduty/listmenu")

-- A part that's only needed now and then (spike strips, the roadblock, the K9 dog) is
-- loaded and made on its first real use: VISE gives a script little memory. Until then
-- `idle` answers for it, as the part just made would.
local function on_first_use(make: () -> any, idle: { [string]: any }): any
	local made: any = nil
	return setmetatable({}, {
		__index = function(_, key: string): any
			if made == nil then
				local v = idle[key]
				if v ~= nil then
					return v
				end
				made = make()
			end
			return made[key]
		end,
	})
end
local function nothing() end
local RadioPanel = require("viduty/radiopanel")
local Display = require("viduty/display")
local Calls = require("viduty/calls")
local Controls = require("viduty/controls")
local Look = require("viduty/look")
local Settings: any = require("viduty/settings")
local Parking = require("viduty/parking")
local Equipment = require("viduty/equipment")
local Util = require("viduty/util")
local Prof = require("viduty/prof")

local Backup = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

local SLOW_TICK_MS = 25 -- a tick this slow is logged with what took the time (lag hunt, 2026-12-16)
local POLL_TICKS = 30 -- the units and the scene, every half a second
local POLL_OFFSET = 15 -- (between Dispatch's own looks)
-- D-pad down is viDuty's on duty: a tap does what fits now (pull over the car ahead, stop
-- it, lead it, the next loudspeaker command: traffic.luau, which says what it wants with
-- police.traffic_wants; else answer an offered call), two taps open the Dispatch panel.
-- A hold is the game's own menu (user 2026-12-11: holding D-pad down is a default
-- game menu; D-pad up is the phone, never ours): its CHARACTER_WHEEL is never switched
-- off, and nothing is while the button is held. The game's tap jobs are switched off
-- on duty only while you're in a vehicle (PAD_BLOCK; user 2026-12-12: on foot one tap
-- stays the game's, two taps still open the panel); off duty the button is the game's
-- (and duty.luau's two taps for the duty list).
local TAP_MS = 450 -- let go sooner: a tap; held this long: a hold (the game's)
local GAP_MS = 350 -- the second tap of two starts this soon after the first is let go
local TAP_LINE_MS = 5000 -- a tap with nothing to do: its line at most this often
local RADIO_KEY: string = if type(Settings.radio_key) == "string" then Settings.radio_key else "F5"
local RADIO_PAD = "DPAD_DOWN" -- an XInput pad, read by VISE
-- D-pad down as the game reads it for scripts (a DualSense too), never switched off
-- (radiopanel.luau's READ.down; util.luau says which).
local PAD_READS = Util.DPAD_DOWN_READS
-- The game's D-pad-down tap jobs, switched off every tick on duty unless the button is
-- held (radiopanel.luau's BLOCK, down, has CHARACTER_WHEEL too: the panel is up then):
-- SELECT_RADAR_MODE, REVEAL_HUD, HUD_SPECIAL, MULTIPLAYER_INFO and two the probe found.
-- PAD::DISABLE_CONTROL_ACTION "i32,u32,b->" every tick (live in lightbar.luau and the
-- computer).
local PAD_BLOCK = { 0x0F39B3D4, 0xCF8A4ECA, 0x580C4473, 0xE8342FF2, 0x548B5C3F, 0x293BF09C }
local PLAYER_CONTROL = 0
-- D-pad right takes an offered call (user 2026-12-12: D-pad down's tap is the game's on
-- foot, and the two clashed). While a call is offered and no list, panel or computer is
-- up, the game's D-pad right jobs are switched off (radiopanel.luau's BLOCK, right:
-- CONTEXT, TALK, VEH_HEADLIGHT, VEH_NEXT_RADIO and the probe's), so the press only takes
-- the call; it's read from VISE's pad and the game's script reads, never switched off
-- (radiopanel.luau's READ.right: a DualSense too).
local ANSWER_PAD = "DPAD_RIGHT"
local ANSWER_READS = { 0x65F9EC5B, 0x82A9B758, 0xDEB34313, 0xC1989F95 }
local ANSWER_BLOCK = { 0xB73BCA77, 0x7DCA9C75, 0xF1301666, 0x22E0F7E7, 0x9E9C0EE4, 0x73846677, 0x3E7CF9A4,
	0xB985AA5E, 0x41E80497, 0x24E94299, 0xE3238029, 0x20190AB4, 0x6D1319BE, 0x51B5B887, 0xC870B7ED }
local KEY_WORDS = "{double-tap D-pad down|" .. RADIO_KEY .. "}"
local LIST_GAP = 10 -- ticks between closing one page of the menu and opening the next
local HINT_WAIT = 180 -- ticks the menu waits for a hint box to close
local REFRESH_TICKS = 30 -- the panel's rows are built again this often while it's up (prisoner near, units, a call)
local CUFFED_NEAR_M = 20.0 -- a cuffed person this close can be taken by transport
local HURT_NEAR_M = 30.0 -- a hurt person this close can get an ambulance
local HURT_HEALTH = 0.5 -- under this much of their health: hurt
local YOU_HURT_HEALTH = 0.6 -- you, under this much: the medics see to you
local SCENE_OVER_POLLS = 240 -- 2 minutes with nobody to deal with: backup clears
local COME_DRIVING_M = 35.0 -- you drive off this far from a unit on scene: it comes after you
local COME_FAR_M = 80.0 -- or you're this far away however you got there
local BUSY_M = 60.0 -- officers dealing with someone this close to you stay at it
local CATCH_M = 2.2 -- an officer this close to a runner has them (the tackle)
-- The taser (user 2026-12-15: "officers should attempt to stop them by tackling or tasing
-- them"): an officer with the Coil Shocker (units.luau gives it with their guns) within
-- TASE_M of a runner draws it and fights them with it (TASK_COMBAT_PED, as a gunfight); the
-- game's stun (PED::IS_PED_BEING_STUNNED, live in resist.luau) puts them down for the cuffs.
-- Anything else in their hand meanwhile (the game swapped weapons): the fight is stopped.
local TASE_M = 13.0
local TASE_MIN_M = 2.5
local TASE_POLLS = 10 -- 5 s a try
local TASE_GAP = 6 -- polls (3 s) between tries
-- How the Shocker is used (2026-12-15 live: under TASK_COMBAT_PED the game swapped it for the
-- officer's pistol at once, so no officer ever fired it): aimed and fired on the run,
-- TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY (live for the hold job), its first int cell
-- TASE_SHOOT (GTA V's shoot-at-entity; not yet seen here). A shot (PED::IS_PED_SHOOTING) with
-- the Shocker in hand from within reach counts as a hit. A gun swapped in: the Shocker again,
-- up to TASE_SWAPS times.
local TASE_SHOOT = 1
local TASE_RUN_V = 2.0
local TASE_STOP_M = 5.0
local TASE_SWAPS = 2
-- Someone an officer put down (tased, tackled): that officer stays over them with a gun on them
-- (KEEP_M) and an officer cuffs them after KEEP_TAKE_POLLS, not TAKE_POLLS. Up and off again
-- (WALK_OFF_M from where they went down, or running): chased again. Live 2026-12-15 a tackled
-- driver got up and ran 444 m once the officers walked back to you.
local KEEP_M = 2.5
local KEEP_TAKE_POLLS = 4
local REFUSE_MAX = 3 -- a speech line refused this often isn't tried again
-- Someone from the stopped car walking off this far from where they stood: after them.
local WALK_OFF_M = 9.0
-- Threats (2026-12-14): people who shoot near you, or who attack you, while backup is with
-- you or on its way. Before, officers only ever dealt with the one person you'd ordered or
-- stopped, so in a shootout they stood by their car. Looked for every THREAT_EVERY polls
-- among the people within THREAT_M of you. An officer fights a threat while it's hot (it
-- shot, or fought you or an officer, in the last THREAT_CALM polls), holds it at gunpoint
-- once it stops, and it's forgotten when it's down, cuffed, far off, or quiet for
-- THREAT_KEEP polls. PED::IS_PED_IN_COMBAT "h,h->b" (ped, target; handler and callees
-- traced 2026-12-14: the script-thread profile of natives that run live) says who fights
-- whom; PED::IS_PED_SHOOTING who fires at all (live in presence.luau). The game's own
-- police (PED::_IS_PED_A_COP) are never threats.
local THREAT_M = 70.0
local THREAT_EVERY = 2 -- polls (1 s)
local THREAT_CALM = 6 -- polls (3 s)
local THREAT_KEEP = 40 -- polls (20 s)
local THREAT_FAR_M = 130.0
local THREAT_MAX = 12
local THREAT_SHARE_M = 20.0 -- a threat with an officer on it counts as this much further for the next
local ENGAGE_AGAIN = 8 -- polls (4 s): an officer no longer fighting their threat is sent at it again
-- A threat that is hurt and has no gun in hand is down (seen live 2026-12-15: an officer's
-- shot took an armed attacker from 75 to 48 health, the gun fell, and the game ended the
-- officers' fight; sent back at them every 4 s it ended again). A down threat is held at
-- gunpoint for your cuffs, not fought; one left on the ground this long is let go.
local DOWN_SHARE = 0.7
local THREAT_DOWN_KEEP = 240 -- polls (120 s)
local SAY_ENGAGE = 40 -- polls (20 s) between "is engaging" lines
-- Officers in a fight: resist.luau's fight setup without PreferMelee (AlwaysFight,
-- CanChaseTargetOnFoot, CanFightArmedPedsWhenNotArmed,
-- DisableFleeFromMeleeArmedTargetIfNotMeleeArmed), and, with settings.backup_combat_tune,
-- PED::SET_PED_COMBAT_ABILITY "h,i32->" (2: the best) and PED::SET_PED_ACCURACY "h,i32->"
-- (both traced 2026-12-14 as above; first used live with this build).
local OFFICER_FIGHT = { 7, 17, 23, 141 }
local OFFICER_ACCURACY = 55
-- Gunfight tactics (2026-12-16, user: backup "dont even help u in a shootout"). Against a gun
-- the first officer on a threat covers: UseCover (Combat::Attribute 102, RE 2026-12-09
-- section 7) and PED::SET_PED_COMBAT_MOVEMENT defensive; each further officer flanks: runs
-- FLANK_M out to the side of the line from you to the shooter, aiming and firing on the way
-- (TASK::TASK_GO_TO_COORD_WHILE_AIMING_AT_ENTITY: handler traced 2026-12-16, it ends in the
-- same task builder as the live entity version), then fights with will-advance movement.
-- Movement values are GTA V's (0 stationary, 1 defensive, 2 will advance): traced as a plain
-- store, the values unproven here.
local USE_COVER = 102
local MOVE_DEFENSIVE, MOVE_ADVANCE = 1, 2
local FLANK_M = 12.0
local FLANK_SHORT_M = 6.0 -- the flank point is this much short of the shooter, on your side
local FLANK_POLLS = 16 -- 8 s to get there, then the fight anyway
local FLANK_REACH_M = 3.0
local FLANK_SHOOT = 1 -- (the taser's TASE_SHOOT cell: fire on the move)
local CALLOUT_GAP = 16 -- polls (8 s) between shooter call-outs
-- Shot at with nobody coming: a patrol unit Code 3 on its own (settings.backup_auto_shots).
local AUTO_SHOTS_M = 45.0
local AUTO_SHOTS_GAP = 600 -- polls (5 min) between automatic requests
-- A car chase: a unit that stopped by the fleeing car gets back in when the car is this
-- fast again and this far from it.
local RUNNER_GO_V = 4.0
local RUNNER_AWAY_M = 30.0
local CHASE_AGAIN = 6 -- polls between chase tasks (3 s), to keep up
local MOVED_M = 4.0 -- who they stand by moved this far: they follow
local SPEAK_GAP = 12 -- polls (6 s) between one officer's lines
local FETCH_POLLS = 40 -- polls (20 s) for the transport officer to reach your prisoner
-- A unit's prisoner is kept from the game's cleanup by the unit (arrest.luau stops keeping
-- them at the hand-over; live 2026-12-11 the game removed the prisoner ~10 s after it).
local PRISONER_KEEP_S, PRISONER_KEEP_POLLS = 30.0, 10
local CARE_POLLS = 12 -- polls (6 s) the medics take
local MEDIC_REACH_M = 2.5
local LOAD_POLLS = 50 -- polls (25 s) for someone to get in before the unit goes anyway
local FULL_AUTO = 0xC6EE6B4C -- joaat("FIRING_PATTERN_FULL_AUTO")
local GUN = 4 -- IS_PED_ARMED flags: a gun
-- Officers acting on their own (takedown_poll, user 2026-12-15: "act like real officers").
-- Someone on the ground you leave TAKE_POLLS is cuffed by an officer and taken in; anyone
-- the officers hurt or shoot is seen to TAKE_SHOT_POLLS after the last threat is down.
local TAKE_POLLS = 24 -- 12 s
local TAKE_SHOT_POLLS = 6 -- 3 s
local TAKE_YOU_M = 3.0 -- you this close to them: you're dealing with them, their wait starts again
local TAKE_OFFICER_M = 45.0 -- an officer on foot this near can go
local TAKE_REACH_M = 1.4 -- this close the cuffing starts (arrest.luau's clips need 3 m)
local AID_REACH_M = 1.8
local TAKE_GO_POLLS = 40 -- 20 s to get to them
local TAKE_CUFF_POLLS = 30 -- 15 s for the cuffing clips
local TAKE_FORGET = 600 -- polls (5 min): someone down that long is let be
local AID_POLLS = 40 -- 20 s of first aid when no ambulance is coming
local AID_MAX_POLLS = 240 -- 2 min for the ambulance at most
local AID_AWAY_M = 3.5 -- they're moved this far from the officer: the first aid ends
local SHOT_SCAN = 4 -- polls (2 s) between looks for people the officers hurt
local SHOT_SCAN_M = 60.0
local SHOT_KEEP = 120 -- polls (60 s) after the last threat the looks go on
-- The kneel: spikes.luau's clip (picking something up off the ground), given again each
-- time it ends while the officer is at it.
local AID_DICT_NAME = "gameplay@interaction_prop@pickup@med_duffle@default@stand@rh@ground"
local AID_ONCE = 0x8010 -- clip flags: playing, removed when it ends (as spikes.luau)
-- The car a chase stopped at (stop_poll, user 2026-12-15: units "dont engage the suspects",
-- "dont even chase them", "dont go in to arrest them"): everyone who was in it is dealt with.
local RUN_V = 3.2 -- on foot this fast: running from the stop
local RUN_LOST_M = 150.0 -- a runner this far from every officer got away
local STOP_ACT_M = 5.0 -- you this close to one of them: you're running the stop
local AIM_YOU_M = 30.0 -- a high-risk stop with you further from them: officers cover from their own car
local TRAFFIC_MOVED_M = 25.0 -- the stopped car this far from where it stopped: its scene is over
local TRAFFIC_AWAY_M = 80.0 -- nobody (you, a unit) this near it: over
local TRAFFIC_MAX_POLLS = 1800 -- 15 min at most
local TRAFFIC_GRACE = 60 -- polls (30 s) it stays on at first, units still on their way
local STOP_TAKE_POLLS = 16 -- 8 s with you not at it: the officers take the stop over (15 s live 2026-12-15: "they stand around")
local HR_PRESS_GAP = 6 -- polls (3 s) between the loudspeaker commands they give
local HR_WAIT_POLLS = 40 -- 20 s with no command to give: they order them out instead
local OUT_AGAIN = 20 -- polls (10 s): still in the car, ordered out again
local STOP_KEEP = 1200 -- polls (10 min): the stop is let go after this
-- An officer-needs-help scene (resist.luau's fight setup, traced 2026-12-09).
local JOIN_M = 40 -- you're this close to the suspect: the officers are your backup
local SCENE_DOWN_POLLS = 40 -- the suspect went down before you came: they leave after this
local UNARMED = 0x5595784F
local PREFER_MELEE = 85
local FIGHT_ATTRIBUTES = { 7, 17, 23, 85, 141 }
local ALWAYS_FLEE = 8
local NEVER_FLEE = 2
local EMPTY_HANDLE = string.rep("\0", 16)

-- What the radio can send. `signs`: its units' call signs (as many units as
-- signs at once); `clips`: the dispatcher's lines for each (radio_lines.luau:
-- u_<clip>_c3, _c2, _here, _clear).
type Kind = { key: string, job: string, what: string, row: string, full: string, why_full: string,
	signs: { string }, clips: { string } }
local KINDS: { [string]: Kind } = {
	patrol = { key = "patrol", job = "backup", what = "Patrol unit", row = "Patrol unit", full = "Patrol unit: all on call",
		why_full = "All six patrol units are with you or on their way.",
		signs = { "2-Adam-12", "2-Adam-20", "2-Lincoln-7", "2-Adam-31", "2-Adam-42", "2-Lincoln-9" }, clips = { "adam12", "adam20", "lincoln7" } },
	tactical = { key = "tactical", job = "backup", what = "Tactical team", row = "Tactical team", full = "Tactical team: on call",
		why_full = "Both tactical teams are with you or on their way.",
		signs = { "David-5", "David-8" }, clips = { "david5" } },
	suv = { key = "suv", job = "backup", what = "Police SUV", row = "Police SUV", full = "Police SUVs: all on call",
		why_full = "All three SUV crews are assigned.", signs = { "3-Adam-2", "3-Adam-6", "3-Adam-8" }, clips = {} },
	response = { key = "response", job = "backup", what = "Marked sedan", row = "Marked sedan", full = "Marked sedans: all on call",
		why_full = "Both marked-response sedans are assigned.", signs = { "Charles-11", "Charles-14" }, clips = {} },
	traffic = { key = "traffic", job = "backup", what = "Traffic unit", row = "Traffic unit", full = "Traffic unit: on call",
		why_full = "The traffic unit is already assigned.", signs = { "Traffic-14" }, clips = {} },
	-- The patrol sergeant (2026-12-16): comes Code 2 in an unmarked car, looks the scene over,
	-- says what fits (more units on a threat; signs off a call), then clears.
	supervisor = { key = "supervisor", job = "backup", what = "Supervisor", row = "Supervisor to the scene", full = "Supervisor: on scene",
		why_full = "The sergeant is already with you or on the way.", signs = { "Sergeant-4" }, clips = {} },
	unmarked = { key = "unmarked", job = "backup", what = "Unmarked unit", row = "Unmarked unit", full = "Unmarked unit: on call",
		why_full = "The unmarked unit is already assigned.", signs = { "Victor-21" }, clips = {} },
	transport = { key = "transport", job = "transport", what = "Prisoner transport", row = "Prisoner transport",
		full = "Transport: all on call", why_full = "Both transport units are on their way.",
		signs = { "Wagon-3", "Wagon-6" }, clips = { "wagon3", "wagon6" } },
	riot_crew = { key = "riot_crew", job = "crew", what = "Riot transport", row = "Stage Riot with crew",
		full = "Riot crew assigned", why_full = "The Riot crew is already assigned.",
		signs = { "Rescue-12" }, clips = {} },
	suv_crew = { key = "suv_crew", job = "crew", what = "Montagne transport", row = "Stage Montagne with crew",
		full = "Montagne crew assigned", why_full = "The Montagne crew is already assigned.",
		signs = { "Rescue-14" }, clips = {} },
	air = { key = "air", job = "air", what = "Air support", row = "Request police helicopter", full = "Air support assigned",
		why_full = "The police helicopter is already assigned.", signs = { "Air-1" }, clips = {} },
	fire = { key = "fire", job = "fire", what = "Fire engine", row = "Request fire engine",
		full = "Fire engine assigned", why_full = "The engine is already assigned.",
		signs = { "Engine-6" }, clips = {} },
	ems = { key = "ems", job = "ems", what = "Ambulance", row = "Ambulance", full = "Ambulance: on its way",
		why_full = "The ambulance is already on its way.",
		signs = { "Rescue-9" }, clips = { "rescue9" } },
	-- In a car chase: a unit sets a spike strip across the runner's road ahead (lib/viduty/spikes.luau).
	spikes = { key = "spikes", job = "spikes", what = "Spike strip unit", row = "Spike strip ahead", full = "Spike strip: both units out",
		why_full = "Both spike strip units are out.", signs = { "2-Lincoln-14", "2-Lincoln-16" }, clips = {} },
}
-- The spike strip unit's car: this far past the strip along the road, this far to the runner's right.
local SPIKES_CAR_PAST_M, SPIKES_CAR_SIDE_M = 16, 6.0
local SPIKES_CLEAR_POLLS = 8 -- polls after the strip is pulled before its unit clears
-- How a chase ends decides what the units in it do (user 2026-12-14: they drove away the
-- moment you lost them, and when they gave up): stopped (gave up, crashed, boxed in, the
-- driver out) -> they go to the car and deal with it, then clear; lost -> they search the
-- area with you (pursuit.luau's search circle) and clear when it's over; never to you.
local STOPPED_ENDS = { ["gave up"] = true, blocked = true, crashed = true, caught = true, ["driver out"] = true }
local STOP_HOLD_POLLS = 60 -- the stopped car is kept as the units' target this long (30 s) at most
local SEARCH_WAIT_POLLS = 6 -- lost: a search not begun by then (searches off): they clear
local SPOT_M = 45.0 -- a searching unit this close to the car has eyes on it: the chase is back on
local SEARCH_R_PART = 0.8 -- units search inside this part of the search circle
KINDS.tow = { key = "tow", job = "recovery", what = "Tow carrier", row = "Request tow carrier",
	full = "Tow carrier assigned", why_full = "The carrier is already assigned.", signs = { "Tow-4" }, clips = {} }
KINDS.coroner = { key = "coroner", job = "recovery", what = "Coroner", row = "Request coroner",
	full = "Coroner assigned", why_full = "The coroner is already assigned.", signs = { "Coroner-2" }, clips = {} }
-- The K9 unit (devboard 2026-12-15): a handler and a police dog (k9.luau) in an SUV.
local K9_LEFT_M = 300 -- you this far from the K9 unit's car: it leaves
KINDS.k9 = { key = "k9", job = "k9", what = "K9 unit", row = "K9 unit", full = "K9 unit: on call",
	why_full = "The K9 unit is already assigned.", signs = { "K9-1" }, clips = {} }
-- In a car chase: two units block the runner's road ahead (roadblock.luau; devboard 2026-12-15).
KINDS.roadblock = { key = "roadblock", job = "roadblock", what = "Roadblock", row = "Roadblock ahead",
	full = "Roadblock: units out", why_full = "The roadblock units are out.", signs = { "3-Adam-21", "3-Adam-22" }, clips = {} }
local ROADBLOCK_CLEAR_POLLS = 8 -- polls after the runner got round it (or never came) before its units clear
-- Polls the units stay when the runner was stopped at it (30 s), or gave up short of it (15 s).
-- User 2026-12-15: roadblocks held traffic up too long (90 s, live: a runner gave up 66 m short).
local ROADBLOCK_HOLD_POLLS, ROADBLOCK_GAVE_UP_POLLS = 60, 30

local RAID_RESPONSE = { "patrol", "suv", "tactical", "response", "patrol", "tactical", "suv", "patrol" }
local SCENE_SIGN, SCENE_CLIP = "2-Adam-30", "adam30" -- the unit already at an officer-needs-help call

-- The game's police lines (lib/viduty/radio.luau has the record's layout and
-- the voice with every line). Officers speak in their own voice when the
-- game has the line for it, else (men) in the police voice.
local VOICE = "0063_l_m_m_dispatch_white_urban_01"
local SAY: { [string]: { string } } = {
	-- You, asking on the radio. Which of these the game has isn't known: each
	-- one's first try is logged, and one it refuses isn't tried again.
	ask = { "REQUEST_BACKUP", "NEED_BACKUP", "REQUEST_ASSISTANCE", "OFFICER_NEEDS_ASSISTANCE", "CALL_FOR_BACKUP", "COVER_ME" },
	here = { "I_HAVE_VISUAL", "SUDDEN_VISUAL" },
	cover = { "DONT_MOVE_HIGH", "CALM_CIVILIAN", "TALKDOWN_LOW" },
	aim = { "DROP_THE_WEAPON_HIGH", "SHOW_ME_YOUR_HANDS_COMBAT", "WEAPON_DRAWN_CALLOUT", "DONT_MOVE_HIGH" },
	fight = { "GET_DOWN_HIGH", "FINAL_WARNING", "GET_ON_THE_GROUND_COMBAT" },
	chase = { "FOOT_CHASE", "STOP_RUNNING_CHASE" },
	caught = { "NOWHERE_TO_GO", "STAY_DOWN", "GET_ON_THE_GROUND_COMBAT" },
	taser = { "STOP_RUNNING_CHASE", "DONT_MOVE_HIGH", "FOOT_CHASE" },
	guard = { "STAY_DOWN", "DONT_MOVE_HIGH" },
	take = { "DISPATCH_ARREST", "MOVE_ALONG" },
	aid = { "CALM_CIVILIAN", "TALKDOWN_LOW" },
	out = { "GET_OUT", "SHOW_ME_YOUR_HANDS_COMBAT", "DONT_MOVE_HIGH" },
	-- A high-risk stop's commands, given by an officer (as radio.luau's for you).
	hr_engine = { "DONT_MOVE_HIGH", "TALKDOWN_HIGH", "JUST_STOP_HIGH" },
	hr_keys = { "SHOW_ME_YOUR_HANDS_COMBAT", "TALKDOWN_HIGH", "DONT_MOVE_HIGH" },
	hr_out = { "GET_OUT", "TALKDOWN_HIGH" },
	hr_hands = { "SHOW_ME_YOUR_HANDS_COMBAT", "DONT_MOVE_HIGH", "TALKDOWN_HIGH" },
	hr_walk = { "TALKDOWN", "GENERIC_HIGH_FOLLOWUP", "TALKDOWN_HIGH" },
	hr_kneel = { "GET_DOWN_HIGH", "GET_ON_THE_GROUND_COMBAT", "STAY_DOWN" },
	hr_again = { "FINAL_WARNING", "GENERIC_HIGH_FOLLOWUP", "TALKDOWN_ESCALATED" },
}
local WOMEN: { [string]: boolean } = { [string.upper(Units.OFFICERS[2])] = true, [string.upper(Units.MEDICS[2])] = true }

type Ctx = {
	call: Call,
	log: (string) -> (),
	vise: any,
	ped_type: () -> number?,
	player_ped: () -> string?,
	bank_bolo_ready: (() -> boolean)?,
	line: (string, boolean?) -> (),
}

function Backup.new(ctx: Ctx)
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local events = vise.events
	-- For names only the mod's own parts send: no VISE subscription (64 a script, 2026-12-11).
	local on_local = events.on_local or events.on
	local to_hex, from_hex = Util.to_hex, Util.from_hex
	local units = Units.new({ call = call, log = log, vise = vise, ped_type = ctx.ped_type })
	units.arm = Settings.backup_arm ~= false
	units.chase_task = Settings.backup_chase_task ~= false
	units.chase_brain = Settings.pursuit_unit_brain ~= false
	units.pit = Settings.pursuit_unit_pit ~= false
	units.tools = Settings.pursuit_unit_tools ~= false
	local valid, position, dist = units.valid, units.position, units.dist
	-- The radio's menu: the panel, or the game's list when the panel can't be drawn.
	local panel = RadioPanel.new({ call = call, log = log, vise = vise })
	local list = ListMenu.new({ call = call, log = log, vise = vise, by = "radio" })
	local menu: any = panel

	local on_duty = false
	local radar_request_target: string? = nil
	local ticks = 0
	local polls = 0
	local first_tick = true
	local taps = Util.tapper(TAP_MS, GAP_MS) -- D-pad down: taps and two taps
	local swallow = false -- this press was a list's or the computer's: let go before it counts
	local last_by = "D-pad down" -- how the button read last (for the log)
	local pad_seen: { [number]: boolean } = {}
	local tap_line_at = -TAP_LINE_MS
	local traffic_wants: string? = nil -- police.traffic_wants: what a tap means to the traffic stop

	-- The scene: who you're dealing with and how.
	local subject: string? = nil
	local how = "none" -- "stop", "flee", "fight", "cuffed", "caught"
	local stop_driver: string?, stop_car: string? = nil, nil -- the traffic stop on now (police.driver)
	-- Per unit (by call sign): its polls on scene with nobody to deal with. Per unit, so a
	-- unit that comes later gets its own two minutes (one shared count sent a tactical team
	-- home the moment it arrived after a patrol unit had stood by for two minutes).
	local quiet_polls: { [string]: number } = {}
	local cuffed: { [string]: boolean } = {}
	local in_car: { [string]: boolean } = {}
	local hinted: { [string]: boolean } = {} -- radio tips given this load
	local pursuit = false -- police.pursuit: a car chase is on
	local stop_hold = 0 -- polls left keeping the car a chase stopped at as the units' target
	-- A search for a runner you lost (police.pursuit_lost), and the polls since the chase ended lost.
	local search: { x: number, y: number, z: number, r: number, car: string?, polls: number, over: number?, spotted: boolean }? = nil
	local lost_wait = -1
	local high_risk = false -- police.high_risk: a high-risk stop's commands are on

	local code3 = true -- the response asked for
	local active: { Units.Unit } = {} -- every unit the radio sent, and a scene unit that joined you
	local scene: Units.Unit? = nil -- Dispatch's officer-needs-help: a unit parked at the call, fighting
	local taken: { [string]: boolean } = {} -- prisoners a transport unit is for
	local patients: { [string]: boolean } = {}
	-- People an ambulance's medics pronounced dead (user 2026-12-14: the coroner only comes for
	-- them); keyed by hex handle. No second ambulance is sent to them.
	local pronounced: { [string]: boolean } = {}
	local custody: { [string]: { health: number, dead: boolean } } = {} -- the health watch
	-- Officers acting on their own (takedown_poll). down[person]: on the ground for the cuffs
	-- or hurt by the officers; at = the poll that began (you by them puts it forward), shot =
	-- the officers hurt them, cuff = still to be cuffed. takedowns: an officer at work on one.
	local down: { [string]: { at: number, shot: boolean, cuff: boolean, take: boolean? } } = {}
	local takedowns: { any } = {}
	-- The car a chase stopped at and everyone who was in it (stop_poll); runners[p] = the
	-- poll they were seen running from it (the officers chase them down).
	local runners: { [string]: number } = {}
	-- The officers' own work (takedown_poll, stop_poll): functions and state in one table
	-- (Backup.new is at Luau's 200-local limit). ever_threat: was ever a threat; tended: seen
	-- to once, not again; fight_poll: the last poll someone was a threat; stop_scene: the car
	-- a chase stopped at; our_pick: the officers are pressing a stop's row (not you).
	local TK: any = { held = {}, fired_poll = -1000, keepers = {}, refused_n = {}, spots = {}, ever_threat = {}, tended = {}, fight_poll = -1000, stop_scene = nil, our_pick = false, by_officer = {} }
	-- The officers' brain (officer_brain.luau, 2026-12-16): a call's suspects (book: armed,
	-- surrendered), when you last dealt with each person (seen), your orders (mine), where each
	-- was a poll ago (last), since when they've given up (since), who was frisked; the plan.
	TK.brain, TK.book, TK.seen, TK.mine, TK.last, TK.since, TK.frisked = require("viduty/officer_brain"), {}, {}, {}, {}, {}, {}
	TK.plan, TK.on, TK.bp_at, TK.armed_guess, TK.victim = {}, false, -1, {}, nil
	-- Hand-over (user 2026-12-16: units took over too fast): someone you've dealt with this call
	-- (claimed) is covered, not cuffed, till you hand them over (handed): a tap of D-pad down,
	-- or the radio's "Units: take over" row. TK.waiting: those being covered for you now.
	TK.claimed, TK.handed, TK.waiting, TK.tipped = {}, {}, {}, {}
	-- Lag hunt (2026-12-16): a tick that takes SLOW_TICK_MS or more is logged with what took
	-- the time (TK.lap after each part of tick_body; units.slow_steps inside the units).
	TK.laps, TK.lap_t, TK.brain_ms, TK.slow_said = {}, nil, 0, -100000
	function TK.clock(): number?
		local ok, st = pcall(function() return vise.stats() end)
		return if ok and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms else nil
	end
	-- 2026-12-19: laps are also pieces of viduty.luau's cost lines ("backup <lap>"), timed on
	-- VISE's fine clock when it is there (Prof.now; vise.stats made a table each lap).
	function TK.timer_ms(): number?
		if Prof.on() then
			return Prof.now()
		end
		return TK.clock()
	end
	local lap_keys: { [string]: string } = {}
	function TK.lap(name: string)
		if TK.lap_t == nil then
			return
		end
		local t = TK.timer_ms()
		if t ~= nil then
			local dt = t - TK.lap_t
			if dt >= 0.5 then
				table.insert(TK.laps, { name, dt })
			end
			local key = lap_keys[name]
			if key == nil then
				key = "backup " .. name
				lap_keys[name] = key
			end
			Prof.piece(key, dt)
			TK.lap_t = t
		end
	end
	function TK.td_unit_busy(u: Units.Unit): boolean
		for _, td in takedowns do
			if td.u == u then
				return true
			end
		end
		return false
	end
	function TK.td_officer(o: string): boolean
		for _, td in takedowns do
			if td.o == o then
				return true
			end
		end
		return false
	end

	-- The radio menu.
	local page = "main"
	local want_page: string? = nil -- to open, once nothing is in the way
	local want_row: number? = nil
	local want_wait = 0 -- ticks before that
	local want_age = 0
	local want_from_list = false -- the radio key closed the talk list for this page
	local other_list = false -- the talk list is up
	local computer_open = false -- the police computer is up
	local available_for_calls = true
	local transmissions: { { id: number, text: string } } = {}
	local transmission_id = 0

	on_local("police.dispatch_availability", function(p: any)
		available_for_calls = type(p) == "table" and p.available == true
	end)

	local function record_transmission(text: any)
		if not on_duty or type(text) ~= "string" or text == "" then return end
		if transmissions[1] ~= nil and transmissions[1].text == text then return end
		transmission_id += 1
		table.insert(transmissions, 1, { id = transmission_id, text = text })
		if #transmissions > 24 then table.remove(transmissions) end
	end

	on_local("police.line", function(p: any)
		if type(p) == "table" and not p.live and not p.replay then record_transmission(p.text) end
	end)
	on_local("police.radio", function(p: any)
		if type(p) == "table" then record_transmission(p.say) end
	end)

	local hint_up = false
	local eta_poll = -100 -- the poll the countdown line was last sent on

	local function line(text: string, live: boolean?)
		if not live then
			log("on screen: " .. text)
		end
		ctx.line(text, live)
	end

	local function radio(clip: string?, say: string?)
		vise.events.emit("police.radio", { line = clip, say = say })
	end

	local function unit_radio(data: any, suffix: string, fallback: string?)
		local clip = data.clip
		if type(clip) == "string" then
			radio("u_" .. clip .. "_" .. suffix, fallback)
		elseif fallback ~= nil then
			radio(nil, fallback)
		end
	end

	local function hint(key: string, text: string)
		if not hinted[key] then
			hinted[key] = true
			line(text)
		end
	end

	local spikes = on_first_use(function()
		return require("viduty/spikes").new({ call = call, log = log, vise = vise, valid = valid, position = position,
			line = function(text: string) line(text) end })
	end, { state = function() return "none" end, busy = function() return false end,
		clear = nothing, tick = nothing, poll = nothing })
	local roadblock = on_first_use(function()
		return require("viduty/roadblock").new({ call = call, log = log, vise = vise, valid = valid, position = position,
			line = function(text: string) line(text) end,
			emit = function(name: string, p: any) vise.events.emit(name, p) end,
			to_hex = to_hex })
	end, { state = function() return "none" end, busy = function() return false end,
		held = function() return false end, clear = nothing, poll = nothing })

	local function alive(p: string?): boolean
		if not valid(p) then
			return false
		end
		local ok, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
		return ok and dead == false
	end

	local function going(u: Units.Unit?): boolean
		return u ~= nil and u.phase ~= "gone" and u.phase ~= "leaving"
	end

	-- Officer down (down.luau): made on the first tick on duty (it needs request()).
	local officer_down: any = nil
	local officer_down_ms: number? = nil
	local officer_down_aided = false -- an officer's first aid on you is over

	-- The K9 unit's dog (k9.luau).
	local k9 = on_first_use(function() return require("viduty/k9").new({ call = call, log = log, vise = vise, valid = valid, alive = alive, position = position,
		line = function(text: string) line(text) end,
		notify = function(title: string, body: string, short: string?)
			vise.events.emit("police.notify", { title = title, body = body, kind = "call", short = short })
		end,
		peds_near = units.peds_near,
		-- Seen and solid, as units.luau makes its crews (the same natives).
		show = function(ped: string)
			call("ENTITY::RESET_ENTITY_ALPHA", "h->", ped)
			call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", ped, true)
			call("ENTITY::_ENSURE_ENTITY_IS_HIGH_PRIORITY", "h,b,b->", ped, true, true)
			call("ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", ped, 255, false)
		end,
		emit = function(name: string, p: any) vise.events.emit(name, p) end,
		to_hex = to_hex,
		from_hex = from_hex,
		in_car = function(ped: string): boolean
			local ok, yes = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, true, false) -- (as arrest.luau)
			return ok and yes == true
		end,
		cuffed = function(ped: string): boolean return cuffed[ped] == true end,
	}) end, { name = function() return nil end, state = function() return nil end,
		aboard = function() return true end, clear = nothing, poll = nothing })

	-- One of the game's police lines from `ped`: their own voice when `own`
	-- (and the game has the line for it), else the police voice.
	local spoke: { [string]: number } = {}
	local refused: { [string]: boolean } = {}
	local heard: { [string]: boolean } = {}
	local function speak(ped: string?, key: string, own: boolean, woman: boolean?)
		local names = SAY[key]
		if names == nil or not valid(ped) then
			return
		end
		local who = ped :: string
		if polls - (spoke[who] or -SPEAK_GAP) < SPEAK_GAP then
			return
		end
		spoke[who] = polls
		local setting = vise.joaat(if own then "speech_params_force" else "speech_params_force_frontend")
		local voices: { number } = {}
		if own then
			table.insert(voices, 0)
		end
		if not woman then
			table.insert(voices, vise.joaat(VOICE))
		end
		local start = polls % #names
		for n = 0, #names - 1 do
			local name = names[(start + n) % #names + 1]
			for _, voice in voices do
				local id = name .. (if voice == 0 then ":own" else ":police")
				if not refused[id] then
					local record = buffer.create(96)
					buffer.writeu32(record, 0x10, vise.joaat(string.lower(name)))
					buffer.writeu32(record, 0x14, voice)
					buffer.writeu32(record, 0x1C, setting)
					buffer.writeu32(record, 0x24, 4)
					buffer.writeu8(record, 0x3C, 2)
					buffer.writeu8(record, 0x44, 2)
					buffer.writeu8(record, 0x45, 1)
					buffer.writeu8(record, 0x46, 1)
					local ok, played = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,buf->b", who, record)
					if ok and played == true then
						if not heard[id] then
							heard[id] = true
							log(string.format("speech: %s plays (%s voice)", name, if voice == 0 then "their own" else "the police"))
						end
						return
					end
					local n = (TK.refused_n[id] or 0) + 1
					TK.refused_n[id] = n
					if n >= REFUSE_MAX then
						refused[id] = true
					end
					if n == 1 or n >= REFUSE_MAX then
						log(string.format("speech: %s refused (%s voice%s)", name, if voice == 0 then "their own" else "the police",
							if n >= REFUSE_MAX then string.format(", %d times: not tried again", n) else ""))
					end
				end
			end
		end
	end

	-- Events: just noted here; the tick does the rest.
	local function person_of(p: any): string?
		if type(p) == "table" and type(p.person) == "string" then
			return from_hex(p.person)
		end
		return nil
	end
	-- Threats (see THREAT_M). by[person] = { at = the poll first seen, hot = the poll they
	-- last shot or fought, gun = they've had a gun out, why }; list = the same people.
	local threat: any = { by = {}, list = {}, said = -1000, engaged = false, called = -1000 }
	local function threat_drop(p: string, why: string)
		if threat.by[p] ~= nil then
			threat.by[p] = nil
			local i = table.find(threat.list, p)
			if i ~= nil then
				table.remove(threat.list, i)
			end
			log(string.format("threat: one fewer (%s); %d left", why, #threat.list))
		end
	end
	local function set_subject(p: string, now: string)
		subject, how = p, now
		table.clear(quiet_polls)
		if now ~= "fight" and now ~= "flee" then
			threat_drop(p, "you're dealing with them: " .. now) -- still fighting you: a threat again at the next look
		end
	end
	events.on("police.order", function(p: any)
		local who = person_of(p)
		if TK.stop_scene ~= nil and who ~= nil and table.find(TK.stop_scene.people, who) ~= nil then
			TK.stop_scene.idle = 0 -- you ordered them
		end
		if who ~= nil and not cuffed[who] then
			set_subject(who, "stop")
			TK.mine[who] = polls -- (yours for a few seconds: the officers' brain)
			-- On the ground (duty.luau's ground flag): the officers cuff them if you don't.
			if type(p) == "table" and p.ground == true and down[who] == nil then
				down[who] = { at = polls, shot = false, cuff = true }
			end
		end
	end)
	events.on("police.driver", function(p: any)
		local who = person_of(p)
		if who ~= nil and type(p) == "table" and p.on == true then
			set_subject(who, "stop")
			if type(p.car) == "string" then
				stop_driver, stop_car = who, from_hex(p.car)
			end
		end
		-- (Off when they step out too: the stop and its car stay the K9's until it ends.)
	end)
	-- You fired (presence.luau): the officers look for anyone you hit for a minute.
	on_local("police.you_fired", function(_p: any)
		TK.fired_poll = polls
	end)
	events.on("police.resist", function(p: any)
		local who = person_of(p)
		if who ~= nil then
			set_subject(who, if type(p) == "table" and p.how == "flee" then "flee" else "fight")
			local dn = down[who]
			if dn ~= nil and not dn.shot then
				down[who] = nil -- up and off again
			end
		end
	end)
	for _, name in { "police.hold", "police.arrested" } do
		events.on(name, function(p: any)
			local who = person_of(p)
			if who ~= nil then
				cuffed[who] = true
				runners[who] = nil
				if name == "police.arrested" and type(p.by) == "string" and p.by ~= "radio" then
					TK.by_officer[who] = true -- an officer's prisoner: theirs to take in
				end
				set_subject(who, "cuffed")
				local dn = down[who]
				if dn ~= nil then
					if dn.shot then
						dn.cuff = false -- first aid is still due
					else
						down[who] = nil
					end
				end
			end
		end)
	end
	for _, name in { "police.unhold", "police.let_go", "police.released", "police.booked", "police.escaped" } do
		events.on(name, function(p: any)
			local who = person_of(p)
			if who ~= nil then
				if name ~= "police.released" then
					cuffed[who] = nil
					custody[who] = nil
				end
				if name ~= "police.unhold" then
					down[who] = nil
				end
				if name == "police.booked" or name == "police.escaped" then
					runners[who] = nil
					local sc = TK.stop_scene
					local k = if sc ~= nil then table.find(sc.people, who) else nil
					if k ~= nil then
						table.remove(sc.people, k)
					end
				end
				if who == subject then
					subject, how = nil, "none"
				end
				if who == stop_driver and name ~= "police.unhold" then
					stop_driver, stop_car = nil, nil -- the stop is over
				end
			end
		end)
	end
	-- A call's people (callkit.luau): its suspects and victim, who gave up, what they carry.
	on_local("police.call_person", function(p: any)
		local who = person_of(p)
		if who ~= nil and type(p) == "table" and p.role == "suspect" then
			TK.book[who] = if p.on == true then (TK.book[who] or { armed = false }) else nil
		end
	end)
	on_local("police.profile", function(p: any)
		local who = person_of(p)
		if who ~= nil and type(p) == "table" and (p.kit == true or p.raid_suspect == true) then
			local b = TK.book[who] or { armed = false }
			TK.book[who] = b
			b.armed = b.armed or p.find == "a pistol" or p.find == "a knife"
		end
	end)
	on_local("police.surrender", function(p: any)
		local who = person_of(p)
		if who ~= nil then
			local b = TK.book[who] or { armed = false }
			TK.book[who] = b
			b.surrendered = b.surrendered or polls
		end
	end)
	on_local("police.victim", function(p: any)
		local who = person_of(p)
		if who ~= nil then
			TK.victim = { p = who, checked = false }
		end
	end)
	on_local("police.frisk", function(p: any)
		local who = person_of(p)
		if who ~= nil then
			TK.frisked[who] = true
		end
	end)
	on_local("police.call_end", function(_p: any)
		table.clear(TK.claimed)
		table.clear(TK.handed)
		table.clear(TK.waiting)
		table.clear(TK.tipped)
		table.clear(TK.book)
		table.clear(TK.since)
		table.clear(TK.mine)
		table.clear(TK.last)
		TK.victim = nil
	end)
	-- A high-risk command an officer gives (traffic.luau's say with by): in their voice.
	on_local("police.officer_say", function(p: any)
		if type(p) ~= "table" or type(p.by) ~= "string" or type(p.line) ~= "string" then
			return
		end
		local o = from_hex(p.by)
		for _, u in active do
			for i, c in u.crew do
				if c == o then
					spoke[o] = nil -- (every command is said)
					speak(o, p.line, true, WOMEN[string.upper(u.crew_models[i] or "")])
				end
			end
		end
	end)
	-- The stop's rows (traffic.luau / highrisk.luau): is a loudspeaker command offered?
	on_local("police.rows", function(p: any)
		local sc = TK.stop_scene
		local who = person_of(p)
		if sc ~= nil and who ~= nil and who == sc.driver then
			local next_row, hr_row = false, false
			if type(p.rows) == "table" then
				for _, r in p.rows do
					next_row = next_row or (type(r) == "table" and r.key == "hr_next")
					hr_row = hr_row or (type(r) == "table" and r.key == "hr_off")
				end
			end
			sc.hr_next, sc.hr_rows = next_row, hr_row -- (hr_rows: the loudspeaker commands are under way)
		end
	end)
	on_local("police.traffic_pick", function(p: any)
		local sc = TK.stop_scene
		local who = person_of(p)
		if sc ~= nil and who ~= nil and not TK.our_pick and table.find(sc.people, who) ~= nil then
			sc.idle = 0 -- you pressed one of the stop's rows
		end
	end)
	on_local("police.in_car", function(p: any) -- arrest.luau sends it
		local who = person_of(p)
		if who ~= nil then
			in_car[who] = if type(p) == "table" and p.on == true then true else nil
		end
	end)
	on_local("police.patrol_car", function(p: any)
		if type(p) == "table" and type(p.car) == "string" then
			units.your_car(from_hex(p.car))
		end
	end)
	events.on("police.pursuit", function(p: any)
		local now = type(p) == "table" and p.on == true
		local chase = Settings.backup_chase ~= false
		local car = if type(p) == "table" and type(p.car) == "string" then from_hex(p.car) else nil
		local who = person_of(p)
		if now and not pursuit then
			if TK.stop_scene ~= nil then
				TK.hold_people(TK.stop_scene, false)
			end
			TK.stop_scene = nil
			table.clear(runners)
			if TK.tscene ~= nil then
				TK.tscene = nil
				TK.traffic.clear("the chase is on again")
			end
			-- The driver is who the units deal with: guns on them where the car stops, run down
			-- if they get out and run.
			if who ~= nil and not cuffed[who] then
				set_subject(who, "flee")
			end
			local n = 0
			for _, u in active do
				if u.kind == "backup" and going(u) and u.data.prisoner == nil then
					n += 1
					if chase then
						-- Every unit joins at once: lights and siren, and a crew that's out gets back in.
						u.data.at_runner, u.data.to_runner, u.data.clear_after_chase = nil, nil, nil
						u.data.after_chase, u.data.search_wait, u.data.searching = nil, nil, nil
						units.roam(u, nil, "a car chase")
						units.set_code3(u, true, "a car chase")
						if u.phase == "there" then
							units.recall(u, "a car chase began")
						end
					end
				end
			end
			search, lost_wait, stop_hold = nil, -1, 0
			log(string.format("a car chase began: %d unit(s) with you", n))
			if n > 0 then
				line(if n == 1 then "Your backup is joining the pursuit." else "Your units are joining the pursuit.")
				radio("pursuit_join", nil)
			else
				hint("pursuit", "In a pursuit: radio for units to join it: " .. KEY_WORDS .. ".")
			end
			if Settings.backup_spikes ~= false then
				hint("spikes", "The radio can put a spike strip across the road ahead of them: " .. KEY_WORDS .. ".")
			end
		elseif not now and pursuit then
			-- It's over, however it ended: the units that were in it clear the call and go back on
			-- patrol; they don't come to you (user 2026-12-14). A unit with a prisoner keeps its
			-- job; one whose officers are out while someone is still a threat stays until that's
			-- over (backup_poll), then clears.
			local ended = if type(p) == "table" and type(p.how) == "string" then p.how else "caught"
			-- A spike strip still out is pulled; its unit clears a moment later (spikes_unit_poll).
			spikes.clear("the car chase ended (" .. ended .. ")")
			roadblock.clear("the car chase ended (" .. ended .. ")")
			-- Still in the car (they gave up, crashed, were boxed in): no longer running.
			if who ~= nil and who == subject and how == "flee" and ended ~= "driver out" and ended ~= "lost" then
				set_subject(who, "stop")
			end
			local cleared, held, kept = 0, 0, 0
			local stopped = STOPPED_ENDS[ended] == true and car ~= nil and valid(car)
			local lost = ended == "lost"
			if chase then
				for _, u in active do
					if u.kind == "backup" and going(u) and u.data.prisoner == nil then
						local by_car = u.data.at_runner == true
						u.data.at_runner, u.data.to_runner = nil, nil
						if stopped then
							-- To the car (boxing it in on the way, units.luau), officers out there; clear after.
							u.data.after_chase = true
							if u.phase == "there" then
								u.data.at_runner = by_car or nil
							else
								u.data.to_runner = true
							end
							kept += 1
						elseif lost then
							u.data.after_chase, u.data.search_wait = true, true
							units.set_code3(u, false, "the chase ended: a search")
							kept += 1
						elseif #threat.list > 0 and u.phase == "there" then
							u.data.clear_after_chase = true
							held += 1
						else
							units.dismiss(u, "the car chase ended (" .. ended .. ")")
							line(u.name .. " is clear.")
							if cleared == 0 then
								unit_radio(u.data, "clear", nil)
							end
							cleared += 1
						end
					end
				end
			end
			if stopped and car ~= nil then
				-- Everyone who was in it: the driver and whoever's in the other seats.
				local people: { string } = {}
				if who ~= nil and valid(who) then
					table.insert(people, who)
				end
				for seat = -1, 2 do
					local ok_f, free = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", car, seat)
					if ok_f and free == false then
						local ok_p, ped = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, seat)
						if ok_p and valid(ped) and table.find(people, ped) == nil then
							table.insert(people, ped)
						end
					end
				end
				TK.stop_scene = { car = car, driver = who, people = people, idle = 0, polls = 0, hr_next = false,
					hr_wait = 0, next_press = 0, asked = {}, took = false }
				log(string.format("the stopped car: %d in it (the driver%s)", #people, if #people > 1 then " and passengers" else ""))
				-- The traffic coming up to it is held back (scene_traffic.luau).
				local cx, cy = position(car)
				local me_now = ctx.player_ped()
				local yours: string? = nil
				if me_now ~= nil and valid(me_now) then
					local ok_y, y_car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me_now, false)
					yours = if ok_y and valid(y_car) then y_car else nil
				end
				if Settings.scene_traffic ~= false and cx ~= nil and cy ~= nil then
					TK.tscene = { car = car, x = cx, y = cy, polls = 0, yours = yours }
				end
			end
			if stopped and kept > 0 then
				stop_hold = STOP_HOLD_POLLS
				line(if kept == 1 then "Your backup is moving in on the vehicle." else "Your units are moving in on the vehicle.")
			elseif lost and kept > 0 then
				lost_wait = 0
			end
			log(string.format("the car chase ended (%s): %d unit(s) cleared the call, %d held by a threat, %d kept (%s)", ended, cleared,
				held, kept, if stopped then "to the car" elseif lost then "a search" else "-"))
		end
		pursuit = now
		local runner = if now and chase then car elseif not now and stop_hold > 0 then car else nil
		units.chase(if runner ~= nil and valid(runner) then runner else nil)
	end)
	-- pursuit.luau's search for a runner you lost: units waiting for it search the circle.
	on_local("police.pursuit_lost", function(p: any)
		if type(p) ~= "table" then
			return
		end
		if p.on == true and type(p.x) == "number" and type(p.y) == "number" then
			local sr = { x = p.x, y = p.y, z = if type(p.z) == "number" then p.z else 0,
				r = if type(p.radius) == "number" and p.radius > 0 then p.radius else 250,
				car = if type(p.car) == "string" then from_hex(p.car) else nil, polls = 0, over = nil, spotted = false }
			search = sr
			lost_wait = -1
			local n = 0
			for _, u in active do
				if u.kind == "backup" and going(u) and u.data.search_wait then
					u.data.search_wait, u.data.searching = nil, true
					units.roam(u, { x = sr.x, y = sr.y, z = sr.z, r = sr.r * SEARCH_R_PART }, "a search for the runner you lost")
					n += 1
				end
			end
			log(string.format("a search began (%.0f m round %.0f, %.0f): %d unit(s) search it", sr.r, sr.x, sr.y, n))
			if n > 0 then
				line(if n == 1 then "Your backup is searching the area." else "Your units are searching the area.")
			end
		elseif p.on == false and search ~= nil then
			search.over = 0 -- decided at the next polls: the chase back on, or they got away
		end
	end)

	on_local("police.intercept_failed", function(p: any)
		if pursuit and type(p.name) == "string" then
			line(p.name .. ": No clear route ahead. Rejoining the pursuit.")
		end
	end)
	on_local("police.high_risk", function(p: any)
		local who = person_of(p)
		local now = type(p) == "table" and p.on == true
		if now and who ~= nil and not cuffed[who] then
			set_subject(who, "stop")
		end
		if now ~= high_risk then
			log("a high-risk stop " .. (if now then "began: officers cover the car from by you" else "ended"))
		end
		high_risk = now
	end)
	events.on("police.list", function(p: any)
		if type(p) == "table" and p.by ~= "radio" then
			other_list = p.open == true
		end
	end)
	on_local("police.computer_state", function(p: any)
		computer_open = type(p) == "table" and p.open == true
	end)
	on_local("police.hint_state", function(p: any)
		hint_up = type(p) == "table" and p.up == true
	end)
	-- A crash call's wreck coned off (scene.luau, crash_kit.luau): the traffic coming up to it
	-- is held back, as at a stopped car (scene_traffic.luau); {on = false} ends it.
	events.on("police.scene_traffic", function(p: any)
		if type(p) ~= "table" then return end
		if p.on == true and type(p.car) == "string" and Settings.scene_traffic ~= false then
			local car = from_hex(p.car)
			if car ~= nil and valid(car) then
				local cx, cy = position(car)
				if cx ~= nil and cy ~= nil then
					TK.tscene = { car = car, x = cx, y = cy, polls = 0 }
					log("scene traffic: held at a wreck")
				end
			end
		elseif p.on == false and TK.tscene ~= nil then
			TK.tscene = nil
			TK.traffic.clear("the wreck is cleared")
		end
	end)
	local asked: any = nil -- police.backup_ask, done on the next tick (it needs the radio's functions)
	events.on("police.backup_ask", function(p: any)
		if type(p) == "table" and type(p.kind) == "string" then
			asked = { kind = if p.kind == "ambulance" then "ems" else p.kind, code3 = if type(p.code3) == "boolean" then p.code3 else nil,
				person = if type(p.person) == "string" then from_hex(p.person) else nil, radar = p.radar == true,
				on = if type(p.on) == "boolean" then p.on else nil }
		end
	end)

	-- A callout on (callouts' police.call_start / police.call_end): the radio's Code 4 row.
	-- Only the mod's own parts send these: local listeners (none of VISE's 64 subscriptions).
	local call_on: any = nil
	local raid_id: number? = nil
	local raid_targets: { string } = {}
	local raid_units_sent = false
	on_local("police.call_start", function(p: any)
		call_on = if type(p) == "table" and p.id ~= nil then p.id else true
		if type(p) == "table" and (p.kind == "drug_raid" or p.kind == "firearms_raid" or p.kind == "contraband_raid"
			or p.kind == "bank_heist" or p.kind == "hostage_crisis" or p.kind == "armed_standoff") then
			raid_id = p.id
		end
	end)
	on_local("police.raid_status", function(p: any)
		if raid_id ~= nil and type(p) == "table" and p.id == raid_id and type(p.targets) == "table" then
			table.clear(raid_targets)
			for _, target in p.targets do
				table.insert(raid_targets, from_hex(target))
			end
		end
	end)
	on_local("police.call_end", function(p: any)
		if type(p) ~= "table" or p.id == nil or p.id == call_on or call_on == true then
			call_on = nil
			raid_id, raid_units_sent = nil, false
			table.clear(raid_targets)
		end
	end)
	-- A call Dispatch offers (police.call_offer, local): the Accept / Decline rows.
	local offer_on: string? = nil
	-- D-pad right for the offer: down last tick, and a press to let go of first
	-- (one held when the offer came, or one a list or panel had).
	local answer_was, answer_swallow = false, true
	on_local("police.call_offer", function(p: any)
		if type(p) == "table" and p.on == true then record_transmission(p.text) end
		offer_on = if type(p) == "table" and p.on == true then (if type(p.title) == "string" then p.title else "the call") else nil
		answer_swallow = true
	end)
	on_local("police.traffic_wants", function(p: any)
		traffic_wants = if type(p) == "table" and type(p.wants) == "string" then p.wants else nil
	end)

	-- The booking sheet, as booking.luau shows it at a station: police_duty
	-- answers police.charges_ask at once with police.charges.
	local sheet: any = nil
	events.on("police.charges", function(p: any)
		if type(p) == "table" then
			sheet = p
		end
	end)
	local function book(person: string, by: string)
		sheet = nil
		vise.events.emit("police.charges_ask", { person = to_hex(person) })
		local s = sheet
		-- Counted by Dispatch; the police computer keeps the record.
		vise.events.emit("police.booked", { person = to_hex(person),
			name = if s ~= nil and type(s.name) == "string" then s.name else nil,
			charges = if s ~= nil and type(s.charges) == "string" and s.charges ~= "" then s.charges else nil,
			days = if s ~= nil and type(s.days) == "number" then s.days else nil,
			station = nil, by = by })
		local name = if s ~= nil and type(s.name) == "string" then s.name else "Unidentified person"
		local text
		if s ~= nil and type(s.charges) == "string" and s.charges ~= "" then
			text = string.format("%s. Charges: %s. Taken in by %s.", name, s.charges, by)
		else
			text = string.format("%s. No charges found: held for questioning. Taken in by %s.", name, by)
		end
		log("booking sheet: " .. text)
		vise.events.emit("police.notify", { title = "Booked", body = text, kind = "booked" })
	end

	-- People near you (the game's list), for the hurt check.
	local function people_near(me: string, radius: number): { string }
		local out: { string } = {}
		local kind = ctx.ped_type()
		local x, y, z = position(me)
		if kind == nil or x == nil then
			return out
		end
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return out
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, radius, set, kind) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, (if ok_n then n else 0) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if ok_item then
					local ok_ped, p = call("MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
					if ok_ped and valid(p) and p ~= me then
						table.insert(out, p)
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return out
	end

	-- Whose crew or car an entity is (its call sign), if it's one of ours.
	local partner = nil
	local function ours(e: string): string?
		if partner and partner.owns(e) then return "Partner" end
		for _, u in units.all() do
			if u.car == e or table.find(u.crew, e) ~= nil then
				return u.name
			end
		end
		return nil
	end

	-- May this person be a threat at all? Not a prisoner, a patient, one of ours or the game's police.
	local function threat_ok(p: string): boolean
		if cuffed[p] or in_car[p] or taken[p] or patients[p] or ours(p) ~= nil or not alive(p) then
			return false
		end
		local _, cop = call("PED::_IS_PED_A_COP", "h->b", p)
		return cop ~= true
	end

	-- Down: hurt, and no gun in hand (dropped it, or never had one out).
	local function threat_is_down(p: string): boolean
		local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", p, GUN)
		if armed == true then
			return false
		end
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", p)
		local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", p)
		return ok_h and ok_m and type(h) == "number" and type(m) == "number" and m > 0 and h / m < DOWN_SHARE
	end

	local function threat_add(p: string, why: string)
		TK.fight_poll = polls
		local t = threat.by[p]
		local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", p, GUN)
		local gun = armed == true or why == "shooting"
		if t ~= nil then
			if t.down_at == nil then
				t.hot, t.gun = polls, t.gun or gun
			end
		elseif #threat.list < THREAT_MAX then
			TK.ever_threat[p] = true
			threat.by[p] = { at = polls, hot = polls, gun = gun, why = why }
			table.insert(threat.list, p)
			log(string.format("threat: someone is %s (%s); %d threat(s)", why, if gun then "a gun out" else "no gun out", #threat.list))
		end
	end

	-- Who is shooting, or fighting you, near you; and who no longer is.
	local function threat_look(me: string)
		local mx, my = position(me)
		if mx == nil or my == nil then
			return
		end
		if polls % THREAT_EVERY == 0 then
			-- The stopped car's people (and whoever you're dealing with) fighting one of the officers.
			local watch: { string } = if TK.stop_scene ~= nil then table.clone(TK.stop_scene.people) else {}
			if subject ~= nil and table.find(watch, subject) == nil then
				table.insert(watch, subject)
			end
			for _, p in watch do
				if threat.by[p] == nil and valid(p) and threat_ok(p) then
					local px, py = position(p)
					for _, u in active do
						if u.kind == "backup" and u.phase == "there" and px ~= nil and py ~= nil then
							for _, o in u.crew do
								local ox, oy = position(o)
								if ox ~= nil and oy ~= nil and dist(ox, oy, px, py) <= 30 then
									local _, on_them = call("PED::IS_PED_IN_COMBAT", "h,h->b", p, o)
									if on_them == true and threat.by[p] == nil then
										threat_add(p, "fighting an officer")
									end
								end
							end
						end
					end
				end
			end
			for _, p in people_near(me, THREAT_M) do
				local _, on_you = call("PED::IS_PED_IN_COMBAT", "h,h->b", p, me)
				local why: string? = if on_you == true then "attacking you" else nil
				if why == nil then
					local _, shooting = call("PED::IS_PED_SHOOTING", "h->b", p)
					why = if shooting == true then "shooting" else nil
				end
				if why ~= nil and (threat.by[p] ~= nil or threat_ok(p)) then
					threat_add(p, why)
				end
			end
		end
		for i = #threat.list, 1, -1 do
			local p = threat.list[i]
			local px, py = position(p)
			if not alive(p) then
				threat_drop(p, "down")
			elseif cuffed[p] then
				threat_drop(p, "in cuffs")
			elseif px == nil or py == nil or dist(px, py, mx, my) > THREAT_FAR_M then
				threat_drop(p, "far away")
			elseif threat.by[p].down_at ~= nil or (threat.by[p].gun and threat_is_down(p)) then -- fists fighters keep their fight
				local t = threat.by[p]
				if t.down_at == nil then
					t.down_at = polls
					log("threat: down (hurt, no gun in hand): held at gunpoint, no more fighting")
					if threat.engaged then
						line("Suspect down. Your units have them covered: go and cuff them.")
					end
				elseif polls - t.down_at > THREAT_DOWN_KEEP then
					threat_drop(p, string.format("left on the ground for %d s", THREAT_DOWN_KEEP / 2))
				elseif polls % THREAT_EVERY == 0 and not threat_is_down(p) then
					t.down_at, t.hot = nil, polls
					log("threat: back up with a gun: a threat again")
				end
			elseif polls - threat.by[p].hot > THREAT_KEEP then
				threat_drop(p, string.format("quiet for %d s", THREAT_KEEP / 2))
			end
		end
		if #threat.list == 0 and threat.engaged then
			threat.engaged = false
			line("Threat's over. Your units are standing by.")
		end
	end

	-- How many officers are on each threat now.
	local function threat_counts(): { [string]: number }
		local n: { [string]: number } = {}
		for _, u in active do
			if type(u.data.tasks) == "table" then
				for _, t in u.data.tasks do
					if (t.job == "engage" or t.job == "hold") and t.who ~= nil and threat.by[t.who] ~= nil then
						n[t.who] = (n[t.who] or 0) + 1
					end
				end
			end
		end
		return n
	end

	-- The threat for an officer: the nearest, one with officers on it already counting as further.
	local function threat_for(o: string, n: { [string]: number }): string?
		local ox, oy = position(o)
		local best: string?, best_score = nil, math.huge
		if ox == nil or oy == nil then
			return nil
		end
		for _, p in threat.list do
			local px, py = position(p)
			if px ~= nil and py ~= nil then
				local score = dist(ox, oy, px, py) + THREAT_SHARE_M * (n[p] or 0)
				if score < best_score then
					best, best_score = p, score
				end
			end
		end
		return best
	end

	local function health_share(p: string): number
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", p)
		local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", p)
		if ok_h and ok_m and type(h) == "number" and type(m) == "number" and m > 0 then
			return h / m
		end
		return 1
	end

	-- The nearest hurt person within HURT_NEAR_M, not one of our crews; else
	-- you, if you're hurt.
	local function hurt_near(me: string): string?
		local mx, my = position(me)
		if mx == nil or my == nil then
			return nil
		end
		local best, best_d = nil, math.huge
		for _, p in people_near(me, HURT_NEAR_M) do
			if not patients[p] and ours(p) == nil and not pronounced[to_hex(p)] then
				local _, human = call("PED::IS_PED_HUMAN", "h->b", p)
				if human == true then
					local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
					if dead == true or health_share(p) < HURT_HEALTH then
						local x, y = position(p)
						if x ~= nil and y ~= nil then
							local d = dist(x, y, mx, my)
							if d < best_d then
								best, best_d = p, d
							end
						end
					end
				end
			end
		end
		if best == nil and not patients[me] and health_share(me) < YOU_HURT_HEALTH then
			return me
		end
		return best
	end

	-- A cuffed person near you, on foot, no unit for them yet; else one riding in your car.
	local function prisoner_near(me: string): (string?, string?)
		local mx, my = position(me)
		if mx == nil or my == nil then
			return nil, nil
		end
		local riding: string? = nil
		for p in cuffed do
			if not taken[p] and alive(p) then
				local x, y = position(p)
				if x ~= nil and y ~= nil and dist(x, y, mx, my) <= CUFFED_NEAR_M then
					if in_car[p] then
						riding = p
					else
						return p, nil
					end
				end
			end
		end
		return nil, riding
	end

	-- The agency whose area you're in: the duty kit's table (lib/viduty/agencies.luau,
	-- `Agencies.at(x, y, z) -> {key, name, car = {model, preset?}, officers = {models}}`)
	-- when this build has it; nil otherwise, and the city police models here are used.
	local agencies_ok, Agencies = pcall(require, "viduty/agencies")
	-- Key Lento and Ambrosia have no street officers in the game's files: agencies.luau
	-- lists their boat officers (men, women) and their desk officers (desk_men,
	-- desk_women). The user, 2026-12-11: the desk officers' own clothes are the town's
	-- patrol uniform (navy shirt, patches, badge); the boat polo and vest are wrong. Crews
	-- there are desk officers, each seat with a boat officer to use if its model won't load.
	-- An agency's crew models, and per seat the models to use instead (nil: none).
	local function crew_of(ag: any): ({ string }?, { string }?)
		if type(ag) ~= "table" then
			return nil, nil
		end
		if (ag.key == "vcpd" or ag.key == "vdpd") and agencies_ok then
			-- Vice City and Vice-Dale use bike kits. Borrow Vice Beach street officers for car crews.
			local street = Agencies.get("vbpd")
			if street ~= nil then
				for _, model in street.women do WOMEN[string.upper(model)] = true end
				return street.officers, nil
			end
			return nil, nil
		end
		local dm = if type(ag.desk_men) == "table" then ag.desk_men else {}
		local dw = if type(ag.desk_women) == "table" then ag.desk_women else {}
		if #dm > 0 then
			local man = dm[math.random(#dm)]
			local second = if #dw > 0 and math.random(2) == 1 then dw[math.random(#dw)] else dm[math.random(#dm)]
			local boat_m = if type(ag.men) == "table" and #ag.men > 0 then ag.men[1] else man
			local boat_w = if type(ag.women) == "table" and #ag.women > 0 then ag.women[1] else boat_m
			local second_alt = if table.find(dw, second) ~= nil then boat_w else boat_m
			return { man, second }, { boat_m, second_alt }
		end
		return if type(ag.officers) == "table" and #ag.officers > 0 then ag.officers else nil, nil
	end
	local function voices_of(ag: any)
		if type(ag) ~= "table" then
			return
		end
		for _, list in { ag.women, ag.desk_women } do
			if type(list) == "table" then
				for _, w in list do
					if type(w) == "string" then
						WOMEN[string.upper(w)] = true -- their officers' voices
					end
				end
			end
		end
	end
	local agency_said: string? = nil
	local function agency_at(me: string): any
		if not agencies_ok or type(Agencies) ~= "table" or type((Agencies :: any).at) ~= "function" then
			return nil
		end
		local x, y, z = position(me)
		if x == nil then
			return nil
		end
		local ok, a = pcall((Agencies :: any).at, x, y, z)
		if not ok or type(a) ~= "table" then
			return nil
		end

		if a.name ~= agency_said then
			agency_said = a.name
			log("units come from " .. tostring(a.name) .. " (your area)")
		end
		return a
	end

	if Settings.partner_enabled ~= false then
		partner = Partner.new({
			call = call, log = log, line = line, events = events, units = units,
			person_of = person_of, speak = speak, health_share = health_share, hurt = HURT_HEALTH,
			available = function(person)
				return not cuffed[person] and not in_car[person] and not taken[person] and not patients[person] and not ours(person)
			end,
			officer = function(me, key)
				local agency = (key and agencies_ok and Agencies.get(key)) or agency_at(me)
				voices_of(agency)
				local models, alternatives = crew_of(agency)
				if not models or #models == 0 then models = Units.OFFICERS end
				local i = math.random(#models)
				local model = models[i]
				return model, alternatives and alternatives[i], WOMEN[string.upper(model)] == true
			end,
		})
	end

	-- This kind's first call sign with no unit on it.
	local function free_sign(k: Kind): number?
		for i, sign in k.signs do
			local used = false
			for _, u in active do
				if u.name == sign and u.phase ~= "gone" then
					used = true
				end
			end
			if scene ~= nil and scene.name == sign and scene.phase ~= "gone" then
				used = true
			end
			if not used then
				return i
			end
		end
		return nil
	end

	local function free_count(k: Kind): number
		local n = 0
		for _, sign in k.signs do
			local used = scene ~= nil and scene.name == sign and scene.phase ~= "gone"
			for _, u in active do
				if u.name == sign and u.phase ~= "gone" then
					used = true
				end
			end
			if not used then
				n += 1
			end
		end
		return n
	end

	local function card(u: Units.Unit, body: string, short: string)
		vise.events.emit("police.notify", { title = u.name, body = body, kind = "call", short = short })
	end

	-- A row of the menu chosen: asks for that unit.
	local recovery = Recovery.new({
		call = call, valid = valid, position = position, ped_type = ctx.ped_type,
		pronounced = function(h: string): boolean return pronounced[to_hex(h)] == true end,
		dismiss = units.dismiss, out = units.out, line = line,
		complete = function(kind, target, success, text)
			line(text)
			vise.events.emit("police.service_result", { kind = kind, target = to_hex(target), success = success, text = text })
		end,
	})

	local function request(me: string, key: string, code: boolean?, person: string?, response_slot: number?, quiet: boolean?): boolean
		local code3 = if code == nil then code3 else code
		if (key == "traffic" and Settings.backup_traffic_unit == false)
			or (key == "unmarked" and Settings.backup_unmarked_unit == false) then
			return false
		end
		if key == "unmarked" or key == "tow" or key == "coroner" or key == "supervisor" then
			code3 = false
		end
		local k = KINDS[key]
		if k == nil then return false end
		local i = free_sign(k)
		if i == nil then
			line(k.why_full)
			return false
		end
		-- A spike strip: only in a car chase, one at a time, on a road ahead of the runner.
		local spike_plan: any = nil
		local runner = units.chase_car()
		if key == "spikes" then
			if not pursuit or runner == nil or not valid(runner) then
				line("Spike strips are for a car chase.")
				return false
			end
			if spikes.busy() then
				line("A spike strip is already out.")
				return false
			end
			local why: string?
			spike_plan, why = spikes.plan(runner :: string)
			if spike_plan == nil then
				line(why or "No road ahead of the suspect to set the strip up on.")
				return false
			end
		end
		-- A roadblock: only in a car chase, one at a time, two units across the runner's road ahead.
		local block_plan: any = nil
		if key == "roadblock" then
			if not pursuit or runner == nil or not valid(runner) or subject == nil then
				line("Roadblocks are for a car chase.")
				return false
			end
			if roadblock.busy() then
				line("A roadblock is already up.")
				return false
			end
			local why: string?
			block_plan, why = spikes.plan(runner :: string)
			if block_plan == nil then
				line(if why ~= nil then string.gsub(why, "set the strip up on", "block") else "No road ahead of the suspect to block.")
				return false
			end
		end
		local data: any = { kind = k, clip = k.clips[i], tasks = {}, arrived = false, polls = 0 }
		local spec: any = { kind = k.job, name = k.signs[i], code3 = code3, data = data, response_slot = response_slot }
		if key == "air" then
			spec.car_model = "0x58FC7079F9A30ABA" -- vise-validate: model-hash (polmav)
			spec.crew_models, spec.seats = { Units.OFFICERS[1] }, { -1 }
		elseif k.job == "crew" then
			for _, unit in active do
				if unit.kind == "crew" and going(unit) then
					line("Dismiss your current response crew first.")
					return false
				end
			end
			local m = Units.SWAT
			spec.car_model = if key == "riot_crew" then Units.RIOT else "0xAB8A9425D879B1C4" -- vise-validate: model-hash (montagne)
			spec.preset = if key == "suv_crew" then 0x38332F67 else nil
			spec.crew_models, spec.seats = { m[1], m[2], m[1], m[2] }, { -1, 0, 1, 2 }
			spec.guns = { "tactical", "tactical", "tactical", "tactical" }
		elseif key == "tactical" then
			local m = Units.SWAT
			spec.car_model, spec.preset = Units.RIOT, nil
			spec.crew_models, spec.seats = { m[1], m[2], m[1], m[2] }, { -1, 0, 1, 2 }
			spec.guns = { "tactical", "tactical", "tactical", "tactical" }
			data.tactical = true
		elseif key == "fire" then
			local x, y, z = position(me)
			if x == nil or y == nil or z == nil then
				line("Dispatch couldn't locate the fire response.")
				return false
			end
			spec.car_model = "0x9F174535F0776A5B" -- vise-validate: model-hash (firetruk2)
			spec.crew_models, spec.seats = Units.MEDICS, { -1, 0 }
			spec.at = { x = x, y = y, z = z }
			data.fire_site = spec.at
		elseif k.job == "recovery" then
			local work, why = recovery.prepare(me, key, person)
			if work == nil then line(why or "Recovery target unavailable."); return false end
			spec.car_model = if key == "tow" then Recovery.CARRIER else Recovery.VAN
			spec.crew_models = { if key == "tow" then Recovery.OPERATOR else Units.MEDICS[1] }
			spec.seats, spec.at, spec.no_move_up = { -1 }, work.origin, true
			data.recovery = work
		elseif key == "ems" then
			local hurt = if person ~= nil and valid(person) and not patients[person] then person else hurt_near(me)
			if hurt == nil then
				line("Nobody hurt near you.")
				return false
			end
			local m = Units.MEDICS
			spec.car_model, spec.preset = Units.AMBULANCE, nil
			spec.crew_models, spec.seats = { m[1], m[math.random(#m)] }, { -1, 0 }
			data.patient, data.step = hurt, "go"
		else
			local ag = agency_at(me)
			local own, alt = crew_of(ag)
			local m = own or Units.OFFICERS
			local car = if ag ~= nil and type(ag.car) == "table" and type(ag.car.model) == "string" then ag.car else nil
			spec.car_model = if car ~= nil then car.model else Units.POLICE_CAR
			spec.preset = if car ~= nil then (if type(car.preset) == "number" then car.preset else nil) else Units.POLICE_PRESET
			spec.look = if car ~= nil and type(car.look) == "table" then car.look else nil
			spec.crew_models, spec.seats = if alt ~= nil then m else { m[1], m[math.random(#m)] }, { -1, 0 }
			spec.crew_alt = alt
			data.agency = if ag ~= nil then ag.key else nil
			voices_of(ag)
			if key == "unmarked" or key == "supervisor" then
				spec.car_model, spec.preset, spec.look = Units.POLICE_CAR, nil, nil
				if key == "supervisor" then
					spec.crew_models, spec.seats, spec.crew_alt = { m[1] }, { -1 }, nil
				end
			elseif key == "suv" then
				spec.car_model, spec.preset, spec.look = "0xAB8A9425D879B1C4", 0x38332F67, nil -- vise-validate: model-hash (montagne)
				spec.guns = { "officer", "shotgun" } -- the SUV's passenger carries the shotgun
			elseif key == "response" then
				spec.car_model, spec.preset, spec.look = "0xE72C86983FEF4C16", 0xA8CE1EF9, nil -- vise-validate: model-hash (lowline)
			elseif key == "traffic" then
				spec.crew_models, spec.seats, spec.crew_alt = { m[1] }, { -1 }, nil
			elseif key == "k9" then
				-- The handler alone in a police SUV; the dog rides in the boot (k9.luau).
				spec.car_model, spec.preset, spec.look = "0xAB8A9425D879B1C4", 0x38332F67, nil -- vise-validate: model-hash (montagne)
				spec.crew_models, spec.seats, spec.crew_alt = { m[1] }, { -1 }, nil
				data.k9 = true
			elseif key == "roadblock" and block_plan ~= nil then
				-- Its car across the runner's lane at the block, the other unit's across the other.
				spec.place = roadblock.place(block_plan, 1)
				data.roadblock = 1
			elseif key == "spikes" and spike_plan ~= nil then
				-- One officer; the car parked past the strip at the runner's right, lights on.
				local p = spike_plan
				spec.crew_models, spec.seats, spec.crew_alt = { m[1] }, { -1 }, nil
				spec.place = { x = p.x + p.fx * SPIKES_CAR_PAST_M + math.cos(p.h) * SPIKES_CAR_SIDE_M,
					y = p.y + p.fy * SPIKES_CAR_PAST_M + math.sin(p.h) * SPIKES_CAR_SIDE_M, z = p.z, heading = p.h, exact = true }
				data.spikes = true
			end
			data.unmarked = key == "unmarked"
			data.no_transport = key == "traffic" or key == "spikes" or key == "k9" or key == "roadblock" or data.unmarked
			if key == "transport" then
				local prisoner, riding = prisoner_near(me)
				if person ~= nil and cuffed[person] and not taken[person] and alive(person) and not in_car[person] then
					prisoner = person
				end
				if prisoner == nil then
					line(if riding ~= nil then "Get your prisoner out of your car first." else "Nobody in cuffs near you.")
					return false
				end
				-- A patrol unit already with you takes them in its own car: no wagon needed.
				if Settings.backup_take_prisoner ~= false then
					for _, b in active do
						if b.kind == "backup" and b.phase == "there" and not b.data.tactical
							and not b.data.no_transport and b.data.prisoner == nil
							and #b.seats <= 2 and alive(b.crew[1]) then
							b.data.prisoner, b.data.step, b.data.polls = prisoner, "fetch", 0
							taken[prisoner] = true
							log(string.format("transport: %s (on scene) takes the prisoner in its own car", b.name))
							line(b.name .. " will take your prisoner in.")
							speak(b.crew[#b.crew], "take", true, WOMEN[string.upper(b.crew_models[#b.crew])])
							return true
						end
					end
				end
				data.prisoner, data.step = prisoner, "fetch"
			end
		end
		if radar_request_target == person and key == "patrol" and person ~= nil and alive(person) then
			local x, y, z = position(person)
			if x ~= nil and y ~= nil and z ~= nil then
				spec.at = { x = x, y = y, z = z }
				data.radar_driver = person
			end
		end
		local u = units.order(spec)
		if u == nil then
			line("Dispatch: no units available.")
			return false
		end
		table.insert(active, u)
		data.raid_target_index = #active
		if pursuit and u.kind == "backup" and Settings.backup_chase ~= false then
			u.code3 = true -- asked for in a car chase: lights and siren whatever was asked
		end
		if block_plan ~= nil and runner ~= nil and subject ~= nil then
			-- The second car: the next free sign, across the other lane.
			local j = free_sign(k)
			if j ~= nil then
				local data2: any = { kind = k, clip = nil, tasks = {}, arrived = false, polls = 0, roadblock = 2, no_transport = true }
				local spec2: any = table.clone(spec)
				spec2.name, spec2.data, spec2.place = k.signs[j], data2, roadblock.place(block_plan, 2)
				local u2 = units.order(spec2)
				if u2 ~= nil then
					table.insert(active, u2)
				end
			end
			roadblock.set(block_plan, subject :: string, runner)
			line(string.format("%s: Setting up a roadblock %d m ahead of the suspect.", u.name, math.floor(block_plan.d + 0.5)))
		end
		if spike_plan ~= nil and runner ~= nil then
			spikes.lay(spike_plan, u.name, runner)
			line(string.format("%s: Setting up spikes %d m ahead of the suspect.", u.name, math.floor(spike_plan.d + 0.5)))
		end
		if data.prisoner ~= nil then
			taken[data.prisoner] = true
		end
		if data.patient ~= nil then
			patients[data.patient] = true
		end
		local code = if code3 then "Code 3" else "Code 2"
		log(string.format("asked for: %s (%s), %s", k.what, u.name, code))
		if response_slot == nil then
			card(u, string.format("%s responding, %s.", k.what, code), string.format("%s, %s", k.what, code))
			if not quiet then
				speak(me, "ask", false) -- (quiet: an officer asked, not you)
			end
			unit_radio(data, if code3 then "c3" else "c2", "backup")
		end
		eta_poll = -100
		return true
	end

	-- police.unit: what a unit is doing, for the map and other parts.
	local function announce(u: Units.Unit, gone: boolean)
		local d = u.data
		local status = if gone then "gone" else units.status(u)
		local moving = status == "en route" or status == "following"
		if status == d.sent and not (moving and polls - (d.sent_poll or 0) >= 10) then
			return
		end
		d.sent, d.sent_poll = status, polls
		local x, y = nil, nil
		if not gone and valid(u.car) then
			x, y = position(u.car :: string)
		end
		local k: any = d.kind
		local crew: { string } = {}
		if not gone then
			for _, ped in u.crew do
				if valid(ped) then
					table.insert(crew, to_hex(ped))
				end
			end
		end
		vise.events.emit("police.unit", {
			name = u.name, kind = if k ~= nil then k.key else "patrol", what = if k ~= nil then k.what else "Patrol unit",
			status = status, car = if not gone and valid(u.car) then to_hex(u.car :: string) else nil,
			eta = units.eta(u), dist = math.floor(u.dist), code3 = u.code3, x = x, y = y, crew = crew,
		})
	end

	local function say_clear(u: Units.Unit)
		line(u.name .. " is clear.")
		unit_radio(u.data, "clear", nil)
	end

	-- Sends one unit back (a row of the units page).
	local function send_back(u: Units.Unit)
		if not going(u) then
			return
		end
		local d = u.data
		if u.kind == "transport" and d.step == "load" then
			-- The prisoner is theirs already: they go with them.
			book(d.prisoner, "a transport unit")
			d.step = "done"
		end
		if u.kind == "recovery" then recovery.cancel(u) end
		units.dismiss(u, "you sent them back")
		say_clear(u)
	end

	-- The major response stays assigned only while one of its units is still on
	-- its way or there: if every queued unit failed to find a road, it can be asked again.
	local function sync_raid_response()
		if not raid_units_sent then
			return
		end
		for _, u in active do
			if u.response_slot ~= nil and going(u) then
				return
			end
		end
		raid_units_sent = false
		log("major response: no unit of it is left, it can be asked for again")
	end

	-- The chase brain's jobs on the radio (unit_chase_brain.luau): a unit says what it's
	-- doing when it takes on a job worth hearing; one line at most every JOB_LINE_S, and a
	-- unit's same job not again within JOB_SAME_S.
	local JOB_LINE_S, JOB_SAME_S = 4.0, 20.0
	local JOB_WORDS: { [string]: string } = {
		primary = "%s: I've got the eyeball.",
		parallel = "%s: Taking the parallel.",
		cutoff = "%s: I'm ahead of them, cutting them off.",
		pit = "%s: Lining up a PIT.",
		pit_done = "%s: PIT successful, they've spun out!",
	}
	local job_line_at = -math.huge
	local job_said: { [string]: number } = {}
	units.on_job = function(name: string, job: string, _why: string)
		local words = JOB_WORDS[job]
		if words == nil or not pursuit then
			return
		end
		local now = (TK.clock() or 0) / 1000
		local key = name .. "/" .. job
		if now - job_line_at < JOB_LINE_S and job ~= "pit_done" then
			return
		end
		if job_said[key] ~= nil and now - job_said[key] < JOB_SAME_S then
			return
		end
		job_line_at, job_said[key] = now, now
		line(string.format(words, name))
	end
	units.on_ask = function(kind: string): boolean
		if not pursuit or (kind == "spikes" and Settings.backup_spikes == false) then
			return false
		end
		local ok_me, me = call("PLAYER::PLAYER_PED_ID", "->h")
		if not ok_me or not valid(me) then
			return false
		end
		line(if kind == "spikes" then "Units: Requesting spike strips ahead of the suspect." else "Units: Requesting a roadblock ahead of the suspect.")
		return request(me, kind)
	end

	local function request_raid_response(me: string)
		sync_raid_response()
		if raid_id == nil or raid_units_sent then return end
		local sent = 0
		for slot, key in RAID_RESPONSE do
			if free_sign(KINDS[key]) ~= nil and request(me, key, true, nil, slot) then sent += 1 end
		end
		raid_units_sent = sent > 0
		line(string.format("Dispatch: %d units responding together, Code 3.", sent))
		if sent > 0 then radio("backup", nil) end
	end

	local function cancel_all()
		raid_units_sent = false
		local n = 0
		for _, u in active do
			if going(u) then
				n += 1
				local d = u.data
				if u.kind == "transport" and d.step == "load" then
					book(d.prisoner, "a transport unit")
					d.step = "done"
				end
				if u.kind == "recovery" then recovery.cancel(u) end
				units.dismiss(u, "you sent them back")
			end
		end
		log(string.format("all units cancelled (%d)", n))
		line("Dispatch: all units cancelled.")
		radio("backup_off", nil)
	end

	-- The spike strip unit: its officer gets out by the car and kneels by the strip (spikes.luau
	-- walks them); it clears a little after the strip is pulled. Sent away (or gone) first: the strip is pulled with it.
	local function spikes_unit_poll(u: Units.Unit)
		local d = u.data
		if not going(u) then
			if spikes.busy() then
				spikes.clear("its unit left")
			end
			return
		end
		if u.phase == "there" and not d.arrived then
			d.arrived = true
			units.out(u)
			log(string.format("spikes: %s is parked by the strip; the officer gets out", u.name))
			local o = u.crew[1]
			if o ~= nil and valid(o) then
				spikes.officer(o, u.car)
			end
		end
		if spikes.busy() then
			d.clear_polls = 0
		else
			d.clear_polls = (d.clear_polls or 0) + 1
			if d.clear_polls >= SPIKES_CLEAR_POLLS then
				d.arrived = true -- (not "couldn't get to you" when it goes)
				units.dismiss(u, "the strip is pulled")
				line(u.name .. " is clear.")
			end
		end
	end

	-- A roadblock unit: its crew gets out behind the car once it's in place; it clears a little
	-- after the block is over (roadblock.luau), later when the runner was stopped there.
	local function roadblock_unit_poll(u: Units.Unit)
		local d = u.data
		if not going(u) then
			return
		end
		if u.phase == "there" and not d.arrived then
			d.arrived = true
			units.out(u)
			log(string.format("roadblock: %s is across the road; the crew gets out", u.name))
		end
		if roadblock.busy() then
			d.clear_polls = 0
		else
			d.clear_polls = (d.clear_polls or 0) + 1
			if d.clear_polls >= (if roadblock.state() == "gave_up" then ROADBLOCK_GAVE_UP_POLLS
				elseif roadblock.held() then ROADBLOCK_HOLD_POLLS else ROADBLOCK_CLEAR_POLLS) then
				d.arrived = true -- (not "couldn't get to you" when it goes)
				units.dismiss(u, "the roadblock is over")
				line(u.name .. " is clear.")
			end
		end
	end

	-- The K9 unit: on scene the handler gets out and the dog comes out of the boot (k9.luau);
	-- sent away (or gone), the dog gets in first.
	local function k9_unit_poll(u: Units.Unit, me: string)
		local d = u.data
		if not going(u) then
			if not k9.aboard() then
				if u.phase == "leaving" and valid(u.car) then
					k9.board("its unit is leaving")
				else
					k9.clear("its unit is gone")
				end
			end
			return
		end
		if u.phase == "there" and not d.arrived then
			d.arrived = true
			units.out(u)
			local h = u.crew[1]
			if h ~= nil and valid(h) and valid(u.car) then
				k9.arrive(u.name, u.car :: string, h)
				log(string.format("k9: %s is on scene; the dog is to come out", u.name))
			end
		end
		-- You've left them behind: they go (as a unit left at a scene would).
		if u.phase == "there" and d.arrived and valid(u.car) then
			local mx, my = position(me)
			local cx, cy = position(u.car :: string)
			if mx ~= nil and my ~= nil and cx ~= nil and cy ~= nil and dist(mx, my, cx, cy) > K9_LEFT_M then
				units.dismiss(u, "you left the scene")
				line(u.name .. " is clear.")
			end
		end
	end

	local function k9_unit(): Units.Unit?
		for _, u in active do
			if u.kind == "k9" and going(u) then
				return u
			end
		end
		return nil
	end

	-- The K9 unit's jobs while it's with you, on the first page (what fits the moment).
	local function add_k9_rows(rows: { ListMenu.Row }, me: string)
		local u = k9_unit()
		local state = k9.state()
		if u == nil or u.phase ~= "there" or state == nil then
			return
		end
		local name = k9.name() or "the dog"
		local ready = state == "ready" or state == "alert"
		if stop_car ~= nil and valid(stop_car) then
			local mx, my = position(me)
			local cx, cy = position(stop_car)
			if mx ~= nil and my ~= nil and cx ~= nil and cy ~= nil and dist(mx, my, cx, cy) <= 40 then
				table.insert(rows, { key = "k9_sniff", words = "K9: sniff the stopped car", off = state ~= "ready",
					why = "The dog is busy.", k9 = true, sub = name .. " walks round the car; a sit is an alert for drugs." })
			end
		end
		if subject ~= nil and (how == "flee" or how == "fight") and alive(subject) then
			table.insert(rows, { key = "k9_send", words = "K9: send the dog", off = not ready, why = "The dog is busy.", k9 = true,
				sub = name .. " runs them down and holds them for the cuffs." })
		end
		table.insert(rows, { key = "k9_search", words = "K9: search the area", off = state ~= "ready", why = "The dog is busy.", k9 = true,
			sub = name .. " sweeps the ground round you for anyone hiding." })
	end

	-- A K9 job: "k9_sniff" (the stopped car) or "k9_send" (after the one running or fighting).
	-- From the radio's rows, or police.backup_ask with that kind (AFK runs).
	local function k9_do(what: string)
		local ok, why = false, "The dog can't do that now."
		if what == "k9_sniff" then
			ok, why = false, "No stopped car to sniff."
			if stop_driver ~= nil and stop_car ~= nil then
				ok, why = k9.sniff(stop_driver, stop_car)
			end
		elseif what == "k9_send" then
			ok, why = false, "Nobody to send the dog after."
			if subject ~= nil and (how == "flee" or how == "fight") then
				ok, why = k9.send(subject)
			end
		elseif what == "k9_search" then
			local ok_me, me = call("PLAYER::PLAYER_PED_ID", "->h")
			ok, why = false, "The handler can't tell where you are."
			if ok_me and type(me) == "string" then
				ok, why = k9.search(me)
			end
		end
		if not ok then
			line(why or "The dog can't do that now.")
		end
		log(string.format("k9: %s asked: %s", what, if ok then "on" else tostring(why)))
	end

	-- The DUI checkpoint (checkpoint.luau, run by traffic.luau): set up from the More page, on foot
	-- by a road when no stop or chase is on; while one is up the first page and the strip have the
	-- row that takes it down (only_down: those pages).
	local checkpoint_on = false
	on_local("police.checkpoint_state", function(p: any)
		checkpoint_on = type(p) == "table" and p.on == true
	end)
	local function add_checkpoint_rows(rows: { ListMenu.Row }, me: string?, only_down: boolean)
		if checkpoint_on then
			table.insert(rows, { key = "checkpoint", words = "Take down the checkpoint", checkpoint = true,
				sub = "The cones go and the car at the line drives on." })
			return
		end
		if only_down then
			return
		end
		local inside = false
		if me ~= nil then
			local ok_in, yes = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, true, false)
			inside = ok_in and yes == true
		end
		local why = if inside then "Get out of the car first." elseif pursuit then "Not during a chase."
			elseif stop_driver ~= nil then "Finish this stop first." else nil
		table.insert(rows, { key = "checkpoint", words = "DUI checkpoint here", checkpoint = true, off = why ~= nil, why = why,
			sub = "Cones close your side of the road; each car stops at the line for you." })
	end

	local function add_crew_rows(rows: { ListMenu.Row })
		for _, unit in active do
			if unit.kind == "crew" and going(unit) then
				local state = unit.data.handoff
				if state == "ready" then
					table.insert(rows, { key = "crew_move", kind = "deploy", unit = unit, words = "Deploy passengers" })
					table.insert(rows, { key = "crew_move", kind = "board", unit = unit, words = "Reboard passengers" })
					table.insert(rows, { key = "unit", unit = unit, words = "Dismiss response crew" })
				elseif state == "waiting" then
					table.insert(rows, { key = "crew_handoff", unit = unit, words = "Driver getting out",
						off = true, why = "Wait for the driver to vacate their seat." })
				else
					table.insert(rows, { key = "crew_handoff", unit = unit, words = "Take the wheel: " .. unit.data.kind.what,
						off = unit.phase ~= "there", why = "Wait for the vehicle to park." })
				end
				return
			end
		end
		table.insert(rows, { key = "ask", kind = "riot_crew", words = KINDS.riot_crew.row })
		table.insert(rows, { key = "ask", kind = "suv_crew", words = KINDS.suv_crew.row })
	end

	local function add_specialist_rows(rows: { ListMenu.Row })
		table.insert(rows, { key = "mark_tow", words = "Mark nearby vehicle for tow" })
		for _, key in { "tow", "coroner" } do
			local k = KINDS[key]
			local full = free_sign(k) == nil
			table.insert(rows, { key = "ask", kind = key, words = if full then k.full else k.row,
				off = full, why = k.why_full })
		end
		add_crew_rows(rows)
		for _, key in { "traffic", "unmarked" } do
			if Settings["backup_" .. key .. "_unit"] ~= false then
				local k = KINDS[key]
				local full = free_sign(k) == nil
				table.insert(rows, { key = "ask", kind = key, words = if full then k.full else k.row,
					off = full, why = k.why_full })
			end
		end
		for _, key in { "supervisor", "k9", "suv", "response", "fire" } do
			local k = KINDS[key]
			local full = free_sign(k) == nil
			table.insert(rows, { key = "ask", kind = key, words = if full then k.full else k.row, off = full, why = k.why_full })
		end
	end

	-- What only fits the moment, on the first page (user 2026-12-14: three menus deep for
	-- some): in a car chase sending a unit ahead, in a raid the air unit and the major response.
	local function add_moment_rows(rows: { ListMenu.Row })
		if pursuit and Settings.backup_intercept ~= false then
			local name = units.intercept_name()
			table.insert(rows, { key = "intercept", words = if name then "Cancel intercept: " .. name else "Send a unit ahead" })
		end
		if raid_id ~= nil or pursuit or call_on ~= nil or next(runners) ~= nil then
			local air = KINDS.air
			local airborne = free_sign(air) == nil
			table.insert(rows, { key = "ask", kind = "air", words = if airborne then air.full else air.row, off = airborne, why = air.why_full })
		end
		if raid_id ~= nil then
			sync_raid_response()
			table.insert(rows, { key = "raid_response", words = if not raid_units_sent then "Request major response" else "Major response assigned",
				off = raid_units_sent, why = "Dispatch has assigned the major response." })
		end
	end

	local function scenarios_row(): ListMenu.Row
		local why = if Settings.calls_on == false then "Dispatch calls are disabled."
			elseif call_on ~= nil or offer_on ~= nil then "Clear or decline your current call first."
			elseif pursuit then "Finish the pursuit first." else nil
		return { key = "scenarios", words = "Request a scenario", off = why ~= nil, why = why }
	end

	local scenario_page, variant_page = 1, 1
	local scenario_kind = "bank_heist"
	local PAGE_ROWS = 9
	local function scenario_rows(which: string): { ListMenu.Row }
		local choices: { ListMenu.Row } = {}
		local number = scenario_page
		if which == "variants" then
			local kind = Calls.KINDS[scenario_kind]
			for key, variant in kind.variants do
				local name = key:gsub("_", " "):gsub("^%l", string.upper)
				if variant.name then name = variant.name -- what it is, in a few words
				elseif variant.title and variant.title ~= kind.title then name = variant.title .. " (" .. name .. ")" end
				table.insert(choices, { key = "request_scenario", kind = scenario_kind, variant = key, words = name })
			end
			table.sort(choices, function(a, b)
				if a.words == b.words then return a.variant < b.variant end
				return a.words < b.words
			end)
			number = variant_page
		else
			for _, key in Calls.ORDER do
				if Calls.ENABLED[key] then -- (the calls remake: only remade calls)
					table.insert(choices, { key = "scenario_variants", kind = key, words = Calls.KINDS[key].title })
				end
			end
			if ctx.bank_bolo_ready and ctx.bank_bolo_ready() then
				table.insert(choices, { key = "scenario_variants", kind = "bank_bolo", words = Calls.KINDS.bank_bolo.title })
			end
			table.sort(choices, function(a, b) return a.words < b.words end)
		end
		number = math.clamp(number, 1, math.max(1, math.ceil(#choices / PAGE_ROWS)))
		if which == "variants" then variant_page = number else scenario_page = number end
		local first = (number - 1) * PAGE_ROWS + 1
		local rows: { ListMenu.Row } = {}
		for i = first, math.min(first + PAGE_ROWS - 1, #choices) do table.insert(rows, choices[i]) end
		if number > 1 then table.insert(rows, { key = "scenario_page", delta = -1, words = "Previous page" }) end
		if first + PAGE_ROWS <= #choices then table.insert(rows, { key = "scenario_page", delta = 1, words = "Next page" }) end
		table.insert(rows, { key = "back", words = "Back" })
		return rows
	end

	local function controls_row(): ListMenu.Row
		return { key = "controls", words = "Controls: " .. Controls.label() }
	end

	-- The menu's pages. Each row: what it's called, and when greyed, why.
	local function main_rows(me: string, quiet: boolean?): ({ ListMenu.Row }, number)
		local rows: { ListMenu.Row } = {}
		local first = 1
		if #TK.waiting > 0 then -- first and highlighted while units cover someone for you
			table.insert(rows, { key = "takeover", words = "Units: take over the suspect" })
		end
		local on_call = 0
		for _, u in active do
			if going(u) then
				on_call += 1
			end
		end
		for _, key in { "patrol", "tactical" } do
			local k = KINDS[key]
			local full = free_sign(k) == nil
			table.insert(rows, { key = "ask", kind = key, words = if full then k.full else k.row, off = full, why = k.why_full })
		end
		-- In a car chase: the spike strip, highlighted while it can be sent.
		if pursuit and Settings.backup_spikes ~= false then
			local k = KINDS.spikes
			local out = free_sign(k) == nil or spikes.busy()
			table.insert(rows, { key = "ask", kind = "spikes", words = if out then k.full else k.row, off = out, why = k.why_full })
			if not out then
				first = #rows
			end
			local rb = KINDS.roadblock
			local rb_out = free_count(rb) < 2 or roadblock.busy()
			table.insert(rows, { key = "ask", kind = "roadblock", words = if rb_out then rb.full else rb.row, off = rb_out,
				why = if roadblock.busy() then "A roadblock is already up." else rb.why_full })
		end
		add_moment_rows(rows)
		add_k9_rows(rows, me)
		add_checkpoint_rows(rows, me, true)
		local prisoner, riding = prisoner_near(me)
		local t = KINDS.transport
		if prisoner ~= nil then
			local full = free_sign(t) == nil
			table.insert(rows, { key = "ask", kind = "transport", words = if full then t.full else t.row, off = full, why = t.why_full })
			if not full then
				first = #rows
			end
		elseif riding ~= nil then
			table.insert(rows, { key = "ask", kind = "transport", words = "Transport: prisoner in your car", off = true,
				why = "Get your prisoner out of your car first." })
		else
			table.insert(rows, { key = "ask", kind = "transport", words = "Transport: no prisoner near", off = true,
				why = "Nobody in cuffs near you (on foot, within 20 m)." })
		end
		local e = KINDS.ems
		if free_sign(e) == nil then
			table.insert(rows, { key = "ask", kind = "ems", words = e.full, off = true, why = e.why_full })
		elseif hurt_near(me) ~= nil then
			table.insert(rows, { key = "ask", kind = "ems", words = e.row })
			if first == 1 then
				first = #rows
			end
			-- Why the ambulance is offered (once per opening, not on a refresh): who, how hurt, how far.
			if not quiet then
				local who = hurt_near(me) :: string
				local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", who)
				local wx, wy = position(who)
				local mx, my = position(me)
				log(string.format("radio menu: ambulance offered for %s: health %.0f%%%s, %s m away", if who == me then "you" else "a person",
					health_share(who) * 100, if dead == true then ", dead" else "",
					if wx ~= nil and wy ~= nil and mx ~= nil and my ~= nil then string.format("%.0f", dist(wx, wy, mx, my)) else "?"))
			end
		else
			table.insert(rows, { key = "ask", kind = "ems", words = "Ambulance: nobody hurt near", off = true, why = "Nobody hurt near you." })
		end
		table.insert(rows, { key = "specialists", words = "Specialist units" })
		table.insert(rows, { key = "units", words = if on_call > 0 then "Units on call" else "Units on call: none",
			off = on_call == 0, why = "No units on call." })
		table.insert(rows, { key = "code", words = if code3 then "Response: Code 3" else "Response: Code 2" })
		table.insert(rows, { key = "code4", words = if call_on ~= nil then "Code 4: clear the call" else "Code 4: no call on",
			off = call_on == nil, why = "No call on." })
		table.insert(rows, { key = "more", words = "More" })
		if offer_on ~= nil then -- last, so the rows above keep their places; highlighted
			table.insert(rows, { key = "call_accept", words = "Accept call: " .. offer_on })
			first = #rows
			table.insert(rows, { key = "call_decline", words = "Decline call" })
		end
		return rows, first
	end

	local function unit_rows(quiet: boolean?): { ListMenu.Row }
		local rows: { ListMenu.Row } = {}
		local said: { string } = {}
		for _, u in active do
			if going(u) and #rows < 9 then
				local status = units.status(u)
				table.insert(rows, { key = "unit", unit = u, words = string.format("Dismiss %s: %s", u.name, status) })
				table.insert(said, if u.phase == "there" then u.name .. " on scene"
					else string.format("%s %s, about %d s", u.name, status, units.eta(u)))
			end
		end
		table.insert(rows, { key = "cancel", words = "Cancel all units" })
		table.insert(rows, { key = "back", words = "Back" })
		if #said > 0 and not quiet then
			line(table.concat(said, ". ") .. ".")
		end
		return rows
	end

	-- viDuty's own screens (settings.luau ui_style): the radio's first page is
	-- a strip of units with their pictures (left / right pick, up sends, down
	-- closes), the rest is on the "more" page. The game's look keeps the list.
	local function strip_on(): boolean
		return menu.in_place == true and Display.custom()
	end
	local ICON = Look.ICON
	local LABEL = { patrol = "Patrol", tactical = "Tactical", transport = "Transport", ems = "Ambulance", spikes = "Spikes",
		tow = "Tow", coroner = "Coroner", roadblock = "Roadblock" }
	local function strip_rows(me: string): ({ ListMenu.Row }, number)
		local rows: { ListMenu.Row } = {}
		local first = 0
		if #TK.waiting > 0 then
			table.insert(rows, { key = "takeover", words = "Units: take over the suspect", icon = ICON.patrol, glyph = "crew", label = "Take over",
				status = "Covering", head = "Hand them over", sub = "The officers covering them cuff them and take them." })
			first = 1
		end
		local resp = if code3 then "Code 3: lights and siren." else "Code 2: no lights, no siren."
		if offer_on ~= nil then
			table.insert(rows, { key = "call_accept", words = "Accept call: " .. offer_on, icon = ICON.call, glyph = "call", label = "Answer call",
				status = "Waiting", head = offer_on, sub = "Dispatch has a call for you. Send to take it." })
			first = 1
			table.insert(rows, { key = "call_decline", words = "Decline call", icon = ICON.pass, glyph = "call", label = "Pass it on", status = "",
				head = "Pass the call on", sub = "Another unit takes it." })
		end
		local function kind_row(key: string, off: boolean, why: string?, status: string, sub: string?)
			local k = KINDS[key]
			local free = free_count(k)
			local sign = free_sign(k)
			local full = sign == nil
			local row = { key = "ask", kind = key, words = if full then k.full else k.row, icon = ICON[key] or ICON.patrol, label = LABEL[key],
				status = if full then "On call" elseif off then status else string.format("%d free", free),
				off = full or off, busy = full, why = if full then k.why_full else why, head = k.what,
				sub = if full then k.why_full elseif off then (why or "") else (sub or string.format("%s is free. Sent at %s",
					k.signs[sign :: number], resp)) }
			table.insert(rows, row)
			return row
		end
		kind_row("patrol", false, nil, "")
		kind_row("tactical", false, nil, "")
		if pursuit and Settings.backup_spikes ~= false then
			local sp = kind_row("spikes", spikes.busy(), "A spike strip is already out.", "Strip out",
				"Sets a strip across the road ahead of the runner.")
			kind_row("roadblock", roadblock.busy() or free_count(KINDS.roadblock) < 2, "A roadblock is already up.", "Block up",
				"Two units park across the road ahead of the runner.")
			if not sp.off and first == 0 then
				first = #rows
			end
		end
		local moment: { ListMenu.Row } = {}
		add_moment_rows(moment)
		for _, row in moment do
			row.glyph, row.label = "ring", if row.key == "intercept" then "Ahead" elseif row.kind == "air" then "Air unit" else "Major"
			row.icon = if row.key == "intercept" then ICON.ahead elseif row.kind == "air" then ICON.air else ICON.major
			row.status = if row.off then "Sent" else ""
			row.head = row.words
			row.sub = if row.key == "intercept" then "A unit takes the next road ahead of the runner."
				elseif row.kind == "air" then "A helicopter over the raid." else "Dispatch sends the raid's major response."
			table.insert(rows, row)
		end
		local dog_rows: { ListMenu.Row } = {}
		add_k9_rows(dog_rows, me)
		add_checkpoint_rows(dog_rows, me, true)
		for _, row in dog_rows do
			row.glyph, row.label, row.icon = "ring", if row.checkpoint then "Checkpoint" else "K9", ICON.patrol
			row.status = if row.off then "Busy" else ""
			row.head = row.words
			table.insert(rows, row)
			if not row.off and first == 0 then
				first = #rows
			end
		end
		local prisoner, riding = prisoner_near(me)
		local t = kind_row("transport", prisoner == nil, if riding ~= nil then "Get your prisoner out of your car first."
			else "Nobody in cuffs near you (on foot, within 20 m).", if riding ~= nil then "In your car" else "No prisoner")
		if prisoner ~= nil and not t.off and first == 0 then
			first = #rows
		end
		local hurt = hurt_near(me) ~= nil
		local e = kind_row("ems", not hurt, "Nobody hurt near you.", "Nobody hurt")
		if hurt and not e.off and first == 0 then
			first = #rows
		end
		-- The coroner for a body the medics pronounced dead near you, the tow carrier for an
		-- empty car beside you: on the strip only then (the specialists page always has them).
		local function service_tile(key: string, tile: string, status: string, sub: string)
			local k = KINDS[key]
			local full = free_sign(k) == nil
			table.insert(rows, { key = tile, kind = key, words = if full then k.full else k.row, icon = ICON[key], label = LABEL[key],
				status = if full then "On call" else status, off = full, busy = full, why = k.why_full, head = k.what,
				sub = if full then k.why_full else sub })
		end
		if next(pronounced) ~= nil and recovery.body_near(me) then
			service_tile("coroner", "ask", "Body here", "Takes the body the medics pronounced dead. Sent at Code 2.")
		end
		if recovery.towable_near(me) then
			service_tile("tow", "tow_here", "Car here", "Tows the empty car beside you. Sent at Code 2.")
		end
		table.insert(rows, { key = "specialists", words = "Specialist units", icon = ICON.specialists, glyph = "crew", label = "Specialists", status = "",
			head = "Specialist units", sub = "Riot and SUV crews, traffic, unmarked, the fire service." })
		table.insert(rows, { key = "code4", words = if call_on ~= nil then "Code 4: clear the call" else "Code 4: no call on",
			icon = ICON.code4, label = "Code 4", status = if call_on ~= nil then "Clear the call" else "No call",
			off = call_on == nil, why = "No call on.", head = "Code 4",
			sub = if call_on ~= nil then "Tell Dispatch the call is dealt with." else "No call on." })
		local on_call = 0
		for _, u in active do
			if going(u) then
				on_call += 1
			end
		end
		table.insert(rows, { key = "more", words = "More", icon = ICON.more, glyph = "more", label = "More",
			status = if on_call > 0 then string.format("%d on call", on_call) else "Response, units",
			head = "More", sub = "Response code, units on call, the police computer, scenarios, going off duty." })
		return rows, math.max(first, 1)
	end
	local MORE_CODE, MORE_UNITS = 1, 2
	local parking_target, parking_model
	local violations = {
		{ name = "No parking zone", amount = 75 },
		{ name = "Blocking a driveway", amount = 100 },
		{ name = "Blocking the sidewalk", amount = 125 },
		{ name = "Blocking a travel lane", amount = 150 },
		{ name = "Blocking a fire hydrant", amount = 150 },
	}

	local function parking_rows()
		local rows = {}
		for i, violation in violations do
			table.insert(rows, { key = "parking_write", delta = i, words = string.format("%s · $%d", violation.name, violation.amount) })
		end
		table.insert(rows, { key = "back", words = "Cancel" })
		return rows
	end

	local function write_parking(me, choice)
		local car = parking_target
		parking_target = nil
		local violation = violations[choice]
		if car == nil or violation == nil or not on_duty or not Parking.target(call, valid, position, me, car) then
			line("The selected car is no longer an eligible unattended vehicle.")
			return
		end
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
		if not ok or type(model) ~= "string" or model ~= parking_model then
			line("The selected car is gone.")
			return
		end
		local plate = Util.plate_for(car)
		events.emit("police.parking_citation", {
			car = to_hex(car), model = model, plate = plate, offence = violation.name, amount = violation.amount,
		})
	end

	on_local("police.parking_result", function(result)
		if type(result) == "table" and type(result.text) == "string" then line(result.text) end
	end)

	local function more_rows(): { ListMenu.Row }
		local on_call = 0
		for _, u in active do
			if going(u) then
				on_call += 1
			end
		end
		local rows: { ListMenu.Row } = {}
		if strip_on() then -- the strip has no response or units rows
			table.insert(rows, { key = "code", words = if code3 then "Response: Code 3" else "Response: Code 2" })
			table.insert(rows, { key = "units", words = if on_call > 0 then "Units on call" else "Units on call: none", off = on_call == 0,
				why = "No units on call." })
		end
		table.insert(rows, { key = "computer", words = "Police computer" })
		table.insert(rows, { key = "availability", words = if available_for_calls then "Status: Available" else "Status: Busy" })
		if partner then table.insert(rows, { key = "partner", words = "Partner" }) end
		table.insert(rows, { key = "dispatch_request", words = "Request a call" })
		table.insert(rows, scenarios_row())
		table.insert(rows, { key = "transmissions", words = "Radio transcript" })
		table.insert(rows, { key = "verify_last_document", words = "Verify last ID" })
		table.insert(rows, { key = "parking", words = "Write parking citation" })
		add_checkpoint_rows(rows, ctx.player_ped(), false)
		table.insert(rows, { key = "equipment_page", kind = "equipment", words = Equipment.labels.equipment })
		table.insert(rows, controls_row())
		-- pin: in the game's list (12 rows) a long page splits, and this row stays on every page.
		table.insert(rows, { key = "off_duty", words = "Go off duty", pin = true })
		table.insert(rows, { key = "back", words = "Back" })
		return rows
	end

	local function transmission_rows(): { ListMenu.Row }
		local rows: { ListMenu.Row } = {}
		for _, message in transmissions do
			table.insert(rows, { key = "read_transmission", kind = tostring(message.id), words = message.text, text = message.text })
		end
		if #rows == 0 then
			table.insert(rows, { key = "empty_transcript", words = "No transmissions this shift", off = true })
		end
		table.insert(rows, { key = "back", words = "Back" })
		return rows
	end

	local function specialist_rows(): { ListMenu.Row }
		local rows: { ListMenu.Row } = {}
		add_specialist_rows(rows)
		table.insert(rows, { key = "back", words = "Back" })
		return rows
	end
	local menu_windows: { [string]: number } = {}

	local function visible_rows(which: string, rows: { ListMenu.Row }): { ListMenu.Row }
		if menu.in_place or #rows <= 12 then return rows end
		-- The last Back, and rows marked pin (Go off duty), go on every page after the
		-- page turns; each pinned row takes one place from the page (12 rows at most).
		local body: { ListMenu.Row }, pinned: { ListMenu.Row }, size = {}, {}, PAGE_ROWS
		for i, row in rows do
			if row.pin then
				table.insert(pinned, row)
				size -= 1
			elseif i == #rows and row.key == "back" then
				table.insert(pinned, row)
			else
				table.insert(body, row)
			end
		end
		size = math.max(1, size)
		local last = #body
		local window = math.clamp(menu_windows[which] or 1, 1, math.max(1, math.ceil(last / size)))
		menu_windows[which] = window
		local first = (window - 1) * size + 1
		local result: { ListMenu.Row } = {}
		for i = first, math.min(first + size - 1, last) do table.insert(result, body[i]) end
		if window > 1 then table.insert(result, { key = "menu_window", delta = -1, words = "Previous page" }) end
		if first + size <= last then table.insert(result, { key = "menu_window", delta = 1, words = "Next page" }) end
		for _, row in pinned do table.insert(result, row) end
		return result
	end

	local function main_slot(me: string, key: string): number
		local rows = if strip_on() then strip_rows(me) else main_rows(me, true)
		for i, row in rows do
			if row.key == key then return i end
		end
		return 1
	end
	local function more_slot(me: string): number
		return main_slot(me, "more")
	end

	-- The panel's heading: the page, and the response (Code 3 in pink) or how many units.
	local function set_title(which: string, units_on_call: number)
		if menu.in_place then
			if which == "units" then
				menu.title("Units on call", tostring(units_on_call), false, "Back")
			elseif which == "more" then
				menu.title("Dispatch", if code3 then "Code 3" else "Code 2", code3, "Back")
			elseif which == "partner" then
				menu.title("Partner", partner.status(), false, "Back")
			elseif which == "scenarios" or which == "variants" then
				menu.title(if which == "scenarios" then "Scenarios" else Calls.KINDS[scenario_kind].title, "", false, "Back")
			elseif Equipment.labels[which] ~= nil then
				menu.title(Equipment.labels[which], "", false, "Back")
			elseif which == "transmissions" then
				menu.title("Radio transcript", tostring(#transmissions), false, "Back")
			elseif which == "parking" then
				menu.title("Parking citation", if parking_target then Util.plate_for(parking_target) else "", false, "Cancel")
			elseif which == "specialists" then
				menu.title("Specialist units", "", false, "Back")
			else
				menu.title("Dispatch", if code3 then "Code 3" else "Code 2", code3, "Close")
			end
			menu.layout(if which == "main" and strip_on() then "strip" else "list")
		end
	end

	local function open_menu(me: string, which: string, row: number?)
		local rows, first
		if which == "units" then
			rows, first = unit_rows(), row or 1
			if #rows == 2 then
				which = if strip_on() then "more" else "main" -- nobody left on call
				row = if strip_on() then MORE_UNITS else row
			end
		end
		if which == "more" then
			rows, first = more_rows(), row or 1
		elseif which == "partner" then
			rows = partner.rows(me)
			first = row or (if rows[1].off then 2 else 1)
		elseif which == "scenarios" or which == "variants" then
			rows, first = scenario_rows(which), row or 1
		elseif Equipment.labels[which] ~= nil then
			rows, first = Equipment.rows(which, if agencies_ok then Agencies.LIST else {}), row or 1
		elseif which == "transmissions" then
			rows, first = transmission_rows(), row or 1
		elseif which == "parking" then
			rows, first = parking_rows(), row or 1
		elseif which == "specialists" then
			rows, first = specialist_rows(), row or 1
		elseif which == "main" and strip_on() then
			local best
			rows, best = strip_rows(me)
			first = row or best
		elseif which == "main" then
			local best
			rows, best = main_rows(me)
			first = row or best
		end
		page = which
		set_title(which, #rows - 2)
		local visible = visible_rows(which, rows)
		if not menu.open(visible, math.clamp(first, 1, #visible)) then
			if menu == panel then
				menu = list
				log("the radio panel can't be drawn (no UI kit): the radio uses the game's list from now on")
				want_page, want_row, want_wait, want_age = which, row, 0, 0
			else
				line("The radio menu can't be shown just now.")
			end
		end
	end

	-- The panel while it's up: its page built again (a prisoner near, the units, a call's offer).
	local function refresh_page(me: string)
		if page == "units" then
			local rows = unit_rows(true)
			if #rows == 2 then
				open_menu(me, if strip_on() then "more" else "main", if strip_on() then MORE_UNITS else nil) -- nobody left on call
				return
			end
			set_title("units", #rows - 2)
			menu.set_rows(rows)
		elseif page == "more" then
			set_title("more", 0)
			menu.set_rows(more_rows())
		elseif page == "partner" then
			set_title(page, 0)
			menu.set_rows(partner.rows(me))
		elseif page == "scenarios" or page == "variants" then
			menu.set_rows(scenario_rows(page))
		elseif Equipment.labels[page] ~= nil then
			return -- the station catalog stays the same while browsing
		elseif page == "transmissions" then
			set_title(page, 0)
			menu.set_rows(transmission_rows())
		elseif page == "parking" then
			return
		elseif page == "specialists" then
			menu.set_rows(specialist_rows())
		elseif strip_on() then
			local rows = strip_rows(me)
			set_title("main", 0)
			menu.set_rows(rows)
		else
			local rows = main_rows(me, true)
			set_title("main", 0)
			menu.set_rows(rows)
		end
	end

	local function change_page(me: string, which: string, why: string, row: number?)
		if menu.in_place then
			open_menu(me, which, row)
		else
			menu.close(why)
			want_page, want_row, want_wait, want_age = which, row, LIST_GAP, 0
		end
	end

	local function has_parent(which: string): boolean
		return which == "partner" or which == "scenarios" or which == "variants" or which == "parking"
			or which == "specialists" or which == "transmissions" or Equipment.labels[which] ~= nil
	end

	local function scenario_back(me: string)
		if page == "partner" then
			for i, row in more_rows() do
				if row.key == "partner" then
					change_page(me, "more", "Back", i)
					return
				end
			end
		end
		if page == "specialists" then
			change_page(me, "main", "Back", main_slot(me, "specialists"))
			return
		end
		local parent = if page == "variants" then "scenarios"
			elseif page == "special_vehicles" then "vehicle_chooser"
			elseif Equipment.labels[page] ~= nil and page ~= "equipment" then "equipment" else "more"
		change_page(me, parent, "Back")
	end

	local function pick(me: string, row: ListMenu.Row)
		log(string.format("radio menu: %s chosen%s", row.words, if row.off then " (greyed)" else ""))
		if row.off then
			line(if type(row.why) == "string" then row.why else "Not available just now.")
			return -- the list stays up
		end
		if row.key == "menu_window" then
			menu_windows[page] = (menu_windows[page] or 1) + row.delta
			change_page(me, page, row.words)
			return
		elseif row.key == "partner" then
			change_page(me, "partner", row.words)
			return
		elseif row.key == "partner_order" then
			menu.close(row.words)
			partner.order(me, row.kind)
			return
		elseif row.key == "parking" then
			parking_target = Parking.target(call, valid, position, me)
			local ok, model
			if parking_target then ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", parking_target) end
			if ok and type(model) == "string" then
				parking_model = model
				change_page(me, "parking", row.words)
			else
				line("Stand beside an empty, stationary civilian vehicle outdoors.")
			end
			return
		elseif row.key == "parking_write" then
			menu.close(row.words)
			write_parking(me, row.delta)
			return
		elseif row.key == "equipment_page" then
			menu_windows[row.kind] = 1
			change_page(me, row.kind, row.words)
			return
		elseif row.key == "equipment_pick" then
			menu.close(row.words)
			vise.events.emit("police.equipment_pick", { kind = row.kind, agency = row.agency, index = row.index, id = row.id })
			return
		elseif row.key == "transmissions" then
			menu_windows.transmissions = 1
			change_page(me, "transmissions", row.words)
			return
		elseif row.key == "read_transmission" then
			menu.close("Read transmission")
			vise.events.emit("police.line", { text = row.text, replay = true })
			return
		elseif row.key == "availability" then
			vise.events.emit("police.dispatch_availability_set", { available = not available_for_calls })
			change_page(me, "more", row.words)
			return
		elseif row.key == "verify_last_document" then
			menu.close(row.words)
			vise.events.emit("police.verify_last_document", {})
			return
		elseif row.key == "dispatch_request" then
			menu.close(row.words)
			vise.events.emit("police.dispatch_request", {})
			return
		elseif row.key == "controls" then
			line("Controls: " .. Controls.cycle())
			change_page(me, page, "Controls")
			return
		elseif row.key == "scenarios" then
			scenario_page = 1
			change_page(me, "scenarios", row.words)
			return
		elseif row.key == "more" then
			menu_windows.more = 1
			change_page(me, "more", row.words)
			return
		elseif row.key == "specialists" then
			menu_windows.specialists = 1
			change_page(me, "specialists", row.words)
			return
		elseif row.key == "scenario_variants" then
			local only, n = nil, 0
			local kind = Calls.KINDS[row.kind]
			for key in (if kind ~= nil then kind.variants else {}) :: any do
				only, n = key, n + 1
			end
			if n == 1 then -- one kind of call: no page to pick it from
				menu.close(row.words)
				vise.events.emit("police.request_scenario", { kind = row.kind, variant = only })
				return
			end
			scenario_kind, variant_page = row.kind, 1
			change_page(me, "variants", row.words)
			return
		elseif row.key == "scenario_page" then
			if page == "variants" then variant_page += row.delta else scenario_page += row.delta end
			change_page(me, page, row.words)
			return
		elseif row.key == "back" and has_parent(page) then
			scenario_back(me)
			return
		end
		if menu.in_place then
			-- the panel: a page changes where it is
			if row.key == "code" then
				code3 = not code3
				line(if code3 then "Response: Code 3, lights and siren." else "Response: Code 2, no lights, no siren.")
				if page == "more" then
					open_menu(me, "more", MORE_CODE)
				else
					open_menu(me, "main", main_slot(me, "code"))
				end
				return
			elseif row.key == "units" then
				open_menu(me, "units", 1)
				return
			elseif row.key == "back" then
				if page == "more" then
					open_menu(me, "main", more_slot(me))
				elseif strip_on() then
					open_menu(me, "more", MORE_UNITS)
				else
					open_menu(me, "main", main_slot(me, "units"))
				end
				return
			end
		end
		menu.close(row.words)
		if row.key == "ask" then
			request(me, row.kind)
		elseif row.key == "k9_sniff" or row.key == "k9_send" or row.key == "k9_search" then
			k9_do(row.key)
		elseif row.key == "checkpoint" then
			vise.events.emit("police.checkpoint", { on = not checkpoint_on })
		elseif row.key == "mark_tow" then
			line(if recovery.mark(me) then "Vehicle marked. Request a tow carrier from Specialist units."
				else "Stand beside an empty, stationary civilian vehicle outdoors.")
		elseif row.key == "tow_here" then -- the strip's Tow tile: mark the car beside you and send for it
			if recovery.mark(me) then
				request(me, "tow")
			else
				line("Stand beside an empty, stationary civilian vehicle outdoors.")
			end
		elseif row.key == "raid_response" then
			request_raid_response(me)
		elseif row.key == "intercept" then
			local name = units.intercept_name()
			if name ~= nil then
				units.cancel_intercept()
				line(name .. ", return to the pursuit.")
			elseif pursuit and Settings.backup_intercept ~= false then
				local sent = units.order_intercept()
				line(if sent ~= nil then sent .. ", take the next road ahead of the suspect."
					else "Dispatch: no moving unit can get ahead right now.")
			end
		elseif row.key == "code" then
			code3 = not code3
			line(if code3 then "Response: Code 3, lights and siren." else "Response: Code 2, no lights, no siren.")
			want_page, want_row, want_wait, want_age = page, if page == "more" then MORE_CODE else main_slot(me, "code"), LIST_GAP, 0
		elseif row.key == "units" then
			want_page, want_row, want_wait, want_age = "units", 1, LIST_GAP, 0
		elseif row.key == "crew_move" then
			local board = row.kind == "board"
			local count, reason = units.move_passengers(row.unit, board)
			line(reason or (if count == 0 then "No available passengers for that order."
				else string.format("%d passenger%s ordered to %s.", count, if count == 1 then "" else "s", if board then "reboard" else "deploy")))
		elseif row.key == "crew_handoff" then
			local _, reason = units.hand_over(row.unit)
			line(reason or "The driver is getting out. The crew will stay aboard.")
		elseif row.key == "unit" then
			send_back(row.unit)
		elseif row.key == "cancel" then
			cancel_all()
		elseif row.key == "call_accept" then
			vise.events.emit("police.call_answer", { accept = true })
		elseif row.key == "call_decline" then
			vise.events.emit("police.call_answer", { accept = false })
		elseif row.key == "request_scenario" then
			vise.events.emit("police.request_scenario", { kind = row.kind, variant = row.variant })
		elseif row.key == "code4" then
			vise.events.emit("police.code4_ask", {})
		elseif row.key == "takeover" then
			TK.hand_over("the radio")
		elseif row.key == "computer" then
			vise.events.emit("police.computer", { open = true, by = "radio" })
		elseif row.key == "off_duty" then
			vise.events.emit("police.duty_set", { on = false })
		elseif row.key == "back" then
			want_page, want_row, want_wait, want_age = "main", if page == "more" then more_slot(me) else main_slot(me, "units"), LIST_GAP, 0
		end
	end

	-- The radio button: the menu, or away with it.
	local function use_radio(by: string)
		log("radio pressed (" .. by .. ")")
		if menu.is_open() then
			menu.close("the radio again")
			want_page = nil
		elseif other_list and by == RADIO_KEY then
			-- The key (F5): the talk list goes (police.talk_away; it says closed at once)
			-- and the radio opens next. A list that stays (they're mid-sentence): a line.
			vise.events.emit("police.talk_away", { why = "the radio" })
			want_page, want_row, want_wait, want_age = "main", nil, LIST_GAP, 0
			want_from_list = true
		elseif other_list then
			line("Close the list first, then the radio.")
		elseif computer_open then
			line("Close the computer first, then the radio.")
		else
			want_page, want_row, want_wait, want_age = "main", nil, 0, 0
		end
	end

	-- VISE's clock (ms); counted ticks where there's none.
	local function ms_now(): number
		local ok, st = pcall(function() return vise.stats() end)
		if ok and type(st) == "table" and type(st.uptime_ms) == "number" then
			return st.uptime_ms
		end
		return ticks * 33
	end

	-- D-pad down held now, and how it reads.
	local function pad_down(): string?
		if vise.input ~= nil then
			local ok_p, pad = pcall(vise.input.pad_is_down, RADIO_PAD)
			if ok_p and pad == true then
				return "pad " .. RADIO_PAD
			end
		end
		for _, h in PAD_READS do
			local ok, down = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, h)
			if ok and down == true then
				if not pad_seen[h] then
					pad_seen[h] = true
					log(string.format("radio button: the game's action 0x%08X reads down", h))
				end
				return "D-pad down"
			end
		end
		return nil
	end

	-- A tap of D-pad down: what fits now. A traffic stop under way first, then an offered
	-- call (a reminder: D-pad right takes it), then the car ahead your lights picked.
	local function tap()
		if other_list or computer_open or menu.is_open() or want_page ~= nil then
			return
		end
		local wants = traffic_wants
		if wants ~= nil and wants ~= "pull_over" then
			log("D-pad down tap: the traffic stop (" .. wants .. ")")
			vise.events.emit("police.traffic_press", { by = "D-pad down" })
		elseif TK.hand_over("D-pad down") then
			-- (the units take over the people they cover for you)
		elseif offer_on ~= nil then
			local t = ms_now()
			if t - tap_line_at >= TAP_LINE_MS then
				tap_line_at = t
				line("D-pad right takes the call.")
			end
		elseif wants ~= nil then
			log("D-pad down tap: pull over")
			vise.events.emit("police.traffic_press", { by = "D-pad down" })
		else
			local t = ms_now()
			if t - tap_line_at >= TAP_LINE_MS then
				tap_line_at = t
				line("Tap D-pad down with your lights on to pull over the car ahead. Double-tap it for the Dispatch panel.")
			end
		end
	end

	-- D-pad right, every tick while a call is offered: a press takes it.
	local function answer_down(): boolean
		if vise.input ~= nil then
			local ok_p, pad = pcall(vise.input.pad_is_down, ANSWER_PAD)
			if ok_p and pad == true then
				return true
			end
		end
		for _, h in ANSWER_READS do
			local ok, down = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, h)
			if ok and down == true then
				return true
			end
		end
		return false
	end
	local function read_answer()
		if offer_on == nil then
			answer_was, answer_swallow = false, true
			return
		end
		local d = answer_down()
		if other_list or computer_open or menu.is_open() or want_page ~= nil or traffic_wants ~= nil then
			-- their D-pad right (the talk list's "Say", a stop's lead): not the call's
			answer_swallow = answer_swallow or d
			answer_was = d
			return
		end
		for _, h in ANSWER_BLOCK do
			call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", PLAYER_CONTROL, h, false)
		end
		if answer_swallow then
			if not d then
				answer_swallow = false
			end
		elseif d and not answer_was then
			log("D-pad right: accepts the call")
			vise.events.emit("police.call_answer", { accept = true })
			answer_swallow = true
		end
		answer_was = d
	end

	-- The button, every tick: one tap does what fits, two taps open the panel, a hold is
	-- the game's (the key: pressed once).
	local function read_button(_me: string)
		if vise.input ~= nil then
			local ok_k, key = pcall(vise.input.just_pressed, RADIO_KEY)
			if ok_k and key == true then
				use_radio(RADIO_KEY)
				return
			end
		end
		local down_by = pad_down()
		-- The panel switches the game's D-pad-down actions off while it's up (in a car
		-- they're all a read has): its own read says the button is still held.
		if down_by == nil and menu.in_place and menu.is_open() and menu.held("down") then
			down_by = "radio panel"
		end
		if other_list or computer_open or menu.is_open() or want_page ~= nil then
			-- The computer's own d-pad, or d-pad down moving a list (the talk list too:
			-- arrow keys read as d-pad down, and two of them called the radio): not a tap.
			taps.reset()
			swallow = swallow or down_by ~= nil
			return
		end
		if swallow then
			if down_by == nil then
				swallow = false
			end
			return
		end
		if down_by ~= nil then
			last_by = down_by
		end
		local got = taps.feed(down_by ~= nil, ms_now())
		if got == "tap" then
			tap()
		elseif got == "double" then
			use_radio(last_by .. ", two taps")
		end
	end

	-- The menu, every tick: a page waiting to open, and what was pressed.
	local function menu_tick(me: string)
		if menu.in_place and menu.is_open() then
			if other_list or computer_open then
				menu.close(if computer_open then "the computer opened" else "a list opened")
			elseif ticks % REFRESH_TICKS == 0 then
				refresh_page(me)
			end
		end
		if want_page ~= nil then
			want_age += 1
			if want_wait > 0 then
				want_wait -= 1
			elseif other_list or computer_open then
				want_page = nil
				if want_from_list and other_list then
					line("Close the list first, then the radio.")
				end
				want_from_list = false
			elseif menu.in_place then
				want_from_list = false
				-- the panel takes no A, so a hint box isn't in its way
				local which, row = want_page, want_row
				want_page, want_row = nil, nil
				open_menu(me, which, row)
			else
				-- Not over a hint box: its A would also choose a row (as the talk list).
				hint_up = false
				vise.events.emit("police.hint_ask", {})
				if not hint_up then
					local which, row = want_page, want_row
					want_page, want_row = nil, nil
					open_menu(me, which, row)
				elseif want_age > HINT_WAIT then
					want_page = nil
					line("Close the message first, then the radio.")
				end
			end
		end
		local what, row = menu.tick()
		if what == "pick" and row ~= nil then
			pick(me, row)
		elseif what == "cancel" then
			if has_parent(page) then
				scenario_back(me)
			elseif page == "more" and not menu.in_place then
				change_page(me, "main", "Back", more_slot(me))
			elseif menu.in_place then
				if page == "units" then
					if strip_on() then
						open_menu(me, "more", MORE_UNITS)
					else
						open_menu(me, "main", main_slot(me, "units"))
					end
				elseif page == "more" then
					open_menu(me, "main", more_slot(me))
				else
					menu.close(if strip_on() then "D-pad down" else "D-pad left")
					swallow = true -- the strip closes with D-pad down: let go before it counts again
				end
			else
				menu.close("B")
				if page == "units" then
					want_page, want_row, want_wait, want_age = "main", main_slot(me, "units"), LIST_GAP, 0
				end
			end
		end
	end

	local function put_away(o: string)
		units.holster(o)
	end

	-- An officer about to fight: once each time their unit arrives.
	local function fight_ready(o: string, t: any)
		if t.ready then
			return
		end
		t.ready = true
		for _, a in OFFICER_FIGHT do
			call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, a, true)
		end
		call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, ALWAYS_FLEE, false)
		call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", o, NEVER_FLEE, true)
		call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, USE_COVER, true)
		if Settings.backup_combat_tune ~= false then
			if not threat.tuned then
				threat.tuned = true
				log("backup: officers' combat ability and accuracy are set from here on (PED::SET_PED_COMBAT_ABILITY, PED::SET_PED_ACCURACY)")
			end
			call("PED::SET_PED_COMBAT_ABILITY", "h,i32->", o, 2)
			call("PED::SET_PED_ACCURACY", "h,i32->", o, OFFICER_ACCURACY)
		end
	end

	-- Where `who` is from you, in words: "your left, 30 m".
	local function from_you(me: string, who: string): string?
		local mx, my = position(me)
		local wx, wy = position(who)
		if mx == nil or my == nil or wx == nil or wy == nil then
			return nil
		end
		local _, hd = call("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
		local bearing = math.deg(math.atan2(-(wx - mx), wy - my))
		local rel = ((bearing - (if type(hd) == "number" then hd else 0)) + 540) % 360 - 180
		local side = if math.abs(rel) <= 45 then "ahead of you"
			elseif math.abs(rel) >= 135 then "behind you"
			elseif rel > 0 then "your left" else "your right"
		return string.format("%s, %d m", side, math.floor(dist(mx, my, wx, wy) + 0.5))
	end

	-- An officer sent at a shooter: the first covers, the rest flank. True when this one is
	-- flanking (its fight starts once there).
	local function gunfight_role(u: Units.Unit, i: number, o: string, who: string, t: any, me: string): boolean
		local by = threat.by[who]
		by.fighters = by.fighters or {}
		if by.fighters[o] == nil then
			by.n = (by.n or 0) + 1
			by.fighters[o] = by.n
		end
		local n = by.fighters[o]
		if polls - threat.called >= CALLOUT_GAP then
			local where = from_you(me, who)
			if where ~= nil then
				threat.called = polls
				line(string.format("%s: Shots fired! Shooter %s.", u.name, where))
			end
		end
		if n == 1 then
			call("PED::SET_PED_COMBAT_MOVEMENT", "h,i32->", o, MOVE_DEFENSIVE)
			log(string.format("backup %s officer %d: covering (from cover, defensive)", u.name, i))
			return false
		end
		local mx, my = position(me)
		local wx, wy, wz = position(who)
		if mx == nil or my == nil or wx == nil or wy == nil or wz == nil then
			return false
		end
		local len = math.max(dist(mx, my, wx, wy), 0.1)
		local dx, dy = (wx - mx) / len, (wy - my) / len
		local side = if n % 2 == 0 then 1 else -1
		local fx = wx - dx * FLANK_SHORT_M - dy * side * FLANK_M
		local fy = wy - dy * FLANK_SHORT_M + dx * side * FLANK_M
		call("TASK::TASK_GO_TO_COORD_WHILE_AIMING_AT_ENTITY", "h,v3,h,f32,f32,i32,i32,u32,h->", o, fx, fy, wz, who,
			TASE_RUN_V, 1.5, FLANK_SHOOT, 0, FULL_AUTO, EMPTY_HANDLE)
		-- Time to get there: at least FLANK_POLLS, else running at ~4 m/s with some to spare
		-- (live 2026-12-16 an officer 50 m off ran out of 8 s).
		local ox, oy = position(o)
		local run_polls = if ox ~= nil and oy ~= nil then math.ceil(dist(ox, oy, fx, fy) / 2) + 6 else 0
		t.flank = { x = fx, y = fy, until_poll = u.polls + math.max(FLANK_POLLS, run_polls) }
		local words = if side > 0 then "left" else "right"
		line(string.format("%s: Flanking %s.", u.name, words))
		log(string.format("backup %s officer %d: flanking %s of the shooter (%.0f, %.0f)", u.name, i, words, fx, fy))
		return true
	end

	-- Backup on scene: each officer's job this poll. `lead`: the first unit
	-- on scene (its officers take the person; later units hold back).
	local function officer_tasks(u: Units.Unit, me: string, lead: boolean)
		local tasks = u.data.tasks
		local s, assigned_how = subject, how
		if #raid_targets > 0 then
			local preferred = ((u.data.raid_target_index or 1) - 1) % #raid_targets + 1
			for i = 0, #raid_targets - 1 do
				local candidate = raid_targets[(preferred + i - 1) % #raid_targets + 1]
				if alive(candidate) and not cuffed[candidate] then
					s, assigned_how = candidate, "fight"
					break
				end
			end
		end
		local target_ok = s ~= nil and alive(s)
		local mode = "post"
		local s_car: string? = nil
		local s_gun = false
		local by_car = u.data.at_runner == true -- it stopped by the car a chase ended at
		if target_ok then
			local ok_a, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", s, GUN)
			s_gun = ok_a and armed == true
			local ok_v, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", s, false, true, false)
			if ok_v and riding == true then
				local ok_c, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", s, false)
				if ok_c and valid(car) then
					s_car = car
				end
			end
			if assigned_how == "flee" then
				-- On foot: run them down. Still in the car: guns on it for a unit that's by it;
				-- any other unit is on its way back into the chase.
				mode = if s_car == nil then "chase" elseif by_car then "aim" else "post"
			elseif assigned_how == "fight" then
				mode = "fight"
			elseif assigned_how == "cuffed" or assigned_how == "caught" then
				mode = "guard"
			elseif s_gun or u.data.tactical or high_risk or by_car then
				mode = "aim"
			else
				mode = "cover"
			end
		end
		-- Your gun is out: with nobody to deal with, the officers by you draw theirs too.
		local _, you_armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", me, GUN)
		local brain = TK.on and not u.data.at_runner -- (the officers' brain picks the jobs)
		local counts = if #threat.list > 0 then threat_counts() else {}
		-- Officers (of every unit) already running down each runner.
		local run_counts: { [string]: number } = {}
		if next(runners) ~= nil then
			for _, x in active do
				if x ~= u and type(x.data.tasks) == "table" then
					for _, xt in x.data.tasks do
						if xt.job == "chase" and xt.who ~= nil and runners[xt.who] ~= nil then
							run_counts[xt.who] = (run_counts[xt.who] or 0) + 1
						end
					end
				end
			end
		end
		for i, o in u.crew do
			if not alive(o) then
				continue
			end
			if TK.td_officer(o) then
				tasks[i] = {} -- (their job is given again once they're done)
				continue -- cuffing someone or giving first aid (takedown_poll)
			end
			local ok_v, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", o, false, true, false)
			if ok_v and riding == true and u.polls < 10 then
				continue -- still getting out
			end
			local t = tasks[i] or {}
			tasks[i] = t
			-- Their job, who they go to, how near they stop.
			local job, who, stop = "with_you", me, 2.5 + i
			local spot_x, spot_y = 0.0, 0.0
			if brain then
				-- The officers' brain's pick (TK.plan); not on foot yet: nothing.
				local bj = TK.plan[o]
				if bj == nil then
					continue
				end
				local bjob, bwho, bstop, bx, by = TK.brain_job(u, i, o :: string, t, bj, me, lead, you_armed == true)
				if bjob == nil then
					continue
				end
				job, who, stop, spot_x, spot_y = bjob, bwho, bstop, bx or 0.0, by or 0.0
			else
			-- A threat comes first (but the officer holding your prisoner stays with them).
			local danger: string? = nil
			if #threat.list > 0 and not (mode == "guard" and lead and i == 1) then
				if (t.job == "engage" or t.job == "hold") and t.who ~= nil and threat.by[t.who] ~= nil then
					danger = t.who
					-- Two on one while another threat has nobody on it: this officer takes that one.
					if (counts[danger] or 0) >= 2 then
						for _, p in threat.list do
							if (counts[p] or 0) == 0 then
								counts[danger] -= 1
								danger, counts[p] = p, 1
								break
							end
						end
					end
				else
					danger = threat_for(o :: string, counts)
					if danger ~= nil then
						counts[danger] = (counts[danger] or 0) + 1
					end
				end
			end
			-- Then someone running from the stopped car: run down (two officers to one at most).
			local runner: string? = nil
			if danger == nil and next(runners) ~= nil then
				if t.job == "chase" and t.who ~= nil and runners[t.who] ~= nil then
					runner = t.who
				else
					local ox, oy = position(o)
					local best_d = 100.0
					for r in runners do
						local rx, ry = position(r)
						if ox ~= nil and oy ~= nil and rx ~= nil and ry ~= nil and (run_counts[r] or 0) < 2 then
							local dd = dist(ox, oy, rx, ry)
							if dd < best_d then
								runner, best_d = r, dd
							end
						end
					end
				end
				if runner ~= nil then
					run_counts[runner] = (run_counts[runner] or 0) + 1
				end
			end
			if danger ~= nil then
				local tt = threat.by[danger]
				if tt.down_at == nil then
					local _, on_them = call("PED::IS_PED_IN_COMBAT", "h,h->b", danger, o)
					if on_them == true then
						tt.hot = polls -- fighting this officer keeps them a threat
					end
				end
				job, who = if tt.down_at == nil and polls - tt.hot <= THREAT_CALM then "engage" else "hold", danger
			elseif runner ~= nil then
				job, who = "chase", runner
			elseif mode == "post" then
				-- The first unit's officers stay by you; of a later unit one does, the rest watch its car.
				if not lead and i ~= 1 then
					job, who, stop = "by_car", u.car :: string, 3.5
				elseif not lead then
					stop = 6.0
				end
				if job == "with_you" and you_armed == true and units.has_gun(u, i) then
					job = "ready"
				end
			elseif mode == "cover" then
				if lead and i == 1 then
					job, who, stop = "cover", s_car or s :: string, if s_car ~= nil then 4.5 else 3.5
				end
			elseif mode == "guard" then
				if lead and i == 1 then
					job, who, stop = "guard", s :: string, 2.0
				end
			else
				job, who = mode, s :: string
			end
			-- Someone this officer put down: they stay over them rather than going back to you.
			if t.keep ~= nil and (job == "with_you" or job == "ready" or job == "by_car" or (job == "guard" and who == t.keep)) then
				if down[t.keep] ~= nil and valid(t.keep) and alive(t.keep) and not cuffed[t.keep] and not taken[t.keep] then
					job, who, stop = "keep", t.keep, KEEP_M
				else
					t.keep = nil
				end
			end
			end -- (not the brain)
			local wx, wy = position(who)
			local ox, oy = position(o)
			if wx == nil or wy == nil or ox == nil or oy == nil then
				continue
			end
			local d = dist(ox, oy, wx, wy)
			-- No gun of their own (the log's "guns ... after the give" lines say what the game
			-- gave them): they cover the person instead, close by, and say so.
			if (job == "aim" or job == "hold" or job == "hold_at") and not units.has_gun(u, i) then
				job, stop = "cover", if high_risk then 4.0 + i else 2.5 + i
				if t.unarmed == nil then
					t.unarmed = true
					log(string.format("backup %s officer %d: no gun, so covering instead of aiming", u.name, i))
				end
			end
			-- A high-risk stop: guns on them from beside you, not walking up to the car; you
			-- away from it (they've taken it over): from their own car's doors.
			local back = job == "aim" and high_risk
			local from_car = false
			if back then
				local yx, yy = position(me)
				local hx, hy = position(who)
				if yx ~= nil and yy ~= nil and hx ~= nil and hy ~= nil and dist(yx, yy, hx, hy) > AIM_YOU_M and valid(u.car) then
					back, from_car = false, true
					job = "aim_by_car"
				else
					job = "aim_by_you"
				end
			end
			local changed = t.job ~= job or t.who ~= who
			if changed and t.tase_at ~= nil then
				t.tase_at = nil -- (a taser try for someone else, or another job now)
				put_away(o :: string)
			end
			local woman = WOMEN[string.upper(u.crew_models[i])]
			if job ~= "engage" and t.flank ~= nil then
				t.flank = nil
			end
			if job == "engage" and not changed and t.flank ~= nil then
				-- Flanking: there (or out of time) -> the fight.
				local f = t.flank
				local ox, oy = position(o :: string)
				if u.polls >= f.until_poll or (ox ~= nil and oy ~= nil and dist(ox, oy, f.x, f.y) <= FLANK_REACH_M) then
					t.flank = nil
					call("PED::SET_PED_COMBAT_MOVEMENT", "h,i32->", o, MOVE_ADVANCE)
					call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", o, who, 0, 0, 0, 0)
					t.at = u.polls
					log(string.format("backup %s officer %d: flanked (%s): into the fight", u.name, i,
						if u.polls >= f.until_poll then "out of time" else "in place"))
				end
			elseif job == "engage" then
				-- The game's own fight, with what the threat has: their gun against a gun, fists
				-- against fists. Given again when the game dropped it.
				local again = false
				if not changed and u.polls - (t.at or 0) >= ENGAGE_AGAIN then
					local _, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", o, who)
					again = fighting ~= true
					t.at = u.polls
				end
				if changed or again then
					local gun = threat.by[who].gun
					local held = 0
					fight_ready(o :: string, t)
					if gun then
						call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, PREFER_MELEE, false)
						held = units.draw(o :: string)
					else
						put_away(o :: string)
						call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, PREFER_MELEE, true)
					end
					local flanking = false
					if gun and changed then
						flanking = gunfight_role(u, i, o :: string, who, t, me)
					end
					if not flanking then
						call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", o, who, 0, 0, 0, 0)
					end
					t.at = u.polls
					if changed then
						speak(o, "fight", true, woman)
						threat.engaged = true
						if polls - threat.said >= SAY_ENGAGE then
							threat.said = polls
							line(u.name .. " is engaging.")
						end
					end
					log(string.format("backup %s officer %d: fighting a threat %.0f m away (%s; own weapon 0x%08X)%s", u.name, i, d,
						if gun then "it has a gun" else "no gun: fists", held, if again then "; the game had dropped the fight" else ""))
				end
			elseif job == "hold" then
				-- The threat has stopped: held at gunpoint, no more shots.
				if changed then
					units.draw(o :: string)
					call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", o, who, who, 1.0, 6.0 + i, 0, 0, FULL_AUTO)
					speak(o, "aim", true, woman)
				end
			elseif job == "chase" then
				local _, stunned = call("PED::IS_PED_BEING_STUNNED", "h,i32->b", who, 0)
				local tased = stunned == true
				if not tased and t.tase_at ~= nil and d <= TASE_M + 2 then
					local _, firing = call("PED::IS_PED_SHOOTING", "h->b", o)
					if firing == true and units.in_hand(o) == units.SHOCKER then
						tased = true
						log(string.format("backup %s officer %d: the Shocker fired at %.0f m", u.name, i, d))
					end
				end
				if d <= CATCH_M or tased then
					-- Caught (tackled) or tased: on the ground, the officer as the threat; an officer
					-- cuffs them if you don't.
					if t.tase_at ~= nil then
						t.tase_at = nil
						put_away(o)
					end
					call("TASK::CLEAR_PED_TASKS", "h,b->", who, false)
					call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", who, o, 5, false, false, false, false, false)
					if who == subject then
						how = "caught"
					end
					runners[who] = nil
					local gx, gy = position(who)
					if gx ~= nil and gy ~= nil then
						TK.spots[who] = { x = gx, y = gy } -- (up and off from here: chased again)
					end
					if down[who] == nil then
						down[who] = { at = polls - TAKE_POLLS + KEEP_TAKE_POLLS, shot = false, cuff = true }
					end
					-- One officer stays over them (the first to get them).
					local keeper = TK.keepers[who]
					if keeper == nil or keeper == o or not alive(keeper) then
						TK.keepers[who] = o
						t.keep = who
					end
					log(string.format("backup %s %s the runner (%.1f m%s)", u.name, if tased then "tased" else "caught", d,
						if t.tase_tries ~= nil then string.format("; %d taser tr%s", t.tase_tries, if t.tase_tries == 1 then "y" else "ies") else ""))
					line(if tased then u.name .. ": taser! They're down." else u.name .. " has tackled them. They're on the ground.")
					speak(o, "caught", true, woman)
					radio(nil, "caught")
					t.job, t.who = job, who
					continue
				end
				-- The taser: drawn and fired (a fight with it) when they're in range.
				if t.tase_at ~= nil then
					local held = units.in_hand(o)
					if held ~= 0 and held ~= units.SHOCKER and held ~= UNARMED and (t.tase_swaps or 0) < TASE_SWAPS then
						-- The game swapped in another weapon: the Shocker again (never a gun on a runner).
						t.tase_swaps = (t.tase_swaps or 0) + 1
						call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", o, units.SHOCKER, true, 0, false, false, 4)
						call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", o, who, who, TASE_RUN_V,
							TASE_STOP_M, TASE_SHOOT, 0, FULL_AUTO)
						log(string.format("backup %s officer %d: the game put 0x%08X in their hand: the Shocker again (%d)", u.name, i, held,
							t.tase_swaps))
						t.job, t.who = job, who
						continue
					elseif held ~= 0 and held ~= units.SHOCKER and held ~= UNARMED then
						call("TASK::CLEAR_PED_TASKS", "h,b->", o, false)
						put_away(o)
						t.tase_at, t.no_tase, changed = nil, true, true
						log(string.format("backup %s officer %d: the game put 0x%08X in their hand: no more taser, after them on foot", u.name, i, held))
					elseif u.polls - t.tase_at >= TASE_POLLS or d > TASE_M + 6 then
						local _, shot = call("PED::IS_PED_SHOOTING", "h->b", o)
						log(string.format("backup %s officer %d: taser try %d missed (%.0f m; shooting now %s)", u.name, i,
							t.tase_tries or 0, d, tostring(shot == true)))
						put_away(o)
						t.tase_at, t.tase_next, changed = nil, u.polls + TASE_GAP, true
					else
						t.job, t.who = job, who
						continue -- the fight with the Shocker goes on
					end
				elseif not t.no_tase and d <= TASE_M and d >= TASE_MIN_M and u.polls >= (t.tase_next or 0) and units.has_shocker(o) then
					call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", o, units.SHOCKER, true, 0, false, false, 4)
					call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", o, who, who, TASE_RUN_V,
						TASE_STOP_M, TASE_SHOOT, 0, FULL_AUTO)
					t.tase_at = u.polls
					t.tase_tries = (t.tase_tries or 0) + 1
					spoke[o] = nil
					speak(o, "taser", true, woman)
					if t.tase_tries == 1 then
						line(u.name .. " has the taser out.")
					end
					log(string.format("backup %s officer %d: taser out at %.0f m (try %d; in hand 0x%08X)", u.name, i, d, t.tase_tries,
						units.in_hand(o)))
					t.job, t.who = job, who
					continue
				end
				if changed or u.polls - (t.at or 0) >= CHASE_AGAIN then
					if changed then
						put_away(o)
						speak(o, "chase", true, woman)
					end
					call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, who, -1, 1.0, 3.0)
					t.at = u.polls
				end
			elseif job == "keep" then
				-- Over someone they put down, a gun on them, till an officer or you cuff them.
				local moved = TK.gone_off(who, wx, wy)
				if moved ~= nil then
					TK.up_again(who, moved)
					t.keep = nil
				elseif changed then
					if units.has_gun(u, i) then
						units.draw(o :: string)
						call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", o, who, who, 1.0, KEEP_M, 0, 0, FULL_AUTO)
					else
						put_away(o)
						call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, who, -1, KEEP_M, 1.0)
					end
					speak(o, "aim", true, woman)
				end
			elseif job == "hold_at" or job == "cut_off" then
				-- The brain's spot: a gun on an armed suspect from off your line of fire, or the
				-- point ahead of a runner; given again when it moves.
				local moved = t.hx == nil or dist(t.hx, t.hy, spot_x, spot_y) > (if job == "cut_off" then 1.5 else 2.5)
				if changed or moved then
					if job == "hold_at" then
						units.draw(o :: string)
					elseif changed then
						put_away(o :: string)
					end
					local _, _, wz = position(who)
					call("TASK::TASK_GO_TO_COORD_WHILE_AIMING_AT_ENTITY", "h,v3,h,f32,f32,i32,i32,u32,h->", o, spot_x, spot_y, wz or 0.0, who,
						if job == "cut_off" or d > 12 then TASE_RUN_V else 1.0, 1.0, 0, 0, FULL_AUTO, EMPTY_HANDLE)
					t.hx, t.hy = spot_x, spot_y
					if changed then
						speak(o, if job == "hold_at" then "aim" else "chase", true, woman)
					end
				end
			elseif job == "cuff" then
				TK.cuff_go(u, i, o :: string, t, who, d, changed, woman)
			elseif job == "victim" then
				TK.victim_go(u, o :: string, t, who, d, changed, woman)
			elseif job == "fight" then
				if changed then
					-- Fists against fists; their gun against a gun.
					fight_ready(o :: string, t)
					if s_gun then
						call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, PREFER_MELEE, false)
						units.draw(o :: string)
					else
						put_away(o)
						call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, PREFER_MELEE, true)
					end
					call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", o, who, 0, 0, 0, 0)
					speak(o, "fight", true, woman)
				end
			elseif job == "aim" or job == "aim_by_you" or job == "aim_by_car" then
				if changed then
					units.draw(o :: string)
					local go_to = if back then me elseif from_car then u.car else who
					call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", o, go_to, who,
						if back or from_car then 2.0 else 1.0, if back or from_car then 2.0 + i else 5.0 + i, 0, 0, FULL_AUTO)
					speak(o, "aim", true, woman)
				end
			else
				local moved = t.wx == nil or dist(t.wx, t.wy, wx, wy) > MOVED_M
				if changed or (moved and d > stop + 1.5) then
					if changed then
						if job == "ready" then
							units.draw(o :: string)
						else
							put_away(o)
						end
					end
					-- At a run when there's ground to cover, else a walk.
					call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, who, -1, stop, if d > 10.0 then 2.0 else 1.0)
					t.wx, t.wy = wx, wy
				end
				if changed and (job == "cover" or job == "guard") then
					speak(o, job, true, woman)
				end
			end
			if changed and job ~= "engage" then
				log(string.format("backup %s officer %d: %s (%.0f m to go%s)", u.name, i, job, d,
					if s_gun then "; the suspect has a gun" else ""))
			end
			t.job, t.who = job, who
		end
	end

	-- A unit that got to you: out, and said. `again`: what's said when it has been with you before.
	-- The sergeant's word on arrival (KINDS.supervisor).
	function TK.sup_says(u: Units.Unit, me: string)
		local n = 0
		for _, o in active do
			if o ~= u and going(o) then n += 1 end
		end
		if #threat.list > 0 then
			line(u.name .. ": I'm here. Hold your positions, I'm getting more units in.")
			request(me, "patrol", true, nil, nil, true)
			u.data.sup_threat = true
		elseif call_on ~= nil then
			line(u.name .. ": What've we got? " .. (if n > 0 then "Good, you've got cover. " else "")
				.. "Carry on, I'll take the scene log.")
			vise.events.emit("police.supervisor", { on_call = true })
		else
			line(u.name .. ": Just checking in. All quiet? Stay safe out there.")
		end
		log(string.format("backup: %s on scene: %d other unit(s), %d threat(s), a call %s", u.name, n, #threat.list,
			tostring(call_on ~= nil)))
	end

	local function on_scene(u: Units.Unit, words: string, again: string?)
		local d = u.data
		units.out(u)
		if not d.arrived then
			d.arrived = true
			line(words)
			unit_radio(d, "here", nil)
		else
			line(again or (u.name .. " is with you again."))
		end
		d.tasks = {}
	end

	-- Is it the first backup unit on scene?
	local function leads(u: Units.Unit): boolean
		for _, o in active do
			if o.kind == "backup" and o.phase == "there" then
				return o == u
			end
		end
		return false
	end

	-- The officers' brain (officer_brain.luau): one person as it sees them, or nil.
	function TK.brain_suspect(p: string, mx: number, my: number): any?
		if not valid(p) or not alive(p) or taken[p] or in_car[p] then
			TK.since[p] = nil
			return nil
		end
		local px, py = position(p)
		if px == nil or py == nil or dist(px, py, mx, my) > THREAT_FAR_M then
			return nil
		end
		local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p, false, true, false)
		if riding == true then
			return nil -- in a car: the chase's (or the transport's)
		end
		local lp = TK.last[p]
		TK.last[p] = { x = px, y = py, at = polls }
		local vx, vy = 0.0, 0.0
		if lp ~= nil and lp.at == polls - 1 then
			vx, vy = (px - lp.x) * 2, (py - lp.y) * 2 -- (a poll is half a second)
		end
		local b = TK.book[p]
		local tt = threat.by[p]
		-- Yours: you're right by them, or ordered them a moment ago (aiming alone isn't: user rule).
		-- (Not someone an officer put down: theirs to cuff, 2026-12-18.)
		local yours = not (TK.keepers[p] ~= nil and alive(TK.keepers[p])) and (dist(px, py, mx, my) <= TAKE_YOU_M or (TK.mine[p] ~= nil and polls - TK.mine[p] <= 12))
		if yours then
			TK.seen[p] = polls
			TK.claimed[p] = true
		end
		local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", p, GUN)
		local gun = armed == true
		local state: string? = nil
		if cuffed[p] then
			state = "cuffed"
		elseif tt ~= nil and tt.down_at == nil and polls - tt.hot > THREAT_CALM then
			state = "calm" -- stopped fighting a moment ago: held at gunpoint
		elseif tt ~= nil and tt.down_at == nil then
			state = if tt.gun then "armed_threat" else "fighting"
		elseif p == subject and how == "fight" then
			state = if gun then "armed_threat" else "fighting"
		elseif runners[p] ~= nil or (p == subject and how == "flee") or (b ~= nil and b.surrendered == nil and math.sqrt(vx * vx + vy * vy) > RUN_V) then
			state = "fleeing"
		elseif (down[p] ~= nil and down[p].cuff) or (tt ~= nil and tt.down_at ~= nil) then
			state = "grounded"
		elseif b ~= nil and b.surrendered ~= nil then
			state = "surrendered"
		elseif gun and (b ~= nil or p == subject) then
			state = "armed"
		elseif p == subject and how == "stop" then
			state = "stopped"
		end
		if state == nil then
			return nil
		end
		if state == "grounded" or state == "surrendered" then
			-- Officers' own catch (tackled, tased): theirs to cuff at once; else they wait a
			-- moment for you (officer_brain HANDS_OFF_S).
			local caught = TK.keepers[p] ~= nil and down[p] ~= nil
			TK.since[p] = TK.since[p] or (if caught then polls - 2 * TK.brain.HANDS_OFF_S else polls)
		else
			TK.since[p] = nil
		end
		local since = math.max(TK.since[p] or polls, TK.seen[p] or -1000)
		-- Might they have a weapon: one in hand, Dispatch said so, a threat with a gun, or
		-- someone you put on the ground that nobody has frisked.
		local may = gun or (b ~= nil and b.armed) or (tt ~= nil and tt.gun == true) or (state == "grounded" and b == nil)
		if TK.frisked[p] and not gun then
			may = false
		end
		return { id = p, x = px, y = py, vx = vx, vy = vy, state = state, may_be_armed = may, yours = yours, free_s = (polls - since) / 2,
			claimed = TK.claimed[p] == true, handed = TK.handed[p] == true }
	end

	-- Once a poll: the scene as the officers' brain sees it, and its plan (TK.plan). Off on a
	-- traffic stop, a chase, its stop, a high-risk stop and a raid (their own code).
	function TK.brain_poll(me: string)
		if TK.bp_at == polls then
			return
		end
		TK.bp_at = polls
		table.clear(TK.plan)
		table.clear(TK.waiting)
		TK.on = Settings.backup_brain ~= false and not pursuit and TK.stop_scene == nil and not high_risk and #raid_targets == 0 and stop_driver == nil
		local mx, my = position(me)
		if not TK.on or mx == nil or my == nil then
			TK.on = false
			return
		end
		-- Someone put down who's up and off (no officer stands over them now): chased again.
		for p, dn in down do
			if dn.cuff and not dn.shot and TK.spots[p] ~= nil then
				local px, py = position(p)
				local moved = TK.gone_off(p, px, py)
				if moved ~= nil then
					TK.up_again(p, moved)
				end
			end
		end
		local set: { [string]: boolean } = {}
		for p in TK.book do
			set[p] = true
		end
		if subject ~= nil then
			set[subject] = true
		end
		for _, p in threat.list do
			set[p] = true
		end
		for p in runners do
			set[p] = true
		end
		for p, dn in down do
			if dn.cuff and not dn.shot then
				set[p] = true
			end
		end
		table.clear(TK.armed_guess)
		local sus: { any } = {}
		for p in set do
			local sp = TK.brain_suspect(p, mx, my)
			if sp ~= nil then
				table.insert(sus, sp)
				TK.armed_guess[p] = sp.may_be_armed
			end
		end
		local offs: { any } = {}
		for _, u in active do
			if u.kind == "backup" and u.phase == "there" and u.data.prisoner == nil and not u.data.at_runner and type(u.data.tasks) == "table" then
				local lead = leads(u)
				for i, o in u.crew do
					if alive(o) then
						local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", o, false, true, false)
						local ox, oy = position(o)
						if riding ~= true and ox ~= nil and oy ~= nil then
							local busy_on: string? = nil
							for _, td in takedowns do
								if td.o == o then
									busy_on = td.p
								end
							end
							local t = u.data.tasks[i] or {}
							table.insert(offs, { id = o, x = ox, y = oy, gun = units.has_gun(u, i), lead = lead, first = i == 1,
								busy = busy_on ~= nil, busy_on = busy_on, job = t.bjob, target = t.btarget, tactical = u.data.tactical == true })
						end
					end
				end
			end
		end
		if #offs == 0 then
			return
		end
		local victim: any = nil
		local v = TK.victim
		if v ~= nil and valid(v.p) and alive(v.p) then
			local vx, vy = position(v.p)
			if vx ~= nil and vy ~= nil then
				victim = { id = v.p, x = vx, y = vy, checked = v.checked }
			end
		end
		local plan = TK.brain.plan({ now = polls / 2, you = { x = mx, y = my, gun = false }, suspects = sus, officers = offs, victim = victim })
		for k, j in plan do
			TK.plan[k] = j
		end
		-- Those covered for you, waiting to be handed over; a tip the first time.
		for _, sp in sus do
			if (sp.state == "grounded" or sp.state == "surrendered") and (sp.yours or sp.claimed) and not sp.handed then
				local covered = false
				for _, j in plan do
					covered = covered or (j.job == "cover" and j.target == sp.id)
				end
				if covered then
					table.insert(TK.waiting, sp.id)
					if not TK.tipped[sp.id] then
						TK.tipped[sp.id] = true
						line("Units are covering them. Hand them over: {tap D-pad down|" .. RADIO_KEY .. ", then Units: take over}.")
						log("hand-over: units covering someone of yours; waiting for your word")
					end
				end
			end
		end
	end

	-- You hand over the people the units are covering for you: they cuff and take them.
	function TK.hand_over(by: string): boolean
		if #TK.waiting == 0 then
			return false
		end
		for _, p in TK.waiting do
			TK.handed[p] = true
		end
		log(string.format("hand-over: %d person(s) handed to the units (%s)", #TK.waiting, by))
		local name = nil
		for _, u in active do
			if u.kind == "backup" and u.phase == "there" then
				name = u.name
				break
			end
		end
		line(if name ~= nil then name .. ": we've got them." else "Units: we've got them.")
		table.clear(TK.waiting)
		return true
	end

	-- One officer's brain job as officer_tasks' job, target, stop distance and spot.
	function TK.brain_job(u: Units.Unit, i: number, o: string, t: any, bj: any, me: string, lead: boolean, you_armed: boolean): (string?, string, number, number?, number?)
		if t.bjob ~= bj.job or t.btarget ~= bj.target then
			t.bjob, t.btarget = bj.job, bj.target
			if bj.job ~= "busy" then
				log(string.format("brain: %s officer %d -> %s (%s)", u.name, i, bj.job, bj.why))
			end
		end
		local job, who = bj.job, bj.target or me
		if job == "busy" or not valid(who) then
			return nil, me, 0
		elseif job == "with_you" then
			return if you_armed and units.has_gun(u, i) then "ready" else "with_you", me, if lead then 2.5 + i else 6.0
		elseif job == "by_car" then
			return "by_car", u.car :: string, 3.5
		elseif job == "hold" then
			return "hold_at", who, 1.0, bj.x, bj.y
		elseif job == "cut_off" then
			local ox, oy = position(o)
			local px, py = position(who)
			if ox ~= nil and oy ~= nil and px ~= nil and py ~= nil and dist(ox, oy, px, py) <= 8 then
				return "chase", who, 2.5 -- headed them off: on them now
			end
			return "cut_off", who, 1.5, bj.x, bj.y
		elseif job == "cover" then
			if (TK.armed_guess[who] or u.data.tactical) and units.has_gun(u, i) then
				return "aim", who, 5.0 + i
			end
			return "cover", who, 3.5
		elseif job == "cover_cuff" then
			return "aim", who, 4.0
		elseif job == "guard" then
			return "guard", who, 2.0
		elseif job == "victim" then
			return "victim", who, 2.5
		end
		if job == "engage" and threat.by[who] == nil then
			return "fight", who, 2.5 + i -- (a fight you're dealing with, not yet on the threat list)
		end
		return job, who, 2.5 + i -- engage, chase, cuff
	end

	-- A takedown (takedown_poll's walk-up and cuffs) for the officer the brain sent to cuff.
	function TK.td_begin(u: Units.Unit, i: number, p: string)
		local o = u.crew[i]
		table.insert(takedowns, { p = p, u = u, i = i, o = o, step = "go", polls = 0, cuff = true, shot = false, take = false,
			woman = WOMEN[string.upper(u.crew_models[i])], kneel = false })
		put_away(o)
		call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, p, -1, 0.8, 1.0)
		log(string.format("takedown %s officer %d: going to cuff them (the brain's pick)", u.name, i))
	end

	-- The brain's cuffing officer: to them; from 8 m on the ground (the game's surrender,
	-- this officer as the threat, as after a tackle); then the takedown's cuffs.
	function TK.cuff_go(u: Units.Unit, i: number, o: string, t: any, who: string, d: number, changed: boolean, woman: boolean?)
		if changed or u.polls - (t.at or 0) >= 6 then
			if changed then
				put_away(o)
				speak(o, "guard", true, woman)
				line(u.name .. " is moving in to cuff them.")
				t.down_at = nil
			end
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, who, -1, 1.0, if d > 8 then 2.0 else 1.0)
			t.at = u.polls
		end
		if down[who] == nil and d <= 8 then
			call("TASK::CLEAR_PED_TASKS", "h,b->", who, false)
			call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", who, o, 5, false, false, false, false, false)
			down[who] = { at = polls, shot = false, cuff = true }
			local gx, gy = position(who)
			if gx ~= nil and gy ~= nil then
				TK.spots[who] = { x = gx, y = gy } -- (up and off from here: chased)
			end
			vise.events.emit("police.officer_order", { person = to_hex(who), by = to_hex(o), ground = true })
			speak(o, "aim", true, woman)
			line(u.name .. ": on the ground, hands behind your back!")
			log(string.format("brain: %s officer %d: ordered them to the ground (%.0f m)", u.name, i, d))
			t.down_at = polls
		elseif down[who] ~= nil and (t.down_at == nil or polls - t.down_at >= 3) and d <= 6 then
			TK.td_begin(u, i, who)
		end
	end

	-- The brain's officer checking on the call's victim: there 3 s, then said (hurt: first aid).
	function TK.victim_go(u: Units.Unit, o: string, t: any, who: string, d: number, changed: boolean, _woman: boolean?)
		if changed then
			put_away(o)
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, who, -1, 2.0, if d > 10 then 2.0 else 1.0)
			line(u.name .. " is checking on the victim.")
			t.vnear = 0
		end
		local v = TK.victim
		if v == nil or v.p ~= who or v.checked or d > 4 then
			return
		end
		t.vnear = (t.vnear or 0) + 1
		if t.vnear >= 6 then
			v.checked = true
			local hurt = health_share(who) < HURT_HEALTH
			if hurt then
				down[who] = { at = polls - TAKE_SHOT_POLLS, shot = true, cuff = false } -- (first aid: td_start)
			end
			line(u.name .. (if hurt then ": the victim's hurt. First aid." else ": the victim's shaken but OK."))
			log(string.format("brain: %s checked on the victim (health %d%%)", u.name, math.floor(health_share(who) * 100)))
		end
	end

	-- A call suspect still loose (keeps the units on scene).
	function TK.loose(): boolean
		for p in TK.book do
			if valid(p) and alive(p) and not cuffed[p] and not taken[p] then
				return true
			end
		end
		return false
	end

	-- After a chase: the stopped car kept as the target until the units get to it; the
	-- search (a unit that comes close to the car has eyes on it); clearing once it's over.
	local function after_chase_poll()
		if stop_hold > 0 then
			stop_hold -= 1
			local waiting = 0
			for _, u in active do
				if u.kind == "backup" and going(u) and u.data.to_runner and u.phase ~= "there" then
					waiting += 1
					if stop_hold == 0 then
						units.dismiss(u, "it couldn't get to the car the chase stopped at")
						say_clear(u)
					end
				end
			end
			if pursuit then
				stop_hold = 0
			elseif waiting == 0 or stop_hold == 0 then
				stop_hold = 0
				units.chase(nil)
			end
		end
		if lost_wait >= 0 then
			lost_wait += 1
			if lost_wait >= SEARCH_WAIT_POLLS then
				lost_wait = -1
				for _, u in active do
					if u.kind == "backup" and going(u) and u.data.search_wait then
						u.data.search_wait = nil
						units.dismiss(u, "the runner got away (no search)")
						say_clear(u)
					end
				end
			end
		end
		local sr = search
		if sr == nil or pursuit then
			if pursuit then
				search = nil
			end
			return
		end
		sr.polls += 1
		if sr.over ~= nil then
			sr.over += 1
			if sr.over >= 2 then
				-- Over and the chase isn't back on: they got away.
				search = nil
				local n = 0
				for _, u in active do
					if u.kind == "backup" and going(u) and u.data.searching then
						u.data.searching = nil
						units.roam(u, nil, "the search is over")
						units.dismiss(u, "the search is over")
						n += 1
					end
				end
				if n > 0 then
					line("No sign of them. Units clearing from the search.")
				end
				log(string.format("the search is over: %d unit(s) cleared", n))
			end
			return
		end
		local car = sr.car
		if sr.spotted or car == nil or not valid(car) then
			return
		end
		local rx, ry = position(car)
		if rx == nil or ry == nil then
			return
		end
		for _, u in active do
			if u.kind == "backup" and going(u) and u.data.searching and valid(u.car) then
				local cx, cy = position(u.car :: string)
				if cx ~= nil and cy ~= nil and dist(cx, cy, rx, ry) <= SPOT_M then
					sr.spotted = true
					log(string.format("search: %s has eyes on the car (%.0f m)", u.name, dist(cx, cy, rx, ry)))
					line(u.name .. ": Eyes on the vehicle! Moving in.")
					events.emit("police.unit_spotted", { car = to_hex(car), by = u.name })
					return
				end
			end
		end
	end

	local function backup_poll(u: Units.Unit, me: string, s: Units.You?)
		if u.phase ~= "there" then
			return
		end
		local d = u.data
		-- A car chase ended while someone was still a threat: clear once that's over.
		if d.clear_after_chase and not pursuit and #threat.list == 0 then
			d.clear_after_chase = nil
			units.dismiss(u, "the car chase is over and so is the threat")
			say_clear(u)
			return
		end
		if u.polls == 1 then
			if pursuit or d.to_runner then
				-- It stopped by the car the chase is about: its officers deal with who was in it.
				d.at_runner, d.to_runner = true, nil
				local words = u.name .. " is on the car. Officers out."
				on_scene(u, words, words)
			else
				d.at_runner = nil
				on_scene(u, u.name .. " is on scene.")
				if d.kind ~= nil and d.kind.key == "supervisor" then
					TK.sup_says(u, me)
				end
			end
			speak(u.crew[2] or u.crew[1], "here", true, WOMEN[string.upper(u.crew_models[2] or u.crew_models[1])])
		end
		local cx, cy = nil, nil
		if valid(u.car) then
			cx, cy = position(u.car :: string)
		end
		-- A car chase, and the fleeing car is off again: back in and after it.
		local runner = units.chase_car()
		if pursuit and runner ~= nil and valid(runner) and cx ~= nil and cy ~= nil and u.polls > 4 then
			local rx, ry = position(runner)
			local _, rv = call("ENTITY::GET_ENTITY_SPEED", "h->f32", runner)
			if rx ~= nil and ry ~= nil and type(rv) == "number" and rv > RUNNER_GO_V and dist(cx, cy, rx, ry) > RUNNER_AWAY_M then
				d.at_runner = nil
				units.recall(u, "the fleeing car is moving again")
				if u.phase == "board" then
					line(u.name .. " is back in the chase.")
					return
				end
			end
		end
		-- By the car a chase ended at: only while whoever was in it is still there to deal with.
		local subj = subject
		if d.at_runner then
			local sx, sy = nil, nil
			if subj ~= nil and alive(subj) and not cuffed[subj] then
				sx, sy = position(subj)
			end
			local left = sx ~= nil and sy ~= nil and cx ~= nil and cy ~= nil and dist(sx, sy, cx, cy) <= BUSY_M
			-- Anyone else from the stopped car still to deal with (not taken in, not gone).
			local sc = TK.stop_scene
			if not left and sc ~= nil and cx ~= nil and cy ~= nil then
				for _, p in sc.people do
					local px, py = position(p)
					if alive(p) and not taken[p] and not in_car[p] and not cuffed[p]
						and (runners[p] ~= nil or (px ~= nil and py ~= nil and dist(px, py, cx, cy) <= BUSY_M)) then
						left = true
					end
				end
			end
			if not left then
				d.at_runner = nil
				log(string.format("backup %s: nobody left to deal with at the car the chase ended at", u.name))
			end
		end
		-- After a chase: once nobody's left to deal with at the car and nobody's a threat, they clear.
		if d.after_chase and not d.at_runner and not d.to_runner and not d.search_wait and not d.searching
			and #threat.list == 0 and not pursuit and u.polls > 2 and not TK.td_unit_busy(u) and not TK.scene_left() then
			units.dismiss(u, "the stop is over")
			say_clear(u)
			return
		end
		-- You've moved on: they come after you, unless they're busy with someone.
		if s ~= nil and cx ~= nil and cy ~= nil and u.polls > 6 then
			local away = dist(cx, cy, s.x, s.y)
			local busy = #threat.list > 0 or d.at_runner == true or TK.td_unit_busy(u) or TK.scene_left()
			if subj ~= nil and alive(subj) and (how == "flee" or how == "fight") and not pursuit then
				local sx, sy = position(subj)
				local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", subj, false, true, false)
				busy = busy or (riding ~= true and sx ~= nil and sy ~= nil and dist(sx, sy, s.x, s.y) <= BUSY_M)
			end
			if #raid_targets == 0 and not busy and ((s.driving and away > COME_DRIVING_M) or away > COME_FAR_M) then
				if d.after_chase then
					-- After a chase they clear rather than come to you (user 2026-12-14).
					units.dismiss(u, "you've left the stop the chase ended at")
					say_clear(u)
					return
				end
				units.recall(u, string.format("you're %.0f m away%s", away, if s.driving then ", driving" else ""))
				if u.phase == "board" then
					line(u.name .. " is coming with you.")
				end
				return
			end
		end
		if raid_id == nil and #threat.list == 0 and (subject == nil or not alive(subject)) and not TK.td_unit_busy(u) and not TK.loose() then
			local quiet = (quiet_polls[u.name] or 0) + 1
			quiet_polls[u.name] = quiet
			if quiet >= SCENE_OVER_POLLS then
				quiet_polls[u.name] = nil
				units.dismiss(u, "the scene is over")
				say_clear(u)
				return
			end
		else
			quiet_polls[u.name] = 0
		end
		local bt = TK.timer_ms()
		TK.brain_poll(me)
		local bt2 = TK.timer_ms()
		if bt ~= nil and bt2 ~= nil then
			TK.brain_ms += bt2 - bt
		end
		officer_tasks(u, me, leads(u))
	end

	-- Officers fight a call's suspect with their fists until you're there,
	-- then they're your backup (officer_tasks); they leave once it's over.
	local function scene_poll(u: Units.Unit, me: string)
		local d = u.data
		local suspect: string = d.suspect
		if u.phase ~= "there" then
			return
		end
		if u.polls == 1 then
			units.out(u)
			log("scene: officers out, fighting the suspect")
		end
		local sx, sy = position(suspect)
		local mx, my = position(me)
		if not alive(suspect) then
			d.down += 1
			if d.down == 1 then
				log("scene: the suspect is down before you came")
			end
			if d.down >= SCENE_DOWN_POLLS then
				units.dismiss(u, "the suspect is down")
			end
			return
		end
		if sx ~= nil and sy ~= nil and mx ~= nil and my ~= nil and dist(sx, sy, mx, my) <= JOIN_M then
			-- You're here: from now on it's one of your units (and on the menu).
			log("scene: you're here; the officers are your backup now")
			line(u.name .. " needs a hand: subdue the suspect.")
			u.kind = "backup"
			d.arrived = true
			units.release(u)
			table.insert(active, u)
			scene = nil
			return
		end
		if u.polls == 4 then
			-- A brawl: fists, and the suspect stands and fights.
			for _, o in u.crew do
				if alive(o) then
					local _, held = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", o)
					log(string.format("scene: an officer holds 0x%08X", if type(held) == "number" then held else 0))
					put_away(o :: string)
					call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", o, PREFER_MELEE, true)
					call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", o, suspect, 0, 0, 0, 0)
				end
			end
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", suspect, false)
			call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", suspect, ALWAYS_FLEE, false)
			for _, a in FIGHT_ATTRIBUTES do
				call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", suspect, a, true)
			end
			call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", suspect, NEVER_FLEE, true)
			local first = u.crew[1]
			if alive(first) then
				call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", suspect, first :: string, 0, 0, 0, 0)
			end
		end
	end

	local function transport_poll(u: Units.Unit, me: string)
		local d = u.data
		local prisoner: string = d.prisoner
		if u.phase == "gone" then
			if d.step ~= "done" then
				taken[prisoner] = nil -- it never took them: they can be asked for again
			end
			return
		end
		-- Theirs until the unit is gone (also driving off with them aboard).
		d.keep_in = (d.keep_in or 0) - 1
		if d.keep_in <= 0 and valid(prisoner) then
			call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", prisoner, PRISONER_KEEP_S)
			d.keep_in = PRISONER_KEEP_POLLS
		end
		if u.phase ~= "there" then
			return
		end
		local car = u.car :: string
		local fetcher = u.crew[2] or u.crew[1]
		if u.polls == 1 then
			on_scene(u, u.name .. " is here for your prisoner.")
		end
		if not alive(prisoner) then
			log(string.format("transport %s: the prisoner is gone (%s; step %s)", u.name,
				if valid(prisoner) then "dead" else "no longer in the game", tostring(d.step)))
			d.step = "done"
			line(u.name .. ": your prisoner is gone. Clearing.")
			units.dismiss(u, "the prisoner is gone")
			return
		end
		d.polls += 1
		if d.step == "fetch" then
			if valid(fetcher) and u.polls >= 4 and (u.polls - 4) % 6 == 0 then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", fetcher, prisoner, -1, 1.5, if u.polls == 4 then 2.0 else 1.5)
				if u.polls == 4 then
					log(string.format("transport %s: an officer is going to the prisoner", u.name))
				end
			end
			local fx, fy = nil, nil
			if valid(fetcher) then
				fx, fy = position(fetcher :: string)
			end
			local px, py = position(prisoner)
			local near_them = fx ~= nil and fy ~= nil and px ~= nil and py ~= nil and dist(fx, fy, px, py) <= 3.0
			if near_them or d.polls >= FETCH_POLLS then
				-- Handed over: police_arrest lets go (arm, standing still), police_duty
				-- forgets them; the cuffs stay on.
				vise.events.emit("police.hand_over", { person = to_hex(prisoner) })
				vise.events.emit("police.unhold", { person = to_hex(prisoner) })
				-- (taken: police_duty lets go of them without "released", which sent a driver back
				-- to their own car: live 2026-12-15 the prisoner's car drove off without them)
				vise.events.emit("police.drop", { person = to_hex(prisoner), taken = true })
				call("PED::_CLEAR_PED_MAX_MOVE_BLEND_RATIO", "h->", prisoner)
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", prisoner, true)
				local _, free1 = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", car, 1)
				d.seat = if free1 == false then 2 else 1
				call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", prisoner, car, 20000, d.seat, 1.0, 0)
				for i, o in u.crew do
					if alive(o) then
						call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", o, car, 20000, u.seats[i], 1.0, 0)
					end
				end
				d.step, d.polls = "load", 0
				log(string.format("transport %s: prisoner handed over (%s; their health %d%%)", u.name,
					if near_them then "officer beside them" else "officer didn't reach them", math.floor(health_share(prisoner) * 100)))
				line(u.name .. " has your prisoner.")
				speak(fetcher, "take", true, WOMEN[string.upper(u.crew_models[2] or u.crew_models[1])])
			end
		elseif d.step == "load" then
			local ok_in, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", prisoner, car)
			if (ok_in and seated == true) or d.polls >= LOAD_POLLS then
				if ok_in and seated == true then
					call("TASK::TASK_PAUSE", "h,i32->", prisoner, 600000) -- seated people with no task get out again
				end
				book(prisoner, u.name)
				d.step = "done"
				log(string.format("transport %s: prisoner %s; booked", u.name, if seated == true then "in the back" else "not seated in time"))
				if TK.scene_left() then
					-- Others from the stopped car still loose: it stays on the stop, them in the back.
					d.prisoner, d.step = nil, nil
					for _, o in u.crew do
						if alive(o) then
							call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", o, 0, 0)
						end
					end
					log(string.format("transport %s: stays on the stop (others from the car still to deal with)", u.name))
					line(u.name .. " has one in the back and stays on the stop.")
				else
					unit_radio(d, "clear", nil)
					units.dismiss(u, "prisoner aboard")
				end
			end
		end
	end

	local function ems_poll(u: Units.Unit, me: string)
		local d = u.data
		local patient: string = d.patient
		local function result(success: boolean)
			if d.patient_result then return end
			d.patient_result = true
			vise.events.emit("police.service_result", { kind = "ems", target = to_hex(patient), success = success })
		end
		if u.phase == "gone" then
			patients[patient] = nil
			if not d.patient_result then result(false) end
			return
		end
		if u.phase ~= "there" then
			return
		end
		local car = u.car :: string
		if u.polls == 1 then
			on_scene(u, u.name .. ": the ambulance is here.")
		end
		if not valid(patient) then
			units.dismiss(u, "the patient is gone")
			say_clear(u)
			return
		end
		d.polls += 1
		if d.step == "go" then
			if u.polls >= 4 and (u.polls - 4) % 6 == 0 then
				for _, m in u.crew do
					if alive(m) then
						call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", m, patient, -1, 1.2, 2.0)
					end
				end
			end
			local px, py = position(patient)
			local reached = false
			for _, m in u.crew do
				if valid(m) then
					local x, y = position(m :: string)
					if x ~= nil and y ~= nil and px ~= nil and py ~= nil and dist(x, y, px, py) <= MEDIC_REACH_M then
						reached = true
					end
				end
			end
			if reached then
				d.step, d.polls = "care", 0
				line(if patient == me then "The medics are seeing to you." else "Medics are with the patient.")
			elseif d.polls >= FETCH_POLLS then
				line("The crew could not reach the patient. Clear a route and call EMS again.")
				result(false)
				units.dismiss(u, "patient inaccessible")
				unit_radio(d, "clear", nil)
			end
		elseif d.step == "care" then
			if patient ~= me then
				TK.steady(patient)
			end
			-- The nearest medic kneels by them while the crew works (the first-aid clip, as an
			-- officer's): live 2026-12-16 the medics stood round you with their arms folded.
			if d.medic == nil then
				local px, py = position(patient)
				local best_d = MEDIC_REACH_M + 1
				for i, m in u.crew do
					local x, y = position(m)
					if alive(m) and x ~= nil and y ~= nil and px ~= nil and py ~= nil and dist(x, y, px, py) < best_d then
						best_d, d.medic = dist(x, y, px, py), { o = m, p = patient, u = u, i = i, kneel = false }
					end
				end
			end
			if d.medic ~= nil and d.polls < CARE_POLLS then
				TK.kneel(d.medic)
			end
			if d.polls >= CARE_POLLS then
				if d.medic ~= nil and d.medic.kneel and valid(d.medic.o) then
					TK.aid_clips.stop(d.medic.o, TK.aid_dict, TK.aid_clip)
				end
				local ok_dead, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", patient)
				if ok_dead and dead == true then
					pronounced[to_hex(patient)] = true
					line("The medics pronounced them dead. You can request the coroner from Specialist units.")
					log("ems: the patient is dead")
					result(false)
					units.dismiss(u, "patient dead")
					unit_radio(d, "clear", nil)
					return
				end
				if patient ~= me then
					call("PED::REVIVE_INJURED_PED", "h->", patient)
				end
				local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", patient)
				if ok_m and type(m) == "number" and m > 0 then
					call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", patient, m, EMPTY_HANDLE, false, false)
				end
				log(string.format("ems: %s treated (health %d%%)", if patient == me then "you were" else "patient", math.floor(health_share(patient) * 100)))
				if patient == me or cuffed[patient] then
					line(if patient == me then "The medics patched you up." else "The medics patched them up. They stay with you.")
					result(true)
					units.dismiss(u, "patient treated")
					unit_radio(d, "clear", nil)
					return
				end
				local _, free1 = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", car, 1)
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", patient, true)
				call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", patient, car, 20000, if free1 == false then 2 else 1, 1.0, 0)
				d.step, d.polls = "load", 0
				line("The crew is helping the patient into the ambulance.")
			end
		elseif d.step == "load" then
			local ok_in, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", patient, car)
			if (ok_in and seated == true) or d.polls >= LOAD_POLLS then
				local aboard = ok_in and seated == true
				if aboard then
					call("TASK::TASK_PAUSE", "h,i32->", patient, 600000)
					line("Patient aboard. The ambulance is leaving for hospital.")
				else
					call("TASK::CLEAR_PED_TASKS", "h,b->", patient, false)
					call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", patient, false)
					line("The patient is still on scene. Ambulance transport failed.")
				end
				unit_radio(d, "clear", nil)
				result(aboard)
				units.dismiss(u, if aboard then "patient aboard" else "patient could not board")
			end
		end
	end

	-- Officers acting on their own (user 2026-12-15): someone on the ground you leave is
	-- cuffed by the nearest officer and taken in by that unit; anyone the officers hurt or
	-- shoot is seen to (cuffed first if they were a threat), and an ambulance asked for.
	TK.aid_clips = Clips.new(call, log, Settings.backup_first_aid ~= false)
	TK.aid_dict, TK.aid_clip = vise.joaat(AID_DICT_NAME), vise.joaat("base")

	function TK.shot_by_ours(p: string): boolean
		for _, u in active do
			if u.kind == "backup" then
				for _, o in u.crew do
					if valid(o) then
						local ok, hit = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", "h,h,b,b->b", p, o, false, false)
						if ok and hit == true then
							return true
						end
					end
				end
			end
		end
		return false
	end

	function TK.ems_for(p: string): Units.Unit?
		for _, e in active do
			if e.kind == "ems" and e.data.patient == p and going(e) then
				return e
			end
		end
		return nil
	end

	-- After a fight: who the officers hurt (dead, or under HURT_HEALTH).
	function TK.shot_scan(me: string)
		-- (after a threat, or after you fired: live 2026-12-15 someone you shot was not looked
		-- at, only people the officers hurt)
		if Settings.backup_first_aid == false or polls - math.max(TK.fight_poll, TK.fired_poll) > SHOT_KEEP or polls % SHOT_SCAN ~= 0 then
			return
		end
		local sc = TK.stop_scene
		for _, p in people_near(me, SHOT_SCAN_M) do
			if down[p] == nil and not TK.tended[p] and not patients[p] and not taken[p] and ours(p) == nil
				and not pronounced[to_hex(p)] then
				local ok_d, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
				local is_dead = ok_d and dead == true
				if is_dead or health_share(p) < HURT_HEALTH then
					local by_ours = TK.shot_by_ours(p)
					local by_you = false
					if not by_ours then
						local ok_y, hit = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", "h,h,b,b->b", p, me, false, false)
						by_you = ok_y and hit == true
					end
					local _, cop = call("PED::_IS_PED_A_COP", "h->b", p)
					if (by_ours or by_you) and cop ~= true then
						local suspect = TK.ever_threat[p] == true or p == subject or p == stop_driver
							or (sc ~= nil and table.find(sc.people, p) ~= nil)
						down[p] = { at = polls, shot = true, cuff = suspect and not is_dead and not cuffed[p] }
						log(string.format("first aid: %s %s someone (%s)", if by_ours then "the officers" else "you",
							if is_dead then "killed" else "hurt", if suspect then "a suspect" else "not a suspect"))
					end
				end
			end
		end
	end

	-- First aid and the medics hold someone hurt where they are: no bleeding out under their
	-- hands (live 2026-12-15 a suspect you shot went from 14% to dead while an officer, then
	-- the medics, saw to them). ENTITY::SET_ENTITY_HEALTH is live (scene.luau's hurt victims).
	function TK.steady(p: string)
		if not alive(p) then
			return
		end
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", p)
		if not ok_h or type(h) ~= "number" then
			return
		end
		local held = TK.held[p]
		if held == nil or h > held then
			TK.held[p] = h
		elseif h < held then
			call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", p, held, EMPTY_HANDLE, false, false)
			if not TK.held_said then
				TK.held_said = true
				log(string.format("first aid: holding them at %d (they were bleeding: %d)", held, h))
			end
		end
	end

	function TK.td_end(td: any, why: string, again: boolean?)
		local k = table.find(takedowns, td)
		if k ~= nil then
			table.remove(takedowns, k)
		end
		if why == "first aid over" and td.p == ctx.player_ped() then
			officer_down_aided = true -- officer down (down.luau): you get up patched
		end
		if td.kneel and valid(td.o) then
			TK.aid_clips.stop(td.o, TK.aid_dict, TK.aid_clip)
		end
		if type(td.u.data.tasks) == "table" then
			td.u.data.tasks[td.i] = {}
		end
		if not again then
			TK.tended[td.p] = true
			down[td.p] = nil
		end
		log(string.format("takedown %s officer %d: %s", td.u.name, td.i, why))
	end

	-- The kneel by them, given again each time it ends.
	function TK.kneel(td: any)
		local o, p = td.o, td.p
		if TK.aid_clips.ready(TK.aid_dict, true) ~= "ready" or TK.aid_clips.playing(o, TK.aid_dict, TK.aid_clip) then
			return
		end
		local at = TK.aid_clips.place(o)
		local px, py = position(p)
		if at == nil or px == nil or py == nil then
			return
		end
		local dx, dy = px - at.x, py - at.y
		if math.sqrt(dx * dx + dy * dy) > 0.1 then
			at.deg = math.deg(math.atan2(-dx, dy)) % 360 -- facing them (forward is -sin, cos)
		end
		if TK.aid_clips.play(o, TK.aid_dict, TK.aid_clip, AID_ONCE, at) and not td.kneel then
			td.kneel = true
			log(string.format("takedown %s officer %d: kneeling by them", td.u.name, td.i))
		end
	end

	function TK.aid_start(td: any, me: string)
		local p = td.p
		td.step, td.polls = "aid", 0
		local dead = not alive(p)
		line(td.u.name .. (if dead then " is checking them for a pulse." else " is giving first aid."))
		speak(td.o, "aid", true, td.woman)
		local asked = false
		if not patients[p] and not pronounced[to_hex(p)] and TK.ems_for(p) == nil then
			asked = request(me, "ems", not dead, p, nil, true)
		end
		log(string.format("takedown %s officer %d: first aid (%s, health %d%%%s)", td.u.name, td.i, if dead then "dead" else "alive",
			math.floor(health_share(p) * 100), if asked then "; asked for an ambulance" else ""))
	end

	-- Someone put down by an officer who is up and off again: how far from where they went
	-- down, or nil (still there, or no spot known).
	function TK.gone_off(p: string, px: number?, py: number?): number?
		local sp = TK.spots[p]
		if sp == nil or px == nil or py == nil then
			return nil
		end
		local moved = dist(sp.x, sp.y, px, py)
		local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", p)
		if moved > WALK_OFF_M or (type(v) == "number" and v > RUN_V and moved > 3.0) then
			return moved
		end
		return nil
	end
	function TK.up_again(p: string, moved: number)
		down[p] = nil
		TK.spots[p] = nil
		runners[p] = polls
		for j = #takedowns, 1, -1 do
			if takedowns[j].p == p then
				TK.td_end(takedowns[j], "they're off", true)
			end
		end
		log(string.format("someone put down is up and off again (%.0f m from where they went down)", moved))
		line("They're up and running! Your units are after them.")
	end

	-- Someone down and left long enough, with a free officer on foot near: one a poll.
	function TK.td_start(me: string)
		if pursuit then
			return
		end
		for _, q in threat.list do
			if threat.by[q].down_at == nil then
				return -- a threat still up: that first
			end
		end
		local mx, my = position(me)
		for p, dn in down do
			local busy = false
			for _, td in takedowns do
				busy = busy or td.p == p
			end
			if busy then
				continue
			end
			if not valid(p) or TK.tended[p] or taken[p] or in_car[p] or polls - dn.at > TAKE_FORGET then
				down[p] = nil
				continue
			end
			local dead = not alive(p)
			if dead and not dn.shot then
				down[p] = nil
				continue
			end
			if dn.cuff and cuffed[p] then
				dn.cuff = false
				if not dn.shot and not dn.take then
					down[p] = nil
					continue
				end
			end
			if p == subject and (how == "fight" or how == "flee") then
				continue -- still at it
			end
			if ((dn.cuff or dn.take) and Settings.backup_takedown == false) or (dn.shot and not dn.cuff and Settings.backup_first_aid == false) then
				continue
			end
			local px, py = position(p)
			if px == nil or py == nil then
				continue
			end
			-- An officer's own catch (tackled, tased) is theirs to cuff even with you beside them
			-- (2026-12-18, user: units "never cuffed the suspect when he ran and stopped").
			local theirs = TK.keepers[p] ~= nil and alive(TK.keepers[p])
			if not dn.shot and not theirs and mx ~= nil and my ~= nil and dist(mx, my, px, py) <= TAKE_YOU_M then
				dn.at = polls -- you're with them (not someone hurt: an officer comes at once)
				continue
			end
			if polls - dn.at < (if dn.shot then TAKE_SHOT_POLLS else TAKE_POLLS) then
				continue
			end
			if TK.on and dn.cuff and not dn.shot and not dn.take then
				continue -- (the officers' brain sends someone to cuff them: TK.cuff_go)
			end
			-- The nearest free officer on foot.
			local best_u: Units.Unit?, best_i, best_d = nil, 0, TAKE_OFFICER_M
			for _, u in active do
				if u.kind == "backup" and u.phase == "there" and u.data.prisoner == nil and u.polls >= 10 then
					for i, o in u.crew do
						if alive(o) and not TK.td_officer(o) then
							local ok_v, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", o, false, true, false)
							local ox, oy = position(o)
							if not (ok_v and riding == true) and ox ~= nil and oy ~= nil then
								local d = dist(ox, oy, px, py)
								if d < best_d then
									best_u, best_i, best_d = u, i, d
								end
							end
						end
					end
				end
			end
			if best_u == nil then
				continue
			end
			local u = best_u :: Units.Unit
			local o = u.crew[best_i]
			local td = { p = p, u = u, i = best_i, o = o, step = "go", polls = 0, cuff = dn.cuff, shot = dn.shot, take = dn.take == true,
				woman = WOMEN[string.upper(u.crew_models[best_i])], kneel = false }
			table.insert(takedowns, td)
			put_away(o)
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, p, -1, 0.8, if best_d > 8 then 2.0 else 1.0)
			speak(o, if dn.cuff then "guard" else "aid", true, td.woman)
			line(u.name .. (if dn.cuff then " is moving in to cuff them." elseif dn.take then " is taking them in." elseif dead then " is checking on them."
				else " is going to give first aid."))
			log(string.format("takedown %s officer %d: going to someone %s (%.0f m; %s%s)", u.name, best_i,
				if dn.shot then "they hurt" else "on the ground", best_d, if dn.cuff then "to cuff" elseif dn.take then "to take in" else "first aid",
				if dead then ", dead" else ""))
			return
		end
	end

	-- Anyone from the car a chase stopped at still to deal with (loose, or in cuffs and not
	-- yet taken in).
	function TK.scene_left(): boolean
		local sc = TK.stop_scene
		if sc == nil then
			return false
		end
		for _, p in sc.people do
			if valid(p) and alive(p) and not taken[p] and not in_car[p] and (not cuffed[p] or TK.by_officer[p] or down[p] ~= nil) then
				return true
			end
		end
		return false
	end
	-- The traffic at the car a chase stopped (scene_traffic.luau): held back while you or the
	-- units are at it; over when it's gone or moved off, everyone's left, or a chase is on.
	TK.traffic = SceneTraffic.new({ call = call, log = log, vise = vise, position = position,
		aside = Settings.scene_traffic_aside ~= false,
		skip = function(car: string): boolean
			for _, u in active do
				if u.car == car then
					return true
				end
			end
			return false
		end })
	function TK.traffic_poll(me: string)
		local ts = TK.tscene
		if ts == nil then
			return
		end
		ts.polls += 1
		local car = ts.car
		local cx, cy = nil, nil
		if valid(car) then
			cx, cy = position(car)
		end
		local over: string? = nil
		if cx == nil or cy == nil then
			over = "the stopped car is gone"
		elseif dist(cx, cy, ts.x, ts.y) > TRAFFIC_MOVED_M then
			over = "the stopped car moved off"
		elseif ts.polls > TRAFFIC_MAX_POLLS then
			over = "15 minutes"
		else
			-- You near it, or a unit there or on its way to it (the first 30 s: units still coming).
			local mx, my = position(me)
			local anyone = ts.polls <= TRAFFIC_GRACE or (mx ~= nil and my ~= nil and dist(mx, my, cx, cy) <= TRAFFIC_AWAY_M)
			for _, u in active do
				if going(u) and valid(u.car) then
					local ux, uy = position(u.car)
					anyone = anyone or u.data.to_runner == true or u.data.at_runner == true
						or (ux ~= nil and uy ~= nil and dist(ux, uy, cx, cy) <= TRAFFIC_AWAY_M)
				end
			end
			if not anyone then
				over = "everyone has left it"
			end
		end
		if over ~= nil then
			TK.tscene = nil
			TK.traffic.clear(over)
			log("scene traffic: over (" .. over .. ")")
			return
		end
		-- What stands in the road there: the stopped car (first), the units' cars, yours.
		local blockers: { string } = { car }
		for _, u in active do
			if valid(u.car) and u.phase == "there" then
				local ux, uy = position(u.car)
				if ux ~= nil and uy ~= nil and dist(ux, uy, cx :: number, cy :: number) <= TRAFFIC_AWAY_M then
					table.insert(blockers, u.car)
				end
			end
		end
		if ts.yours ~= nil and valid(ts.yours) then
			table.insert(blockers, ts.yours)
		end
		TK.traffic.poll(me, blockers)
	end

	-- After a chase stopped the car: everyone who was in it. Runners are run down
	-- (officer_tasks); with you not at the stop for STOP_TAKE_POLLS the officers take it over:
	-- the loudspeaker commands of a high-risk stop, out of the car, down, cuffed and taken in
	-- (takedown_poll). You near one of them: it's your stop again.
	-- The officers have the stopped car's people (police_duty keeps an ordered one ordered,
	-- not let go when you're far: live 2026-12-15 the driver knelt for the officers and was
	-- let go at once, as you were 30 m off, and walked away).
	function TK.hold_people(sc: any, on: boolean)
		for _, p in sc.people do
			if valid(p) then
				vise.events.emit("police.officer_holds", { person = to_hex(p), on = on })
			end
			if not on then
				TK.spots[p] = nil
			end
		end
	end

	function TK.stop_poll(me: string)
		local sc = TK.stop_scene
		if sc == nil or pursuit then
			return
		end
		sc.polls += 1
		local officer: string?, unit: Units.Unit?, oi = nil, nil, 0
		local any_going = false
		for _, u in active do
			if u.kind == "backup" and going(u) then
				any_going = true
				if u.phase == "there" and u.data.prisoner == nil and officer == nil then
					for i, o in u.crew do
						if officer == nil and alive(o) and not TK.td_officer(o) then
							officer, unit, oi = o, u, i
						end
					end
				end
			end
		end
		if not any_going or sc.polls > STOP_KEEP or #sc.people == 0 then
			log(string.format("the stopped car: over (%s)", if not any_going then "no units left"
				elseif #sc.people == 0 then "nobody left to deal with" else "10 minutes"))
			TK.hold_people(sc, false)
			TK.stop_scene = nil
			table.clear(runners)
			return
		end
		local mx, my = position(me)
		local near_you = false
		for k = #sc.people, 1, -1 do
			local p = sc.people[k]
			if not valid(p) or taken[p] or in_car[p] then
				table.remove(sc.people, k)
				runners[p] = nil
				continue
			end
			if not alive(p) then
				runners[p] = nil -- (shot_scan sees to them)
				continue
			end
			local px, py = position(p)
			if mx ~= nil and my ~= nil and px ~= nil and py ~= nil and dist(mx, my, px, py) <= STOP_ACT_M then
				near_you = true
			end
			local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p, false, true, false)
			if riding ~= true and not cuffed[p] then
				local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", p)
				local dn = down[p]
				-- How far they are from where they were put down (to be cuffed).
				local sp = TK.spots[p]
				local moved = if sp ~= nil and px ~= nil and py ~= nil then dist(sp.x, sp.y, px, py) else 0
				local off = runners[p] == nil and dn ~= nil and not dn.shot and (moved > WALK_OFF_M
					or (type(v) == "number" and v > RUN_V and moved > 3.0))
				if runners[p] == nil and type(v) == "number" and v > RUN_V and (dn == nil or dn.shot) or off then
					runners[p] = polls
					down[p] = nil
					TK.spots[p] = nil
					for j = #takedowns, 1, -1 do
						if takedowns[j].p == p then
							TK.td_end(takedowns[j], "they're off", true)
						end
					end
					local who_s = if p == sc.driver then "The driver" else "A passenger"
					if off and not (type(v) == "number" and v > RUN_V) then
						log(string.format("the stopped car: someone is walking off (%.0f m from where they were put down)", moved))
						line(who_s .. " is walking off! Your units are after them.")
					else
						log(string.format("the stopped car: someone is running from it (%.1f m/s)", v))
						line(who_s .. " is running! Your units are after them.")
					end
				elseif runners[p] ~= nil then
					-- Got away: far from every officer.
					local near = false
					for _, u in active do
						if u.kind == "backup" and u.phase == "there" and px ~= nil and py ~= nil then
							for _, o in u.crew do
								local ox, oy = position(o)
								near = near or (ox ~= nil and oy ~= nil and dist(ox, oy, px, py) <= RUN_LOST_M)
							end
						end
					end
					if not near then
						runners[p] = nil
						table.remove(sc.people, k)
						log("the stopped car: a runner got away")
						line("They got away from your units.")
					end
				end
			end
		end
		if near_you then
			sc.idle = 0
		else
			sc.idle += 1
		end
		if sc.idle < STOP_TAKE_POLLS or officer == nil or Settings.backup_takedown == false then
			return
		end
		for _, q in threat.list do
			if threat.by[q].down_at == nil then
				return -- a threat still up: that first
			end
		end
		local u = unit :: Units.Unit
		local woman = WOMEN[string.upper(u.crew_models[oi])]
		-- One officer gives the commands for the whole stop.
		if sc.voice ~= nil and (not alive(sc.voice) or TK.td_officer(sc.voice)) then
			sc.voice = nil
		end
		if sc.voice == nil then
			sc.voice, sc.voice_name = officer, u.name
		end
		if not sc.took then
			sc.took = true
			TK.hold_people(sc, true)
			line(u.name .. " is taking over the stop.")
			log(string.format("the stopped car: you've left it %d s: the officers take it over (%d to deal with)", sc.idle // 2, #sc.people))
		end
		for _, p in sc.people do
			if not alive(p) or runners[p] ~= nil then
				continue
			end
			local busy = false
			for _, td in takedowns do
				busy = busy or td.p == p
			end
			local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p, false, true, false)
			-- A high-risk stop under way: its loudspeaker commands, not a walk up (20 s with
			-- no command to give: out of the car the usual way).
			if p == sc.driver and sc.hr_rows then
				sc.hr_wait = if sc.hr_next then 0 else sc.hr_wait + 1
			end
			local hr_on = p == sc.driver and sc.hr_rows == true and sc.hr_wait < HR_WAIT_POLLS
			if busy then
				continue
			elseif hr_on and not cuffed[p] then
				-- They give its commands, one at a time (waiting while the last one's done).
				if sc.hr_next and polls >= sc.next_press then
					sc.next_press = polls + HR_PRESS_GAP
					TK.our_pick = true
					vise.events.emit("police.traffic_pick", { person = to_hex(p), button = "hr_next", by = to_hex(sc.voice),
						by_name = sc.voice_name })
					TK.our_pick = false
					log("the stopped car: the officers give the next loudspeaker command")
				end
			elseif riding == true and not cuffed[p] then
				if polls - (sc.asked[p] or -OUT_AGAIN) >= OUT_AGAIN then
					sc.asked[p] = polls
					if p == sc.driver then
						TK.our_pick = true -- (traffic.luau's own "out": its stop knows they're getting out)
						vise.events.emit("police.traffic_pick", { person = to_hex(p), button = "out" })
						TK.our_pick = false
					end
					call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", p, 0, 0)
					speak(officer, "out", true, woman)
					log(string.format("the stopped car: %s told out of the car", if p == sc.driver then "the driver" else "a passenger"))
				end
			elseif riding ~= true and not cuffed[p] and down[p] == nil then
				-- Out: down on the ground (a passenger; the driver is the stop's), cuffed shortly.
				if p ~= sc.driver then
					call("TASK::CLEAR_PED_TASKS", "h,b->", p, false)
					call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", p, officer, 5, false, false, false, false, false)
				end
				local hurt = health_share(p) < HURT_HEALTH
				down[p] = { at = if hurt then polls - TAKE_SHOT_POLLS else polls - TAKE_POLLS + 4, shot = hurt, cuff = true }
				local qx, qy = position(p)
				if qx ~= nil and qy ~= nil then
					TK.spots[p] = { x = qx, y = qy }
				end
				log(string.format("the stopped car: %s is out; to be cuffed%s", if p == sc.driver then "the driver" else "a passenger",
					if hurt then " (hurt: at once)" else ""))
			elseif cuffed[p] and down[p] == nil and not taken[p] then
				-- In cuffs and left: taken in.
				down[p] = { at = polls - TAKE_POLLS + 2, shot = false, cuff = false, take = true }
				log("the stopped car: someone in cuffs left there; to be taken in")
			end
		end
	end

	function TK.takedown_poll(me: string)
		TK.shot_scan(me)
		-- Runners with no stopped car (someone put down who got up again after it was over):
		-- let be once cuffed, gone, or no officer is within RUN_LOST_M.
		if TK.stop_scene == nil and next(runners) ~= nil then
			for p in runners do
				local keep = valid(p) and alive(p) and not cuffed[p] and not taken[p]
				if keep then
					local px, py = position(p)
					local near = false
					for _, u in active do
						if u.kind == "backup" and u.phase == "there" and px ~= nil and py ~= nil then
							for _, o in u.crew do
								local ox, oy = position(o)
								near = near or (ox ~= nil and oy ~= nil and dist(ox, oy, px, py) <= RUN_LOST_M)
							end
						end
					end
					if not near then
						keep = false
						log("a runner got away from your units")
						line("They got away from your units.")
					end
				end
				if not keep then
					runners[p] = nil
				end
			end
		end
		for k = #takedowns, 1, -1 do
			local td = takedowns[k]
			local p, u, o = td.p, td.u :: Units.Unit, td.o
			td.polls += 1
			if u.phase ~= "there" or not alive(o) or (u.data.prisoner ~= nil and u.data.prisoner ~= p) then
				TK.td_end(td, "the officer can't go on", true)
				continue
			end
			if not valid(p) then
				TK.td_end(td, "they're gone")
				continue
			end
			local px, py = position(p)
			local ox, oy = position(o)
			local d = if px ~= nil and py ~= nil and ox ~= nil and oy ~= nil then dist(ox, oy, px, py) else math.huge
			if td.step == "go" then
				local t = threat.by[p]
				local mx, my = position(me)
				if t ~= nil and t.down_at == nil then
					TK.td_end(td, "a threat again", true)
				elseif pursuit then
					TK.td_end(td, "a chase is on", true)
				elseif not td.shot and not alive(p) then
					TK.td_end(td, "they died")
				elseif td.cuff and not td.shot and TK.gone_off(p, px, py) ~= nil then
					TK.up_again(p, TK.gone_off(p, px, py) or 0) -- (ends this takedown too)
				elseif td.cuff and cuffed[p] then
					td.cuff = false -- you cuffed them
					if not td.shot then
						TK.td_end(td, "you cuffed them")
					end
				-- (Not once you've handed them over: seen live 2026-12-17, the officer walked up,
				-- stopped because you stood by, was told to cuff again, 25 times over.)
				-- (An officer who decided to cuff someone does it, wherever you are (user 2026-12-17:
				-- "if an officer makes the decision to cuff he should do it regardless"); you
				-- cuffing them first ends it above.)
				elseif d <= (if td.cuff then TAKE_REACH_M else AID_REACH_M) then
					if td.take and not td.cuff then
						td.step, td.polls = "hand", 0
					elseif td.cuff and alive(p) then
						td.step, td.polls = "cuff", 0
						vise.events.emit("police.arrest", { person = to_hex(p), by = to_hex(o) })
						speak(o, "caught", true, td.woman)
						log(string.format("takedown %s officer %d: cuffing them", u.name, td.i))
					else
						TK.aid_start(td, me)
					end
				elseif td.polls >= TAKE_GO_POLLS then
					TK.td_end(td, string.format("couldn't get to them (%.0f m)", d))
				elseif td.polls % 6 == 0 then
					call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", o, p, -1, 0.8, if d > 8 then 2.0 else 1.0)
				end
			elseif td.step == "cuff" then
				local ok_c, on = call("TASK::IS_PED_CUFFED", "h->b", p)
				if ok_c and on == true then
					threat_drop(p, "cuffed by an officer")
					radio(nil, "arrest")
					line(u.name .. ": one in custody.")
					log(string.format("takedown %s officer %d: in cuffs (health %d%%)", u.name, td.i, math.floor(health_share(p) * 100)))
					if Settings.backup_first_aid ~= false and (td.shot or health_share(p) < HURT_HEALTH) then
						TK.aid_start(td, me)
					else
						td.step, td.polls = "hand", 0
					end
				elseif (td.polls >= 3 and not cuffed[p]) or td.polls >= TAKE_CUFF_POLLS or not alive(p) then
					TK.td_end(td, "the cuffs didn't go on")
				end
			elseif td.step == "aid" then
				TK.steady(p)
				local ems = TK.ems_for(p)
				if d > AID_AWAY_M then
					TK.td_end(td, string.format("they were moved (%.1f m)", d))
				elseif ems ~= nil and ems.data.step ~= "go" then
					-- The medics are with them: the officer steps back.
					if td.kneel then
						TK.aid_clips.stop(o, TK.aid_dict, TK.aid_clip)
						td.kneel = false
					end
					line(u.name .. " hands over to the medics.")
					if cuffed[p] then
						td.step, td.polls = "medics", 0
					else
						TK.td_end(td, "the medics have them")
					end
				elseif ((ems == nil or p == me) and td.polls >= AID_POLLS) or td.polls >= AID_MAX_POLLS then
					if td.kneel then
						TK.aid_clips.stop(o, TK.aid_dict, TK.aid_clip)
						td.kneel = false
					end
					if cuffed[p] and alive(p) then
						td.step, td.polls = "hand", 0
					else
						line(u.name .. (if alive(p) then " has done what they can." else ": no pulse."))
						TK.td_end(td, "first aid over")
					end
				else
					TK.kneel(td)
				end
			elseif td.step == "medics" then
				TK.steady(p)
				local ems = TK.ems_for(p)
				if ems == nil or ems.data.patient_result or td.polls >= AID_MAX_POLLS then
					td.step, td.polls = "hand", 0
				end
			elseif td.step == "hand" then
				local other = false
				for _, x in takedowns do
					other = other or (x ~= td and x.u == u)
				end
				if not alive(p) then
					TK.td_end(td, "they died")
				elseif not cuffed[p] or taken[p] then
					TK.td_end(td, "not ours to take in")
				elseif other and td.polls < 60 then
					continue -- the unit's other officer is still at work
				elseif u.data.prisoner ~= nil and td.polls < 240 then
					continue -- the unit is putting someone else in its car: this one next
				elseif Settings.backup_take_prisoner ~= false and not u.data.tactical and not u.data.no_transport and #u.seats <= 2
					and u.data.prisoner == nil then
					u.data.prisoner, u.data.step, u.data.polls = p, "fetch", 0
					taken[p] = true
					line(u.name .. " is taking them in.")
					speak(o, "take", true, td.woman)
					TK.td_end(td, "their unit takes them in")
				else
					line(u.name .. " has them in cuffs. Radio a transport unit to take them in.")
					TK.td_end(td, "in cuffs; their unit can't take them")
				end
			end
		end
		if Settings.backup_takedown ~= false or Settings.backup_first_aid ~= false then
			TK.td_start(me)
		end
	end

	-- The line that counts the nearest unit on its way down (sent every
	-- second while one is: the game's tip box keeps a line that's still sent).
	local function countdown()
		local best: Units.Unit? = nil
		local n = 0
		for _, u in active do
			if going(u) and u.phase ~= "there" and units.status(u) ~= "overhead" then
				n += 1
				if best == nil or units.eta(u) < units.eta(best) then
					best = u
				end
			end
		end
		if best == nil or polls % 2 ~= 0 then
			return
		end
		local text = string.format("%s %s: %d m, about %d s.", best.name, units.status(best), math.floor(best.dist), units.eta(best))
		if n > 1 then
			text ..= string.format(" %d more on the way.", n - 1)
		end
		ctx.line(text, true)
		eta_poll = polls
	end

	-- Someone in your custody: their health each poll; a drop, or their death
	-- with what the game says did it, goes to the log.
	local function custody_poll(me: string)
		for p in cuffed do
			if not valid(p) then
				cuffed[p], custody[p] = nil, nil
				continue
			end
			local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", p)
			local ok_d, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
			if not ok_h or type(h) ~= "number" then
				continue
			end
			local c = custody[p]
			if c == nil then
				custody[p] = { health = h, dead = ok_d and dead == true }
				continue
			end
			local died = ok_d and dead == true and not c.dead
			if h < c.health or died then
				local _, by_car = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ANY_VEHICLE", "h->b", p)
				local _, by_ped = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ANY_PED", "h->b", p)
				local px, py = position(p)
				local mx, my = position(me)
				local away = if px ~= nil and py ~= nil and mx ~= nil and my ~= nil then dist(px, py, mx, my) else -1
				-- The nearest of our units' cars, and how fast it was going.
				local near_name, near_m, near_v = "none", -1.0, 0.0
				for _, u in units.all() do
					if valid(u.car) and px ~= nil and py ~= nil then
						local cx, cy = position(u.car :: string)
						if cx ~= nil and cy ~= nil and (near_m < 0 or dist(cx, cy, px, py) < near_m) then
							near_name, near_m, near_v = u.name, dist(cx, cy, px, py), u.speed
						end
					end
				end
				local text = string.format("custody: someone in cuffs %s: health %d -> %d, %.0f m from you%s; the game says hurt by a vehicle %s, by a person %s; nearest unit car: %s (%.0f m, %.1f m/s)",
					if died then "DIED" else "was hurt", c.health, h, away, if in_car[p] then ", in your car" else "",
					tostring(by_car), tostring(by_ped), near_name, near_m, near_v)
				if died then
					local _, cause = call("PED::GET_PED_CAUSE_OF_DEATH", "h->u32", p)
					local ok_s, source = call("PED::GET_PED_SOURCE_OF_DEATH", "h->h", p)
					local from = "nothing the game names"
					if ok_s and valid(source) then
						local _, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", source)
						from = if source == me then "you" else (ours(source) or "something else") .. " (model " .. tostring(model) .. ")"
					end
					text ..= string.format("; cause 0x%08X; killed by %s", if type(cause) == "number" then cause else 0, from)
				end
				log(text)
			end
			c.health, c.dead = h, ok_d and dead == true
		end
	end

	local b = {}

	function b.is_partner(person: string): boolean
		return partner ~= nil and partner.owns(person)
	end

	function b.unload()
		if partner then partner.clear("reload") end
	end

	-- police.duty: on or off.
	function b.duty(now: boolean)
		if now and not on_duty then
			table.clear(transmissions)
			transmission_id = 0
			available_for_calls = true
		end
		if on_duty and not now then
			if partner then partner.clear("off duty") end
			menu.close("off duty")
			want_page = nil
			spikes.clear("off duty")
			roadblock.clear("off duty")
			TK.tscene = nil
			TK.traffic.clear("off duty")
			k9.clear("off duty")
			if officer_down ~= nil then officer_down.reset(ctx.player_ped()) end
			officer_down_ms = nil
			for _, unit in active do
				if unit.kind == "recovery" then recovery.cancel(unit) end
			end
			recovery.reset()
			table.clear(pronounced)
			units.clear("off duty")
			subject, how, pursuit, high_risk = nil, "none", false, false
			call_on, raid_id, raid_units_sent = nil, nil, false
			table.clear(raid_targets)
			units.chase(nil)
			threat.by, threat.list, threat.engaged = {}, {}, false
		end
		on_duty = now
	if not now then
		parking_target, parking_model = nil, nil
	end
	end

	-- Is the countdown line up? (Dispatch keeps its own distance line back meanwhile.)
	function b.counting(): boolean
		return polls - eta_poll <= 3
	end

	-- Every tick (from Dispatch's tick).
	local function tick_body(now: number?)
		ticks += 1
		if first_tick then
			first_tick = false
			list.reset() -- a game list left up by the last load
			panel.reset()
		end
		if partner and ticks % POLL_TICKS == POLL_OFFSET then partner.finish_exit() end
		if not on_duty then
			return
		end
		local me = ctx.player_ped()
		if partner and partner.active() then partner.tick(me, now or ticks * 33) end
		if me == nil then
			return
		end
		if Settings.officer_down ~= false then
			if officer_down == nil then
				officer_down = Down.new({ call = call, log = log, vise = vise,
					line = function(text: string) line(text) end,
					notify = function(title: string, body: string, short: string?)
						vise.events.emit("police.notify", { title = title, body = body, kind = "call", short = short })
					end,
					radio = function(say: string) radio(nil, say) end,
					request = function(who: string, kind: string, code3: boolean, person: string?): boolean
						return request(who, kind, code3, person)
					end,
					-- You down and hurt: the nearest officer on scene comes for first aid (TK.td_start).
					first_aid = function(who: string)
						TK.tended[who] = nil -- the last time you were down doesn't count
						if down[who] == nil then
							down[who] = { at = polls - TAKE_SHOT_POLLS, shot = true, cuff = false }
						end
					end,
					-- You're up again: nobody comes for first aid any more.
					clear_aid = function(who: string)
						down[who] = nil
						for _, td in table.clone(takedowns) do
							if td.p == who then
								TK.td_end(td, "you're back on your feet")
							end
						end
					end,
					aided = function(): boolean
						local was = officer_down_aided
						officer_down_aided = false
						return was
					end,
				})
			end
			local t = now or ticks * 33
			officer_down.tick(me, t, if officer_down_ms ~= nil then math.clamp(t - officer_down_ms, 0, 500) else 0)
			officer_down_ms = t
		end
		local ask = asked
		if ask ~= nil then
			asked = nil
			log("backup asked for by another part: " .. ask.kind)
			if ask.kind == "cancel_all" then
				cancel_all()
			elseif ask.kind == "patrol" and ask.radar and ask.person ~= nil then
				radar_request_target = ask.person
				request(me, ask.kind, ask.code3, ask.person)
				radar_request_target = nil
			elseif ask.kind == "raid_response" then
				request_raid_response(me)
			elseif ask.kind == "k9_sniff" or ask.kind == "k9_send" or ask.kind == "k9_search" then
				k9_do(ask.kind)
			elseif ask.kind == "checkpoint" then
				vise.events.emit("police.checkpoint", { on = ask.on ~= false })
			elseif KINDS[ask.kind] ~= nil then
				local sent = request(me, ask.kind, ask.code3, ask.person)
				if not sent and ask.kind == "ems" and valid(ask.person) and not patients[ask.person] then
					vise.events.emit("police.service_result", { kind = "ems", target = to_hex(ask.person), success = false })
				end
			end
		end
		if not computer_open and not taps.holding() then
			local ok_v, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, true, false)
			if ok_v and riding == true then
				for _, h in PAD_BLOCK do
					call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", PLAYER_CONTROL, h, false)
				end
			end
		end
		read_answer()
		read_button(me)
		menu_tick(me)
		spikes.tick()
		units.boost_tick()
		TK.lap("partner, officer down, buttons, menu")
		if ticks % POLL_TICKS ~= POLL_OFFSET then
			return
		end
		polls += 1
		-- The air unit's target: the chase car, someone running from a stop, else a threat.
		if polls % 4 == 0 then
			local at: string? = units.chase_car()
			if at == nil then
				for r in runners do
					if alive(r) then at = r break end
				end
			end
			if at == nil then
				for _, p in threat.list do
					if alive(p) then at = p break end
				end
			end
			units.set_air_target(at)
		end
		units.poll(me)
		TK.lap("units (driving, arriving)")
		spikes.poll()
		roadblock.poll()
		k9.poll(me)
		custody_poll(me)
		TK.lap("spikes, roadblock, K9, custody")
		-- Tips, once per load each.
		if subject ~= nil then
			if how == "cuffed" then
				hint("transport", "The radio has a transport unit to take them in: " .. KEY_WORDS .. ".")
			elseif how == "flee" or how == "fight" then
				hint("backup", "Radio for backup: " .. KEY_WORDS .. ".")
			end
			if (how == "fight" or how == "caught") and alive(subject) and health_share(subject :: string) < HURT_HEALTH then
				hint("ems", "They're hurt. The radio has an ambulance: " .. KEY_WORDS .. ".")
			end
		end
		local s = if #active > 0 then units.you(me) else nil
		-- Threats are looked for while a backup unit is with you or on its way.
		local backed = false
		for _, u in active do
			backed = backed or (u.kind == "backup" and going(u))
		end
		if not backed and on_duty and Settings.backup_auto_shots ~= false and polls % 4 == 0
			and polls - (TK.auto_shots_at or -AUTO_SHOTS_GAP) >= AUTO_SHOTS_GAP then
			-- Shots near you and nobody coming: a patrol unit Code 3 on its own.
			for _, p in people_near(me, AUTO_SHOTS_M) do
				local _, shooting = call("PED::IS_PED_SHOOTING", "h->b", p)
				if shooting ~= true then
					-- (live 2026-12-16 an armed attacker set on you never fired for a minute)
					local _, on_you = call("PED::IS_PED_IN_COMBAT", "h,h->b", p, me)
					if on_you == true then
						local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", p, GUN)
						shooting = armed == true
					end
				end
				if shooting == true and threat_ok(p) then
					TK.auto_shots_at = polls
					local where = from_you(me, p)
					line("Dispatch: Armed suspect on you" .. (if where ~= nil then " (" .. where .. ")" else "") .. ". A unit is coming Code 3.")
					log("backup: an armed attacker near you and no backup: a patrol unit Code 3 on its own")
					request(me, "patrol", true, nil, nil, true)
					break
				end
			end
		end
		if backed then
			threat_look(me)
		elseif #threat.list > 0 then
			for i = #threat.list, 1, -1 do
				threat_drop(threat.list[i], "no backup left")
			end
			threat.engaged = false
		end
		TK.lap("threat look")
		after_chase_poll()
		TK.stop_poll(me)
		TK.traffic_poll(me)
		TK.lap("chase stop, scene traffic")
		TK.takedown_poll(me)
		TK.lap("takedowns, first aid")
		TK.brain_ms = 0
		for i = #active, 1, -1 do
			local u = active[i]
			local radar_driver = u.data.radar_driver
			if u.phase == "there" and radar_driver ~= nil and alive(radar_driver) and alive(u.crew[1])
				and (u.data.radar_retry or 0) <= polls then
				u.data.radar_retry = polls + 10
				local x, y = position(radar_driver)
				local ox, oy = position(u.crew[1])
				if x ~= nil and y ~= nil and ox ~= nil and oy ~= nil and dist(x, y, ox, oy) <= 10 then
					vise.events.emit("police.radar_unit_ready", { person = to_hex(radar_driver) })
				end
			end
			if u.kind == "backup" and u.data.prisoner == nil then
				backup_poll(u, me, s)
			elseif u.kind == "roadblock" then
				roadblock_unit_poll(u)
			elseif u.kind == "spikes" then
				spikes_unit_poll(u)
			elseif u.kind == "k9" then
				k9_unit_poll(u, me)
			elseif u.kind == "transport" or u.kind == "backup" then
				transport_poll(u, me)
			elseif u.kind == "crew" and u.phase == "there" then
				local data, car = u.data, u.car
				if not valid(car) then
					units.dismiss(u, "the crew vehicle is gone")
				elseif data.handoff == "waiting" then
					local ok, occupant = call("0x8F49AC9944BF22DD", "h,i32->h", car, -1)
					-- Ready only once the car is yours to drive (owned, no hotwiring, no keys);
					-- a setup call that fails is tried again at the next poll.
					local seat_free = ok and (not valid(occupant) or occupant == me)
					local set_up = seat_free
						and call("VEHICLE::SET_VEHICLE_HAS_BEEN_OWNED_BY_PLAYER", "h,b->", car, true)
						and call("VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED", "h,b->", car, false)
						and call("VEHICLE::_SET_VEHICLE_NEEDS_KEYS", "h,b->", car, false)
					if set_up then
						data.handoff = "ready"
						vise.events.emit("lightbar.emergency_vehicle", { car = to_hex(car :: string) })
						line("Driver seat is yours. The response crew stays aboard.")
					else
						data.handoff_poll += 1
						if data.handoff_poll >= 16 then
							data.handoff = nil
							line(if seat_free then "Dispatch could not hand the vehicle over to you. Try the handoff again."
								else "Dispatch could not confirm a free driver seat. Try the handoff again.")
						end
					end
				end
			elseif u.kind == "recovery" then
				if u.phase == "there" and not u.data.arrived then on_scene(u, u.name .. " on scene.") end
				recovery.poll(u)
			elseif u.kind == "ems" then
				ems_poll(u, me)
			elseif u.kind == "fire" and u.phase == "there" then
				local data = u.data
				data.fire_polls = (data.fire_polls or 0) + 1
				local site = data.fire_site
				if data.fire_polls == 6 then
					local ok, count = call("FIRE::GET_NUMBER_OF_FIRES_IN_RANGE", "v3,f32->i32", site.x, site.y, site.z, 18.0)
					data.fire_count = if ok and type(count) == "number" then count else nil
					if data.fire_count ~= nil and data.fire_count > 0 then
						call("FIRE::STOP_FIRE_IN_RANGE", "v3,f32->", site.x, site.y, site.z, 18.0)
					end
				elseif data.fire_polls >= 8 then
					local ok, count = call("FIRE::GET_NUMBER_OF_FIRES_IN_RANGE", "v3,f32->i32", site.x, site.y, site.z, 18.0)
					local report = if not ok or type(count) ~= "number" or data.fire_count == nil then "couldn't confirm the fire status."
						elseif count > 0 then "reports active fire remaining at the scene."
						elseif data.fire_count > 0 then "confirms the fire is out."
						else "reports no active fire at the scene."
					line(u.name .. " " .. report)
					units.dismiss(u, "fire assessment complete")
				end
			elseif u.kind == "air" and raid_id == nil and not pursuit and call_on == nil and next(runners) == nil
				and #threat.list == 0 then
				u.data.idle = (u.data.idle or 0) + 1
				if u.data.idle == 20 then -- 10 s with nothing to watch
					u.data.arrived = true -- (not "couldn't get to you": live 2026-12-16)
					line(u.name .. ": Nothing for us to watch. Returning to base.")
					units.dismiss(u, "the incident ended")
				end
			elseif u.kind == "air" then
				u.data.idle = 0
			elseif u.data.kind ~= nil and u.data.kind.key == "supervisor" and u.data.arrived and #threat.list == 0 then
				u.data.sup_polls = (u.data.sup_polls or 0) + 1
				if u.data.sup_polls == 60 then -- 30 s on scene with no threat
					line(u.name .. (if u.data.sup_threat then ": Good work. Scene's safe. I'm clearing." else ": Looks good. I'm clearing. Carry on."))
					units.dismiss(u, "the supervisor is done")
				end
			end
			announce(u, u.phase == "gone")
			if u.phase == "gone" then
				table.remove(active, i)
				if not u.data.arrived and u.why ~= "you sent them back" and u.why ~= "off duty" then
					line(string.format("Dispatch: %s couldn't get to you.", u.name))
				end
			end
		end
		TK.lap("units on scene")
		if TK.brain_ms >= 0.5 then
			table.insert(TK.laps, { "(of which the brain)", TK.brain_ms })
		end
		Prof.piece("backup officers' brain", TK.brain_ms)
		local sc = scene
		if sc ~= nil then
			scene_poll(sc, me)
			if sc.phase == "gone" then
				scene = nil
			end
		end
		countdown()
	end

	-- What the radio and its units cost a tick, in the log once a minute on
	-- duty (VISE's clock counts whole milliseconds: the sum over a minute is fair).
	local cost_ms, cost_ticks, cost_max, cost_from = 0, 0, 0, nil
	local function clock(): number?
		local ok, st = pcall(function() return vise.stats() end)
		if ok and type(st) == "table" and type(st.uptime_ms) == "number" then
			return st.uptime_ms
		end
		return nil
	end
	function b.tick()
		local t0 = if on_duty then clock() else nil
		table.clear(TK.laps)
		table.clear(units.slow_steps) -- (only this tick's)
		TK.lap_t = if t0 ~= nil then TK.timer_ms() else nil
		Prof.state.units = #active -- (viduty.luau's cost lines)
		tick_body(t0)
		TK.lap("the rest")
		TK.lap_t = nil
		local t1 = if t0 ~= nil then clock() else nil
		if t0 ~= nil and t1 ~= nil then
			local spent = t1 - t0
			if spent >= SLOW_TICK_MS and t1 - TK.slow_said >= 1000 then
				-- What took the time (lag hunt): the slowest parts first, then the units' steps.
				TK.slow_said = t1
				table.sort(TK.laps, function(a, b2) return a[2] > b2[2] end)
				local parts: { string } = {}
				for _, l in TK.laps do
					table.insert(parts, string.format("%s %.0f ms", l[1], l[2]))
				end
				local steps = if #units.slow_steps > 0 then "; unit steps: " .. table.concat(units.slow_steps, ", ") else ""
				log(string.format("slow tick: %d ms (%d unit(s)): %s%s", spent, #active, table.concat(parts, ", "), steps))
			end
			cost_ms += spent
			cost_ticks += 1
			cost_max = math.max(cost_max, spent)
			cost_from = cost_from or t0
			if t1 - (cost_from :: number) >= 60000 then
				log(string.format("tick cost: %d ticks in %.0f s, %.3f ms a tick, slowest %d ms; %d unit(s), menu %s",
					cost_ticks, (t1 - (cost_from :: number)) / 1000, cost_ms / cost_ticks, cost_max, #active,
					if menu.is_open() then "open" else "shut"))
				cost_ms, cost_ticks, cost_max, cost_from = 0, 0, 0, t1
			end
		end
	end

	-- Dispatch: officers already at a call, fighting `person` (officer needs
	-- help). false: there's one already, or no unit can come.
	function b.scene(person: string, x: number, y: number, z: number): boolean
		if scene ~= nil or not on_duty then
			return false
		end
		local u = units.order({
			kind = "scene", name = SCENE_SIGN, car_model = Units.POLICE_CAR, preset = Units.POLICE_PRESET,
			crew_models = { Units.OFFICERS[1], Units.OFFICERS[math.random(#Units.OFFICERS)] },
			seats = { -1, 0 }, code3 = true, place = { x = x, y = y, z = z },
			data = { clip = SCENE_CLIP, tasks = {}, suspect = person, down = 0, arrived = false, polls = 0 },
		})
		if u == nil then
			return false
		end
		scene = u
		return true
	end

	-- Dispatch: the call is over (cancelled, off duty): the scene unit leaves.
	function b.scene_end(why: string)
		local u = scene
		if u ~= nil then
			units.dismiss(u, why)
		end
	end

	-- For Dispatch's scenes: the units themselves.
	b.units = units
	return b
end

return Backup
