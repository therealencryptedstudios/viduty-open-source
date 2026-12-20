-- viDuty: the scene of a Dispatch call (require("viduty/scene");
-- Scene.new(ctx)), run from the Dispatch part's tick: the parts already use
-- all 8 ticks a VISE script gets, so this is a module, like backup.luau.
--
-- A call is a place where something is already going on when you get there
-- (lib/viduty/calls.luau says what): a clerk holding a shoplifter at the
-- door, a couple shouting in the street, two men fighting, a robber with a
-- victim's hands up, someone lying hurt, a witness waving you down.
--
--   route     Dispatch gave the call: a waypoint on the place. The place is a
--             person on foot 100-260 m from you (a spot people walk on).
--   staging   You're within STAGE_M: the cast. The people already there (the
--             anchor and those within CAST_M of them) get the roles; whoever
--             is missing is made (VISE::_CREATE_PED, a model already near,
--             made visible as units.luau does). The pair at the heart of it
--             is moved next to the anchor while you can't see them (else
--             they walk there). Everyone starts acting.
--   live      It goes on while you come. Within ARRIVE_M on foot (or in a
--             car at walking pace): you're on scene. The caller waves you
--             over and comes to you; a suspect may run or fight (the call's
--             odds; the chase and the fight are police_duty's resist).
--   resolved  The suspect was arrested, cited, warned, let go, got away or
--             died. Talk to anyone left, then clear the call: "Clear the
--             call (Code 4)" on anyone's talk list, the radio, or by leaving.
--   over      Code 4: the dispatcher answers, the call's summary (what
--             happened to whom, clues found, people spoken to, how it went)
--             shows, and everyone goes back to their day.
--
-- Talking: everyone in the scene gets the Interact prompt (police_interact
-- gives it to anyone police.stopped names) and their own talk rows
-- (police.rows with by = "scene": a pick comes back as police.scene_pick).
-- A witness: what happened, a description of the suspect, which way they
-- went, their name, and they can go. A victim also: whether they're hurt,
-- and an ambulance. The suspect: their side, ID, detain (police_duty's
-- Order), and once detained frisk, confront them with what you found, warn
-- them and let them go, a ticket (the call's own offences), arrest.
--
-- Clues: what people say (statements that disagree, a description that
-- fits), what the frisk finds, a warrant on the ID, things on the ground
-- (a world prompt: "Look: shell casings"). Escalation: running or fighting
-- when you arrive, when detained, when confronted; a let-go suspect coming
-- back for the victim.
--
-- Clean-up: the cast is let go (tasks cleared, reactions back on, walking
-- off) at Code 4, a missed or dropped call, off duty, your death and on
-- the next load (their handles are kept in storage). Made people are left
-- to the game (deletes need a game script). Prompts go too.
--
-- Natives: all used live elsewhere in viDuty (police_duty, resist, backup,
-- units, highrisk, arrest). New context, checked 2026-12-11 before the
-- first run: _TASK_INTIMIDATED_2 and TASK_COMBAT_PED with another person
-- (not you) as the threat or target: the same handlers, which resolve both
-- handles the same way (no script-thread lookups; backup.luau also uses an
-- officer as the threat).
local Calls = require("viduty/calls")
local BankCases = require("viduty/bank_cases")
local Settings = require("viduty/settings")
local BankObjects = require("viduty/bank_objects")
local BankGlass = require("viduty/bank_glass")
local Rooftop = require("viduty/rooftop")
local Agencies = require("viduty/agencies")
local Units = require("viduty/units")

local law_models = {}
for _, agency in Agencies.LIST do
	for _, field in { "men", "women", "desk_men", "desk_women" } do
		for _, model in agency[field] or {} do
			law_models[string.upper(model)] = true
		end
	end
end
for _, models in { Units.OFFICERS, Units.SWAT, Units.MEDICS } do
	for _, model in models do law_models[string.upper(model)] = true end
end

local BANK_ROBBERS = {
	"a_m_x_aa_localdaywear_casual_mixed_mid_00", "a_m_x_aa_townersstreet_casual_mixed_low_00",
	"a_f_x_aa_localdaywear_casual_mixed_mid_00", "a_f_x_aa_townersstreet_casual_mixed_low_00",
	"a_m_x_aa_localbeachpop_mixed_mixed_mid_00", "a_f_x_aa_localbeachpop_mixed_mixed_mid_00",
}
local BANK_SECURITY = { "s_m_x_aa_securityguard_00", "s_f_x_aa_securityguard_00" }
local UNARMED = 0x5595784F
local BANK_CIVILIANS = {
	"s_m_x_aa_fleecabankteller_00", "s_f_x_aa_fleecabankteller_00",
	"a_m_x_aa_localbeachpop_mixed_mixed_high_00", "a_f_x_aa_localbeachpop_mixed_mixed_high_00",
}
local People = require("viduty/people")
local CrashKit = require("viduty/crash_kit")
local Prompts = require("viduty/prompts")
local Util = require("viduty/util")
local CallPools: { [string]: { { name: string, male: boolean } } } = require("viduty/call_pools")
-- A call person's words that have a recording in their voice (voice_call.luau) play
-- from them (subtitles.luau), in the voice their talk uses (convo.luau).
local CallVoice: { groups: { { string } }, lines: { [string]: { any } } } = require("viduty/voice_call")
local Convo = require("viduty/convo")
local Subtitles = require("viduty/subtitles")
local call_voice_groups: { { [string]: boolean } }? = nil
-- Model hash (16 hex digits) -> { radio clip name after "car_", words }: a call's car.
local Cars: { [string]: { string } } = require("viduty/radio_cars")

local Scene = {}

local STAGE_M = 110.0 -- you this close: the scene is cast and starts
local CAST_M = 40.0 -- people this close to the anchor can be cast
local CAST_HEIGHT_M = 4.0 -- and not more than this above or below it
local MODEL_M = 150.0 -- models for made people: people this close to the anchor
local ARRIVE_M = 30.0 -- you this close (on foot or slow): on scene
local ELSEWHERE_M = 200.0 -- a cast person (not running) this far from the scene: not them any more
local ARRIVE_V = 3.0 -- m/s: slower than this in a car counts as on foot
local MOVE_SEEN_M = 70.0 -- closer than this and on screen: they walk to their place
local NEAR_LINE_M = 45.0 -- "Clerk: 12 m, ahead." within this after you arrive
local CLOSE_M = 5.0 -- within this: "Talk to the clerk"
local LEAVE_M = 90.0 -- resolved, and you this far away for LEAVE_POLLS: Code 4
local LEAVE_POLLS = 20
local RESOLVED_POLLS = 240 -- resolved this long (2 minutes): Code 4 by itself
local KEEP_S = 120.0 -- the cast are kept from the game's clean-up this long, renewed
local KEEP_POLLS = 100
local SPAWN_POLLS = 20 -- polls (10 s) for a made person to appear
local FIND_M = 8.0 -- a made person is looked for this close to where they were asked
local SPEAK_GAP = 8 -- polls between two lines from one person (4 s)
local QUIET_POLLS = 16 -- after an answer, the where-line waits this long (the tip is read)
local TELL_M = 5.0 -- this close to someone with something to tell you: they say it, no list to open
local FOUND_M = 10.0 -- this close to someone a call keeps out of sight: found
local SEARCH_M = 45.0 -- the search circle's radius
local REUNITE_M = 6.0 -- someone you walk back is with the person waiting for them at this distance
local HIDE_SEEN_M = 45.0 -- a hiding place this close to you isn't moved to: they make their own way
local HIDE_SETTLE_POLLS = 60 -- still on the way after this long: they stay where they are
local TURN_MS = 5000
local INTIMIDATED_TASK = 106
local TASK_WAITING, TASK_PERFORMING = 0, 1
local HURT_SHARE = 0.55 -- of their health, someone hurt is left with
-- The response clock (devboard "Calls that matter", 2026-12-15): an urgent call (a kind
-- with `clock` in calls.luau) runs from when you take it until you're on scene. Dispatch
-- hurries you at CLOCK_WARN_S + metres / CLOCK_WARN_MPS; at CLOCK_LATE_S + metres /
-- CLOCK_LATE_MPS you're late: what you find is worse (the kind's costs: the victim
-- hurt, the suspect walked off, an argument turned into a fight) and the rating drops a
-- step. The setting call_clock = false turns it off.
local CLOCK_WARN_S, CLOCK_WARN_MPS = 25, 12
local CLOCK_LATE_S, CLOCK_LATE_MPS = 45, 6
-- (The clock runs on real time, vise.stats().uptime_ms: a scene poll is 30 game ticks, half a
-- second only at 60 fps; at 45-48 fps, live 15 Dec, poll counts made 58 s about 75 s.)
local LATE_WORDS = { hurt = "the victim has been hurt", gone = "the suspect has walked off",
	escalate = "it has turned into a fight" }
local FIGHT_STOP = 0.6 -- a fight between two people stops when one is down to this
local BACK_POLLS = { 40, 80 } -- a let-go suspect who comes back does so this much later
local EMPTY_HANDLE = string.rep("\0", 16)
local FIGHT_ATTRIBUTES = { 7, 17, 23, 85, 141 } -- as resist.luau (live)
local ALWAYS_FLEE, NEVER_FLEE = 8, 2
local MAX_ROWS = 8 -- talk.luau's borrowed labels
local CAR_LOOK_M = 90.0 -- a call's car: one of the models driving or parked this close to the place
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT type
-- Not a car anyone runs someone over with and drives off in.
local CAR_SKIP = { airtug = true, forklift = true, firetruk2 = true, coastguard = true, seacab = true, swamp = true,
	mobilityscooter = true, golfcarthotrod = true, stockade = true, coach = true, shuttle = true, stanierg2 = true }
-- When none is near: common cars.
local CAR_COMMON = { "asterope2", "buffalo6", "granger", "intruder", "minivan", "primo", "stanier", "emperor", "penumbra",
	"landstalker2", "bison", "cavalcade3", "dominator", "sultan" }
local PLATE_CHARS = "ABCDEFGHJKLMNPRSTUVWXYZ0123456789"
local CAR_NEAR_M = 35.0 -- a crash call's car: an empty, parked car this close to the place
local CAR_SIDE_M = 2.2 -- its driver stands this far from it, toward the place
local WRECK_ENGINE = 0.25

-- The game's speech lines tried for each mood, in their own voices. Lines
-- the game turns down are remembered for the session and not tried again;
-- what plays goes to the log once.
local SPEECH: { [string]: { string } } = {
	insult = { "GENERIC_INSULT_HIGH", "GENERIC_CURSE_HIGH", "GENERIC_INSULT_MED", "GENERIC_CURSE_MED", "GENERIC_FUCK_YOU" },
	scared = { "GENERIC_FRIGHTENED_HIGH", "GENERIC_FRIGHTENED_MED", "GENERIC_SHOCKED_HIGH", "SCREAM_PANIC" },
	shocked = { "GENERIC_SHOCKED_MED", "GENERIC_SHOCKED_HIGH", "GENERIC_WHATEVER" },
	hello = { "GENERIC_HI", "GENERIC_HOWS_IT_GOING", "GENERIC_HI_MALE" },
	thanks = { "GENERIC_THANKS", "THANKS" },
	no = { "GENERIC_NO", "GENERIC_WHATEVER" },
	yes = { "GENERIC_YES", "GENERIC_THANKS" },
	hurt = { "PAIN_LOW", "PAIN_MED", "GENERIC_FRIGHTENED_MED" },
	drunk = { "GENERIC_DRUNK", "GENERIC_INSULT_MED", "GENERIC_HI" },
	help = { "GENERIC_FRIGHTENED_HIGH", "GENERIC_HI", "SCREAM_PANIC" },
}

-- Which way: world +y is north, +x east.
local function compass(dx: number, dy: number): string
	local a = math.deg(math.atan2(dx, dy)) % 360
	local names = { "north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest" }
	return names[math.floor((a + 22.5) / 45) % 8 + 1]
end

local function capital(s: string): string
	return string.upper(string.sub(s, 1, 1)) .. string.sub(s, 2)
end

local function pick<T>(list: { T }): T
	return list[math.random(#list)]
end

-- A line of text from a call: one of a list, or the text itself.
local function one(t: any): string?
	if type(t) == "table" then
		return if #t > 0 then t[math.random(#t)] else nil
	end
	return t
end

function Scene.new(ctx: any)
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local to_hex, from_hex = Util.to_hex, Util.from_hex
	local storage = ctx.storage
	local prompts = Prompts.new(call, storage, "scene_prompts")
	local engine = {}
	local pending_entrances = {}
	local break_glass = BankGlass.new(call, log, vise)
	local glass_player, glass_site, glass_x, glass_y, glass_z
	local fleeca_access_site
	local FLEECA_LOCATION = 0xC5EF19F3
	local polls = 0
	local refused: { [string]: boolean } = {} -- speech lines the game turned down
	local heard: { [string]: boolean } = {}
	local dye_stains: { [string]: number } = {}
	local sc: any = nil -- the scene
	local next_id = if type(storage.get("next_id")) == "number" then storage.get("next_id") else 0

	local function valid(h: any): boolean
		return type(h) == "string" and vise.native.handle_valid(h)
	end

	local function stain_robber(ped: string, expires: number)
		if valid(ped) and dye_stains[ped] == nil and BankCases.stain(call, ped) then
			dye_stains[ped] = expires
		end
	end

	local function emit(event: string, payload: any): number
		return vise.events.emit(event, payload)
	end
	local crash_kit = CrashKit.new({ call = call, log = log, vise = vise, position = ctx.position })

	local function dist(ax: number, ay: number, bx: number, by: number): number
		return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
	end

	local function dead(ped: string): boolean
		local ok, d = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
		return ok and d == true
	end

	local function on_screen(ped: string): boolean
		local ok, yes = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", ped)
		return ok and yes == true
	end

	local function health(ped: string): (number?, number?)
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", ped)
		local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", ped)
		if ok_h and ok_m and type(h) == "number" and type(m) == "number" and m > 0 then
			return h, m
		end
		return nil, nil
	end

	-- Kept handles, for the next load's clean-up.
	local function save_cast()
		local set: { [string]: boolean } = {}
		if sc ~= nil then
			for _, a in sc.list do
				set[a.ped] = true
			end
		end
		Util.save_handles(storage, "scene_people", set)
	end

	-- What a person says, in their own voice (best effort: see SPEECH).
	local function speak(a: any, mood: string)
		if a == nil or not valid(a.ped) or a.gone then
			return
		end
		if polls - (a.spoke_at or -SPEAK_GAP) < SPEAK_GAP then
			return
		end
		a.spoke_at = polls
		local names = SPEECH[mood]
		if names == nil then
			return
		end
		local setting = vise.joaat("speech_params_force")
		local tried = 0
		local start = math.random(#names)
		for n = 0, #names - 1 do
			local name = names[(start + n - 1) % #names + 1]
			if not refused[name] then
				tried += 1
				local record = buffer.create(96)
				buffer.writeu32(record, 0x10, vise.joaat(string.lower(name)))
				buffer.writeu32(record, 0x14, 0)
				buffer.writeu32(record, 0x1C, setting)
				buffer.writeu32(record, 0x24, 4)
				buffer.writeu8(record, 0x3C, 2)
				buffer.writeu8(record, 0x44, 2)
				buffer.writeu8(record, 0x45, 1)
				buffer.writeu8(record, 0x46, 1)
				local ok, played = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,buf->b", a.ped, record)
				if ok and played == true then
					if not heard[name] then
						heard[name] = true
						log(string.format("scene speech: %s plays (%s, %s)", name, a.label, mood))
					end
					return
				end
				refused[name] = true
				log(string.format("scene speech: %s refused (%s, %s)", name, a.label, mood))
				if tried >= 2 then
					return
				end
			end
		end
	end

	-- {suspect}, {Suspect_he}, {victim_name}, {item}, {way}: a call's text
	-- filled in from the scene (a capital first letter gives a capital).
	local function fill(text: string): string
		if sc == nil then
			return text
		end
		return (string.gsub(text, "{([%w_]+)}", function(token: string)
			local cap = string.match(token, "^%u") ~= nil
			local key = string.lower(token)
			local value: string? = sc.vars[key]
			if value == nil then
				local role, part = string.match(key, "^(%a+)_(%a+)$")
				role = role or key
				part = part or ""
				local a = sc.actors[role]
				local w = if a ~= nil then a.who else {}
				if part == "" then
					value = if a ~= nil then a.desc else "someone"
				elseif part == "name" then
					value = if a ~= nil and a.name ~= nil then a.name elseif a ~= nil then "the " .. string.lower(a.label) else "someone"
				elseif part == "label" then
					value = if a ~= nil then string.lower(a.label) else role
				else
					value = (People.pronouns(w) :: any)[part]
				end
			end
			if value == nil then
				return "{" .. token .. "}"
			end
			return if cap then capital(value) else value
		end))
	end

	local function line(text: string, live: boolean?)
		ctx.line(text, live)
	end

	local function title_of(a: any): string
		return if a.name ~= nil then a.label .. ", " .. a.name else a.label
	end

	local function add_clue(key: string, text: string?)
		if sc == nil or sc.clue_keys[key] then
			return
		end
		local t = text or (sc.var.clues and sc.var.clues[key])
		if t == nil then
			return
		end
		sc.clue_keys[key] = true
		local words = fill(t)
		table.insert(sc.clues, words)
		log(string.format("scene %d clue (%s): %s", sc.id, key, words))
		sc.rows_dirty = true -- rows that wait for a clue (Confront, a call's own)
		emit("police.call_clue", { id = sc.id, text = words })
	end

	-- Their words in their recorded voice, when that voice has this line: true when it plays.
	local function voiced(a: any, words: string): boolean
		local found = CallVoice.lines[string.lower((string.gsub(string.gsub(words, "^%s+", ""), "%s+", " ")))]
		if found == nil or not valid(a.ped) then
			return false
		end
		local groups = call_voice_groups
		if groups == nil then
			groups = {}
			for i, list in CallVoice.groups do
				local set = {}
				for _, v in list do
					set[v] = true
				end
				groups[i] = set
			end
			call_voice_groups = groups
		end
		local male = a.who ~= nil and a.who.male == true
		if a.voice == nil then
			-- (one of their own voices that recorded this call's lines, if any did)
			local ok, tag = pcall(Convo.voice_of, a.ped, male, nil, groups[found[2]])
			a.voice = if ok and type(tag) == "string" then tag else false
		end
		if a.voice == false then
			return false
		end
		for i = 1, #found, 2 do
			local set = groups[found[i + 1]]
			if set ~= nil and set[a.voice] then
				local ok, played = pcall(Subtitles.voice, string.format("npcs/%s/%s_%s.opus", a.voice, a.voice, found[i]), a.ped, a.label)
				return ok and played == true
			end
		end
		-- Their own voice did not record this call's lines: they get one that did (one that
		-- sounds like their sex, not another person's here), as their game voice too
		-- (Convo.give_voice). Once. None that fits: the game's own line for them instead.
		if not a.voice_told then
			a.voice_told = true
			sc.voices_given = sc.voices_given or {}
			for i = 1, #found, 2 do
				local group_list = CallVoice.groups[found[i + 1]] or {}
				local fits = {}
				for _, v in group_list do
					if Convo.voice_sounds(v, male) and not sc.voices_given[v] then
						table.insert(fits, v)
					end
				end
				if #fits == 0 then
					for _, v in group_list do
						if Convo.voice_sounds(v, male) then
							table.insert(fits, v)
						end
					end
				end
				if #fits > 0 then
					local was = a.voice
					local tag = pick(fits)
					sc.voices_given[tag] = true
					a.voice = tag
					local ok, took = pcall(Convo.give_voice, a.ped, tag)
					log(string.format("scene %d: the %s's voice %s has no recording of this call's lines: given %s (%s)", sc.id, a.label,
						tostring(was), tag, if ok and took == true then "the game took it" else "the game did not take it"))
					local okp, played = pcall(Subtitles.voice, string.format("npcs/%s/%s_%s.opus", tag, tag, found[i]), a.ped, a.label)
					return okp and played == true
				end
			end
			log(string.format("scene %d: the %s's voice %s has no recording of this call's lines", sc.id, a.label, tostring(a.voice)))
		end
		return false
	end

	-- An actor's answer on screen (the tip box), with their voice.
	-- file: a recording of exactly these words to play (a conversation line, Convo.moment_line).
	local function answer(a: any, text: string, mood: string?, clue: string?, file: string?)
		local words = fill(text)
		local spoken = words
		if clue ~= nil and not sc.clue_keys[clue] and (sc.var.clues ~= nil and sc.var.clues[clue] ~= nil) then
			words ..= " [Clue]"
		end
		ctx.notify(title_of(a), "\"" .. words .. "\"")
		log(string.format("scene %d: %s says: %s", sc.id, a.label, words))
		local played = false
		if file ~= nil and valid(a.ped) then
			local ok, p = pcall(Subtitles.voice, file, a.ped, a.label)
			played = ok and p == true
		end
		if not played and not voiced(a, spoken) then
			speak(a, mood or "hello")
		end
		sc.quiet_until = polls + QUIET_POLLS
		if clue ~= nil then
			add_clue(clue)
		end
	end

	-- Acts: what a person does in the scene, given once and kept up.
	local function face(a: any, x: number, y: number, z: number)
		call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", a.ped, x, y, z, TURN_MS)
	end

	local function target_of(a: any): string?
		if a.target == "player" then
			return ctx.player_ped()
		end
		local t = if a.target ~= nil then sc.actors[a.target] else nil
		if t ~= nil and valid(t.ped) then
			return t.ped
		end
		return nil
	end

	local function intimidated(a: any, threat: string?, kind: number)
		local by = threat or ctx.player_ped()
		if by == nil then
			return
		end
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
		local ok, given = call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", a.ped, by, kind,
			false, false, false, false, false)
		if ok and given ~= true and not a.said_refused then
			a.said_refused = true
			log(string.format("scene: the game didn't give %s the reaction %d", a.label, kind))
		end
		return ok and given == true
	end

	local function intimidated_on(a: any): boolean
		local ok, status = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", a.ped, INTIMIDATED_TASK, false)
		return ok and (status == TASK_WAITING or status == TASK_PERFORMING)
	end

	local function hurt(a: any)
		if a.hurt_set then
			return
		end
		a.hurt_set = true
		a.hurt = true
		sc.rows_dirty = true -- "Ask if they're hurt" on their list
		local h, m = health(a.ped)
		if h ~= nil and m ~= nil and h > m * HURT_SHARE then
			call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", a.ped, math.floor(m * HURT_SHARE), EMPTY_HANDLE, false, false)
		end
	end

	local function fight_attributes(ped: string, on: boolean)
		call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, ALWAYS_FLEE, false)
		for _, attribute in FIGHT_ATTRIBUTES do
			call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, attribute, on)
		end
		call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", ped, NEVER_FLEE, on)
	end

	-- Back to their day: tasks cleared, reactions back, walking off.
	local function release(a: any)
		if not valid(a.ped) then
			return
		end
		if a.fighting then
			fight_attributes(a.ped, false)
			a.fighting = false
		end
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, false)
		call("TASK::CLEAR_PED_TASKS", "h,b->", a.ped, false)
		call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", a.ped, 10.0, 0)
		if a.bank_weapon ~= nil then
			local matched, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", a.ped)
			if matched and model == a.bank_guard_model and not dead(a.ped) then
				call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", a.ped, a.bank_weapon, true, 0, false, false, 4)
			end
			a.bank_weapon = nil
		end
	end

	local act: (a: any, name: string, target: string?) -> ()
	local turns: any = {} -- a call's turn (set further down, before engine.poll)
	local response_clock: (d: number?) -> ()
	local brought: (a: any) -> () -- someone walked back to whoever waited for them (set further down)

	local ACTS: { [string]: { start: (any) -> (), keep: ((any) -> ())?, every: number? } } = {}

	-- Stands where they are.
	ACTS.stand = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			call("TASK::TASK_PAUSE", "h,i32->", a.ped, 30000)
		end,
		keep = function(a)
			call("TASK::TASK_PAUSE", "h,i32->", a.ped, 30000)
		end,
		every = 50,
	}
	-- Faces their target (a role, or "player"), turning again as it moves.
	local function face_target(a: any)
		local t = target_of(a)
		if t ~= nil then
			local x, y, z = ctx.position(t)
			if x ~= nil then
				face(a, x, y, z)
			end
		end
	end
	ACTS.face = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			face_target(a)
		end,
		keep = face_target,
		every = 8,
	}
	-- Face to face, shouting.
	ACTS.argue = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			face_target(a)
			speak(a, "insult")
		end,
		keep = function(a)
			face_target(a)
			if math.random(3) == 1 then
				speak(a, "insult")
			end
		end,
		every = 6,
	}
	-- On the losing end of an argument: facing them, upset.
	ACTS.plead = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			face_target(a)
			speak(a, "scared")
		end,
		keep = function(a)
			face_target(a)
			if math.random(3) == 1 then
				speak(a, "scared")
			end
		end,
		every = 7,
	}
	-- Watching from where they stand.
	ACTS.watch = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			face_target(a)
		end,
		keep = function(a)
			face_target(a)
			if math.random(5) == 1 then
				speak(a, "shocked")
			end
		end,
		every = 10,
	}
	-- Hands up in front of the target (a robbery's victim).
	ACTS.cower = {
		start = function(a)
			intimidated(a, target_of(a), 3)
			speak(a, "scared")
		end,
		keep = function(a)
			if not intimidated_on(a) then
				intimidated(a, target_of(a), 3)
			end
		end,
		every = 4,
	}
	local function bank_fear(a)
		local target = target_of(a)
		if target == nil or not intimidated(a, target, 3) then
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", a.ped, 9000, target or a.ped, -1, 0)
		end
	end

	ACTS.bank_fear = {
		start = function(a)
			bank_fear(a)
			speak(a, "scared")
		end,
		keep = function(a)
			if not intimidated_on(a) then bank_fear(a) end
		end,
		every = 14,
	}

	ACTS.bank_lookout = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			call("WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED", "h,u32,u32->", a.ped, 0xADBC0C67, 0x066532DD)
		end,
		keep = function(a)
			local ok, weapon = call("WEAPON::GET_BEST_PED_WEAPON", "h,b,b->u32", a.ped, false, false)
			if ok and type(weapon) == "number" and weapon ~= 0 and weapon ~= UNARMED then
				call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", a.ped, weapon, true, 0, false, false, 4)
			end
		end,
		every = 4,
	}
	-- Sitting on the ground, hurt.
	ACTS.sit_hurt = {
		start = function(a)
			hurt(a)
			intimidated(a, target_of(a), 0)
			speak(a, "hurt")
		end,
		keep = function(a)
			if not intimidated_on(a) then
				intimidated(a, target_of(a), 0)
			end
		end,
		every = 6,
	}
	-- Lying on the ground (passed out, knocked down).
	ACTS.lie = {
		start = function(a)
			hurt(a)
			intimidated(a, target_of(a), 5)
		end,
		keep = function(a)
			if not intimidated_on(a) then
				intimidated(a, target_of(a), 5)
			end
		end,
		every = 6,
	}
	-- Fighting the target, fists; it stops when one of them is hurt enough.
	ACTS.fight = {
		start = function(a)
			local t = target_of(a)
			if t == nil then
				act(a, "stand")
				return
			end
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			fight_attributes(a.ped, true)
			a.fighting = true
			call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", a.ped, t, 0, 0, 0, 0)
			speak(a, "insult")
		end,
		keep = function(a)
			local t = target_of(a)
			if t == nil then
				act(a, "stand")
				return
			end
			local h, m = health(a.ped)
			local th, tm = health(t)
			local mine_low = h ~= nil and m ~= nil and h < m * FIGHT_STOP
			local theirs_low = th ~= nil and tm ~= nil and th < tm * FIGHT_STOP
			if mine_low or theirs_low then
				-- Over: the one worse off sits down hurt; the other stands (or runs).
				local other = sc.actors[a.target]
				fight_attributes(a.ped, false)
				a.fighting = false
				log(string.format("scene %d: the fight is over (%s %s)", sc.id, a.label, if mine_low then "lost" else "won"))
				if mine_low then
					act(a, "sit_hurt", a.target)
				else
					act(a, sc.var.after_fight or "face", a.target)
				end
				if other ~= nil and other.act == "fight" then
					fight_attributes(other.ped, false)
					other.fighting = false
					if theirs_low then
						act(other, "sit_hurt", a.role)
					else
						act(other, sc.var.after_fight or "face", a.role)
					end
				end
				return
			end
			call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", a.ped, t, 0, 0, 0, 0)
			if math.random(3) == 1 then
				speak(a, "insult")
			end
		end,
		every = 8,
	}
	-- Walking about near the anchor.
	ACTS.wander = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, sc.ax, sc.ay, sc.az, 8.0, 2.0, 6.0, false)
		end,
		keep = function(a)
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, sc.ax, sc.ay, sc.az, 8.0, 2.0, 6.0, false)
		end,
		every = 60,
	}
	-- Swaying about one spot, slow (a drunk).
	ACTS.drunk = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			call("PED::SET_PED_MAX_MOVE_BLEND_RATIO", "h,f32->", a.ped, 1.0)
			local x, y, z = ctx.position(a.ped)
			a.spot = { x = x or sc.ax, y = y or sc.ay, z = z or sc.az }
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, a.spot.x, a.spot.y, a.spot.z, 3.0, 0.5, 2.0, false)
			speak(a, "drunk")
		end,
		keep = function(a)
			if math.random(2) == 1 then
				speak(a, "drunk")
			end
		end,
		every = 12,
	}
	-- Walked off from the scene: about WALK_M away, wandering there.
	ACTS.walk_away = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			local ang = math.random() * math.pi * 2
			local d = 35 + math.random() * 20
			a.spot = { x = sc.ax + math.cos(ang) * d, y = sc.ay + math.sin(ang) * d, z = sc.az }
			sc.vars.way = compass(a.spot.x - sc.ax, a.spot.y - sc.ay)
			if a.role == "suspect" then
				sc.suspect_away = true
			end
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, a.spot.x, a.spot.y, a.spot.z, 10.0, 2.0, 6.0, false)
		end,
		keep = function(a)
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, a.spot.x, a.spot.y, a.spot.z, 10.0, 2.0, 6.0, false)
		end,
		every = 60,
	}
	-- Comes over to you (waving you down), then faces you.
	ACTS.come = {
		start = function(a)
			local me = ctx.player_ped()
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			if me ~= nil then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, me, -1, 3.0, 2.0)
			end
			speak(a, "help")
		end,
		keep = function(a)
			local me = ctx.player_ped()
			if me == nil then
				return
			end
			local x, y = ctx.position(a.ped)
			local mx, my = ctx.position(me)
			if x ~= nil and mx ~= nil and dist(x, y, mx, my) <= 4.5 then
				act(a, "face", "player")
			elseif x ~= nil and mx ~= nil and dist(x, y, mx, my) > 40 then
				act(a, "face", "player") -- you went off: they wait
			else
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, me, -1, 3.0, 2.0)
			end
		end,
		every = 4,
	}
	-- A let-go suspect coming back for the victim: to them, then at them.
	ACTS.come_back = {
		start = function(a)
			local t = target_of(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			if t ~= nil then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, t, -1, 2.0, 2.0)
			end
		end,
		keep = function(a)
			local t = target_of(a)
			if t == nil then
				act(a, "stand")
				return
			end
			local x, y = ctx.position(a.ped)
			local tx, ty = ctx.position(t)
			if x ~= nil and tx ~= nil and dist(x, y, tx, ty) <= 3.0 then
				act(a, "fight", a.target)
			else
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, t, -1, 2.0, 2.0)
			end
		end,
		every = 4,
	}
	-- Hands up in front of you: they've had enough (Detain them is next). The reaction
	-- police_duty's Order gives (TASK_HANDS_UP showed nothing on people on foot, live).
	ACTS.give_up = {
		start = function(a)
			intimidated(a, ctx.player_ped(), 3)
			speak(a, "scared")
		end,
		keep = function(a)
			if not intimidated_on(a) then
				intimidated(a, ctx.player_ped(), 3)
			end
		end,
		every = 4,
	}
	-- Out of sight near the scene (a call's `search`): at one spot until you find them.
	-- On the way there first when they couldn't be moved unseen (hide_away).
	ACTS.hide = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			local x, y, z = ctx.position(a.ped)
			a.spot = a.hide_spot or { x = x or sc.ax, y = y or sc.ay, z = z or sc.az }
			if a.hide_to ~= nil and valid(a.hide_to) then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, a.hide_to, -1, 2.0, 2.0)
			else
				a.hide_to = nil
				call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, a.spot.x, a.spot.y, a.spot.z, 2.5, 0.5, 12.0, false)
			end
		end,
		keep = function(a)
			if a.hide_to ~= nil then
				local x, y, z = ctx.position(a.ped)
				local there = x ~= nil and y ~= nil and dist(x, y, a.spot.x, a.spot.y) <= 6
				if there or not valid(a.hide_to) or polls - a.act_poll >= HIDE_SETTLE_POLLS then
					a.hide_to = nil
					if not there and x ~= nil and y ~= nil and z ~= nil then
						a.spot = { x = x, y = y, z = z }
					end
					call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, a.spot.x, a.spot.y, a.spot.z, 2.5, 0.5, 12.0, false)
				else
					call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, a.hide_to, -1, 2.0, 2.0)
				end
			elseif (polls - a.act_poll) % 60 == 0 then
				call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", a.ped, a.spot.x, a.spot.y, a.spot.z, 2.5, 0.5, 12.0, false)
			end
		end,
		every = 6,
	}
	-- Walks with you (a row with does = "follow") until they're with the person waiting for them.
	ACTS.follow = {
		start = function(a)
			local me = ctx.player_ped()
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			if me ~= nil then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, me, -1, 2.5, 2.0)
			end
		end,
		keep = function(a)
			local t = target_of(a)
			local x, y = ctx.position(a.ped)
			if t ~= nil and x ~= nil and y ~= nil then
				local tx, ty = ctx.position(t)
				if tx ~= nil and ty ~= nil and dist(x, y, tx, ty) <= REUNITE_M then
					brought(a)
					return
				end
			end
			local me = ctx.player_ped()
			if me ~= nil then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, me, -1, 2.5, 2.0)
			end
		end,
		every = 3,
	}
	-- Runs from you, or fights you: police_duty's resist (the chase line,
	-- Order to put them down, getting away at 150 m).
	ACTS.run = {
		start = function(a)
			a.resisting = "flee"
			emit("police.resist_now", { person = to_hex(a.ped), how = "flee" })
		end,
	}
	ACTS.raid_surrender = {
		start = function(a)
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
			call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", a.ped, 28000, ctx.player_ped() or a.ped, -1, 0)
		end,
		keep = function(a)
			call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", a.ped, 28000, ctx.player_ped() or a.ped, -1, 0)
		end,
		every = 50,
	}
	ACTS.attack = {
		start = function(a)
			a.resisting = "fight"
			if sc.var.draws then
				-- Their own weapon, if they carry one (weapon sets can't arm street people: live 2026-12-09).
				local ok_w, item = call("WEAPON::GET_BEST_PED_WEAPON", "h,b,b->u32", a.ped, false, false)
				if ok_w and type(item) == "number" and item ~= 0 and item ~= 0x5595784F then
					call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", a.ped, item, true, 0, false, false, 4)
				end
				log(string.format("scene %d: the %s's own weapon: 0x%08X", sc.id, a.label, if type(item) == "number" then item else 0))
			end
			emit("police.resist_now", { person = to_hex(a.ped), how = "fight" })
		end,
	}
	-- Let go: back to their day.
	ACTS.free = {
		start = function(a)
			release(a)
		end,
	}
	-- Left to the other scripts (detained, cuffed, resisting).
	ACTS.none = { start = function(_a) end }

	act = function(a: any, name: string, target: string?)
		local spec = ACTS[name]
		if spec == nil then
			log("scene: no act " .. name)
			return
		end
		a.act, a.target, a.act_poll = name, target, polls
		spec.start(a)
	end

	-- "argue suspect" -> act argue with the suspect as target.
	local function act_words(a: any, words: string?)
		if words == nil then
			return
		end
		local name, target = string.match(words, "^(%S+)%s*(%S*)$")
		if name ~= nil then
			act(a, name, if target ~= nil and target ~= "" then target else nil)
		end
	end

	-- The talk rows for someone in the scene.
	local function rows_for(a: any): { any }
		local rows = {}
		local function add(key: string, words: string, std: boolean?)
			if #rows < MAX_ROWS then
				table.insert(rows, { key = key, words = words, std = std })
			end
		end
		local L = (sc.var.lines or {})[a.role] or {}
		local resolved = sc.outcome ~= nil
		if a.cuffed then
			return {} -- the usual cuffed rows (talk.luau)
		end
		if a.raid ~= nil then
			if a.raid == "hostage" then
				if sc.safe_to_escort and not a.escorting and not a.rescued and not a.dead then
					add("s_escort", if sc.kind_key == "bank_heist" then "Evacuate through the front doors" else "Walk them out to safety")
				end
			elseif a.raid == "civilian" then
				add("s_thank", "Send the bystander away")
			elseif a.stopped then
				add("id", "Ask for ID", true)
				add("frisk", "Frisk", true)
				add("arrest", "Arrest", true)
			elseif sc.raid_began and not a.resisting then
				add("s_detain", "Detain them")
			end
			return rows
		end
		if sc.var.raid and a.role == "caller" and sc.arrived and not sc.raid_began then
			if sc.var.crisis and not sc.negotiated then
				add("s_negotiate", "Open negotiations")
			elseif sc.var.crisis and not sc.release_requested then
				add("s_release_hostages", "Request a hostage release")
			end
			if sc.var.crisis and sc.kind_key ~= "bank_heist" then add("s_raid_start", "Begin the response now") end
		end
		if a.role == "suspect" then
			if a.stopped then
				add("s_story", L.story_row or "Ask for their side")
				add("id", "Ask for ID", true)
				add("frisk", "Frisk", true)
				if not resolved and sc.can_confront() then
					add("s_confront", L.confront_row or "Confront them")
				end
				if not resolved then
					add("s_warn", "Warn them and let them go")
					add("ticket", "Give a ticket", true)
					add("arrest", "Arrest", true)
				end
			else
				add("s_story", L.story_row or "Ask for their side")
				if a.name == nil then
					add("s_name", "Ask for ID")
				end
				if not resolved then
					add("s_detain", "Detain them")
					add("s_warn", L.warn_row or "Tell them to move on")
				end
			end
			for _, extra in (L.extra or {}) do
				if not a.asked[extra.key] and (extra.needs == nil or sc.clue_keys[extra.needs]) then
					table.insert(rows, math.min(#rows + 1, 2), { key = extra.key, words = extra.row })
				end
			end
			-- A dangerous call, or one that turned: another unit (lib/viduty/backup.luau's radio).
			if not resolved and not sc.backup_asked and ((sc.var.code or sc.kind.code or 2) >= 3 or sc.var.danger or a.resisting ~= nil) then
				table.insert(rows, math.min(#rows + 1, 3), { key = "s_backup", words = "Call for backup" })
			end
			while #rows > MAX_ROWS do
				table.remove(rows)
			end
		else
			if L.what ~= nil then
				add("s_what", L.what_row or "Ask what happened")
			end
			if L.who ~= nil then
				add("s_who", L.who_row or "Ask about the suspect")
			end
			if sc.suspect_away and a.role ~= "suspect" and not a.asked.s_way then
				add("s_way", "Ask which way they went")
			end
			if (a.hurt or a.role == "victim") and not a.asked.s_hurt then
				add("s_hurt", L.hurt_row or "Ask if they're hurt")
			end
			if a.hurt and a.asked.s_hurt and not a.ems then
				add("s_ems", "Call them an ambulance")
			end
			-- A victim can be reassured (your recorded line and theirs), room allowing.
			if a.role == "victim" and not a.asked.s_reassure and not resolved and #rows < MAX_ROWS - 2 then
				add("s_reassure", "Reassure them")
			end
			for _, extra in (L.extra or {}) do
				if not a.asked[extra.key] and (extra.needs == nil or sc.clue_keys[extra.needs]) then
					add(extra.key, extra.row)
				end
			end
			if a.name == nil then
				add("s_name", "Ask for their name")
			end
			add("s_thank", if resolved then "Thank them, they can go" else "Tell them to wait over there")
		end
		if resolved then
			add("s_code4", "Clear the call (Code 4)")
		end
		return rows
	end

	-- Sends someone's rows to the talk list when they change.
	local function send_rows(a: any)
		if not valid(a.ped) or a.gone then
			return
		end
		local rows = rows_for(a)
		local keys = {}
		for _, r in rows do
			table.insert(keys, r.key)
		end
		local sig = table.concat(keys, ",")
		if sig == a.rows_sig then
			return
		end
		a.rows_sig = sig
		local fines = if a.role == "suspect" then sc.kind.fines else nil
		emit("police.rows", { person = to_hex(a.ped), rows = if #rows > 0 then rows else nil, by = "scene", fines = fines })
	end

	local function all_rows()
		if sc == nil then
			return
		end
		for _, a in sc.list do
			send_rows(a)
		end
	end

	-- Someone joins the scene: the Interact prompt, their rows, their act.
	local function join(a: any)
		a.joined = true
		call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", a.ped, KEEP_S)
		if a.role == "suspect" and not a.profiled then
			-- Their ID and frisk (police_duty's): the warrant, the find.
			a.profiled = true
			emit("police.profile", { person = to_hex(a.ped), kind = sc.kind_key, warrant = sc.warrant,
				find = if sc.var.find ~= nil then fill(sc.var.find) else nil, charge = sc.var.find_charge })
		end
		if a.raid ~= nil and a.raid ~= "hostage" and a.raid ~= "civilian" then
			emit("police.profile", { person = to_hex(a.ped), kind = sc.kind_key, raid_suspect = true })
		end
		emit("police.stopped", { person = to_hex(a.ped) }) -- police_interact: the Interact prompt
		send_rows(a)
		a.marker = if a.raid == "armed" or a.raid == "flee" or a.raid == "surrender" or a.raid == "sniper" then "suspect"
			elseif a.raid == "hostage" then "victim" elseif a.raid == nil then a.role else nil
		if sc.var.feature == "fugitive" and a.role == "suspect" then a.marker = nil end
		if a.marker ~= nil and not a.unseen then -- (someone a call keeps out of sight: marked when found)
			emit("police.call_person", { id = sc.id, person = to_hex(a.ped), role = a.marker,
				desc = if a.raid then a.label else a.desc, on = true })
		end
	end

	-- Someone leaves the scene (thanked, at the end): no prompt, no rows.
	local function leave(a: any, how: string)
		if a.raid ~= nil and not a.raid_released then
			a.raid_released = true
			emit("police.chase_off", { person = to_hex(a.ped), release = true })
			a.resisting = nil
		end
		if a.gone then
			return
		end
		a.gone = true
		if valid(a.ped) then
			emit("police.rows", { person = to_hex(a.ped), by = "scene" })
			if not a.cuffed then
				if a.stopped then
					emit("police.drop", { person = to_hex(a.ped) }) -- police_duty lets them go
				else
					emit("police.released", { person = to_hex(a.ped) }) -- police_interact drops the prompt
				end
				if not a.resisting then
					release(a)
				else
					emit("police.chase_off", { person = to_hex(a.ped) }) -- police_duty's chase ends with the call
				end
			end
		end
		emit("police.call_person", { id = sc.id, person = to_hex(a.ped), role = a.marker or a.role, desc = a.desc, on = false })
		log(string.format("scene %d: %s leaves the scene (%s)", sc.id, a.label, how))
	end

	-- A new actor from a person.
	local function new_actor(role: string, ped: string, spawned: boolean): any
		local w = ctx.people.who(ped)
		local labels = sc.var.labels or {}
		local a = {
			role = role,
			ped = ped,
			label = labels[role] or Calls.LABELS[role] or capital(role),
			spawned = spawned,
			raid = if sc.var.raid then sc.var.raid[role] else nil,
			who = w,
			desc = People.describe(w),
			asked = {},
			said = {},
			spoke_at = -SPEAK_GAP,
		}
		sc.actors[role] = a
		table.insert(sc.list, a)
		return a
	end

	local function actor_of(ped: string?): any
		if sc == nil or ped == nil then
			return nil
		end
		for _, a in sc.list do
			if a.ped == ped then
				return a
			end
		end
		return nil
	end

	-- Clues there are to find in this scene, for the summary.
	-- Whether a clue can be found in this scene: its person is there.
	local function clue_possible(key: string): boolean
		local role = string.match(key, "^(%a+)_")
		if role ~= nil and Calls.LABELS[role] ~= nil then
			return sc.actors[role] ~= nil
		end
		for r, L in (sc.var.lines or {}) do
			for _, extra in ((L :: any).extra or {}) do
				if extra.clue == key then
					return sc.actors[r] ~= nil
				end
			end
		end
		if key == "frisk" or key == "confessed" or key == "warrant" then
			return sc.actors.suspect ~= nil
		end
		return true
	end

	local function clues_total(): number
		local n = 0
		for key in (sc.var.clues or {}) do
			if clue_possible(key) then
				n += 1
			end
		end
		return n
	end

	local function people_near_anchor(radius: number): { { ped: string, d: number, model: string? } }
		local found = {}
		for _, ped in ctx.people_near(sc.ax, sc.ay, sc.az) do
			if not actor_of(ped) and not ctx.busy(ped) then
				local x, y, z = ctx.position(ped)
				if x ~= nil and y ~= nil and z ~= nil then
					local d = dist(x, y, sc.ax, sc.ay)
					if d <= radius and math.abs(z - sc.az) <= CAST_HEIGHT_M then
						table.insert(found, { ped = ped, d = d })
					end
				end
			end
		end
		table.sort(found, function(p, q)
			return p.d < q.d
		end)
		return found
	end

	-- Fit to be cast: a person on foot, alive, not an officer or an animal.
	local function castable(ped: string, model: string?): boolean
		local me = ctx.player_ped()
		if ped == me then
			return false
		end
		local _, human = call("PED::IS_PED_HUMAN", "h->b", ped)
		local _, cop = call("PED::_IS_PED_A_COP", "h->b", ped)
		local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, true, false)
		if human ~= true or cop ~= false or riding ~= false or dead(ped) then return false end
		if model == nil then
			local ok, found = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
			if not ok or type(found) ~= "string" then return false end
			model = found
		end
		return not law_models[string.upper(model :: string)]
	end

	-- Where a role stands: `place` from the call (metres, degrees from the
	-- anchor's facing), else where they are.
	-- Whether a spot is on the road (cars drive there; two cast people died by a
	-- car at 07:0x, standing still with events blocked).
	local Locations = require("viduty/location_approach")
	local street_access = Locations.access(call)
	local function on_road(x: number, y: number, z: number): boolean
		local ok, on = call("PATH::IS_POINT_ON_ROAD", "v3->b", x, y, z)
		return ok and on == true
	end

	local function spot_for(role: string, reserved: { any }?): (number, number, number, number)
		if (sc.var.by_car or {})[role] and sc.car ~= nil and valid(sc.car) then
			-- Beside their car, on the side toward the place (else the other side, off
			-- the road), facing the place.
			local cx, cy, cz = ctx.position(sc.car)
			if cx ~= nil and cy ~= nil and cz ~= nil then
				local dx, dy = sc.ax - cx, sc.ay - cy
				local d = math.max(math.sqrt(dx * dx + dy * dy), 0.1)
				local x, y = cx + dx / d * CAR_SIDE_M, cy + dy / d * CAR_SIDE_M
				if on_road(x, y, cz) and not on_road(cx - dx / d * CAR_SIDE_M, cy - dy / d * CAR_SIDE_M, cz) then
					x, y = cx - dx / d * CAR_SIDE_M, cy - dy / d * CAR_SIDE_M
					log(string.format("scene %d: the %s's side of the car is road; the other side", sc.id, role))
				end
				return x, y, cz, math.atan2(-(sc.ax - x), sc.ay - y)
			end
		end
		local p = (sc.var.place or {})[role]
		local d, ang = 4.0 + math.random() * 4.0, math.random() * 360
		if p ~= nil then
			d, ang = p[1], p[2]
		end
		local x, y = sc.ax, sc.ay
		-- Off the road: the angle asked for, else a quarter turn at a time.
		for turn = 0, 3 do
			local rad = math.rad(ang + turn * (if reserved then 7.5 else 90) + sc.ah) -- the heading is in degrees
			x, y = sc.ax - math.sin(rad) * d, sc.ay + math.cos(rad) * d -- angle 0: in front of them
			local occupied = false
			for _, other in reserved or {} do
				if dist(x, y, other.x, other.y) < 3.2 then
					occupied = true
					break
				end
			end
			if not occupied and not on_road(x, y, sc.az) then
				break
			end
		end
		-- Facing the anchor.
		local heading = math.atan2(-(sc.ax - x), sc.ay - y)
		return x, y, sc.az, heading
	end

	-- What the game says about a death, for the log: hit by a car or a person, who
	-- did it, how far from you, how far from the road (traced 2026-12-11: native lock
	-- only; GET_PED_CAUSE_OF_DEATH left out, its callees read gs:[58h]).
	local function death_why(ped: string): string
		local _, by_car = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ANY_VEHICLE", "h->b", ped)
		local _, by_ped = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ANY_PED", "h->b", ped)
		local ok_s, source = call("PED::GET_PED_SOURCE_OF_DEATH", "h->h", ped)
		local me = ctx.player_ped()
		local from = "nobody the game names"
		if ok_s and valid(source) then
			local _, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", source)
			from = if source == me then "you" else "model " .. tostring(model)
		end
		local x, y, z = ctx.position(ped)
		local away, road, here = "?", "?", "?"
		if x ~= nil and y ~= nil and z ~= nil then
			here = string.format("%.0f m", dist(x, y, sc.ax, sc.ay))
			if me ~= nil then
				local mx, my = ctx.position(me)
				if mx ~= nil and my ~= nil then
					away = string.format("%.0f m", dist(x, y, mx, my))
				end
			end
			local pos, dir = buffer.create(16), buffer.create(4)
			local ok_r, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b", x, y, z, pos, dir, 1)
			if ok_r and found == true then
				road = string.format("%.1f m", dist(x, y, buffer.readf32(pos, 0), buffer.readf32(pos, 4)))
			end
		end
		return string.format("hurt by a car %s, by a person %s, killed by %s; %s from the scene, %s from you, road node %s",
			tostring(by_car), tostring(by_ped), from, here, away, road)
	end

	-- A made person: ask the game, then find them (as units.luau does).
	local function spawn_tick(sp: any)
		sp.polls += 1
		local scan_radius = if sc.var.raid then 6.0 else nil
		if not sp.asked then
			local ok, loaded = call("STREAMING::HAS_MODEL_LOADED", "u64->b", sp.model)
			if not (ok and loaded == true) then
				call("STREAMING::REQUEST_MODEL", "u64->", sp.model)
				if sp.polls >= SPAWN_POLLS then
					sp.failed = "the model didn't load"
				end
				return
			end
			sp.before = {}
			for _, ped in ctx.people_near(sp.x, sp.y, sp.z, scan_radius) do
				sp.before[ped] = true
			end
			local ok_c, r = call("VISE::_CREATE_PED", "u64,v3,f32->i32", sp.model, sp.x, sp.y, sp.z, sp.heading)
			if not ok_c then
				-- missing, or refused ("unavailable": a VISE that can't reach the game's spawner)
				sp.failed = "VISE::_CREATE_PED failed: " .. tostring(r)
				sp.no_spawner = true
				return
			end
			if r ~= 1 then
				if r ~= 0 or sp.polls >= SPAWN_POLLS then
					sp.failed = "the game didn't take the person (" .. tostring(r) .. ")"
				end
				return
			end
			sp.asked = true
			sp.polls = 0
			return
		end
		for _, ped in ctx.people_near(sp.x, sp.y, sp.z, scan_radius) do
			if not sp.before[ped] and not actor_of(ped) then
				local x, y, z = ctx.position(ped)
				if x == nil or y == nil or z == nil or math.abs(z - sp.z) > 2.5
					or dist(x, y, sp.x, sp.y) > (if sc.var.raid then 3.0 else FIND_M) then
					continue
				end
				local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
				if ok_m and type(model) == "string" and string.upper(model) == string.upper(sp.model)
					and (not sc.var.raid or sp.bank_security == true or castable(ped, model)) then
					local _, was = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)
					call("ENTITY::RESET_ENTITY_ALPHA", "h->", ped)
					call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", ped, true)
					call("ENTITY::_ENSURE_ENTITY_IS_HIGH_PRIORITY", "h,b,b->", ped, true, true)
					local _, now = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)
					if sc.kind_key == "bank_heist" then
						call("ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", ped, 255, false)
					end
					local _, alpha = call("ENTITY::GET_ENTITY_ALPHA", "h->i32", ped)
					log(string.format("scene %d: made the %s (model %s) after %d poll(s): the game says visible %s, then %s; alpha %s",
						sc.id, sp.role, sp.model, sp.polls, tostring(was), tostring(now), tostring(alpha)))
					sp.ped = ped
					return
				end
			end
		end
		if sp.polls >= SPAWN_POLLS then
			sp.failed = "the person didn't appear"
		end
	end

	-- Moves someone to their spot: at once when you can't see it happen,
	-- else they walk over.
	local function to_spot(a: any, role: string)
		local p = (sc.var.place or {})[role]
		local by_car = (sc.var.by_car or {})[role] and sc.car ~= nil and valid(sc.car)
		if (p == nil and not by_car) or a.ped == sc.anchor then
			return
		end
		local x, y, z, heading = spot_for(role)
		local me = ctx.player_ped()
		local mx, my = nil, nil
		if me ~= nil then
			mx, my = ctx.position(me)
		end
		local seen = mx ~= nil and my ~= nil and dist(mx, my, sc.ax, sc.ay) < MOVE_SEEN_M and on_screen(a.ped)
		if seen then
			if by_car then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, sc.car, -1, CAR_SIDE_M, 1.0)
			else
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, sc.anchor, -1, p[1], 1.0)
			end
			log(string.format("scene %d: the %s walks over (you can see them)", sc.id, a.label))
		else
			call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", a.ped, x, y, z, false, false, false, 0.0)
			call("ENTITY::SET_ENTITY_HEADING", "h,f32->", a.ped, heading)
		end
	end

	-- A call's `search`: someone out of sight near the scene, {nearest, farthest} metres
	-- out. Their place is where someone else already walks (real ground, off the road,
	-- not on your side of the scene); they're moved there if neither can be seen, else
	-- they go there themselves. Nobody about: a spot past the scene, on foot.
	local function hide_away(a: any, spec: any)
		local lo, hi = spec[1] or 30, spec[2] or 70
		local me = ctx.player_ped()
		local mx, my = nil, nil
		if me ~= nil then
			mx, my = ctx.position(me)
		end
		local to_scene = if mx ~= nil and my ~= nil then dist(mx, my, sc.ax, sc.ay) else nil
		local spot, at = nil, nil
		-- (Only people that close are asked for: a street can hold a hundred within Dispatch's reach.)
		for _, ped in ctx.people_near(sc.ax, sc.ay, sc.az, hi) do
			if not actor_of(ped) and not ctx.busy(ped) then
				local x, y, z = ctx.position(ped)
				if x ~= nil and y ~= nil and z ~= nil and math.abs(z - sc.az) <= CAST_HEIGHT_M then
					local d = dist(x, y, sc.ax, sc.ay)
					if d >= lo and d <= hi and (to_scene == nil or dist(x, y, mx :: number, my :: number) >= to_scene - 10)
						and castable(ped) and not on_road(x, y, z) then
						spot, at = { x = x + 1.0, y = y + 0.6, z = z }, ped
						break
					end
				end
			end
		end
		if spot ~= nil then
			local near = mx ~= nil and my ~= nil and dist(mx, my, spot.x, spot.y) < HIDE_SEEN_M
			local ax, ay = ctx.position(a.ped)
			local watched = mx ~= nil and my ~= nil and ax ~= nil and ay ~= nil and dist(mx, my, ax, ay) < MOVE_SEEN_M and on_screen(a.ped)
			if near or watched then
				a.hide_to = at
				log(string.format("scene %d: the %s makes for a place %.0f m off (you could see a move)", sc.id, a.label, dist(spot.x, spot.y, sc.ax, sc.ay)))
			else
				call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", a.ped, spot.x, spot.y, spot.z, false, false, false, 0.0)
				log(string.format("scene %d: the %s is out of sight %.0f m off", sc.id, a.label, dist(spot.x, spot.y, sc.ax, sc.ay)))
			end
		else
			local dx, dy = sc.ax - (mx or sc.ax), sc.ay - (my or sc.ay)
			local len = math.sqrt(dx * dx + dy * dy)
			if len < 1 then
				dx, dy, len = 1, 0, 1
			end
			local turn = (math.random() - 0.5) * 1.6
			local c, sn = math.cos(turn), math.sin(turn)
			local far = (lo + hi) / 2
			spot = { x = sc.ax + (dx * c - dy * sn) / len * far, y = sc.ay + (dx * sn + dy * c) / len * far, z = sc.az }
			log(string.format("scene %d: nobody about to hide near; the %s walks %.0f m past the scene", sc.id, a.label, far))
		end
		a.hide_spot = spot
		sc.vars.way = compass(spot.x - sc.ax, spot.y - sc.ay)
	end
	-- The cast: the anchor's role, then the rest from people near, then made.
	local function cast_start()
		sc.stage = "staging"
		sc.staged_poll = polls
		local var = sc.var
		if sc.bolo ~= nil then
			sc.spawns = { { role = "suspect", model = sc.bolo.model, x = sc.ax, y = sc.ay, z = sc.az + 0.3,
				heading = 0, polls = 0, asked = false } }
			return
		end
		if var.site ~= nil and var.site.exterior then
			local used = { { sc.ax, sc.ay, sc.az } }
			sc.spawns = {}
			for _, entry in var.cast do
				local role = string.gsub(entry, "%?$", "")
				local optional = string.sub(entry, -1) == "?"
				local target = if role == var.anchor then used[1] else nil
				if target == nil then
					for i = 1, 12 do
						local angle = i * math.pi / 4
						local radius = if var.feature == "fugitive" and role == "suspect" then (if i > 8 then 9 else 14)
							elseif i > 8 then 5 else 3
						local q = street_access.near(used[1], sc.ax + math.cos(angle)*radius,
							sc.ay + math.sin(angle)*radius, sc.az)
						if q == nil then continue end
						local occupied = false
						for _, slot in used do
							if dist(q[1], q[2], slot[1], slot[2]) < 2 then occupied = true; break end
						end
						if not occupied then target = q; table.insert(used, q); break end
					end
				end
				if target ~= nil then
					local pool = CallPools[sc.kind_key]
					local name = if pool and #pool > 0 then pool[#sc.spawns % #pool + 1].name
						elseif var.feature == "pet" or var.service == "ems" then BANK_CIVILIANS[#sc.spawns % #BANK_CIVILIANS + 1]
						else BANK_ROBBERS[#sc.spawns % #BANK_ROBBERS + 1]
					local model = if role == "suspect" and var.site.fugitive_model ~= nil
						then var.site.fugitive_model else vise.mm3_64(name)
					table.insert(sc.spawns, { role = role, model = model,
						x = target[1], y = target[2], z = target[3] + 0.15,
						heading = 0, polls = 0, asked = false })
				elseif not optional then
					line("Dispatch could not place the people in the public area. Returning you to service.")
					engine.finish("missed")
					return
				end
			end
			return
		end
		if var.site ~= nil then
			local site = var.site
			local briefing = site.briefing
			if briefing == nil and sc.entrance ~= nil then
				local door = sc.entrance.point
				local dx, dy = door[1] - site.centre[1], door[2] - site.centre[2]
				local length = math.sqrt(dx * dx + dy * dy)
				if length > 0.1 then
					briefing = { door[1] + dx * 4 / length, door[2] + dy * 4 / length, site.centre[3] }
				end
			end
			briefing = briefing or site.centre
			sc.bank_briefing = briefing
			sc.spawns = { { role = "caller", model = vise.mm3_64(BANK_CIVILIANS[1]), x = briefing[1], y = briefing[2], z = briefing[3] + 0.3,
				heading = 0, polls = 0, asked = false } }
			local robbers, civilians = 0, 1
			for i, slot in var.site.cast do
				local role = slot[4]
				local names, use
				if role == "security" then
					names, use = BANK_SECURITY, i
				elseif role == "hostage" or role == "civilian" then
					names, use = BANK_CIVILIANS, civilians
					civilians += 1
				else
					names, use = BANK_ROBBERS, robbers
					robbers += 1
				end
				table.insert(sc.spawns, { role = "raid_" .. i, model = vise.mm3_64(names[use % #names + 1]),
					bank_security = role == "security",
					x = slot[1], y = slot[2], z = slot[3] + 0.25,
					heading = math.atan2(slot[1] - sc.ax, sc.ay - slot[2]), polls = 0, asked = false })
			end
			local entrance = if sc.entrance then sc.entrance.point else briefing
			table.sort(sc.spawns, function(a, b)
				if a.role == "caller" or b.role == "caller" then return a.role == "caller" and b.role ~= "caller" end
				return dist(a.x, a.y, entrance[1], entrance[2]) < dist(b.x, b.y, entrance[1], entrance[2])
			end)
			local requested = {}
			for _, sp in sc.spawns do
				if not requested[sp.model] then
					requested[sp.model] = true
					call("STREAMING::REQUEST_MODEL", "u64->", sp.model)
				end
			end
			local roof = Rooftop.probe(call, var.site.centre, { { -8, -8 }, { -15, 5 }, { 10, -13 }, { 8, 12 } })
			if roof ~= nil then
				table.insert(sc.spawns, { role = "rooftop", model = vise.mm3_64(BANK_ROBBERS[robbers % #BANK_ROBBERS + 1]),
					x = roof[1], y = roof[2], z = roof[3], heading = 0, polls = 0, asked = false })
			end
			log(string.format("scene %d: fixed bank roster, %d placement requests", sc.id, #sc.spawns))
			return
		end
		local x, y, z = ctx.position(sc.anchor)
		if x ~= nil and y ~= nil and z ~= nil then
			sc.ax, sc.ay, sc.az = x, y, z
			if on_road(x, y, z) then
				log(string.format("scene %d: the %s stands on the road", sc.id, var.anchor))
			end
		end
		local ok_h, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", sc.anchor)
		sc.ah = if ok_h and type(h) == "number" then h else 0.0
		-- A kind with a model pool (call_pools.luau): everyone at the call is made from it, so
		-- each person has the voice of their model; a crime you saw keeps its own people.
		local pool = CallPools[sc.kind_key]
		if sc.seen or var.raid or pool == nil or #pool == 0 then
			pool = nil
		end
		local pool_used: { [string]: boolean } = {}
		local function from_pool(male: boolean?): { name: string, male: boolean }
			local fits = {}
			for _, m in pool :: any do
				if not pool_used[m.name] and (male == nil or m.male == male) then
					table.insert(fits, m)
				end
			end
			if #fits == 0 then -- all used: any not yet, then any
				for _, m in pool :: any do
					if not pool_used[m.name] then
						table.insert(fits, m)
					end
				end
			end
			local m = if #fits > 0 then pick(fits) else pick(pool :: any)
			pool_used[m.name] = true
			return m
		end
		local pool_anchor: { name: string, male: boolean }? = nil
		if pool ~= nil then
			pool_anchor = from_pool(nil)
		else
			new_actor(var.anchor, sc.anchor, false)
		end
		-- A crime you saw: its people first.
		for role, ped in (sc.given or {}) do
			if sc.actors[role] == nil and valid(ped) and not dead(ped) then
				new_actor(role, ped, false)
			end
		end
		local near = people_near_anchor(CAST_M)
		-- Models of people around, for anyone who has to be made: only looked up then,
		-- nearest first, six at most (every person in 150 m was ~6 natives each: a
		-- 518-native tick on a busy street, 06:1x).
		local models: { { model: string, male: boolean } }? = nil
		local raid_model_uses = 0
		local function models_near(): { { model: string, male: boolean } }
			if models == nil then
				local found, seen_models = {}, {}
				for _, p in people_near_anchor(MODEL_M) do
					if #found >= (if var.raid then 24 else 6) then
						break
					end
					local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", p.ped)
					if ok_m and type(model) == "string" and (not var.raid or not seen_models[model]) and castable(p.ped, model) then
						seen_models[model] = true
						table.insert(found, { model = model, male = ctx.people.who(p.ped).male })
					end
				end
				models = found
				return found
			end
			return models
		end
		local ok_a, anchor_model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", sc.anchor)
		sc.spawns = {}
		if pool_anchor ~= nil then
			table.insert(sc.spawns, { role = var.anchor, model = vise.mm3_64(pool_anchor.name), x = sc.ax, y = sc.ay,
				z = sc.az + 0.5, heading = sc.ah, polls = 0, asked = false })
			log(string.format("scene %d: the %s is made from the call's pool (%s)", sc.id, var.anchor, pool_anchor.name))
		end
		local used = 0
		for _, entry in var.cast do
			local role = string.gsub(entry, "%?$", "")
			local optional = string.sub(entry, -1) == "?"
			if role ~= var.anchor and sc.actors[role] == nil then
				local got: string? = nil
				while not var.raid and pool == nil and used < #near and got == nil do
					used += 1
					local cand = near[used].ped
					if castable(cand) then
						got = cand
					end
				end
				if got ~= nil then
					new_actor(role, got, false)
				elseif optional and (var.spawn_optional ~= true) and (pool == nil or math.random() < 0.5) then
					log(string.format("scene %d: no one near for the %s; left out", sc.id, role))
				else
					-- Made: a model from around here, not the anchor's own if another is near.
					local choice: string? = nil
					local ms = if pool == nil then models_near() else {}
					local anchor_male = if pool_anchor ~= nil then pool_anchor.male else ctx.people.who(sc.anchor).male
					if pool ~= nil then
						choice = vise.mm3_64(from_pool(if var.opposite ~= nil then not anchor_male else nil).name)
					end
					for _, m in ms do
						if string.upper(m.model) ~= string.upper(if ok_a and type(anchor_model) == "string" then anchor_model else "")
							and (var.opposite == nil or m.male ~= anchor_male) then
							choice = m.model
							break
						end
					end
					if var.raid then
						choice = if raid_model_uses < #ms * 2 then ms[(raid_model_uses % #ms) + 1].model else nil
						raid_model_uses += 1
					elseif #ms > 0 and choice == nil then
						choice = pick(ms).model
					end
					if not var.raid and choice == nil and ok_a and type(anchor_model) == "string" then
						choice = anchor_model
					end
					if choice ~= nil then
						local sx, sy, sz, sh = spot_for(role, if var.raid then sc.spawns else nil)
						if sx ~= nil and sy ~= nil and sz ~= nil and sh ~= nil then
							table.insert(sc.spawns, { role = role, model = choice, x = sx, y = sy, z = sz + 0.5, heading = sh,
								polls = 0, asked = false, optional = optional })
							log(string.format("scene %d: no one near for the %s; making one", sc.id, role))
						end
					end
				end
			end
		end
		log(string.format("scene %d cast: %d from people near (%d within %d m), %d to make", sc.id, #sc.list, #near, CAST_M, #sc.spawns))
	end

	-- Everyone is there: to their spots and acting.
	local function go_live()
		sc.stage = "live"
		if sc.kind_key == "bank_heist" then sc.bank_robbery_live = true end
		local suspect = sc.actors.suspect
		if suspect and sc.bolo and BankCases.marked(sc.bolo, BankCases.minute(call)) then
			stain_robber(suspect.ped, sc.bolo.dye_until)
		end
		for _, a in sc.list do
			if a.raid == nil and (not sc.seen or (sc.given or {})[a.role] == nil) then
				to_spot(a, a.role) -- (a crime you saw: its people stay where they are)
			end
		end
		-- A call's `search`: those people are near, unmarked, until you find them.
		for role, spec in (sc.var.search or {}) do
			local a = sc.actors[role]
			if a ~= nil and not sc.seen then
				a.unseen = true
				if role == "suspect" then
					sc.suspect_away = true
				end
				if (sc.var.place or {})[role] == nil then
					hide_away(a, spec)
				else
					local x, y = ctx.position(a.ped)
					if x ~= nil and y ~= nil then
						sc.vars.way = compass(x - sc.ax, y - sc.ay)
					end
				end
			end
		end
		for _, a in sc.list do
			if not a.joined then
				join(a)
				act_words(a, (sc.var.acts or {})[a.role] or "stand")
			end
		end
		-- The car: a crash (hazard lights, a smoking engine, a burst tyre), a
		-- break-in (the alarm going, a door open).
		local cx, cy, cz = nil, nil, nil
		if sc.car ~= nil and valid(sc.car) then
			cx, cy, cz = ctx.position(sc.car)
			local done = {}
			if sc.var.crash then
				call("VEHICLE::SET_VEHICLE_INDICATOR_LIGHTS", "h,b,b->", sc.car, false, true)
				call("VEHICLE::SET_VEHICLE_INDICATOR_LIGHTS", "h,b,b->", sc.car, true, true)
				call("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", sc.car, WRECK_ENGINE)
				table.insert(done, "hazards on, engine " .. WRECK_ENGINE)
			end
			if sc.var.tyre ~= nil then
				call("VEHICLE::SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", sc.car, sc.var.tyre, false, 1000.0)
				table.insert(done, "tyre " .. sc.var.tyre .. " burst")
			end
			if sc.var.door ~= nil then
				call("VEHICLE::SET_VEHICLE_DOOR_OPEN", "h,i32,b,b->", sc.car, sc.var.door, false, false)
				table.insert(done, "door " .. sc.var.door .. " open")
			end
			if sc.var.alarm then
				call("VEHICLE::SET_VEHICLE_ALARM", "h,b->", sc.car, true)
				call("VEHICLE::START_VEHICLE_ALARM", "h->", sc.car)
				local _, on = call("VEHICLE::IS_VEHICLE_ALARM_ACTIVATED", "h->b", sc.car)
				table.insert(done, "alarm on (the game says " .. tostring(on) .. ")")
			end
			log(string.format("scene %d: the car: %s", sc.id, table.concat(done, ", ")))
		end
		response_clock(nil) -- late already: what the clock costs shows now
		-- Things on the ground to look at (at_car: by the car).
		sc.items = {}
		for _, item in (sc.var.items or {}) do
			local ang = math.random() * math.pi * 2
			local d = item.at or (2.0 + math.random() * 3.0)
			local x, y = sc.ax + math.cos(ang) * d, sc.ay + math.sin(ang) * d
			local iz = sc.az
			local fixed = if sc.var.site then sc.var.site.evidence[#sc.items + 1] else nil
			if fixed ~= nil then x, y, iz = fixed[1], fixed[2], fixed[3] end
			if item.at_car and cx ~= nil and cy ~= nil and cz ~= nil then
				x, y, iz = cx + math.cos(ang) * 1.6, cy + math.sin(ang) * 1.6, cz
			end
			if fixed == nil and sc.var.site and sc.var.site.exterior then
				local spot = street_access.near({ sc.ax, sc.ay, sc.az }, x, y, iz)
				if spot ~= nil then x, y, iz = table.unpack(spot) else x, y, iz = sc.ax, sc.ay, sc.az end
			end
			local id = if item.needs == nil then prompts.make(x, y, iz, item.prompt) else nil
			if id ~= nil or item.needs ~= nil then
				table.insert(sc.items, { id = id, item = item, x = x, y = y, z = iz,
					blip = "evidence:" .. tostring(sc.id) .. ":" .. tostring(#sc.items + 1) })
			end
		end
		save_cast()
		local roles = {}
		for _, a in sc.list do
			table.insert(roles, a.role .. " (" .. a.desc .. (if a.spawned then ", made" else "") .. ")")
		end
		log(string.format("scene %d live: %s %s, %s", sc.id, sc.kind_key, sc.var_key, table.concat(roles, "; ")))
	end

	-- Dispatch's words when a call can't be staged: why, when VISE couldn't make people.
	local function not_staged(words: string)
		if sc.no_spawner then
			words = string.gsub(words, " Returning you to service%.", "")
				.. " VISE couldn't create the people it needs (VISE::_CREATE_PED): update VISE. Returning you to service."
		end
		line(words)
	end

	local function nearest_bank_robber(a)
		local x, y = ctx.position(a.ped)
		if x == nil or y == nil then return nil end
		local nearest, closest = nil, math.huge
		for _, other in sc.list do
			if other.raid == "armed" and not other.dead and not other.gone and not other.cuffed and valid(other.ped) then
				local ox, oy = ctx.position(other.ped)
				if ox ~= nil and oy ~= nil then
					local distance = dist(x, y, ox, oy)
					if distance < closest then nearest, closest = other.role, distance end
				end
			end
		end
		return nearest
	end

	local function sweep_bank_guards(me: string)
		local site = sc.var.site
		local centre = site.centre
		local guard_a = string.upper(vise.mm3_64(BANK_SECURITY[1]))
		local guard_b = string.upper(vise.mm3_64(BANK_SECURITY[2]))
		local count = sc.bank_guards or 0
		if count >= 3 then return end
		local points = { site.entrance_inside or centre, site.evidence[1] }
		local interiors = {}
		for _, point in points do
			local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", point[1], point[2], point[3])
			if ok and type(id) == "number" and id > 0 then interiors[id] = true end
		end
		if next(interiors) == nil then return end
		for _, ped in ctx.people_near(centre[1], centre[2], centre[3], 42) do
			if ped == me or actor_of(ped) or not valid(ped) then continue end
			local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
			if not ok or type(model) ~= "string" then continue end
			local hash = string.upper(model)
			if hash ~= guard_a and hash ~= guard_b then continue end
			local found, id = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", ped)
			if not found or not interiors[id] or not castable(ped, model) then continue end
			local selected, weapon = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped)
			local a = new_actor("bank_guard_" .. tostring(count + 1), ped, false)
			a.raid, a.label, a.raid_reacted = "civilian", "Disarmed security guard", true
			a.bank_guard_model = model
			if selected and type(weapon) == "number" and weapon ~= 0 and weapon ~= UNARMED then
				a.bank_weapon = weapon
			end
			call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, UNARMED, true, 0, false, false, 4)
			join(a)
			act(a, "bank_fear", nearest_bank_robber(a))
			count += 1
			log(string.format("scene %d: bank security stood down (%s)", sc.id, ped))
			if count >= 3 then break end
		end
		sc.bank_guards = count
	end

	-- The game keeps a model we asked for loaded until we say we're done with it: a made
	-- (or failed) person's model is let go once no other person still to be made needs it.
	-- Live 2026-12-16 after ~60 calls in one game nobody could be made at all, people
	-- or animals, until a restart: every call's models had been kept.
	local function release_model(sp: any)
		if sp.model_released then return end
		for _, other in sc.spawns or {} do
			if other ~= sp and other.model == sp.model and other.ped == nil and other.failed == nil then
				return
			end
		end
		sp.model_released = true
		call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", sp.model)
	end

	local function staging_tick()
		local waiting = false
		local slots = if sc.kind_key == "bank_heist" then 2 elseif sc.var.raid then 4 else math.huge
		local added = false
		for _, sp in sc.spawns do
			if sp.ped == nil and sp.failed == nil then
				if slots < 1 then
					waiting = true
					break
				end
				slots -= 1
				spawn_tick(sp)
				if sp.ped ~= nil or sp.failed ~= nil then
					release_model(sp)
				end
				if sp.ped ~= nil then
					local a = new_actor(sp.role, sp.ped, true)
					a.model = sp.model
					if a.role == "rooftop" then
						a.raid, a.label = "sniper", "Rooftop sniper"
					end
					if a.role == sc.var.anchor then sc.anchor = a.ped end
					if sc.var.raid then
						join(a)
						if sc.kind_key == "bank_heist" and (a.raid == "hostage" or a.raid == "civilian") then
							call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", a.ped, UNARMED, true, 0, false, false, 4)
							act(a, "bank_fear", nearest_bank_robber(a))
							a.raid_reacted = a.raid == "civilian"
						elseif sc.kind_key == "bank_heist" and a.raid == "armed" then
							act(a, "bank_lookout")
						elseif a.raid == "hostage" then
							act(a, "cower", "caller")
						else
							act(a, "stand")
						end
					end
					added = true
				elseif sp.failed ~= nil then
					log(string.format("scene %d: the %s couldn't be made: %s", sc.id, sp.role, sp.failed))
					sc.no_spawner = sc.no_spawner or sp.no_spawner == true
				else
					waiting = true
				end
			end
		end
		if sc.var.raid and added then
			save_cast()
		end
		if waiting then
			return
		end
		if #sc.list == 0 then
			not_staged("Dispatch could not stage this call. Returning you to service.")
			engine.finish("missed")
			return
		end
		if sc.var.site and sc.var.site.exterior then
			for _, entry in sc.var.cast do
				if string.sub(entry, -1) ~= "?" and sc.actors[entry] == nil then
					line("Dispatch could not stage everyone at this location. Returning you to service.")
					engine.finish("missed")
					return
				end
			end
		end
		if sc.var.raid then
			-- Every raid needs its contact and suspects there, and hostages when the call has
			-- them (a Fleeca site always does): never a raid with only the briefing contact.
			local robbers, hostages = false, false
			for _, a in sc.list do
				if a.raid == "hostage" then hostages = true
				elseif a.raid and a.raid ~= "civilian" then robbers = true end
			end
			local wants_hostages = sc.var.site ~= nil
			for _, disposition in sc.var.raid do
				if disposition == "hostage" then
					wants_hostages = true
				end
			end
			if not sc.actors.caller or not robbers or (wants_hostages and not hostages) then
				log(string.format("scene %d: raid not staged (contact %s, suspects %s, hostages %s of %s)", sc.id,
					tostring(sc.actors.caller ~= nil), tostring(robbers), tostring(hostages), tostring(wants_hostages)))
				not_staged(if sc.var.site then "Fleeca response could not stage at this location. Returning you to service."
					else "Dispatch could not stage this call. Returning you to service.")
				engine.finish("missed")
				return
			end
		end
		if sc.kind_key == "bank_heist" then
			for _, a in sc.list do
				if a.act == "bank_fear" then a.target = nearest_bank_robber(a) end
			end
		end
		go_live()
	end

	-- Outcome for the suspect: the scene is resolved.
	local function resolve(how: string, words: string?)
		if sc == nil or sc.outcome ~= nil then
			return
		end
		sc.outcome = how
		sc.resolved_poll = polls
		sc.stage = "resolved"
		local s = sc.actors.suspect
		log(string.format("scene %d outcome: %s", sc.id, how))
		emit("police.call_outcome", { id = sc.id, person = if s ~= nil then to_hex(s.ped) else nil, outcome = how,
			text = words or how })
		if words ~= nil then
			line(words)
		end
		all_rows()
		-- Witnesses and the victim react.
		for _, a in sc.list do
			if a.role ~= "suspect" and not a.gone and (a.act == "argue" or a.act == "plead" or a.act == "watch" or a.act == "cower") then
				act(a, "face", "player")
			end
		end
	end

	-- How it went: the suspect's outcome against what was right, then the
	-- care taken (clues, people heard, the hurt looked after).
	local function rating(): (string, string)
		local var = sc.var
		local how = sc.outcome or "cleared"
		local right = var.right
			or (if var.no_suspect then Calls.RIGHT_CARE elseif var.guilty == false then Calls.RIGHT_INNOCENT else Calls.RIGHT_GUILTY)
		local r = right[how] or "fair"
		local why = Calls.OUTCOME_WORDS[how] or how
		local steps = { good = 3, fair = 2, poor = 1 }
		local n = steps[r] or 2
		local talked, total = 0, 0
		for _, a in sc.list do
			if a.role ~= "suspect" then
				total += 1
				if next(a.asked) ~= nil then
					talked += 1
				end
			end
			if a.hurt and not a.ems and not a.asked.s_hurt and a.role ~= "suspect" then
				n -= 1 -- someone hurt and nobody asked
			end
		end
		if total > 0 and talked == 0 then
			n -= 1
		end
		for key, _ in (var.must or {}) do
			if not sc.done_rows[key] then
				n -= 1
			end
		end
		for _, key in var.required_clues or {} do
			if not sc.clue_keys[key] then
				n -= 1
			end
		end
		if sc.late then
			n -= 1 -- too slow to an urgent call (the response clock)
		end
		n -= sc.turn_penalty or 0 -- a turn handled badly (turns: the victim left waiting)
		if sc.wrong_arrest then
			n = 1
		end
		n = math.clamp(n, 1, 3)
		local names = { "poor", "fair", "good" }
		return names[n], why
	end

	local function summary(): (string, string)
		-- Who it was about: the suspect, else the one looked after.
		local s = sc.actors.suspect or sc.actors.victim or sc.actors.caller
		local who = if s ~= nil and s.name ~= nil then s.name elseif s ~= nil then "The " .. string.lower(s.label) else "Everyone"
		local r, why = rating()
		local found = #sc.clues
		local total = math.max(clues_total(), found)
		local talked, people = 0, 0
		for _, a in sc.list do
			if a.role ~= "suspect" then
				people += 1
				if next(a.asked) ~= nil then
					talked += 1
				end
			end
		end
		local parts = { string.format("%s %s.", who, why) }
		if sc.note ~= nil then
			table.insert(parts, sc.note)
		end
		if sc.turn_note ~= nil then
			table.insert(parts, sc.turn_note) -- the call's turn (turns)
		end
		if sc.var.crash then
			table.insert(parts, if sc.coned then "You coned off the wreck and held traffic." else "The wreck was never coned off.")
		end
		if sc.clock_s ~= nil then
			local took = if sc.clock_s >= 60 then string.format("%d min %02d s", sc.clock_s // 60, sc.clock_s % 60)
				else string.format("%d s", sc.clock_s)
			table.insert(parts, if sc.late then string.format("You took %s to get there: too slow.", took)
				elseif not sc.clock_warned then string.format("Quick response: %s.", took)
				else string.format("You got there in %s.", took))
		end
		for key, missed in (sc.var.must or {}) do
			if not sc.done_rows[key] then
				table.insert(parts, missed)
			end
		end
		if total > 0 then
			table.insert(parts, string.format("Clues %d of %d.", found, total))
		end
		for _, key in sc.var.required_clues or {} do
			if not sc.clue_keys[key] then
				table.insert(parts, "A required lead was left unchecked.")
				break
			end
		end
		if people > 0 then
			table.insert(parts, string.format("Spoke to %d of %d.", talked, people))
		end
		table.insert(parts, Calls.RATING_WORDS[r] or r)
		return table.concat(parts, " "), r
	end

	-- Ends the scene: everyone back to their day, the prompts gone.
	local function dye_pack(x: number, y: number, z: number)
		local distance = tonumber(Settings.bank_dye_pack_distance_m) or 35
		return BankCases.pack(x, y, z, math.clamp(distance, 10, 200))
	end

	local function check_pack(pack: any, carrier: string, player: boolean): (string?, number?)
		if not valid(carrier) or dead(carrier) then return nil, nil end
		local x, y, z = ctx.position(carrier)
		if x == nil or y == nil or z == nil then return nil, nil end
		local outcome = BankCases.pack_outcome(pack, x, y, z, function()
			return BankCases.has_jammer(call, carrier, vise.joaat("DyePackJammer"))
		end)
		if outcome == "jammed" then
			if player then ctx.notify("Dye pack jammed", "Your jammer stopped the pack in the marked bills.", "call") end
			return outcome, nil
		elseif outcome == "burst" then
			local minute = BankCases.minute(call)
			if minute == nil then return nil, nil end
			call("FIRE::ADD_EXPLOSION", "v3,i32,f32,b,b,f32->", x, y, z, 13, 0.0, true, false, 0.0)
			ctx.notify("Dye pack burst", if player then "The pack in the recovered bills went off." else
				"The runner crossed the trigger distance with the marked bills.", "call")
			return outcome, minute + BankCases.DYE_MINUTES
		end
		return nil, nil
	end

	local function check_runner_pack()
		if sc.runner_pack == nil or sc.dye_robber == nil then return end
		local outcome, until_minute = check_pack(sc.runner_pack, sc.dye_robber, false)
		if outcome ~= nil then
			sc.runner_pack = nil
			sc.dye_until = until_minute
			if until_minute ~= nil then stain_robber(sc.dye_robber, until_minute) end
		end
	end

	function engine.poll_dye_packs()
		if next(dye_stains) ~= nil then
			BankCases.expire_stains(call, dye_stains, BankCases.minute(call))
		end
		local pack = storage.get("bank_player_dye_pack")
		if type(pack) ~= "table" then return end
		local me = ctx.player_ped()
		if not valid(me) then return end
		if dead(me) then
			storage.remove("bank_player_dye_pack")
			return
		end
		local outcome, until_minute = check_pack(pack, me, true)
		if outcome ~= nil then
			storage.remove("bank_player_dye_pack")
			if until_minute ~= nil then storage.set("bank_player_dye_until", until_minute) end
		end
	end

	local function remember_robber(a: any)
		if not sc.var.site or not sc.var.raid or not a.raid or a.raid == "hostage" or a.raid == "civilian"
			or a.booked or a.cuffed or a.dead or a.reported then return end
		local minute = BankCases.minute(call)
		if minute == nil then return end
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", a.ped)
		model = if ok and type(model) == "string" then model else a.model
		if type(model) ~= "string" then return end
		local x, y, z
		if valid(a.ped) then x, y, z = ctx.position(a.ped) end
		local id = tostring(sc.id) .. ":" .. a.role
		if sc.dye_robber == a.ped then check_runner_pack() end
		local dyed = sc.dye_robber == a.ped and sc.dye_until ~= nil
		local case = { id = id, model = model, x = x or sc.ax, y = y or sc.ay, z = z or sc.az,
			seen_after = minute + 45, dye_until = if dyed then sc.dye_until else nil }
		BankCases.save(storage, case)
		a.reported = true
		emit("police.bolo", { kind = "person", from = "call", text = if dyed then "Fleeca robber with a burst dye pack" else "Wanted Fleeca robber",
			detail = a.desc, x = case.x, y = case.y, person = to_hex(a.ped), id = id })
	end

	local function start_race(me)
		local q = {}
		local ok, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok then return end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", sc.ax, sc.ay, sc.az, 78, set, VEHICLES) then
			local read, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, math.min(if read and type(n) == "number" then n else 0, 30)-1 do
				local indexed, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if not indexed then continue end
				local found, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
				if not found or not valid(car) then continue end
				local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
				if not valid(driver) or driver == me or dead(driver) then continue end
				local x, y, z = ctx.position(car)
				if x == nil or y == nil or z == nil or math.abs(z-sc.az) > 4 or not on_road(x,y,z) then continue end
				local _, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
				local checked, mission = call("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", car)
				local _, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
				if checked and mission == false and (class == 4 or class == 5 or class == 6 or class == 7)
					and type(speed) == "number" and speed >= 2 then
					table.insert(q, { car = car, driver = driver, x = x, y = y, z = z })
					if #q == 2 then break end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		if #q ~= 2 then return end
		sc.racers = q
		for i, r in q do
			r.marker = "race:" .. sc.id .. ":" .. i
			emit("police.suspect_car", { car = to_hex(r.car), person = to_hex(r.driver), on = true, run = true, charge = "street racing" })
			call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", r.driver, r.car, if i == 1 then 29.0 else 34.0, 0x104083, false)
		end
		line("Both race cars are marked. Use your normal traffic-stop controls to intercept them.")
	end

	local function finish_racer(r, status)
		if r.status ~= nil then return end
		r.status = status
		emit("police.map.clear", { id = r.marker })
		emit("police.suspect_car", { car = to_hex(r.car), on = false })
		if status == "lost" then
			emit("police.bolo", { from = "call", text = "Street racing vehicle", car = to_hex(r.car), x = r.x, y = r.y })
		end
	end

	-- A Leonida call's alligator (weird_calls.luau, feature "gator"): made on arrival where
	-- someone already stands (real ground) 6-25 m off, else at the place itself; it lazes about
	-- there (wander in a 4 m area). A tarp prompt by it calms it (stands still; 35% it snaps:
	-- you lose a quarter of your health, never below 40%); FWC (the caller's row) takes it
	-- after FWC_S (a tarp halves the wait). Shot dead: poor. Gone (the model, the game): fair.
	local GATOR_MODEL = "crr_alligator_american_m_00"
	-- The creature (a variant's creature table, weird_calls.luau; default the gator): its model,
	-- its name in the words, the map point's name, how often it bites (snap: close by; tarp: under
	-- the tarp) and how bad (a share of your health).
	local GATOR = { model = GATOR_MODEL, name = "gator", label = "Alligator", snap = 0.3, tarp = 0.35, bite = 0.2,
		tarp_row = "Throw a tarp over the gator", taken = "FWC has the gator taped up and on the truck." }
	local FWC_S = 45
	local function gator_now(): number -- (incident_now is further down)
		local stats = if vise.stats then vise.stats() else nil
		if type(stats) == "table" and type(stats.uptime_ms) == "number" then return stats.uptime_ms end
		return polls * 500
	end
	local function gator_tick(me: string, mx: number, my: number, mz: number)
		local g = sc.gator
		local cr = sc.var.creature or GATOR
		if g == nil then
			local x, y, z = sc.ax, sc.ay, sc.az
			for _, p in people_near_anchor(28) do
				if p.d >= 10 then
					local px, py, pz = ctx.position(p.ped)
					if px ~= nil and py ~= nil and pz ~= nil then
						x, y, z = px, py, pz
						break
					end
				end
			end
			local model = vise.mm3_64(cr.model)
			local ok_m, known = call("STREAMING::IS_MODEL_VALID", "u64->b", model)
			if not ok_m or known ~= true then
				log(string.format("scene %d: the game doesn't know %s: an alligator instead", sc.id, cr.model))
				model = vise.mm3_64(GATOR_MODEL)
			end
			g = { x = x, y = y, z = z + 0.1, model = model, polls = 0, heading = math.random() * 6.28,
				role = cr.name, marker = "gator:" .. sc.id }
			sc.gator = g
			emit("police.map.set", { id = g.marker, kind = "point", x = x, y = y, z = z, name = cr.label, owner = "callouts" })
			log(string.format("scene %d: the %s goes at %.1f %.1f %.1f", sc.id, cr.name, x, y, z))
		end
		if g.ped == nil and not g.failed then
			spawn_tick(g)
			if g.failed then
				log(string.format("scene %d: no gator: %s", sc.id, tostring(g.failed)))
				emit("police.map.clear", { id = g.marker, owner = "callouts" })
				resolve("escaped", "The " .. cr.name .. " slipped away before you got to it. FWC will keep watch. Give Code 4 when ready.")
			end
			return
		end
		if g.ped == nil then return end
		if not g.set then
			g.set = true
			call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", g.ped, KEEP_S)
			-- Your group, events blocked (the lost dog's way): live 2026-12-16 the first gator
			-- killed the homeowner on her way over to you.
			local _, friendly = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", me)
			if type(friendly) == "number" then
				call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", g.ped, friendly)
			end
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", g.ped, true)
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", g.ped, g.x, g.y, g.z, 4.0, 2.0, 6.0, false)
			ctx.notify(cr.label, "There it is. Keep people back, and call FWC from the " .. string.lower((sc.actors.caller or { label = "caller" }).label) .. "'s list.", "call")
		end
		if not valid(g.ped) or dead(g.ped) then
			if g.prompt ~= nil then prompts.remove(g.prompt); g.prompt = nil end
			emit("police.map.clear", { id = g.marker, owner = "callouts" })
			if not g.taken then
				sc.note = "The " .. cr.name .. " was killed. FWC would much rather have trapped it."
				resolve("dead", "The " .. cr.name .. " is dead. Give Code 4 when ready.")
			end
			return
		end
		local x, y, z = ctx.position(g.ped)
		if x == nil or y == nil or z == nil then return end
		if polls % 10 == 0 then
			emit("police.map.set", { id = g.marker, kind = "point", x = x, y = y, z = z, name = cr.label, owner = "callouts" })
		end
		local near = dist(mx, my, x, y)
		-- Too close without a tarp: it may snap (once every 10 s at most).
		if not g.tarped and near <= 2.5 and math.abs(mz - z) <= 2 and polls - (g.snapped or -100) >= 20 then
			g.snapped = polls
			if math.random() < cr.snap then
				local h, m = health(me)
				if h ~= nil and m ~= nil then
					call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", me, math.max(math.floor(m * 0.4), h - math.floor(m * cr.bite)),
						EMPTY_HANDLE, false, false)
				end
				ctx.notify("It lunged at you!", "Back off, or get a tarp over it.", "call")
				log(string.format("scene %d: the %s lunged at you", sc.id, cr.name))
			end
		end
		if not g.tarped then
			if g.prompt ~= nil and near > 6 then prompts.remove(g.prompt); g.prompt = nil end
			if g.prompt == nil and near <= 5 and math.abs(mz - z) <= 2.5 then
				g.prompt = prompts.make(x, y, z, cr.tarp_row)
			end
			if g.prompt ~= nil and near <= 5 and prompts.pressed(g.prompt) then
				prompts.remove(g.prompt)
				g.prompt = nil
				g.tarped = true
				add_clue("tarped")
				call("TASK::TASK_STAND_STILL", "h,i32->", g.ped, -1)
				if math.random() < cr.tarp then
					local h, m = health(me)
					if h ~= nil and m ~= nil then
						call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", me, math.max(math.floor(m * 0.4), h - math.floor(m * (cr.bite + 0.05))),
							EMPTY_HANDLE, false, false)
					end
					ctx.notify("It snapped at you!", "Got the tarp on it anyway. It's calmer now.", "call")
					log(string.format("scene %d: the %s snapped at you under the tarp", sc.id, cr.name))
				else
					ctx.notify("Tarp's on", "It's calmer in the dark. FWC will have an easier time.", "answer")
				end
				if sc.fwc_at ~= nil then
					sc.fwc_at = gator_now() + math.max(5000, (sc.fwc_at - gator_now()) // 2)
				end
			end
		end
		if sc.fwc_at ~= nil and gator_now() >= sc.fwc_at then
			g.taken = true
			add_clue("trapped")
			emit("police.map.clear", { id = g.marker, owner = "callouts" })
			-- Taken away: out of sight, then under the ground (no delete native in the mod).
			call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", g.ped, false)
			call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", g.ped, x, y, z - 40, false, false, false, 0.0)
			-- Dead, the game clears it soon (left alive it kept its place in the game's people for good).
			call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", g.ped, 0, EMPTY_HANDLE, false, false)
			log(string.format("scene %d: FWC took the %s", sc.id, cr.name))
			resolve("cleared", cr.taken .. " Give Code 4 when ready.")
		end
	end

	-- A crash call's wreck (crash_kit.luau): a prompt by it lays cones behind it and holds the
	-- traffic coming up (backup.luau's scene traffic) until the tow takes it.
	local function crash_tick(me: string, mx: number, my: number, mz: number)
		crash_kit.poll()
		-- The wreck towed away (or gone): the cones come up, the traffic goes.
		if sc.coned and crash_kit.active() then
			local wx, wy = nil, nil
			if sc.car ~= nil and valid(sc.car) then wx, wy = ctx.position(sc.car) end
			if wx == nil or dist(wx, wy, sc.coned_at[1], sc.coned_at[2]) > 15 then
				crash_kit.clear("the wreck is gone")
				emit("police.scene_traffic", { on = false })
				ctx.notify("Scene clear", "The wreck is off the road. Cones picked up.", "call")
			end
		end
		if not sc.arrived or not sc.var.crash or sc.coned or sc.car == nil or not valid(sc.car) then
			if sc.crash_prompt ~= nil then prompts.remove(sc.crash_prompt); sc.crash_prompt = nil end
			return
		end
		local x, y, z = ctx.position(sc.car)
		if x == nil then return end
		if not sc.wreck_marked then
			-- Its back (where the cones start and the prompt is), apart from the car's own Look
			-- prompt: live 2026-12-16 the two at the car's middle showed only the Look one.
			sc.wreck_marked = true
			local _, hd = call("ENTITY::GET_ENTITY_HEADING", "h->f32", sc.car)
			local h = math.rad(if type(hd) == "number" then hd else 0)
			sc.wreck_rear = { x + math.sin(h) * 3.2, y - math.cos(h) * 3.2, z }
			emit("police.map.set", { id = "wreck:" .. sc.id, kind = "point", x = sc.wreck_rear[1], y = sc.wreck_rear[2], z = z,
				name = "Wreck", owner = "callouts" })
		end
		local near = dist(mx, my, x, y)
		if sc.crash_prompt ~= nil and near > 9 then prompts.remove(sc.crash_prompt); sc.crash_prompt = nil end
		if sc.crash_prompt == nil and near <= 8 and math.abs(mz - z) <= 3 then
			sc.crash_prompt = prompts.make(sc.wreck_rear[1], sc.wreck_rear[2], z, "Cone off the wreck")
		end
		if sc.crash_prompt ~= nil and near <= 8 and prompts.pressed(sc.crash_prompt) then
			prompts.remove(sc.crash_prompt)
			sc.crash_prompt = nil
			local n, why = crash_kit.lay(sc.car)
			if n > 0 then
				sc.coned = true
				sc.coned_at = { x, y }
				emit("police.scene_traffic", { car = to_hex(sc.car), on = true })
				ctx.notify("Scene secured", "Cones out behind the wreck; traffic is held back. Call a tow from the driver's list.", "call")
				log(string.format("scene %d: you coned off the wreck", sc.id))
			else
				log(string.format("scene %d: no cones (%s)", sc.id, tostring(why)))
			end
		end
	end

	local function special_tick(me, mx, my, mz, d)
		if not sc.arrived or sc.outcome ~= nil then return end
		local feature = sc.var.feature
		if feature == "gator" then
			gator_tick(me, mx, my, mz)
			return
		end
		if feature == "noise" then
			if sc.noise_stopped ~= nil and d <= 30 and polls - sc.noise_stopped >= 12 then
				add_clue("quiet")
				resolve("cleared", "The host agreed to keep the music off. You can clear the complaint.")
			end
		elseif feature == "pet" and sc.clue_keys.caller_what then
			if sc.pet == nil then
				local owner = sc.actors.caller
				local ox, oy, oz
				if owner and valid(owner.ped) then ox, oy, oz = ctx.position(owner.ped) end
				local q = if sc.var.site then sc.var.site.dog else nil
				if q ~= nil and ox and oy and oz and dist(ox, oy, q[1], q[2]) > 25 then
					q = street_access.dog_spot({ ox, oy, oz }, sc.id % 8)
				end
				if q == nil then
					resolve("escaped", "The search area is inaccessible. Dispatch will hand it to animal control.")
					return
				end
				sc.pet = { x = q[1], y = q[2], z = q[3] + 0.12, model = vise.mm3_64("crm_dog_retrieverlabrador_m_00"),
					polls = 0, heading = 0, role = "dog", marker = "pet:" .. sc.id }
				log(string.format("scene %d: dog search point at %.1f %.1f %.1f", sc.id, q[1], q[2], q[3]))
				emit("police.map.set", { id = sc.pet.marker, kind = "point", x = q[1], y = q[2], z = q[3],
					name = "Search for the dog", owner = "callouts" })
			end
			local pet = sc.pet
			if pet.ped == nil and not pet.failed then spawn_tick(pet) end
			if pet.failed or (pet.ped ~= nil and (not valid(pet.ped) or dead(pet.ped))) then
				resolve("escaped", "The dog could not be recovered. Dispatch will hand the search off.")
				return
			end
			if not valid(pet.ped) then return end
			if not pet.initialized then
				pet.initialized = true
				local _, previous = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", pet.ped)
				local _, friendly = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", me)
				if type(previous) == "number" and type(friendly) == "number" then
					pet.previous_group = previous
					call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", pet.ped, friendly)
				end
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", pet.ped, true)
				call("TASK::CLEAR_PED_TASKS", "h,b->", pet.ped, false)
				call("TASK::TASK_STAND_STILL", "h,i32->", pet.ped, -1)
			end
			local x, y, z = ctx.position(pet.ped)
			if x == nil or y == nil or z == nil then return end
			if not pet.follow then
				if pet.prompt ~= nil and dist(mx,my,x,y) > 6 then prompts.remove(pet.prompt); pet.prompt = nil end
				if pet.prompt == nil and dist(mx,my,x,y) <= 5 and math.abs(mz-z) <= 2.5 then
					pet.prompt = prompts.make(x,y,z,"Call the dog over")
				end
				if pet.prompt ~= nil and dist(mx,my,x,y) <= 5 and prompts.pressed(pet.prompt) then
					prompts.remove(pet.prompt)
					pet.prompt = nil
					pet.follow = true
					pet.next_follow = polls
					pet.follow_started = polls
					line("Walk the dog back to its owner.")
				end
			elseif polls >= pet.next_follow then
				pet.next_follow = polls + 7
				if polls - pet.follow_started > 180 then
					resolve("escaped", "The dog has not reached the owner. Dispatch will hand the search off.")
					return
				end
				local owner = sc.actors.caller
				if owner ~= nil and valid(owner.ped) then
					local ox, oy, oz = ctx.position(owner.ped)
					if ox ~= nil and oy ~= nil and oz ~= nil and dist(x,y,ox,oy) <= 3 and math.abs(z-oz) <= 2.5 then
						emit("police.map.clear", { id = pet.marker })
						add_clue("reunited")
						resolve("cleared", "The dog is back with its owner.")
						return
					end
				end
				call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->",
					pet.ped, me, 0.7, -1.2, 0, 2.0, 5000, 1.6, true, false, false, false, false)
			end
		elseif feature == "fugitive" then
			local suspect = sc.actors.suspect
			if suspect == nil or suspect.gone or not valid(suspect.ped) then return end
			local x, y, z = ctx.position(suspect.ped)
			if x == nil or y == nil or z == nil then return end
			suspect.last_x, suspect.last_y, suspect.last_z = x, y, z
			if sc.clue_keys.caller_what and sc.search_area == nil then
				sc.search_area = sc.id .. ":fugitive"
				emit("police.call_area", { id = sc.search_area, x = (sc.ax + x) / 2, y = (sc.ay + y) / 2,
					z = z, radius = 25, on = true, title = "Fugitive last seen" })
			end
		elseif feature == "race" and sc.clue_keys.caller_what then
			sc.race_at = sc.race_at or polls
			if sc.racers == nil then
				if (polls - sc.race_at) % 5 == 0 then start_race(me) end
				if sc.racers == nil and polls - sc.race_at >= 34 then
					resolve("escaped", "Dispatch could not confirm two race cars on this stretch.")
				end
				return
			end
			local remaining, lost = 0, 0
			for _, r in sc.racers do
				if r.status == nil then
					local x, y, z
					if valid(r.car) then x,y,z = ctx.position(r.car) end
					if not valid(r.driver) or x == nil or y == nil or z == nil or dist(mx,my,x,y) > 330
						or polls - sc.race_at > 260 then
						finish_racer(r, "lost")
					elseif polls % 4 == 0 then
						r.x, r.y, r.z = x,y,z
						emit("police.map.set", { id = r.marker, kind = "point", x = x, y = y, z = z, name = "Reported race car", owner = "callouts" })
					end
				end
				if r.status == nil then remaining += 1 elseif r.status == "lost" then lost += 1 end
			end
			if remaining == 0 then
				if lost == 0 then add_clue("race_cleared") end
				resolve(if lost > 0 then "escaped" else "cleared",
					if lost > 0 then "The race is over. Dispatch has a lookout for outstanding drivers."
					else "Both race drivers are accounted for.")
			end
		end
	end

	local function save_fugitive(a)
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", a.ped)
		model = if ok and type(model) == "string" then model else a.model
		local x, y, z = ctx.position(a.ped)
		x, y, z = x or a.last_x, y or a.last_y, z or a.last_z
		if type(model) ~= "string" or x == nil or y == nil or z == nil then return end
		storage.set("wanted_fugitive", { model = model, x = x, y = y, z = z, seen_after = (BankCases.minute(call) or -30) + 30 })
		emit("police.bolo", { kind = "person", from = "call", text = "Fugitive wanted for escape from custody",
			detail = a.desc, person = to_hex(a.ped), x = x, y = y })
	end

	local function clean(how: string, r: string?)
		if sc == nil then
			return
		end

		if sc.crash_prompt ~= nil then prompts.remove(sc.crash_prompt) end
		if sc.wreck_marked then emit("police.map.clear", { id = "wreck:" .. sc.id, owner = "callouts" }) end
		if crash_kit.active() then
			crash_kit.clear("the call ended")
			emit("police.scene_traffic", { on = false })
		end
		local gator = sc.gator
		if gator ~= nil then
			if gator.prompt ~= nil then prompts.remove(gator.prompt) end
			call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", gator.model)
			emit("police.map.clear", { id = gator.marker, owner = "callouts" })
		end
		local pet = sc.pet
		if pet ~= nil then
			if pet.prompt ~= nil then prompts.remove(pet.prompt) end
			if valid(pet.ped) then
				call("TASK::CLEAR_PED_TASKS", "h,b->", pet.ped, false)
				if pet.previous_group ~= nil then
					call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", pet.ped, pet.previous_group)
				end
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", pet.ped, false)
				call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", pet.ped, 10.0, 0)
			end
			call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", pet.model)
			emit("police.map.clear", { id = pet.marker })
		end
		if sc.turn ~= nil and sc.turn.crowd ~= nil then
			for _, ped in sc.turn.crowd do
				if valid(ped) then
					call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
					call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 0)
				end
			end
		end
		for _, sp in sc.spawns or {} do
			if not sp.model_released then
				sp.model_released = true
				call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", sp.model)
			end
		end
		for _, racer in sc.racers or {} do finish_racer(racer, "closed") end
		if sc.search_area ~= nil then emit("police.call_area", { id = sc.search_area, on = false }) end
		if sc.var_key == "sighting" and sc.var.feature == "fugitive" and (sc.outcome == "arrested" or sc.outcome == "dead") then
			storage.set("wanted_fugitive", false)
		end
		for _, a in sc.list do
			if sc.raid_began and (a.escaped or (how == "code4" and a.resisting == "flee")) then remember_robber(a) end
			leave(a, how)
		end
		if sc.bolo and (sc.outcome == "arrested" or sc.outcome == "dead") then
			BankCases.resolve(storage, sc.bolo.id)
		end
		if actor_of(sc.anchor) == nil and valid(sc.anchor) then
			-- Never cast (a missed call): the place's person goes back to their day.
			call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", sc.anchor, 10.0, 0)
		end
		for _, item in sc.items or {} do
			if item.id ~= nil then
				prompts.remove(item.id)
			end
			if item.marked then
				emit("police.map.clear", { id = item.blip })
			end
		end
		sc.items = {}
		if sc.car ~= nil and sc.var.alarm and valid(sc.car) then
			call("VEHICLE::SET_VEHICLE_ALARM", "h,b->", sc.car, false) -- the alarm is ours: it stops with the call
		end
		if sc.var.site then
			prompts.remove(sc.entrance_prompt)
			emit("police.map.clear", { id = "briefing:" .. sc.id })
			emit("police.map.clear", { id = "entrance:" .. sc.id })
			if sc.entrance ~= nil then
				pending_entrances[sc.var.site] = sc.entrance
			end
		end
		local id, announced = sc.id, not sc.offered
		sc = nil
		save_cast()
		if announced then -- an offer passed on was never a call to anyone else
			emit("police.call_end", { id = id, how = how })
		end
		ctx.ended(how, r)
	end

	local function escort_hostage(a: any)
		a.escorting = true
		act(a, "none")
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", a.ped, true)
		call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, sc.anchor, -1, 3.0, 2.0)
		sc.rows_dirty = true
	end

	local function hostage_counts()
		local safe, lost, remaining = 0, 0, 0
		for _, a in sc.list do
			if a.raid == "hostage" then
				if a.rescued then
					safe += 1
				elseif a.dead or a.gone then
					lost += 1
				else
					remaining += 1
				end
			end
		end
		return safe, lost, remaining
	end

	local function raid_counts()
		local custody, down, escaped, outstanding = 0, 0, 0, 0
		local targets = {}
		for _, a in sc.list do
			if a.raid ~= nil and a.raid ~= "civilian" and a.raid ~= "hostage" then
				if a.booked then
					custody += 1
				elseif a.dead then
					down += 1
				elseif a.cuffed then
					custody += 1
				elseif a.gone or a.escaped then
					escaped += 1
				else
					outstanding += 1
					if a.resisting == "fight" and valid(a.ped) then
						table.insert(targets, to_hex(a.ped))
					end
				end
			end
		end
		return custody, down, escaped, outstanding, targets
	end

	-- Code 4: the summary, the dispatcher, everyone free to go. Returns the
	-- rating (for the shift report).
	function engine.code4(why: string): string?
		if sc == nil then
			return nil
		end
		if sc.var.raid and (not sc.raid_began or sc.stage == "staging") then
			line("Wait until the response is underway before clearing the call.")
			return nil
		end
		if sc.var.raid then
			local custody, down, escaped, outstanding = raid_counts()
			local safe, lost, remaining = hostage_counts()
			local r = if outstanding > 0 or sc.wrong_arrest or lost > 0 or remaining > 0 then "poor"
				elseif escaped > 0 or not sc.clue_keys.raid_records then "fair" else "good"
			local text = string.format("%d in custody, %d down, %d escaped, %d outstanding. Evidence %d/2.",
				custody, down, escaped, outstanding, (if sc.clue_keys.raid_cargo then 1 else 0) + (if sc.clue_keys.raid_records then 1 else 0))
			if sc.var.crisis then
				text = text .. string.format(" Hostages: %d safe, %d lost, %d still on scene.", safe, lost, remaining)
			end
			emit("police.call_code4", { id = sc.id, title = sc.title, summary = text, rating = r })
			emit("police.radio", { line = if custody > 0 then "code4_custody" else "code4" })
			ctx.notify("Code 4", sc.title .. ": " .. text, "call", "Code 4: " .. sc.title)
			clean("code4", r)
			return r
		end
		if sc.outcome == nil then
			-- Cleared with the suspect still there: they were let go; still running from
			-- you: they got away (a lookout goes out for them).
			local s = sc.actors.suspect
			if s ~= nil and s.resisting == "flee" and not sc.var.no_suspect then
				sc.outcome = "escaped"
				sc.note = "The suspect ran off; description passed to all units."
				emit("police.call_outcome", { id = sc.id, person = to_hex(s.ped), outcome = "escaped", text = "The suspect got away." })
			elseif s ~= nil and s.unseen and not sc.var.no_suspect then
				-- Never found: they got away too.
				sc.outcome = "escaped"
				sc.note = "The suspect wasn't found; description passed to all units."
				emit("police.call_outcome", { id = sc.id, person = to_hex(s.ped), outcome = "escaped", text = "The suspect wasn't found." })
			else
				sc.outcome = if s ~= nil and not s.gone and valid(s.ped) and not sc.var.no_suspect then "let_go" else "cleared"
			end
		end
		local text, r = summary()
		local title = sc.title
		log(string.format("scene %d Code 4 (%s): %s", sc.id, why, text))
		emit("police.call_code4", { id = sc.id, title = title, summary = text, rating = r })
		emit("police.radio", { line = if sc.outcome == "arrested" then "code4_custody" else "code4" })
		ctx.notify("Code 4", title .. ": " .. text, "call", "Code 4: " .. title)
		clean("code4", r)
		return r
	end

	-- Whether the suspect can be confronted now (a proof found, not done yet).
	local function sc_can_confront(): boolean
		if sc == nil or sc.confronted or sc.var.lies ~= true then
			return false
		end
		for _, key in (sc.var.proof or {}) do
			if sc.clue_keys[key] then
				return true
			end
		end
		return false
	end

	-- {plate} (seven letters and digits) and {plate3} (its start); returns {plate3}.
	local function new_plate(): string
		local plate = ""
		for _ = 1, 7 do
			local k = math.random(#PLATE_CHARS)
			plate ..= string.sub(PLATE_CHARS, k, k)
		end
		sc.vars.plate = plate
		sc.vars.plate3 = string.sub(plate, 1, 3)
		return sc.vars.plate3
	end

	-- {car}, {car_a} and the radio clip from a radio_cars entry.
	local function car_words(entry: { string }?)
		if entry == nil then
			sc.vars.car, sc.vars.car_a = "car", "a car"
		else
			local words = entry[2]
			sc.vars.car = words
			sc.vars.car_a = (if string.find(string.lower(string.sub(words, 1, 1)), "[aeiou]") then "an " else "a ") .. words
			sc.car_clip = "car_" .. entry[1]
		end
	end

	-- A crash call's car (var.at_car): the nearest empty, standing car near the
	-- place that isn't a police car. Nil when there is none.
	local function parked_car_at(ax: number, ay: number, az: number, for_recovery: boolean?, within: number?): (string?, { string }?)
		local reach = within or CAR_NEAR_M
		local best, best_entry, best_d = nil, nil, reach
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return nil, nil
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", ax, ay, az, reach, set, VEHICLES) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, math.min(if ok_n and type(n) == "number" then n else 0, 24) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				local ok_v, car = false, nil
				if ok_item then
					ok_v, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
				end
				if ok_v and valid(car) then
					local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
					local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
					local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
					local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
					local entry = if ok_m and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] else nil
					local x, y, cz = ctx.position(car)
					-- Same level only: live 2026-12-16 a DUI call's "crash" car was one parked in the
					-- garage under the caller.
					if not valid(driver) and law ~= true and type(v) == "number" and v < 0.5 and entry ~= nil and not CAR_SKIP[entry[1]]
						and x ~= nil and cz ~= nil and math.abs(cz - az) <= 3 then
						if for_recovery then
							local ok_empty, passengers = call("VEHICLE::GET_VEHICLE_NUMBER_OF_PASSENGERS", "h->i32", car)
							local ok_mission, mission = call("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", car)
							if not ok_empty or passengers ~= 0 or not ok_mission or mission ~= false then continue end
						end
						local d = dist(x, y, ax, ay)
						if d < best_d then
							best, best_entry, best_d = car, entry, d
						end
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return best, best_entry
	end

	-- The call's car (var.car): a model seen near the place, else a common one.
	-- Sets {car}, {car_a}, {plate3} and sc.car_clip (the radio clip naming it).
	local function pick_car()
		local found: { { string } } = {}
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if ok_set then
			if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", sc.ax, sc.ay, sc.az, CAR_LOOK_M, set, VEHICLES) then
				local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
				for i = 0, math.min(if ok_n and type(n) == "number" then n else 0, 24) - 1 do
					local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
					local ok_v, car = false, nil
					if ok_item then
						ok_v, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
					end
					if ok_v and valid(car) then
						local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
						local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
						local entry = if ok_m and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] else nil
						if law ~= true and entry ~= nil and not CAR_SKIP[entry[1]] then
							table.insert(found, entry)
						end
					end
				end
			end
			call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		end
		local entry = if #found > 0 then pick(found) else nil
		local from = "near"
		if entry == nil then
			from = "common"
			local want = pick(CAR_COMMON)
			for _, e in Cars do
				if e[1] == want then
					entry = e
					break
				end
			end
		end
		car_words(entry)
		local plate = new_plate()
		sc.vars.way = sc.vars.way or compass(math.random() - 0.5, math.random() - 0.5)
		log(string.format("scene %d: the car is %s (%s, %d seen near), plate starts %s", sc.id, sc.vars.car_a, from, #found, plate))
	end

	-- A new call at `anchor` (a person; the call's anchor role). Returns the
	-- scene's id and the card's text.
	-- given: a crime you saw on patrol, its people already there (role -> person)
	-- and what you saw (card words); the scene is cast at once from them.
	-- offered: the call is only offered (Dispatch): no call_start / call_area until engine.accept().
	function engine.begin(kind_key: string, var_key: string, anchor: string?, given: { [string]: string }?, seen: string?,
		offered: boolean?, bolo: any?, landmark: any?): (number?, string?)
		local kind = Calls.KINDS[kind_key]
		local var = kind and kind.variants[var_key]
		if var == nil then
			log("scene: no call " .. kind_key .. "/" .. var_key)
			return nil, nil
		end
		if given ~= nil and (var.at_car or var.car) then
			log("scene: " .. kind_key .. "/" .. var_key .. " can't start from a crime you saw (it needs a car)")
			return nil, nil
		end
		next_id += 1
		storage.set("next_id", next_id)
		if bolo ~= nil then
			var = table.clone(var)
			var.site = { centre = { bolo.x, bolo.y, bolo.z }, evidence = {} }
			var.find = if BankCases.marked(bolo, BankCases.minute(call)) then "dye-stained banknotes" else var.find
		end
		if landmark ~= nil then
			var = table.clone(var)
			var.site = landmark
		end
		local site = var.site
		local x, y, z
		if site ~= nil then
			x, y, z = table.unpack(site.centre)
			anchor = nil
		elseif anchor ~= nil then
			x, y, z = ctx.position(anchor)
		else
			return nil, nil
		end
		sc = {
			id = next_id,
			kind_key = kind_key,
			var_key = var_key,
			kind = kind,
			var = var,
			bolo = bolo,
			title = var.title or kind.title,
			anchor = anchor,
			ax = x or 0,
			ay = y or 0,
			az = z or 0,
			ah = 0.0,
			stage = "route",
			actors = {},
			list = {},
			clues = {},
			clue_keys = {},
			vars = {},
			began = polls,
			began_ms = if vise.stats then vise.stats().uptime_ms else nil,
			quiet_until = 0,
			can_confront = sc_can_confront,
		}
		for k, v in (var.vars or {}) do
			sc.vars[k] = one(v)
		end
		sc.warrant = if var.warrant_var ~= nil then sc.vars[var.warrant_var] else nil
		sc.vars.find = var.find
		sc.done_rows = {}
		sc.given = given
		sc.seen = given ~= nil
		if var.at_car and landmark == nil then
			local car, entry = parked_car_at(sc.ax, sc.ay, sc.az, var.service == "tow")
			if car == nil then
				log(string.format("scene %d: %s/%s needs a parked car near the place; none within %d m", sc.id, kind_key, var_key, CAR_NEAR_M))
				sc = nil
				next_id -= 1
				storage.set("next_id", next_id)
				return nil, nil
			end
			sc.car = car
			car_words(entry)
			new_plate()
			local cx, cy = ctx.position(car)
			log(string.format("scene %d: the call's car is %s, %.0f m from the place", sc.id, sc.vars.car_a,
				if cx ~= nil then dist(cx, cy, sc.ax, sc.ay) else -1))
		elseif var.car then
			pick_car()
		end
		-- The anchor's description for the card (who the caller says it is).
		sc.vars.anchor = if anchor ~= nil then People.describe(ctx.people.who(anchor)) else "the briefing contact"
		local card = capital(fill(seen or one(var.say) or kind.title))
		if landmark ~= nil then card = landmark.name .. ". " .. card end
		if anchor ~= nil then
			call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", anchor, KEEP_S)
		end
		if given == nil and anchor ~= nil then
			-- Kept around until you come (once: task natives can fail when the pool is full).
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", anchor, sc.ax, sc.ay, sc.az, 6.0, 2.0, 6.0, false)
		end
		log(string.format("scene %d begins: %s/%s at (%.0f, %.0f), anchor %s (%s)%s", sc.id, kind_key, var_key, sc.ax, sc.ay, var.anchor, sc.vars.anchor,
			if given ~= nil then ", a crime you saw" else ""))
		local here = sc
		here.announce = function()
			emit("police.call_start", { id = here.id, kind = kind_key, title = here.title, text = card, code = var.code or kind.code or 2,
				x = here.ax, y = here.ay, z = here.az })
			emit("police.call_area", { id = here.id, x = here.ax, y = here.ay, z = here.az, radius = 40, on = true, title = here.title })
		end
		here.offered = offered == true
		if not here.offered then
			here.announce()
		end
		if given ~= nil then
			cast_start() -- you're there already
		end
		return sc.id, card
	end

	-- An offered call accepted: the map, the records and the radio's Code 4 row hear of it now.
	-- A call id for the remade calls (callkit.luau): one counter for both engines.
	function engine.new_id(): number
		next_id += 1
		storage.set("next_id", next_id)
		return next_id
	end

	function engine.accept()
		if sc ~= nil and sc.offered then
			sc.offered = false
			sc.accepted_poll = polls
			sc.accepted_ms = if vise.stats then vise.stats().uptime_ms else nil -- the response clock runs from here
			sc.announce()
		end
	end

	function engine.active(): boolean
		return sc ~= nil
	end

	function engine.fugitive_bolo()
		local fugitive = storage.get("wanted_fugitive")
		if type(fugitive) ~= "table" or type(fugitive.model) ~= "string"
			or type(fugitive.x) ~= "number" or type(fugitive.y) ~= "number" or type(fugitive.z) ~= "number"
			or type(fugitive.seen_after) ~= "number" or (BankCases.minute(call) or 0) < fugitive.seen_after then return nil end
		return fugitive
	end

	function engine.bank_bolo(): any
		local cases = storage.get("bank_fugitives")
		if type(cases) ~= "table" or #cases == 0 then return nil end
		return BankCases.next(storage, BankCases.minute(call))
	end

	function engine.stage(): string?
		return if sc ~= nil then sc.stage else nil
	end

	-- Where the call is (for the waypoint): the anchor while on the way.
	-- Whether a call that needs a parked car (var.at_car) could be at this person:
	-- Dispatch asks before it picks them (one itemset look, cars within 35 m).
	function engine.street_contact(person: string): boolean
		local x, y, z = ctx.position(person)
		if x == nil or y == nil or z == nil or not Locations.ambient_site(x, y)
			or not castable(person) or on_road(x, y, z) then return false end
		local _, scripted = call("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", person)
		if scripted ~= false then return false end
		local _, interior = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", x, y, z)
		return interior == 0
	end

	function engine.car_near(person: string, for_recovery: boolean?): boolean
		local x, y, z = ctx.position(person)
		if x == nil or y == nil or z == nil then
			return false
		end
		return (parked_car_at(x, y, z, for_recovery)) ~= nil
	end

	function engine.where(): (number?, number?, number?)
		if sc == nil then
			return nil, nil, nil
		end
		if sc.var.site and sc.var.site.exterior then
			return sc.ax, sc.ay, sc.az
		end
		if sc.var.site and sc.var.raid and not sc.arrived then
			sc.approach = sc.approach or sc.var.site.entrance
			if sc.approach == nil then
				local pos, heading = buffer.create(16), buffer.create(4)
				local ok, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b",
					sc.ax, sc.ay, sc.az, pos, heading, 1)
				if ok and found == true then
					local x, y, z = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
					if math.abs(z - sc.az) < 6 and dist(x, y, sc.ax, sc.ay) < 50 then
						sc.approach = { x, y, z }
					end
				end
			end
			if sc.approach then return table.unpack(sc.approach) end
		end
		if sc.var.site == nil and sc.stage == "route" and valid(sc.anchor) then
			local x, y, z = ctx.position(sc.anchor)
			if x ~= nil then
				return x, y, z
			end
		end
		return sc.ax, sc.ay, sc.az
	end

	function engine.arrived(): boolean
		return sc ~= nil and sc.arrived == true
	end

	-- The person a line points you to: whoever is waving you down, else the
	-- first not spoken to (victim, witness, caller), else the suspect.
	local function next_person(): any
		local best = nil
		for _, a in sc.list do
			if a.raid == nil and (not sc.var.raid or sc.var.crisis and not sc.raid_began)
				and not a.gone and valid(a.ped) and not a.resisting and not a.unseen then
				if a.act == "come" then
					return a
				end
				if best == nil and next(a.asked) == nil and a.role ~= "suspect" then
					best = a
				end
			end
		end
		if best == nil then
			local s = sc.actors.suspect
			if s ~= nil and not s.gone and not s.resisting and not s.cuffed and not s.unseen and valid(s.ped) then
				best = s
			end
		end
		return best
	end

	-- On scene: the caller comes to you, the suspect does what the call says.
	local function incident_now(): number
		if vise.stats then
			local stats = vise.stats()
			if type(stats) == "table" and type(stats.uptime_ms) == "number" then return stats.uptime_ms end
		end
		return polls * 500
	end

	local function begin_raid()
		if sc.raid_began then return end
		if sc.var.site then
			local me = ctx.player_ped()
			local x, y, z
			if me ~= nil then x, y, z = ctx.position(me) end
			if x == nil or y == nil or z == nil
				or not BankObjects.player_inside(call, me, sc.var.site.evidence[1], x, y, z, sc.entrance_open, sc.var.site.entrance_inside) then
				line("Enter through the marked Fleeca doors to begin the response.")
				return
			end
		end
		sc.raid_began = true
		add_clue("raid_started")
		if sc.var.site then
			if not sc.bank_breach_scheduled then
				sc.safe_at = incident_now() + 4000
				sc.vault_at = if math.random() < 0.35 then incident_now() + 10000 else nil
			end
			for _, a in sc.list do
				if a.raid == "flee" and not a.cuffed and not a.gone and math.random() < 0.5 then
					sc.dye_robber = a.ped
					break
				end
			end
		end
		if sc.var.crisis then
			ctx.notify("Response started", "Detain suspects, evacuate hostages and secure both evidence locations.", "call")
		else
			ctx.notify("Raid started", "Detain suspects, assist bystanders and secure both evidence locations.", "call")
		end
		all_rows()
	end

	-- Where to look: a circle round about where someone a call keeps out of sight is.
	local function show_search()
		for role, spec in (sc.var.search or {}) do
			local a = sc.actors[role]
			if a ~= nil and a.unseen and a.search_blip == nil and not a.gone and valid(a.ped) then
				local x, y, z = ctx.position(a.ped)
				if a.hide_spot ~= nil then
					x, y, z = a.hide_spot.x, a.hide_spot.y, a.hide_spot.z
				end
				if x ~= nil and y ~= nil then
					local r = spec.radius or SEARCH_M
					local ang, off = math.random() * math.pi * 2, math.random() * r * 0.5
					a.search_blip = "call3:" .. tostring(sc.id) .. ":search:" .. role -- (police.call_end clears call3:<id>:...)
					emit("police.map.set", { id = a.search_blip, kind = "area", x = x + math.cos(ang) * off, y = y + math.sin(ang) * off,
						z = z or sc.az, radius = r, name = "Search area", owner = "callouts" })
					log(string.format("scene %d: a search area for the %s (%d m)", sc.id, a.label, r))
				end
			end
		end
	end

	-- Someone a call kept out of sight is known now: their marker, no search circle.
	local function seen_now(a: any)
		if not a.unseen then
			return
		end
		a.unseen = false
		if a.search_blip ~= nil then
			emit("police.map.clear", { id = a.search_blip })
			a.search_blip = nil
		end
		emit("police.call_person", { id = sc.id, person = to_hex(a.ped), role = a.marker or a.role, desc = a.desc, on = true, seen = true })
	end

	-- What someone has to tell you by themselves: their `tell` line, or, for someone who
	-- came over to you as you arrived, what happened (their `what`).
	local function tell_line(a: any): any
		local L = (sc.var.lines or {})[a.role]
		if L == nil or a.told or a.raid ~= nil then
			return nil
		end
		return L.tell or (if a.came then L.what else nil)
	end

	-- Says it as you reach them: the call moves on without the talk list.
	local function tell(a: any)
		local L = (sc.var.lines or {})[a.role] or {}
		local words = tell_line(a)
		if words == nil or sc.outcome ~= nil then
			return
		end
		a.told = true
		a.asked.s_what = true
		if a.hurt then
			a.asked.s_hurt = true -- they've just told you: the ambulance row shows
		end
		if a.act == "come" or a.act == "argue" or a.act == "plead" or a.act == "watch" or a.act == "hide" then
			act(a, "face", "player")
		end
		local text = if L.tell ~= nil then one(L.tell) else (a.said.what or one(words))
		if L.tell == nil then
			a.said.what = text -- asked again, they say the same
		end
		answer(a, text or "...", L.tell_mood or (if L.tell == nil then L.what_mood else nil) or "help", L.tell_clue or (a.role .. "_what"))
		show_search()
		sc.rows_dirty = true
	end

	-- You found someone a call kept out of sight. A suspect runs, fights or gives up
	-- (the search's own odds); anyone else turns to you and says their piece.
	local function found(a: any)
		local spec = (sc.var.search or {})[a.role] or {}
		seen_now(a)
		log(string.format("scene %d: you found the %s", sc.id, a.label))
		if a.role == "suspect" then
			local roll = math.random()
			local run, fight = spec.run or 0.5, spec.fight or 0
			if roll < run then
				sc.suspect_away = true
				line(fill("There: the {suspect_label}! {Suspect_he}'s running!"))
				act(a, "run")
			elseif roll < run + fight then
				sc.suspect_away = false
				line(fill("There: the {suspect_label}! {Suspect_he}'s coming at you!"))
				act(a, "attack")
			else
				sc.suspect_away = false
				line(fill("There: the {suspect_label}. {Suspect_he} puts {suspect_his} hands up: detain {suspect_him}."))
				act(a, "give_up")
			end
		else
			if a.act == "hide" then
				act(a, "face", "player")
			end
			tell(a)
		end
		sc.rows_dirty = true
	end

	brought = function(a: any)
		a.brought = true
		local role = a.target
		local t = if role ~= nil then sc.actors[role] else nil
		act(a, "face", role)
		if t ~= nil and not t.gone and valid(t.ped) then
			act(t, "face", a.role)
			local L = (sc.var.lines or {})[t.role] or {}
			answer(t, one(L.reunited) or "There you are! Thank you, officer.", "thanks", "reunited")
		end
		log(string.format("scene %d: the %s is back with the %s", sc.id, a.label, if t ~= nil then t.label else "?"))
		if sc.outcome == nil then
			resolve("cleared", "Back together. Clear the call (Code 4) when you're done.")
		end
	end

	-- As you move about the scene: people with something to tell you say it when you
	-- reach them; people kept out of sight are found when you get close.
	local function near_tick(mx: number, my: number)
		for _, a in sc.list do
			if not a.gone and not a.dead and not a.resisting and not a.cuffed and valid(a.ped) then
				local to_tell = sc.outcome == nil and tell_line(a) ~= nil
				if a.unseen or to_tell then
					local x, y = ctx.position(a.ped)
					if x ~= nil and y ~= nil then
						local far = dist(x, y, mx, my)
						if a.unseen then
							if far <= (((sc.var.search or {})[a.role] or {}).found_m or FOUND_M) then
								found(a)
							end
						elseif far <= TELL_M then
							tell(a)
						end
					end
				end
			end
		end
	end

	-- The one thing to do now, for the active-call panel, from where the scene stands
	-- (talk = the panel may also name who to talk to next).
	local function objective(): (string, boolean)
		local var = sc.var
		local function low(a: any): string
			return string.lower(a.label)
		end
		if var.raid then
			return sc.hint_text or "Find out what happened: talk to the people there.", true
		end
		local t = sc.turn
		if t ~= nil and t.kind == "getaway" and (t.state == "to_car" or t.state == "getting_in") then
			return if t.jack then fill("Stop the suspect: they're pulling a driver out of {car_a}!")
				else fill("Stop the suspect before they get in {car_a}!"), false
		elseif t ~= nil and t.kind == "getaway" and t.state == "driving" then
			local s = sc.actors.suspect
			if s ~= nil and not s.gone and not s.dead and not s.cuffed and not s.stopped then
				return fill("Pursue {car_a}, plate starting {plate3} (marked): light them up to stop them."), false
			end
		elseif t ~= nil and t.kind == "collapse" and t.state == "down" then
			local v = sc.actors.victim
			if v ~= nil and not v.ems then
				return string.format("The %s collapsed: call them an ambulance (their list or the radio).", low(v)), false
			end
		end
		for _, a in sc.list do
			if not a.gone and not a.dead and a.resisting == "flee" then
				return string.format("Chase the %s: %s.", low(a), a.desc), false
			elseif not a.gone and not a.dead and a.resisting == "fight" then
				return string.format("The %s is fighting you: put them down, then cuff them.", low(a)), false
			end
		end
		for _, a in sc.list do
			if not a.unseen and not a.gone and not a.dead and not a.waiting and tell_line(a) ~= nil then
				return string.format("Go to the %s: %s.", low(a), a.desc), false
			end
		end
		for role in (var.search or {}) do
			local a = sc.actors[role]
			if a ~= nil and a.unseen and not a.gone then
				return string.format("Search the marked area for the %s: %s.", low(a), a.desc), false
			end
		end
		for _, a in sc.list do
			if a.act == "follow" and not a.brought and not a.gone then
				local t = if a.target ~= nil then sc.actors[a.target] else nil
				return string.format("Walk the %s back to the %s.", low(a), if t ~= nil then low(t) else "caller"), false
			end
		end
		local s = sc.actors.suspect
		if s ~= nil and not s.gone and not s.dead then
			if s.stopped and not s.cuffed then
				if var.find ~= nil and not sc.clue_keys.frisk then
					return string.format("Search the %s: Frisk, on their list.", low(s)), false
				elseif var.lies and not sc.confronted and sc.can_confront() then
					return string.format("Confront the %s with what you have.", low(s)), false
				end
				return string.format("Your call on the %s: arrest, ticket or let them go.", low(s)), false
			elseif s.act == "give_up" then
				return string.format("Detain the %s: Detain them, on their list.", low(s)), false
			elseif sc.suspect_away then
				return string.format("Find the %s: ask someone which way they went.", low(s)), true
			end
		end
		for _, item in sc.items or {} do
			if item.marked and not item.found then
				return string.format("Check the %s: it's marked on the map.", string.lower(item.item.title or "lead")), false
			end
		end
		return sc.hint_text or "Find out what happened: talk to the people there.", true
	end
	local function arrive(me: string)
		sc.arrived = true
		sc.arrived_poll = polls
		sc.arrived_ms = if vise.stats then vise.stats().uptime_ms else nil
		local var = sc.var
		if var.raid then
			if var.site == nil then sc.response_at = incident_now() + (if var.crisis then 20000 else 4000) end
			if var.crisis and valid(sc.anchor) then
				local p = sc.bank_briefing or { sc.ax, sc.ay, sc.az }
				emit("police.map.set", { id = "briefing:" .. sc.id, kind = "point", x = p[1], y = p[2], z = p[3],
					name = "Negotiation contact", owner = "callouts" })
			end
		end
		log(string.format("scene %d: you're on scene", sc.id))
		if sc.turn == nil then turns.pick() end -- (there before the first live poll)
		turns.arrive()
		emit("police.call_arrive", { id = sc.id })
		emit("police.radio", { line = "onscene" })
		for role, words in (var.arrive or {}) do
			local a = sc.actors[role]
			if a ~= nil and not a.gone and valid(a.ped) then
				a.came = words == "come"
				act_words(a, words)
			end
		end
		-- The suspect may run or fight as you come.
		local s = sc.actors.suspect
		local odds = var.odds or {}
		local roll = math.random()
		if s ~= nil and not s.gone and valid(s.ped) and not s.resisting then
			if roll < (odds.arrive_run or 0) then
				log(string.format("scene %d: the suspect runs as you arrive", sc.id))
				act(s, "run")
				sc.suspect_away = true
			elseif roll < (odds.arrive_run or 0) + (odds.arrive_fight or 0) then
				log(string.format("scene %d: the suspect fights as you arrive", sc.id))
				act(s, "attack")
			end
		end
		-- Nobody there to say where to look: the search area shows at once.
		if var.search ~= nil then
			local teller = false
			for _, a in sc.list do
				if not a.unseen and not a.gone and valid(a.ped) and tell_line(a) ~= nil then
					teller = true
				end
			end
			if not teller then
				show_search()
			end
		end
		local hint = one(var.hint)
		if sc.escalated then
			-- The response clock turned it into a fight before you got there.
			hint = "They're fighting now! Order them to stop, then find out what happened."
		end
		if sc.kind_key == "bank_heist" then
			local _, _, remaining = hostage_counts()
			ctx.notify("Fleeca robbery in progress", string.format(
				"%d hostages inside. Talk to the marked negotiator outside, or enter through the marked doors.", remaining), "call")
			sc.quiet_until = polls + QUIET_POLLS
		elseif hint ~= nil then
			sc.hint_text = fill(hint)
			ctx.notify("On scene", sc.hint_text, "answer")
			sc.quiet_until = polls + QUIET_POLLS
		end
		all_rows()
	end

	function engine.poll_glass(tick, refresh)
		local site = if sc ~= nil and not sc.offered and sc.kind_key == "bank_heist" then sc.var.site else nil
		if site == nil then
			if glass_site ~= nil then break_glass(nil, nil, 0, 0, 0, tick) end
			glass_site, glass_player = nil, nil
			return
		end
		if sc.entrance_prompt ~= nil and prompts.pressed(sc.entrance_prompt) then
			sc.entrance_requested = true
		end
		if refresh or glass_site ~= site then
			glass_site, glass_player = site, ctx.player_ped()
			if valid(glass_player) then
				glass_x, glass_y, glass_z = ctx.position(glass_player)
			else
				glass_x = nil
			end
		end
		if glass_x ~= nil and glass_y ~= nil and glass_z ~= nil then
			local struck = break_glass(glass_player, site, glass_x, glass_y, glass_z, tick)
			if struck ~= nil and sc.entrance ~= nil then
				for _, entry in sc.entrance.doors do
					if entry.entity == struck and not entry.hidden then
						if BankObjects.break_entry(call, valid, { doors = { entry } }, false, true) then
							log(string.format("scene %d: broke the struck Fleeca door leaf", sc.id))
						end
						break
					end
				end
			end
		end
	end

	function engine.restore_entrances()
		if next(pending_entrances) == nil and fleeca_access_site == nil then return end
		local me = ctx.player_ped()
		if me == nil then return end
		local x, y = ctx.position(me)
		if x == nil or y == nil then return end
		if fleeca_access_site ~= nil and (sc == nil or sc.var.site == nil or not sc.var.raid)
			and dist(x, y, fleeca_access_site.centre[1], fleeca_access_site.centre[2]) > 55
			and BankObjects.restore_location(call, FLEECA_LOCATION) then
			fleeca_access_site = nil
		end
		for site, entrance in pending_entrances do
			local d = dist(x, y, site.centre[1], site.centre[2])
			if d > 45 and BankObjects.restore_entry(call, entrance) then
				pending_entrances[site] = nil
			end
		end
	end

	-- Every half a second while a call is on. `list_open`: the talk list is up.
	-- The response clock (CLOCK_* above). d: your distance from the place (nil: only
	-- the late costs, once the scene is live).
	response_clock = function(d: number?)
		local var = sc.var
		local spec = var.clock
		if spec == nil then
			spec = (sc.kind or {}).clock
		end
		-- (A street call made at a public spot, nobody being near, still runs on the clock.)
		local fixed_site = var.site ~= nil and var.site.public ~= true
		if type(spec) ~= "table" or var.raid or fixed_site or sc.seen or Settings.call_clock == false then
			return
		end
		if d ~= nil and not sc.offered then
			local now_ms = incident_now()
			if sc.clock_from == nil then
				-- From when the call was given or taken (its first poll can be seconds later).
				local from = math.min(sc.accepted_ms or sc.began_ms or now_ms, now_ms)
				sc.clock_from = from
				sc.clock_warn = from + (CLOCK_WARN_S + d / CLOCK_WARN_MPS) * 1000
				sc.clock_late = from + (CLOCK_LATE_S + d / CLOCK_LATE_MPS) * 1000
				log(string.format("scene %d: the response clock runs (%.0f m away, %.0f s in): hurried at %.0f s, late at %.0f s",
					sc.id, d, (now_ms - from) / 1000, (sc.clock_warn - from) / 1000, (sc.clock_late - from) / 1000))
			end
			if sc.arrived then
				if sc.clock_s == nil then
					sc.clock_s = math.floor(((sc.arrived_ms or now_ms) - sc.clock_from) / 1000)
					log(string.format("scene %d: on scene %d s after taking the call%s", sc.id, sc.clock_s,
						if sc.late then " (late)" elseif not sc.clock_warned then " (quick)" else ""))
				end
			elseif not sc.late then
				if not sc.clock_warned and now_ms >= sc.clock_warn then
					sc.clock_warned = true
					log(string.format("scene %d: the response clock: Dispatch hurries you (%.0f m away)", sc.id, d))
					ctx.notify("Dispatch", spec.warn or "The caller is still on the line. Step it up.", "call")
				end
				if now_ms >= sc.clock_late then
					sc.late = true
					log(string.format("scene %d: the response clock: late (%.0f m away)", sc.id, d))
					if sc.stage ~= "live" then
						-- Nobody there is made yet (a scene is built as you come near): Dispatch
						-- tells you now what got worse; it happens once the scene is built.
						local told = {}
						local escalates = table.find(spec.cost or {}, "escalate") ~= nil
						for _, cost in spec.cost or {} do
							if not (cost == "gone" and (escalates or var.guilty == false)) then
								table.insert(told, LATE_WORDS[cost] or cost)
							end
						end
						if #told > 0 then
							sc.late_told = true
							local text = table.concat(told, " and ")
							ctx.notify("Dispatch", "Update: " .. string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2) .. ".", "call")
						end
					end
				end
			end
		end
		if not sc.late or sc.late_applied or sc.stage ~= "live" then
			return
		end
		sc.late_applied = true
		local s, v = sc.actors.suspect, sc.actors.victim
		local function here(a: any): boolean
			return a ~= nil and not a.gone and valid(a.ped) and not a.resisting and not a.cuffed
		end
		local function calm(a: any)
			if a.fighting then
				a.fighting = false
				fight_attributes(a.ped, false)
			end
		end
		local did, words = {}, {}
		for _, cost in spec.cost or {} do
			local done = false
			if cost == "hurt" and here(v) and not v.hurt_set then
				v.late_hurt = true -- (their call's own hurt words may say they're fine: the recorded line instead)
				calm(v)
				act(v, "sit_hurt", if here(s) then "suspect" else nil)
				done = true
			elseif cost == "escalate" and here(s) and here(v) and not sc.arrived and not s.fighting then
				act(s, "fight", "victim")
				act(v, "fight", "suspect")
				did.escalate = true
				sc.escalated = true
				done = true
			elseif cost == "gone" and here(s) and not sc.arrived and not did.escalate and s.act ~= "walk_away"
				and not sc.suspect_away and var.guilty ~= false then
				calm(s)
				act(s, "walk_away")
				done = true
			end
			if done then
				table.insert(words, LATE_WORDS[cost] or cost)
			end
		end
		log(string.format("scene %d: late: %s", sc.id, if #words > 0 then table.concat(words, ", ") else "no change at the scene"))
		if #words > 0 and not sc.late_told then
			local text = table.concat(words, " and ")
			ctx.notify("Dispatch", "Update: " .. string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2) .. ".", "call")
		end
	end

	-- Turns (calls rework, 2026-12-16; design on devboard card mxpgeb6w8os): about two calls in
	-- three take a turn once you're there, and Dispatch hints at it on the way. A turn is picked
	-- on the first poll of a call from what its variant has (a suspect, a victim), never the same
	-- kind twice running:
	--   getaway     the suspect runs to a parked car near and drives off in it (world.luau's
	--               car theft, live: go to, enter, drive wander); traffic.luau knows the car
	--               (police.suspect_car run = true): light them up and it's a pursuit.
	--   accomplice  someone near was with them: once you stop or cuff the suspect, they rush
	--               you or run (resist.luau's fight and flee).
	--   collapse    the victim goes down 20-35 s in (act lie: hurt); the radio's Ambulance is
	--               for them; left over TURN_WAIT_MS without one, the grade drops a step.
	-- (2026-12-16, second batch)
	--   armed       the suspect pulls a pistol (VISE::_GIVE_ITEM_TO_PED, live in the fight probe
	--               2026-12-16) when you're close or 8-20 s in, and fights (act attack).
	--   crowd       a few people near stop and film you (they face you all call); fire your gun
	--               or the suspect dies and it's online (the grade drops a step).
	--   hiding      a second suspect hides near (act hide); within HIDE_FOUND_M they run.
	--   ambush      the call was a setup: near the caller, they and one more pull pistols.
	local TURN_CHANCE = 0.65
	local TURN_WAIT_MS = 90000
	local GETAWAY_CAR_M = 60.0
	local GETAWAY_SPEED = 26.0
	local GETAWAY_FLAGS = 0x104083 -- world.luau's KEEP_SEAT_FLAGS (live)
	local TURN_PISTOL = 0x5875B5DC
	local ARMED_NEAR_M = 6.0
	local HIDE_FOUND_M = 8.0
	local AMBUSH_NEAR_M = 7.0
	local last_turn: string? = nil
	local forced_turn: string? = nil -- an AFK run's pick for the next call (engine.force_turn)

	local function turn_fits(kind: string): boolean
		local var = sc.var
		if var.raid or var.feature ~= nil or (var.site ~= nil and not var.site.public) or var.no_suspect then
			return false
		end
		local cast = table.concat(var.cast or {}, " ")
		local has_suspect = string.find(cast, "suspect", 1, true) ~= nil
		if kind == "getaway" then
			return has_suspect and var.guilty ~= false and not var.at_car
		elseif kind == "accomplice" then
			return has_suspect and var.guilty ~= false
		elseif kind == "collapse" then
			return string.find(cast, "victim", 1, true) ~= nil
		elseif kind == "armed" or kind == "hiding" then
			return has_suspect and var.guilty ~= false
		elseif kind == "crowd" then
			return true
		elseif kind == "ambush" then
			return string.find(cast, "caller", 1, true) ~= nil and not var.at_car
		end
		return false
	end

	local TURN_UPDATES = {
		getaway = { "Caller says the suspect keeps looking at the parked cars. Might try to drive off.",
			"Update: caller thinks the suspect has car keys in hand. Watch the vehicles." },
		accomplice = { "Update: caller says the suspect isn't alone. A second person was with them.",
			"Caller reports someone hanging around who came with the suspect. Use caution." },
		collapse = { "Update: the victim's hurt worse than first thought. Caller says they look unsteady.",
			"Caller says the victim is pale and struggling. Expedite." },
		armed = { "Update: caller thinks the suspect has something in their waistband. Possibly armed.",
			"Caller reports a bulge under the suspect's shirt. Approach with caution." },
		crowd = { "Update: we're getting more calls about this one. People are gathering.",
			"Heads up, a crowd's forming at the scene. Expect phones out." },
		hiding = { "Update: caller saw a second person duck out of sight nearby.",
			"Caller says someone else ran and hid when they called us." },
		ambush = { "Update: the caller hung up when we asked for a callback number.",
			"Caller's number comes back to a burner phone. Use caution." },
	}

	function turns.pick()
		sc.turn = { kind = "none", state = "off" }
		local forced = forced_turn
		forced_turn = nil
		if forced ~= nil then
			if forced ~= "none" and turn_fits(forced) then
				sc.turn = { kind = forced, state = "primed", told = false }
				last_turn = forced
			end
			log(string.format("scene %d: turn: %s (an AFK run's pick)", sc.id, sc.turn.kind))
			return
		end
		if math.random() >= TURN_CHANCE then
			log(string.format("scene %d: turn: none this call", sc.id))
			return
		end
		local kinds = {}
		for _, k in { "getaway", "getaway", "accomplice", "accomplice", "collapse", "collapse", "armed", "armed",
			"crowd", "crowd", "hiding", "hiding", "ambush" } do
			if k ~= last_turn and turn_fits(k) then
				table.insert(kinds, k)
			end
		end
		if #kinds == 0 then
			log(string.format("scene %d: turn: none fits this call", sc.id))
			return
		end
		local kind = kinds[math.random(#kinds)]
		last_turn = kind
		sc.turn = { kind = kind, state = "primed", told = false }
		log(string.format("scene %d: turn: %s", sc.id, kind))
	end

	-- On the way: one update that hints at the turn (more than 40% of the way there).
	local function turn_update(d: number)
		local t = sc.turn
		if t.told or t.kind == "none" then
			return
		end
		sc.turn_d0 = sc.turn_d0 or d
		if d > (sc.turn_d0 :: number) * 0.6 or d < ARRIVE_M * 1.5 then
			return
		end
		t.told = true
		local text = pick(TURN_UPDATES[t.kind])
		emit("police.radio", { tone = "reader_alert" })
		ctx.notify("Dispatch update", text, "call")
		sc.hint_update = text
		log(string.format("scene %d: turn update on the way (%.0f m out): %s", sc.id, d, text))
	end

	local function turn_actor(role: string): any
		local a = sc.actors[role]
		if a == nil or a.gone or not valid(a.ped) or dead(a.ped) then
			return nil
		end
		return a
	end

	function turns.arrive()
		local t = sc.turn
		if t == nil or t.kind == "none" then
			return
		end
		local now = incident_now()
		if t.kind == "getaway" then
			t.at = now + math.random(3000, 8000)
		elseif t.kind == "collapse" then
			t.at = now + math.random(20000, 35000)
		elseif t.kind == "accomplice" then
			local s = turn_actor("suspect")
			local list = people_near_anchor(35)
			for _, p in list do
				if p.d >= 6 and s ~= nil and p.ped ~= s.ped then
					local a = new_actor("accomplice", p.ped, false)
					a.label = "Accomplice"
					call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", a.ped, KEEP_S)
					act(a, "watch", "suspect")
					t.ped = a.ped
					log(string.format("scene %d: turn: the accomplice is %s %.0f m off", sc.id, a.desc or "someone", p.d))
					break
				end
			end
			if t.ped == nil then
				t.state = "off"
				log(string.format("scene %d: turn: nobody near to be the accomplice", sc.id))
			end
		elseif t.kind == "armed" then
			t.at = now + math.random(8000, 20000)
		elseif t.kind == "ambush" then
			t.at = now + math.random(15000, 30000)
		elseif t.kind == "crowd" then
			t.crowd = {}
			for _, p in people_near_anchor(30) do
				if p.d >= 4 and #t.crowd < 4 then
					table.insert(t.crowd, p.ped)
					call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", p.ped, KEEP_S)
					call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", p.ped, true)
				end
			end
			if #t.crowd == 0 then
				t.state = "off"
				log(string.format("scene %d: turn: nobody near for a crowd", sc.id))
			else
				ctx.notify("People are filming", "A crowd has their phones on you. Keep it by the book.", "call")
				sc.turn_note = "A crowd filmed the whole call, and it was by the book."
				log(string.format("scene %d: turn: a crowd of %d films you", sc.id, #t.crowd))
			end
		elseif t.kind == "hiding" then
			local s = turn_actor("suspect")
			for _, p in people_near_anchor(45) do
				if p.d >= 15 and (s == nil or p.ped ~= s.ped) then
					local a = new_actor("hider", p.ped, false)
					a.label = "Second suspect"
					-- Kept from the game's clean-up (live 2026-12-16 the game took one back: K9 found nobody).
					call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", a.ped, KEEP_S)
					act(a, "hide")
					t.ped = a.ped
					sc.turn_note = "A second suspect was hiding nearby; you never found them."
					log(string.format("scene %d: turn: a second suspect hides %.0f m off (%s)", sc.id, p.d, a.desc or "someone"))
					break
				end
			end
			if t.ped == nil then
				t.state = "off"
				log(string.format("scene %d: turn: nobody near to be the second suspect", sc.id))
			end
		end
	end

	-- A pistol for someone the turn arms: the give is queued, so the gun is put in their hand
	-- and loaded on a later poll (turn_draw).
	local function turn_give_gun(ped: string)
		local ok, r = call("VISE::_GIVE_ITEM_TO_PED", "h,u32,i32->i32", ped, TURN_PISTOL, 1)
		log(string.format("scene %d: turn: a pistol given (%s)", sc.id, if ok then tostring(r) else "failed: " .. tostring(r)))
	end
	local function turn_draw(a: any)
		local ok_a, ammo = call("WEAPON::GET_PED_AMMO_TYPE_FROM_WEAPON", "h,u32->u32", a.ped, TURN_PISTOL)
		if ok_a and type(ammo) == "number" and ammo ~= 0 then
			call("WEAPON::SET_PED_AMMO_BY_TYPE", "h,u32,i32,u32->", a.ped, ammo, 60, 0)
		end
		call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", a.ped, TURN_PISTOL, true, 0, false, false, 4)
		join(a)
		fight_attributes(a.ped, true)
		act(a, "attack")
		a.armed = true
	end
	local function near_you(ped: string): number
		local me = ctx.player_ped()
		if me == nil then
			return math.huge
		end
		local mx, my = ctx.position(me)
		local x, y = ctx.position(ped)
		if mx == nil or my == nil or x == nil or y == nil then
			return math.huge
		end
		return dist(mx, my, x, y)
	end

	-- A car for the getaway within GETAWAY_CAR_M: an empty parked one first (nearest), else one
	-- with someone in it going slowly (they pull the driver out: TASK_ENTER_VEHICLE does).
	local function getaway_car(sx: number, sy: number, sz: number): (string?, { string }?, boolean)
		local best, best_entry, best_d, best_jack = nil, nil, math.huge, false
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return nil, nil, false
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", sx, sy, sz, GETAWAY_CAR_M, set, VEHICLES) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, math.min(if ok_n and type(n) == "number" then n else 0, 32) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				local ok_v, car = false, nil
				if ok_item then
					ok_v, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
				end
				if ok_v and valid(car) then
					local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
					local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
					local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
					local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
					local entry = if ok_m and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] else nil
					local x, y, cz = ctx.position(car)
					local jack = valid(driver)
					local _, drivable = call("VEHICLE::IS_VEHICLE_DRIVEABLE", "h,b,b->b", car, false, false)
					if not jack then
						-- Parked means the engine's off: traffic stopped at a light can read as empty
						-- (a stand-in driver) and pull away (live 2026-12-16: 29 m to 107 m in 6 s).
						local _, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", car)
						if running ~= false then
							drivable = false
						end
					end
					if law ~= true and drivable == true and type(v) == "number" and v < (if jack then 6.0 else 0.5) and x ~= nil
						and cz ~= nil and math.abs(cz - sz) <= 3 and (entry == nil or not CAR_SKIP[entry[1]]) and driver ~= ctx.player_ped() then
						local d = dist(x, y, sx, sy) + (if jack then 25 else 0) -- an empty car is worth 25 m
						if d < best_d then
							best, best_entry, best_d, best_jack = car, entry, d, jack
						end
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return best, best_entry, best_jack
	end

	local function turn_getaway_go(s: any)
		local t = sc.turn
		local sx, sy, sz = ctx.position(s.ped)
		local car, entry, jack = nil, nil, false
		if sx ~= nil and sy ~= nil and sz ~= nil then
			car, entry, jack = getaway_car(sx, sy, sz)
		end
		if car == nil then
			-- No car to take: they run on foot instead.
			t.state = "done"
			log(string.format("scene %d: turn: getaway: no parked car near; they run on foot", sc.id))
			act(s, "run")
			sc.suspect_away = true
			ctx.notify("The suspect's running!", "They bolted. Go after them.", "call")
			return
		end
		local cx, cy = ctx.position(car)
		if cx == nil or sx == nil or dist(cx, cy, sx, sy) > GETAWAY_CAR_M then
			t.state = "done"
			act(s, "run")
			sc.suspect_away = true
			return
		end
		car_words(entry)
		new_plate()
		t.car, t.state, t.step_at, t.jack = car, "to_car", incident_now(), jack
		act(s, "none")
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", s.ped, true)
		if not jack then
			call("VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", car, 1) -- (a locked car: half the world's thefts never got in)
		end
		-- The enter task walks (runs, at 2.0) there itself.
		call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", s.ped, car, 30000, -1, 2.0, 0)
		call("PED::SET_PED_KEEP_TASK", "h,b->", s.ped, true)
		speak(s, "scared")
		ctx.notify(if jack then "The suspect's carjacking someone!" else "The suspect's going for a car!",
			fill(if jack then "They're pulling a driver out of {car_a}. Stop them!" else "They're running for {car_a}. Stop them before they get in!"), "call")
		log(string.format("scene %d: turn: getaway: the suspect runs for %s %s %.0f m off", sc.id,
			if jack then "an occupied" else "a parked", sc.vars.car, dist(cx, cy, sx, sy)))
	end

	local function turn_getaway_step(s: any)
		local t = sc.turn
		local car = t.car
		if not valid(car) then
			t.state = "done"
			return
		end
		local now = incident_now()
		if t.state == "to_car" then
			local sx, sy = ctx.position(s.ped)
			local cx, cy = ctx.position(car)
			local d = if sx ~= nil and cx ~= nil then dist(sx, sy, cx, cy) else 99
			if (now - t.step_at) % 3000 < 500 then
				log(string.format("scene %d: turn: getaway: %.1f m from the car", sc.id, d))
			end
			if d <= 4.0 then
				t.state, t.step_at = "getting_in", now
			elseif now - t.step_at > 25000 then
				t.state = "done"
				act(s, "run")
				log(string.format("scene %d: turn: getaway: never reached the car; runs on foot", sc.id))
			elseif (now - t.step_at) % 4000 < 500 then
				call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", s.ped, car, 30000, -1, 2.0, 0)
			end
		elseif t.state == "getting_in" then
			local _, at_wheel = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
			if at_wheel == s.ped then
				call("VEHICLE::SET_DISABLE_PRETEND_OCCUPANTS", "h,b->", car, true)
				call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", s.ped, 1.0)
				call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", s.ped, car, GETAWAY_SPEED, GETAWAY_FLAGS, false)
				emit("police.suspect_car", { car = to_hex(car), person = to_hex(s.ped), on = true, stolen = true, blip = false,
					run = true, charge = "Vehicle theft" })
				sc.suspect_away = true
				t.state = "driving"
				s.unseen = nil
				s.marker = "suspect"
				emit("police.call_person", { id = sc.id, person = to_hex(s.ped), role = "suspect", desc = s.desc, on = true })
				sc.rows_dirty = true
				emit("police.radio", { tone = "reader_alert" })
				ctx.notify("Suspect fleeing in a car", fill("{Car_a}, plate starting {plate3}. Light them up to stop them: they'll run."), "call")
				line(fill("The suspect is getting away in {car_a}, plate starting {plate3}."))
				log(string.format("scene %d: turn: getaway: the suspect drives off (plate %s)", sc.id, sc.vars.plate or "?"))
			elseif now - t.step_at > 7000 and not t.seated then
				-- Still at the door after 7 s (stuck on the door, a lock): in they go.
				local sx, sy = ctx.position(s.ped)
				local cx, cy = ctx.position(car)
				local near = sx ~= nil and cx ~= nil and dist(sx, sy, cx, cy) <= 4.0
				local _, in_any = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", s.ped, false, true, false)
				if not t.checked then
					t.checked = true
					log(string.format("scene %d: turn: getaway: 7 s at the car: %.1f m from it, in a car %s, someone at the wheel %s",
						sc.id, if sx ~= nil and cx ~= nil then dist(sx, sy, cx, cy) else -1, tostring(in_any), tostring(valid(at_wheel))))
				end
				if near and in_any ~= true and not valid(at_wheel) then
					t.seated = true
					call("PED::SET_PED_INTO_VEHICLE", "h,h,i32->", s.ped, car, -1)
					log(string.format("scene %d: turn: getaway: stuck at the door; seated", sc.id))
				elseif now - t.step_at > 20000 then
					t.state = "done"
					act(s, "run")
					log(string.format("scene %d: turn: getaway: couldn't get in; runs on foot", sc.id))
				end
			elseif now - t.step_at > 20000 then
				t.state = "done"
				act(s, "run")
				log(string.format("scene %d: turn: getaway: couldn't get in; runs on foot", sc.id))
			end
		end
	end

	-- Every poll of a call (sc set): the pick, the update on the way, the turn's moment.
	function turns.poll(d: number)
		if sc.turn == nil then
			turns.pick()
		end
		local t = sc.turn
		if t.kind == "none" or t.state == "off" or t.state == "done" then
			return
		end
		if not sc.arrived then
			turn_update(d)
			return
		end
		local now = incident_now()
		if t.kind == "getaway" then
			local s = turn_actor("suspect")
			if s ~= nil and s.unseen then
				return -- not found yet (a search call): the turn waits
			end
			if s == nil or s.cuffed or s.stopped or s.resisting then
				if t.state ~= "primed" and t.state ~= "driving" then
					log(string.format("scene %d: turn: getaway stopped before they got away", sc.id))
					sc.turn_note = "Stopped the suspect before they could drive off."
				end
				if t.state ~= "driving" then t.state = "done" end
				return
			end
			if t.state == "primed" and t.at ~= nil and now >= t.at then
				turn_getaway_go(s)
			elseif t.state == "to_car" or t.state == "getting_in" then
				turn_getaway_step(s)
			end
		elseif t.kind == "armed" then
			local s = turn_actor("suspect")
			if s == nil or s.unseen then
				if s == nil then t.state = "done" end
				return
			end
			if t.state == "primed" and (s.cuffed or s.resisting) then
				t.state = "done"
				if s.cuffed then
					sc.turn_note = "Cuffed the suspect before they could reach the gun they carried."
				end
				return
			end
			if t.state == "primed" and ((t.at ~= nil and now >= t.at) or near_you(s.ped) <= ARMED_NEAR_M) then
				turn_give_gun(s.ped)
				t.state, t.step_at = "drawing", now
			elseif t.state == "drawing" and now - t.step_at >= 1500 then
				t.state = "done"
				turn_draw(s)
				emit("police.radio", { tone = "reader_alert" })
				ctx.notify("Gun!", "The suspect pulled a pistol. Take cover and take them down.", "call")
				sc.turn_note = "The suspect pulled a gun."
				log(string.format("scene %d: turn: the suspect draws a pistol %.0f m from you", sc.id, near_you(s.ped)))
			end
		elseif t.kind == "ambush" then
			local c = turn_actor("caller")
			if c == nil then
				t.state = "done"
				return
			end
			local d = near_you(c.ped)
			if t.state == "primed" and (d <= AMBUSH_NEAR_M or (t.at ~= nil and now >= t.at and d <= 30)) then
				turn_give_gun(c.ped)
				t.gunmen = { c }
				for _, p in people_near_anchor(25) do
					if p.d >= 5 then
						local g = new_actor("gunman", p.ped, false)
						g.label = "Gunman"
						turn_give_gun(g.ped)
						table.insert(t.gunmen, g)
						break
					end
				end
				t.state, t.step_at = "drawing", now
			elseif t.state == "drawing" and now - t.step_at >= 1500 then
				t.state = "done"
				for _, g in t.gunmen do
					if valid(g.ped) then turn_draw(g) end
				end
				emit("police.radio", { tone = "reader_alert" })
				ctx.notify("It's a setup!", "The caller's armed and not alone. Get to cover!", "call")
				sc.turn_note = "The call was a setup: an ambush."
				log(string.format("scene %d: turn: ambush: %d gunman(s) draw on you", sc.id, #t.gunmen))
			end
		elseif t.kind == "crowd" then
			local me = ctx.player_ped()
			if me ~= nil and not t.filmed then
				local _, firing = call("PED::IS_PED_SHOOTING", "h->b", me)
				local s = sc.actors.suspect
				if firing == true or (s ~= nil and s.ped ~= nil and valid(s.ped) and dead(s.ped)) then
					t.filmed = true
					sc.turn_penalty = (sc.turn_penalty or 0) + 1
					sc.turn_note = "A crowd filmed it all. The video's already online."
					ctx.notify("It's on camera", "The crowd got that on video. Expect questions.", "call")
					log(string.format("scene %d: turn: the crowd filmed force", sc.id))
				end
			end
			if me ~= nil and polls % 8 == 0 then
				local mx, my, mz = ctx.position(me)
				if mx ~= nil then
					for _, ped in t.crowd do
						if valid(ped) and not dead(ped) then
							call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", ped, mx, my, mz, TURN_MS)
						end
					end
				end
			end
		elseif t.kind == "hiding" then
			local x = turn_actor("hider")
			if x == nil then
				t.state = "done"
				return
			end
			if t.state == "primed" and near_you(x.ped) <= HIDE_FOUND_M then
				t.state = "done"
				join(x)
				act(x, "run")
				ctx.notify("Found the second one!", "They were hiding and now they're running. Get them.", "call")
				sc.turn_note = "Found the second suspect hiding nearby."
				log(string.format("scene %d: turn: the second suspect is found and runs", sc.id))
			end
		elseif t.kind == "collapse" then
			local v = turn_actor("victim")
			if v == nil then
				t.state = "done"
				return
			end
			if t.state == "primed" and t.at ~= nil and now >= t.at then
				act(v, "lie")
				v.asked.s_hurt = true -- plain to see: "Call them an ambulance" shows at once
				speak(v, "hurt")
				t.state, t.since = "down", now
				sc.rows_dirty = true
				ctx.notify("The " .. string.lower(v.label) .. " collapsed!", "Call them an ambulance from their list or the radio. They need help now.", "call")
				log(string.format("scene %d: turn: the %s collapses", sc.id, v.label))
			elseif t.state == "down" then
				if v.ems then
					t.state = "done"
					sc.turn_note = "Got the " .. string.lower(v.label) .. " an ambulance in time."
				elseif now - t.since > TURN_WAIT_MS then
					t.state = "done"
					sc.turn_penalty = (sc.turn_penalty or 0) + 1
					sc.turn_note = "The " .. string.lower(v.label) .. " waited too long for an ambulance."
					log(string.format("scene %d: turn: the %s waited too long", sc.id, v.label))
				end
			end
		end
	end

	-- The accomplice makes their move once the suspect is stopped or cuffed.
	function turns.event(event: string, a: any)
		local t = sc.turn
		if t == nil or t.kind ~= "accomplice" or t.state ~= "primed" or not sc.arrived or a.role ~= "suspect" then
			return
		end
		if event ~= "police.order" and event ~= "police.hold" and event ~= "police.arrested" and event ~= "police.resist" then
			return -- (stopped, cuffed, arrested, or the suspect runs or fights: the partner moves too)
		end
		local x = turn_actor("accomplice")
		if x == nil then
			t.state = "done"
			return
		end
		t.state = "done"
		join(x)
		if math.random() < 0.6 then
			fight_attributes(x.ped, true)
			act(x, "attack")
			ctx.notify("Behind you!", "The suspect's partner is coming at you. Take them down.", "call")
			log(string.format("scene %d: turn: the accomplice attacks", sc.id))
		else
			act(x, "run")
			ctx.notify("A second suspect is running!", "The suspect's partner just bolted. Go after them.", "call")
			log(string.format("scene %d: turn: the accomplice runs", sc.id))
		end
		sc.turn_note = "The suspect had a partner on scene."
	end

	-- The radio's ambulance for the victim who collapsed (backup.luau's service result).
	function turns.service(p: any)
		local t = sc.turn
		if t == nil or t.kind ~= "collapse" or t.state ~= "down" or type(p) ~= "table" or p.kind ~= "ems" then
			return
		end
		local v = turn_actor("victim")
		if v ~= nil and p.target == to_hex(v.ped) and p.success == true then
			v.ems, v.hurt = true, false
		end
	end

	-- Who's out of sight on this call (the K9 search looks for them): a hiding second
	-- suspect, anyone a search call hasn't found yet.
	function engine.hidden(): { string }
		local out = {}
		if sc == nil then
			return out
		end
		for _, a in sc.list do
			if not a.gone and valid(a.ped) and not dead(a.ped)
				and (a.unseen or (a.role == "hider" and sc.turn ~= nil and sc.turn.state == "primed")) then
				table.insert(out, a.ped)
			end
		end
		return out
	end

	function engine.force_turn(kind: string)
		forced_turn = kind
	end

	function engine.poll(list_open: boolean, line_free: boolean)
		polls += 1
		if sc == nil then
			return
		end
		local me = ctx.player_ped()
		if me == nil then
			return
		end
		local _, me_dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", me)
		if me_dead == true then
			log(string.format("scene %d: you died; the call is dropped", sc.id))
			sc.note = "You went down."
			engine.finish("dropped")
			return
		end
		local mx, my, mz = ctx.position(me)
		if mx == nil or my == nil then
			return
		end
		local d = dist(mx, my, sc.ax, sc.ay)
		response_clock(d)
		if sc.stage == "route" then
			if sc.var.site ~= nil and sc.var.site.exterior then
				if d > 60 or mz == nil or math.abs(mz - sc.az) > 10 then
					sc.waiting_for_site = nil
					return
				end
				call("STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", sc.ax, sc.ay, sc.az)
				sc.waiting_for_site = sc.waiting_for_site or polls
				if (polls - sc.waiting_for_site) % 4 ~= 0 then return end
				local point
				if sc.var.feature == "pet" then
					local owner = { sc.ax, sc.ay, sc.az }
					local spot = sc.var.site.dog
					if spot and street_access.near(owner, spot[1], spot[2], spot[3])
						and sc.var.site.dog_area_clear(me) then
						point = owner
					end
				else
					point = street_access.exterior(sc.ax, sc.ay, sc.az)
				end
				if point ~= nil then
					sc.ax, sc.ay, sc.az = table.unpack(point)
					if sc.var.at_car then
						local car = parked_car_at(sc.ax, sc.ay, sc.az, sc.var.service == "tow")
						if car == nil then
							line("Dispatch found no parked vehicle at the public entrance. Returning you to service.")
							engine.finish("missed")
							return
						end
						sc.car = car
					end
					log(string.format("scene %d: public approach for %s at %.1f %.1f %.1f", sc.id, sc.var.site.name, sc.ax, sc.ay, sc.az))
					emit("police.call_area", { id = sc.id, x = sc.ax, y = sc.ay, z = sc.az, radius = 40, on = true, title = sc.title })
					cast_start()
				elseif polls - sc.waiting_for_site >= 36 then
					line("Dispatch could not find an open approach at this site. Returning you to service.")
					engine.finish("missed")
				end
				return
			end
			if sc.var.site ~= nil then
				if d <= STAGE_M and mz ~= nil and math.abs(mz - sc.az) <= 12 then
					if sc.var.raid and d <= 48 and polls % 4 == 0 then
						if BankObjects.allow_location(call, FLEECA_LOCATION) or fleeca_access_site ~= nil then
							fleeca_access_site = sc.var.site
						end
					end
					call("STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", sc.ax, sc.ay, sc.az)
					local ok, loaded = call("ENTITY::HAS_COLLISION_LOADED_AROUND_POSITION", "v3->b", sc.ax, sc.ay, sc.az)
					local ready = ok and loaded == true
					if ready and sc.var.raid and d <= 48 then
						local site = sc.var.site
						sc.entrance = sc.entrance or pending_entrances[site]
						pending_entrances[site] = nil
						if sc.entrance == nil and polls >= (sc.next_entry_scan or 0) then
							sc.next_entry_scan = polls + 4
							local entry = site.entrance or site.centre
							sc.entrance = BankObjects.entrance(call, valid, ctx.position, entry, vise.mm3_64, nil,
								{ mx, my, mz }, if site.entrance then 4 else nil)
							if sc.entrance then
								log(string.format("scene %d: located %d Fleeca entrance door objects", sc.id, #sc.entrance.doors))
							end
						end
						if sc.entrance then
							if not sc.entrance_marked then
								local p = sc.entrance.point
								emit("police.map.set", { id = "entrance:" .. sc.id, kind = "point",
									x = p[1], y = p[2], z = p[3], name = "Fleeca entrance", owner = "callouts" })
								sc.entrance_marked = true
							end
							sc.entrance_open = BankObjects.open_entry(call, sc.entrance, site.entrance_inside or site.evidence[1])
							if sc.entrance_open and site.entrance_inside ~= nil and site.entrance ~= nil
								and (sc.next_clearance == nil or polls >= sc.next_clearance) then
								sc.next_clearance = polls + 4
								sc.entry_blocked = BankObjects.entry_clear(call, site.entrance, site.entrance_inside) == false
							end
							if not sc.entrance_open or sc.entry_blocked then
								local p = sc.entrance.point
								if sc.entrance_prompt == nil then
									sc.entrance_prompt = prompts.make(p[1], p[2], p[3], "Breach Fleeca entrance")
								end
								local near_door = dist(mx, my, p[1], p[2]) <= 12
								local pressed = sc.entrance_requested == true
								sc.entrance_requested = nil
								if pressed or (near_door and BankObjects.player_damaged_entry(call, valid, sc.entrance, me)) then
									sc.entrance_open = BankObjects.break_entry(call, valid, sc.entrance, false, true)
									if sc.entrance_open and site.entrance_inside ~= nil and site.entrance ~= nil then
										sc.entry_blocked = BankObjects.entry_clear(call, site.entrance, site.entrance_inside) == false
									end
									if sc.entrance_open and not sc.entry_blocked then
										log(string.format("scene %d: entrance breach cleared door collision", sc.id))
									else
										ctx.notify("Entry blocked", "The door panels did not give way.", "call")
									end
								end
							end
						end
						ready = (sc.entrance_open and not sc.entry_blocked) or BankObjects.player_inside(call, me, site.evidence[1], mx, my, mz, false, site.entrance_inside)
					elseif ready and sc.var.raid then
						sc.waiting_for_site = nil
						return
					end
					if ready then
						prompts.remove(sc.entrance_prompt)
						sc.entrance_prompt = nil
						cast_start()
					elseif d <= 35 or not sc.var.raid then
						sc.waiting_for_site = sc.waiting_for_site or polls
						if polls - sc.waiting_for_site >= SPAWN_POLLS * 2 then
							if sc.var.raid then
								log(string.format("scene %d: Fleeca entry blocked, collision %s, door objects %d", sc.id,
									tostring(loaded), if sc.entrance then #sc.entrance.doors else 0))
								ctx.notify("Fleeca entry unavailable", "Dispatch stood down the response. The entrance could not be opened.", "call")
							else
								line("Dispatch could not load this scene. Returning you to service.")
							end
							engine.finish("missed")
						end
					else
						sc.waiting_for_site = nil
					end
				else
					sc.waiting_for_site = nil
				end
				return
			end
			if not valid(sc.anchor) or dead(sc.anchor) then
				-- The anchor walked off and was cleared: someone else there.
				local near = people_near_anchor(30)
				local got = nil
				for _, p in near do
					if engine.street_contact(p.ped) then
						got = p.ped
						break
					end
				end
				if got == nil then
					log(string.format("scene %d: nobody is left at the place", sc.id))
					engine.finish("missed")
					return
				end
				sc.anchor = got
				call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", got, KEEP_S)
				log(string.format("scene %d: the anchor is gone; someone else there takes it", sc.id))
			end
			local ax, ay, az = ctx.position(sc.anchor)
			if ax ~= nil then
				if ay ~= nil and not Locations.ambient_site(ax, ay) then
					log(string.format("scene %d: ambient contact moved into the story exclusion area", sc.id))
					line("Dispatch moved the call out of the area. Returning you to service.")
					engine.finish("missed")
					return
				end
				sc.ax, sc.ay, sc.az = ax, ay, az
			end
			if polls % KEEP_POLLS == 0 then
				call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", sc.anchor, KEEP_S)
			end
			if dist(mx, my, sc.ax, sc.ay) <= STAGE_M then
				cast_start()
			end
			return
		end
		if sc.entrance ~= nil and d <= 60 and polls % 2 == 0 then
			sc.entrance_open = BankObjects.open_entry(call, sc.entrance, sc.var.site.entrance_inside or sc.var.site.evidence[1])
		end
		if sc.stage == "staging" then
			staging_tick()
			return
		end
		-- Live or resolved: everyone acts; arrival; deaths; the escalation.
		if sc.bank_robbery_live and sc.stage == "live" then
			if not sc.bank_breach_scheduled then
				sc.bank_breach_scheduled = true
				sc.safe_at = incident_now() + 8000
				if math.random() < 0.35 then sc.vault_at = incident_now() + 18000 end
				log(string.format("scene %d: Fleeca robbery underway before response", sc.id))
			end
			if d <= 48 and polls % 8 == 0 then sweep_bank_guards(me) end
		end
		if polls % KEEP_POLLS == 0 then
			for _, a in sc.list do
				if valid(a.ped) and not a.gone then
					call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", a.ped, KEEP_S)
				end
			end
		end
		for _, a in sc.list do
			if not a.gone then
				local px, py = nil, nil
				if valid(a.ped) and not a.resisting then
					px, py = ctx.position(a.ped)
				end
				-- Far from the scene and not running: the game let them go and their handle
				-- now names something else (a "death" 6 km away, 09:38).
				local elsewhere = px ~= nil and py ~= nil and dist(px, py, sc.ax, sc.ay) > ELSEWHERE_M
				if not valid(a.ped) or elsewhere then
					a.gone = true
					log(string.format("scene %d: the %s is gone%s", sc.id, a.label,
						if elsewhere then string.format(" (their handle is %.0f m away now: someone else)", dist(px :: number, py :: number, sc.ax, sc.ay)) else ""))
					if a.role == "suspect" and sc.outcome == nil then
						if sc.var.feature == "fugitive" and a.last_x ~= nil then save_fugitive(a) end
						resolve("escaped", "The suspect is gone.")
					end
				elseif dead(a.ped) then
					if not a.dead then
						a.dead = true
						log(string.format("scene %d: the %s died (%s)", sc.id, a.label, death_why(a.ped)))
						if a.role == "suspect" then
							resolve("dead", "The suspect is down.")
						elseif a.raid == nil or a.raid == "civilian" or a.raid == "hostage" then
							sc.note = "The " .. string.lower(a.label) .. " died."
							sc.wrong_arrest = true -- a death at the scene: poor
						end
					end
				elseif a.act ~= nil and not a.stopped and not a.cuffed and not a.resisting then
					local spec = ACTS[a.act]
					if spec ~= nil and spec.keep ~= nil and polls - a.act_poll >= (spec.every or 10)
						and (polls - a.act_poll) % (spec.every or 10) == 0 then
						spec.keep(a)
					end
				end
			end
		end
		if sc == nil then
			return
		end
		if sc.rows_dirty then
			sc.rows_dirty = false
			all_rows()
		end
		if not sc.arrived then
			local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, true, false)
			local _, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", me)
			local arrival = sc.approach
			local near_approach = arrival ~= nil and dist(mx, my, arrival[1], arrival[2]) <= ARRIVE_M
			if (d <= ARRIVE_M or near_approach) and mz ~= nil and math.abs(mz - sc.az) <= 10
				and (riding ~= true or (type(v) == "number" and v < ARRIVE_V)) then
				arrive(me)
			end
		end
		if sc == nil then return end
		turns.poll(d)
		if sc == nil then return end
		if mz ~= nil then crash_tick(me, mx, my, mz) end
		if sc.var.feature ~= nil and mz ~= nil then special_tick(me, mx, my, mz, d) end
		if sc.var.raid and sc.var.site and sc.arrived and not sc.raid_began and mz ~= nil then
			local inside = BankObjects.player_inside(call, me, sc.var.site.evidence[1], mx, my, mz, sc.entrance_open, sc.var.site.entrance_inside)
			if inside then
				sc.entry_lost_at = nil
				if sc.response_at == nil then
					sc.response_at = incident_now() + (if sc.negotiated and not sc.release_requested then 12000 else 2500)
					ctx.notify("Inside Fleeca", "Robbers are reacting to your entry. Keep the hostages clear of the fight.", "call")
				end
				if incident_now() >= sc.response_at then begin_raid() end
			elseif d <= 30 then
				if d <= 20 and not sc.entrance_open then
					sc.entry_lost_at = sc.entry_lost_at or polls
					if polls - sc.entry_lost_at >= SPAWN_POLLS * 2 then
						ctx.notify("Fleeca entry unavailable", "The door closed and could not be reopened. Dispatch stood down the response.", "call")
						engine.finish("missed")
						return
					end
				else
					sc.entry_lost_at = nil
				end
				if line_free and not list_open then
					line(if sc.release_requested then "Meet the hostages outside, then enter through the marked doors."
						elseif sc.negotiated then "Ask the negotiator for a hostage release."
						else "Talk to the negotiator outside or enter through the marked doors.", true)
				end
			else
				sc.entry_lost_at = nil
			end
		elseif sc.response_at ~= nil and not sc.raid_began and d <= STAGE_M
			and mz ~= nil and math.abs(mz - sc.az) <= 10 and incident_now() >= sc.response_at then
			begin_raid()
		end
		for i, kind in { "safe", "vault" } do
			local key = kind .. "_at"
			local started = sc[key]
			if started ~= nil and incident_now() >= started then
				local point = sc.var.site.evidence[i]
				local target_key = kind .. "_target"
				local target = sc[target_key]
				if target == nil and polls % 2 == 0 then
					target = BankObjects.breach(call, valid, ctx.position, point, kind)
					if target ~= nil then
						sc[target_key] = target
						local x, y, z = ctx.position(target.entity)
						if x ~= nil and y ~= nil and z ~= nil then
							call("FIRE::ADD_EXPLOSION", "v3,i32,f32,b,b,f32->",
								x, y, z, 58, 0.0, true, false, if i == 1 then 0.3 else 0.7)
						end
					end
				end
				if target ~= nil and valid(target.entity) and not target.fallback_requested
					and incident_now() >= started + 1800 and not BankObjects.is_open(call, target) then
					target.fallback_requested = true
					BankObjects.break_entry(call, valid, { doors = { target } })
				end
				if target ~= nil and valid(target.entity) and BankObjects.is_open(call, target) then
					sc[key] = nil
					if i == 1 then add_clue("safe_breach") end
					ctx.notify(if i == 1 then "Cash safe" else "Vault",
						"The robbers breached the door.", "call")
				elseif incident_now() >= started + 10000 then
					sc[key] = nil
					if i == 1 then
						add_clue("safe_breach", "Cash was found outside the safe")
					end
					log(string.format("scene %d: no open %s door verified near the evidence point", sc.id, kind))
				end
			end
		end
		if sc.var.crisis and polls % 4 == 0 then
			local threat = false
			for _, a in sc.list do
				if a.raid == "hostage" and a.escorting and not a.rescued and not a.dead and not a.gone then
					local px, py, pz = ctx.position(a.ped)
					local exit = sc.bank_briefing or { sc.ax, sc.ay, sc.az }
					if px ~= nil and py ~= nil and pz ~= nil and math.abs(pz - exit[3]) < 2
						and dist(px, py, exit[1], exit[2]) <= (if sc.bank_briefing then 3.5 else 5) then
						a.rescued = true
						leave(a, "evacuated")
					elseif polls % 12 == 0 and valid(sc.anchor) then
						call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", a.ped, sc.anchor, -1, 3.0, 2.0)
					end
				elseif (a.raid == "armed" or a.raid == "sniper") and not a.cuffed and not a.booked and not a.dead and not a.gone
					and (not a.raid_reacted and not a.stopped or a.resisting == "fight") then
					threat = true
				end
			end
			local safe = sc.raid_began == true and not threat
			if safe ~= sc.safe_to_escort then
				sc.safe_to_escort = safe
				sc.rows_dirty = true
				if safe then
					ctx.notify("Hostages", "It's safe now: walk the remaining hostages out (on each one's list).", "call")
				end
			end
		end
		if sc.var.raid and sc.raid_began then
			if polls % 4 == 0 then
				local activated = 0
				for _, a in sc.list do
					if activated >= 4 then
						break
					end
					if a.raid and a.raid ~= "hostage" and not a.raid_reacted and not a.dead and not a.gone and not a.cuffed and not a.stopped then
						a.raid_reacted = true
						activated += 1
						if a.raid == "armed" then
							if a.act == "bank_lookout" then act(a, "none") end
							a.resisting = "fight"
							emit("police.resist_now", { person = to_hex(a.ped), how = "armed", set = "gun" })
						elseif a.raid == "sniper" then
							if Rooftop.equip(call, a.ped) then
								local x, y, z = ctx.position(a.ped)
								if x ~= nil and y ~= nil and z ~= nil then
									a.resisting = "fight"
									emit("police.resist", { person = to_hex(a.ped), how = "fight" })
									call("TASK::TASK_COMBAT_PED_AT_COORDS", "h,h,f32,f32,f32->", a.ped, me, x, y, z)
									ctx.notify("Rooftop sniper", "Dispatch marked the armed suspect above the bank.", "call")
								end
							else
								a.raid, a.label = "surrender", "Rooftop suspect"
								act(a, "raid_surrender")
								emit("police.call_person", { id = sc.id, person = to_hex(a.ped), role = "suspect",
									desc = a.label, on = true })
							end
						elseif a.raid == "flee" then
							act(a, "run")
							if a.ped == sc.dye_robber then
								local cash = sc.var.site.evidence[1]
								sc.runner_pack = dye_pack(cash[1], cash[2], cash[3])
							end
						elseif a.raid == "surrender" then
							act(a, "raid_surrender")
						else
							act(a, "cower", "player")
						end
					end
				end
				local custody, _, _, outstanding, targets = raid_counts()
				emit("police.raid_status", { id = sc.id, targets = targets })
				if line_free and not list_open then
					if sc.var.crisis then
						local safe, _, remaining = hostage_counts()
						line(string.format("Hostages: %d safe, %d still on scene. Suspects outstanding: %d.", safe, remaining, outstanding), true)
					else
						line(string.format("Raid: %d in custody, %d outstanding.", custody, outstanding), true)
					end
				end
			end
		end
		check_runner_pack()
		if sc.arrived and not sc.var.raid then
			near_tick(mx, my)
			if sc == nil then
				return
			end
		end
		-- Things on the ground.
		for _, item in sc.items do
			if item.id == nil and not item.found and sc.arrived and sc.outcome == nil
				and item.item.needs ~= nil and sc.clue_keys[item.item.needs] then
				item.id = prompts.make(item.x, item.y, item.z, item.item.prompt)
				if item.id ~= nil then
					item.marked = true
					emit("police.map.set", { id = item.blip, kind = "point", x = item.x, y = item.y, z = item.z,
						name = item.item.title or "Evidence lead", owner = "callouts" })
					ctx.notify("New lead", fill(item.item.lead or item.item.prompt), "answer")
					sc.quiet_until = polls + QUIET_POLLS
				end
			end
			if not item.found and item.id ~= nil and prompts.pressed(item.id) then
				item.found = true
				prompts.remove(item.id)
				item.id = nil
				if item.marked then
					emit("police.map.clear", { id = item.blip })
					item.marked = false
				end
				ctx.notify(item.item.title or "Found", fill(item.item.text) .. " [Clue]")
				sc.quiet_until = polls + QUIET_POLLS
				add_clue(item.item.clue, item.item.clue_text or item.item.text)
				if item.item.marked_bills and storage.get("bank_player_dye_pack") == nil and math.random() < 0.5 then
					storage.set("bank_player_dye_pack", dye_pack(item.x, item.y, item.z))
				end
				local suspect = sc.actors.suspect
				if sc.outcome == nil and item.item.suspect_runs and suspect ~= nil and not suspect.gone
					and not suspect.stopped and not suspect.cuffed and not suspect.resisting
					and valid(suspect.ped) and not dead(suspect.ped) then
					act(suspect, "run")
					sc.suspect_away = true
					line("The suspect is running.")
				end
				log(string.format("scene %d: you looked at %s", sc.id, item.item.prompt))
			end
		end
		if sc.rows_dirty then
			sc.rows_dirty = false
			all_rows()
		end
		-- The let-go suspect coming back.
		if sc.back_at ~= nil and polls >= sc.back_at then
			sc.back_at = nil
			local s, v = sc.actors.suspect, sc.actors.victim
			if s ~= nil and v ~= nil and valid(s.ped) and valid(v.ped) and not v.gone and not s.cuffed and not dead(v.ped) then
				log(string.format("scene %d: the suspect comes back for the victim", sc.id))
				s.gone = false
				s.stopped = false
				s.resisting = nil
				s.rows_sig = nil
				sc.outcome = nil
				sc.stage = "live"
				sc.came_back = true
				join(s)
				act(s, "come_back", "victim")
				act(v, "plead", "suspect")
				speak(v, "scared")
				ctx.notify(v.label, "\"" .. fill(one(sc.var.lines.victim and sc.var.lines.victim.back) or "{Suspect_he} came back! Help!") .. "\"")
				line("The suspect came back for the " .. string.lower(v.label) .. ".")
				emit("police.radio", { say = "chase" })
				all_rows()
			end
		end
		-- Resolved: Code 4 when you leave, or after a while.
		if sc.stage == "resolved" then
			if d >= LEAVE_M then
				sc.away = (sc.away or 0) + 1
			else
				sc.away = 0
			end
			if sc.away >= LEAVE_POLLS then
				engine.code4("you left the scene")
				return
			end
			if polls - sc.resolved_poll >= RESOLVED_POLLS and not list_open then
				engine.code4("it was over")
				return
			end
		end
		-- The line: who to go to.
		if sc.arrived and line_free and not list_open and polls >= sc.quiet_until then
			local a = next_person()
			if a ~= nil then
				local x, y = ctx.position(a.ped)
				if x ~= nil then
					local da = dist(x, y, mx, my)
					if da <= NEAR_LINE_M and da > CLOSE_M then
						line(a.label .. ": " .. ctx.where(me, x, y, mx, my), true)
					elseif da <= CLOSE_M and not a.pointed then
						a.pointed = true
						line("Talk to the " .. string.lower(a.label) .. ": Interact.")
					end
				end
			end
		end
	end

	-- A pick on someone's scene rows (police.scene_pick).
	-- What the active-call panel shows (dispatch.luau sends it as police.call_brief):
	-- where the call is at, what to do now, who to talk to next, the clues found.
	function engine.brief(): any
		if sc == nil or sc.offered then
			return nil
		end
		local step, todo, who = "route", "Get to the scene: follow the waypoint.", nil
		local loose = false -- someone still running or fighting (a turn's partner, after the arrest)
		for _, a in sc.list do
			if a.resisting ~= nil and not a.gone and not a.dead and not a.cuffed then
				loose = true
			end
		end
		if sc.stage == "resolved" and not loose then
			step, todo = "done", "Done here. Clear the call: Code 4 on the Dispatch panel."
		elseif sc.arrived then
			step = "scene"
			local talk
			todo, talk = objective()
			local a = if talk then next_person() else nil
			if a ~= nil and not a.unseen then
				who = if a.name ~= nil then a.label .. ", " .. a.name else a.label
			end
		end
		local clues = {}
		for i = math.max(1, #sc.clues - 1), #sc.clues do
			table.insert(clues, sc.clues[i])
		end
		return { id = sc.id, step = step, todo = todo, who = who, clues = clues, found = #sc.clues,
			away = sc.suspect_away == true }
	end

	function engine.pick(ped: string, key: string)
		local a = actor_of(ped)
		if a == nil or sc == nil or not Util.can_speak(call, ped) then
			return
		end
		if sc.var.crisis and a.role == "caller" and sc.arrived and not sc.raid_began then
			if key == "s_negotiate" and not sc.negotiated then
				sc.negotiated = true
				if sc.response_at ~= nil then sc.response_at = incident_now() + 30000 end
				ctx.notify("Negotiations", "The group has agreed to discuss releasing some hostages.", "call")
				all_rows()
				return
			elseif key == "s_release_hostages" and sc.negotiated and not sc.release_requested then
				sc.release_requested = true
				if sc.response_at ~= nil then sc.response_at = incident_now() + 20000 end
				local n = 0
				for _, hostage in sc.list do
					if hostage.raid == "hostage" and not hostage.escorting and not hostage.dead and not hostage.gone and not hostage.cuffed then
						escort_hostage(hostage)
						n += 1
						if n >= sc.var.crisis.releases then
							break
						end
					end
				end
				ctx.notify("Negotiations", string.format("%d hostages have been let go and are walking out.", n), "call")
				all_rows()
				return
			end
		end
		if key == "s_escort" and sc.var.crisis and a.raid == "hostage" and sc.safe_to_escort
			and not a.escorting and not a.rescued and not a.dead and not a.gone and not a.cuffed then
			escort_hostage(a)
			return
		end
		if key == "s_raid_start" and sc.var.raid and a.role == "caller" and sc.arrived and not sc.raid_began then
			begin_raid()
			return
		end
		local L = (sc.var.lines or {})[a.role] or {}
		local first = not a.asked[key]
		a.asked[key] = true
		sc.done_rows[key] = true
		log(string.format("scene %d: %s on the %s", sc.id, key, a.label))
		-- Talking to someone who was shouting calms them (and the other one).
		if a.act == "argue" or a.act == "plead" or a.act == "watch" or a.act == "come" then
			act(a, "face", "player")
			local t = if a.target ~= nil then sc.actors[a.target] else nil
			if t ~= nil and (t.act == "argue" or t.act == "plead") then
				act(t, "face", "player")
			end
		end
		local function said(k: string, text: any): string
			local s = a.said[k]
			if s == nil then
				s = one(text) or "..."
				a.said[k] = s
			end
			return s
		end
		-- Their recorded conversation line for a moment (words and file), if their voice has it.
		local function own_line(moment: string): (string?, string?)
			local ok, text, file = pcall(Convo.moment_line, a.ped, a.who ~= nil and a.who.male == true, moment)
			if ok and type(text) == "string" then
				return text, file
			end
			return nil, nil
		end
		if key == "s_what" then
			a.told = true -- (asked: nothing left to say by themselves)
			answer(a, said("what", L.what), L.what_mood, a.role .. "_what")
		elseif key == "s_who" then
			answer(a, said("who", L.who), nil, a.role .. "_who")
		elseif key == "s_way" then
			local s = sc.actors.suspect
			local text = "I didn't see where they went."
			if s ~= nil and valid(s.ped) then
				local x, y = ctx.position(s.ped)
				if x ~= nil then
					local dd = dist(x, y, sc.ax, sc.ay)
					text = if dd < 15 then "{Suspect_he}'s right there!" else string.format("That way, %s. Maybe %d metres.", compass(x - sc.ax, y - sc.ay), math.floor(dd / 10 + 0.5) * 10)
					if s.unseen then
						show_search()
					else
						emit("police.call_person", { id = sc.id, person = to_hex(s.ped), role = "suspect", desc = s.desc, on = true, seen = true })
					end
				end
			end
			answer(a, text, nil, "way")
		elseif key == "s_hurt" then
			-- The call's own words when it has them; else their recorded line (hurt_yes /
			-- hurt_no), the box showing the words as recorded.
			if not a.hurt then
				local text, file = own_line("hurt_no")
				answer(a, text or "No. I'm okay. Just shaken up.", nil, nil, file)
			elseif L.hurt == nil or a.late_hurt then
				local text, file = own_line("hurt_yes")
				answer(a, text or "I'm hurt. It really hurts.", "hurt", a.role .. "_hurt", file)
			else
				answer(a, said("hurt", L.hurt), "hurt", a.role .. "_hurt")
			end
		elseif key == "s_reassure" then
			local text, file = own_line("reassured")
			answer(a, text or "Okay. Okay. I'm alright.", "thanks", nil, file)
			if a.act == "cower" or a.act == "plead" then
				act(a, "face", "player") -- they stop cowering
			end
		elseif key == "s_ems" then
			a.ems = true
			local sent = emit("police.backup_ask", { kind = "ambulance", person = to_hex(a.ped) })
			if sent == 0 then a.ems = false end
			if sent > 0 then
				answer(a, "Thank you. Please hurry.", "thanks")
			else
				line("Ask for the ambulance on the radio: {D-pad down (hold)|F5}.")
			end
			log(string.format("scene %d: an ambulance for the %s (%s)", sc.id, a.label, if sent > 0 then "asked" else "radio menu"))
		elseif key == "s_name" then
			sc.name_for = a.ped
			emit("police.id_ask", { person = to_hex(a.ped) })
		elseif key == "s_thank" then
			answer(a, said("thank", L.bye or { "Thanks, officer.", "Okay. Thank you.", "Sure. I'll be around." }), "thanks")
			if sc.outcome ~= nil or a.raid == "civilian" then
				leave(a, "thanked")
			else
				-- Waits out of the way: a few metres back, facing the scene.
				a.waiting = true
				act(a, "face", "suspect")
			end
		elseif key == "s_story" then
			answer(a, said("story", L.story or "I didn't do anything."), L.story_mood or "no", "suspect_story")
		elseif key == "s_backup" then
			sc.backup_asked = true
			local sent = emit("police.backup_ask", { kind = "patrol", code3 = true })
			if sent == 0 then
				line("Ask for backup on the radio: {D-pad down (hold)|F5}.")
			end
			log(string.format("scene %d: backup (%s)", sc.id, if sent > 0 then "asked" else "radio menu"))
		elseif key == "s_detain" then
			emit("police.pick", { button = "order", person = to_hex(a.ped) })
		elseif key == "s_confront" then
			sc.confronted = true
			local odds = sc.var.odds or {}
			local roll = math.random()
			if roll < (odds.confess or 0.6) then
				answer(a, said("confess", L.confess or "Alright, alright. It was me."), "no", "confessed")
				sc.confessed = true
			elseif roll < (odds.confess or 0.6) + (1 - (odds.confess or 0.6)) * (odds.confront_run or 0.5) then
				answer(a, said("deny", L.deny or "I'm out of here!"), "insult")
				log(string.format("scene %d: confronted, the suspect runs", sc.id))
				act(a, "run")
				sc.suspect_away = true
			else
				answer(a, said("deny", L.deny or "I don't know what you're talking about."), "no")
			end
		elseif key == "s_warn" then
			sc.warned = true
			if a.stopped then
				emit("police.pick", { button = "let_go", person = to_hex(a.ped) })
			else
				answer(a, said("warned", L.warned or "Fine. I'm going."), "no")
				resolve("warned", "You warned them and let them go.")
				leave(a, "warned")
				if (sc.var.back or 0) > math.random() and sc.var.guilty ~= false then
					sc.back_at = polls + math.random(BACK_POLLS[1], BACK_POLLS[2])
				end
			end
		elseif key == "s_code4" then
			engine.code4("you cleared it")
			return
		else
			-- A call's own row (lines.<role>.extra).
			for _, extra in (L.extra or {}) do
				if extra.key == key then
					if extra.title ~= nil then
						-- A result (a breath test), not words of theirs.
						local words = fill(said(key, extra.text))
						if extra.clue ~= nil and not sc.clue_keys[extra.clue] and (sc.var.clues or {})[extra.clue] ~= nil then
							words ..= " [Clue]"
						end
						ctx.notify(extra.title, words)
						log(string.format("scene %d: %s: %s", sc.id, extra.title, words))
						sc.quiet_until = polls + QUIET_POLLS
						if extra.clue ~= nil then
							add_clue(extra.clue)
						end
					else
						answer(a, said(key, extra.text), extra.mood, extra.clue)
					end
					if extra.resolves ~= nil and sc.outcome == nil then
						resolve(extra.resolves, extra.resolve_words)
					end
					if extra.does == "noise_reduce" then

						sc.noise_stopped = polls
					elseif extra.does == "ems" then
						a.ems = true
						local sent = emit("police.backup_ask", { kind = "ambulance", person = to_hex(a.ped) })
						if sent == 0 then
							line("Ask for the ambulance on the radio: {D-pad down (hold)|F5}.")
						end
						log(string.format("scene %d: an ambulance for the %s (%s)", sc.id, a.label, if sent > 0 then "asked" else "radio menu"))
					elseif extra.does == "fwc" then
						if sc.fwc_at == nil then
							local wait = if sc.gator ~= nil and sc.gator.tarped then FWC_S // 2 else FWC_S
							sc.fwc_at = incident_now() + wait * 1000
							emit("police.radio", { tone = "reader_hit" })
							ctx.notify("FWC on the way", string.format("A wildlife trapper is %d seconds out. Keep people back from the %s.", wait,
								(sc.var.creature or GATOR).name), "call")
							log(string.format("scene %d: FWC called (%d s)", sc.id, wait))
						end
					elseif extra.does == "tow" and valid(sc.car) then
						emit("police.backup_ask", { kind = "tow", person = to_hex(sc.car) })
						a.asked[key] = nil
					elseif extra.does == "follow" then
						act(a, "follow", extra.to or "caller")
					elseif extra.does == "wake" then
						act(a, "stand")
						a.hurt = false
					elseif extra.does == "bolo" then
						-- A lookout for the car: the dispatcher reads it out to all units.
						local clips = if sc.car_clip ~= nil then { "bolo", sc.car_clip, sc.var.bolo_end or "bolo_end" }
							else { sc.var.bolo_plain or "bolo_plain" }
						emit("police.radio", { lines = clips })
						line(fill(sc.var.bolo_line or "Dispatch: all units, look out for {car_a}, front end damaged, last seen heading {way}."))
						sc.note = fill("A lookout went out for {car_a}.")
						emit("police.bolo", { id = sc.id, from = "call", text = fill(sc.var.bolo_text or "{Car_a}, last seen heading {way}."),
							car = sc.vars.car, plate = if sc.var.bolo_line ~= nil then sc.vars.plate else sc.vars.plate3,
							partial = sc.var.bolo_line == nil, way = sc.vars.way })
						log(string.format("scene %d: a lookout for %s (radio %s)", sc.id, sc.vars.car_a or "?", table.concat(clips, " ")))
					end
				end
			end
		end
		if sc ~= nil and sc.var.no_suspect and sc.outcome == nil and table.find(sc.var.resolve_rows or {}, key) ~= nil then
			resolve("cleared", if key == "s_ems" then "The ambulance is on its way."
				elseif key == "s_bolo" then "Lookout is out. See to everyone, then clear the call (Code 4)."
				else "They're looked after.")
		end
		if sc == nil then
			return
		end
		if first and not a.unseen then
			emit("police.call_person", { id = sc.id, person = to_hex(a.ped), role = a.marker or a.role, desc = if a.raid then a.label else a.desc, name = a.name, on = true })
		end
		send_rows(a)
	end

	-- What the other scripts did to someone in the scene.
	function engine.service_result(p: any)
		if sc ~= nil and sc.arrived then turns.service(p) end
		if sc == nil or not sc.arrived or sc.outcome ~= nil or type(p) ~= "table" or p.kind ~= sc.var.service then
			return
		end
		if p.kind == "tow" and sc.car ~= nil and p.target == to_hex(sc.car) then
			if p.success == true then
				if crash_kit.active() then
					crash_kit.clear("the tow took the car")
					emit("police.scene_traffic", { on = false })
				end
				resolve("cleared", "Recovery confirmed. Give Code 4 when ready.")
			end
		elseif p.kind == "ems" then
			for _, a in sc.list do
				if a.role == sc.var.anchor and p.target == to_hex(a.ped) then
					if p.success == true then
						a.hurt, a.ems = false, true
						resolve("cleared", "EMS confirmed the handoff. Give Code 4 when ready.")
					else
						a.ems = false
						send_rows(a)
					end
					break
				end
			end
		end
	end

	function engine.event(event: string, ped: string?, p: any)
		if sc == nil or ped == nil then
			return
		end
		for _, racer in sc.racers or {} do
			if to_hex(racer.driver) ~= ped then continue end
			if event == "police.arrested" or event == "police.booked" or event == "police.ticket" then
				finish_racer(racer, "accounted")
			elseif event == "police.escaped" then
				finish_racer(racer, "lost")
			end
		end
		local a = actor_of(ped)
		if a == nil then
			return
		end
		if event == "police.k9_found" then
			-- The K9 search found them (k9.luau): known now; with the dog on them, most give up.
			seen_now(a)
			local t = sc.turn
			if t ~= nil and t.kind == "hiding" and t.state == "primed" and a.role == "hider" then
				t.state = "done"
				join(a)
				sc.turn_note = "The K9 found the second suspect hiding nearby."
			end
			if a.role == "suspect" or a.role == "hider" then
				join(a)
				if math.random() < 0.7 then
					act(a, "give_up")
				else
					act(a, "run")
				end
			end
			log(string.format("scene %d: the K9 found the %s", sc.id, a.label or a.role))
			return
		end
		turns.event(event, a)
		local suspect = a.role == "suspect"
		if a.unseen and (event == "police.order" or event == "police.resist" or event == "police.hold" or event == "police.arrested") then
			seen_now(a) -- dealt with before they were "found"
		end
		if event == "police.order" then
			a.stopped = true
			a.resisting = nil
			if suspect then
				sc.suspect_away = false
				log(string.format("scene %d: the suspect is detained", sc.id))
			end
		elseif event == "police.hold" then
			a.cuffed = true
		elseif event == "police.unhold" then
			a.cuffed = false
		elseif event == "police.released" then
			a.stopped = false
		elseif event == "police.resist" then
			a.resisting = if type(p) == "table" and p.how == "flee" then "flee" else "fight"
			a.stopped = false
			if suspect then
				sc.suspect_away = a.resisting == "flee"
				sc.escalated = true
				local v = sc.actors.victim or sc.actors.caller
				if v ~= nil and not v.gone and valid(v.ped) then
					speak(v, "scared")
				end
			end
		elseif event == "police.escaped" then
			a.resisting = nil
			if a.raid ~= nil then
				a.escaped = true
				remember_robber(a)
				leave(a, "escaped")
			elseif suspect then
				if sc.var.feature == "fugitive" then save_fugitive(a) end
				resolve("escaped", "The suspect got away.")
				sc.note = "Description and direction passed to all units."
			elseif a.role == "hider" then
				a.gone = true
				sc.turn_note = "The second suspect got away. Description passed to all units."
				log(string.format("scene %d: the second suspect got away", sc.id))
			end
		elseif event == "police.frisk" then
			if suspect and sc.var.find ~= nil then
				add_clue("frisk", sc.var.find_clue or ("Found on {suspect_him}: " .. sc.var.find))
			end
		elseif event == "police.id" then
			if type(p) == "table" and type(p.name) == "string" then
				a.name = p.name
			elseif a.name == nil then
				emit("police.id_ask", { person = to_hex(ped) }) -- the name, for the summary
			end
			if sc.name_for == ped and type(p) == "table" and type(p.text) == "string" then
				sc.name_for = nil
				a.asked.s_name = true
				local text = if suspect then p.text else (a.name or p.text)
				ctx.notify(title_of(a), (if suspect then "" else "Gives their name: ") .. text)
				sc.quiet_until = polls + QUIET_POLLS
				speak(a, "yes")
			end
			if suspect and sc.warrant ~= nil then
				add_clue("warrant", "A warrant for " .. sc.warrant .. " on {suspect_his} ID")
				local odds = sc.var.odds or {}
				if not sc.id_rolled and type(p) == "table" and type(p.text) == "string" then
					sc.id_rolled = true
					if math.random() < (odds.id_run or 0) and not a.cuffed then
						log(string.format("scene %d: the warrant came up; the suspect runs", sc.id))
						line(fill("{Suspect_he} ran when the warrant came up!"))
						act(a, "run")
						sc.suspect_away = true
					end
				end
			end
			emit("police.call_person", { id = sc.id, person = to_hex(ped), role = a.marker or a.role, desc = if a.raid then a.label else a.desc, name = a.name, on = true })
		elseif event == "police.ticket" then
			if suspect then
				sc.ticketed = true
				resolve("cited", "Ticket written.")
			elseif sc.var.guilty ~= false or a.role ~= "suspect" then
				sc.note = "You wrote the " .. string.lower(a.label) .. " a ticket."
			end
		elseif event == "police.arrested" then
			a.cuffed = true
			if suspect then
				resolve("arrested", "Suspect in custody.")
			elseif a.raid ~= nil and a.raid ~= "civilian" and a.raid ~= "hostage" then
				a.resisting = nil
			else
				sc.wrong_arrest = true
				sc.note = "You arrested the " .. string.lower(a.label) .. "."
			end
		elseif event == "police.let_go" then
			a.stopped = false
			if suspect and sc.outcome == nil then
				if sc.ticketed then
					resolve("cited", "Ticket written.")
				elseif sc.warned then
					resolve("warned", "You warned them and let them go.")
				else
					resolve("let_go", "You let them go.")
				end
				leave(a, "let go")
				if sc.outcome ~= "cited" and (sc.var.back or 0) > math.random() and sc.var.guilty ~= false and not sc.came_back then
					sc.back_at = polls + math.random(BACK_POLLS[1], BACK_POLLS[2])
				end
			elseif suspect then
				leave(a, "let go")
			end
		elseif event == "police.booked" then
			if a.raid ~= nil then
				a.booked = true
			else
				sc.note = (sc.note or "") .. " Booked."
			end
		end
		if sc ~= nil then
			send_rows(a)
		end
	end

	-- A missed or dropped call: everyone goes, nothing is counted here.
	function engine.finish(how: string)
		if sc == nil then
			return
		end
		log(string.format("scene %d ends: %s", sc.id, how))
		clean(how)
	end

	-- What a reload left: the cast let go, the prompts down.
	function engine.clean_saved()
		prompts.clean()
		local left: { [string]: boolean } = {}
		Util.load_handles(storage, "scene_people", left)
		local n = 0
		for ped in left do
			if valid(ped) then
				n += 1
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
				call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
				call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 0)
				emit("police.released", { person = to_hex(ped) })
			end
		end
		storage.remove("scene_people")
		if n > 0 then
			log(string.format("scene: %d people a reload left in a scene are let go", n))
		end
	end

	-- For the log: what's going on.
	function engine.describe(): string
		if sc == nil then
			return "no scene"
		end
		return string.format("scene %d %s/%s %s", sc.id, sc.kind_key, sc.var_key, sc.stage)
	end

	function engine.suspect(): string?
		if sc ~= nil and sc.actors.suspect ~= nil then
			return sc.actors.suspect.ped
		end
		return nil
	end

	function engine.is_cast(ped: string): boolean
		return actor_of(ped) ~= nil or (sc ~= nil and sc.anchor == ped)
	end

	return engine
end

return Scene
