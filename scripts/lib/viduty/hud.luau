-- viDuty: the game's notices, hint box and status text (bottom right), for one
-- script (require("viduty/hud"); Hud.new(call, log, vise)). Only police_duty
-- shows them: other scripts ask it to with the events police.notify (a
-- message; Hud.STYLE says which shows as what) and police.line (a line on
-- what's going on and what to press: hud.line).
--
-- STYLE RULES for everything viDuty puts on screen (every part):
--  1. One place per kind, always the same: "big" = going on/off duty and a
--     booking sheet; "card" = a Dispatch call or a unit (its name, two short
--     lines of ~22 characters; the words go in the tip box); the tip box =
--     lines (police.line) and answers (ID, licence, plate...); the hint box
--     (dims the game, needs a press) = the shift report only. Things you do
--     at a place are world prompts (prompts.luau); choices are lists
--     (listmenu.luau: the talk list, the radio menu); where things are is the
--     map (map.luau, police.map.*), not words.
--  2. Short: a line says one thing, at most ~15 words: what happened, then
--     what you can do. A second "or press ... to ..." belongs in a list.
--  3. Keys: always written "{controller|keyboard}", e.g. "{tap D-pad down|T}";
--     hud shows the one for the device in use (a controller VISE can't read,
--     a DualSense, counts as one once no key has been down for 20 s). Name
--     only presses the player's device can make.
--  4. Who's talking: "Dispatch: ..." for the radio, "You: ..." for your own
--     words, plain text for what you see. Sentence case, a full stop at the end.
--  5. Changing numbers (a distance) are live lines (police.line {live}):
--     hud lets a readout change at most every READOUT_MS, so it can be read.
--  6. Timing is hud's: a line stays by its length (Answers stay, in the
--     settings, scales it); a line stays at least MIN_MS before another
--     takes its place, and up to QUEUE lines wait their turn (older ones are
--     dropped), so quick lines aren't lost and nothing stacks.
--  7. Nothing twice: the same line again changes nothing; a line a list or
--     prompt already shows (its words on the button) isn't said as well.
--
-- Going on or off duty shows the game's hint box until you press its accept
-- control (A / Cross; Enter on a keyboard), switch again, or the game
-- clears it. With the box up only INPUT_FEED_MESSAGE_ACCEPT reads A for
-- scripts. Needs VISE::_SHOW_HINT with 0 seconds = until cleared; without
-- it the status text says it instead.
local Settings = require("viduty/settings")
local Controls = require("viduty/controls")
-- viDuty's own screens (settings.luau ui_style "lightbar" or "panels") show the
-- lines and notices themselves, in their look; "classic" leaves them to the game.
local Display = require("viduty/display")

local Hud = {}

-- What closes the hint box: the game's accept control for feed messages, as
-- the game maps it (A on Xbox, Cross on PlayStation). The only input action
-- that still reads while the box is up. Its action is the joaat hash of the
-- name, which is in the exe's table of input actions.
local PLAYER_CONTROL = 0 -- PAD control index for the player's controls
local ACCEPT_ACTION = vise.joaat("INPUT_FEED_MESSAGE_ACCEPT") -- 0x79767699
Hud.ACCEPT_TOKEN = "~INPUT_FEED_MESSAGE_ACCEPT~" -- the game draws this as the button
local DISMISS_KEY = "ENTER" -- keyboard fallback, not shown in the box (Backspace is B: reload, melee)
local NOTICE_MS = 3000 -- how long a status text line stays
local HINT_UNTIL_CLEARED = 0 -- VISE::_SHOW_HINT seconds: stay up until cleared
local HINT_TYPE = 7 -- the game's HUD message type for its hint box
-- Game text: the HUD reads a game string object whose flags byte is at 0x14
-- (zero: the characters are stored in the object) and whose characters start
-- at 0x28. HUD::_BUSYSPINNER_SET_TEXT reads nothing else and copies the text.
local GAME_TEXT_CHARS = 0x28

-- Which of the game's notices says what, through VISE's game UI
-- (vise.gameui.notice): "big" a headline with a line under it, top centre;
-- "card" a titled card, upper right, two short lines (the game cuts the rest
-- off: hud.notice's `short`); "tip" a small box of text at the left
-- edge; "toast" one small line at the right; "banner" a short label at the
-- top; "hint" the box over the lower third that dims the game and stays
-- until it's closed. On a VISE without the game UI everything is "hint".
Hud.STYLE = {
	duty = "big", -- going on or off duty
	call = "card", -- a Dispatch call
	answer = "tip", -- what you asked for: ID, frisk, licence, plate check
	booked = "big", -- a booking sheet
	report = "hint", -- going off duty with a shift report: long text
	profile = "tip", -- your Police Profile moved (profile.luau): the game draws it, its icons in the text
}
-- How long each kind stays, in seconds (the ones viDuty shows: settings.luau).
local SECONDS = { big = Settings.notice_big_s, card = Settings.notice_card_s, tip = Settings.notice_tip_s, toast = 6, banner = 5 }

-- Lines (hud.line) go in the tip box, which holds one text at a time: the
-- game keeps a second one waiting until the first has had its time, so a
-- newer line takes the older one down first.
local TIP_TYPE = 4 -- the game's HUD message type for the tip box
local LINE_MIN_S, LINE_MAX_S = 5, 12 -- a line stays by its length, between these (over READOUT_MS)
local READ_WPS = 3.5 -- words read a second, after...
local SEE_S = 2 -- ...this long to notice it
local LIVE_S = 30 -- a live line, for as long as it keeps being sent
local LIVE_MS = 1500 -- a live line not sent for this long comes down
local ANSWER_MS = 4000 -- an answer keeps the tip box this long before a line takes it
local READOUT_MS = 4000 -- a line that only changed its numbers waits this long
local MIN_MS = 2500 -- any line stays at least this long before another takes its place
local QUEUE = 3 -- lines waiting their turn; more and the oldest is dropped
local STALE_MS = 10000 -- a line that waited this long is old news: dropped
local LONG_WORDS = 22 -- a longer line is logged once (style rule 2)
local TEXT_MAX = 255 -- bytes of text the game UI takes
-- Seen down, these say which device is in use: the keyboard, the controller.
-- VISE reads XInput controllers only: one the game reads another way (a
-- DualSense through SDL, live 2026-12-10) shows nothing, so no key seen for
-- QUIET_MS is a controller too. F8 is no sign: a controller player goes on
-- duty with it.
local QUIET_MS = 20000
local KEYS = { "W", "A", "S", "D", "SHIFT", "SPACE", "T" }
local BUTTONS = { "A", "B", "X", "Y", "LB", "RB", "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT" }
local AXES = { "LX", "LY", "RX", "RY", "LT", "RT" }

-- Whether this VISE has the game's notices. `v` is the script's vise.
local function has_notices(v: any): boolean
	local g = v.gameui
	return type(g) == "table" and type(g.notice) == "function" and type(g.available) == "function"
		and g.available() == true
end

-- Whether `what` (a Hud.STYLE key) shows as a notice that needs no closing
-- and leaves the controls alone. `v` is the script's vise.
function Hud.free(v: any, what: string): boolean
	local kind = Hud.STYLE[what]
	return kind ~= nil and kind ~= "hint" and has_notices(v)
end

-- A line names a key as "{controller|keyboard}". This leaves the one for the
-- device in use (`pad`), or both, "controller (keyboard)", when that isn't
-- known.
function Hud.keys(text: string, pad: boolean?): string
	pad = Controls.pad(pad)
	local to = if pad == nil then "%1 (%2)" elseif pad then "%1" else "%2"
	return (string.gsub(text, "{([^{|}]*)|([^{}]*)}", to))
end

-- A line with its numbers left out: two lines with the same shape differ in
-- their numbers only (a distance counting down).
local function shape(text: string): string
	return (string.gsub(text, "%d+", "#"))
end

local function word_count(text: string): number
	local _, n = string.gsub(text, "%S+", "")
	return n
end

-- How long a line stays, in seconds: by its length, scaled by the "Answers
-- stay" setting (10 s is normal).
function Hud.read_s(text: string): number
	local scale = (Settings.notice_tip_s or 10) / 10
	local s = (SEE_S + word_count(text) / READ_WPS) * scale
	return math.clamp(math.floor(s + 0.5), LINE_MIN_S, math.max(LINE_MAX_S, LINE_MAX_S * scale))
end

-- A game string object holding `text` (see GAME_TEXT_CHARS).
function Hud.game_text(text: string): buffer
	local b = buffer.create(GAME_TEXT_CHARS + #text + 1) -- zero-filled
	buffer.writestring(b, GAME_TEXT_CHARS, text)
	return b
end

-- Text for VISE natives: UTF-8 ending in a zero byte.
function Hud.c_text(text: string): buffer
	local b = buffer.create(#text + 1) -- zero-filled
	buffer.writestring(b, 0, text)
	return b
end

type Call = (name: string, sig: string, ...any) -> (boolean, any)

-- `v` is the script's own vise (so a test's fake game reaches this module too).
function Hud.new(call: Call, log: (string) -> (), v: any)
	local vise = v
	-- Time left on our notice, in ms; 0 when we are not showing one.
	local notice_left = 0
	-- Our hint box: the game's message id (0: none).
	local hint_id = 0
	-- Whether the accept control was down at the last tick while the box was up;
	-- nil until the first look, so a button already held when the box appears
	-- doesn't close it.
	local accept_down: boolean? = nil
	local hint_missing = false -- this VISE can't show the hint box
	local notice_why: string? = nil -- why the last notice failed (logged once per reason)
	-- The tip that is up: its game message id (0: none), the line it shows
	-- ("" for an answer), ms until the game takes it off, ms it has been up,
	-- and for a live line the ms until it comes down unless sent again.
	local tip_id, tip_text, tip_left, tip_age, tip_live = 0, "", 0, 0, 0
	-- Lines waiting to go up, oldest first: the text, whether it is live, ms since it was sent.
	-- `now`: the words of a card that just went up, which go up at once.
	local waiting: { { text: string, live: boolean, age: number, now: boolean? } } = {}
	local long_seen: { [string]: boolean } = {} -- long line shapes already logged
	-- The controller is in use (false: the keyboard; nil: not seen yet). The
	-- last one seen is kept, so a reload or the next session starts with it.
	local pad: boolean? = vise.storage.get("pad")
	if type(pad) ~= "boolean" then
		pad = nil
	end
	local quiet = 0 -- ms since a key was seen down
	local function pad_is(now: boolean)
		if pad ~= now then
			pad = now
			vise.storage.set("pad", now)
			log("key names for the " .. (if now then "controller" else "keyboard"))
		end
	end
	-- A hint the previous load of this file left up; taken down on the first check.
	local stale_hint = vise.storage.get("hint_id")

	local hud = {}

	-- Shows `text` in the game's status text for NOTICE_MS.
	function hud.status_text(text: string)
		if buffer == nil then
			return
		end
		local ok_on, on = call("HUD::BUSYSPINNER_IS_ON", "->b")
		if not ok_on or (on and notice_left <= 0) then
			return -- the game is using it (saving, loading): leave it alone
		end
		if call("HUD::_BUSYSPINNER_SET_TEXT", "buf->", Hud.game_text(text)) then
			notice_left = NOTICE_MS
			-- So a reload of this file part-way through still takes it off.
			vise.storage.set("notice_showing", true)
		end
	end

	-- Takes our hint box down, if it is up.
	function hud.clear_hint()
		if hint_id ~= 0 then
			call("HUD::_CLEAR_MESSAGE_REQUEST", "i32,i32->", HINT_TYPE, hint_id)
		end
		hint_id = 0
		accept_down = nil
		vise.storage.remove("hint_id")
	end

	-- Shows the game's hint box until clear_hint. False when it can't (no
	-- VISE::_SHOW_HINT, or the game turned the hint down).
	function hud.show_hint(title: string, body: string): boolean
		if buffer == nil or hint_missing then
			return false
		end
		hud.clear_hint()
		local ok, id = pcall(
			vise.native.call,
			"VISE::_SHOW_HINT",
			"buf,buf,f32,u32,u32,u32,u32->i32",
			Hud.c_text(title),
			Hud.c_text(body),
			HINT_UNTIL_CLEARED,
			0, 0, 0, 0
		)
		if not ok then
			hint_missing = true
			log("the game's hint box is not available (" .. tostring(id) .. "); using the status text")
			return false
		end
		if id == 0 then
			log("the game turned the hint box down; using the status text")
			return false
		end
		hint_id = id
		-- So a reload of this file part-way through still takes it down.
		vise.storage.set("hint_id", id)
		log(string.format("hint box up (game message %d)", id))
		return true
	end

	-- Takes the tip that is up down. (The game ignores an id it no longer has.)
	local function tip_down()
		if tip_id ~= 0 and tip_left > 0 then
			call("HUD::_CLEAR_MESSAGE_REQUEST", "i32,i32->", TIP_TYPE, tip_id)
		end
		tip_id, tip_text, tip_left, tip_live = 0, "", 0, 0
	end

	-- Shows `text`, a line on what's going on or what to press: the game's tip
	-- box, else the status text. A newer line takes the older one down once
	-- that has had MIN_MS (style rule 6); the same line again changes nothing.
	-- `live`: a line sent again and again while it holds, which comes down
	-- soon after the last time. `now` (hud.notice's own): first in line, no wait.
	-- `what`: the sender's name for the line ("chase": a pursuit's distance).
	function hud.line(text: string, live: boolean?, now: boolean?, what: string?)
		if Display.line(Hud.keys(text, pad), live == true, Hud.read_s(text), what) then
			return -- viDuty's own screens show it
		end
		if not has_notices(vise) then
			hud.status_text(Hud.keys(text, pad))
			return
		end
		local is_live = live == true
		if is_live and tip_live > 0 then
			tip_live = LIVE_MS -- still being sent: the one that's up stays meanwhile
		end
		if text == tip_text and tip_left > 0 then
			return
		end
		local n = word_count(text)
		if n > LONG_WORDS and not long_seen[shape(text)] then
			long_seen[shape(text)] = true
			log(string.format("long line (%d words; style rule 2): %s", n, string.sub(text, 1, 60)))
		end
		-- Already waiting; or a newer readout of a waiting one: it takes that place.
		for i, w in waiting do
			if w.text == text then
				w.age = 0
				return
			end
			if shape(w.text) == shape(text) or (is_live and w.live) then
				waiting[i] = { text = text, live = is_live, age = 0 }
				return
			end
		end
		if now == true then
			table.insert(waiting, 1, { text = text, live = is_live, age = 0, now = true })
		else
			table.insert(waiting, { text = text, live = is_live, age = 0 })
		end
		if #waiting > QUEUE then
			table.remove(waiting, if now == true then 2 else 1)
		end
	end

	-- Every tick of the script that shows lines: which device is in use, the
	-- tip's time, and the waiting line up once the tip that's there may go.
	function hud.line_tick(ms: number)
		local input = vise.input
		local ok, key = pcall(function(): boolean?
			for _, k in KEYS do
				if input.is_down(k) then
					return true
				end
			end
			if input.pad_connected() then
				for _, b in BUTTONS do
					if input.pad_is_down(b) then
						return false
					end
				end
				for _, a in AXES do
					if math.abs(input.pad_axis(a)) > 0.5 then
						return false
					end
				end
			end
			return nil
		end)
		if ok and key then
			quiet = 0
			pad_is(false)
		elseif ok and key == false then
			pad_is(true)
		elseif ok then
			quiet += ms
			if quiet >= QUIET_MS then
				pad_is(true)
			end
		end

		if tip_left > 0 then
			tip_left -= ms
			tip_age += ms
			if tip_live > 0 then
				tip_live -= ms
				if tip_live <= 0 then
					tip_down()
				end
			end
			if tip_left <= 0 then
				tip_id, tip_text, tip_left, tip_live = 0, "", 0, 0
			end
		end
		if #waiting == 0 then
			return
		end
		for i = #waiting, 1, -1 do
			local w = waiting[i]
			w.age += ms
			-- A live line no longer sent while it waited, or a line that waited too long.
			if (w.live and w.age > LIVE_MS) or w.age > STALE_MS then
				table.remove(waiting, i)
			end
		end
		local nxt = waiting[1]
		if nxt == nil then
			return
		end
		-- An answer keeps its time; a line whose numbers alone changed waits
		-- longer; any line gets MIN_MS before another takes its place.
		local wait = if tip_left <= 0 then 0
			elseif tip_text == "" then ANSWER_MS
			elseif nxt.now then 0
			elseif shape(nxt.text) == shape(tip_text) then READOUT_MS
			else MIN_MS
		if tip_age < wait then
			return
		end
		table.remove(waiting, 1)
		local want_live = nxt.live
		local text = nxt.text
		local seconds = if want_live then LIVE_S else Hud.read_s(Hud.keys(text, pad))
		tip_down()
		local words = Hud.keys(text, pad)
		if #words > TEXT_MAX then
			words = string.sub(words, 1, TEXT_MAX)
		end
		local ok_n, id, why = pcall(vise.gameui.notice, "tip", nil, words, nil, seconds)
		if not ok_n or type(id) ~= "number" then
			local reason = tostring(if ok_n then why else id)
			if reason ~= notice_why then
				notice_why = reason
				log(string.format("the game's tip notice is not available (%s); using the status text", reason))
			end
			hud.status_text(Hud.keys(text, nil))
			return
		end
		notice_why = nil
		tip_id, tip_text, tip_left, tip_age = id, text, seconds * 1000, 0
		tip_live = if want_live then LIVE_MS else 0
		log(string.format("line up (game message %d, %d s%s): %s", id, seconds,
			if #waiting > 0 then string.format(", %d waiting", #waiting) else "", words))
	end

	-- Shows `what` (a Hud.STYLE key) as one of the game's notices. False when
	-- it belongs in the hint box or the notice can't be shown: the caller
	-- then uses the hint box. A card holds two short lines: given `short`, it
	-- carries that and the whole text goes in the tip box (without `short`
	-- and a colon in front, when it starts so).
	function hud.notice(what: string, title: string, body: string, short: string?): boolean
		if what == "duty" or what == "report" then
			-- Going on or off duty: lines from before are old news, and so is
			-- the hint box (the last shift's report stays until closed).
			waiting = {}
			tip_down()
			if what == "duty" and hint_id ~= 0 then
				hud.clear_hint()
				log("hint box taken down: going on or off duty")
			end
		end
		local kind = Hud.STYLE[what]
		if what ~= "profile" and Display.notice(what, title, Hud.keys(body, pad), SECONDS[kind or "card"] or SECONDS.card) then
			log(string.format("%s notice on viDuty's screens: %s", tostring(kind or "card"), title))
			return true
		end
		if not Hud.free(vise, what) then
			return false
		end
		body = Hud.keys(body, pad)
		local head = if kind == "card" and short ~= nil then short else ""
		-- A tip and a toast hold one text; a banner only its title.
		local one = kind == "tip" or kind == "toast"
		if kind == "tip" then
			tip_down() -- an answer goes up at once
		end
		local ok, id, why = pcall(
			vise.gameui.notice,
			kind,
			if one then nil else title,
			if one then (if title ~= "" then title .. ": " .. body else body) elseif head ~= "" then head else body,
			nil,
			SECONDS[kind]
		)
		if not ok or type(id) ~= "number" then
			local reason = tostring(if ok then why else id)
			if reason ~= notice_why then
				notice_why = reason
				log(string.format("the game's %s notice is not available (%s); using the hint box", kind, reason))
			end
			return false
		end
		notice_why = nil
		if kind == "tip" then
			tip_id, tip_text, tip_left, tip_age, tip_live = id, "", SECONDS.tip * 1000, 0, 0
		end
		log(string.format("%s notice up (game message %d): %s", kind, id, if title ~= "" then title else body))
		if head ~= "" then
			hud.line(if string.sub(body, 1, #head + 2) == head .. ": " then string.sub(body, #head + 3) else body, false, true)
		end
		return true
	end

	-- Tells the player about a change: the hint box, else the status text.
	function hud.notify(title: string, body: string)
		if not hud.show_hint(title, Hud.keys(body, pad)) then
			hud.status_text(title)
		end
	end

	-- Takes a hint box left by the previous load down, and counts the status
	-- text down, taking it off when its time is up. (Our hint box stays until
	-- it's closed.)
	function hud.notice_tick(elapsed_ms: number)
		if type(stale_hint) == "number" and stale_hint ~= 0 then
			if hint_id == 0 then
				hint_id = stale_hint
				hud.clear_hint()
			end
			stale_hint = nil
		end

		if notice_left <= 0 then
			if vise.storage.get("notice_showing") == true then
				-- Left on screen by the previous load of this file.
				call("HUD::BUSYSPINNER_OFF", "->")
				vise.storage.remove("notice_showing")
			end
			return
		end
		notice_left -= elapsed_ms
		if notice_left <= 0 then
			notice_left = 0
			call("HUD::BUSYSPINNER_OFF", "->")
			vise.storage.remove("notice_showing")
		end
	end

	function hud.showing(): boolean
		return hint_id ~= 0
	end

	-- The device in use: true the controller, false the keyboard, nil not seen
	-- yet (for Hud.keys(text, hud.using_pad()) outside hud; hud's own lines and
	-- notices already pick the key names).
	function hud.using_pad(): boolean?
		return pad
	end

	-- Every tick while the box is up: closes it on a press of the accept
	-- control or Enter, and says which ("the accept control",
	-- "Enter"); nil while it stays up.
	function hud.accept(): string?
		-- A press is the control going down since the last tick; polling
		-- "pressed" doesn't miss a tap shorter than a tick, as "just pressed" can.
		local ok, down = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, ACCEPT_ACTION)
		local by: string? = nil
		if ok then
			if down == true and accept_down == false then
				by = "the accept control"
			end
			accept_down = down == true
		end
		if by == nil and vise.input.just_pressed(DISMISS_KEY) then
			by = "Enter"
		end
		if by ~= nil then
			log(string.format("hint box closed with %s (game message %d)", by, hint_id))
			hud.clear_hint()
		end
		return by
	end

	return hud
end

return Hud
