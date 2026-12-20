-- viDuty: the living police world (part "world"). On duty the city goes on
-- around you:
--   * crimes you witness on patrol: a mugging, a fight, a purse snatch, a
--     car theft (in, and off in it), a reckless driver who may hit something
--     and keep going. They happen
--     where you can see them (real passers-by ahead of you, cast for the
--     part), with no prompt, no notice and no forced stop. Drive past and
--     it plays out and the people go back to their day. Step in and it is
--     yours: your lights or siren near it, stopping close by, getting out
--     near it, Order or lock-on on one of them, or pulling its car over.
--     Then the suspect reacts (runs, gives up, fights), the victim waits to
--     tell you what happened (Interact, then their rows on the talk list),
--     and the dispatcher copies; or a part that runs whole scenes (callouts)
--     takes it over.
--   * other units: police cars on their own calls, lights and siren on,
--     sometimes passing you (lib/viduty/units.luau, an instance of our own).
--   * the radio: units and Dispatch talking about things elsewhere, in the
--     four dispatcher voices; what you ignored may come back as a call to
--     all units. Never over a line to you (radio.luau's police.chatter gives
--     way to every line of Dispatch's).
-- Balance: events are spaced by time and distance, never two at once near
-- you, and rarer while you are busy (a call, a stop, a chase). Every rate,
-- distance and the switches are in settings.luau (the Living world section).
--
-- No tick of its own: a VISE script has 8 on_tick slots and the parts use
-- 7, so this part runs on vise.timer.every (VISE runs timers inside the
-- script's tick, on the game thread, with natives allowed).
--
-- Natives: only ones the mod already calls live. Three run in a new context
-- (the same handlers, another person as the second handle):
-- TASK::_TASK_INTIMIDATED_2 with a person (not you) as the threat,
-- TASK::TASK_COMBAT_PED between two people, TASK::TASK_FLEE_PED from a
-- person. A log line goes out before the first call of each.
-- Nothing is deleted (deletes need a game script): the people cast are let
-- go (their reactions back, wandering) and the game clears them as anyone.
--
-- Bus (handles as hex):
--   in:  police.duty {on, ped_type}, police.order / police.stopped / police.hold
--        / police.arrested / police.pulled_over {person} (taken: never cast;
--        and an Order on someone in a scene steps you in), police.let_go /
--        police.released / police.booked {person}, police.pursuit {on},
--        police.high_risk {on}, police.call (a Dispatch call: busy a while),
--        police.busy {by, on} (any part: you're on something), police.escaped,
--        police.traffic_pick {button, person} (a witness's rows),
--        police.scene_take {id, by} (a part runs the scene from now on),
--        afk.press {world = {kind?, way?, step_in?, chatter?, unit?, near_m?}} (AFK runs:
--        now, not later; on afk.press, which duty.luau bridges, so no subscription of its own).
--   out: police.witnessed {id, kind, title, suspect, victim?, others?, car?, x, y, z, charge}
--            you stepped in; answer at once with police.scene_take to run it.
--        police.suspect_car {car, person, on, run?, stolen?, charge, blip = false}
--            a car from a world event is on the road (on) or done (off): traffic
--            may use {run, stolen} when it is pulled over. blip = false: no map
--            mark for it (you haven't stepped in; the stop or chase marks it).
--        police.profile {person, kind, find, charge}, police.charge {person, what},
--        police.resist_now {person, how}: the suspect's ID, frisk and reaction.
--        police.stopped / police.rows / police.let_go {person}: the witness's prompt and rows.
--        police.notify {title, body, kind}: what a witness tells you.
--        police.map.set / police.map.clear (the UI part's map): the suspect and the
--            witness once it's yours, owner "world".
--        police.chatter {parts}, police.world_line {clips, say?}: the radio (radio.luau).
--        police.world_crime {id, kind, on, x, y, z, suspect?, victim?, car?, why?}: a crime
--            began (on) or ended (off, why): for AFK runs and anything that follows scenes.

return function(vise: any)
local Settings = require("viduty/settings")
local Util = require("viduty/util")
local Prof = require("viduty/prof")
local Pace = require("viduty/pace")
local Units = require("viduty/units")
local People = require("viduty/people")
-- Model hash (16 hex digits) -> { clip name after "car_", words }: the dispatcher names a car.
local Cars: { [string]: { string } } = require("viduty/radio_cars")

local to_hex, from_hex = Util.to_hex, Util.from_hex

local function setting(name: string, default: any): any
	local v = (Settings :: any)[name]
	if type(v) == type(default) then
		return v
	end
	return default
end

-- Switches and rates (settings.luau, the Living world section).
local ON = setting("world_on", true)
local CRIMES_ON = setting("world_crimes_on", true)
local UNITS_ON = setting("world_units_on", true)
local CHATTER_ON = setting("world_chatter_on", true)
-- Other units answering Dispatch in their own voices. Off: Dispatch only (the voices
-- tried for them so far sounded too synthetic).
local UNIT_VOICES_ON = setting("world_chatter_units", false)
local CRIME_S = { setting("world_crime_min_s", 150), setting("world_crime_max_s", 330) }
local UNIT_S = { setting("world_unit_min_s", 150), setting("world_unit_max_s", 360) }
local CHATTER_S = { setting("world_chatter_min_s", 45), setting("world_chatter_max_s", 120) }
local BUSY_FACTOR = math.max(1, setting("world_busy_factor", 3))
local NEAR_M = setting("world_crime_near_m", 25)
local FAR_M = setting("world_crime_far_m", 75)
local RECKLESS_NEAR_M = setting("world_reckless_near_m", 35)
local RECKLESS_FAR_M = setting("world_reckless_far_m", 120)
local APART_M = setting("world_crime_apart_m", 150)
local LIGHTS_M = setting("world_step_in_lights_m", 45)
local FOOT_M = setting("world_step_in_foot_m", 15)
local STOP_M = setting("world_step_in_stop_m", 20)
-- Standing (or stopped) close counts only after the crime's first moments, or once you close
-- in: a crime that starts next to you plays out its start first (live 07:15: a snatch 13 m
-- away was "yours" at its first poll and nothing was seen happen).
local NEAR_AFTER_S = setting("world_step_in_after_s", 4)
local RUN_ODDS = setting("world_run_odds", 0.4) -- a suspect runs when you step in
local FIGHT_ODDS = setting("world_fight_odds", 0.12) -- or fights you (on foot)

local POLL_MS = 250
local FIRST_CRIME_S = { 40, 90 } -- after going on duty
local RETRY_S = 20 -- nobody to cast: look again
local BUSY_HOLD_S = 90 -- a Dispatch call, a stop: you're busy at least this long
local SCAN_M = 90.0 -- people and cars listed this far around you
local HEIGHT_M = 6.0
local AHEAD_DOT = 0.2 -- a crime starts in front of you (cosine)
local LOCKON_EVERY = 2 -- polls between lock-on reads near a crime
local KEEP_S = 90.0 -- the people in a crime are kept from the game's cleanup this long, renewed
local GONE_M = 160.0 -- a crime you left this far behind ends
local YOURS_GIVE_UP_S = 600 -- yours, but nothing happened for this long: it ends
local WITNESS_WAIT_M = 90.0 -- the witness waits while you're within this
local SPEECH_GAP_S = 4 -- a person speaks at most this often
local TASK_DONE = 8 -- GET_SCRIPT_TASK_STATUS: finished
local COMBAT_TASK = 21
local UNIT_GONE_M = 260.0 -- an ambient unit this far off and out of view is sent on its way
local UNIT_PASSED_M = 60.0 -- ... or this much further off than its closest to you (it passed you)
local UNIT_FROM_M = { 200, 250 } -- it starts on a road about this far ahead of you (out of view)
local UNIT_MAX_S = 150 -- an ambient unit is let go after this long anyway
local CHATTER_TIE_S = { 12, 25 } -- after a crime you drove past: the call to all units

-- Combat attributes (resist.luau): AlwaysFight, CanFightArmedPedsWhenNotArmed, PreferMelee.
local FIGHT_ATTRIBUTES = { 7, 23, 85 }
-- _TASK_INTIMIDATED_2's reaction: 2 is plain hands up (police_duty's driver).
local HANDS_UP = 2
-- Driving: SwerveAroundAllCars 0x4, SteerAroundPeds 0x10, SteerAroundObjects 0x20,
-- DriveIntoOncomingTraffic 0x200, UseShortCutLinks 0x40000, ChangeLanes 0x80000.
-- Never StopForCars / StopAtLights: that's what makes it reckless.
-- Live 07:51 (traced): right after TASK_VEHICLE_DRIVE_WANDER with style 0xC0234 on a moving
-- street driver, the seat held nobody and the driver read health 0; the car drove on. Traffic's
-- style below keeps street drivers at the wheel live. Reckless starts take turns: a new drive
-- task with it ("task"), only a higher speed for the driver's own drive ("speed"), and a new
-- task with RUSH_FLAGS ("rush": traffic's two unnamed bits kept, no stopping for cars, people
-- or lights, swerving, oncoming lanes; no short cuts or lane changes, the bits 0xC0234 had
-- that traffic's has not), each logged, until the game shows which keeps the driver.
local KEEP_SEAT_FLAGS = 0x104083
local RUSH_FLAGS = 0x104214
local CALM_FLAGS = 0x36
local RECKLESS_V = 34.0
local CALM_V = 14.0

-- The game's speech lines for people (tried in turn; one the game refuses
-- isn't tried again). Not proven for street people yet: the log says which play.
local SPEECH: { [string]: { string } } = {
	scared = { "GENERIC_FRIGHTENED_HIGH", "GENERIC_SHOCKED_HIGH", "SCREAM_PANIC", "PLEAD" },
	threat = { "GENERIC_INSULT_HIGH", "PROVOKE_GENERIC", "GENERIC_CURSE_HIGH" },
	fight = { "FIGHT", "GENERIC_INSULT_HIGH", "GENERIC_CURSE_HIGH" },
	shout = { "GENERIC_SHOCKED_HIGH", "GENERIC_CURSE_HIGH", "SCREAM_SHOCKED" },
	thanks = { "GENERIC_THANKS", "THANKS" },
}

-- What each crime is to the rest of the mod.
type Kind = {
	title: string,
	charge: string,
	find: string?, -- on the suspect's frisk
	find_charge: string?,
	out: string, -- the dispatcher's "show you out on ..." clip
	all: string, -- the call to all units when you drove past
	what: string, -- the witness's words: "%s" is the suspect
}
local KINDS: { [string]: Kind } = {
	mugging = {
		title = "Street robbery", charge = "robbery",
		find = "a wallet with someone else's ID in it", find_charge = "possession of stolen property",
		out = "w_out_robbery", all = "ch_all_robbery",
		what = "%s came up to me and told me to hand over my wallet. I gave it to them.",
	},
	fight = {
		title = "Fight in the street", charge = "assault",
		out = "w_out_fight", all = "ch_all_fight",
		what = "%s just started swinging at me. I didn't even know them.",
	},
	snatch = {
		title = "Purse snatching", charge = "theft from a person",
		find = "a purse that isn't theirs", find_charge = "possession of stolen property",
		out = "w_out_snatch", all = "ch_all_snatch",
		what = "%s ran up, grabbed my bag and took off. I tried to go after them.",
	},
	reckless = {
		title = "Reckless driver", charge = "reckless driving",
		out = "w_out_reckless", all = "ch_all_reckless",
		what = "",
	},
	hit_run = {
		title = "Hit and run", charge = "leaving the scene of a collision",
		out = "w_out_hitrun", all = "ch_all_hitrun",
		what = "",
	},
	cartheft = {
		title = "Car theft", charge = "vehicle theft",
		find = "a screwdriver and a slim jim", find_charge = "possession of burglary tools",
		out = "w_out_cartheft", all = "ch_all_cartheft",
		what = "",
	},
}
local FOOT_KINDS = { "mugging", "fight", "snatch", "cartheft" }

-- Other units on the radio and the road. Call signs not used by backup.luau.
local SIGNS = { "1a15", "1l30", "3a8", "4l2", "6m4", "7a19" }
local SIGN_WORDS: { [string]: string } = { ["1a15"] = "1-Adam-15", ["1l30"] = "1-Lincoln-30", ["3a8"] = "3-Adam-8",
	["4l2"] = "4-Lincoln-2", ["6m4"] = "6-Mary-4", ["7a19"] = "7-Adam-19" }
-- A unit's own call: the dispatcher's clip, and whether it goes Code 3.
local UNIT_CALLS = {
	-- All Code 3 (lights and siren): units.luau runs Code 2 dark, and a unit passing on its
	-- own call should be seen. Code 2 calls are heard in the chatter (CALM_CALLS).
	{ clip = "ch_d_collision", code3 = true }, { clip = "ch_d_domestic", code3 = true },
	{ clip = "ch_d_robbery", code3 = true }, { clip = "ch_d_assist", code3 = true },
}
local CALM_CALLS = { "ch_d_suspicious", "ch_d_welfare", "ch_d_shoplift", "ch_d_noise", "ch_d_stolen", "ch_d_alarm", "ch_d_disturb" }
local ACKS = { "ch_u_copy", "ch_u_enroute", "ch_u_tenfour" }
local STATUS = { -- a unit's own word, then the dispatcher's answer
	{ "ch_u_onscene", "ch_d_copy" }, { "ch_u_code4", "ch_d_copy" }, { "ch_u_clear", "ch_d_copy" },
	{ "ch_u_trafficstop", "ch_d_copy" }, { "ch_u_lunch", "ch_d_copy" }, { "ch_u_plate", "ch_d_goahead" },
	{ "ch_u_transport", "ch_d_copy" }, { "ch_u_extra", "ch_d_copy" },
}
local BROADCASTS = { "ch_b_bolo", "ch_b_missing", "ch_b_shift", "ch_b_traffic", "ch_b_any" }

local function log(m: string)
	vise.log("viduty_world: " .. m)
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

local function valid(h: any): boolean
	return type(h) == "string" and vise.native.handle_valid(h)
end

local function position(e: string): (number?, number?, number?)
	local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
	if ok and type(x) == "number" then
		return x, y, z
	end
	return nil, nil, nil
end

local function forward(e: string): (number, number)
	local ok, x, y = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", e)
	if ok and type(x) == "number" and type(y) == "number" then
		local n = math.sqrt(x * x + y * y)
		if n > 0.01 then
			return x / n, y / n
		end
	end
	return 0, 1
end

local function speed(e: string): number
	local ok, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", e)
	return if ok and type(v) == "number" then v else 0
end

local function dist2(ax: number, ay: number, bx: number, by: number): number
	return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

local function between(pair: { number }): number
	local a, b = math.floor(pair[1]), math.floor(pair[2])
	if a > b then
		a, b = b, a
	end
	return math.random(a, math.max(a, b))
end

local function pick<T>(list: { T }): T
	return list[math.random(#list)]
end

local function dead(p: string): boolean
	local ok, d = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
	return not ok or d == true
end

-- "a man in his 20s", as Dispatch describes people (the game's own read of them).
local people = People.new(call, log)
local function describe(p: string): string
	local w = people.who(p)
	local male, age = w.male, w.age
	if male == nil then
		return if age == 1 then "a teenager" elseif age == 5 then "an elderly person" else "someone"
	end
	local noun, their = if male then "a man" else "a woman", if male then "his" else "her"
	if age == 1 then
		return if male then "a teenage boy" else "a teenage girl"
	elseif age == 2 then
		return noun .. " in " .. their .. " 20s"
	elseif age == 3 then
		return noun .. " in " .. their .. " 30s or 40s"
	elseif age == 4 then
		return noun .. " in " .. their .. " 50s or 60s"
	elseif age == 5 then
		return "an elderly " .. (if male then "man" else "woman")
	end
	return noun
end

-- Which way a point lies from another, in words (north is +y).
local function compass(dx: number, dy: number): string
	local a = math.deg(math.atan2(dx, dy)) % 360
	local names = { "north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west" }
	return names[math.floor((a + 22.5) / 45) % 8 + 1]
end

-- State ------------------------------------------------------------------

local now = 0.0 -- seconds on this load, by the poll
local polls = 0
local on_duty = false
local ped_type: number? = nil
local taken: { [string]: boolean } = {} -- stopped, cuffed, pulled over by the other parts
local partner: string? = nil
local handled: { [string]: boolean } = {} -- taken at some point: their way on is the other part's
local busy_until = 0.0
local busy_by: { [string]: boolean } = {} -- police.busy / pursuit / high-risk on
local menu_open: { [string]: boolean } = {}
local next_crime_at = 0.0
local next_unit_at = 0.0
local next_chatter_at = 0.0
local last_crime: { x: number, y: number }? = nil
local seq = 0
local afk_kind: string? = nil -- afk.world: this kind now
local afk_way: string? = nil -- afk.world {way}: the next reckless's way (tests: watch, bare, keep, or a usual way)
local you_x, you_y = 0, 0 -- where you were at the last poll (for trace lines)
local afk_step = false -- afk.world: step in on the current crime now
local said_at: { [string]: number } = {}
local refused: { [string]: boolean } = {}
local heard: { [string]: boolean } = {}
local first_call: { [string]: boolean } = {}
local shift_voice_seed = 0

type You = {
	me: string,
	x: number, y: number, z: number,
	fx: number, fy: number,
	in_car: boolean,
	car: string?,
	v: number,
	lights: boolean,
}

type Scene = {
	id: string,
	kind: string,
	phase: string,
	t: number, -- seconds in this phase
	age: number,
	suspect: string?,
	victim: string?,
	car: string?,
	people: { string },
	x: number, y: number, z: number,
	yours: boolean,
	how: string?, -- how you stepped in
	handed: string?, -- the part that took it over
	ended: boolean,
	seen: boolean, -- on your screen at some point
	hold_s: number, -- a phase's length, rolled
	hit: boolean, -- reckless: it struck something
	damaged0: boolean?,
	v_last: number,
	d_last: number?, -- a car's last distance from you
	dead_s: number?, -- how long the game has said its driver is dead
	reaction: string?,
	witness_told: { [string]: boolean },
	witness_out: boolean,
	last_x: number?, last_y: number?, -- where the suspect was last seen (for the witness)
	quiet: number, -- yours: seconds with nothing of it near you
	kept: number,
	pending_how: string?, -- an Order or a pull-over on someone in it, to act on at the next poll
	car_out: boolean, -- police.suspect_car on was sent for its car
	no_standins: boolean?, -- its car keeps real people far from you (SET_DISABLE_PRETEND_OCCUPANTS)
	d0: number?, -- how far you were at its first poll (stepping in by standing close needs more)
	trace: number?, -- reckless: polls still traced (see trace)
	way: string?, -- reckless: "task" (a new drive task), "speed" (its own drive, faster), "rush" or "made"
	made: boolean?, -- reckless: a car and driver of our own (made_reckless)
	want_ram: boolean?, ram: string?, ram_until: number?, -- reckless: swerving into a parked car (a hit and run)
}
local scenes: { Scene } = {}

local function busy(): boolean
	if now < busy_until then
		return true
	end
	for _ in busy_by do
		return true
	end
	return false
end

local function first(name: string, what: string)
	if not first_call[name] then
		first_call[name] = true
		log("first call in a new context: " .. name .. " (" .. what .. ")")
	end
end

-- A person speaks a line of the game's in their own voice (they may have none of these).
local spoke: { [string]: number } = {}
local function speak(ped: string?, what: string)
	local names = SPEECH[what]
	if names == nil or not valid(ped) then
		return
	end
	local who = ped :: string
	if now - (spoke[who] or -100) < SPEECH_GAP_S then
		return
	end
	spoke[who] = now
	for _, name in names do
		if not refused[name] then
			local record = buffer.create(96)
			buffer.writeu32(record, 0x10, vise.joaat(string.lower(name)))
			buffer.writeu32(record, 0x14, 0)
			buffer.writeu32(record, 0x1C, vise.joaat("speech_params_force"))
			buffer.writeu32(record, 0x24, 4)
			buffer.writeu8(record, 0x3C, 2)
			buffer.writeu8(record, 0x44, 2)
			buffer.writeu8(record, 0x45, 1)
			buffer.writeu8(record, 0x46, 1)
			first("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "a passer-by's own voice")
			local ok, played = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,buf->b", who, record)
			if ok and played == true then
				if not heard[name] then
					heard[name] = true
					log("speech: " .. name .. " plays (their own voice)")
				end
				return
			end
			refused[name] = true
			log("speech: " .. name .. " refused (their own voice)")
		end
	end
end

-- The radio (radio.luau): chatter gives way to Dispatch; a line to you waits its turn.
-- The radio drops chatter that comes while it's playing (live 09:2x: a unit's call right
-- after a "by the clock" line), so the world part reckons when its own last exchange ends
-- (about 1.3 s a clip) and one more exchange waits for it (20 s at most; later ones drop).
local radio_free_at = 0
local held_chatter: { parts: { any }, why: string, until_at: number }? = nil
local function radio_time(parts: { any }): number
	local clips = 0
	for _, part in parts do
		if type(part) == "table" and type(part.clips) == "table" then
			clips += #part.clips
		end
	end
	return clips * 1.3 + #parts * 0.6 + 1.0
end
local function chatter(parts: { any }, why: string)
	if not CHATTER_ON then
		return
	end
	if not UNIT_VOICES_ON then
		-- Dispatch's parts only; a unit's report Dispatch only answers ("copy") isn't said at all.
		if #parts == 0 or type(parts[1]) ~= "table" or parts[1].who ~= "dispatch" then
			log(string.format("chatter (%s) left out: a unit speaks first, and units' voices are off", why))
			return
		end
		local kept = {}
		for _, part in parts do
			if type(part) == "table" and part.who == "dispatch" then
				table.insert(kept, part)
			end
		end
		parts = kept
	end
	if now < radio_free_at then
		if held_chatter == nil then
			held_chatter = { parts = parts, why = why, until_at = now + 20 }
			log(string.format("chatter (%s) waits %.1f s for the radio", why, radio_free_at - now))
		else
			log(string.format("chatter (%s) dropped: the radio is busy and one exchange already waits", why))
		end
		return
	end
	radio_free_at = now + radio_time(parts)
	local n = vise.events.emit("police.chatter", { parts = parts })
	log(string.format("chatter (%s): %d part(s)%s", why, #parts, if n == 0 then "; nobody plays it" else ""))
end
local function chatter_held()
	local h = held_chatter
	if h ~= nil and now >= radio_free_at then
		held_chatter = nil
		if now <= h.until_at then
			chatter(h.parts, h.why .. ", after a wait")
		end
	end
end
local function to_you(clips: { string }, say: string?)
	radio_free_at = math.max(radio_free_at, now + #clips * 1.3 + 1.0)
	vise.events.emit("police.world_line", { clips = clips, say = say })
end

-- The people the other parts have, and what makes you busy.
local function person_of(p: any): string?
	if type(p) == "table" and type(p.person) == "string" then
		return from_hex(p.person)
	end
	return nil
end

-- Lists -----------------------------------------------------------------

local function listed(x: number, y: number, z: number, r: number, kind: number, from_item: string): { string }
	local list: { string } = {}
	local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if not ok_set then
		return list
	end
	if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, r, set, kind) then
		local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		for i = 0, (if ok_n then n else 0) - 1 do
			local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
			if ok_item then
				local ok_e, e = call(from_item, "i32->h", item)
				if ok_e and vise.native.handle_valid(e) then
					table.insert(list, e)
				end
			end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return list
end

local function in_scene(h: string): boolean
	for _, sc in scenes do
		if table.find(sc.people, h) ~= nil or sc.car == h then
			return true
		end
	end
	return false
end

-- Passers-by who could be in a crime: people on foot, alive, not officers,
-- not anyone the mod already has, in front of you and in reach.
type Cand = { p: string, x: number, y: number, z: number, d: number, screen: boolean }
-- Whether the map (walls, buildings, a hill) is between your eyes and a passer-by: the
-- game's line-of-sight probe, flags 1 = the map only, as traffic.luau's kerb probes use it
-- live (same signature, options 7; read each result once: reading frees it). On screen
-- alone also counts someone behind a wall. A probe that fails counts as a clear view.
local LOS_PROBE = "SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE"
local los_hit, los_at, los_normal, los_entity = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
local function clear_view(s: You, x: number, y: number, z: number): boolean
	first(LOS_PROBE, "your eyes to a passer-by, the map only")
	local ok, handle = call(LOS_PROBE, "v3,v3,i32,h,i32->i32", s.x, s.y, s.z + 0.7, x, y, z + 0.5, 1, s.me, 7)
	if not ok or type(handle) ~= "number" then
		return true
	end
	buffer.writeu32(los_hit, 0, 0)
	local ok_r, status = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32", handle, los_hit, los_at,
		los_normal, los_entity, false)
	if not ok_r or status ~= 2 or buffer.readu32(los_hit, 0) == 0 then
		return true
	end
	-- A hit right at them (the ground at their feet, a kerb) still leaves them in view.
	local hx, hy = buffer.readf32(los_at, 0), buffer.readf32(los_at, 4)
	return hx == hx and hy == hy and dist2(hx, hy, x, y) < 1.5
end

local afk_near: number? = nil -- afk.world {near_m}: a test spot with nobody NEAR_M..FAR_M out
local function people_ahead(s: You): ({ Cand }, string)
	if ped_type == nil then
		return {}, "the people type isn't known yet"
	end
	local all = listed(s.x, s.y, s.z, SCAN_M, ped_type :: number, "MISC::_GET_PED_FROM_INDEXED_ITEM")
	local out: { Cand } = {}
	local why = { far = 0, behind = 0, other = 0, hidden = 0, high = 0, busy = 0 }
	local gaps = {} -- the first few height gaps of people too high or low (as read)
	for _, p in all do
		if p == s.me or p == partner or taken[p] or in_scene(p) then
			why.busy += 1
		else
			local px, py, pz = position(p)
			if px ~= nil and py ~= nil and pz ~= nil and math.abs(pz - s.z) > HEIGHT_M then
				why.high += 1
				if #gaps < 4 then
					table.insert(gaps, string.format("%+.0f", pz - s.z))
				end
			end
			if px ~= nil and py ~= nil and pz ~= nil and math.abs(pz - s.z) <= HEIGHT_M then
				local d = dist2(px, py, s.x, s.y)
				local dot = if d > 0.1 then ((px - s.x) * s.fx + (py - s.y) * s.fy) / d else 0
				if d < (afk_near or NEAR_M) or d > FAR_M then
					why.far += 1
				elseif dot < AHEAD_DOT then
					why.behind += 1
				else
					local _, human = call("PED::IS_PED_HUMAN", "h->b", p)
					local _, cop = call("PED::_IS_PED_A_COP", "h->b", p)
					local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p, false, true, false)
					if human == true and cop == false and riding == false and not dead(p) then
						local _, screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", p)
						local seen = screen == true and clear_view(s, px, py, pz)
						if screen == true and not seen then
							why.hidden += 1
						end
						table.insert(out, { p = p, x = px, y = py, z = pz, d = d, screen = seen })
					else
						why.other += 1
					end
				end
			end
		end
	end
	-- Only the counts that aren't 0 (2026-12-19 live: the full list ran past VISE's
	-- 256-character cut, mid-text).
	local parts = { string.format("%d listed, %d fit", #all, #out) }
	local function add(n: number, words: string)
		if n > 0 then
			table.insert(parts, string.format("%d %s", n, words))
		end
	end
	add(why.hidden, "fit but behind a wall")
	add(why.far, "out of reach")
	add(why.behind, "behind you")
	add(why.other, "animals/officers/riding/dead")
	if why.high > 0 then
		table.insert(parts, string.format("%d over %.0f m up or down (%s m; you at z %.1f)", why.high, HEIGHT_M, table.concat(gaps, " "), s.z))
	end
	add(why.busy, "you or taken")
	add(#all - #out - why.far - why.behind - why.other - why.high - why.busy, "with no position")
	return out, table.concat(parts, ", ")
end

-- Two of them close together (lo..hi m apart), at least one on your screen.
local function pair_of(c: { Cand }, lo: number, hi: number): (Cand?, Cand?)
	for i = #c, 2, -1 do
		local j = math.random(i)
		c[i], c[j] = c[j], c[i]
	end
	for i = 1, #c do
		for j = i + 1, #c do
			local a, b = c[i], c[j]
			local d = dist2(a.x, a.y, b.x, b.y)
			if d >= lo and d <= hi and (a.screen or b.screen) then
				return a, b
			end
		end
	end
	return nil, nil
end

-- Scenes ----------------------------------------------------------------

local function keep(p: string?)
	if valid(p) then
		call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", p, KEEP_S)
	end
end

local function hold(p: string?, on: boolean)
	if valid(p) then
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", p, on)
	end
end

local function save_people()
	local list, cars = {}, {}
	for _, sc in scenes do
		if not sc.handed then
			for _, p in sc.people do
				table.insert(list, to_hex(p))
			end
		end
		if sc.no_standins and sc.car ~= nil then
			table.insert(cars, to_hex(sc.car))
		end
	end
	if #list == 0 then
		vise.storage.remove("people")
	else
		vise.storage.set("people", table.concat(list, ","))
	end
	-- Cars told to keep their real people (real_driver): told back after a reload.
	if #cars == 0 then
		vise.storage.remove("cars")
	else
		vise.storage.set("cars", table.concat(cars, ","))
	end
end

local function new_scene(kind: string, x: number, y: number, z: number): Scene
	seq += 1
	local sc: Scene = {
		id = string.format("w%d-%d", math.floor(now), seq), kind = kind, phase = "start", t = 0, age = 0,
		suspect = nil, victim = nil, car = nil, people = {}, x = x, y = y, z = z,
		yours = false, how = nil, handed = nil, ended = false, seen = false, hold_s = 0, hit = false,
		damaged0 = nil, v_last = 0, reaction = nil, witness_told = {}, witness_out = false,
		last_x = nil, last_y = nil, quiet = 0, kept = 0, pending_how = nil, car_out = false,
	}
	return sc
end

-- Its car is on the road with the suspect at the wheel: only a pull-over steps you in.
local function on_road(sc: Scene): boolean
	return sc.kind == "reckless" or sc.kind == "hit_run" or (sc.kind == "cartheft" and sc.phase == "driving")
end

local function phase(sc: Scene, name: string, why: string?)
	sc.phase, sc.t = name, 0
	log(string.format("%s %s: %s%s", sc.kind, sc.id, name, if why ~= nil then " (" .. why .. ")" else ""))
end

-- A person back to their day: reactions on, walking on.
local function let_be(p: string?)
	if not valid(p) or dead(p :: string) then
		return
	end
	hold(p, false)
	local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p, false, true, false)
	if riding ~= true then
		call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", p, 10.0, 0)
	end
end

-- A mark on the map (the UI part's police.map.set), only for something that's yours:
-- a suspect (the map's own id for one, so it is one blip), the witness by their name.
local function blip(sc: Scene, who: string?, kind: string, label: string, on: boolean)
	if who == nil then
		return
	end
	local hex = to_hex(who)
	local id = if kind == "victim" then "world:" .. sc.id .. ":witness" else "suspect:" .. hex
	if on then
		vise.events.emit("police.map.set", { id = id, kind = if kind == "victim" then "person" else "suspect", entity = hex,
			name = label, owner = "world" })
	else
		vise.events.emit("police.map.clear", { id = id })
	end
end

-- The end of a scene: everyone not taken by another part goes back to their day.
-- A scene's car keeps its real driver even far from you: the game swaps the people of far
-- cars for stand-ins (live 06:28 and 06:45: the held driver read health 0, nobody at the wheel,
-- the car still sped up on our drive task). VEHICLE::SET_DISABLE_PRETEND_OCCUPANTS (handler
-- 0x04A8EF50, as the game's scripts use it): resolves the handle (type-checked, vehicles only),
-- looks up the car's component in a pool, flips one flag bit; no script-thread state.
local function real_driver(sc: Scene, on: boolean)
	if sc.car ~= nil and valid(sc.car) and sc.no_standins ~= on then
		first("VEHICLE::SET_DISABLE_PRETEND_OCCUPANTS", "a scene's car, from the world tick")
		call("VEHICLE::SET_DISABLE_PRETEND_OCCUPANTS", "h,b->", sc.car, on)
		sc.no_standins = on
	end
end

local function finish(sc: Scene, why: string)
	if sc.ended then
		return
	end
	sc.ended = true
	real_driver(sc, false)
	if table.find(scenes, sc) ~= nil then
		vise.events.emit("police.world_crime", { id = sc.id, kind = sc.kind, on = false, why = why, x = sc.x, y = sc.y, z = sc.z })
	end
	log(string.format("%s %s ended: %s (%s; %.0f s)", sc.kind, sc.id, why, if sc.yours then "yours" else "not yours", sc.age))
	if sc.handed == nil then
		for _, p in sc.people do
			if taken[p] then
				-- Another part has them now.
			elseif handled[p] then
				hold(p, false) -- the other part gave them their way on; only our hold goes
			else
				let_be(p)
			end
		end
		local at_wheel = nil
		if sc.car ~= nil and valid(sc.car) then
			local _, d = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", sc.car, -1)
			at_wheel = d
		end
		if at_wheel ~= nil and at_wheel == sc.suspect and valid(sc.suspect) and not handled[sc.suspect :: string] then
			call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", sc.suspect, 0.5)
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", sc.suspect, sc.car, CALM_V, CALM_FLAGS, false)
		end
		if sc.yours then
			blip(sc, sc.suspect, "suspect", "Suspect", false)
			blip(sc, sc.victim, if sc.kind == "fight" then "suspect2" else "victim", "", false)
			if sc.witness_out and sc.victim ~= nil then
				vise.events.emit("police.let_go", { person = to_hex(sc.victim :: string) })
			end
		end
	end
	if sc.car ~= nil and sc.car_out then
		vise.events.emit("police.suspect_car", { car = to_hex(sc.car :: string),
			person = if sc.suspect ~= nil then to_hex(sc.suspect :: string) else nil, on = false })
	end
end

local function clear_all(why: string)
	for _, sc in scenes do
		finish(sc, why)
	end
	table.clear(scenes)
	save_people()
end

-- Starting a crime ----------------------------------------------------------

local function start_mugging(s: You): (Scene?, string)
	local c, why = people_ahead(s)
	local a, b = pair_of(c, 2.0, 14.0)
	if a == nil or b == nil then
		return nil, "no two people close together (" .. why .. ")"
	end
	-- The victim nearer you, so you see them put their hands up.
	local suspect, victim = if a.d > b.d then a else b, if a.d > b.d then b else a
	local sc = new_scene("mugging", victim.x, victim.y, victim.z)
	sc.suspect, sc.victim, sc.people = suspect.p, victim.p, { suspect.p, victim.p }
	hold(suspect.p, true)
	hold(victim.p, true)
	keep(suspect.p)
	keep(victim.p)
	call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", suspect.p, victim.p, -1, 1.2, 2.0)
	phase(sc, "approach", string.format("%s goes for %s, %.0f m from you", describe(suspect.p), describe(victim.p), victim.d))
	return sc, ""
end

local function start_fight(s: You): (Scene?, string)
	local c, why = people_ahead(s)
	local a, b = pair_of(c, 1.5, 10.0)
	if a == nil or b == nil then
		return nil, "no two people close together (" .. why .. ")"
	end
	local sc = new_scene("fight", (a.x + b.x) / 2, (a.y + b.y) / 2, a.z)
	sc.suspect, sc.victim, sc.people = a.p, b.p, { a.p, b.p }
	for _, p in sc.people do
		hold(p, true)
		keep(p)
	end
	-- Words first: they square up before it turns into a fight.
	call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.p, b.p, -1, 1.5, 1.0)
	call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", b.p, a.x, a.y, a.z, 3000)
	speak(a.p, "threat")
	phase(sc, "words", string.format("%s and %s, %.0f m from you", describe(a.p), describe(b.p), a.d))
	return sc, ""
end

local function start_snatch(s: You): (Scene?, string)
	local c, why = people_ahead(s)
	local a, b = pair_of(c, 4.0, 22.0)
	if a == nil or b == nil then
		return nil, "no two people a little apart (" .. why .. ")"
	end
	local victim, snatcher = if a.screen then a else b, if a.screen then b else a
	local sc = new_scene("snatch", victim.x, victim.y, victim.z)
	sc.suspect, sc.victim, sc.people = snatcher.p, victim.p, { snatcher.p, victim.p }
	hold(snatcher.p, true)
	hold(victim.p, true)
	keep(snatcher.p)
	keep(victim.p)
	call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", snatcher.p, victim.p, -1, 0.8, 3.0)
	phase(sc, "run_in", string.format("%s runs at %s, %.0f m from you", describe(snatcher.p), describe(victim.p), victim.d))
	return sc, ""
end

-- A car with someone at the wheel who can be made to drive badly.
-- Vehicle classes that aren't road cars (as traffic.luau: cycles, boats, helicopters, planes,
-- trains): live, a "reckless driver" picked at a house by the water was a boat.
local NOT_ROAD_CLASSES = { [13] = true, [14] = true, [15] = true, [16] = true, [21] = true }
local function road_vehicle(car: string): boolean
	local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
	return ok_c and type(class) == "number" and not NOT_ROAD_CLASSES[class]
end

local function road_car(s: You): (string?, string?, number?, string)
	local cars = listed(s.x, s.y, s.z, 130.0, 2, "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM")
	local best, best_driver, best_d, best_score = nil, nil, nil, -1.0
	local n_moving = 0
	for _, car in cars do
		if car ~= s.car and not in_scene(car) then
			local v = speed(car)
			local cx, cy, cz = position(car)
			if v > 6.0 and cx ~= nil and cy ~= nil and cz ~= nil and math.abs(cz - s.z) <= 10 then
				n_moving += 1
				local d = dist2(cx, cy, s.x, s.y)
				if d >= RECKLESS_NEAR_M and d <= RECKLESS_FAR_M then
					local ok_l, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
					local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
					if ok_l and law ~= true and ok_d and valid(driver) and driver ~= s.me and not taken[driver] and road_vehicle(car) then
						local _, human = call("PED::IS_PED_HUMAN", "h->b", driver)
						local _, cop = call("PED::_IS_PED_A_COP", "h->b", driver)
						if human == true and cop == false and not dead(driver) then
							local _, screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", car)
							local seen = screen == true and clear_view(s, cx, cy, cz + 0.3) -- not behind a hedge or a house
							local dot = ((cx - s.x) * s.fx + (cy - s.y) * s.fy) / d
							local score = (if seen then 2 elseif screen == true then 0.5 else 0) + dot
							if score > best_score then
								best, best_driver, best_d, best_score = car, driver, d, score
							end
						end
					end
				end
			end
		end
	end
	return best, best_driver, best_d, string.format("%d cars listed, %d moving", #cars, n_moving)
end

-- The first reckless starts of a session are traced call by call (live 06:28, 06:45, 07:33:
-- the driver read health 0 and nobody at the wheel ~1 s in, the car going on at traffic
-- speed, also with stand-ins off). One line per step, only for these.
local traces_left = 4
local reckless_n = 0
local function reckless_drive(sc: Scene, driver: string, car: string, v: number)
	if sc.way == "watch" then
		return
	elseif sc.way == "task" or sc.way == "rush" or sc.way == "made" then
		call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", driver, car, v,
			if sc.way == "rush" then RUSH_FLAGS elseif sc.way == "made" then MADE_FLAGS else KEEP_SEAT_FLAGS, false)
	else
		call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", driver, v)
		call("TASK::SET_DRIVE_TASK_MAX_CRUISE_SPEED", "h,f32->", driver, v + 10)
	end
end
local function trace(sc: Scene, step: string)
	if (sc.trace or 0) <= 0 then
		return
	end
	local driver, car = sc.suspect, sc.car
	local _, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", driver)
	local seat = "nobody"
	if valid(car) then
		local _, seated = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
		if valid(seated) then
			seat = if seated == driver then "our driver" else "someone else"
		end
	end
	local cx, cy = nil, nil
	if valid(car) then
		cx, cy = position(car :: string)
	end
	log(string.format("%s %s trace %s: driver valid %s, health %s, seat -1 holds %s, car valid %s at %.1f m/s, %.0f m from you",
		sc.kind, sc.id, step, tostring(valid(driver)), tostring(h), seat, tostring(valid(car)), if valid(car) then speed(car :: string) else -1,
		if cx ~= nil and cy ~= nil then dist2(cx, cy, you_x, you_y) else -1))
end

-- A reckless car of our own (made_reckless, set with the units below; setting
-- world_reckless_made, or AFK way "made"): it drives the original reckless style.
local made_reckless: ((You) -> string?)? = nil
local MADE_ON = setting("world_reckless_made", false) == true
local made_ram = false -- AFK way "ram": the next made car hits a parked car (if there's one)
local MADE_FLAGS = 0xC0234
-- A hit and run on purpose: now and then a reckless driver swerves into a parked car ahead
-- of it (well away from you and off the line through you) and drives on. The drive task's
-- style without the avoid-vehicles bits (wrong way, shortest path).
local HIT_RUN_CHANCE = setting("world_hit_run_chance", 0.3)
local RAM_FLAGS = 0x40200
local RAM_V = 16.0
local DRIVE_TO = "TASK::TASK_VEHICLE_DRIVE_TO_COORD" -- as traffic.luau and units.luau drive

-- A parked car the reckless car can hit: 15-70 m ahead of it, 25-110 m from you, and the
-- line from the car to it passing at least 15 m from you.
local function ram_target(sc: Scene, s: You): (string?, number)
	local car = sc.car :: string
	local x, y, z = position(car)
	if x == nil or y == nil or z == nil then
		return nil, 0
	end
	local fx, fy = forward(car)
	local best, best_d = nil, math.huge
	for _, t in listed(x, y, z, 70.0, 2, "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM") do
		if t ~= car and t ~= s.car and not in_scene(t) and speed(t) < 0.3 then
			local tx, ty, tz = position(t)
			local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", t, -1)
			if tx ~= nil and ty ~= nil and tz ~= nil and math.abs(tz - z) <= HEIGHT_M and not valid(driver) then
				local d = dist2(tx, ty, x, y)
				local you = dist2(tx, ty, s.x, s.y)
				-- how near the line car -> target passes you
				local vx, vy = tx - x, ty - y
				local k = math.clamp(((s.x - x) * vx + (s.y - y) * vy) / math.max(vx * vx + vy * vy, 0.01), 0, 1)
				local off = dist2(x + vx * k, y + vy * k, s.x, s.y)
				local dot = if d > 0.1 then (vx * fx + vy * fy) / d else 0
				if d >= 15 and d <= 70 and dot >= 0.6 and you >= 25 and you <= 110 and off >= 15 and d < best_d then
					local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", t)
					if law ~= true and road_vehicle(t) then
						best, best_d = t, d
					end
				end
			end
		end
	end
	return best, best_d
end

local function begin_reckless(s: You, car: string, driver: string, d: number, way: string?): Scene
	local x, y, z = position(car)
	local sc = new_scene("reckless", x or s.x, y or s.y, z or s.z)
	sc.suspect, sc.car, sc.people = driver, car, { driver }
	if traces_left > 0 then
		traces_left -= 1
		sc.trace = 10 -- polls traced after the start
	end
	-- The way first: AFK tests may ask for "watch" (nothing done: does the game keep an
	-- untouched driver?), "bare" (only more speed) or "keep" (held and kept, more speed).
	if way ~= nil then
		sc.way = way
	elseif afk_way ~= nil then
		sc.way, afk_way = afk_way, nil
	else
		reckless_n += 1
		sc.way = ({ "task", "speed", "rush" })[(reckless_n - 1) % 3 + 1]
	end
	local test_way = sc.way == "watch" or sc.way == "bare" or sc.way == "keep"
	trace(sc, "picked")
	if not test_way or sc.way == "keep" then
		hold(driver, true)
		trace(sc, "held")
		keep(driver)
		trace(sc, "kept")
	end
	if not test_way then
		real_driver(sc, true)
		trace(sc, "stand-ins off")
	end
	local _, damaged = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ANY_VEHICLE", "h->b", car)
	sc.damaged0 = damaged == true
	sc.v_last = speed(car)
	if not test_way then
		call("PED::SET_DRIVER_ABILITY", "h,f32->", driver, 0.35)
		trace(sc, "ability")
		call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", driver, 1.0)
		trace(sc, "aggressiveness")
		call("PED::SET_DRIVER_RACING_MODIFIER", "h,f32->", driver, 1.0)
		trace(sc, "racing")
	end
	reckless_drive(sc, driver, car, RECKLESS_V)
	trace(sc, "drive (" .. tostring(sc.way) .. ")")
	sc.want_ram = sc.way ~= "watch" and math.random() < HIT_RUN_CHANCE
	sc.hold_s = math.random(35, 50)
	-- Traffic may use this when that car is pulled over: some run, as anyone on the run would.
	vise.events.emit("police.suspect_car", { car = to_hex(car), person = to_hex(driver), on = true, blip = false,
		run = if math.random() < 0.25 then "wanted" else nil, charge = KINDS.reckless.charge })
	sc.car_out = true
	phase(sc, "driving", string.format("%.0f m from you, %.1f m/s, already damaged %s, way %s", d, sc.v_last, tostring(sc.damaged0), tostring(sc.way)))
	return sc
end

local function start_reckless(s: You): (Scene?, string)
	if made_reckless ~= nil and (afk_way == "made" or afk_way == "ram" or (MADE_ON and afk_way == nil)) then
		made_ram = afk_way == "ram"
		local why_not = (made_reckless :: (You) -> string?)(s)
		if why_not == nil then
			afk_way = nil
			return nil, "made: a car of ours is being made up the road (it turns reckless near you)"
		end
		return nil, "made: " .. why_not
	end
	local car, driver, d, why = road_car(s)
	if car == nil or driver == nil or d == nil then
		return nil, "no car with a driver in reach (" .. why .. ")"
	end
	return begin_reckless(s, car, driver, d, nil), ""
end

-- Car theft: a passer-by walks to a parked car, gets in (the game breaks in its own
-- way if it's locked) and drives off in it: a stolen car on the road.
local function start_cartheft(s: You): (Scene?, string)
	local cars = listed(s.x, s.y, s.z, SCAN_M, 2, "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM")
	local people, why = people_ahead(s)
	local best, best_thief, best_d, best_score = nil, nil, 0, -1.0
	local parked = 0
	for _, car in cars do
		if car ~= s.car and not in_scene(car) and speed(car) < 0.3 then
			local cx, cy, cz = position(car)
			local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
			if cx ~= nil and cy ~= nil and cz ~= nil and math.abs(cz - s.z) <= HEIGHT_M and not valid(driver) then
				local d = dist2(cx, cy, s.x, s.y)
				local dot = if d > 0.1 then ((cx - s.x) * s.fx + (cy - s.y) * s.fy) / d else 0
				local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
				if d >= (afk_near or NEAR_M) and d <= FAR_M and dot >= AHEAD_DOT and law ~= true and road_vehicle(car) then
					parked += 1
					local seen: boolean? = nil -- the car in view (asked once, only if someone is near it)
					for _, c in people do
						local pd = dist2(c.x, c.y, cx, cy)
						if pd >= 4 and pd <= 30 then
							if seen == nil then
								local _, screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", car)
								seen = screen == true and clear_view(s, cx, cy, cz + 0.3)
							end
							local score = (if seen then 2 else 0) + (if c.screen then 1 else 0) + dot - pd / 30
							if score > best_score then
								best, best_thief, best_d, best_score = car, c, d, score
							end
						end
					end
				end
			end
		end
	end
	if best == nil or best_thief == nil then
		return nil, string.format("no parked car with someone near it (%d parked in reach; %s)", parked, why)
	end
	local car, thief = best :: string, best_thief :: Cand
	local x, y, z = position(car)
	local sc = new_scene("cartheft", x or thief.x, y or thief.y, z or thief.z)
	sc.suspect, sc.car, sc.people = thief.p, car, { thief.p }
	hold(thief.p, true)
	keep(thief.p)
	first("TASK::TASK_GO_TO_ENTITY", "a passer-by to a parked car")
	call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", thief.p, car, -1, 2.0, 1.0)
	phase(sc, "walk", string.format("%s walks to a parked car %.0f m from you", describe(thief.p), best_d))
	return sc, ""
end

local function step_cartheft(sc: Scene, s: You)
	local car, thief = sc.car :: string, sc.suspect :: string
	if not valid(car) or not valid(thief) or dead(thief) then
		finish(sc, "the car or the thief is gone")
		return
	end
	if sc.phase == "walk" then
		local ax, ay = position(thief)
		local bx, by = position(car)
		local d = if ax ~= nil and bx ~= nil then dist2(ax, ay :: number, bx, by :: number) else 99
		if d <= 3.5 or sc.t > 20 then
			first("TASK::TASK_ENTER_VEHICLE", "a passer-by, a parked car's driver seat")
			call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", thief, car, 20000, -1, 1.0, 0)
			phase(sc, "breaking_in", string.format("%.1f m from the car", d))
		end
	elseif sc.phase == "breaking_in" then
		local _, at_wheel = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
		if at_wheel == thief then
			real_driver(sc, true)
			call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", thief, 0.8)
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", thief, car, 22.0, KEEP_SEAT_FLAGS, false)
			vise.events.emit("police.suspect_car", { car = to_hex(car), person = to_hex(thief), on = true, stolen = true, blip = false,
				run = if math.random() < 0.5 then true else nil, charge = KINDS.cartheft.charge })
			sc.car_out = true
			sc.hold_s = math.random(25, 40)
			phase(sc, "driving", string.format("in after %.0f s; drives off in it", sc.t))
		elseif sc.t > 25 then
			let_be(thief)
			phase(sc, "after", "couldn't get in; walks off")
		end
	elseif sc.phase == "driving" then
		if sc.t >= sc.hold_s then
			phase(sc, "after", "out of sight")
			finish(sc, "drove off in it")
		end
	end
	local _ = s
end

local STARTERS: { [string]: (You) -> (Scene?, string) } = {
	mugging = start_mugging, fight = start_fight, snatch = start_snatch, reckless = start_reckless,
	cartheft = start_cartheft,
}

-- The kinds that fit: in a car on the move, the road; on foot, the street.
local function kinds_for(s: You): { string }
	local list = table.clone(FOOT_KINDS)
	if s.in_car and s.v > 5 then
		table.insert(list, "reckless")
		table.insert(list, "reckless")
	end
	for i = #list, 2, -1 do
		local j = math.random(i)
		list[i], list[j] = list[j], list[i]
	end
	return list
end

-- A crime under way: listed, said on the bus, its people saved (for a reload).
local function open_scene(sc: Scene)
	table.insert(scenes, sc)
	last_crime = { x = sc.x, y = sc.y }
	vise.events.emit("police.world_crime", { id = sc.id, kind = sc.kind, on = true, x = sc.x, y = sc.y, z = sc.z,
		suspect = if sc.suspect ~= nil then to_hex(sc.suspect :: string) else nil,
		victim = if sc.victim ~= nil then to_hex(sc.victim :: string) else nil,
		car = if sc.car ~= nil then to_hex(sc.car :: string) else nil })
	save_people()
end

local function try_crime(s: You, only: string?): boolean
	if last_crime ~= nil and only == nil and dist2(last_crime.x, last_crime.y, s.x, s.y) < APART_M * 0.5 then
		return false -- you're still where the last one was
	end
	local reasons = {}
	for _, kind in (if only ~= nil then { only } else kinds_for(s)) do
		local start = STARTERS[kind]
		if start ~= nil then
			local sc, why = start(s)
			if sc ~= nil then
				if last_crime ~= nil and only == nil and dist2(last_crime.x, last_crime.y, sc.x, sc.y) < APART_M then
					-- Too near the last one: it never happened.
					finish(sc, "too near the last one")
					table.insert(reasons, kind .. ": too near the last one")
				else
					open_scene(sc)
					return true
				end
			else
				table.insert(reasons, kind .. ": " .. why)
			end
		end
	end
	-- As few lines as hold it whole (VISE cuts a line at 256 characters), a kind's reason
	-- never split; the same reason twice (reckless is listed twice in a car) once.
	local function say(text: string)
		log("no crime this time: " .. (if #text > 210 then string.sub(text, 1, 207) .. "..." else text))
	end
	local line, seen = "", {}
	for _, r in reasons do
		if not seen[r] then
			seen[r] = true
			if line ~= "" and #line + 2 + #r > 210 then
				say(line)
				line = ""
			end
			line = if line == "" then r else line .. "; " .. r
		end
	end
	if line ~= "" then
		say(line)
	end
	return false
end

-- Stepping in -------------------------------------------------------------

local function witness_rows(sc: Scene)
	local v = sc.victim
	if v == nil then
		return
	end
	local rows = { { key = "w_what", words = "What happened?" }, { key = "w_who", words = "What did they look like?" },
		{ key = "w_way", words = "Which way did they go?" }, { key = "w_hurt", words = "Are you hurt?" },
		{ key = "w_free", words = "Thanks, you're free to go" } }
	vise.events.emit("police.stopped", { person = to_hex(v) })
	vise.events.emit("police.rows", { person = to_hex(v), rows = rows })
	sc.witness_out = true
end

local function step_in(sc: Scene, how: string, s: You)
	if sc.yours or sc.ended then
		return
	end
	sc.yours, sc.how = true, how
	local k = KINDS[sc.kind]
	log(string.format("%s %s: you stepped in (%s) in phase %s", sc.kind, sc.id, how, sc.phase))
	local others = {}
	for _, p in sc.people do
		if p ~= sc.suspect and p ~= sc.victim then
			table.insert(others, to_hex(p))
		end
	end
	-- A part that runs whole scenes answers inside this emit (police.scene_take).
	vise.events.emit("police.witnessed", {
		id = sc.id, kind = sc.kind, title = k.title, charge = k.charge, how = how,
		suspect = if sc.suspect ~= nil then to_hex(sc.suspect :: string) else nil,
		victim = if sc.victim ~= nil then to_hex(sc.victim :: string) else nil,
		others = others, car = if sc.car ~= nil then to_hex(sc.car :: string) else nil,
		x = sc.x, y = sc.y, z = sc.z,
	})
	local taker = sc.handed
	if taker ~= nil then
		log(string.format("%s %s: taken over by %s", sc.kind, sc.id, taker))
		finish(sc, "handed to " .. taker)
		return
	end
	local suspect = sc.suspect
	if suspect ~= nil and valid(suspect) then
		vise.events.emit("police.profile", { person = to_hex(suspect), kind = "hiding", find = k.find, charge = k.find_charge })
		vise.events.emit("police.charge", { person = to_hex(suspect), what = k.charge })
		blip(sc, suspect, "suspect", "Suspect", true)
	end
	if on_road(sc) then
		-- A pulled-over car: the stop is traffic's; the dispatcher already has it.
		hold(suspect, false)
		phase(sc, "yours", "a traffic stop now")
		return
	end
	-- A fight: both stop being fighters first.
	if sc.kind == "fight" then
		for _, p in sc.people do
			if valid(p) then
				for _, attr in FIGHT_ATTRIBUTES do
					call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", p, attr, false)
				end
			end
		end
	end
	-- The suspect reacts to you: runs, gives up, or (you on foot, close) fights.
	-- After an Order police_duty has already had them stop, run or fight.
	local roll = math.random()
	local how_r = "give_up"
	if how == "Order" then
		how_r = "ordered"
	elseif roll < RUN_ODDS then
		how_r = "flee"
	elseif not s.in_car and roll < RUN_ODDS + FIGHT_ODDS then
		how_r = "fight"
	end
	sc.reaction = how_r
	if how_r == "ordered" then
		hold(suspect, false) -- police_duty has them
	end
	if how_r ~= "ordered" and suspect ~= nil and valid(suspect) and not taken[suspect :: string] then
		hold(suspect, false)
		if how_r == "give_up" then
			call("TASK::CLEAR_PED_TASKS", "h,b->", suspect, false)
			hold(suspect, true)
			local ok, given = call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", suspect, s.me, HANDS_UP,
				false, false, false, false, false)
			log(string.format("%s %s: the suspect gives up, hands up (task given %s)", sc.kind, sc.id, tostring(ok and given)))
		else
			vise.events.emit("police.resist_now", { person = to_hex(suspect :: string), how = how_r })
			log(string.format("%s %s: the suspect %s", sc.kind, sc.id, if how_r == "flee" then "runs" else "fights you"))
		end
	end
	-- The victim waits for you: they come to a stop and face you.
	local victim = sc.victim
	if victim ~= nil and valid(victim) and not dead(victim) then
		if sc.kind ~= "fight" then
			call("TASK::CLEAR_PED_TASKS", "h,b->", victim, false)
			hold(victim, true)
			call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", victim, s.x, s.y, s.z, 4000)
			witness_rows(sc)
			blip(sc, victim, "victim", "Witness", true)
			speak(victim, "shout")
		elseif sc.reaction ~= "fight" then
			-- A fight's other half stops too: hands up as the first did.
			call("TASK::CLEAR_PED_TASKS", "h,b->", victim, false)
			call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", victim, s.me, HANDS_UP, false, false, false, false, false)
			vise.events.emit("police.profile", { person = to_hex(victim), kind = "hiding" })
			vise.events.emit("police.charge", { person = to_hex(victim), what = "disorderly conduct" })
			blip(sc, victim, "suspect2", "Suspect", true)
		end
	end
	to_you({ k.out }, nil)
	phase(sc, "yours", how_r)
end

-- A witness's answer, by the row picked.
local function witness_answer(sc: Scene, key: string, s: You?)
	local v = sc.victim :: string
	local k = KINDS[sc.kind]
	local who = if sc.suspect ~= nil and valid(sc.suspect) then describe(sc.suspect :: string) else "Someone"
	local Who = string.upper(string.sub(who, 1, 1)) .. string.sub(who, 2)
	local text
	if key == "w_what" then
		text = string.format(k.what, Who)
	elseif key == "w_who" then
		text = who .. ". I'd know them again. They were right in front of me."
		text = string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
	elseif key == "w_way" then
		local vx, vy = position(v)
		local sx, sy = nil, nil
		if sc.suspect ~= nil and valid(sc.suspect) then
			sx, sy = position(sc.suspect)
		end
		local stayed = sc.reaction == "give_up" or sc.reaction == "ordered" or handled[sc.suspect or ""] == true
		if stayed and sx ~= nil and sy ~= nil and vx ~= nil and vy ~= nil and dist2(sx, sy, vx, vy) < 60 then
			text = if dist2(sx, sy, vx, vy) > 3
				then "Right there, " .. compass((sx :: number) - vx, (sy :: number) - (vy :: number)) .. ". That's them. They stopped when you showed up."
				else "That's them, right here. They stopped when you showed up."
		elseif sc.last_x ~= nil and sc.last_y ~= nil and vx ~= nil and vy ~= nil and dist2(sc.last_x, sc.last_y, vx, vy) > 3 then
			text = "That way, " .. compass((sc.last_x :: number) - vx, (sc.last_y :: number) - (vy :: number)) .. ". They were running."
		else
			text = "They're right there. That's them."
		end
	elseif key == "w_hurt" then
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", v)
		local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", v)
		local hurt = ok_h and ok_m and type(h) == "number" and type(m) == "number" and m > 0 and h < m * 0.9
		text = if hurt then "I'm hurt, yeah. It's not bad, I'll get it looked at." else "No, I'm fine. Just shaken up."
	else
		text = "Thank you, officer."
	end
	sc.witness_told[key] = true
	log(string.format("%s %s: the witness answers %s", sc.kind, sc.id, key))
	vise.events.emit("police.notify", { title = "Witness", body = text, kind = "answer" })
	if key == "w_free" then
		speak(v, "thanks")
		sc.witness_out = false
		vise.events.emit("police.let_go", { person = to_hex(v) })
		blip(sc, v, "victim", "Witness", false)
		let_be(v)
		sc.victim = nil
	else
		-- Their list comes back on Interact; the rows stay theirs.
		vise.events.emit("police.rows", { person = to_hex(v), rows = {
			{ key = "w_what", words = "What happened?" }, { key = "w_who", words = "What did they look like?" },
			{ key = "w_way", words = "Which way did they go?" }, { key = "w_hurt", words = "Are you hurt?" },
			{ key = "w_free", words = "Thanks, you're free to go" } } })
	end
	local _ = s
end

-- Each crime, a poll at a time -------------------------------------------

local function near_you(sc: Scene, s: You): number
	local best = math.huge
	for _, p in sc.people do
		if valid(p) then
			local px, py = position(p)
			if px ~= nil and py ~= nil then
				best = math.min(best, dist2(px, py, s.x, s.y))
			end
		end
	end
	if sc.car ~= nil and valid(sc.car) then
		local cx, cy = position(sc.car :: string)
		if cx ~= nil and cy ~= nil then
			best = math.min(best, dist2(cx, cy, s.x, s.y))
		end
	end
	return best
end

-- Did you step in? How, or nil.
local function stepping_in(sc: Scene, s: You, d: number): string?
	if afk_step then
		afk_step = false
		return "AFK test"
	end
	if on_road(sc) then
		return nil -- only a pull-over of its car (police.pulled_over)
	end
	if s.in_car and s.lights and d <= LIGHTS_M then
		return "your lights"
	end
	if sc.d0 == nil then
		sc.d0 = d
	end
	local played = sc.age >= NEAR_AFTER_S or d < (sc.d0 :: number) - 3
	if played and not s.in_car and d <= FOOT_M then
		return "on foot close by"
	end
	if played and s.in_car and s.v < 1.5 and d <= STOP_M then
		return "you stopped by it"
	end
	if not s.in_car and d <= 40 and polls % LOCKON_EVERY == 0 then
		local ok_id, id = call("PLAYER::PLAYER_ID", "->i32")
		if ok_id and type(id) == "number" then
			local target = buffer.create(16)
			local ok, got = call("PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY", "i32,buf,b,b->b", id, target, true, false)
			if ok and got == true then
				local h = buffer.readstring(target, 0, 16)
				if table.find(sc.people, h) ~= nil then
					return "lock-on"
				end
			end
		end
	end
	return nil
end

local function step_mugging(sc: Scene, s: You)
	local sus, vic = sc.suspect :: string, sc.victim :: string
	if not valid(sus) or not valid(vic) or dead(sus) or dead(vic) then
		finish(sc, "someone in it is gone")
		return
	end
	if sc.phase == "approach" then
		local ax, ay = position(sus)
		local bx, by = position(vic)
		local d = if ax ~= nil and bx ~= nil then dist2(ax, ay :: number, bx, by :: number) else 99
		if d <= 2.4 or sc.t > 12 then
			first("TASK::_TASK_INTIMIDATED_2", "a passer-by as the threat")
			local ok, given = call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", vic, sus, HANDS_UP,
				false, false, false, false, false)
			if ax ~= nil and ay ~= nil then
				call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", sus, bx or ax, by or ay, sc.z, 2000)
			end
			speak(vic, "scared")
			speak(sus, "threat")
			sc.hold_s = math.random(6, 9)
			phase(sc, "robbing", string.format("%.1f m apart; hands-up task %s", d, tostring(ok and given)))
		end
	elseif sc.phase == "robbing" then
		if sc.t >= 3 and sc.t < 3.3 then
			speak(vic, "scared")
		end
		if sc.t >= sc.hold_s then
			first("TASK::TASK_FLEE_PED", "from a passer-by")
			call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", sus, vic, 0, 0)
			call("TASK::CLEAR_PED_TASKS", "h,b->", vic, false)
			sc.hold_s = math.random(5, 8)
			phase(sc, "getaway", "the mugger runs with the wallet")
		end
	elseif sc.phase == "getaway" then
		if sc.t >= 0.5 and sc.t < 0.8 then
			speak(vic, "shout")
			local sx, sy, sz = position(sus)
			if sx ~= nil then
				call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", vic, sx, sy, sz, 3000)
			end
		end
		if sc.t >= sc.hold_s then
			let_be(vic)
			phase(sc, "after", "the victim walks on")
		end
	end
end

local function step_fight(sc: Scene, s: You)
	local a, b = sc.suspect :: string, sc.victim :: string
	if not valid(a) or not valid(b) or dead(a) or dead(b) then
		finish(sc, "someone in it is gone")
		return
	end
	if sc.phase == "words" then
		if sc.t >= 0.6 and sc.t < 0.9 then
			speak(b, "threat")
		end
		if sc.t >= 3 then
			first("TASK::TASK_COMBAT_PED", "two passers-by")
			for _, pair in { { a, b }, { b, a } } do
				for _, attr in FIGHT_ATTRIBUTES do
					call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", pair[1], attr, true)
				end
				call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", pair[1], pair[2], 0, 0, 0, 0)
			end
			speak(a, "fight")
			sc.hold_s = math.random(12, 20)
			phase(sc, "fighting")
		end
	elseif sc.phase == "fighting" then
		local function health(p: string): number
			local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", p)
			local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", p)
			if ok_h and ok_m and type(h) == "number" and type(m) == "number" and m > 0 then
				return h / m
			end
			return 1
		end
		local ha, hb = health(a), health(b)
		if sc.t >= 2 and math.floor(sc.t * 4) % 16 == 0 then
			local _, st = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", a, COMBAT_TASK, false)
			log(string.format("fight %s: health %.0f%% / %.0f%%; combat task %s", sc.id, ha * 100, hb * 100, tostring(st)))
		end
		if sc.t >= sc.hold_s or ha < 0.55 or hb < 0.55 then
			local loser, winner = if ha < hb then a else b, if ha < hb then b else a
			for _, attr in FIGHT_ATTRIBUTES do
				call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", a, attr, false)
				call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", b, attr, false)
			end
			call("TASK::CLEAR_PED_TASKS", "h,b->", winner, false)
			call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", loser, winner, 0, 0)
			speak(winner, "threat")
			sc.suspect, sc.victim = winner, loser
			sc.hold_s = 4
			phase(sc, "split", string.format("health %.0f%% / %.0f%%", ha * 100, hb * 100))
		end
	elseif sc.phase == "split" then
		if sc.t >= sc.hold_s then
			let_be(sc.suspect)
			phase(sc, "after", "the winner walks off")
		end
	end
	local _ = s
end

local function step_snatch(sc: Scene, s: You)
	local sus, vic = sc.suspect :: string, sc.victim :: string
	if not valid(sus) or not valid(vic) or dead(sus) or dead(vic) then
		finish(sc, "someone in it is gone")
		return
	end
	if sc.phase == "run_in" then
		local ax, ay = position(sus)
		local bx, by = position(vic)
		local d = if ax ~= nil and bx ~= nil then dist2(ax, ay :: number, bx, by :: number) else 99
		if d <= 1.8 or sc.t > 10 then
			call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", sus, vic, 0, 0)
			call("TASK::CLEAR_PED_TASKS", "h,b->", vic, false)
			speak(vic, "shout")
			sc.hold_s = 1.5
			phase(sc, "grabbed", string.format("%.1f m apart", d))
		end
	elseif sc.phase == "grabbed" then
		if sc.t >= sc.hold_s then
			-- The victim gives chase a few steps, shouting.
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", vic, sus, -1, 1.0, 2.0)
			sc.hold_s = math.random(5, 7)
			phase(sc, "chasing")
		end
	elseif sc.phase == "chasing" then
		if sc.t >= 2 and sc.t < 2.3 then
			speak(vic, "shout")
		end
		if sc.t >= sc.hold_s then
			call("TASK::CLEAR_PED_TASKS", "h,b->", vic, false)
			local sx, sy, sz = position(sus)
			if sx ~= nil then
				call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", vic, sx, sy, sz, 4000)
			end
			sc.hold_s = 6
			phase(sc, "gave_up", "the victim stops, out of breath")
		end
	elseif sc.phase == "gave_up" then
		if sc.t >= sc.hold_s then
			let_be(vic)
			phase(sc, "after", "the victim walks on")
		end
	end
	local _ = s
end

-- Live (06:28): once a car's driver is tasked the game may put a new ped at the wheel; the
-- handle we held then reads health 0 ("dead") and the real driver drives calmly. Whoever is
-- at the wheel is the suspect: they get the hold and the drive task again.
local function adopt_driver(sc: Scene, car: string, driver: string, v: number, flags: number): string
	if not valid(car) then
		return driver
	end
	local _, seated = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
	if not valid(seated) or seated == driver or dead(seated) then
		return driver
	end
	local new = seated :: string
	local _, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", driver)
	log(string.format("%s %s: the game put someone new at the wheel (the one we had reads health %s): %s drives now",
		sc.kind, sc.id, tostring(h), describe(new)))
	local i = table.find(sc.people, driver)
	if i ~= nil then
		sc.people[i] = new
	else
		table.insert(sc.people, new)
	end
	sc.suspect = new
	hold(new, true)
	keep(new)
	call("PED::SET_DRIVER_ABILITY", "h,f32->", new, 0.35)
	call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", new, 1.0)
	call("PED::SET_DRIVER_RACING_MODIFIER", "h,f32->", new, 1.0)
	call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", new, car, v, flags, false)
	if sc.car_out then
		vise.events.emit("police.suspect_car", { car = to_hex(car), person = to_hex(new), on = true, blip = false,
			stolen = if sc.kind == "cartheft" then true else nil, charge = KINDS[sc.kind].charge })
	end
	save_people()
	return new
end

local function step_reckless(sc: Scene, s: You)
	if (sc.trace or 0) > 0 then
		trace(sc, string.format("poll %.2f s", sc.age))
		sc.trace = (sc.trace :: number) - 1
	end
	local car = sc.car :: string
	local driver = adopt_driver(sc, car, sc.suspect :: string, if sc.hit then RECKLESS_V + 4 else RECKLESS_V, KEEP_SEAT_FLAGS)
	-- Live (05:45): the game said "dead" of a driver still driving at 12.5 m/s, 2 s in. A dead
	-- driver can't drive: dead counts only once the car has stopped, or 20 s on end.
	local said_dead = valid(driver) and dead(driver)
	if said_dead then
		sc.dead_s = (sc.dead_s or 0) + POLL_MS / 1000
		if sc.dead_s <= POLL_MS / 1000 then
			local _, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", driver)
			local _, seated = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
			log(string.format("%s %s: the game says the driver is dead, the car at %.1f m/s (health %s, at the wheel %s)", sc.kind, sc.id,
				speed(car), tostring(h), tostring(seated == driver)))
		end
	else
		sc.dead_s = 0
	end
	local truly_dead = said_dead and ((speed(car) < 1.0 and (sc.dead_s or 0) >= 2) or (sc.dead_s or 0) >= 20)
	if not valid(car) or not valid(driver) or truly_dead then
		finish(sc, if not valid(car) then string.format("the car is gone (the game removed it; last %.0f m from you, %.1f m/s)", sc.d_last or -1, sc.v_last)
			elseif not valid(driver) then "the driver is gone (the game removed them)"
			else string.format("the driver is dead (a crash at %.1f m/s?)", sc.v_last))
		return
	end
	local v = speed(car)
	if sc.phase == "driving" then
		if sc.t >= 0.5 and sc.t < 0.8 and sc.way ~= "watch" then -- watch: nothing done at all
			call("TASK::SET_DRIVE_TASK_CRUISE_SPEED", "h,f32->", driver, RECKLESS_V)
			call("TASK::SET_DRIVE_TASK_MAX_CRUISE_SPEED", "h,f32->", driver, RECKLESS_V + 10)
		end
		-- Now and then it goes for a parked car ahead (the first 6 s, if there's one).
		if sc.want_ram and not sc.hit and sc.ram == nil and sc.t < 6 then
			local t, td = ram_target(sc, s)
			if t ~= nil then
				sc.ram, sc.ram_until, sc.want_ram = t, sc.t + 6, false
				local tx, ty, tz = position(t)
				call(DRIVE_TO, "h,h,v3,f32,i32,u32,i32,f32,f32->", driver, car, tx, ty, tz, RAM_V, 0, 0, RAM_FLAGS, 0.0, 0.0)
				local _, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", t)
				log(string.format("%s %s: swerves at a parked car %.0f m ahead of it (model %s, %.0f m from you)", sc.kind, sc.id, td,
					tostring(model), if tx ~= nil and ty ~= nil then dist2(tx, ty, s.x, s.y) else -1))
			end
		elseif sc.ram ~= nil and not sc.hit and sc.t >= (sc.ram_until or 0) then
			sc.ram = nil
			reckless_drive(sc, driver, car, RECKLESS_V)
			log(string.format("%s %s: missed the parked car, drives on", sc.kind, sc.id))
		end
		-- It hit something: a sudden stop it didn't brake for, or the game says a vehicle damaged it.
		local _, damaged = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ANY_VEHICLE", "h->b", car)
		local jolt = sc.v_last - v >= 8.0
		if not sc.hit and ((damaged == true and not sc.damaged0) or jolt) then
			sc.hit = true
			sc.kind = "hit_run"
			sc.ram = nil
			local x, y = position(car)
			sc.x, sc.y = x or sc.x, y or sc.y
			vise.events.emit("police.suspect_car", { car = to_hex(car), person = to_hex(driver), on = true, blip = false,
				run = if math.random() < 0.6 then "wanted" else nil, charge = KINDS.hit_run.charge })
			reckless_drive(sc, driver, car, RECKLESS_V + 4)
			log(string.format("reckless %s: it hit something (%s) and keeps going: hit and run", sc.id,
				if jolt then string.format("%.0f to %.0f m/s", sc.v_last, v) else "damaged by a vehicle"))
		end
		if math.floor(sc.t * 4) % 40 == 0 then -- every 10 s
			local cx, cy = position(car)
			log(string.format("%s %s: %.1f m/s, %.0f m from you", sc.kind, sc.id, v,
				if cx ~= nil and cy ~= nil then dist2(cx, cy, s.x, s.y) else -1))
		end
		if sc.t >= sc.hold_s then
			phase(sc, "after", "calms down")
			finish(sc, "drove on")
		end
	end
	sc.v_last = v
	local cx, cy = position(car)
	if cx ~= nil and cy ~= nil then
		sc.d_last = dist2(cx, cy, s.x, s.y)
	end
end

local STEPPERS: { [string]: (Scene, You) -> () } = {
	mugging = step_mugging, fight = step_fight, snatch = step_snatch, reckless = step_reckless, hit_run = step_reckless,
	cartheft = step_cartheft,
}

-- The call to all units about a crime you drove past (it did happen).
local pending_tie: { at: number, clips: { string }, kind: string }? = nil
local function tie_in(sc: Scene)
	local k = KINDS[sc.kind]
	if k == nil or sc.yours then
		return
	end
	local clips = { k.all }
	if (sc.kind == "hit_run" or (sc.kind == "cartheft" and sc.car_out)) and sc.car ~= nil and valid(sc.car) then
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", sc.car)
		local entry = if ok and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] else nil
		if entry ~= nil then
			table.insert(clips, "ch_desc")
			table.insert(clips, "car_" .. entry[1])
		end
	end
	pending_tie = { at = now + between(CHATTER_TIE_S), clips = clips, kind = sc.kind }
end

local function scene_poll(sc: Scene, s: You)
	sc.t += POLL_MS / 1000
	sc.age += POLL_MS / 1000
	sc.kept += POLL_MS / 1000
	if sc.kept >= KEEP_S / 2 then
		sc.kept = 0
		for _, p in sc.people do
			keep(p)
		end
	end
	if sc.suspect ~= nil and valid(sc.suspect) then
		local sx, sy = position(sc.suspect :: string)
		if sx ~= nil then
			sc.last_x, sc.last_y = sx, sy
		end
	end
	local d = near_you(sc, s)
	if not sc.seen then
		for _, p in sc.people do
			local _, screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", p)
			if screen == true then
				sc.seen = true
				log(string.format("%s %s: on your screen (%.0f m)", sc.kind, sc.id, d))
				break
			end
		end
	end
	if sc.yours then
		-- Yours: the other parts have the suspect; the witness waits for you.
		if d > WITNESS_WAIT_M then
			sc.quiet += POLL_MS / 1000
		else
			sc.quiet = 0
		end
		local victim = sc.victim
		if victim ~= nil and (not valid(victim) or dead(victim :: string)) then
			sc.victim = nil
		end
		local suspect_done = sc.suspect == nil or not valid(sc.suspect) or sc.phase == "done"
		if sc.quiet >= 20 or sc.age >= YOURS_GIVE_UP_S or (suspect_done and sc.victim == nil) then
			finish(sc, if sc.quiet >= 20 then "you left it" elseif sc.age >= YOURS_GIVE_UP_S then "ten minutes on" else "all done")
		end
		return
	end
	local how = sc.pending_how or stepping_in(sc, s, d)
	if how ~= nil then
		step_in(sc, how, s)
		return
	end
	local step = STEPPERS[sc.kind]
	if step ~= nil and sc.phase ~= "after" then
		step(sc, s)
	end
	if sc.ended then
		tie_in(sc)
		return
	end
	if sc.phase == "after" then
		local gone = sc.suspect == nil or not valid(sc.suspect) or near_you(sc, s) > 90 or sc.t > 20
		if gone then
			finish(sc, if sc.seen then "played out" else "played out unseen")
			tie_in(sc)
		end
	elseif d > GONE_M then
		finish(sc, "you left it behind")
		tie_in(sc)
	end
end

-- Other units ---------------------------------------------------------------

local units = Units.new({
	call = call,
	log = function(m: string)
		log(m)
	end,
	vise = vise,
	ped_type = function(): number?
		return ped_type
	end,
})
type Ambient = { u: any, sign: string, born: number, said: boolean, closest: number, seen: number, reckless: boolean?, ram: boolean? }
local ambient: { Ambient } = {}

-- The road node nearest a point (as units.luau finds one).
-- The nearest road to a point, and the road's heading (as patrol.luau and units.luau
-- read it: its way is (-sin h, cos h); a value past 2 pi is taken as degrees).
local function road_point(x: number, y: number, z: number): (number?, number?, number?, number?)
	local pos, dir = buffer.create(16), buffer.create(4)
	local ok, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b", x, y, z, pos, dir, 1)
	if not ok or found ~= true then
		return nil, nil, nil, nil
	end
	local nx, ny, nz = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
	if nx ~= nx or ny ~= ny or nz ~= nz or math.abs(nx) > 1e6 or math.abs(ny) > 1e6 then
		return nil, nil, nil, nil
	end
	local h = buffer.readf32(dir, 0)
	if h ~= h or math.abs(h) > 1e4 then
		h = 0
	elseif math.abs(h) > 2 * math.pi + 0.01 then
		h = math.rad(h)
	end
	return nx, ny, nz, h
end

local function free_sign(): string?
	local used = {}
	for _, a in ambient do
		used[a.sign] = true
	end
	local free = {}
	for _, s in SIGNS do
		if not used[s] then
			table.insert(free, s)
		end
	end
	if #free == 0 then
		return nil
	end
	return pick(free)
end

-- A unit's roads: the game finds a road only near the point asked (live: most points 120-320 m
-- out found none, those near a road did). So many points are tried, 3 a poll: its start on a
-- fan ahead of you, its end on your own way behind you (when you drive) or a fan behind.
type UnitSearch = {
	sign: string, call: { clip: string, code3: boolean }, why: string, along: boolean,
	road_note: string, misses: { string }, -- why the first points along your road failed
	purpose: string?, car_model: string?, ped_model: string?, -- "reckless": a car of our own (made_reckless)
	fromc: { { x: number, y: number, r: number } }, toc: { { x: number, y: number, r: number } },
	i: number, j: number, from: { x: number, y: number, z: number }?, ahead: number, found: { string },
}
local unit_search: UnitSearch? = nil
local trail: { { x: number, y: number } } = {} -- where you drove, every 2 s (the last 2 minutes)

local function fan(s: You, rs: { number }, degs: { number }): { { x: number, y: number, r: number } }
	local out = {}
	for _, r in rs do
		for _, deg in degs do
			local a = math.rad(deg)
			local dx, dy = s.fx * math.cos(a) - s.fy * math.sin(a), s.fx * math.sin(a) + s.fy * math.cos(a)
			table.insert(out, { x = s.x + dx * r, y = s.y + dy * r, r = r })
		end
	end
	return out
end

-- The points a car of ours may start from (ahead of you) and drive to (behind you).
local function unit_points(s: You): ({ { x: number, y: number, r: number } }, { { x: number, y: number, r: number } }, boolean, string)
	local toc = {}
	for i = #trail, 1, -1 do
		local t = trail[i]
		local d = dist2(t.x, t.y, s.x, s.y)
		if d >= 100 and d <= 320 and #toc < 6 then
			table.insert(toc, { x = t.x, y = t.y, r = d })
		end
	end
	for _, c in fan(s, { 250, 180, 120 }, { 180, 150, -150, 120, -120, 90, -90 }) do
		table.insert(toc, c)
	end
	local fromc = {}
	-- First along the road you're on (or nearest you): from up it ahead of you to down it
	-- behind you, so the unit drives right past you.
	-- (Nearer points than the fans: the game finds a road only near the point asked, and a
	-- road soon bends.)
	local rx, ry, _rz, h = road_point(s.x, s.y, s.z)
	local road_note = "no road near you"
	if rx ~= nil and ry ~= nil and h ~= nil and dist2(rx, ry, s.x, s.y) < 40 then
		local ux, uy = -math.sin(h), math.cos(h)
		if ux * s.fx + uy * s.fy < 0 then
			ux, uy = -ux, -uy
		end
		road_note = string.format("your road %.0f m away, heading %.2f", dist2(rx, ry, s.x, s.y), h)
		for _, r in { 160, 130, 100 } do
			table.insert(fromc, { x = rx + ux * r, y = ry + uy * r, r = r })
		end
		for k, r in { 200, 140, 100 } do
			table.insert(toc, k, { x = rx - ux * r, y = ry - uy * r, r = r })
		end
	elseif rx ~= nil and ry ~= nil then
		road_note = string.format("the nearest road %.0f m away", dist2(rx, ry, s.x, s.y))
	end
	for _, c in fan(s, { between(UNIT_FROM_M), 160, 120 }, { 0, 20, -20, 40, -40, 60, -60 }) do
		table.insert(fromc, c)
	end
	return fromc, toc, #fromc > 21, road_note
end

local function send_unit(s: You, why: string): boolean
	local sign = free_sign()
	if sign == nil or unit_search ~= nil then
		return false
	end
	local fromc, toc, along, road_note = unit_points(s)
	unit_search = {
		sign = sign, call = pick(UNIT_CALLS), why = why, along = along, road_note = road_note, misses = {},
		fromc = fromc, toc = toc,
		i = 0, j = 0, from = nil, ahead = 0, found = {},
	}
	return true
end

-- A reckless car of the living world's own (live 09:1x: a street driver taken over loses
-- the driver 1-3 s later, whatever is asked of them, while units.luau's own drivers keep
-- their seat): units.luau makes a car and a driver like the ones on the street around you
-- on the road ahead, it drives your way, and near you it's a reckless driver like any.
-- Returns nil once asked for, or why not.
made_reckless = function(s: You): string?
	if unit_search ~= nil then
		return "a road search is going"
	end
	for _, a in ambient do
		if a.reckless then
			return "a reckless car is already on its way"
		end
	end
	local car_model, ped_model = nil, nil
	for _, car in listed(s.x, s.y, s.z, 130.0, 2, "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM") do
		if car ~= s.car and speed(car) > 3 and road_vehicle(car) then
			local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
			local ok, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
			if law ~= true and ok and type(m) == "string" and tonumber(m) ~= 0 then
				car_model = m
				break
			end
		end
	end
	if ped_type ~= nil then
		for _, p in listed(s.x, s.y, s.z, SCAN_M, ped_type :: number, "MISC::_GET_PED_FROM_INDEXED_ITEM") do
			if p ~= s.me and not dead(p) then
				local _, human = call("PED::IS_PED_HUMAN", "h->b", p)
				local _, cop = call("PED::_IS_PED_A_COP", "h->b", p)
				local ok, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", p)
				if human == true and cop == false and ok and type(m) == "string" and tonumber(m) ~= 0 then
					ped_model = m
					break
				end
			end
		end
	end
	if car_model == nil or ped_model == nil then
		return string.format("no car or person on the street to copy (car %s, person %s)", tostring(car_model), tostring(ped_model))
	end
	local fromc, toc, along, road_note = unit_points(s)
	unit_search = {
		sign = "", call = { clip = "", code3 = false }, why = "a reckless car", along = along, road_note = road_note, misses = {},
		fromc = fromc, toc = toc,
		i = 0, j = 0, from = nil, ahead = 0, found = {},
		purpose = "reckless", car_model = car_model, ped_model = ped_model,
	}
	return nil
end

local function order_made(s: You, q: UnitSearch, _to: { x: number, y: number, z: number }, _back: number)
	-- It drives to the road beside you (live 10:3x: sent on to a point behind you, it took
	-- another road and never came near); it turns reckless long before it gets there.
	local at = { x = s.x, y = s.y, z = s.z }
	local rx, ry, rz = road_point(s.x, s.y, s.z)
	if rx ~= nil and ry ~= nil and rz ~= nil and dist2(rx, ry, s.x, s.y) < 40 then
		at = { x = rx, y = ry, z = rz }
	end
	local u = units.order({
		kind = "ambient", name = "a reckless car", car_model = q.car_model, crew_models = { q.ped_model },
		seats = { -1 }, code3 = false, from = q.from, at = at, no_move_up = true,
		data = { world = true, reckless = true },
	})
	if u == nil then
		return
	end
	if u.from == nil then
		units.finish(u, "this units.luau has no spec.from")
		log("no reckless car: units.luau can't start one on a road away from you yet (spec.from)")
		return
	end
	table.insert(ambient, { u = u, sign = "", born = now, said = false, closest = math.huge, seen = 0, reckless = true, ram = made_ram })
	made_ram = false
	log(string.format("a reckless car being made: from %.0f m ahead, driving to the road beside you (%d + %d road look-ups; car %s, driver %s)",
		q.ahead, q.i, q.j, tostring(q.car_model), tostring(q.ped_model)))
end

local function order_unit(s: You, q: UnitSearch, to: { x: number, y: number, z: number }, back: number)
	if q.purpose == "reckless" then
		order_made(s, q, to, back)
		return
	end
	local sign, call_pick = q.sign, q.call
	local code3 = call_pick.code3
	local from = q.from :: { x: number, y: number, z: number }
	local u = units.order({
		kind = "ambient", name = SIGN_WORDS[sign], car_model = Units.POLICE_CAR, preset = Units.POLICE_PRESET,
		crew_models = { pick(Units.OFFICERS), pick(Units.OFFICERS) }, seats = { -1, 0 }, code3 = code3,
		from = from, at = to, no_move_up = true,
		data = { world = true, sign = sign },
	})
	if u == nil then
		return
	end
	if u.from == nil then
		-- This units.luau can't start a unit away from you: it would come to you instead.
		units.finish(u, "this units.luau has no spec.from")
		log("no unit: units.luau can't start one on a road away from you yet (spec.from)")
		return
	end
	table.insert(ambient, { u = u, sign = sign, born = now, said = false, closest = math.huge, seen = 0 })
	log(string.format("unit %s sent on its own call (%s, %s): from %.0f m ahead to %.0f m behind you (%d + %d road look-ups; %s)",
		SIGN_WORDS[sign], call_pick.clip, if code3 then "Code 3" else "Code 2", q.ahead, back, q.i, q.j,
		if q.along and q.i <= 3 and q.j <= 3 then "along your road"
			else string.format("not quite along your road: %s; %s", q.road_note, if #q.misses > 0 then table.concat(q.misses, ", ") else "-")))
	-- The radio first: Dispatch gives it the call, it answers.
	chatter({ { who = "dispatch", clips = { "ch_s_" .. sign, call_pick.clip } }, { who = sign, clips = { "ch_s_" .. sign, pick(ACKS) } } },
		"unit " .. SIGN_WORDS[sign] .. " " .. q.why)
end

local function unit_search_step(s: You)
	local q = unit_search
	if q == nil then
		return
	end
	for _ = 1, 3 do
		if q.from == nil then
			q.i += 1
			local c = q.fromc[q.i]
			if c == nil then
				unit_search = nil
				log(string.format("no unit this time: no road ahead of you (%d points 120-%.0f m ahead looked at)", #q.fromc, q.fromc[1].r))
				return
			end
			local x, y, z = road_point(c.x, c.y, s.z)
			if x ~= nil and y ~= nil and z ~= nil and dist2(x, y, s.x, s.y) >= 60 then
				q.from, q.ahead = { x = x, y = y, z = z }, c.r
			elseif q.along and q.i <= 3 then
				table.insert(q.misses, string.format("start %.0f m: %s", c.r,
					if x == nil or y == nil then "no road" else string.format("a road %.0f m from you", dist2(x :: number, y :: number, s.x, s.y))))
			end
		else
			q.j += 1
			local c = q.toc[q.j]
			if c == nil then
				unit_search = nil
				log(string.format("no unit this time: no road behind or beside you away from its start (%d points looked at; roads found %s m from it)",
					#q.toc, if #q.found > 0 then table.concat(q.found, ", ") else "none"))
				return
			end
			local x, y, z = road_point(c.x, c.y, s.z)
			local from = q.from :: { x: number, y: number, z: number }
			if x ~= nil and y ~= nil and z ~= nil then
				local apart = dist2(x, y, from.x, from.y)
				local far_side = -((x - s.x) * (from.x - s.x) + (y - s.y) * (from.y - s.y))
				table.insert(q.found, string.format("%.0f", apart))
				if apart > 100 and far_side > 0 then
					unit_search = nil
					order_unit(s, q, { x = x, y = y, z = z }, c.r)
					return
				end
				if q.along and q.i <= 3 and q.j <= 3 then
					table.insert(q.misses, string.format("end %.0f m: %.0f m from the start%s", c.r, apart, if far_side > 0 then "" else ", same side"))
				end
			elseif q.along and q.i <= 3 and q.j <= 3 then
				table.insert(q.misses, string.format("end %.0f m: no road", c.r))
			end
		end
	end
end

local function units_poll(s: You)
	for i = #ambient, 1, -1 do
		local a = ambient[i]
		local u = a.u
		if u.phase == "gone" then
			table.remove(ambient, i)
			continue
		end
		if a.reckless then
			-- Our own reckless car: near you on its way, it's a reckless driver like any.
			if on_duty and u.phase == "drive" and u.car ~= nil and valid(u.car) and #scenes == 0 then
				local cx, cy = position(u.car)
				local d = if cx ~= nil and cy ~= nil then dist2(cx, cy, s.x, s.y) else math.huge
				local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", u.car, -1)
				if d <= RECKLESS_FAR_M and valid(driver) and not dead(driver) then
					units.finish(u, "a reckless driver now (the living world's)")
					table.remove(ambient, i)
					local sc = begin_reckless(s, u.car :: string, driver :: string, d, "made")
					sc.made = true
					sc.want_ram = sc.want_ram or a.ram == true
					open_scene(sc)
					continue
				end
			end
			-- Never near you in time, or there without turning reckless (units.luau would put
			-- its "lights" on there): sent away, a car like any.
			if (now - a.born > 75 or u.phase == "there") and u.phase ~= "leaving" then
				units.dismiss(u, if u.phase == "there" then "a reckless car that got to you untaken" else "a reckless car that never came near")
			end
			continue
		end
		if u.phase ~= "leaving" and u.car ~= nil and valid(u.car) then
			local cx, cy, cz = position(u.car)
			local _, screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", u.car)
			local d = if cx ~= nil and cy ~= nil then dist2(cx, cy, s.x, s.y) else 0
			if u.phase == "drive" then
				a.closest = math.min(a.closest, d)
				-- On screen alone counts a car behind trees and houses (live 08:4x): the map
				-- probe too (clear_view, as for passers-by; the car's roof height).
				if next(menu_open) == nil and screen == true and d < 150 and cx ~= nil and cy ~= nil and cz ~= nil
					and clear_view(s, cx :: number, cy :: number, (cz :: number) + 0.6) then
					a.seen += 1 -- polls it was in clear sight, near enough to see
				end
				if not a.said then
					a.said = true
					log(string.format("unit %s on the road, %.0f m from you, lights: %s", SIGN_WORDS[a.sign], d, tostring(u.lights)))
					-- police.world_unit {name, car, on}: an ambient unit is on the road (on) or
					-- sent on its way (off). For tests and anything that wants to watch it.
					vise.events.emit("police.world_unit", { name = SIGN_WORDS[a.sign], car = to_hex(u.car :: string), on = true })
				end
			end
			-- Past you and out of view, at its call, or out a while: it drives off and the units part lets it go.
			local passed = a.closest < 150 and d > a.closest + UNIT_PASSED_M
			local why = nil
			if u.phase == "there" then
				why = "at its call"
			elseif screen ~= true and now - a.born > 15 and (passed or d > UNIT_GONE_M) then
				why = if passed then "past you" else "far from you, out of view"
			elseif now - a.born > UNIT_MAX_S then
				why = "out long enough"
			end
			if why ~= nil then
				-- units_poll runs every other poll: a.seen counts half-seconds.
				log(string.format("unit %s %s (closest %.0f m, now %.0f m, %.0f s out, in clear sight for %.1f s, lights: %s)",
					SIGN_WORDS[a.sign], why, if a.closest < math.huge then a.closest else -1, d, now - a.born, a.seen * POLL_MS * 2 / 1000,
					tostring(u.lights)))
				units.dismiss(u, why)
				vise.events.emit("police.world_unit", { name = SIGN_WORDS[a.sign], car = to_hex(u.car :: string), on = false })
			end
		end
	end
end

-- Radio chatter: an exchange about something elsewhere.
local function chatter_now(why: string)
	local sign = pick(SIGNS)
	local roll = math.random()
	if roll < 0.4 then
		chatter({ { who = "dispatch", clips = { "ch_s_" .. sign, pick(CALM_CALLS) } }, { who = sign, clips = { "ch_s_" .. sign, pick(ACKS) } } }, why)
	elseif roll < 0.8 then
		local st = pick(STATUS)
		chatter({ { who = sign, clips = { "ch_s_" .. sign, st[1] } }, { who = "dispatch", clips = { "ch_s_" .. sign, st[2] } } }, why)
	else
		chatter({ { who = "dispatch", clips = { pick(BROADCASTS) } } }, why)
	end
end

-- The poll ------------------------------------------------------------------

local function you_now(): You?
	local ok, me = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok or not valid(me) then
		return nil
	end
	local x, y, z = position(me)
	if x == nil or y == nil or z == nil then
		return nil
	end
	local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, true, false)
	local s: You = { me = me, x = x, y = y, z = z, fx = 0, fy = 1, in_car = riding == true, car = nil, v = 0, lights = false }
	if s.in_car then
		local ok_c, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
		if ok_c and valid(car) then
			s.car = car
			s.fx, s.fy = forward(car)
			s.v = speed(car)
			local _, on = call("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", car)
			s.lights = on == true
		end
	else
		s.fx, s.fy = forward(me)
		s.v = speed(me)
	end
	return s
end

-- What a poll costs, in the log once a minute (VISE's clock counts whole ms).
local cost_ms, cost_polls, cost_max, cost_from = 0, 0, 0, nil :: number?
-- (2026-12-19: VISE's fine clock when viduty.luau set it up; vise.stats made a table a read)
local function clock(): number?
	if Prof.on() then
		return Prof.now()
	end
	local ok, st = pcall(function()
		return vise.stats()
	end)
	if ok and type(st) == "table" and type(st.uptime_ms) == "number" then
		return st.uptime_ms
	end
	return nil
end

-- Lag hunt (2026-12-16): a poll of SLOW_POLL_MS or more is logged with what took the time.
-- Each lap is also a piece of viduty.luau's cost lines ("world <lap>").
local LAG: any = { laps = {}, t = nil, said = -100000, SLOW_POLL_MS = 25, keys = {} }
function LAG.lap(name: string)
	if LAG.t == nil then
		return
	end
	local t = clock()
	if t ~= nil then
		local dt = t - LAG.t
		if dt >= 0.5 then
			table.insert(LAG.laps, { name, dt })
		end
		local key = LAG.keys[name]
		if key == nil then
			key = "world " .. name
			LAG.keys[name] = key
		end
		Prof.piece(key, dt)
		LAG.t = t
	end
end

local released_old = false
local units_cleared = false
local function release_old()
	-- People a scene had when the mod last loaded: back to their day.
	released_old = true
	local saved = vise.storage.get("people")
	if type(saved) == "string" and saved ~= "" then
		local n = 0
		for hex in string.gmatch(saved, "%x+") do
			if #hex == 32 then
				let_be(from_hex(hex))
				n += 1
			end
		end
		log(string.format("let %d person(s) from before the reload go back to their day", n))
		vise.storage.remove("people")
	end
	local cars = vise.storage.get("cars")
	if type(cars) == "string" and cars ~= "" then
		local n = 0
		for hex in string.gmatch(cars, "%x+") do
			local car = from_hex(hex)
			if #hex == 32 and valid(car) then
				call("VEHICLE::SET_DISABLE_PRETEND_OCCUPANTS", "h,b->", car, false)
				n += 1
			end
		end
		log(string.format("%d car(s) from before the reload back to the game's own ways", n))
		vise.storage.remove("cars")
	end
end

local function poll_body()
	polls += 1
	now += POLL_MS / 1000
	if not released_old then
		release_old()
	end
	if not ON or not on_duty then
		unit_search = nil
		table.clear(trail)
		held_chatter = nil
		if #scenes > 0 then
			clear_all("off duty")
		end
		if #ambient > 0 then
			-- Sent away; polled until they've gone.
			if not units_cleared then
				units_cleared = true
				units.clear("off duty")
			end
			local s = you_now()
			if s ~= nil and polls % 2 == 0 then
				units.poll(s.me)
				units_poll(s)
			end
		end
		return
	end
	units_cleared = false
	local s = you_now()
	if s == nil then
		return
	end
	you_x, you_y = s.x, s.y
	if dead(s.me) then
		if #scenes > 0 then
			clear_all("you died")
		end
		return
	end
	for i = #scenes, 1, -1 do
		local sc = scenes[i]
		if not sc.ended then
			scene_poll(sc, s)
		end
		if sc.ended then
			table.remove(scenes, i)
			save_people()
		end
	end
	LAG.lap("crime scenes")
	-- A new crime: none going, its time has come, and you're not too busy.
	local want = afk_kind
	local made_coming = false -- our own reckless car on its way counts as a crime under way
	for _, a in ambient do
		made_coming = made_coming or a.reckless == true
	end
	if CRIMES_ON and #scenes == 0 and not made_coming and unit_search == nil and (want ~= nil or now >= next_crime_at) then
		if want == nil and busy() and math.random() > 1 / BUSY_FACTOR then
			next_crime_at = now + RETRY_S * 2
		elseif try_crime(s, want) then
			next_crime_at = now + between(CRIME_S)
		else
			next_crime_at = now + RETRY_S
		end
		afk_kind = nil
	end
	LAG.lap("looking for a new crime")
	-- Other units, half as often as the poll (units.luau counts half-second polls).
	if polls % 2 == 0 then
		units.poll(s.me)
		units_poll(s)
	end
	LAG.lap("patrol units")
	if s.in_car and s.v > 4 and polls % 8 == 0 then
		table.insert(trail, { x = s.x, y = s.y })
		if #trail > 60 then
			table.remove(trail, 1)
		end
	end
	if UNITS_ON and now >= next_unit_at then
		next_unit_at = now + between(UNIT_S) * (if busy() then BUSY_FACTOR else 1)
		if #ambient < 2 then
			send_unit(s, "by the clock")
		end
	end
	if unit_search ~= nil then
		unit_search_step(s)
	end
	LAG.lap("sending units")
	-- The radio: what you drove past comes back as a call to all units; the rest is chatter.
	chatter_held()
	local tie = pending_tie
	if tie ~= nil and now >= tie.at then
		pending_tie = nil
		local parts = { { who = "dispatch", clips = tie.clips } }
		if math.random() < 0.6 then
			local sign = pick(SIGNS)
			table.insert(parts, { who = sign, clips = { "ch_s_" .. sign, "ch_u_check" } })
		end
		chatter(parts, "the " .. tie.kind .. " you drove past")
		next_chatter_at = math.max(next_chatter_at, now + 30)
	end
	if CHATTER_ON and now >= next_chatter_at then
		next_chatter_at = now + between(CHATTER_S) * (if busy() then BUSY_FACTOR else 1)
		chatter_now("by the clock")
	end
end

local function poll()
	local t0 = if on_duty then clock() else nil
	table.clear(LAG.laps)
	LAG.t = t0
	poll_body()
	LAG.lap("the rest (radio chatter)")
	LAG.t = nil
	local t1 = if t0 ~= nil then clock() else nil
	if t0 ~= nil and t1 ~= nil then
		local spent = t1 - t0
		if spent >= LAG.SLOW_POLL_MS and t1 - LAG.said >= 1000 then
			LAG.said = t1
			table.sort(LAG.laps, function(a, b) return a[2] > b[2] end)
			local parts: { string } = {}
			for _, l in LAG.laps do
				table.insert(parts, string.format("%s %.0f ms", l[1], l[2]))
			end
			local steps = if polls % 2 == 0 and type(units.slow_steps) == "table" and #units.slow_steps > 0 then "; unit steps: " .. table.concat(units.slow_steps, ", ") else ""
			log(string.format("slow poll: %.0f ms (%d crime(s), %d unit(s)): %s%s", spent, #scenes, #ambient, table.concat(parts, ", "), steps))
		end
		cost_ms += spent
		cost_polls += 1
		cost_max = math.max(cost_max, spent)
		cost_from = cost_from or t0
		if t1 - (cost_from :: number) >= 60000 then
			log(string.format("tick cost: %d polls in %.0f s, %.3f ms a poll, slowest %.0f ms; %d crime(s), %d unit(s)%s",
				cost_polls, (t1 - (cost_from :: number)) / 1000, cost_ms / cost_polls, cost_max, #scenes, #ambient,
				if busy() then "; you're busy" else ""))
			cost_ms, cost_polls, cost_max, cost_from = 0, 0, 0, t1
		end
	end
end

-- Events --------------------------------------------------------------------

local events = vise.events
-- The bus's local listener (no VISE subscription), or on where a bus has none. Every
-- event this part hears is sent by the mod's own parts (the AFK driver's let_go and
-- traffic_pick are bridged by traffic's own listeners, its afk.press by duty's); only
-- police.duty takes a VISE subscription here (a name the other parts bridge anyway).
local on_local: (string, (any) -> ()) -> () = events.on_local or events.on
events.on("police.duty", function(p: any)
	local on = type(p) == "table" and p.on == true
	if type(p) == "table" and type(p.ped_type) == "number" then
		ped_type = p.ped_type
	end
	if on and not on_duty then
		next_crime_at = now + between(FIRST_CRIME_S)
		next_unit_at = now + between({ UNIT_S[1] / 2, UNIT_S[2] / 2 })
		next_chatter_at = now + between({ 20, 40 })
		last_crime = nil
		log(string.format("on duty: the city comes alive (crimes %s, units %s, chatter %s; first crime in %.0f s)",
			tostring(CRIMES_ON), tostring(UNITS_ON), tostring(CHATTER_ON), next_crime_at - now))
	end
	on_duty = on and ON
end)

on_local("police.partner", function(p: any)
	partner = person_of(p)
end)

for _, name in { "police.order", "police.stopped", "police.hold", "police.arrested", "police.pulled_over" } do
	on_local(name, function(p: any)
		local who = person_of(p)
		if who == nil then
			return
		end
		taken[who] = true
		handled[who] = true
		if name == "police.pulled_over" or name == "police.order" then
			busy_until = math.max(busy_until, now + BUSY_HOLD_S)
		end
		-- Someone in a crime: you stepped in (an Order, a pull-over), or it's another part's now.
		for _, sc in scenes do
			if not sc.ended and table.find(sc.people, who) ~= nil then
				if not sc.yours and (name == "police.order" or name == "police.pulled_over") then
					sc.pending_how = if name == "police.order" then "Order" else "you pulled the car over"
				end
				if sc.yours and who == sc.suspect and (name == "police.arrested") then
					sc.phase = "done"
				end
			end
		end
	end)
end
for _, name in { "police.let_go", "police.released", "police.booked", "police.escaped" } do
	on_local(name, function(p: any)
		local who = person_of(p)
		if who == nil then
			return
		end
		taken[who] = nil
		for _, sc in scenes do
			if sc.yours and who == sc.suspect then
				sc.phase = "done"
				if name == "police.escaped" then
					log(string.format("%s %s: the suspect got away", sc.kind, sc.id))
				end
			elseif sc.yours and who == sc.victim then
				-- The witness let go from the usual list, or a fight's other half dealt with.
				blip(sc, who, if sc.kind == "fight" then "suspect2" else "victim", "", false)
				sc.witness_out = false
				sc.victim = nil
			end
		end
	end)
end
on_local("police.pursuit", function(p: any)
	busy_by.pursuit = if type(p) == "table" and p.on == true then true else nil
end)
on_local("police.high_risk", function(p: any)
	busy_by.high_risk = if type(p) == "table" and p.on == true then true else nil
end)
on_local("police.call", function(_p: any)
	busy_until = math.max(busy_until, now + BUSY_HOLD_S * 2)
end)
on_local("police.busy", function(p: any)
	if type(p) == "table" and type(p.by) == "string" then
		busy_by[p.by] = if p.on == true then true else nil
	end
end)
on_local("police.radio_panel", function(p: any)
	menu_open.panel = if type(p) == "table" and p.open == true then true else nil
end)
on_local("police.computer_state", function(p: any)
	menu_open.computer = if type(p) == "table" and p.open == true then true else nil
end)
on_local("police.list", function(p: any)
	if type(p) == "table" and type(p.by) == "string" then
		menu_open["list:" .. p.by] = if p.open == true then true else nil
	end
end)
on_local("police.scene_take", function(p: any)
	if type(p) == "table" and type(p.id) == "string" then
		for _, sc in scenes do
			if sc.id == p.id then
				sc.handed = if type(p.by) == "string" then p.by else "another part"
			end
		end
	end
end)
on_local("police.traffic_pick", function(p: any)
	local who = person_of(p)
	if who == nil or type(p.button) ~= "string" or string.sub(p.button, 1, 2) ~= "w_" then
		return
	end
	for _, sc in scenes do
		if sc.yours and sc.victim == who then
			witness_answer(sc, p.button, nil)
			return
		end
	end
end)
-- AFK runs: a crime of this kind now ("any": any kind), step in on the
-- current one, some chatter, or a unit. The driver sends these as afk.press
-- {world = {...}}: duty.luau already brings afk.press in from the driver (and
-- skips a press with no button), so this hook takes none of VISE's 64 event
-- subscriptions (the map part hears its AFK presses the same way).
on_local("afk.press", function(q: any)
	local p = if type(q) == "table" then q.world else nil
	if type(p) ~= "table" then
		return
	end
	if type(p.way) == "string" then
		afk_way = p.way
		log("AFK: the next reckless drives the way " .. p.way)
	end
	if type(p.kind) == "string" then
		afk_kind = if p.kind == "any" then nil else p.kind
		next_crime_at = 0
		log("AFK: a crime now: " .. p.kind)
	end
	if p.step_in == true then
		afk_step = true
	end
	if type(p.near_m) == "number" then
		afk_near = if p.near_m > 0 then p.near_m else nil
		log(string.format("AFK: crimes from %s m", if afk_near ~= nil then tostring(afk_near) else "the usual"))
	end
	if p.chatter == true then
		next_chatter_at = 0
	end
	if p.unit == true then
		next_unit_at = 0
	end
end)

if not vise.native.available() then
	log("natives are not available, the world stays still")
	return
end
if type(vise.timer) ~= "table" then
	log("no timers in this VISE: the world stays still")
	return
end
local function poll_safe()
	local ok, err = pcall(poll)
	if not ok then
		log("poll failed: " .. tostring(err))
	end
end
-- At its turn: the heavier jobs take a frame each (pace.luau); the timer keeps the beat.
vise.timer.every(POLL_MS, function()
	Pace.run(vise.timer, "world", poll_safe)
end)
vise.events.emit("police.ask_stopped", {}) -- police_duty answers with police.duty (and ped_type)
log(string.format("loaded (%s)", if ON then "on" else "off in settings"))
end
