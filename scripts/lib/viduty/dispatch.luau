-- viDuty: Dispatch calls and the shift report.
--
-- On duty, Dispatch sends a call every few minutes: a card titled with the
-- call (the whole text in the tip box), the dispatcher on the radio, and a
-- GPS waypoint on the place. The place is a person on foot 100-260 m from
-- you; when you come within about 110 m, the call's scene is set there
-- (lib/viduty/scene.luau, the calls in lib/viduty/calls.luau): a clerk
-- holding a shoplifter, a couple shouting, a fight, a robbery, someone
-- lying hurt, a witness waving you down. You talk to everyone through the
-- talk list, find the clues, decide (warn, ticket, arrest, let go, call
-- backup on the radio), and clear the call: Code 4, with the dispatcher's
-- answer and a short summary of how it went. A call you don't come to in
-- 10 minutes is missed; going off duty drops it.
--
-- Going off duty: the shift report (stops, tickets, arrests, bookings,
-- calls and how they went) opens the Off duty box and comes as a text with
-- the career totals. Shift and career counts are kept in storage. No money.
--
-- Works with the other scripts through vise.events only (handles as hex):
--   in:  police.duty {on, ped_type}          duty, and which entity type lists people
--        police.order {person}               a stop (counted; a scene's suspect detained)
--        police.stopped / police.hold / police.unhold {person}
--        police.ticket {person, offence}     police_talk gave a ticket
--        police.arrested {person}            police_arrest: the cuffs go on
--        police.booked {person}              police_arrest: booked at a station
--        police.let_go / police.released {person}
--        police.frisk / police.id {person, name?, text?}  police_duty: a frisk, an ID read
--        police.resist {person, how}         someone ran or fought (resist.luau)
--        police.escaped {person}             a runner got away
--        police.scene_pick {button, person}  police_talk: a scene row was picked
--        police.code4_ask                    clear the call now (the radio menu)
--        police.list {open}                  the talk list is up
--        police.shift_end                    police_duty, going off duty
--        afk.callout {kind?, variant?}       a call now (AFK test runs); {pick, person}: a talk-list
--                                             row; {clear = true}: Code 4 by radio (the AFK run's
--                                             way in: scene_pick, code4_ask, frisk, witnessed and
--                                             shift_end are heard only from the mod's own parts)
--   out: police.notify {title, body, kind, short}  police_duty's notice (a card with `short`, the text as a tip)
--        police.profile {person, kind, warrant?, find?, charge?}  a suspect's ID and frisk (scene.luau)
--        police.call {title, code}           the radio: the dispatcher gives the call
--        police.call_brief {id, step, todo, who, clues, found, away}  the active-call panel
--                                             (display.luau): route / scene / done, what to do now
--        police.radio {line, say}            the radio: on scene, Code 4, a call cancelled
--        police.rows {person, rows, by = "scene", fines}  a scene person's talk rows (police_talk)
--        police.stopped / police.released / police.drop {person}  the Interact prompt on and off (police_interact)
--        police.pick {button = "order"|"let_go", person}  detain, or warn and let go (police_duty)
--        police.resist_now {person, how}     a scene's suspect runs or fights (police_duty's resist)
--        police.id_ask {person}              a scene person's name (police_duty answers with police.id)
--        police.backup_ask {kind, person}    an ambulance for someone hurt (the backup part, if it listens)
--        police.shift_report {text}          the answer to police.shift_end
--        police.busy {by = "callouts", on}   on from a call's start to its end (the living world thins out)
--        police.chase_off {person}            a runner left with the call: police_duty's chase ends
--        police.ask_stopped                  on load: duty state and who is stopped
--   Call records, for the computer and the map (id: a number, new each call):
--        police.call_start {id, kind, title, text, code, x, y, z}
--        police.call_area {id, x, y, z, radius, on, title}
--        police.call_arrive {id}
--        police.call_person {id, person, role, desc, name?, on, seen?}  role: suspect, victim, witness, caller, bystander
--        police.call_clue {id, text}
--        police.call_outcome {id, person?, outcome, text}  arrested, cited, warned, let_go, escaped, dead, cleared
--        police.call_code4 {id, title, summary, rating}    rating: good, fair, poor
--        police.bolo {id, from = "call", text, car, plate, partial, way}   a lookout went out for a call's car (partial: plate is its first 3 only)
--        police.call_end {id, how}           code4, missed or dropped: one for every call_start
--        police.call_offer {id, title, on}   (local) a call offered (on) and answered or gone (off):
--                                            the radio menu's Accept / Decline rows
--   in:  police.call_answer {accept}         (local) the radio menu's Accept call (true) / Decline call

return function(vise: any)
local Backup = require("viduty/backup")
local Calls = require("viduty/calls")
local Display = require("viduty/display")
local Hud = require("viduty/hud")
local People = require("viduty/people")
local Scene = require("viduty/scene")
local Settings = require("viduty/settings")
local Util = require("viduty/util")
local Prof = require("viduty/prof")
local Pace = require("viduty/pace")

-- A {soonest, latest} pair of whole seconds from two settings, the right way
-- round whatever the player set (math.random wants the smaller first).
local function seconds_between(a: number, b: number): { number }
	a, b = math.floor(a), math.floor(b)
	return { math.min(a, b), math.max(a, b) }
end

local function setting(name: string, default: any): any
	local v = (Settings :: any)[name]
	return if v == nil then default else v
end


local LOOK_EVERY = 30 -- ticks between looks at a call (half a second)
local FIRST_CALL_S = seconds_between(Settings.first_call_min_s, Settings.first_call_max_s) -- the first call this long after going on duty
local NEXT_CALL_S = seconds_between(Settings.next_call_min_s, Settings.next_call_max_s) -- the next this long after a call ends
local RETRY_S = 20 -- nobody fits, or you're busy: look again this much later
local CALLS_ON = setting("calls_on", true) -- settings.luau: calls at all
local TAKE_SEEN = setting("calls_crimes_seen", true) -- settings.luau: a crime you step in on becomes a scene
local EMERGENCY_SHARE = setting("call_emergency_share", 0.2) -- of calls: robbery, shots fired, officer needs help
-- Where a call is: a person this far from you (the near-point list is one
-- pass over every tracked person whatever the radius; traced 2026-12-09,
-- safe to 300 m). Nobody that far: the nearer band.
local SEARCH_M = 260.0
local PLACE_MIN_M = setting("call_min_m", 100)
local PLACE_MAX_M = math.min(setting("call_max_m", 260), SEARCH_M)
local PLACE_NEAR_MIN_M = 45
local HEIGHT_M = 12 -- and not more than this above or below you
local MOVED_M = 25 -- the place moved this far from the waypoint: it moves
local GIVE_UP_S = 600 -- a call you don't come to in this long is missed
-- A call is offered first (its card and the dispatcher, no waypoint): accept it on the radio
-- menu or with ANSWER_KEY, decline it there or with ANSWER_KEY held. Unanswered, another
-- unit takes it. No penalty either way.
local OFFER_S = setting("call_offer_s", 30)
local DECLINED_S = seconds_between(setting("call_declined_min_s", 240), setting("call_declined_max_s", 420)) -- the next call after one you passed on
local ANSWER_KEY: string = setting("call_answer_key", "F11")
local ANSWER_HOLD_S = 0.6 -- the key held this long: decline
local NEAR_LINE_M = 70 -- on the way, within this: "Shoplifter: 40 m, ahead."
local COST_EVERY_MS = 60000 -- the part's cost goes to the log this often

local COUNTS = { "stops", "tickets", "arrests", "booked", "answered", "missed", "shifts", "good", "fair", "poor", "points", "reader" }
-- Rank points (the shift report on viDuty's own screens): what each thing earns.
local POINTS = { good = 40, fair = 25, poor = 10, unrated = 25, arrests = 30, booked = 20, tickets = 10, stops = 5, missed = -15,
	reader = 10 } -- reader: a plate reader hit's car pulled over (reader.luau)

-- The Dispatch contact: one of the game's message threads (RE:
-- docs\superpowers\specs\2026-12-09-dispatch-thread-re.md). Each text
-- delivers the thread's next message with our words on its label
-- (VISE::_SET_TEXT_LABEL, VISE::_ADD_TEXT_MESSAGE); once all are delivered
-- the same ones are worded again, the newest last. Empty: no phone texts.
-- The thread: 5BF7C0CA, PP's plane-delivery side job (docs\superpowers\specs-- 2026-12-09-dispatch-thread-re.md section 4.1): Jason-only, PP is in no other thread,
-- and these 8 plain lines each have a text label of their own (label = message). Never
-- the reply message B58A2FF3, its answers, or the picture / label-0 lines. The sender's
-- name label is read at run time (PERSCHAR::_GET_PERSCHAR_NAME, traced safe); a refused
-- thread (already started by the game, or a shared name) turns the texts off.
local PHONE_NAME = "Dispatch"
local PHONE_SENDER = 0x2C83E35C -- PP
local UNKNOWN_NAME = 0x0C7108C0 -- "Unknown", shared by many senders: never renamed
local PHONE_NAME_LABEL = nil :: number?
local PHONE_MESSAGES = {} :: { { message: number, label: number } }
if setting("phone_texts", true) ~= false then
	for _, m in { 0x0790F54D, 0x4241C5FD, 0x44A975C1, 0x45084A02, 0x5781F049, 0x78146B5A, 0xF04DCCEF, 0xF21711FD } do
		table.insert(PHONE_MESSAGES, { message = m, label = m })
	end
end

local function log(message: string)
	vise.log("police_dispatch: " .. message)
end

local natives = 0 -- native calls, for the cost line
local warned: { [string]: boolean } = {}
local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
	natives += 1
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
local people = People.new(call, log)

local function zero(): { [string]: number }
	local t = {}
	for _, k in COUNTS do
		t[k] = 0
	end
	return t
end

local function load_counts(key: string): { [string]: number }
	local stored = vise.storage.get(key)
	local t = zero()
	if type(stored) == "table" then
		for _, k in COUNTS do
			if type(stored[k]) == "number" then
				t[k] = stored[k]
			end
		end
	end
	return t
end

local on_duty = vise.storage.get("on") == true
local shift = load_counts("shift")
local career = load_counts("career")
vise.events.emit("police.rank", { points = career.points }) -- the HUD's rank line (display.luau)
local ped_type: number? = nil
local ticks = 0
-- Real time in seconds (VISE's uptime), for every timer below: this part's ticks come
-- 20 to 30 times a second in the game, not 60, so timers counted in ticks ran 2 to 3
-- times too long (live 2026-12-11).
local clock_s = 0.0
local function secs(): number
	local ok, st = pcall(vise.stats)
	if ok and type(st) == "table" and type(st.uptime_ms) == "number" then
		clock_s = st.uptime_ms / 1000
	else
		clock_s += 1 / 30
	end
	return clock_s
end
local next_call_at: number? = nil -- the time (secs) of the next call
local busy: { [string]: boolean } = {} -- stopped or held by the other scripts
local list_open = false
local chasing = false -- a pursuit on (traffic's police.pursuit): no new calls
local key_since: number? = nil -- the time (secs) ANSWER_KEY went down (an offer up)
local key_used = false -- that press declined already

type Call = {
	id: number,
	kind: string,
	title: string,
	text: string,
	code: number,
	started: number,
	mark: { x: number, y: number }?, -- where our waypoint is
	officers: boolean,
	landmark: boolean?,
	seen: boolean?, -- a crime you saw on patrol, not a call
	kit: boolean?, -- a remade call: runs on callkit.luau, not the old engine
	anchor: string?, -- the place's person (for officers at the scene)
	offered: boolean?, -- offered, not yet accepted: no waypoint, no scene
	offer_until: number?, -- the time (secs) it goes to another unit
}
local current: Call? = nil
local available_for_calls = true
local taking = false -- a crime you saw is claimed; its scene starts next tick

local function save()
	vise.storage.set("shift", shift)
	vise.storage.set("career", career)
	vise.storage.set("on", on_duty)
end

local function counted(n: number, one: string, many: string): string
	return string.format("%d %s", n, if n == 1 then one else many)
end

-- A line on screen: police_duty shows it (the game's tip box, else its status
-- text). `live`: a line sent again at every look while it holds; it comes
-- down soon after the last time.
local function line(text: string, live: boolean?)
	vise.events.emit("police.line", { text = text, live = live })
end

local function player_ped(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and vise.native.handle_valid(ped) then
		return ped
	end
	return nil
end

local function position(entity: string): (number?, number?, number?)
	local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
	if ok and type(x) == "number" then
		return x, y, z
	end
	return nil, nil, nil
end

-- Who still keeps you busy: someone a call's scene stopped who then left
-- (gone, dead, or far away) is no stop of yours any more. A real stop is near you.
local BUSY_REACH_M = 200
local function prune_busy()
	if next(busy) == nil then
		return
	end
	local me = player_ped()
	local mx, my = nil, nil
	if me ~= nil then
		mx, my = position(me)
	end
	for who in busy do
		local keep = vise.native.handle_valid(who)
		if keep then
			local ok_d, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", who)
			keep = not (ok_d and dead == true)
		end
		if keep and mx ~= nil and my ~= nil then
			local x, y = position(who)
			keep = x == nil or y == nil or (x - mx) ^ 2 + (y - my) ^ 2 <= BUSY_REACH_M * BUSY_REACH_M
		end
		if not keep then
			busy[who] = nil
			log("busy: let go of someone no longer with you")
		end
	end
end

-- Backup, the transport unit and the ambulance (lib/viduty/backup.luau): the
-- radio button and the units it sends, run from this part's tick.
local ready_bank_bolo: (() -> boolean)? = nil
local backup = Backup.new({
	call = call,
	log = function(m: string)
		vise.log("viduty_backup: " .. m)
	end,
	vise = vise,
	ped_type = function(): number?
		return ped_type
	end,
	player_ped = player_ped,
	bank_bolo_ready = function()
		return ready_bank_bolo ~= nil and ready_bank_bolo()
	end,
	line = function(text: string, live: boolean?)
		line(text, live)
	end,
})

-- The people within SEARCH_M of a point: the game's entity list in an
-- itemset, made and destroyed within this call (as police_duty does).
local function people_near(x: number, y: number, z: number, radius: number?): { string }
	local list: { string } = {}
	local ped_kind = ped_type
	if ped_kind == nil then
		return list
	end
	local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if not ok_set then
		return list
	end
	if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, radius or SEARCH_M, set, ped_kind) then
		local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		for i = 0, (if ok_n then n else 0) - 1 do
			local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
			if ok_item then
				local ok_ped, person = call("MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
				if ok_ped and vise.native.handle_valid(person) and not backup.is_partner(person) then
					table.insert(list, person)
				end
			end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return list
end

-- Where something is from you, for a line: "18 m, to your left."
local function where(me: string, x: number, y: number, mx: number, my: number): string
	local ok, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
	local dx, dy = x - mx, y - my
	local d = math.sqrt(dx * dx + dy * dy)
	if not ok or type(h) ~= "number" or d < 1 then
		return string.format("%d m away.", math.floor(d + 0.5))
	end
	-- Headings are radians; forward is (-sin, cos), right is (cos, sin).
	local fwd = -dx * math.sin(h) + dy * math.cos(h)
	local right = dx * math.cos(h) + dy * math.sin(h)
	local a = math.deg(math.atan2(right, fwd))
	local side = if math.abs(a) <= 35 then "ahead" elseif math.abs(a) >= 145 then "behind you"
		elseif a > 0 then "to your right" else "to your left"
	-- In 5 m steps from 20 m: the line changes less often.
	return string.format("%d m, %s.", if d < 20 then math.floor(d + 0.5) else math.floor(d / 5 + 0.5) * 5, side)
end

-- The phone (see PHONE_MESSAGES).
local phone_off = false
local phone_words: { string } = {}
local phone_sent = 0
do
	local w, s = vise.storage.get("phone_words"), vise.storage.get("phone_sent")
	if type(w) == "table" then
		for _, text in w do
			if type(text) == "string" then
				table.insert(phone_words, text)
			end
		end
	end
	phone_sent = if type(s) == "number" then s else 0
end
local labels_set: { [number]: boolean } = {} -- labels given words, cleared on unload

local function set_label(label: number, text: string): boolean
	local ok, set = call("VISE::_SET_TEXT_LABEL", "u32,str->b", label, text)
	if ok and set == true then
		labels_set[label] = true
		return true
	end
	return false
end

-- The contact's name label (PP's CharacterName), read once. None of its own: no texts.
local function phone_name_ok(): boolean
	if PHONE_NAME_LABEL ~= nil then
		return true
	end
	local ok, label = call("PERSCHAR::_GET_PERSCHAR_NAME", "u32->u32", PHONE_SENDER)
	if not ok or type(label) ~= "number" or label == 0 or label == UNKNOWN_NAME then
		phone_off = true
		log(string.format("the phone contact has no name of its own (%s); calls come without texts this session", tostring(label)))
		return false
	end
	PHONE_NAME_LABEL = label
	return true
end

-- Each delivered message shows its words: message i the i-th of the newest.
local function phone_label_all()
	if phone_sent == 0 or not phone_name_ok() then
		return
	end
	if PHONE_NAME_LABEL ~= nil then
		set_label(PHONE_NAME_LABEL, PHONE_NAME)
	end
	local n = math.min(phone_sent, #PHONE_MESSAGES)
	for i = 1, n do
		local text = phone_words[#phone_words - n + i]
		if text ~= nil then
			set_label(PHONE_MESSAGES[i].label, text)
		end
	end
end

-- A call's text. The words name Dispatch themselves: in a save that hasn't met the contact
-- the phone shows the game's shared "Unknown" sender (seen live 2026-12-15), and renaming
-- that label would rename every unknown sender.
local function phone_words_for(title: string, text: string): string
	return "Dispatch: " .. title .. ". " .. text
end

local function phone(text: string)
	if phone_off or #PHONE_MESSAGES == 0 then
		return
	end
	if not phone_name_ok() then
		return
	end
	table.insert(phone_words, text)
	if phone_sent < #PHONE_MESSAGES then
		local m = PHONE_MESSAGES[phone_sent + 1]
		if PHONE_NAME_LABEL ~= nil then
			set_label(PHONE_NAME_LABEL, PHONE_NAME)
		end
		set_label(m.label, text)
		local ok, added = call("VISE::_ADD_TEXT_MESSAGE", "u32->b", m.message)
		if not ok or added ~= true then
			phone_off = true
			table.remove(phone_words)
			call("VISE::_CLEAR_TEXT_LABEL", "u32->b", m.label)
			log("the phone text wasn't added (" .. tostring(added) .. "); calls come without texts this session")
			return
		end
		phone_sent += 1
		log(string.format("phone text %d delivered", phone_sent))
	end
	while #phone_words > #PHONE_MESSAGES do
		table.remove(phone_words, 1)
	end
	phone_label_all()
	vise.storage.set("phone_words", phone_words)
	vise.storage.set("phone_sent", phone_sent)
end

local function schedule(range: { number })
	next_call_at = secs() + math.random(range[1], range[2])
end

local function waypoint_off(c: Call)
	if c.mark ~= nil then
		local mark = c.mark
		c.mark = nil
		local ok, active = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
		if ok and active == true then
			local got, x, y = call("MAP::_GET_WAYPOINT_COORDS", "->v3")
			if got and type(x) == "number" and type(y) == "number" and (x - mark.x) ^ 2 + (y - mark.y) ^ 2 <= 9 then
				call("MAP::SET_WAYPOINT_OFF", "->")
			end
		end
	end
end

local function waypoint_on(c: Call, x: number, y: number, z: number)
	if call("HUD::_SET_NEW_WAYPOINT_AT_COORD", "f32,f32,f32,i32->", x, y, z, 0) then
		c.mark = { x = x, y = y }
		log(string.format("waypoint on the call (%.0f, %.0f)", x, y))
	end
end

-- A bank robbery lookout you passed on rests a while: ordinary calls come
-- meanwhile (asking for it by name still gets it).
local BOLO_REST_S = 600
local bolo_rest_until = -1

local function end_call(how: string, r: string?)
	local c = current
	if c == nil then
		return
	end
	current = nil
	local was_offer = c.offered == true
	if how == "declined" and c.kind == "bank_bolo" then
		bolo_rest_until = secs() + BOLO_REST_S
		log(string.format("bank BOLO passed on: ordinary calls for %d s", BOLO_REST_S))
	end
	waypoint_off(c)
	if was_offer then
		vise.events.emit("police.call_offer", { id = c.id, on = false })
	else
		vise.events.emit("police.busy", { by = "callouts", on = false })
	end
	if how == "code4" then
		shift.answered += 1
		if r ~= nil and shift[r] ~= nil then
			shift[r] += 1
		end
		save()
	elseif how == "missed" then
		shift.missed += 1
		save()
		line("Dispatch: " .. c.title .. ". No unit came; call cancelled.")
		vise.events.emit("police.radio", { line = "call_cancel" })
	end
	if c.officers and how ~= "code4" and not was_offer then
		backup.scene_end("the call is over")
	end
	log(string.format("call %s (%s%s)", how, c.kind, if r ~= nil then ", " .. r else ""))
	if on_duty then
		schedule(if how == "declined" then DECLINED_S else NEXT_CALL_S)
	end
end

-- The scene (lib/viduty/scene.luau): what it needs from this part.
local patrol_car: string? = nil -- your patrol car (patrol.luau's police.patrol_car)
local scene_ctx: any = {
	secs = secs,
	patrol_car = function(): string?
		return patrol_car
	end,
	call = call,
	log = log,
	vise = vise,
	storage = vise.storage,
	people = people,
	player_ped = player_ped,
	position = position,
	people_near = people_near,
	where = where,
	busy = function(ped: string): boolean
		return busy[ped] == true
	end,
	line = line,
	notify = function(title: string, body: string, kind: string?, short: string?)
		if vise.events.emit("police.notify", { title = title, body = body, kind = kind, short = short }) == 0 then
			line(title .. ": " .. body)
		end
	end,
	ended = function(how: string, r: string?)
		end_call(how, r)
	end,
}
local scene = Scene.new(scene_ctx)
scene_ctx.new_id = scene.new_id
-- The remade calls (lib/viduty/callkit.luau, the calls remake of 2026-12-16): the kinds
-- marked `kit` in calls.luau run on it. Loaded when the first one starts (the script's
-- memory is tight); E() is the engine the current call runs on.
local kit: any = nil
local function kit_engine(): any
	if kit == nil then
		local t0 = Prof.now()
		kit = require("viduty/callkit").new(scene_ctx)
		Prof.span("dispatch call kit load", t0)
		log("the call kit is loaded")
	end
	return kit
end
-- The kit's files are read ahead, one a tick, while on duty with no call (2026-12-19
-- live: the first remade call's tick took 35-42 ms, loading these and starting the
-- call in one frame). Only require: kit_engine() still makes the kit when a call needs it.
-- (each a literal require: VISE checks module names)
type KitFile = { name: string, load: () -> any }
local KIT_FILES: { KitFile } = {
	{ name = "callkit_brain", load = function() return require("viduty/callkit_brain") end },
	{ name = "callkit_sense", load = function() return require("viduty/callkit_sense") end },
	{ name = "callkit", load = function() return require("viduty/callkit") end },
}
local KIND_FILES: { [string]: KitFile } = {
	store_robbery = { name = "call_robbery", load = function() return require("viduty/call_robbery") end },
}
local WARM_AFTER_S = 15 -- on duty this long first (going on duty has its own work)
local warm_at, warm_from = 1, nil :: number?
local warm_times: { string } = {}
local function warm_kit()
	if warm_at == 1 and #warm_times == 0 then
		for kind, file in KIND_FILES do
			if Calls.ENABLED[kind] == true and Calls.KINDS[kind] ~= nil and Calls.KINDS[kind].kit == true then
				table.insert(KIT_FILES, file)
			end
		end
	end
	local file = KIT_FILES[warm_at]
	warm_at += 1
	local t0 = Prof.now()
	local ok = pcall(file.load)
	table.insert(warm_times, string.format("%s %.1f%s", file.name, Prof.now() - t0, if ok then "" else " (failed)"))
	if warm_at > #KIT_FILES then
		log("the call kit's files read ahead, one a tick (ms): " .. table.concat(warm_times, ", "))
	end
end
local function E(): any
	return if current ~= nil and current.kit and kit ~= nil then kit else scene
end
ready_bank_bolo = function()
	return Calls.KINDS.bank_heist ~= nil and scene.bank_bolo() ~= nil
end

-- A place for a call: someone on foot PLACE_MIN_M-PLACE_MAX_M away (else
-- nearer): a person (not an animal or an officer), alive, not in a vehicle,
-- not stopped already.
local listed, in_range, why = 0, 0, "" -- for the log when no one fits
-- want: an extra test for the place's person (a call at a parked car asks
-- scene.car_near), tried on 3 people at most (each is an itemset look).
local Locations = require("viduty/location_approach")
local function find_place(me: string, want: ((string) -> boolean)?, local_call: boolean): string?
	local x, y, z = position(me)
	if x == nil or y == nil or z == nil then
		return nil
	end
	local near = people_near(x, y, z)
	listed = #near
	local bands = { { PLACE_MIN_M, PLACE_MAX_M }, { PLACE_NEAR_MIN_M, PLACE_MIN_M } }
	if local_call then table.insert(bands, { 18, PLACE_NEAR_MIN_M }) end
	for _, band in bands do
		local far: { string } = {}
		for _, person in near do
			if person ~= me and not busy[person] then
				local px, py, pz = position(person)
				if px ~= nil and py ~= nil and pz ~= nil and math.abs(pz - z) <= HEIGHT_M then
					local d = math.sqrt((px - x) ^ 2 + (py - y) ^ 2)
					if d >= band[1] and d <= band[2] then
						table.insert(far, person)
					end
				end
			end
		end
		in_range, why = #far, ""
		for i = #far, 2, -1 do
			local j = math.random(i)
			far[i], far[j] = far[j], far[i]
		end
		local tried = 0
		for _, person in far do
			if scene.street_contact(person) then
				if want == nil then return person end
				if tried < 3 then
					tried += 1
					if want(person) then return person end
					why ..= " no parked car"
				end
			else
				why ..= " unsuitable contact"
			end
		end
	end
	return nil
end

local nearby_access = Locations.access(call)
local dog_models = {}
for _, breed in { "boxer", "bulldogfrench", "carolina", "catahoulacur", "chihuahua", "collieborder",
	"dachshund", "foxhoundamerican", "malinoisbelgian", "maltese", "pinscherdoberman",
	"poodlestandard", "retrieverlabrador", "rottweiler", "shepherdaustralian", "shepherdgerman",
	"terrierbullpitamerican", "terrieryorkshire" } do
	for _, suffix in { "_f_00", "_m_00", "stray_f_00", "stray_m_00" } do
		dog_models[string.upper(vise.mm3_64("crm_dog_" .. breed .. suffix))] = true
	end
end

local function dog_area_clear(me: string, point): boolean
	for _, ped in people_near(point[1], point[2], point[3], 24) do
		if ped == me then continue end
		local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
		if dead == true then continue end
		local _, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
		if type(model) == "string" and dog_models[string.upper(model)] then return false end
		local _, combat = call("PED::IS_PED_IN_COMBAT", "h,h->b", ped, me)
		if combat == true then return false end
	end
	return true
end

local public_offsets = { { 55, 0 }, { -55, 0 }, { 0, 55 }, { 0, -55 }, { 43, 43 }, { -43, -43 } }
local dog_offsets = {
	{ 55, 0 }, { -55, 0 }, { 0, 55 }, { 0, -55 }, { 43, 43 }, { -43, -43 },
	{ 80, 80 }, { -80, 80 }, { 85, -60 }, { -85, -60 }, { 0, 140 }, { 0, -140 },
}
local function nearby_public_site(x: number, y: number, z: number, dog_owner: string?)
	local offsets = if dog_owner then dog_offsets else public_offsets
	for _, offset in offsets do
		local ax, ay = x + offset[1], y + offset[2]
		if not Locations.ambient_site(ax, ay) then continue end
		local point = if dog_owner then nearby_access.dog_owner(ax, ay, z) else nearby_access.exterior(ax, ay, z)
		if point and Locations.ambient_site(point[1], point[2])
			and (point[1] - x)^2 + (point[2] - y)^2 >= 24^2 then
			local dog
			if dog_owner ~= nil then
				dog = nearby_access.dog_spot(point, math.random(0, 7))
				if dog == nil or not dog_area_clear(dog_owner, point) then continue end
			end
			return { name = "Public area", centre = point, exterior = true, evidence = {}, dog = dog, public = true,
				dog_area_clear = if dog_owner then function(player)
					return dog_area_clear(player, point)
				end else nil }
		end
	end
	return nil
end

-- The call's card (the whole text in the tip box) and the dispatcher.
local function show_call(c: Call)
	vise.events.emit("police.call", { title = c.title, code = c.code })
	if Display.custom() then
		-- viDuty's own screen: the call, where it is, the time to answer
		local x, y, z = E().where()
		vise.events.emit("police.call_screen", { id = c.id, code = c.code, title = c.title, text = c.text,
			offered = c.offered == true, seconds = if c.offered then OFFER_S else nil, answer_key = ANSWER_KEY, x = x, y = y, z = z })
		if c.offered then
			line(string.format("{Press D-pad right|Press %s} to take the call. {Double-tap D-pad down and pick Decline|Hold %s} to pass it on.",
				ANSWER_KEY, ANSWER_KEY))
		end
		return
	end
	local tail = if c.offered
		then string.format(" {Press D-pad right to take it, or double-tap D-pad down and pick Decline|Press %s to take it, or hold %s to decline}. No answer in %d s: another unit takes it.",
			ANSWER_KEY, ANSWER_KEY, OFFER_S)
		else " Waypoint set."
	local note = { title = "Dispatch", body = c.text .. tail, kind = "call", short = c.title }
	if vise.events.emit("police.notify", note) == 0 then
		line("Dispatch: " .. c.title .. "." .. tail)
	end
end

-- The call is yours: busy, the waypoint, officers at an officer-needs-help scene.
local function go_call(c: Call)
	vise.events.emit("police.busy", { by = "callouts", on = true })
	local x, y, z = E().where()
	if x ~= nil and y ~= nil and z ~= nil then
		waypoint_on(c, x, y, z)
		if c.officers and c.anchor ~= nil and not backup.scene(c.anchor, x, y, z) then
			log("officer needs help: no unit could be put at the scene")
		end
	end
end

-- An offered call: taken (the radio menu's "Accept call", or the key)...
local function accept_call(c: Call, by: string)
	if not c.offered then
		return
	end
	c.offered = false
	c.started = secs() -- the time to come counts from now
	vise.events.emit("police.call_offer", { id = c.id, on = false })
	E().accept()
	go_call(c)
	if Display.custom() then
		local x, y, z = E().where()
		vise.events.emit("police.call_screen", { id = c.id, code = c.code, title = c.title, text = c.text, offered = false,
			x = x, y = y, z = z })
	end
	log(string.format("call %d accepted (%s)", c.id, by))
	line("Dispatch: " .. c.title .. ", you have it. Waypoint set.")
	phone(phone_words_for(c.title, c.text))
end

-- ...or passed on (the menu's "Decline call", the key held, or no answer): another unit has it.
local function decline_call(c: Call, why: string)
	if not c.offered then
		return
	end
	log(string.format("call %d declined (%s): another unit takes it", c.id, why))
	line("Dispatch: " .. c.title .. ": another unit has it.")
	vise.events.emit("police.radio", { line = "call_cancel_2" }) -- "Cancel your response. Another unit has it."
	E().finish("declined")
end

-- The key while a call is offered: a press accepts, held it declines.
local function answer_key(c: Call)
	if vise.input == nil then
		return
	end
	local ok, down = pcall(vise.input.is_down, ANSWER_KEY)
	if not ok then
		return
	end
	if down == true then
		if key_since == nil then
			key_since = secs()
		end
		if not key_used and secs() - (key_since :: number) >= ANSWER_HOLD_S then
			key_used = true
			decline_call(c, ANSWER_KEY .. " held")
		end
	else
		if key_since ~= nil and not key_used then
			accept_call(c, ANSWER_KEY)
		end
		key_since, key_used = nil, false
	end
end

local first_call_override_used = false

local function start_call(kind_key: string?, variant_key: string?, offer: boolean?, requested: boolean?)
	local me = player_ped()
	if me == nil then
		schedule({ RETRY_S, RETRY_S })
		return
	end
	local configured = kind_key == nil and not first_call_override_used and Calls.KINDS[Settings.first_call_kind_override or ""] ~= nil
	if configured then
		kind_key, variant_key = Settings.first_call_kind_override, Settings.first_call_variant_override
	end
	-- An ordinary pick takes a ready lookout too, unless you passed on it lately.
	local bolo_ok = kind_key == "bank_bolo" or (kind_key == nil and secs() >= bolo_rest_until)
	local bolo = if Calls.KINDS.bank_heist ~= nil and bolo_ok then scene.bank_bolo() else nil
	if kind_key == "bank_bolo" and bolo == nil then
		if not configured then
			line("Dispatch has no bank robbery BOLO ready.")
			return
		end
		-- The first-call setting asked for a lookout there is none of: an ordinary call.
		log("first call: no bank BOLO ready, an ordinary call instead")
		kind_key, variant_key = nil, nil
	end
	local picked, picked_variant = Calls.pick(kind_key, EMERGENCY_SHARE)
	if bolo ~= nil then
		picked, picked_variant = "bank_bolo", "sighting"
	end
	if picked == nil or picked_variant == nil then
		-- No call switched on (the calls remake: Calls.ENABLED).
		log("no call kinds switched on: nothing to send")
		schedule(NEXT_CALL_S)
		if requested then line("Dispatch has no calls for you right now.") end
		return
	end
	local kind: string, variant: string = picked, picked_variant
	if bolo == nil and variant_key ~= nil and Calls.KINDS[kind].variants[variant_key] ~= nil then
		variant = variant_key
	end
	local fugitive = if kind == "fugitive_search" and variant == "sighting" then scene.fugitive_bolo() else nil
	if kind == "fugitive_search" and variant == "sighting" and fugitive == nil then
		line("Dispatch has no active fugitive sighting.")
		return
	end
	local id, text, anchor, chosen_landmark
	local px, py, pz = position(me)
	if px == nil or py == nil or pz == nil then return end
	local remade = bolo == nil and Calls.KINDS[kind].kit == true
	if remade then
		if variant_key ~= nil then
			variant = variant_key -- (a test's cast words go through to the call)
		end
		id, text = kit_engine().begin(kind, variant, px, py, pz, offer)
	end
	if not remade and kind_key == nil and bolo == nil and Calls.KINDS.fugitive_search ~= nil then
		local pending = scene.fugitive_bolo()
		if pending ~= nil and (px - pending.x)^2 + (py - pending.y)^2 <= 850^2 then
			fugitive, kind, variant = pending, "fugitive_search", "sighting"
		end
	end
	local tried_public_site = false
	for _ = 1, if remade then 0 elseif kind_key ~= nil then 3 else 4 do
		local spec = Calls.KINDS[kind].variants[variant]
		local landmark, needs_landmark = Locations.pick(kind, px, py)
		if fugitive ~= nil then
			landmark = { name = "Fugitive last seen", centre = { fugitive.x, fugitive.y, fugitive.z },
				exterior = true, evidence = {}, fugitive_model = fugitive.model }
		end
		local fixed = spec.site ~= nil or bolo ~= nil or landmark ~= nil
		local filter = if spec.service == "tow" then function(person: string)
			return scene.car_near(person, true)
		end elseif spec.at_car then scene.car_near else nil
		local local_call = kind == "medical_assist" or kind == "missing_pet"
		anchor = if fixed or needs_landmark or kind == "missing_pet" then nil else find_place(me, filter, local_call)
		-- Nobody on foot near enough (night, an empty street; every test run of 15 Dec): a
		-- street call made at a public spot nearby, its people made by the scene, rather
		-- than no call at all. Not for calls that need a parked car there.
		local public_ok = local_call or (filter == nil and not spec.at_car and spec.service == nil and not needs_landmark)
		if anchor == nil and not fixed and public_ok and not tried_public_site then
			tried_public_site = true
			landmark = nearby_public_site(px, py, pz, if kind == "missing_pet" then me else nil)
			fixed = landmark ~= nil
		end
		if fixed or anchor ~= nil then
			id, text = scene.begin(kind, variant, anchor, nil, nil, offer, bolo, landmark)
			if id ~= nil then
				chosen_landmark = landmark
				break
			end
		end
		if kind_key == nil then
			bolo, fugitive = nil, nil
			local k2, v2 = Calls.pick(nil, EMERGENCY_SHARE)
			if k2 == nil or v2 == nil then break end
			kind, variant = k2, v2
		end
	end
	if id == nil or text == nil then
		log(string.format("no site ready for %s/%s; retrying", kind, variant))
		schedule({ RETRY_S, RETRY_S })
		if requested then
			line("No dispatch assignment nearby. Try another street.")
		elseif not offer and kind_key ~= nil then
			line("Dispatch has no suitable location in range for that scenario.")
		end
		return
	end
	local k = Calls.KINDS[kind]
	local var = k.variants[variant] or {}
	local c: Call = {
		id = id,
		kind = kind,
		title = var.title or k.title,
		text = text,
		code = var.code or k.code or 2,
		started = secs(),
		mark = nil,
		officers = var.officers == true,
		anchor = anchor,
		landmark = chosen_landmark ~= nil,
		kit = remade,
	}
	current = c
	first_call_override_used = true
	next_call_at = nil
	if offer == true then
		c.offered = true
		c.offer_until = secs() + OFFER_S
		key_since, key_used = nil, false
		log(string.format("call %d offered: %s (%s/%s, code %d); %d s to answer", id, text, kind, variant, c.code, OFFER_S))
		vise.events.emit("police.call_offer", { id = id, title = c.title, text = c.text, on = true })
		show_call(c)
		return
	end
	go_call(c)
	log(string.format("call %d: %s (%s/%s, code %d)", id, text, kind, variant, c.code))
	show_call(c)
	phone(phone_words_for(c.title, text))
end

-- A crime you saw becomes a scene: its people as they are, you already there.
local function take_seen(p: any)
	local w = Calls.WITNESSED[p.kind]
	local suspect = from_hex(p.suspect)
	local given: { [string]: string } = { suspect = suspect }
	local victim = if type(p.victim) == "string" then from_hex(p.victim) else nil
	if victim == nil and type(p.others) == "table" and type(p.others[1]) == "string" then
		victim = from_hex(p.others[1])
	end
	if victim ~= nil then
		given.victim = victim
	end
	local k = Calls.KINDS[w.kind]
	local var = k.variants[w.variant]
	local anchor = given[var.anchor] or suspect
	local id, text = scene.begin(w.kind, w.variant, anchor, given, w.text)
	if id == nil or text == nil then
		log(string.format("a crime you saw (%s, world %s) couldn't become a scene", tostring(p.kind), tostring(p.id)))
		return
	end
	local c: Call = {
		id = id,
		kind = w.kind,
		title = var.title or k.title,
		text = text,
		code = var.code or k.code or 2,
		started = secs(),
		mark = nil,
		officers = false,
		seen = true,
	}
	current = c
	next_call_at = nil
	vise.events.emit("police.busy", { by = "callouts", on = true })
	log(string.format("call %d: %s (%s/%s, a crime you saw: world %s)", id, text, w.kind, w.variant, tostring(p.id)))
	local note = { title = c.title, body = text .. " See to everyone, then clear it (Code 4).", kind = "call", short = c.title }
	if vise.events.emit("police.notify", note) == 0 then
		line(c.title .. ": " .. text)
	end
end

-- The active-call panel (display.luau): the scene's brief, sent when it changes.
local brief_said = ""
local function send_brief()
	local b = E().brief()
	if b == nil then
		return
	end
	local said = string.format("%s|%s|%s|%d|%s", b.step, b.todo, b.who or "", b.found, tostring(b.away))
	if said ~= brief_said then
		brief_said = said
		vise.events.emit("police.call_brief", b)
	end
end

-- Every LOOK_EVERY ticks while a call is open.
local function look(c: Call)
	local me = player_ped()
	if me == nil then
		return
	end
	-- You died: the call goes to another unit; everyone in it back to their day.
	local _, down = call("ENTITY::IS_ENTITY_DEAD", "h->b", me)
	if down == true then
		log(string.format("call %d: you're down; the call is dropped", c.id))
		E().finish("dropped")
		return
	end
	E().poll(list_open, not backup.counting())
	if current ~= c then
		brief_said = ""
		return -- it ended in there
	end
	send_brief()
	local x, y, z = E().where()
	local mx, my = position(me)
	if x == nil or y == nil or z == nil or mx == nil or my == nil then
		return
	end
	if E().arrived() then
		waypoint_off(c)
		return
	end
	local d = math.sqrt((x - mx) ^ 2 + (y - my) ^ 2)
	if c.mark == nil or math.sqrt((x - c.mark.x) ^ 2 + (y - c.mark.y) ^ 2) >= (if c.landmark then 2 else MOVED_M) then
		waypoint_on(c, x, y, z)
	end
	if d <= NEAR_LINE_M and not list_open and not backup.counting() then
		line(c.title .. ": " .. where(me, x, y, mx, my), true)
	end
	if not c.kit and secs() - c.started >= GIVE_UP_S then -- (a remade call has its own clock)
		scene.finish("missed")
	end
end

-- The shift report, built when police_duty asks (police.shift_end).
local function summary(t: { [string]: number }): string
	local calls = t.answered + t.missed
	local how = ""
	if t.answered > 0 and (t.good + t.fair + t.poor) > 0 then
		how = string.format(" (%d good, %d fair, %d poor)", t.good, t.fair, t.poor)
	end
	return string.format("%s, %s, %s, %s, %s", counted(t.stops, "stop", "stops"),
		counted(t.tickets, "ticket", "tickets"), counted(t.arrests, "arrest", "arrests"),
		counted(t.booked, "booking", "bookings"),
		if calls == 0 then "no calls" else string.format("%d of %s answered%s", t.answered, counted(calls, "call", "calls"), how))
end

-- The shift's rank points, and where they came from (biggest first).
local function shift_points(t: { [string]: number }): (number, { { words: string, points: number } })
	local unrated = math.max(0, t.answered - t.good - t.fair - t.poor)
	local lines = {}
	local function add(words: string, n: number, each: number)
		if n > 0 then
			table.insert(lines, { words = words, points = n * each })
		end
	end
	add("Calls handled well", t.good, POINTS.good)
	add("Calls handled fairly", t.fair, POINTS.fair)
	add("Calls handled poorly", t.poor, POINTS.poor)
	add("Calls answered", unrated, POINTS.unrated)
	add("Arrests", t.arrests, POINTS.arrests)
	add("Bookings", t.booked, POINTS.booked)
	add("Tickets", t.tickets, POINTS.tickets)
	add("Traffic stops", t.stops, POINTS.stops)
	add("Plate reader stops", t.reader, POINTS.reader)
	add("Calls missed", t.missed, POINTS.missed)
	table.sort(lines, function(a, b)
		return a.points > b.points
	end)
	local total = 0
	for _, l in lines do
		total += l.points
	end
	while #lines > 6 do
		table.remove(lines, 6) -- keeps the last (missed calls) when there are any
	end
	return math.max(0, total), lines
end

local phone_later: { string } = {} -- texts to send in the next tick
local report_stats: { [string]: any }? = nil -- the last report's numbers (police.shift_report)
local function end_shift(): string
	local text = "Shift report: " .. summary(shift) .. "."
	local points, lines = shift_points(shift)
	shift.points = points
	report_stats = {
		answered = shift.answered, arrests = shift.arrests, tickets = shift.tickets, stops = shift.stops, booked = shift.booked,
		missed = shift.missed, points = points, career = career.points + points, lines = lines,
	}
	for _, k in COUNTS do
		career[k] += shift[k]
	end
	career.shifts += 1
	local totals = string.format("Career: %s, over %s.", summary(career), counted(career.shifts, "shift", "shifts"))
	log(text .. " " .. totals)
	table.insert(phone_later, text .. " " .. totals)
	shift = zero()
	on_duty = false
	next_call_at = nil
	save()
	return text
end

-- Events: handled in the tick (natives belong there), except the shift
-- report, which police_duty waits for.
local SCENE_EVENTS = { "police.order", "police.hold", "police.unhold", "police.released", "police.resist", "police.escaped",
	"police.frisk", "police.id", "police.ticket", "police.arrested", "police.let_go", "police.booked", "police.k9_found",
	"police.kit_order", "police.officer_order" }
local pending: { { event: string, person: string?, p: any } } = {}
-- Events only the mod's own parts send: no VISE subscription (a script has 64).
local on_local = vise.events.on_local or vise.events.on

on_local("police.service_result", function(p: any)
	scene.service_result(p)
end)
-- The K9 search asks who's hidden (k9.luau): the call's hidden people, as hex handles.
on_local("police.k9_hidden", function(p: any)
	if type(p) == "table" and type(p.hidden) == "table" then
		for _, ped in E().hidden() do
			table.insert(p.hidden, to_hex(ped))
		end
	end
end)
-- A crime you saw on patrol and stepped in on (the living world): claimed AT ONCE,
-- in here, so the world lets its people go; the scene starts on the next tick.
on_local("police.witnessed", function(p: any)
	if type(p) ~= "table" or type(p.suspect) ~= "string" or Calls.WITNESSED[p.kind] == nil then
		return
	end
	if not (on_duty and CALLS_ON and TAKE_SEEN) or (current ~= nil and not current.offered) or taking then
		return
	end
	taking = true
	vise.events.emit("police.scene_take", { id = p.id, by = "callouts" })
	table.insert(pending, { event = "police.witnessed", p = p })
end)
local function queue(event: string, p: any)
	local person = if type(p) == "table" and type(p.person) == "string" then from_hex(p.person) else nil
	table.insert(pending, { event = event, person = person, p = p })
end
for _, event in { "police.duty", "police.order", "police.stopped", "police.hold", "police.unhold", "police.ticket",
	"police.arrested", "police.booked", "police.let_go", "police.released", "police.resist", "police.escaped",
	"police.id", "afk.callout" } do
	vise.events.on(event, function(p: any)
		queue(event, p)
	end)
end
on_local("police.patrol_car", function(p: any)
	if type(p) == "table" and type(p.car) == "string" then
		patrol_car = from_hex(p.car)
	end
end)
for _, event in { "police.kit_order", "police.officer_order", "police.frisk", "police.k9_found", "police.scene_pick", "police.code4_ask", "police.call_answer", "police.request_scenario",
	"police.dispatch_availability_set", "police.dispatch_request" } do
	on_local(event, function(p: any)
		queue(event, p)
	end)
end
on_local("police.pursuit", function(p: any)
	chasing = type(p) == "table" and p.on == true
end)
-- The plate reader's hit was pulled over (reader.luau): a stop with a reason.
on_local("police.reader_stop", function(_p: any)
	if on_duty then
		shift.reader += 1
		vise.storage.set("shift", shift)
	end
end)
vise.events.on("police.list", function(p: any)
	list_open = type(p) == "table" and p.open == true
end)
on_local("police.shift_end", function(_p: any)
	if on_duty then
		local text = end_shift()
		vise.events.emit("police.shift_report", { text = text, stats = report_stats })
		vise.events.emit("police.rank", { points = career.points })
	end
end)

local function handle(e: { event: string, person: string?, p: any })
	local event, person, p = e.event, e.person, e.p
	if event == "police.duty" then
		if type(p.ped_type) == "number" then
			ped_type = p.ped_type
		end
		local now = p.on == true
		backup.duty(now)
		if now and not on_duty then
			on_duty = true
			shift = zero()
			available_for_calls = true
			vise.events.emit("police.dispatch_availability", { available = true })
			save()
			schedule(FIRST_CALL_S)
			log("on duty: a new shift")
		elseif now and next_call_at == nil and current == nil then
			schedule(FIRST_CALL_S) -- loaded while on duty
		elseif not now then
			if current ~= nil then
				E().finish("dropped")
			end
			if on_duty then
				end_shift() -- off duty without a report (police_duty didn't ask)
			end
			next_call_at = nil
		end
	elseif event == "police.witnessed" then
		taking = false
		if current ~= nil and current.offered then
			decline_call(current, "you stepped in on a crime") -- the crime in front of you comes first
		end
		if on_duty and current == nil then
			take_seen(p)
		end
	elseif event == "afk.callout" and type(p) == "table" and type(p.pick) == "string" then
		-- An AFK run's talk-list row (as police.scene_pick, which the parts send locally).
		if person ~= nil then
			E().pick(person, p.pick)
		end
	elseif event == "afk.callout" and type(p) == "table" and p.clear == true then
		if current ~= nil and current.offered then
			decline_call(current, "an AFK run")
		elseif current ~= nil then
			E().code4("the radio") -- an AFK run clears its call (as police.code4_ask)
		end
	elseif event == "afk.callout" then
		if current ~= nil and current.offered then
			decline_call(current, "an AFK call") -- an AFK run's call is given, not offered
		end
		if on_duty and current == nil and CALLS_ON then
			local t = if type(p) == "table" then p else {}
			if type(t.turn) == "string" then
				scene.force_turn(t.turn) -- an AFK run's turn for this call (scene.luau turns)
			end
			start_call(if type(t.kind) == "string" then t.kind else nil, if type(t.variant) == "string" then t.variant else nil)
		end
	elseif event == "police.dispatch_availability_set" and on_duty then
		local available = type(p) == "table" and p.available == true
		if available ~= available_for_calls then
			available_for_calls = available
			if not available and current ~= nil and current.offered then
				decline_call(current, "unit unavailable")
			elseif available and current == nil then
				schedule(FIRST_CALL_S)
			end
			vise.events.emit("police.dispatch_availability", { available = available })
			line(if available then "Dispatch copies. You're available for calls." else "Dispatch copies. Holding automatic call offers.")
		end
	elseif event == "police.dispatch_request" and on_duty then
		prune_busy()
		if not CALLS_ON then
			line("Callouts are disabled in viDuty settings.")
		elseif current ~= nil or chasing or next(busy) ~= nil then
			line("Finish your current call, stop, or pursuit before requesting an assignment.")
		else
			start_call(nil, nil, true, true)
		end
	elseif event == "police.request_scenario" and on_duty and type(p) == "table" then
		prune_busy()
		if not CALLS_ON then
			line("Callouts are disabled in viDuty settings.")
		elseif current ~= nil or chasing or next(busy) ~= nil then
			line("Finish your current call, stop, or pursuit before requesting an assignment.")
		else
			local kind = if type(p.kind) == "string" then Calls.KINDS[p.kind] else nil
			if kind ~= nil and type(p.variant) == "string" and kind.variants[p.variant] ~= nil then
				start_call(p.kind, p.variant)
			end
		end
	elseif event == "police.call_answer" then
		local c = current
		if c ~= nil and c.offered and type(p) == "table" then
			if p.accept == true then
				accept_call(c, "the radio")
			else
				decline_call(c, "the radio")
			end
		end
	elseif event == "police.code4_ask" then
		if current ~= nil and not current.offered then
			E().code4("the radio")
		end
	elseif event == "police.scene_pick" then
		if person ~= nil and type(p) == "table" and type(p.button) == "string" then
			E().pick(person, p.button)
		end
	elseif person ~= nil then
		if event == "police.order" or event == "police.stopped" or event == "police.hold" then
			busy[person] = true
		elseif event == "police.let_go" or event == "police.released" or event == "police.booked" or event == "police.escaped" then
			busy[person] = nil
		end
		if event == "police.order" then
			shift.stops += 1
		elseif event == "police.ticket" then
			shift.tickets += 1
		elseif event == "police.arrested" then
			shift.arrests += 1
		elseif event == "police.booked" then
			shift.booked += 1
		end
		save()
		if current ~= nil and not current.offered and table.find(SCENE_EVENTS, event) ~= nil then
			E().event(event, person, p)
		end
	end
end

if not vise.native.available() then
	log("natives are not available, the mod does nothing")
	return
end

-- The part's cost, once a minute: ticks a second (the game's frame rate for
-- scripts) and native calls per tick, average and the most in one tick.
local cost_ticks, cost_natives, cost_max = 0, 0, 0
if vise.timer ~= nil then
	pcall(vise.timer.every, COST_EVERY_MS, function()
		if cost_ticks > 0 then
			log(string.format("cost: %.1f ticks/s, %.1f natives a tick, at most %d (%s)", cost_ticks / (COST_EVERY_MS / 1000),
				cost_natives / cost_ticks, cost_max, E().describe()))
		end
		cost_ticks, cost_natives, cost_max = 0, 0, 0
	end)
end

local first = true
vise.on_tick(function()
	local before = natives
	if first then
		-- Natives aren't available while loading: a line a reload left up
		-- goes, the phone's words come back, the people a reload left in a
		-- scene go back to their day, and police_duty says whether you're on duty.
		first = false
		if vise.storage.get("line") == true then
			call("HUD::BUSYSPINNER_OFF", "->") -- a status text line an older version of this file left up
			vise.storage.remove("line")
		end
		if #PHONE_MESSAGES > 0 then
			phone_label_all()
		end
		scene.clean_saved()
		if vise.storage.get("kit_people") ~= nil then
			kit_engine().clean_saved()
		end
		log("loaded: " .. (if on_duty then "on duty" else "off duty") .. "; shift so far: " .. summary(shift))
		vise.events.emit("police.ask_stopped", {})
	end
	ticks += 1
	while #pending > 0 do
		handle(table.remove(pending, 1))
	end
	while #phone_later > 0 do
		phone(table.remove(phone_later, 1))
	end
	Prof.call("dispatch backup", backup.tick)
	if ticks % LOOK_EVERY == 0 then
		local t_scene = Prof.now()
		scene.poll_dye_packs()
		scene.restore_entrances()
		Prof.span("dispatch dye packs, entrances", t_scene)
	end
	-- (viduty.luau's cost lines: what is going on)
	Prof.state.call = if current == nil then nil elseif current.offered then "offered" else "on"
	Prof.state.pursuit = chasing
	if on_duty then
		local c = current
		Prof.call("dispatch glass", scene.poll_glass, ticks, ticks % LOOK_EVERY == 0)
		if c ~= nil then
			if c.offered then
				answer_key(c)
				if current == c and c.offered and secs() >= (c.offer_until or 0) then
					decline_call(c, "no answer")
				end
			else
				if c.kit and kit ~= nil then
					Prof.call("dispatch call kit", kit.tick) -- (its people think by the clock, not the tick count)
				end
				if current == c and ticks % LOOK_EVERY == 0 then
					Prof.call("dispatch look at call", look, c)
				end
			end
		elseif available_for_calls and next_call_at ~= nil and secs() >= next_call_at and CALLS_ON then
			prune_busy()
			if next(busy) ~= nil or chasing then
				schedule({ RETRY_S, RETRY_S }) -- busy with someone, or a pursuit: later
			else
				Prof.call("dispatch new call", start_call, nil, nil, true) -- offered: you accept or decline it
			end
		elseif kit == nil and warm_at <= #KIT_FILES and CALLS_ON and not chasing then
			if warm_from == nil then
				warm_from = secs() + WARM_AFTER_S
			elseif secs() >= warm_from and Pace.turn("dispatch kit files") then
				warm_kit()
				Pace.done()
			end
		end
	end
	local spent = natives - before
	cost_ticks += 1
	cost_natives += spent
	if spent > cost_max then
		cost_max = spent
	end
end)

-- The words given to labels outlive the script unless cleared.
if vise.on_unload ~= nil then
	vise.on_unload(function(reason: string)
		if reason ~= "shutdown" then backup.unload() end
		for label in labels_set do
			pcall(vise.native.call, "VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
		end
	end)
end
end
