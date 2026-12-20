--!strict
-- viDuty: the radio panel (require("viduty/radiopanel"); RadioPanel.new(ctx)),
-- the Dispatch menu you use on the move. It's drawn in the game's look on the
-- left of the screen and leaves you your controls: drive, run or aim with it
-- open. backup.luau fills it with the radio's pages, with the same calls the
-- game's list took: open(rows, first), close(why), is_open(), reset(), and
-- tick() every tick, which answers "pick", row or "cancel". More than the
-- list: open() on an open panel changes its page in place, set_rows() puts
-- fresh rows in (the highlight stays on the same row), title() sets the
-- heading, held(dir) says whether a D-pad button is down.
--
-- Controls, the D-pad only (in this game build the keyboard's arrows are the
-- D-pad): up / down move (held: they repeat), right chooses, left goes back
-- (on the first page it closes the panel). Untouched for AUTO_CLOSE_S, it
-- closes by itself. A and B are never read: they stay the game's (driving,
-- sprinting).
--
-- How it reads the D-pad (game 1.0.2.1). This build has no native that reads
-- a switched-off action, so the panel reads actions it never switches off,
-- and switches the D-pad's other actions off while it's open
-- (PAD::DISABLE_CONTROL_ACTION every tick, the police computer's call, live),
-- and after it closes until the D-pad is let go, so the press that chose a
-- row doesn't reach the game as well.
--   Read: the menu actions (GAME_MENU_*, SCRIPT_PAD_*, FRONTEND_*; on foot
--     FRONTEND_DOWN reads the D-pad live), and in a car the one plain action
--     each button fires (the probe of all 858 actions in a car, 2026-12-11
--     10:2x; the police computer reads the same ones live).
--   Switched off: what the D-pad does in the game: the phone (up); radar
--     mode, the HUD and the character wheel (down); context, talk and the
--     headlights (right); the second context action (left); the radio
--     stations; and every other action the probe saw a D-pad button fire in
--     the car. Not _DEBOUNCE_CONTROL_ACTION: it marks the button itself, so
--     it might stop the panel's own reads (holding down for a unit).
-- The first time each read fires it's logged, so a session shows which
-- action carried each button.
--
-- Drawn with VISE's UI kit (lib/viduty/uikit.luau, one copy for every part)
-- as a HUD piece: the kit never takes the controls for it. The panel ticks the
-- kit while it's up; the police computer ticks it while the computer is up,
-- and the panel doesn't open over the computer (backup.luau sees to that).
--
-- Events out: police.radio_panel {open}.

local UIKit = require("viduty/uikit")
local Display = require("viduty/display")
local Look = require("viduty/look")
local Screens = require("viduty/screens")

local RadioPanel = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
export type Row = { key: string, words: string, off: boolean?, [string]: any }

local PLAYER_CONTROL = 0
local AUTO_CLOSE_S = 20 -- untouched this long, it closes
local REPEAT_FIRST_S, REPEAT_S = 0.45, 0.11 -- up / down held: the first repeat, then each
local LET_GO_S = 3 -- after it closes the D-pad stays off until let go, at most this long

-- The look (UI units: the screen is 1080 high).
local VISIBLE = 9 -- rows shown at once; more scroll
local WIDTH, MARGIN, PAD = 440, 48, 28
local HEAD, PITCH, FOOT, COUNTER = 64, 38, 52, 30
local TITLE_CAP, ROW_CAP, SMALL_CAP = 24, 17, 14
local BOX = { 32, 32, 44, 0.86 } -- the pause panel's colour, a little see-through (as the kit's HUD panel)
local GREY_ON_WHITE = { 120, 118, 124, 1 }

local DIRS = { "up", "down", "left", "right" }
local KEYS: { [string]: string } = { up = "UP", down = "DOWN", left = "LEFT", right = "RIGHT" }

-- Read, never switched off: GAME_MENU_*, SCRIPT_PAD_*, FRONTEND_*, the car's.
local READ: { [string]: { number } } = {
	up = { 0x911CB09E, 0x0DC15ADD, 0x6319DB71, 0x760A9C6F },
	down = { 0x4403F97F, 0xB1DA5574, 0x05CA7C52, 0x84543902 },
	left = { 0xAD7FCC5B, 0x1AF81D9E, 0xA65EBAB4, 0x540B2C5C },
	right = { 0x65F9EC5B, 0x82A9B758, 0xDEB34313, 0xC1989F95 },
}

-- Switched off while it's open: the D-pad's jobs in the game (names where
-- they're known: joaat of the name matches) and the car's other D-pad
-- actions from the probe.
local BLOCK: { number } = {
	-- up
	0x4CF871D0, -- INPUT_PHONE
	0x360F061B, 0x468911EE,
	-- down
	0x0F39B3D4, -- INPUT_SELECT_RADAR_MODE
	0xCF8A4ECA, -- INPUT_REVEAL_HUD
	0x580C4473, -- INPUT_HUD_SPECIAL
	0x972F8D1E, -- INPUT_CHARACTER_WHEEL
	0xE8342FF2, -- INPUT_MULTIPLAYER_INFO
	0x548B5C3F, 0x293BF09C,
	-- left
	0xF19BE385, -- INPUT_CONTEXT_SECONDARY
	0x9785CE13, -- INPUT_VEH_PREV_RADIO
	0x80F28E95, 0xC7083798, 0x7D7CF35A, 0x9046260A, 0xC97792B7, 0x1C69712E, 0x73AE2036, 0x3C99CA5C,
	-- right
	0xB73BCA77, -- INPUT_CONTEXT
	0x7DCA9C75, -- INPUT_TALK
	0xF1301666, -- INPUT_VEH_HEADLIGHT
	0x22E0F7E7, -- INPUT_VEH_NEXT_RADIO
	0x9E9C0EE4, 0x73846677, 0x3E7CF9A4, 0xB985AA5E, 0x41E80497, 0x24E94299, 0xE3238029, 0x20190AB4,
	0x6D1319BE, 0x51B5B887, 0xC870B7ED,
}

-- What makes a row the same row after its words change (a refresh). The
-- variant is part of it: a scenario's variants share their key and kind.
local function row_id(r: Row): string
	local unit = r.unit
	local name = if type(unit) == "table" then unit.name else nil
	return r.key .. ":" .. tostring(r.kind or name or r.words) .. (if r.variant ~= nil then ":" .. tostring(r.variant) else "")
end

function RadioPanel.new(ctx: { call: Call, log: (string) -> (), vise: any })
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local m = {}
	m.in_place = true -- pages change without closing (backup.luau checks)

	local UI: any = nil
	local hud: any = nil
	local rows: { Row } = {}
	local hl, top = 1, 1 -- the highlighted row, the first shown
	local open = false
	local title, value, value_pink, back_words = "Dispatch", nil :: string?, false, "Close"
	-- "list", or "strip" (viDuty's own screens: the units side by side; left / right
	-- move, up chooses, down goes back): backup.luau sets it per page.
	local layout = "list"
	local L: any = nil -- viDuty's look (display.luau's style), when it draws its own screens
	local armed = false -- every D-pad button let go since it opened
	local held: { [string]: boolean } = {}
	local held_s: { [string]: number } = {}
	local repeat_s: { [string]: number } = {}
	local idle_s = 0
	local let_go_s = 0 -- closed: switching off until the D-pad is let go
	local seen: { [number]: boolean } = {}
	local clock_s = 0.0
	local last_s: number? = nil

	local function now(): number
		local ok, st = pcall(vise.stats)
		if ok and type(st) == "table" and type(st.uptime_ms) == "number" then
			clock_s = st.uptime_ms / 1000
		else
			clock_s += 1 / 30
		end
		return clock_s
	end

	local function down(dir: string): boolean
		if vise.input ~= nil and vise.input.pad_is_down ~= nil then
			local ok, pressed = pcall(vise.input.pad_is_down, "DPAD_" .. string.upper(dir))
			if ok and pressed == true then return true end
		end
		for _, h in READ[dir] do
			local ok, on = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, h)
			if ok and on == true then
				if not seen[h] then
					seen[h] = true
					log(string.format("radio panel: %s read from the game's action 0x%08X", dir, h))
				end
				return true
			end
		end
		if vise.input ~= nil and vise.input.is_down ~= nil then
			local ok, k = pcall(vise.input.is_down, KEYS[dir])
			return ok and k == true
		end
		return false
	end

	local function block()
		for _, h in BLOCK do
			call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", PLAYER_CONTROL, h, false)
		end
	end

	local function keep_in_view()
		if #rows == 0 then
			hl, top = 1, 1
			return
		end
		hl = math.clamp(hl, 1, #rows)
		if hl < top then
			top = hl
		elseif hl > top + VISIBLE - 1 then
			top = hl - VISIBLE + 1
		end
		top = math.clamp(top, 1, math.max(1, #rows - VISIBLE + 1))
	end

	-- The page comes in over a moment (a fade and a short slide: the list from
	-- the left, the strip from below); it goes at once, as the screen under it
	-- comes back in by itself (display.luau).
	local IN_S = 0.18
	local shown_s: number? = nil
	local function draw()
		if not open or UI == nil or #rows == 0 then
			shown_s = nil
			return
		end
		local okb, busy = pcall(UI.busy)
		if okb and busy == true then
			return -- a kit screen (the computer) is up
		end
		if Display.custom() then
			if L == nil then
				L = Look.new(UI, Display.STYLE)
			end
			L.t = clock_s
			shown_s = shown_s or clock_s
			local a = math.clamp((clock_s - (shown_s :: number)) / IN_S, 0, 1)
			if a < 1 then
				local e = Look.ease(a)
				L.fx_set(e, if layout == "strip" then 0 else (e - 1) * 18, if layout == "strip" then (1 - e) * 14 else 0)
			end
			if layout == "strip" then
				local r = rows[hl]
				Screens.strip(L, { head = r.head or r.words, sub = r.sub, code3 = value_pink, slots = rows, sel = hl })
			else
				Screens.list(L, { title = title, value = value, value_hot = value_pink, rows = rows, hl = hl, top = top,
					visible = VISIBLE, back = back_words })
			end
			L.fx_set(1)
			return
		end
		local Draw, C, Parts = UI.draw, UI.look.colors, UI.parts
		local n = #rows
		local shown = math.min(n, VISIBLE)
		local h = HEAD + shown * PITCH + (if n > VISIBLE then COUNTER else 0) + FOOT
		local x, y = UI.anchor("left", WIDTH, h, MARGIN)
		Draw.rect(x, y, WIDTH, h, BOX)
		Draw.rect(x, y, 6, h, C.pink)
		local tcap = Draw.cap_size(TITLE_CAP, "condensed")
		UI.text(string.upper(title), x + PAD, y + 22, { size = tcap, face = "condensed", capline = true, tracking = 0.8 })
		if value ~= nil then
			UI.text(string.upper(value), x + WIDTH - 22, y + 22,
				{ size = tcap, face = "condensed", capline = true, align = "right", color = if value_pink then C.pink else C.text })
		end
		local rcap = Draw.cap_size(ROW_CAP, "plain")
		local ry = y + HEAD
		for i = top, math.min(n, top + VISIBLE - 1) do
			local r = rows[i]
			local on = i == hl
			if on then
				Parts.highlight(x + 6, ry, WIDTH - 6, PITCH)
			end
			local color = if on then (if r.off then GREY_ON_WHITE else C.ink) else (if r.off then C.off else C.text)
			UI.text(r.words, x + PAD, ry + (PITCH - ROW_CAP) / 2,
				{ size = rcap, capline = true, color = color, max_width = WIDTH - PAD - 18 })
			ry += PITCH
		end
		if n > VISIBLE then
			UI.text(string.format("%d / %d", hl, n), x + PAD, ry + 10,
				{ size = Draw.cap_size(SMALL_CAP, "plain"), capline = true, color = C.counter_off })
			ry += COUNTER
		end
		Parts.hints({ { "btn_dpad_left", back_words }, { "btn_dpad_right", "Select" } }, x + WIDTH - 18, ry + 20)
	end

	local function load(): boolean
		if UI ~= nil then
			return true
		end
		local kit = UIKit.load(log)
		if kit == nil then
			return false
		end
		local ok, h = pcall(kit.hud, draw)
		if not ok then
			log("radio panel: the kit's HUD didn't take it: " .. tostring(h))
			return false
		end
		UI, hud = kit, h
		return true
	end

	local function set_open(on: boolean, why: string)
		if open == on then
			return
		end
		open = on
		if on then
			armed, idle_s, let_go_s, last_s = false, 0, 0, nil
			for _, d in DIRS do
				held[d], held_s[d], repeat_s[d] = down(d), 0, 0
			end
		else
			let_go_s = LET_GO_S
		end
		log(string.format("radio panel %s (%s): %s, %d rows", if on then "open" else "closed", why, title, #rows))
		vise.events.emit("police.radio_panel", { open = on })
	end

	-- Shows `new_rows` with row `first` highlighted; on an open panel, a new page in place.
	-- false: the kit isn't there (the caller can fall back to the game's list).
	function m.open(new_rows: { Row }, first: number?): boolean
		if #new_rows == 0 or not load() then
			return false
		end
		rows = new_rows
		hl = first or 1
		top = 1
		keep_in_view()
		idle_s = 0
		set_open(true, "opened")
		return true
	end

	-- Fresh rows for the page that's up; the highlight stays on the same row.
	function m.set_rows(new_rows: { Row })
		if not open or #new_rows == 0 then
			return
		end
		local was = if rows[hl] ~= nil then row_id(rows[hl]) else nil
		rows = new_rows
		-- The row in the same place first: rows that can't be told apart must
		-- not send the highlight back to the first of them (live 2026-12-12).
		if was ~= nil and not (rows[hl] ~= nil and row_id(rows[hl]) == was) then
			for i, r in rows do
				if row_id(r) == was then
					hl = i
					break
				end
			end
		end
		keep_in_view()
	end

	-- The heading (and a value on its right, pink when `pink`), and what D-pad left says.
	function m.title(t: string, v: string?, pink: boolean?, back: string?)
		title, value, value_pink, back_words = t, v, pink == true, back or "Close"
	end

	function m.close(why: string)
		set_open(false, why)
	end

	-- "list" or "strip" for the page that's up (see `layout` above).
	function m.layout(kind: string)
		layout = if kind == "strip" then "strip" else "list"
	end

	function m.reset()
		if open then
			set_open(false, "reset")
		end
	end

	function m.is_open(): boolean
		return open
	end

	function m.row(): number
		return hl
	end

	function m.held(dir: string): boolean
		return held[dir] == true
	end

	-- Every tick: "pick", row / "cancel" / nothing.
	function m.tick(): (string?, Row?)
		local t = now()
		local dt = if last_s ~= nil then math.clamp(t - (last_s :: number), 0, 0.25) else 1 / 30
		last_s = t
		if not open then
			if let_go_s > 0 then
				local any = false
				for _, d in DIRS do
					any = down(d) or any
				end
				let_go_s = if any then let_go_s - dt else 0
				if let_go_s > 0 then
					block()
				end
			end
			for _, d in DIRS do
				held[d] = false
			end
			return nil, nil
		end
		block()
		local what: string?, picked: Row? = nil, nil
		local any = false
		for _, d in DIRS do
			local on = down(d)
			any = any or on
			local press = false
			if on and not held[d] then
				held_s[d], repeat_s[d] = 0, 0
				press = armed
			elseif on then
				held_s[d] += dt
				local moves = if layout == "strip" then (d == "left" or d == "right") else (d == "up" or d == "down")
				if armed and moves and held_s[d] >= REPEAT_FIRST_S then
					repeat_s[d] += dt
					if repeat_s[d] >= REPEAT_S then
						repeat_s[d] = 0
						press = true
					end
				end
			end
			held[d] = on
			if press and what == nil and layout == "strip" then
				idle_s = 0
				if d == "left" then
					hl = if hl <= 1 then #rows else hl - 1
				elseif d == "right" then
					hl = if hl >= #rows then 1 else hl + 1
				elseif d == "up" then
					what, picked = "pick", rows[hl]
				else
					what = "cancel"
				end
			elseif press and what == nil then
				idle_s = 0
				if d == "up" then
					hl = if hl <= 1 then #rows else hl - 1
					keep_in_view()
				elseif d == "down" then
					hl = if hl >= #rows then 1 else hl + 1
					keep_in_view()
				elseif d == "right" then
					what, picked = "pick", rows[hl]
				else
					what = "cancel"
				end
			end
		end
		if armed and what == nil and vise.input and vise.input.just_pressed then
			if vise.input.just_pressed("ENTER") then
				what, picked = "pick", rows[hl]
			elseif vise.input.just_pressed("BACKSPACE") then
				what = "cancel"
			end
		end
		if not any then
			armed = true
		end
		idle_s += dt
		if what == nil and idle_s >= AUTO_CLOSE_S then
			set_open(false, string.format("untouched %d s", AUTO_CLOSE_S))
		end
		if UI ~= nil then
			local ok, err = UIKit.tick(dt)
			if not ok then
				log("radio panel: the kit's tick failed: " .. tostring(err))
				set_open(false, "a fault")
				if hud ~= nil then
					pcall(hud.remove, hud)
				end
				UI, hud = nil, nil
			end
		end
		return what, picked
	end

	return m
end

return RadioPanel
