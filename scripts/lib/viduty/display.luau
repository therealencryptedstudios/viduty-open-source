--!strict
-- viDuty: its own screens in the game (require("viduty/display")), in the
-- look settings.luau's ui_style picks: "lightbar" or "panels" (look.luau,
-- screens.luau); "classic" leaves every screen to the game's own cards, tip
-- box and lists, as before. police_duty starts it (Display.start(vise, log)).
--
-- What it shows, from the parts' events (one script, so in-mod listeners
-- only, none of VISE's 64):
--   the duty HUD   police.duty, police.agency, police.rank, police.reader, your car's lights
--                  and siren, and the radio's words (police.radio_said)
--   a call         police.call_screen {id, code, title, text, offered, seconds, x, y, z}
--                  until police.call_offer {on = false} or its time is up
--   your call      police.call_start {id, code, title, text, x, y, z} to police.call_end
--                  {id}: a panel with what to do now (police.call_brief), who to
--                  talk to, the clues found, how far and how long
--   a traffic stop police.pulled_over, police.plate_run, police.licence_run,
--                  police.talk, police.stop_over
--   a pursuit      police.pursuit {person, car, on, plate}
--   the shift      police.shift_report {text, stats}: a screen that takes the
--                  controls until A (only when you're not driving)
-- and the talk list, which police_talk hands over (Display.talk_open...):
-- a screen that takes the controls while it's up, as the game's list did.
-- Lines and notices police_duty's HUD would have put in the game's tip box,
-- cards and big messages come here too (Display.line, Display.notice): drawn
-- over the screen that's up, in the same look, never the game's own.
--
-- It ticks the kit from a timer every game tick (Util.every, a chain of
-- one-shot timers: the parts hold all 8 of the script's on_tick slots, and a
-- repeating timer that runs out of steps is cancelled), through UIKit.tick, which the
-- police computer and the radio panel use too, so the kit runs once a tick.
-- Notices it shows itself, police_duty leaves out (Display.swallow), and then
-- it sends police.hint_closed itself, as police_duty does once a notice is up.

local Settings = require("viduty/settings")
local UIKit = require("viduty/uikit")
local Look = require("viduty/look")
local Screens = require("viduty/screens")
local Util = require("viduty/util")
local Prof = require("viduty/prof")
local Subtitles = require("viduty/subtitles") -- what's said out loud, one line at a time
local Convo = require("viduty/convo") -- how the one you talk to comes across
local Dash = require("viduty/dash") -- the radar and plate reader units, bottom right

local Display = {}

local STYLES = { lightbar = true, panels = true, bodycam = true, classic = true }
local STYLE: string = if type(Settings.ui_style) == "string" and STYLES[Settings.ui_style] then Settings.ui_style else "lightbar"
Display.STYLE = STYLE
local CALLSIGN = "2-Lincoln-14" -- what the dispatcher calls you (tools/radio/make_lines.py UNIT)
local RADIO_LOG = Settings.ui_radio_log ~= false

local RADIO_KEEP_S = 14 -- a radio line stays on screen this long
local RADIO_LINES = 2
local CARD_S = 16 -- the plate check's card, after the answer
local CALL_SHOWN_S = 8 -- a call you were given (no offer): its screen stays this long
local PARK_S = 1.6 -- the talk screen between a question and the list coming back
local LIGHTS_EVERY_S = 0.25
local LOST_AT_M = 170 -- pursuit.luau's LOSE_M
local DRIVING_MPS = 3 -- faster than this the shift report doesn't take the controls
local RANKS = {
	{ 0, "Probationary officer" }, { 250, "Officer" }, { 750, "Senior officer" }, { 1500, "Corporal" },
	{ 3000, "Sergeant" }, { 5000, "Lieutenant" }, { 8000, "Captain" },
}

local GROUP: { [string]: string } = {
	id = "ASK", where = "ASK", licence = "CHECK", plate = "CHECK", frisk = "CHECK", breath = "CHECK", search = "CHECK",
	let_go = "DECIDE", arrest = "DECIDE", ticket = "DECIDE", escort = "DECIDE", uncuff = "DECIDE", out = "ORDER", fine = "FINE",
	s_detain = "DECIDE", s_code4 = "DECIDE", s_warn = "DECIDE", s_thank = "DECIDE",
}
local ASKED: { [string]: boolean } = { id = true, where = true, licence = true, plate = true, frisk = true, breath = true, search = true }

local vise_: any = nil
local log: (string) -> () = function(_s: string) end
local UI: any = nil
local L: any = nil
local hud_handle: any = nil
local running = false
local failed_draw = false

-- State, from the events.
local on_duty = false
local since_unix: number? = nil -- when the shift began (os.time), kept across reloads
local agency = ""
local career_points: number? = nil
local lights, siren = false, false
local radio: { { who: string, words: string, dispatch: boolean, at: number } } = {}
local call: any = nil -- {id, code, title, text, offered, until_s, total, x, y, z}
-- The call you're on, start to Code 4: {id, code, title, text, x, y, z, since, step, todo, who, clues, found}
local active: any = nil
local stop: any = nil -- {driver, car, plate, model, step, card, card_until}
local reader: any = nil -- the plate reader's last read {plate, hit?, at} (police.reader), nil while it isn't reading
local READ_S, READ_HIT_S = 4, 14 -- a read stays on the duty display this long; a hit longer
local pursuit: any = nil -- {driver, car, plate, model, since}
local people: { [string]: any } = {} -- by handle: {name, licence, signs, asked = {}, cuffed}
local talk: any = nil -- {who, rows, hl, title, open, park_until, subtitle}
local talk_actions: { { any } } = {}
local models: { [string]: string } = {} -- cars' names from their stops (a chase starts as the stop ends)
local shift: any = nil -- the report's model, while it's up or waiting
local shift_focus = false
local radio_panel_open = false
local hint_closed_at: number? = nil
local last_who: string? = nil -- the last person the talk list was open on
local last_closed = -99 -- when the talk list last closed (now_s)

local now_s = 0.0
local last_s: number? = nil
local lights_s = 0.0
-- Game frames against script ticks, logged now and then: a frame without a
-- tick shows none of viDuty's screens (a flicker).
local pace = { at = -1.0, frame = -1, ticks = -1, told = 0 }
-- Lines and notices (Display.line, Display.notice), drawn over the screen
-- that's up. Each counts down only while it's drawn: behind the police
-- computer or the talk list it waits.
local LINES_SHOWN = 2 -- the newest lines on screen; an older one goes
local LINE_LIVE_S = 2 -- a live line not sent again for this long comes down
local CARD_WAITING_S = 4 -- with another card waiting, the one up stays this long
local CARDS_WAITING = 4 -- more and the oldest waiting card is dropped
local lines: { any } = {} -- {text, shape, live, left, age}, newest last
local cards: { any } = {} -- {title, body, left, age}, the first one up
local big: any = nil -- {title, body, left, age}: going on or off duty, a booking

-- Helpers ---------------------------------------------------------------------------

-- Seconds on a clock that runs across reloads: the wall clock when scripts
-- have os (not in every VISE build), else VISE's uptime (a new game session
-- starts the count again: a stored start later than now is thrown away).
local OS_TIME: any = if os ~= nil then os.time else nil
local function unix(): number?
	if OS_TIME ~= nil then
		local ok, t = pcall(OS_TIME)
		if ok and type(t) == "number" then
			return t
		end
	end
	local ok_s, st = pcall(vise_.stats)
	if ok_s and type(st) == "table" and type(st.uptime_ms) == "number" then
		return math.floor(st.uptime_ms / 1000)
	end
	return nil
end
-- (2026-12-17: "ui_seen" was written every 10 s to tell a reload from a new game; every
-- vise.storage.set rewrites the whole save file on the game's thread: 18-30 ms hitches
-- seen live. The game's start time, now minus VISE's uptime, does that with no writes.)
local function game_started(): number?
	local t = unix()
	local ok_s, st = pcall(vise_.stats)
	if t == nil or not ok_s or type(st) ~= "table" or type(st.uptime_ms) ~= "number" then
		return nil
	end
	return t - st.uptime_ms / 1000
end

local function call_native(name: string, sig: string, ...: any): (boolean, any, any, any)
	local ok, a, b, c = pcall(vise_.native.call, name, sig, ...)
	return ok, a, b, c
end

local function valid(h: string?): boolean
	if h == nil then
		return false
	end
	local ok, v = pcall(vise_.native.handle_valid, h)
	return ok and v == true
end

local function coords(h: string?): (number?, number?, number?)
	if not valid(h) then
		return nil, nil, nil
	end
	local ok, x, y, z = call_native("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, true)
	if ok and type(x) == "number" then
		return x, y, z
	end
	return nil, nil, nil
end

local function me(): string?
	local ok, ped = call_native("PLAYER::PLAYER_PED_ID", "->h")
	return if ok and valid(ped) then ped else nil
end

local function my_car(ped: string?): string?
	if ped == nil then
		return nil
	end
	local ok, inside = call_native("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, true, false)
	if not (ok and inside == true) then
		return nil
	end
	local ok_c, car = call_native("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
	return if ok_c and valid(car) then car else nil
end

local function dist(a: string?, b: string?): number?
	local ax, ay, az = coords(a)
	local bx, by, bz = coords(b)
	if ax == nil or bx == nil then
		return nil
	end
	return math.sqrt((ax - bx) ^ 2 + (ay - (by :: number)) ^ 2 + (az - (bz :: number)) ^ 2)
end

local function metres(d: number?): string?
	if d == nil then
		return nil
	end
	return if d >= 1000 then string.format("%.1f km", d / 1000) else string.format("%d m", math.floor(d + 0.5))
end

-- A world point on screen (UI units), or nil.
local function on_screen(x: number?, y: number?, z: number?): any
	if x == nil or UI == nil or UI.hooks == nil or UI.hooks.world_to_screen == nil then
		return nil
	end
	local ok, sx, sy = pcall(UI.hooks.world_to_screen, x, y, z)
	if not ok or type(sx) ~= "number" or type(sy) ~= "number" then
		return nil
	end
	return { x = sx * L.sw(), y = sy * L.sh() }
end

local function rank_of(points: number): (string, number, string?, number)
	local i = 1
	for k, r in RANKS do
		if points >= r[1] then
			i = k
		end
	end
	local lo = RANKS[i][1]
	local nxt = RANKS[i + 1]
	if nxt == nil then
		return RANKS[i][2], 1, nil, 0
	end
	return RANKS[i][2], (points - lo) / (nxt[1] - lo), nxt[2], nxt[1] - points
end
Display.rank_of = rank_of

local function person(h: string): any
	local p = people[h]
	if p == nil then
		p = { asked = {} }
		people[h] = p
	end
	return p
end

-- Whole seconds on duty, nil when off duty or the clock can't be read.
local function on_duty_s(): number?
	local now = unix()
	return if since_unix ~= nil and now ~= nil then math.max(0, math.floor(now - since_unix)) else nil
end

local function duty_time(s: number?): string
	if s == nil then
		return ""
	end
	-- minutes and seconds, so it visibly runs; hours once past the hour
	if s >= 3600 then
		return string.format("%d:%02d:%02d", s // 3600, (s // 60) % 60, s % 60)
	end
	return string.format("%d:%02d", s // 60, s % 60)
end

local function duty_length(): string
	local t = unix()
	if since_unix == nil or t == nil then
		return "this shift"
	end
	local m = math.max(0, math.floor((t - since_unix) / 60))
	return if m >= 60 then string.format("%d h %d m", m // 60, m % 60) else string.format("%d m", m)
end

-- Who said a radio line: "dispatch", or a unit's sign ("1a15" for 1-Adam-15).
local SIGN_NAMES: { [string]: string } = { a = "Adam", l = "Lincoln", m = "Mary", d = "David", w = "Wagon", r = "Rescue" }
local function speaker(who: string): (string, boolean)
	if who == "dispatch" then
		return "Dispatch", true
	end
	local n, letter, beat = string.match(who, "^(%d+)(%a)(%d+)$")
	if n ~= nil and SIGN_NAMES[letter] ~= nil then
		return string.format("%s-%s-%s", n, SIGN_NAMES[letter], beat), false
	end
	return who, false
end

local words_ok, Words = pcall(function()
	return require("viduty/radio_words")
end)
local function said(clips: { string }): string
	if not words_ok or type(Words) ~= "table" then
		return ""
	end
	local out = ""
	local last_short = false
	for _, c in clips do
		local w = (Words :: any)[c]
		if type(w) == "string" and w ~= "" then
			local short = #w == 1 -- a plate's letter or digit
			if out == "" then
				out = w
			elseif short and last_short then
				out ..= w
			else
				out ..= " " .. w
			end
			last_short = short
		end
	end
	-- "The vehicle is" + "a 2019 Bravado Buffalo": one sentence
	out = string.gsub(out, "%s+([,%.])", "%1")
	return out
end

-- The models -------------------------------------------------------------------------

local function status_word(): string
	if pursuit ~= nil then
		return "Pursuit"
	elseif stop ~= nil then
		return "Traffic stop"
	elseif (call ~= nil and not call.offered) or active ~= nil then
		return "On a call"
	end
	return "Patrol"
end

-- A fading screen still owns its last model. Replace the radio list on
-- changes so new messages and expirations leave that snapshot intact.
local function recent_radio()
	if radio[1] ~= nil and now_s - radio[1].at >= RADIO_KEEP_S then
		radio = table.clone(radio)
		repeat
			table.remove(radio, 1)
		until radio[1] == nil or now_s - radio[1].at < RADIO_KEEP_S
	end
	return radio
end

local last_hud: any = nil

local function hud_model(slim: boolean): any
	local elapsed = on_duty_s()
	local status = status_word()
	local entries = recent_radio()
	local reading = if reader ~= nil and now_s - reader.at < (if reader.hit ~= nil then READ_HIT_S else READ_S)
		and not Dash.showing(now_s) then reader else nil -- (the dash units show the reads when they're up)
	local prev = last_hud
	if prev ~= nil and prev.elapsed == elapsed and prev.status == status and prev.agency == agency
		and prev.lights == lights and prev.siren == siren and prev.slim == slim
		and prev.points == career_points and prev.radio == entries and prev.reading == reading then
		return prev
	end

	local rank = nil
	if career_points ~= nil then
		local name, frac, nxt, to_next = rank_of(career_points)
		rank = { name = name, frac = frac, next = nxt, to_next = to_next }
	end
	local parts = { status }
	if agency ~= "" then
		table.insert(parts, agency)
	end
	local t = duty_time(elapsed)
	if t ~= "" then
		table.insert(parts, t)
	end
	-- the plate reader: the plate it read last, and what a hit is
	local read: string? = nil
	if reading ~= nil then
		read = "Reader " .. reading.plate .. (if reading.hit ~= nil then ": " .. reading.hit else "")
		table.insert(parts, read)
	end
	last_hud = {
		elapsed = elapsed, points = career_points, reading = reading,
		callsign = CALLSIGN, status = status, agency = agency, time = t, line2 = table.concat(parts, "  ·  "),
		lights = lights, siren = siren, rank = rank, radio = entries, slim = slim, reader = read,
	}
	return last_hud
end

-- What the checks found out, kept on the person (people[who].checks[key] =
-- {chip, tag, tone}): on their tag while you talk, on the stop screen after,
-- and on the More page's rows. chip: the words on the tag; tag: the row's
-- label; tone: "ok", "warn" or "bad".
local CHECK_ORDER = { "warrant", "licence", "plate", "breath", "frisk", "search" }
local function set_check(who: string?, key: string, chip: string, tag: string, tone: string)
	if who == nil then
		return
	end
	local p = person(who)
	p.checks = p.checks or {}
	p.checks[key] = { chip = chip, tag = tag, tone = tone }
end

-- Who a result is about: the stop's driver for the car's checks, else the
-- person last talked to.
local function check_subject(title: string): string?
	if stop ~= nil and (title == "Breath test" or title == "Car search" or title == "Licence" or title == "Plate check") then
		return stop.driver
	end
	return if talk ~= nil then talk.who else last_who
end

-- A result's notice (police.notify, an answer): kept as a check. Returns the
-- person it's about when it's a check's result.
local function note_check(title: string, body: string, short: string?): string?
	local who = check_subject(title)
	if who == nil then
		return nil
	end
	if title == "Breath test" then
		local reading = if short ~= nil then string.match(short, "^(%d+%.%d%d)") else nil
		if reading ~= nil then
			local over = string.find(short :: string, "OVER", 1, true) ~= nil
			local n = tonumber(reading) or 0
			set_check(who, "breath", "Breath " .. reading .. (if over then " over" else ""), reading,
				if over then "bad" elseif n > 0 then "warn" else "ok")
			return who
		elseif string.find(body, "not blowing", 1, true) ~= nil then
			set_check(who, "breath", "Breath refused", "REFUSED", "warn")
			return who
		end
	elseif title == "Car search" then
		local done = string.match(body, "^Search done%. (.*)$")
		if done ~= nil then
			local found = string.match(done, "^Found ([^.]+)%.")
			if found ~= nil then
				local n = if short ~= nil then string.match(short, "^(%d+) found") else nil
				set_check(who, "search", "Search: " .. found, (n or "") .. (if n ~= nil then " FOUND" else "FOUND"), "bad")
			else
				set_check(who, "search", "Search: nothing", "NOTHING", "ok")
			end
			return who
		elseif short ~= nil and string.sub(short, 1, 6) == "Found:" then
			local items = string.match(body, ": found ([^.]+)%.")
			set_check(who, "search", "Search: " .. (items or "found"), "FOUND", "bad")
			return who
		elseif string.find(body, "consent", 1, true) ~= nil or string.find(body, "They refused", 1, true) ~= nil then
			local p = person(who)
			if p.checks == nil or p.checks.search == nil then
				set_check(who, "search", "Search refused", "REFUSED", "warn")
			end
			return who
		end
	elseif title == "Frisk" then
		if string.sub(body, 1, 7) == "Nothing" then
			set_check(who, "frisk", "Frisk: nothing", "NOTHING", "ok")
		else
			local found = string.match(body, "^Found ([^.]+)%.")
			if found ~= nil then
				local charged = string.find(body, "Charge:", 1, true) ~= nil
				set_check(who, "frisk", "Frisk: " .. found, "FOUND", if charged then "bad" else "warn")
			end
		end
		return who
	elseif title == "Licence" then
		local status = string.match(body, "Licence: (%a+)%.")
		if status == "valid" or status == "expired" or status == "suspended" then
			person(who).licence = status
			return who
		end
	elseif title == "Plate check" then
		if string.find(body, "Reported stolen", 1, true) ~= nil then
			set_check(who, "plate", "Plate reported stolen", "STOLEN", "bad")
		elseif string.find(body, "No reports", 1, true) ~= nil then
			set_check(who, "plate", "Plate clear", "CLEAR", "ok")
		end
		return who
	elseif title == "ID" then
		local born = string.match(body, "born (%d+/%d+/%d+)")
		if born ~= nil then
			person(who).born = born
		end
		if string.find(body, "WANTED", 1, true) ~= nil then
			person(who).warrant = true
		elseif string.find(body, "No warrants", 1, true) ~= nil then
			person(who).warrant = false
		end
		return who
	end
	return nil
end

-- A person's checks in order, leaving out those `skip` shows (rows on the More page).
local function checks_of(who: string?, skip: { [string]: boolean }?): { any }
	local out = {}
	if who == nil then
		return out
	end
	local p = person(who)
	local c = p.checks or {}
	for _, key in CHECK_ORDER do
		if skip == nil or not skip[key] then
			if key == "warrant" then
				if p.warrant == true then
					table.insert(out, { text = "Warrant", tone = "bad" })
				elseif p.warrant == false then
					table.insert(out, { text = "No warrants", tone = "ok" })
				end
			elseif key == "licence" and p.licence ~= nil then
				local ok = p.licence == "valid"
				table.insert(out, { text = "Licence " .. p.licence, tone = if ok then "ok" elseif p.licence == "expired" then "warn" else "bad" })
			elseif c[key] ~= nil then
				table.insert(out, { text = c[key].chip, tone = c[key].tone })
			end
		end
	end
	return out
end

-- The tag a check's row carries once done (the More page): its result.
local function row_result(p: any, key: string): any
	if key == "licence" and p.licence ~= nil then
		local ok = p.licence == "valid"
		return { tag = string.upper(p.licence), tone = if ok then "ok" elseif p.licence == "expired" then "warn" else "bad" }
	end
	local c = p.checks and p.checks[key]
	if c ~= nil then
		return { tag = c.tag, tone = c.tone }
	end
	return nil
end

local function talk_model(): any
	local t = talk
	local p = person(t.who)
	local facts = {}
	if p.age ~= nil then
		table.insert(facts, tostring(p.age))
	end
	if p.born ~= nil then
		table.insert(facts, "Born " .. p.born)
	end
	local notes = {}
	if p.cuffed then
		table.insert(notes, { text = "In cuffs", warn = true })
	end
	if p.signs ~= nil then
		table.insert(notes, { text = p.signs, warn = true })
	end
	for _, n in Convo.notes(t.who) do
		if #notes < 4 then
			table.insert(notes, n) -- their mood, and what they've let slip
		end
	end
	local rows = {}
	local on_rows: { [string]: boolean } = {} -- checks whose result a row shows
	local back = "Close" -- D-pad left closes the list; the stop goes on (Let them go ends it)
	if t.open then
		for _, r in t.rows do
			local key = r.key
			local group = r.group or (if r.custom then "ORDER" elseif r.scene and GROUP[key] == nil then "ASK" else GROUP[key] or "ASK")
			local done = if r.done ~= nil then r.done else ASKED[key] == true and p.asked[key] == true
			local result = if GROUP[key] == "CHECK" then row_result(p, key) else nil
			if result ~= nil then
				on_rows[key] = true
			end
			if key == "c_talk" or key == "fine" then
				back = "Back"
			end
			table.insert(rows, { group = group, words = r.words, done = done, result = result })
		end
	end
	-- What's being said now (subtitles.luau), else the last answer.
	local said = Subtitles.current()
	local sub = if said ~= nil then said else t.subtitle
	-- An exchange being said: the list is away and the keys skip.
	local keys = if not t.open then {} elseif #rows == 0 then
		{ { { "btn_dpad_right" }, "Skip" }, { { "btn_dpad_left" }, "Skip all" } }
		else { { { "btn_dpad_down" }, "Pick" }, { { "btn_dpad_right" }, "Say" }, { { "btn_dpad_left" }, back } }
	local x, y, z = coords(t.who)
	local at = if x ~= nil then on_screen(x, y, (z :: number) + 0.9) else nil
	return {
		title = t.title, name = p.name or t.fallback, facts = if #facts > 0 then table.concat(facts, "  ·  ") else nil,
		notes = notes, rows = rows, hl = t.hl, subtitle = sub, at = at, alert = p.signs ~= nil or p.warrant == true,
		keys = keys, checks = checks_of(t.who, on_rows),
		hud = if STYLE == "bodycam" then hud_model(true) else nil, -- its REC stamp stays while you talk
	}
end

local function stop_model(): any
	local s = stop
	local card = nil
	if s.card ~= nil and now_s < s.card_until then
		card = s.card
	end
	return { step = s.step, plate = s.plate, dist = metres(dist(me(), s.car)), card = card, checks = checks_of(s.driver, nil) }
end

local function pursuit_model(): any
	local q = pursuit
	local d = dist(me(), q.car)
	local x, y, z = coords(q.car)
	local secs = math.floor(now_s - q.since)
	return {
		time = string.format("%02d:%02d", secs // 60, secs % 60), car = q.model or "Vehicle", plate = q.plate, dist = d,
		lost_at = LOST_AT_M, at = if x ~= nil then on_screen(x, y, (z :: number) + 1.3) else nil, radio = recent_radio(),
	}
end

local function active_model(): any
	local a = active
	local d = nil
	if a.x ~= nil then
		local mx, my, mz = coords(me())
		if mx ~= nil then
			d = math.sqrt((mx - a.x) ^ 2 + ((my :: number) - a.y) ^ 2 + ((mz :: number) - a.z) ^ 2)
		end
	end
	local secs = math.max(0, math.floor(now_s - a.since))
	local clues = {}
	for _, text in a.clues do
		local at = a.clue_at[text] or now_s
		local found = math.max(0, math.floor(at - a.since))
		table.insert(clues, { text = text, at = string.format("%d:%02d", found // 60, found % 60), age = now_s - at })
	end
	return {
		id = a.id, code = a.code, title = a.title, text = a.text, step = a.step, todo = a.todo, who = a.who, clues = clues,
		found = a.found, away = a.away, dist = if a.step == "route" then metres(d) else nil,
		time = string.format("%d:%02d", secs // 60, secs % 60), stage_s = now_s - a.step_at, todo_s = now_s - a.todo_at,
	}
end

local function call_model(): any
	local c = call
	local d = nil
	if c.x ~= nil then
		local mx, my, mz = coords(me())
		if mx ~= nil then
			d = math.sqrt((mx - c.x) ^ 2 + ((my :: number) - c.y) ^ 2 + ((mz :: number) - c.z) ^ 2)
		end
	end
	return {
		code = c.code, title = c.title, text = c.text, dist = metres(d), offered = c.offered,
		left = math.max(0, c.until_s - now_s), total = c.total, tags = c.tags, answer_key = c.answer_key,
	}
end

-- Drawing ---------------------------------------------------------------------------

-- The screen for what's going on, and whether lines and notices may show
-- with it (false when one has the whole screen or the bottom of it: the
-- police computer, the talk list, the radio panel, the shift report).
local function pick(): (string?, boolean)
	if shift ~= nil and not shift_focus then
		return "shift", false -- not taking the controls (you were driving)
	end
	if UI.busy() or (talk ~= nil and talk.open) then
		return nil, false -- the police computer, the shift report or the talk list has the screen
	end
	if not on_duty then
		return nil, true
	end
	if radio_panel_open then
		return "panel", false -- the radio panel draws its page over the HUD
	end
	if pursuit ~= nil then
		return "pursuit", true
	end
	if talk ~= nil and (now_s < talk.park_until or (talk.park_until > 0 and Subtitles.busy())) then
		return "parked", false -- between a question and the list coming back: their answer
	end
	if call ~= nil and call.offered then
		return "call", true
	end
	if stop ~= nil then
		return "stop", true
	end
	if call ~= nil then
		return "call", true
	end
	if active ~= nil then
		return "active", true
	end
	return "idle", true
end

-- Each screen: `build` its model now, `paint` a model (a screen that's going
-- is painted from its last one: what it showed is gone by then), and `slide`,
-- where it comes in from (dx, dy). The panels and the bodycam keep the duty
-- HUD beside a call and give a pursuit your callsign; with your call the HUD
-- is slim (the panel takes the room the radio log had: the letters a frame).
local SCREEN: { [string]: { build: () -> any, paint: (any) -> (), slide: { number }, still: boolean? } } = {
	shift = {
		slide = { 0, 12 },
		build = function() return shift end,
		paint = function(m: any) Screens.shift(L, m) end,
	},
	panel = {
		slide = { 0, 0 },
		build = function() return hud_model(true) end,
		paint = function(m: any) Screens.hud(L, m) end,
	},
	pursuit = {
		slide = { 0, -12 },
		build = function() return { pursuit_model(), if L.style ~= "lightbar" then hud_model(true) else nil } end,
		paint = function(m: any) Screens.pursuit(L, m[1], m[2]) end,
	},
	parked = {
		slide = { 0, 0 },
		still = true, -- it follows the talk list, which shows the same: no coming in

		build = function() return talk_model() end,
		paint = function(m: any) Screens.talk(L, m) end,
	},
	call = {
		slide = { 0, -14 },
		build = function() return { call_model(), if L.style ~= "lightbar" then hud_model(true) else nil } end,
		paint = function(m: any)
			if m[2] ~= nil then
				Screens.hud(L, m[2])
			end
			Screens.call(L, m[1])
		end,
	},
	stop = {
		slide = { 0, 10 },
		build = function() return { stop_model(), hud_model(true) } end,
		paint = function(m: any) Screens.stop(L, m[1], m[2]) end,
	},
	active = {
		slide = { 26, 0 },
		build = function() return { active_model(), hud_model(true) } end,
		paint = function(m: any)
			Screens.hud(L, m[2])
			Screens.active_call(L, m[1])
		end,
	},
	idle = {
		slide = { 0, 0 },
		build = function() return hud_model(false) end,
		paint = function(m: any) Screens.hud(L, m) end,
	},
}

-- Screens come in and go with a fade and a short slide (nothing snaps), one
-- after the other: the old one goes over OUT_S, then the new one comes over
-- IN_S, never both in one frame (the game draws only so many pieces). Your
-- callsign stays put through it (screens.luau draws it with the fx at rest).
-- Under the police computer or the talk list nothing lingers: a straight cut.
local IN_S, OUT_S = 0.22, 0.13
local scr = { key = nil :: string?, model = nil :: any, a = 0.0 }
local gone = { key = nil :: string?, model = nil :: any, a = 0.0 }

local function draw_screen(dt: number): boolean
	local key, free = pick()
	L.fx_set(1)
	if key ~= scr.key then
		-- the radio panel's page comes in by itself (radiopanel.luau): what was up makes way at once
		if scr.key ~= nil and key ~= nil and key ~= "panel" and scr.model ~= nil and scr.a > 0 then
			gone.key, gone.model, gone.a = scr.key, scr.model, scr.a
		else
			gone.key, gone.model = nil, nil
		end
		scr.key, scr.model, scr.a = key, nil, if key ~= nil and SCREEN[key].still then 1 else 0
	end
	local going = gone.key
	if going ~= nil then
		gone.a -= dt / OUT_S
		if gone.a > 0 then
			local slide = SCREEN[going].slide
			local out = (1 - gone.a) * 0.5
			L.fx_set(gone.a, slide[1] * out, slide[2] * out)
			SCREEN[going].paint(gone.model)
			L.fx_set(1)
			return free
		end
		gone.key, gone.model = nil, nil
	end
	if key ~= nil then
		local screen = SCREEN[key]
		scr.a = math.min(1, scr.a + dt / IN_S)
		scr.model = screen.build()
		if scr.a < 1 then
			local e = Look.ease(scr.a)
			L.fx_set(e, screen.slide[1] * (1 - e), screen.slide[2] * (1 - e))
		end
		screen.paint(scr.model)
		L.fx_set(1)
	end
	return free
end

-- How far in or out an item is: up over 0.2 s, down over its last 0.4 s.
local function shown(e: any): number
	return math.clamp(e.age / 0.2, 0, 1) * math.clamp(e.left / 0.4, 0, 1)
end

-- Lines and notices over the screen (Screens.notes): each takes the pieces the
-- screen left this frame, and counts down only once it's drawn.
local function draw_notes(dt: number)
	local c = cards[1]
	if #lines == 0 and c == nil and big == nil then
		return
	end
	local m: any = { lines = {} }
	for _, l in lines do
		table.insert(m.lines, { text = l.text, a = shown(l), stamp = l.stamp })
	end
	if c ~= nil then
		m.card = { title = c.title, body = c.body, a = shown(c) }
	end
	if big ~= nil then
		m.big = { title = big.title, body = big.body, a = shown(big) }
	end
	local drew_big, drew_card, drew_lines = Screens.notes(L, m)
	if big ~= nil and drew_big then
		big.age += dt
		big.left -= dt
		if big.left <= 0 then
			big = nil
		end
	end
	if c ~= nil and drew_card then
		c.age += dt
		c.left -= dt
		if #cards > 1 then
			c.left = math.min(c.left, CARD_WAITING_S - c.age)
		end
		if c.left <= 0 then
			table.remove(cards, 1)
		end
	end
	for i = #lines, math.max(1, #lines - drew_lines + 1), -1 do
		local l = lines[i]
		l.age += dt
		l.left -= dt
		if l.left <= 0 then
			table.remove(lines, i)
		end
	end
end

-- A HUD function that fails is switched off for good by the kit (live 2026-12-16:
-- one "not enough memory" in a busy chase and viDuty's screens were gone for the
-- shift). So viDuty's HUD functions catch their own failures: that frame is lost,
-- the failure is logged (a few times), the screens go on.
local hud_fails = 0
local function guarded(name: string, fn: (number) -> ()): (number) -> ()
	local key = "ui draw " .. name -- (a piece of viduty.luau's cost lines)
	return function(dt: number)
		local t0 = Prof.now()
		local ok, err = pcall(fn, dt)
		Prof.span(key, t0)
		if not ok then
			hud_fails += 1
			if hud_fails <= 5 or hud_fails % 100 == 0 then
				pcall(function() -- out of memory, the log line may fail too
					log(string.format("ui: a %s frame failed (%d so far): %s", name, hud_fails, tostring(err)))
				end)
			end
		end
	end
end

local function draw_hud(dt: number)
	if L == nil then
		return
	end
	local free = draw_screen(dt)
	local said = Subtitles.current()
	local talk_up = talk ~= nil and (talk.open or now_s < talk.park_until or (talk.park_until > 0 and said ~= nil))
	if said ~= nil and not talk_up and not radio_panel_open then
		Screens.subtitle(L, said) -- someone speaks with no talk screen up (a driver at their window)
	end
	if free and said == nil then
		draw_notes(dt) -- tips and cards wait while someone speaks: one thing at a time at the bottom
	end
	if free then
		L.fx_set(1)
		Dash.draw(L, now_s) -- the radar and plate reader, in the pieces left (words first to go)
	end
end

-- The talk screen: takes the controls while it's open.
local talk_screen: any = { blur = false }
function talk_screen.update(_self: any, _dt: number): boolean
	local t = talk
	if t == nil or not t.open then
		return false
	end
	local I = UI.input
	local n = #t.rows
	if n > 0 then
		if I.pressed("up") then
			t.hl = if t.hl <= 1 then n else t.hl - 1
		elseif I.pressed("down") then
			t.hl = if t.hl >= n then 1 else t.hl + 1
		end
		-- A or D-pad right says the row; B or D-pad left goes back (or ends the talk).
		if I.pressed("accept") or I.pressed("right") then
			table.insert(talk_actions, { "pick", t.hl })
		elseif I.pressed("back") or I.pressed("left") then
			table.insert(talk_actions, { "back" })
		end
	else
		-- No rows: an exchange is being said. A or right skips a line, B or left the rest.
		if I.pressed("accept") or I.pressed("right") then
			table.insert(talk_actions, { "skip" })
		elseif I.pressed("back") or I.pressed("left") then
			table.insert(talk_actions, { "skip_all" })
		end
	end
	return true
end
function talk_screen.draw(_self: any, _top: boolean)
	if talk ~= nil and talk.open and L ~= nil then
		Screens.talk(L, talk_model())
	end
end

-- The shift report: takes the controls until A or B.
local shift_screen: any = { blur = true }
function shift_screen.update(_self: any, _dt: number): boolean
	if shift == nil then
		return false
	end
	local I = UI.input
	if I.pressed("accept") or I.pressed("back") then
		log("ui: shift report closed")
		return false
	end
	return true
end
function shift_screen.draw(_self: any, _top: boolean)
	if shift ~= nil and L ~= nil then
		Screens.shift(L, shift)
	end
end
function shift_screen._closed(_self: any)
	shift = nil
	shift_focus = false
end

-- Every game tick ---------------------------------------------------------------------

local function frame()
	if hud_handle ~= nil and hud_handle.on == false then
		-- switched off by the kit anyway (a failure it caught first): back on
		hud_handle.on = true
		log("ui: the kit had switched viDuty's screens off; back on")
	end
	local ok_s, st = pcall(vise_.stats)
	local t = if ok_s and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms / 1000 else now_s + 1 / 30
	local dt = if last_s ~= nil then math.clamp(t - (last_s :: number), 0, 0.25) else 1 / 30
	last_s = t
	now_s = t
	if pace.told < 20 then
		local okf, f = call_native("0x030EFF3E882056A7", "->i32") -- MISC::GET_FRAME_COUNT, by hash as the kit sends it
		local ticks = if ok_s and type(st) == "table" and type(st.ticks) == "number" then st.ticks else nil
		if okf and type(f) == "number" and ticks ~= nil then
			if pace.at < 0 then
				pace.at, pace.frame, pace.ticks = now_s, f, ticks
			elseif now_s - pace.at >= 30 then
				local secs = now_s - pace.at
				local frames, n = f - pace.frame, ticks - pace.ticks
				log(string.format("ui: pace: %d game frames and %d script ticks in %.0f s (%.1f fps, %.1f ticks a second; %d frames had no tick)",
					frames, n, secs, frames / secs, n / secs, math.max(0, frames - n)))
				pace.at, pace.frame, pace.ticks, pace.told = now_s, f, ticks, pace.told + 1
			end
		end
	end
	if L == nil then
		return
	end
	L.t += dt
	-- the lights and siren of the car you're in, a few times a second
	if on_duty and now_s - lights_s >= LIGHTS_EVERY_S then
		lights_s = now_s
		local car = my_car(me())
		if car ~= nil then
			local ok_l, on = call_native("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", car)
			lights = ok_l and on == true
			siren = Util.siren_heard(call_native, car, lights)
		else
			lights, siren = false, false
		end
	end
	if call ~= nil and now_s >= call.until_s then
		call = nil
	end
	if pursuit ~= nil and not valid(pursuit.car) then
		pursuit = nil
	end
	if stop ~= nil and not valid(stop.car) then
		stop = nil
	end
	if talk ~= nil and not talk.open and now_s >= talk.park_until then
		talk = nil
	end
	if shift ~= nil and not shift_focus and shift.pending then
		-- The report: it takes the controls unless you're driving.
		shift.pending = false
		local car = my_car(me())
		local driving = false
		if car ~= nil then
			local ok_v, speed = call_native("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
			driving = ok_v and type(speed) == "number" and speed > DRIVING_MPS
		end
		if driving then
			shift.until_s = now_s + 20
			log("ui: shift report shown (you're driving: it doesn't take the controls)")
		else
			shift_focus = true
			UI.focus(shift_screen)
			log("ui: shift report shown")
		end
	end
	if shift ~= nil and not shift_focus and shift.until_s ~= nil and now_s >= shift.until_s then
		shift = nil
	end
	if hint_closed_at ~= nil and now_s >= hint_closed_at then
		hint_closed_at = nil
		vise_.events.emit("police.hint_closed", {})
	end
	local t_kit = Prof.now()
	local ok, why = UIKit.tick(dt)
	Prof.span("ui kit tick", t_kit)
	if not ok and not failed_draw then
		failed_draw = true
		log("ui: the kit's tick failed: " .. tostring(why))
	end
end

-- Events ---------------------------------------------------------------------------

local function on_person(p: any): string?
	if type(p) == "table" and type(p.person) == "string" then
		return Util.from_hex(p.person)
	end
	return nil
end

local function listen()
	local on = vise_.events.on_local or vise_.events.on
	on("police.duty", function(p: any)
		local was = on_duty
		on_duty = type(p) == "table" and p.on == true
		if on_duty and not was then
			-- The clock is VISE's uptime, which starts again with the game: a stored
			-- start only counts when the shift was running a moment ago (a script
			-- reload), never one left over from an earlier game.
			local stored = vise_.storage.get("ui_since")
			local stored_start = vise_.storage.get("ui_game_start")
			local t = unix()
			local started = game_started()
			local same_game = type(stored_start) == "number" and started ~= nil and math.abs(stored_start - started) < 5
			if type(stored) == "number" and t ~= nil and stored <= t and same_game then
				since_unix = stored
			else
				since_unix = t
				if since_unix ~= nil then
					vise_.storage.set("ui_since", since_unix)
					if started ~= nil then
						vise_.storage.set("ui_game_start", started)
					end
				end
			end
		elseif not on_duty and was then
			vise_.storage.remove("ui_since")
			call, stop, pursuit, active = nil, nil, nil, nil
		end
	end)
	on("police.agency", function(p: any)
		if type(p) == "table" and type(p.short) == "string" then
			agency = p.short
		end
	end)
	on("police.rank", function(p: any)
		if type(p) == "table" and type(p.points) == "number" then
			career_points = p.points
		end
	end)
	on("police.reader", function(p: any)
		Dash.reader(p, now_s)
		if type(p) ~= "table" or p.off == true or type(p.plate) ~= "string" then
			reader = nil
		elseif p.hit ~= nil or reader == nil or reader.hit == nil or now_s - reader.at >= READ_HIT_S then
			reader = { plate = p.plate, hit = if type(p.hit) == "string" then p.hit else nil, at = now_s } -- (a hit stays over later reads)
		end
	end)
	on("police.radar", function(p: any)
		Dash.radar(p, now_s)
	end)
	on("police.reader_track", function(p: any)
		Dash.track(p, now_s)
	end)
	on("police.radio_said", function(p: any)
		if not RADIO_LOG or type(p) ~= "table" or type(p.clips) ~= "table" then
			return
		end
		local words = said(p.clips)
		if words == "" then
			return
		end
		local who, from_dispatch = speaker(tostring(p.who or "dispatch"))
		radio = table.clone(radio)
		table.insert(radio, { who = who, words = words, dispatch = from_dispatch, at = now_s })
		while #radio > RADIO_LINES do
			table.remove(radio, 1)
		end
	end)
	on("police.call_screen", function(p: any)
		if type(p) ~= "table" or type(p.title) ~= "string" then
			return
		end
		local secs = if type(p.seconds) == "number" then p.seconds else CALL_SHOWN_S
		call = {
			id = p.id, code = if type(p.code) == "number" then p.code else 2, title = p.title,
			text = if type(p.text) == "string" then p.text else "", offered = p.offered == true,
			until_s = now_s + secs, total = secs, x = p.x, y = p.y, z = p.z, tags = p.tags, answer_key = p.answer_key,
		}
	end)
	on("police.call_start", function(p: any)
		if type(p) ~= "table" or type(p.title) ~= "string" then
			return
		end
		active = {
			id = p.id, code = if type(p.code) == "number" then p.code else 2, title = p.title,
			text = if type(p.text) == "string" then p.text else "",
			x = if type(p.x) == "number" then p.x else nil, y = p.y, z = p.z, since = now_s,
			step = "route", todo = "Get to the scene: follow the waypoint.", who = nil, clues = {}, found = 0, away = false,
			-- when the stage and the thing to do last changed and each clue was found: they come in over a moment
			step_at = now_s, todo_at = now_s, clue_at = {},
		}
	end)
	on("police.call_brief", function(p: any)
		local a = active
		if a == nil or type(p) ~= "table" or (p.id ~= nil and a.id ~= nil and p.id ~= a.id) then
			return
		end
		local step = if type(p.step) == "string" then p.step else a.step
		local todo = if type(p.todo) == "string" then p.todo else a.todo
		if step ~= a.step then
			a.step_at = now_s
		end
		if todo ~= a.todo then
			a.todo_at = now_s
		end
		a.step, a.todo = step, todo
		a.who = if type(p.who) == "string" then p.who else nil
		a.clues = {}
		if type(p.clues) == "table" then
			for _, text in p.clues do
				if type(text) == "string" then
					table.insert(a.clues, text)
					a.clue_at[text] = a.clue_at[text] or now_s
				end
			end
		end
		a.found = if type(p.found) == "number" then p.found else #a.clues
		a.away = p.away == true
	end)
	on("police.call_end", function(p: any)
		if active ~= nil and (type(p) ~= "table" or p.id == nil or p.id == active.id) then
			active = nil
		end
	end)
	on("police.call_offer", function(p: any)
		if type(p) == "table" and p.on == false and call ~= nil and call.offered and (p.id == nil or p.id == call.id) then
			call = nil
		end
	end)
	on("police.pulled_over", function(p: any)
		local who = on_person(p)
		if who == nil then
			return
		end
		stop = {
			driver = who, car = if type(p.car) == "string" then Util.from_hex(p.car) else nil, plate = p.plate,
			model = p.model, step = 2, card = nil, card_until = 0,
		}
		if stop.car ~= nil and type(p.model) == "string" then
			models[stop.car] = p.model
		end
	end)
	on("police.stop_over", function(_p: any)
		stop = nil
	end)
	on("police.plate_run", function(p: any)
		local who = on_person(p)
		if stop ~= nil and who == stop.driver then
			local pp = person(who)
			stop.card = {
				plate = p.plate or stop.plate, model = p.model or stop.model, owner = p.owner, stolen = p.stolen == true,
				licence = pp.licence, signs = pp.signs,
			}
			stop.card_until = now_s + CARD_S
			stop.step = math.max(stop.step, 4)
			if p.stolen == true then
				set_check(who, "plate", "Plate reported stolen", "STOLEN", "bad")
			else
				set_check(who, "plate", "Plate clear", "CLEAR", "ok")
			end
		end
	end)
	on("police.licence_run", function(p: any)
		local who = on_person(p)
		if who == nil then
			return
		end
		local pp = person(who)
		pp.licence = if type(p.status) == "string" then p.status else nil
		if type(p.signs) == "string" and p.signs ~= "" then
			pp.signs = (string.gsub(p.signs, "%.$", ""))
		end
		if stop ~= nil and who == stop.driver then
			stop.step = math.max(stop.step, 4)
			if stop.card ~= nil then
				stop.card.licence = pp.licence
				stop.card.signs = pp.signs
				stop.card_until = now_s + CARD_S
			end
		end
	end)
	on("police.id", function(p: any)
		local who = on_person(p)
		if who ~= nil and type(p.name) == "string" then
			person(who).name = p.name
		end
	end)
	on("police.charges", function(p: any)
		local who = on_person(p)
		if who ~= nil then
			local pp = person(who)
			if type(p.name) == "string" then
				pp.name = p.name
			end
			if type(p.charges) == "table" then
				pp.warrant = #p.charges > 0
			end
		end
	end)
	on("police.hold", function(p: any)
		local who = on_person(p)
		if who ~= nil then
			person(who).cuffed = true
		end
	end)
	on("police.unhold", function(p: any)
		local who = on_person(p)
		if who ~= nil then
			person(who).cuffed = nil
		end
	end)
	on("police.let_go", function(p: any)
		local who = on_person(p)
		if who ~= nil then
			people[who] = nil
		end
	end)
	on("police.pursuit", function(p: any)
		if type(p) ~= "table" then
			return
		end
		if p.on == true then
			if talk ~= nil and not talk.open then
				talk = nil -- an answer still up: the chase matters more
			end
			local car = if type(p.car) == "string" then Util.from_hex(p.car) else nil
			pursuit = {
				driver = on_person(p), car = car, plate = p.plate, since = now_s,
				model = if stop ~= nil and stop.car == car then stop.model elseif car ~= nil then models[car] else nil,
			}
		else
			pursuit = nil
		end
	end)
	on("police.radio_panel", function(p: any)
		radio_panel_open = type(p) == "table" and p.open == true
	end)
	on("police.shift_report", function(p: any)
		if type(p) ~= "table" or type(p.stats) ~= "table" then
			return
		end
		local s = p.stats
		local after = if type(s.career) == "number" then s.career else (career_points or 0)
		local gained = if type(s.points) == "number" then s.points else 0
		local before = after - gained
		local name, frac_after, nxt, to_next = rank_of(after)
		local lo = 0
		for _, r in RANKS do
			if after >= r[1] then
				lo = r[1]
			end
		end
		local _, frac_before = rank_of(math.max(before, lo))
		career_points = after
		local lines = {}
		for _, l in s.lines or {} do
			if type(l) == "table" and type(l.words) == "string" and type(l.points) == "number" then
				table.insert(lines, { words = l.words, points = l.points })
			end
		end
		shift = {
			callsign = CALLSIGN, agency = if agency ~= "" then agency else "Leonida", length = duty_length(),
			points = gained, rank = name, next = nxt, to_next = to_next, before = frac_before, after = frac_after,
			verdict = if gained >= 150 then "Good shift" elseif gained >= 50 then "Steady shift" elseif gained > 0 then "Quiet shift" else "Rough shift",
			stats = {
				{ n = s.answered or 0, label = "Calls" }, { n = s.arrests or 0, label = "Arrests" },
				{ n = s.tickets or 0, label = "Tickets" }, { n = s.stops or 0, label = "Stops" }, { n = s.booked or 0, label = "Booked" },
			},
			lines = lines, pending = true,
		}
	end)
end

-- The interface ---------------------------------------------------------------------

-- True when viDuty draws its own screens (not "classic", and the kit is there).
function Display.custom(): boolean
	return running
end

-- The classic look: the game's own cards and lists, and only the dash units
-- (the radar and plate reader) drawn here, with the kit, while they're up.
local function start_dash_only(v: any): boolean
	if not Dash.on() then
		return false
	end
	local kit, why = UIKit.load(log)
	if kit == nil then
		log("ui: the UI kit isn't there (" .. tostring(why) .. "): no radar or plate reader on screen")
		return false
	end
	local DL = Look.new(kit, "lightbar")
	local ok, h = pcall(kit.hud, guarded("radar and plate reader", function(_dt: number)
		Dash.draw(DL, now_s)
	end))
	if not ok then
		log("ui: the kit's HUD didn't take the radar and plate reader: " .. tostring(h))
		return false
	end
	local on = v.events.on_local or v.events.on
	on("police.reader", function(p: any)
		Dash.reader(p, now_s)
	end)
	on("police.radar", function(p: any)
		Dash.radar(p, now_s)
	end)
	on("police.reader_track", function(p: any)
		Dash.track(p, now_s)
	end)
	return Util.every(v.timer, 1, function()
		local ok_s, st = pcall(v.stats)
		local t = if ok_s and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms / 1000 else now_s + 1 / 30
		local dt = if last_s ~= nil then math.clamp(t - (last_s :: number), 0, 0.25) else 1 / 30
		last_s = t
		now_s = t
		DL.t += dt
		if Dash.showing(now_s) then
			UIKit.tick(dt)
		end
	end, function(n: number, e: string)
		log(string.format("ui: a radar and plate reader frame failed (%d so far): %s", n, e))
	end, "dash")
end

-- Starts it (police_duty, once, while loading). The part's vise: its bus and storage.
function Display.start(v: any, logger: (string) -> ())
	if vise_ ~= nil then
		return
	end
	vise_ = v
	log = logger
	if STYLE == "classic" then
		local dash = start_dash_only(v)
		log("ui: classic look: the game's own cards and lists" .. (if dash then "; the radar and plate reader drawn here" else ""))
		return
	end
	local kit, why = UIKit.load(logger)
	if kit == nil then
		log("ui: the UI kit isn't there (" .. tostring(why) .. "): the game's own cards and lists")
		return
	end
	UI = kit
	L = Look.new(kit, STYLE)
	local ok, h = pcall(kit.hud, guarded("screens", draw_hud))
	if not ok then
		log("ui: the kit's HUD didn't take viDuty's screens: " .. tostring(h))
		return
	end
	hud_handle = h
	listen()
	-- A frame a tick on Util.every: a frame that runs out of VISE's steps (or
	-- fails) is lost and told on the next one, and the screens go on.
	local ok_t = Util.every(v.timer, 1, frame, function(n: number, e: string)
		log(string.format("ui: a frame failed (%d so far): %s", n, e))
	end, "screens")
	local err = "no vise.timer.after"
	if not ok_t then
		log("ui: no timer for the screens (" .. tostring(err) .. "): the game's own cards and lists")
		pcall(h.remove, h)
		return
	end
	running = true
	log("ui: " .. STYLE .. " look")
end

-- police_duty asks before it shows a notice: true when a screen here shows it
-- (the call, a plate check or licence during a stop, an answer while talking).
function Display.swallow(p: any): boolean
	if not running or type(p) ~= "table" then
		return false
	end
	local take = false
	local about = if type(p.title) == "string" and type(p.body) == "string"
		then note_check(p.title, p.body, if type(p.short) == "string" then p.short else nil) else nil
	-- A breath test or search result while you talk with them (the list closed for
	-- it and comes back): said under the list, not a card that waits behind it.
	if about ~= nil and about == last_who and (p.title == "Breath test" or p.title == "Car search" or p.title == "Licence")
		and ((talk ~= nil and talk.open) or now_s - last_closed < 8) then
		Display.said(tostring(p.title), tostring(p.body))
		take = true
	end
	if p.kind == "call" and p.title == "Dispatch" then
		take = true -- the call's own screen (police.call_screen)
	elseif p.title == "Plate check" and stop ~= nil then
		take = true -- the stop's card (police.plate_run comes next)
	end
	if not take and talk ~= nil and (talk.open or now_s < talk.park_until + 1) and (p.kind == nil or p.kind == "answer") then
		Display.said(tostring(p.title or ""), tostring(p.body or ""))
		take = true
	end
	if take then
		hint_closed_at = now_s + 0.4 -- as police_duty does once a notice is up
	end
	return take
end

-- police_duty's HUD hands its lines here (hud.line): true when one of these
-- screens shows it, in the look (the game's tip box otherwise). `live`: sent
-- again and again while it holds (a distance); `secs`: how long it stays;
-- `what` "chase" is a pursuit's distance, which the pursuit screen shows.
function Display.line(text: string, live: boolean, secs: number, what: string?): boolean
	if not running then
		return false
	end
	if what == "chase" and pursuit ~= nil then
		return true
	end
	local shape = string.gsub(text, "%d+", "#")
	local left = if live then LINE_LIVE_S else secs
	for _, l in lines do
		if l.text == text or l.shape == shape or (live and l.live) then
			l.text, l.shape, l.live = text, shape, live
			l.left = if live then left else math.max(l.left, left)
			return true
		end
	end
	table.insert(lines, { text = text, shape = shape, live = live, left = left, age = 0, stamp = duty_time(on_duty_s()) }) -- the bodycam's captions show the clock
	while #lines > LINES_SHOWN do
		table.remove(lines, 1)
	end
	return true
end

-- An answer while talking goes in the subtitles: a quoted line is them
-- speaking (the quotes off), anything else (an ID, what a frisk found) is read
-- out as information under its title.
function Display.said(title: string, body: string)
	local inner = string.match(body, '^%s*"([^"]+)"%s*$')
	if inner ~= nil then
		Subtitles.say({ { who = title, text = inner, kind = "them" } }, nil)
	else
		Subtitles.info(title, body)
	end
	if talk ~= nil then
		talk.subtitle = nil
		talk.park_until = math.max(talk.park_until, now_s + 2.5)
	end
end

-- The classic look (no screens of ours): police_talk hands results here for the
-- person its list is on, and shows a check row's result in the game's list.
function Display.note_result(who: string, title: string, body: string, short: string?)
	local was = last_who
	last_who = who
	pcall(note_check, title, body, short)
	last_who = was
end
function Display.row_result(who: string, key: string): any
	local p = people[who]
	if p == nil or GROUP[key] ~= "CHECK" then
		return nil
	end
	return row_result(p, key)
end

-- And its notices (hud.notice): `what` is the Hud.STYLE key, `secs` how long
-- it stays. Going on or off duty and a booking are big; an answer while
-- talking is their subtitle; the rest are cards, one up at a time.
function Display.notice(what: string, title: string, body: string, secs: number): boolean
	if not running then
		return false
	end
	if what == "duty" or what == "report" then
		table.clear(lines) -- old news
		table.clear(cards)
	end
	local about = if what == "answer" then note_check(title, body, nil) else nil
	-- an answer while talking, or a check's result just after the list closed for it (it comes back once it's read)
	if what == "answer" and ((talk ~= nil and (talk.open or now_s < talk.park_until + 1))
		or (about ~= nil and about == last_who and now_s - last_closed < 8)) then
		Display.said(title, body)
		return true
	end
	if what == "duty" or what == "report" or what == "booked" then
		big = { title = title, body = body, left = secs, age = 0 }
		return true
	end
	table.insert(cards, { title = title, body = body, left = secs, age = 0 })
	while #cards > 1 + CARDS_WAITING do
		table.remove(cards, 2)
	end
	return true
end

-- The shift report is shown here (police_duty leaves it out of its notice).
function Display.shows_shift(): boolean
	return running and shift ~= nil
end

-- The talk list (police_talk): open on `who` with rows {key, words, custom?, scene?},
-- `hl` the highlighted row (1-based), `title` its heading; `driver` for the fallback name.
function Display.talk_open(who: string, rows: { any }, hl: number, title: string, fallback: string): boolean
	if not running then
		return false
	end
	local was = talk
	last_who = who
	talk = {
		who = who, rows = rows, hl = math.clamp(hl, 1, math.max(1, #rows)), title = title, fallback = fallback, open = true,
		park_until = 0, subtitle = if was ~= nil and was.who == who then was.subtitle else nil,
	}
	table.clear(talk_actions)
	UI.focus(talk_screen)
	return true
end

-- The list closes: `park` keeps the person's tag and their answer up a moment
-- (a question asked: the list comes back).
function Display.talk_close(park: boolean)
	if talk == nil then
		return
	end
	talk.open = false
	last_closed = now_s
	talk.park_until = if park then now_s + PARK_S else 0
	if not park then
		talk.subtitle = nil
	end
	table.clear(talk_actions)
	if UI ~= nil then
		UI.unfocus(talk_screen)
	end
end

-- What was pressed on the talk list since the last call: "pick", row / "back" / nil.
function Display.talk_take(): (string?, number?)
	local a = table.remove(talk_actions, 1)
	if a == nil then
		return nil, nil
	end
	return a[1], a[2]
end

-- A row picked on someone: it shows as asked from now on.
function Display.asked(who: string, key: string)
	if ASKED[key] then
		person(who).asked[key] = true
	end
	if stop ~= nil and who == stop.driver then
		stop.step = math.max(stop.step, 3)
	end
end

return Display
