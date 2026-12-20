--!strict
-- viDuty: its own screens (require("viduty/screens")), each in every look
-- (look.luau: L.style is "lightbar", "panels" or "bodycam"; the bodycam's
-- are together at the end). Pure drawing: every screen
-- takes the look and a model of plain values, so it can be drawn offline
-- (tools/ui/render_screens.luau) as well as in the game (display.luau, and the
-- radio panel's pages in radiopanel.luau). What each model holds:
--
--   hud     {callsign, line2, status, agency, time, lights, siren, slim,
--            rank = {name, frac, to_next, next}?, radio = {{who, words, dispatch}}}
--   call    {code, title, text, dist?, offered, left, total, tags = {{text, danger}}?}
--   stop    {step (1..4), plate, dist?, card = {plate, model, owner, stolen,
--            licence?, signs?}?, checks = {{text, tone}}?}
--   talk    {title, name, facts?, notes?, checks = {{text, tone}}?,
--            rows = {{group, words, done, off, result = {tag, tone}?}}, hl,
--            subtitle = {who, line}?, at = {x, y}? (over the person), keys,
--            hud? (the hud model: the bodycam keeps its stamp while you talk)}
--   strip   {head, sub, code3, slots = {{icon?, glyph?, label, status, busy, off}}, sel}
--   list    {title, value?, value_hot, rows = {{words, off}}, hl, top, visible, back}
--   pursuit {time, car, plate?, dist?, lost_at, at = {x, y}?, radio}
--   shift   {callsign, agency, length, points, rank, next?, to_next, before, after,
--            stats = {{n, label}}, lines = {{words, points}}, verdict}

local Controls = require("viduty/controls")
local Screens = {}
local Body = {} -- the bodycam look's screens (at the end of this file)

-- A highlight moves to its row over a moment rather than jumping there:
-- `target` eased, by `key` (one highlight a key). One not drawn for a while
-- starts where it belongs.
local glides: { [string]: { at: number, seen: number } } = {}
local function glide(L: any, key: string, target: number): number
	local g = glides[key]
	local dt = if g ~= nil then L.t - g.seen else -1
	if g == nil or dt < 0 or dt > 0.25 then
		glides[key] = { at = target, seen = L.t }
		return target
	end
	g.seen = L.t
	g.at += (target - g.at) * (1 - math.exp(-dt * 24))
	if math.abs(target - g.at) < 0.5 then
		g.at = target
	end
	return g.at
end

-- Pieces that stay put while a screen comes in or goes round them (your
-- callsign, the viewfinder ticks): drawn with the look's fx at rest
-- (look.luau: L.fx_set fades and shifts everything else).
local function steady(draw: any): any
	return function(L: any, ...: any)
		local a, dx, dy = L.fx_rest()
		draw(L, ...)
		L.fx_back(a, dx, dy)
	end
end

-- Radio lines, newest last: who and what, the newest bright with moving bars.
local function radio_log(L: any, entries: { any }, x: number, y: number)
	if #entries == 0 then
		return
	end
	-- Lines wrap instead of being cut short, so a whole call reads; a long
	-- newest line takes the older line's room (the game draws only ~400
	-- pieces a frame, a letter each).
	local Draw = L.Draw
	if L.style == "panels" then
		local e = entries[#entries]
		local w = 430
		local said = L.wrap(e.words, w - 76, 13, 6)
		local h = 40 + #said.lines * 21
		L.panel(x, y, w, h, L.INK)
		L.voice(x + 18, y + 13, if e.dispatch then L.BLUE else L.ACCENT)
		L.T(string.upper(e.who), x + 58, y + 14, 12, "condensed", if e.dispatch then L.BLUE else L.ACCENT, nil, 1.0)
		for n, line in said.lines do
			L.T(line, x + 58, y + 36 + (n - 1) * 21, 13, "plain", L.WHITE)
		end
		if #entries > 1 and #said.lines <= 3 then
			local p = entries[#entries - 1]
			local before = L.wrap(string.upper(p.who) .. "  " .. p.words, w - 36, 11, 2)
			local py = y + h + 6
			Draw.rect(x, py, w, 14 + #before.lines * 18, L.fade(L.INK, 0.6))
			for n, line in before.lines do
				L.T(line, x + 18, py + 9 + (n - 1) * 18, 11, "plain", L.FAINT)
			end
		end
		return
	end
	local WRAP = 640
	local said: { any } = {}
	local last = #entries
	said[last] = L.wrap(entries[last].words, WRAP, 15, 4)
	local first = if #said[last].lines <= 3 then 1 else last
	local total, widest = 0, 0
	for i = first, last do
		local e = entries[i]
		if i < last then
			said[i] = L.wrap(e.words, WRAP, 15, 1) -- older lines stay short
		end
		total += (if i > first then 18 else 0) + 19 + #said[i].lines * 24 - 9
		widest = math.max(widest, said[i].w, 18 + L.W(string.upper(e.who), 10, "condensed", 2.2))
	end
	-- soft shadows behind the words, so they read over a bright street (no box: that's the panels look)
	L.backdrop(x, y, widest, total)
	local ey = y
	for i = first, last do
		local e = entries[i]
		local fresh = i == last
		local alpha = if fresh then 1 else 0.6
		local lx = x
		if fresh then
			L.voice(x, ey - 1, L.ACCENT)
			lx += 18
		end
		L.TS(string.upper(e.who), lx, ey, 10, "condensed", L.fade(if e.dispatch then L.ACCENT else L.DIM, alpha), nil, 2.2)
		for n, line in said[i].lines do
			L.T(line, x, ey + 19 + (n - 1) * 24, 15, "plain", L.fade(L.WHITE, alpha))
		end
		ey += 19 + #said[i].lines * 24 - 9 + 18
	end
end

-- The duty HUD ---------------------------------------------------------------------

local function compact_hud(L: any, m: any, state: string, state_bg: any)
	local x, y, w = 48, 48, 430
	L.panel(x, y, w, 56)
	L.light_edge(x, y, 56, m.lights == true)
	L.T(string.upper(m.callsign), x + 24, y + 19, 20, "condensed", L.WHITE, nil, 1.2)
	local sw = L.chip_width(state)
	L.chip(state, x + w - 16 - sw, y + 14, state_bg)
end
compact_hud = steady(compact_hud)
Screens.compact_hud = compact_hud

function Screens.hud(L: any, m: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.hud(L, m)
		return
	end
	if L.style == "panels" then
		if m.slim then
			compact_hud(L, m, string.upper(m.status), if m.lights then L.RED else L.INK3)
			return
		end
		-- who you are and for how long; the lights show on its edge (no rank, no lights or siren chips: user 2026-12-11)
		local x, y, w, h = 48, 48, 430, 92
		local fa, fdx, fdy = L.fx_rest()
		L.panel(x, y, w, h)
		L.light_edge(x, y, h, m.lights == true)
		L.T(string.upper(m.callsign), x + 26, y + 22, 26, "condensed", L.WHITE, nil, 1.4)
		L.T(m.time, x + w - 24, y + 22, 26, "condensed", L.DIM, "right", 1.0)
		local sub = if m.agency ~= "" then m.agency .. "  ·  " .. m.status else m.status
		if m.reader ~= nil then
			sub ..= "  ·  " .. m.reader -- the plate reader's last read
		end
		L.T(L.fit(string.upper(sub), w - 50, 12, "condensed", 1.0), x + 26, y + 62, 12, "condensed", L.DIM, nil, 1.0)
		L.fx_back(fa, fdx, fdy)
		if m.radio ~= nil and #m.radio > 0 then
			radio_log(L, m.radio, x, y + h + 8)
		end
		return
	end
	local cx = L.sw() / 2
	local fa, fdx, fdy = L.fx_rest()
	L.scrim(cx - 330, -50, 660, 180, 0.5)
	L.lightbar(cx, 34, if m.lights then "lights" else "idle")
	L.TS(string.upper(m.callsign), cx, 54, 14, "condensed", L.WHITE, "center", 3.0)
	L.TS(string.upper(m.line2), cx, 78, 10, "condensed", L.DIM, "center", 2.2, 600)
	if m.rank ~= nil and not m.slim then
		Draw.rect(cx - 60, 102, 120, 1, L.HAIR)
		Draw.rect(cx - 60, 102, 120 * math.clamp(m.rank.frac, 0, 1), 1, L.ACCENT)
	end
	L.fx_back(fa, fdx, fdy)
	if not m.slim and m.radio ~= nil and #m.radio > 0 then
		radio_log(L, m.radio, 64, 420)
	end
end

-- A call comes in ------------------------------------------------------------------

local function call_keys(m: any): { { any } }
	if m.offered then
		if Controls.pad(nil) == false then
			return { { {}, "Press " .. (m.answer_key or "F11") .. " to take the call" } }
		end
		return { { { "btn_dpad_right" }, "Take the call" } }
	end
	return {}
end

function Screens.call(L: any, m: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.call(L, m)
		return
	end
	local frac = if m.total ~= nil and m.total > 0 then math.clamp((m.left or 0) / m.total, 0, 1) else 1
	local danger = m.code == 3
	if L.style == "panels" then
		local w = 560
		local x, y = L.sw() - 48 - w, 236
		local h = if m.offered then 330 else 270
		L.panel(x, y, w, h, L.INK2)
		Draw.rect(x, y, w, 6, if danger then L.RED else L.BLUE)
		local cw = L.chip(string.format("CODE %d", m.code), x + 28, y + 30, if danger then L.RED else L.BLUE, L.WHITE, 18)
		L.T(if m.offered then "CALL WAITING" else "YOUR CALL", x + 28 + cw + 14, y + 38, 13, "condensed",
			if danger then L.RED else L.BLUE, nil, 1.0)
		if m.dist ~= nil then
			L.T(string.upper(m.dist), x + w - 28, y + 38, 13, "condensed", L.DIM, "right", 1.0)
		end
		L.T(L.fit(string.upper(m.title), w - 56, 32, "condensed", 0.8), x + 28, y + 84, 32, "condensed", L.WHITE, nil, 0.8)
		L.T(L.fit(m.text, w - 56, 14), x + 28, y + 134, 14, "plain", L.DIM)
		local tx = x + 28
		for _, tg in m.tags or {} do
			tx += L.chip(tg.text, tx, y + 170, if tg.danger then L.AMBER else L.INK3, if tg.danger then L.DARK else L.WHITE) + 6
		end
		Draw.rect(x + 28, y + 222, w - 56, 1, L.LINE)
		if m.offered then
			L.hints(call_keys(m), x + 28, y + 246)
			L.T(string.format("%d S", math.ceil(m.left or 0)), x + w - 28, y + 252, 14, "condensed", L.DIM, "right", 1.0)
		else
			L.T("Waypoint set.", x + 28, y + 238, 14, "plain", L.WHITE)
		end
		Draw.rect(x, y + h - 5, w, 5, L.rgb(255, 255, 255, 0.1))
		Draw.rect(x, y + h - 5, w * frac, 5, if danger then L.RED else L.BLUE)
		return
	end
	local cx = L.sw() / 2
	L.scrim(cx - 560, -80, 1120, if m.offered then 380 else 330, 0.5)
	L.lightbar(cx, 34, "call", math.max(1, math.floor(frac * 12 + 0.5)))
	L.TS(if m.offered then string.format("CALL  ·  0:%02d", math.ceil(m.left or 0)) else "YOUR CALL  ·  WAYPOINT SET", cx, 54, 10,
		"condensed", L.ACCENT, "center", 3.0)
	local code = string.format("CODE %d", m.code)
	local title = L.fit(string.upper(m.title), 900, 30, "condensed", 0.6)
	local wc = L.W(code, 30, "condensed", 1.0)
	local wt = L.W(title, 30, "condensed", 0.6)
	local x0 = cx - (wc + 21 + wt) / 2
	L.TS(code, x0, 84, 30, "condensed", if danger then L.CORAL else L.ACCENT, nil, 1.0)
	Draw.rect(x0 + wc + 10, 84, 1, 30, L.HAIR)
	L.TS(title, x0 + wc + 21, 84, 30, "condensed", L.WHITE, nil, 0.6)
	local where = m.text
	if m.dist ~= nil then
		where = m.text .. "  ·  " .. m.dist
	end
	-- a long line: plain letters on a soft shadow (a shadow a letter would
	-- double its pieces, and the game draws only ~400 a frame)
	where = L.fit(where, 1000, 15)
	local ww = L.W(where, 15)
	L.backdrop(cx - ww / 2, 130, ww, 20)
	L.T(where, cx, 132, 15, "plain", L.DIM, "center")
	local tags = m.tags or {}
	if #tags > 0 then
		local gap = 30
		local total = -gap
		for _, tg in tags do
			total += L.W(tg.text, 10, "condensed", 2.2) + gap
		end
		local tx = cx - total / 2
		for i, tg in tags do
			if i > 1 then
				Draw.shape("circle", tx - gap / 2 - 2, 167, 4, 4, L.FAINT)
			end
			L.TS(tg.text, tx, 164, 10, "condensed", if tg.danger then L.CORAL else L.DIM, nil, 2.2)
			tx += L.W(tg.text, 10, "condensed", 2.2) + gap
		end
	end
	local ly = 206
	Draw.rect(cx - 180, ly, 360, 2, L.HAIR)
	Draw.rect(cx - 180 * frac, ly, 360 * frac, 2, L.ACCENT)
	if m.offered then
		local keys = call_keys(m)
		L.hints(keys, cx - L.hints_width(keys) / 2, ly + 16)
	end
end

-- Traffic stop ---------------------------------------------------------------------

local STEPS = { "Pulled over", "Talk to the driver", "Check papers", "Decide" }

-- What a check found, in colour: fine, worth a look, trouble.
local function tone_col(L: any, tone: string?): any
	if tone == "bad" then
		return if L.style == "lightbar" then L.CORAL else L.RED
	elseif tone == "warn" then
		return L.AMBER
	end
	return L.rgb(120, 230, 160)
end
Screens.tone_col = tone_col

-- The kit draws ~360 pieces a frame (a letter each): what's added here is
-- drawn whole or not at all, after what must be there (the list, the keys).
local ROOM = 344
local function count_letters(text: string): number
	local _, n = string.gsub(text, "%S", "")
	return n
end
local function has_room(L: any, n: number): boolean
	local Draw = L.Draw
	if type(Draw.count) ~= "function" then
		return true
	end
	return Draw.count() + n <= ROOM
end

-- Words in lines no wider than w, none cut short (one alone too wide is
-- fitted): items {text, col} -> lines {{items, w}}, at most max_lines.
local function flow_lines(L: any, items: { any }, w: number, size: number, tracking: number, sep: string, max_lines: number): { any }
	local lines = {}
	local sw = L.W(sep, size, "condensed", tracking)
	local cur: any = nil
	for _, it in items do
		local text = it.text
		local tw = L.W(text, size, "condensed", tracking)
		if tw > w then
			text = L.fit(text, w, size, "condensed", tracking)
			tw = L.W(text, size, "condensed", tracking)
		end
		if cur == nil or cur.w + sw + tw > w then
			if #lines >= max_lines then
				break
			end
			cur = { items = {}, w = 0 }
			table.insert(lines, cur)
		else
			cur.w += sw
		end
		table.insert(cur.items, { text = text, col = it.col, w = tw })
		cur.w += tw
	end
	return lines
end

-- Draws flow_lines' lines centred on cx from y, pitch apart.
local function draw_flow(L: any, lines: { any }, cx: number, y: number, size: number, tracking: number, sep: string, pitch: number)
	local sw = L.W(sep, size, "condensed", tracking)
	for i, line in lines do
		local x = cx - line.w / 2
		local ly = y + (i - 1) * pitch
		for k, it in line.items do
			if has_room(L, count_letters(it.text) + (if k > 1 then 1 else 0)) then
				if k > 1 then
					L.T(sep, x, ly, size, "condensed", L.FAINT, nil, tracking)
				end
				L.T(it.text, x + (if k > 1 then sw else 0), ly, size, "condensed", it.col, nil, tracking)
			end
			x += (if k > 1 then sw else 0) + it.w
		end
	end
end

-- A stop's checks, one a line under its steps: a dot in the result's colour and the words.
local function check_list(L: any, checks: { any }?, x: number, y: number, pitch: number, size: number, face: string, tracking: number?): number
	local Draw = L.Draw
	local n = 0
	for i, c in checks or {} do
		local text = if face == "condensed" then string.upper(c.text) else c.text
		if has_room(L, count_letters(text) + 1) then
			local ly = y + (i - 1) * pitch
			local col = tone_col(L, c.tone)
			Draw.shape("circle", x, ly + size * 0.15, size * 0.55, size * 0.55, col)
			L.T(L.fit(text, 360, size, face, tracking), x + size + 8, ly, size, face, if c.tone == "ok" then L.WHITE else col, nil, tracking)
			n = i
		end
	end
	return n
end

local function card_rows(L: any, card: any): { { any } }
	local rows = {
		{ "Owner", card.owner or "Not known", "ok" },
		{ "Stolen", if card.stolen then "Reported stolen" else "No report", if card.stolen then "bad" else "ok" },
	}
	if card.licence ~= nil then
		local ok = card.licence == "valid"
		table.insert(rows, { "Driver's licence", if ok then "Valid" elseif card.licence == "expired" then "Expired" else "Suspended",
			if ok then "ok" else "warn" })
	else
		table.insert(rows, { "Driver's licence", "Not checked", "none" })
	end
	if card.signs ~= nil and card.signs ~= "" then
		table.insert(rows, { "You notice", card.signs, "warn" })
	end
	return rows
end

local function plate_card(L: any, card: any, px: number, py: number)
	local Draw = L.Draw
	local rows = card_rows(L, card)
	if L.style == "panels" then
		local w = 560
		local h = 240 + #rows * 44
		L.panel(px, py, w, h, L.INK2)
		L.T("PLATE CHECK", px + 28, py + 26, 13, "condensed", L.DIM, nil, 1.2)
		L.voice(px + w - 28 - L.W("DISPATCH", 12, "condensed", 1.0) - 40, py + 20, L.BLUE)
		L.T("DISPATCH", px + w - 28, py + 26, 12, "condensed", L.BLUE, "right", 1.0)
		L.plate(px + 28, py + 62, 250, 126, card.plate)
		L.T(L.fit(string.upper(card.model or "Vehicle"), 230, 22, "condensed", 0.8), px + 304, py + 76, 22, "condensed",
			L.WHITE, nil, 0.8)
		L.T(if card.stolen then "Reported stolen" else "No reports", px + 304, py + 110, 14, "plain",
			if card.stolen then L.RED else L.DIM)
		for i, r in rows do
			if not has_room(L, count_letters(r[1]) + count_letters(r[2]) + 3) then
				break -- the stop's own list of results has them (screens.luau check_list)
			end
			local ry = py + 214 + (i - 1) * 44
			Draw.rect(px + 28, ry - 10, w - 56, 1, L.LINE)
			local col = if r[3] == "ok" then L.GREEN elseif r[3] == "bad" then L.RED elseif r[3] == "warn" then L.AMBER else L.INK3
			L.status_dot(px + 28, ry, col, r[3])
			L.T(r[1], px + 64, ry + 5, 14, "plain", L.WHITE)
			L.T(L.fit(r[2], 260, 14, "bold"), px + w - 28, ry + 5, 14, "bold", if r[3] == "none" then L.FAINT else col, "right")
		end
		Draw.rect(px, py + h - 5, w, 5, if card.stolen then L.RED else L.GREEN)
		return
	end
	L.backdrop(px - 4, py - 4, 520, 130 + #rows * 40)
	L.voice(px, py - 2, L.ACCENT)
	L.T("PLATE CHECK  ·  DISPATCH", px + 18, py, 10, "condensed", L.ACCENT, nil, 3.0)
	L.plate(px, py + 30, 176, 88, card.plate)
	L.T(L.fit(string.upper(card.model or "Vehicle"), 330, 18, "condensed", 1.2), px + 200, py + 42, 18, "condensed", L.WHITE, nil, 1.2)
	L.T(if card.stolen then "Reported stolen" else "No reports", px + 200, py + 72, 14, "plain", if card.stolen then L.CORAL else L.DIM)
	for i, r in rows do
		if not has_room(L, count_letters(r[1]) + count_letters(r[2]) + 3) then
			break -- the stop's own list of results has them
		end
		local ry = py + 150 + (i - 1) * 40
		if i > 1 then
			Draw.rect(px + 28, ry - 14, 480, 1, L.rgb(255, 255, 255, 0.1))
		end
		if r[3] == "ok" then
			Draw.shape("check", px, ry, 14, 11, L.DIM)
		elseif r[3] == "none" then
			Draw.shape("ring", px + 2, ry, 10, 10, L.FAINT)
		else
			Draw.shape("tri_down", px - 1, ry - 1, 16, 13, if r[3] == "bad" then L.CORAL else L.ACCENT, 180)
		end
		L.T(r[1], px + 28, ry, 14, "plain", L.WHITE)
		local col = if r[3] == "ok" then L.DIM elseif r[3] == "none" then L.FAINT elseif r[3] == "bad" then L.CORAL else L.ACCENT
		L.T(L.fit(r[2], 300, 14, "bold"), px + 508, ry, 14, if r[3] == "ok" or r[3] == "none" then "plain" else "bold", col, "right")
	end
end
Screens.plate_card = plate_card

-- The call you're on -----------------------------------------------------------

-- A card on the right from the start of a call to Code 4 (display.luau's
-- active_model), laid out as a dispatch ticket: the response code and the
-- call's number with its clock; the title; the call's three stages (en route
-- with how far, on scene, Code 4) as a track that fills as you go, the stage
-- you're on pulsing; what to do now behind a bar in the code's colour, and
-- who to talk to next; the last clues, each with the call's clock when it
-- was found. The panels look boxes it; the light bar a soft shadow, its track
-- three groups of light-bar segments; the bodycam a shadow with a spine, as
-- its plate check. Clues only while the frame has letters to spare. What's
-- new comes in over a moment: the stage's fill, a new thing to do, a clue.
local STAGES = { "EN ROUTE", "ON SCENE", "CODE 4" }
local STAGE_OF: { [string]: number } = { route = 1, scene = 2, done = 3 }
local STAGE_S, FRESH_S = 0.5, 0.3

-- The stages from x to x + w, `stage` (1..3) the one you're on for `since`
-- seconds. Returns its height.
local function stage_track(L: any, x: number, y: number, w: number, stage: number, since: number, col: any, dist: string?): number
	local Draw = L.Draw
	local move = L.ease(since / STAGE_S)
	local beat = 0.55 + 0.45 * math.abs(math.sin(L.t * 2.4))
	local mark = 8
	if L.style == "lightbar" then
		-- three groups of four segments, as the light bar at the top: a group lights
		-- segment by segment when its stage starts
		local gap, seg_gap = 14, 3
		local gw = (w - gap * 2) / 3
		local sw = (gw - seg_gap * 3) / 4
		for i = 1, 3 do
			local lit = if i < stage then 4 elseif i == stage then math.ceil(4 * move) else 0
			for k = 1, 4 do
				local c = if k > lit then L.GHOST elseif i == stage then L.fade(col, beat) else col
				Draw.rect(x + (i - 1) * (gw + gap) + (k - 1) * (sw + seg_gap), y + 2, sw, 3, c)
			end
		end
	else
		local thick = if L.style == "panels" then 4 else 2
		mark = if L.style == "panels" then 12 else 8
		local from, to = math.max(0, stage - 2) / 2, (stage - 1) / 2
		local fill = from + (to - from) * move
		local ly = y + (mark - thick) / 2
		Draw.rect(x, ly, w, thick, L.HAIR)
		if fill > 0 then
			Draw.rect(x, ly, w * fill, thick, col)
		end
		for i = 1, 3 do
			local mx = x + (i - 1) / 2 * (w - mark)
			local reached = (i - 1) / 2 <= fill + 0.001
			local c = if not reached then L.FAINT elseif i == stage then col else L.WHITE
			if reached and i == stage then
				Draw.shape("circle", mx - 6, y - 6, mark + 12, mark + 12, L.fade(col, 0.3 * beat))
			end
			if L.style == "bodycam" then
				Draw.rect(mx, y, mark, mark, c) -- square marks, as its viewfinder ticks
			else
				Draw.shape("circle", mx, y, mark, mark, c)
			end
		end
	end
	local ly = y + mark + 10
	for i = 1, 3 do
		local c = if i == stage then L.WHITE elseif i < stage then L.DIM else L.FAINT
		local at = if i == 1 then x elseif i == 2 then x + w / 2 else x + w
		local align = if i == 1 then nil elseif i == 2 then "center" else "right"
		L.T(STAGES[i], at, ly, 10, "condensed", c, align, 2.0)
		if i == 1 and stage == 1 and dist ~= nil then
			L.T(string.upper(dist), x + L.W(STAGES[1], 10, "condensed", 2.0) + 12, ly, 10, "condensed", col, nil, 2.0)
		end
	end
	return mark + 20
end

function Screens.active_call(L: any, m: any)
	local Draw = L.Draw
	local danger = m.code == 3
	local col = if danger then (if L.style == "lightbar" then L.CORAL else L.RED)
		elseif L.style == "panels" then L.BLUE else L.ACCENT
	local w = 440
	local x = L.sw() - 48 - w - (if L.style == "bodycam" then 24 else 0) -- the bodycam's spine outside it
	local y = if L.style == "panels" then 236 else 150
	local pad = if L.style == "panels" then 26 else 18
	local iw = w - pad * 2
	local stage = STAGE_OF[m.step] or 1
	local title = L.fit(string.upper(m.title or ""), iw, 26, "condensed", 0.8)
	local todo = L.wrap(m.todo or "", iw - 16, 14, 3)
	local who = if m.who ~= nil then L.fit("Next: talk to the " .. m.who, iw - 16, 13) else nil
	local letters = 80 + count_letters(title) + count_letters(m.todo or "") + (if who ~= nil then count_letters(who) else 0)
	local clues: { any } = {}
	for _, c in m.clues or {} do
		local text = if type(c) == "table" then c.text else c
		local at = if type(c) == "table" and type(c.at) == "string" then c.at else ""
		local line = L.fit(text, iw - (if at ~= "" then 46 else 16), 13)
		local n = count_letters(line) + #at + 1
		if has_room(L, letters + n) then
			letters += n
			table.insert(clues, { line = line, at = at, age = if type(c) == "table" then c.age else nil })
		end
	end
	local oh = #todo.lines * 21 - 7 + (if who ~= nil then 22 else 0)
	local h = pad + 30 + 42 + 46 + oh + (if #clues > 0 then 18 + 34 + #clues * 20 - 7 else 0) + pad
	if L.style == "panels" then
		L.panel(x, y, w, h, L.INK2)
		Draw.rect(x, y, w, 6, col)
	elseif L.style == "bodycam" then
		L.shadow(x, y, w, h, 1.2, true)
		Draw.rect(x + w + 18, y, 2, h, L.DIM)
		Draw.rect(x + w + 8, y, 10, 2, L.DIM)
		Draw.rect(x + w + 8, y + h - 2, 10, 2, L.DIM)
	else
		L.backdrop(x, y, w, h)
	end
	local tx, ty = x + pad, y + pad

	-- the ticket's head: the code, the call's number, its clock
	local code = string.format("CODE %d", m.code or 2)
	local hx = tx
	if L.style == "panels" then
		hx += L.chip(code, tx, ty - 6, col, L.WHITE, 11) + 12
	else
		if L.style == "bodycam" then
			-- a dot, as its REC: it blinks on a Code 3 run
			local on = if danger and stage == 1 then 0.45 + 0.55 * math.abs(math.sin(L.t * 3.2)) else 1
			Draw.shape("circle", tx, ty + 1, 9, 9, L.fade(col, on))
			hx += 18
		end
		L.T(code, hx, ty, 11, "condensed", col, nil, 2.2)
		hx += L.W(code, 11, "condensed", 2.2) + 14
	end
	if m.id ~= nil then
		local no = string.format("CALL %s", tostring(m.id))
		L.T(no, hx, ty, 11, "condensed", L.DIM, nil, 2.2)
		hx += L.W(no, 11, "condensed", 2.2) + 14
	end
	if m.away then
		L.T("SUSPECT RAN", hx, ty, 11, "condensed", if L.style == "lightbar" then L.CORAL else L.RED, nil, 2.2)
	end
	L.T(m.time or "", x + w - pad, ty, 11, "condensed", L.WHITE, "right", 2.2)
	ty += 30
	L.T(title, tx, ty - 4, 26, "condensed", L.WHITE, nil, 0.8)
	ty += 42
	stage_track(L, tx, ty, iw, stage, m.stage_s or 99, col, m.dist)
	ty += 46

	-- what to do now: it comes in from the right when it changes
	local fresh = math.clamp((m.todo_s or 99) / FRESH_S, 0, 1)
	local shift = (1 - L.ease(fresh)) * 10
	Draw.rect(tx, ty - 3, 3, oh + 6, col)
	for i, l in todo.lines do
		L.T(l, tx + 16 + shift, ty + (i - 1) * 21, 14, "plain", if fresh < 1 then L.fade(L.WHITE, fresh) else L.WHITE)
	end
	if who ~= nil then
		L.T(who, tx + 16 + shift, ty + #todo.lines * 21 + 1, 13, "plain", if fresh < 1 then L.fade(col, fresh) else col)
	end
	ty += oh

	if #clues > 0 then
		ty += 18
		Draw.rect(tx, ty, iw, 1, L.HAIR)
		L.T("CLUES", tx, ty + 13, 10, "condensed", L.DIM, nil, 2.0)
		L.T(tostring(m.found or #clues), tx + L.W("CLUES", 10, "condensed", 2.0) + 10, ty + 13, 10, "condensed", col, nil, 2.0)
		ty += 34
		for i, c in clues do
			local cy = ty + (i - 1) * 20
			local new = math.clamp((c.age or 99) / FRESH_S, 0, 1)
			local cx = tx + (1 - L.ease(new)) * 10
			if c.at ~= "" then
				-- when it was found, on the call's clock
				L.T(c.at, cx, cy + 2, 10, "condensed", if new < 1 then L.fade(col, new) else col, nil, 1.4)
				L.T(c.line, cx + 46, cy, 13, "plain", if new < 1 then L.fade(L.DIM, new) else L.DIM)
			else
				Draw.shape("circle", cx, cy + 5, 6, 6, col)
				L.T(c.line, cx + 16, cy, 13, "plain", L.DIM)
			end
		end
	end
end

function Screens.stop(L: any, m: any, hud: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.stop(L, m, hud)
		return
	end
	local cur = math.clamp(m.step or 2, 1, #STEPS)
	local checks = m.checks or {}
	if L.style == "panels" then
		local x, y, w = 48, 48, 430
		local ch = if #checks > 0 then #checks * 30 + 14 else 0
		local h = 96 + #STEPS * 40 + 58 + ch
		L.panel(x, y, w, h)
		L.light_edge(x, y, h, hud ~= nil and hud.lights == true)
		L.T("TRAFFIC STOP", x + 26, y + 22, 24, "condensed", L.WHITE, nil, 1.2)
		local tail = string.upper(m.plate or "") .. (if m.dist ~= nil then "  ·  " .. m.dist else "")
		L.T(tail, x + w - 24, y + 28, 13, "condensed", L.DIM, "right", 1.0)
		Draw.rect(x + 26, y + 70, w - 50, 1, L.LINE)
		for i, s in STEPS do
			local sy = y + 88 + (i - 1) * 40
			if i > 1 then
				Draw.rect(x + 36, sy - 26, 2, 24, if i <= cur then L.PINK else L.FAINT)
			end
			if i < cur then
				Draw.shape("circle", x + 27, sy - 2, 20, 20, L.PINK)
				Draw.shape("check", x + 31, sy + 3, 12, 10, L.DARK)
				L.T(s, x + 62, sy + 2, 14, "plain", L.FAINT)
			elseif i == cur then
				Draw.shape("ring", x + 25, sy - 4, 24, 24, L.PINK)
				Draw.shape("circle", x + 32, sy + 3, 10, 10, L.PINK)
				L.T(s, x + 62, sy + 2, 15, "bold", L.WHITE)
			else
				Draw.shape("ring", x + 27, sy - 2, 20, 20, L.FAINT)
				L.T(s, x + 62, sy + 2, 14, "plain", L.FAINT)
			end
		end
		L.hint({ "btn_dpad_left" }, "End stop", x + 26, y + h - 50, L.DIM)
		if #checks > 0 then
			Draw.rect(x + 26, y + 88 + #STEPS * 40 - 14, w - 50, 1, L.LINE)
			check_list(L, checks, x + 28, y + 88 + #STEPS * 40, 30, 14, "plain")
		end
		if m.card ~= nil then
			plate_card(L, m.card, L.sw() - 48 - 560, 150)
		end
		return
	end
	local cx = L.sw() / 2
	L.scrim(cx - 330, -50, 660, 180, 0.5)
	L.lightbar(cx, 34, if hud ~= nil and hud.lights then "lights" else "idle")
	L.TS(string.upper(if hud ~= nil then hud.callsign else ""), cx, 54, 14, "condensed", L.WHITE, "center", 3.0)
	local line2 = "TRAFFIC STOP  ·  " .. string.upper(m.plate or "") .. (if m.dist ~= nil then "  ·  " .. string.upper(m.dist) else "")
	L.TS(line2, cx, 78, 10, "condensed", L.DIM, "center", 2.2)
	local x, y = 72, 400
	L.scrim(x - 220, y - 150, 760, 500, 0.5)
	L.scrim(x - 90, y - 80, 480, 340, 0.4) -- deeper behind the words, still with no edges
	L.TS("TRAFFIC STOP", x - 4, y - 44, 10, "condensed", L.ACCENT, nil, 3.0)
	Draw.rect(x + 4, y + 4, 1, (#STEPS - 1) * 44, L.HAIR)
	Draw.rect(x + 4, y + 4, 1, (cur - 1) * 44, L.ACCENT)
	for i, s in STEPS do
		local sy = y + (i - 1) * 44
		local up = string.upper(s)
		if i < cur then
			Draw.shape("circle", x, sy, 9, 9, L.ACCENT)
			L.T(up, x + 26, sy, 11, "condensed", L.FAINT, nil, 2.0)
		elseif i == cur then
			Draw.shape("ring", x - 4, sy - 4, 17, 17, L.ACCENT)
			Draw.shape("circle", x + 1.5, sy + 1.5, 6, 6, L.ACCENT)
			L.T(up, x + 26, sy - 1, 13, "condensed", L.WHITE, nil, 2.0)
		else
			Draw.shape("ring", x, sy, 9, 9, L.FAINT)
			L.T(up, x + 26, sy, 11, "condensed", L.FAINT, nil, 2.0)
		end
	end
	L.hint({ "btn_dpad_left" }, "End stop", x - 4, y + 3 * 44 + 44)
	if #checks > 0 then
		L.scrim(x - 90, y + 200, 480, #checks * 30 + 60, 0.4)
		check_list(L, checks, x, y + 3 * 44 + 96, 30, 11, "condensed", 2.0)
	end
	if m.card ~= nil then
		plate_card(L, m.card, L.sw() - 560, 180)
	end
end

-- Talking to someone: what you know over them, what you can say in a list ------------

local function talk_keys(m: any): { { any } }
	return m.keys or { { { "btn_dpad_down" }, "Pick" }, { { "btn_dpad_right" }, "Say" }, { { "btn_dpad_left" }, "Close" } }
end

-- Who says a subtitle, in colour: you in the look's accent, who you talk to in
-- white, a result (an ID, a find) faint.
local function said_color(L: any, kind: string?): any
	if kind == "me" then
		return L.ACCENT
	elseif kind == "info" then
		return L.FAINT
	end
	return L.WHITE
end
Screens.said_color = said_color

-- Whether a subtitle's letters fit in what this frame has left of the kit's
-- pieces (a letter each, ~360 a frame): a line cut short reads wrong, so it
-- waits for a frame with room instead (the talk list's rows come first).
local SUB_PIECES = 352
local function sub_fits(L: any, line: string, w: number, cap: number): boolean
	local Draw = L.Draw
	if type(Draw.count) ~= "function" then
		return true
	end
	local n = 0
	for _, l in L.wrap(line, w, cap, 3).lines do
		local _, k = string.gsub(l, "%S", "")
		n += k
	end
	return n + 12 <= SUB_PIECES - Draw.count()
end

function Screens.talk(L: any, m: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.talk(L, m)
		return
	end
	local SW, SH = L.sw(), L.sh()
	local rows = m.rows or {}
	if L.style == "panels" then
		-- the tag: name, then chips that wrap (what they're like, then what the checks found)
		local tw = 446
		local chips = {}
		for _, c in m.checks or {} do
			table.insert(chips, { text = string.upper(c.text), bg = if c.tone == "bad" then L.rgb(236, 64, 74, 0.3)
				elseif c.tone == "warn" then L.rgb(250, 178, 56, 0.2) else L.rgb(52, 196, 118, 0.18), fg = tone_col(L, c.tone) })
		end
		for _, n in m.notes or {} do
			table.insert(chips, { text = string.upper(n.text), bg = if n.warn then L.rgb(250, 178, 56, 0.2) else L.INK3,
				fg = if n.warn then L.AMBER else L.WHITE })
		end
		local chip_rows: { { any } } = {}
		local rw = tw
		for _, c in chips do
			local cw = math.min(L.chip_width(c.text, 11), tw - 44)
			if #chip_rows == 0 or rw + cw > tw - 44 then
				table.insert(chip_rows, {})
				rw = 0
			end
			table.insert(chip_rows[#chip_rows], c)
			rw += cw + 6
		end
		local th = if #chip_rows > 0 then 66 + #chip_rows * 30 + 16 else 70 -- no empty band without notes
		local ow = 560
		local rowh = 42
		local oh = 64 + #rows * rowh + 10
		-- the list sits above the answer's panel (an answer may take three lines)
		local bottom = SH - 220
		if m.subtitle ~= nil then
			bottom = math.min(bottom, SH - 134 - (#L.wrap(m.subtitle.line, 1100, 20, 3).lines - 1) * 30 - 52 - 14)
		end
		local ox, oy = (SW - ow) / 2, bottom - oh
		-- the tag over the person, kept above the list (nothing of it under the list)
		local top = if #rows > 0 then oy else bottom
		local tx, ty = 1120, math.min(300, top - th - 24)
		if m.at ~= nil then
			tx = math.clamp(m.at.x, 260, SW - 260)
			ty = math.clamp(m.at.y - 150, 120, math.max(120, top - th - 24))
		end
		local x = tx - tw / 2
		L.panel(x, ty, tw, th, L.INK2)
		Draw.rect(x, ty, tw, 4, if m.alert then L.AMBER else L.GREEN)
		L.T(L.fit(string.upper(m.name or "Person"), 240, 18, "condensed", 1.0), x + 22, ty + 24, 18, "condensed", L.WHITE, nil, 1.0)
		if m.facts ~= nil then
			L.T(L.fit(string.upper(m.facts), 190, 12, "condensed", 1.0), x + tw - 22, ty + 28, 12, "condensed", L.DIM, "right", 1.0)
		end
		Draw.shape("tri_down", tx - 12, ty + th, 24, 12, L.INK2)
		local function tag_chips()
			for i, row in chip_rows do
				local cx = x + 22
				for _, c in row do
					local text = L.fit(c.text, tw - 60, 11, "condensed")
					if has_room(L, count_letters(text) + 2) then
						cx += L.chip(text, cx, ty + 66 + (i - 1) * 30, c.bg, c.fg, 11) + 6
					end
				end
			end
		end

		if #rows > 0 then
			L.panel(ox, oy, ow, oh)
			L.T(string.upper(m.title or "Talk"), ox + 26, oy + 24, 16, "condensed", L.WHITE, nil, 1.2)
		end
		local GROUP_BG = { CHECK = L.rgb(64, 132, 255, 0.28), DECIDE = L.rgb(250, 178, 56, 0.22), ORDER = L.rgb(236, 64, 74, 0.3) }
		for i, q in rows do
			local ry = oy + 64 + (i - 1) * rowh
			local on = i == m.hl
			if on then
				local gy = glide(L, "talk", ry)
				Draw.rect(ox, gy - 6, ow, rowh - 2, L.rgb(255, 255, 255, 0.08))
				Draw.rect(ox, gy - 6, 4, rowh - 2, L.PINK)
			end
			local label = if q.result ~= nil then q.result.tag elseif q.done then "ASKED" else q.group
			local lw = L.chip_width(label, 10)
			if q.result ~= nil then
				L.chip(label, ox + 26 + (78 - lw), ry + 1, L.INK3, tone_col(L, q.result.tone), 10)
			else
				L.chip(label, ox + 26 + (78 - lw), ry + 1, GROUP_BG[q.group] or L.INK3, if q.done or q.off then L.FAINT else L.WHITE, 10)
			end
			local words = L.fit(q.words, ow - 122 - 40, 15, if on then "bold" else "plain")
			L.T(words, ox + 122, ry + 6, 15, if on then "bold" else "plain", if q.done or q.off then L.FAINT else L.WHITE)
			if q.done then
				Draw.shape("check", ox + 122 + L.W(words, 15, if on then "bold" else "plain") + 12, ry + 8, 14, 11, L.FAINT)
			end
		end
		L.hints(talk_keys(m), SW - 48, SH - 76, true)
		if m.subtitle ~= nil and sub_fits(L, m.subtitle.line, 1100, 20) then
			L.subtitle(m.subtitle.who, m.subtitle.line, SW / 2, SH - 134, said_color(L, m.subtitle.kind), 1100)
		end
		tag_chips() -- after the list, the keys and what's said: drawn whole while the frame has room
		return
	end
	-- the tag: name, facts, then lines that wrap: what they're like, what the checks found
	local items_n, items_c = {}, {}
	for _, n in m.notes or {} do
		table.insert(items_n, { text = string.upper(n.text), col = L.ACCENT })
	end
	for _, c in m.checks or {} do
		table.insert(items_c, { text = string.upper(c.text), col = tone_col(L, c.tone) })
	end
	local SEP = "  ·  "
	local lines_n = flow_lines(L, items_n, 440, 9, 2.0, SEP, 2)
	local lines_c = flow_lines(L, items_c, 440, 9, 2.0, SEP, 3)
	local extra = math.max(#lines_n + #lines_c - 1, 0) * 18
	local qx = SW / 2 - 170
	local qy = SH - 220 - #rows * 36 - 40
	-- the tag over the person, kept above the list's title
	local hi = if #rows > 0 then qy - 40 - 30 - 73 - extra else SH - 620 - extra
	local tx, ty = 1120, math.min(300, hi)
	if m.at ~= nil then
		tx = math.clamp(m.at.x, 260, SW - 260)
		ty = math.clamp(m.at.y - 150 - extra, 120, math.max(120, hi))
	end
	L.backdrop(tx - 220, ty - 4, 440, 60 + extra)
	L.TS(L.fit(string.upper(m.name or "Person"), 420, 13, "condensed", 2.0), tx, ty, 13, "condensed", L.WHITE, "center", 2.0)
	if m.facts ~= nil then
		L.T(L.fit(string.upper(m.facts), 440, 9, "condensed", 2.0), tx, ty + 22, 9, "condensed", L.DIM, "center", 2.0)
	end
	Draw.line(tx - 7, ty + 64 + extra, tx, ty + 73 + extra, 2, L.WHITE)
	Draw.line(tx + 7, ty + 64 + extra, tx, ty + 73 + extra, 2, L.WHITE)

	if #rows > 0 then
		L.shade_bottom(qy - 200, 0.6, 180)
		L.TS(string.upper(m.title or "Talk"), qx, qy - 40, 10, "condensed", L.ACCENT, nil, 3.0)
	elseif m.subtitle ~= nil then
		L.shade_bottom(SH - 420, 0.6, 180) -- the answer alone: the screen's bottom darkened behind it
	end
	for i, q in rows do
		local y = qy + (i - 1) * 36
		local on = i == m.hl
		local label = if q.result ~= nil then q.result.tag elseif q.done then "ASKED" else q.group
		L.T(label, qx - 24, y + (if on then 5 else 3), 9, "condensed",
			if q.result ~= nil then tone_col(L, q.result.tone) elseif on then L.ACCENT else L.FAINT, "right", 2.4)
		if on then
			Draw.rect(qx - 12, glide(L, "talk", y), 3, 22, L.ACCENT)
			L.T(L.fit(q.words, 470, 18), qx, y, 18, "plain", if q.off then L.DIM else L.WHITE)
		else
			local words = L.fit(q.words, 470, 15)
			L.T(words, qx, y + 2, 15, "plain", if q.done or q.off then L.FAINT else L.DIM)
			if q.done then
				Draw.shape("check", qx + L.W(words, 15) + 10, y + 4, 12, 9, L.FAINT)
			end
		end
	end
	L.hints(talk_keys(m), SW - 64, SH - 62, true)
	if m.subtitle ~= nil and sub_fits(L, m.subtitle.line, 980, 20) then
		L.subtitle(m.subtitle.who, m.subtitle.line, SW / 2, SH - 120, said_color(L, m.subtitle.kind))
	end
	-- the tag's lines after the list, the keys and what's said: each drawn whole while the frame has room
	draw_flow(L, lines_c, tx, ty + 40 + #lines_n * 18, 9, 2.0, SEP, 18) -- what the checks found first: the notes may wait
	draw_flow(L, lines_n, tx, ty + 40, 9, 2.0, SEP, 18)
end

-- What's said with no talk list up (someone answers as you walk up, a line
-- while you do something): at the same place as on the talk screen, the
-- bottom middle. m: {who, line, kind ("me", "them", "info"), a}. The bottom
-- lines (Screens.notes) wait while it's up (display.luau).
function Screens.subtitle(L: any, m: any)
	if L.style == "bodycam" then
		Body.subtitle(L, m)
		return
	end
	local SW, SH = L.sw(), L.sh()
	if L.style == "panels" then
		if sub_fits(L, m.line or "", 1100, 20) then
			L.subtitle(m.who or "", m.line or "", SW / 2, SH - 134, said_color(L, m.kind), 1100)
		end
		return
	end
	L.shade_bottom(SH - 330, 0.5 * (m.a or 1), 160)
	if sub_fits(L, m.line or "", 980, 20) then
		L.subtitle(m.who or "", m.line or "", SW / 2, SH - 120, said_color(L, m.kind))
	end
end

-- Backup: the unit strip, and the radio's other pages as a list ---------------------

local function strip_keys(): { { any } }
	return { { { "btn_dpad_right" }, "Choose" }, { { "btn_dpad_up" }, "Send" }, { { "btn_dpad_down" }, "Close" } }
end

local function slot_icon(L: any, s: any, x: number, y: number, tint: any)
	if s.icon ~= nil and L.unit_icon(s.icon, x, y, tint) then
		return
	end
	L.glyph(s.glyph or "", x, y, tint)
end

local function strip_window(count: number, selected: number, width: number, pitch: number): (number, number)
	local visible = math.min(count, math.max(1, math.floor((width - 96) / pitch)))
	local first = math.clamp(selected - math.floor(visible / 2), 1, math.max(1, count - visible + 1))
	return first, visible
end

function Screens.strip(L: any, m: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.strip(L, m)
		return
	end
	local SW, SH = L.sw(), L.sh()
	local slots = m.slots or {}
	local sel = math.clamp(m.sel or 1, 1, math.max(1, #slots))
	local code = if m.code3 then "CODE 3" else "CODE 2"
	if L.style == "panels" then
		local cw, ch, gap = 172, 158, 10
		local first, visible = strip_window(#slots, sel, SW, cw + gap)
		local total = visible * cw + math.max(0, visible - 1) * gap
		local x0 = (SW - total) / 2
		local y = SH - 300
		local dw, dh = 620, 128
		local dx, dy = (SW - dw) / 2, y - dh - 18
		L.panel(dx, dy, dw, dh, L.INK2)
		L.light_edge(dx, dy, dh, m.code3 == true)
		L.T(L.fit(string.upper(m.head or ""), dw - 230, 26, "condensed", 1.2), dx + 34, dy + 26, 26, "condensed", L.WHITE, nil, 1.2)
		L.T(L.fit(m.sub or "", dw - 68, 15), dx + 34, dy + 80, 15, "plain", L.DIM)
		local rw = L.chip_width(code)
		L.chip(code, dx + dw - 30 - rw, dy + 27, if m.code3 then L.RED else L.BLUE)
		L.T("RESPONSE", dx + dw - 30 - rw - 12, dy + 31, 12, "condensed", L.DIM, "right", 1.0)
		for i = first, first + visible - 1 do
			local s = slots[i]
			local sx = x0 + (i - first) * (cw + gap)
			local on = i == sel
			L.panel(sx, y, cw, ch, if on then L.INK3 else L.INK)
			if on then
				Draw.rect(glide(L, "strip", sx), y, cw, 4, L.PINK)
			end
			local tint = if on then L.rgb(255, 255, 255) elseif s.busy or s.off then L.rgb(150, 152, 160, 0.45) else L.rgb(190, 194, 204, 0.9)
			slot_icon(L, s, sx + cw / 2 - 64, y + 20, tint)
			L.T(L.fit(string.upper(s.label), cw - 16, 13, "condensed", 1.0), sx + cw / 2, y + 98, 13, "condensed",
				if s.busy or s.off then L.FAINT else L.WHITE, "center", 1.0)
			if s.status ~= nil and s.status ~= "" then
				local st = string.upper(s.status)
				local tw = L.chip_width(st, 11)
				local free = not (s.busy or s.off)
				L.chip(st, sx + cw / 2 - tw / 2, y + 120, if free then L.GREEN else L.INK3, if free then L.DARK else L.FAINT, 11)
			end
		end
		if visible < #slots then L.T(string.format("%d / %d", sel, #slots), x0, y + ch + 12, 11, "plain", L.DIM) end
		L.hints(strip_keys(), SW - 48, SH - 76, true)
		return
	end
	local slot = 184
	local first, visible = strip_window(#slots, sel, SW, slot)
	local x0 = SW / 2 - slot * visible / 2
	local y = SH - 262
	-- The bottom of the screen darkens under the strip, across its whole width
	-- and with a soft top, so the words and pictures read over a bright street.
	-- (A dark box with soft edges looked like a slab over the world, live.)
	L.shade_bottom(y - 300, 0.55, 200)
	L.T(L.fit(string.upper(m.head or ""), 1100, 28, "condensed", 1.6), SW / 2, y - 150, 28, "condensed", L.WHITE, "center", 1.6)
	L.T(L.fit(m.sub or "", 1000, 15), SW / 2, y - 106, 15, "plain", L.DIM, "center")
	L.T(code, SW / 2, y - 67, 12, "condensed", if m.code3 then L.CORAL else L.DIM, "center", 2.4)
	for i = first, first + visible - 1 do
		local s = slots[i]
		local sx = x0 + (i - first) * slot
		local mid = sx + slot / 2
		local on = i == sel
		local dull = s.busy or s.off
		local tint = if on then L.rgb(255, 255, 255) elseif dull then L.rgb(150, 152, 160, 0.4) else L.rgb(168, 172, 182, 0.9)
		Draw.shape("soft", mid - 60, y + 52, 120, 18, L.rgb(0, 0, 0, if on then 0.5 else 0.3))
		slot_icon(L, s, mid - 64, y, tint)
		L.T(L.fit(string.upper(s.label), slot - 12, 11, "condensed", 2.0), mid, y + 82, 11, "condensed",
			if on then L.WHITE elseif dull then L.FAINT else L.DIM, "center", 2.0)
		if s.status ~= nil and s.status ~= "" then
			L.T(L.fit(string.upper(s.status), slot - 12, 9, "condensed", 2.0), mid, y + 102, 9, "condensed",
				if on then L.ACCENT elseif dull then L.fade(L.CORAL, 0.6) else L.FAINT, "center", 2.0)
		end
		if on then
			Draw.rect(glide(L, "strip", mid) - 52, y + 126, 104, 2, L.ACCENT)
		end
	end
	if visible < #slots then L.T(string.format("%d / %d", sel, #slots), x0, y + 148, 11, "plain", L.DIM) end
	local keys = strip_keys()
	L.hints(keys, SW / 2 - L.hints_width(keys) / 2, y + 156)
end

-- The radio's list pages (more, units on call) in the same look.
local function list_words(L: any, words: string, width: number, cap: number, face: string): ({ string }, number)
	if L.W(words, cap, face) <= width then return { words }, cap end
	return L.wrap(words, width, 13, 2, face).lines, 13
end

local function draw_list_words(L: any, lines: { string }, x: number, y: number, cap: number, face: string, color: any)
	local line_y = y + (if #lines == 1 then 7 else 1)
	for i, words in lines do
		L.T(words, x, line_y + (i - 1) * 17, cap, face, color)
	end
end

function Screens.list(L: any, m: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.list(L, m)
		return
	end
	local rows = m.rows or {}
	local n = #rows
	local visible = m.visible or 9
	local top = m.top or 1
	local shown = math.min(n, visible)
	local keys = { { { "btn_dpad_left" }, m.back or "Close" }, { { "btn_dpad_right" }, "Select" } }
	local pitch = 38
	local w = math.min(560, L.sw() - 96)
	local h = 70 + shown * pitch + (if n > visible then 30 else 0) + 56
	local x, y = 48, (L.sh() - h) / 2
	if L.style == "panels" then
		L.panel(x, y, w, h, L.INK2)
		L.light_edge(x, y, h, m.value_hot == true)
		L.T(string.upper(m.title or ""), x + 28, y + 24, 22, "condensed", L.WHITE, nil, 1.2)
		if m.value ~= nil then
			local vw = L.chip_width(string.upper(m.value))
			L.chip(string.upper(m.value), x + w - 22 - vw, y + 22, if m.value_hot then L.RED else L.INK3)
		end
	else
		-- The left of the screen darkens behind the list, full height and with
		-- a soft right side, as the strip's bottom does.
		L.shade_left(x + w + 40, 0.55, 240)
		L.T(string.upper(m.title or ""), x + 4, y + 24, 12, "condensed", L.ACCENT, nil, 3.0)
		if m.value ~= nil then
			L.T(string.upper(m.value), x + w - 10, y + 24, 12, "condensed", if m.value_hot then L.CORAL else L.DIM, "right", 2.4)
		end
		Draw.rect(x + 4, y + 52, w - 14, 1, L.HAIR)
	end
	local ry = y + 70
	for i = top, math.min(n, top + visible - 1) do
		local r = rows[i]
		local on = i == m.hl
		if L.style == "panels" then
			if on then
				local gy = glide(L, "list", ry)
				Draw.rect(x + 5, gy - 4, w - 5, pitch - 2, L.rgb(255, 255, 255, 0.08))
				Draw.rect(x + 5, gy - 4, 4, pitch - 2, L.PINK)
			end
			local face = if on then "bold" else "plain"
			local lines, cap = list_words(L, r.words, w - 60, 15, face)
			draw_list_words(L, lines, x + 28, ry, cap, face, if r.off then L.FAINT else L.WHITE)
		else
			if on then
				Draw.rect(x - 8, glide(L, "list", ry) + 3, 3, 22, L.ACCENT)
			end
			local lines, cap = list_words(L, r.words, w - 20, if on then 17 else 15, "plain")
			draw_list_words(L, lines, x + 4, ry, cap, "plain", if r.off then L.FAINT elseif on then L.WHITE else L.DIM)
		end
		ry += pitch
	end
	if n > visible then
		L.T(string.format("%d / %d", m.hl, n), x + (if L.style == "panels" then 28 else 4), ry + 6, 11, "plain", L.FAINT)
		ry += 30
	end
	L.hints(keys, x + w - 14, ry + 12, true)
end

-- Pursuit --------------------------------------------------------------------------

local function marker(L: any, at: any, dist: string?, c: any)
	local Draw = L.Draw
	local x, y = at.x, at.y
	if L.style == "panels" then
		L.panel(x - 70, y - 62, 140, 44, L.INK)
		L.T("SUSPECT", x, y - 54, 13, "condensed", L.RED, "center", 1.4)
		if dist ~= nil then
			L.T(dist, x, y - 34, 11, "condensed", L.DIM, "center", 1.0)
		end
		Draw.shape("tri_down", x - 9, y - 14, 18, 14, L.RED)
		return
	end
	Draw.line(x - 7, y - 9, x, y, 2, c)
	Draw.line(x + 7, y - 9, x, y, 2, c)
	if dist ~= nil then
		L.TS(dist, x, y - 26, 10, "condensed", L.rgb(255, 255, 255, 0.85), "center", 1.6)
	end
end

function Screens.pursuit(L: any, m: any, hud: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.pursuit(L, m, hud)
		return
	end
	local SW, SH = L.sw(), L.sh()
	local lost = m.lost_at or 450
	local d = m.dist
	local f = if d ~= nil then math.clamp(d / lost, 0, 1) else 0
	local dtext = if d ~= nil then string.format("%d M", math.floor(d + 0.5)) else nil
	local keys = { { { "btn_dpad_down" }, "Double-tap: backup" } }
	if L.style == "panels" then
		if hud ~= nil then
			compact_hud(L, hud, "PURSUIT", L.RED)
		end
		local w = 780
		local x, y = (SW - w) / 2, 40
		L.panel(x, y, w, 150, L.INK)
		L.light_edge(x, y, 150, true)
		Draw.shape("circle", x + 28, y + 26, 14, 14, if math.floor(L.t * 3) % 2 == 0 then L.RED else L.rgb(236, 64, 74, 0.35))
		L.T("PURSUIT", x + 52, y + 22, 22, "condensed", L.WHITE, nil, 1.4)
		L.T(m.time or "", x + w - 26, y + 22, 22, "condensed", L.DIM, "right", 1.0)
		local car = string.upper(m.car or "Vehicle") .. (if m.plate ~= nil then "  ·  " .. string.upper(m.plate) else "")
		L.T(L.fit(car, w - 56, 12, "condensed", 1.0), x + 28, y + 62, 12, "condensed", L.DIM, nil, 1.0)
		local bx, by, bw = x + 28, y + 104, w - 56
		Draw.rect(bx, by, bw, 4, L.rgb(255, 255, 255, 0.14))
		Draw.rect(bx, by, bw * f, 4, L.WHITE)
		Draw.rect(bx + bw * 0.78, by, bw * 0.22, 4, L.rgb(236, 64, 74, 0.45))
		if dtext ~= nil then
			Draw.shape("tri_down", bx + bw * f - 9, by - 18, 18, 14, L.RED)
			-- clear of YOU on the left and LOST AT on the right
			L.T(dtext, math.clamp(bx + bw * f, bx + 72, bx + bw - 150), by + 18, 12, "condensed", L.WHITE, "center", 1.0)
		end
		L.T("YOU", bx, by + 18, 12, "condensed", L.FAINT, nil, 1.0)
		L.T(string.format("LOST AT %d M", lost), bx + bw, by + 18, 12, "condensed", L.RED, "right", 1.0)
		if m.radio ~= nil and #m.radio > 0 then
			radio_log(L, m.radio, SW - 48 - 430, 240)
		end
		if m.at ~= nil then
			marker(L, m.at, dtext, L.RED)
		end
		L.hints(keys, SW - 48, SH - 70, true)
		return
	end
	local cx = SW / 2
	L.scrim(cx - 420, -70, 840, 280, 0.5)
	L.lightbar(cx, 34, "lights")
	L.TS("PURSUIT", cx - 12, 54, 14, "condensed", L.CORAL, "right", 3.0)
	Draw.rect(cx, 54, 1, 14, L.HAIR)
	L.TS(m.time or "", cx + 12, 54, 14, "condensed", L.WHITE, nil, 2.0)
	local car = string.upper(m.car or "Vehicle") .. (if m.plate ~= nil then "  ·  " .. string.upper(m.plate) else "")
	L.TS(L.fit(car, 760, 10, "condensed", 2.2), cx, 78, 10, "condensed", L.DIM, "center", 2.2)
	local lx, lw, ly = cx - 210, 420, 116
	Draw.rect(lx, ly, lw * 0.78, 1, L.HAIR)
	for k = 0, 9 do
		Draw.rect(lx + lw * 0.78 + k * 9.3, ly, 5, 1, L.fade(L.CORAL, 0.7))
	end
	if dtext ~= nil then
		Draw.rect(lx, ly, lw * f, 1, L.WHITE)
		Draw.shape("circle", lx + lw * f - 4, ly - 4, 9, 9, L.WHITE)
		L.TS(dtext, math.clamp(lx + lw * f, lx + 62, lx + lw - 66), ly + 13, 10, "condensed", L.WHITE, "center", 1.6)
	end
	L.TS("YOU", lx, ly + 13, 10, "condensed", L.FAINT, nil, 1.6)
	L.TS("LOST", lx + lw, ly + 13, 10, "condensed", L.CORAL, "right", 1.6)
	if m.radio ~= nil and #m.radio > 0 then
		radio_log(L, m.radio, 64, 420)
	end
	if m.at ~= nil then
		marker(L, m.at, dtext, L.CORAL)
	end
	L.hints(keys, SW - 64, SH - 62, true)
end

-- End of shift: rank points --------------------------------------------------------

function Screens.shift(L: any, m: any)
	local Draw = L.Draw
	if L.style == "bodycam" then
		Body.shift(L, m)
		return
	end
	local SW, SH = L.sw(), L.sh()
	local before, after = math.clamp(m.before or 0, 0, 1), math.clamp(m.after or 0, 0, 1)
	local gained = string.format("%+d", m.points or 0)
	local next_line = if m.next ~= nil then string.format("%d more to %s", m.to_next, m.next) else "The top rank"
	local keys = { { { "btn_a" }, "Sign off" } }
	if L.style == "panels" then
		Draw.rect(0, 0, SW, SH, L.rgb(8, 8, 14, 0.62))
		local w, h = 1240, 660
		local x, y = (SW - w) / 2, (SH - h) / 2 - 10
		L.panel(x, y, w, h, L.INK2)
		L.light_edge(x, y, h, false)
		L.T("SHIFT REPORT", x + 48, y + 46, 40, "condensed", L.WHITE, nil, 1.4)
		L.T(string.upper(m.callsign .. "  ·  " .. m.agency .. "  ·  " .. m.length), x + 48, y + 104, 13, "condensed", L.DIM, nil, 1.2)
		if m.verdict ~= nil then
			local vw = L.chip_width(string.upper(m.verdict), 13)
			L.chip(string.upper(m.verdict), x + w - 48 - vw, y + 46, if (m.points or 0) > 0 then L.GREEN else L.INK3,
				if (m.points or 0) > 0 then L.DARK else L.WHITE, 13)
		end
		Draw.rect(x + 48, y + 140, w - 96, 1, L.LINE)
		for i, s in m.stats or {} do
			local sy = y + 180 + (i - 1) * 66
			L.T(tostring(s.n), x + 48, sy, 34, "condensed", L.WHITE, nil, 0.5)
			L.T(string.upper(s.label), x + 48 + math.max(74, L.W(tostring(s.n), 34, "condensed", 0.5) + 18), sy + 12, 12,
				"condensed", L.DIM, nil, 1.4)
			if i < #m.stats then
				Draw.rect(x + 48, sy + 50, 250, 1, L.LINE)
			end
		end
		local cx, cy, r = x + w / 2 - 40, y + 360, 132
		local N = 44
		for i = 0, N - 1 do
			local a = -math.pi / 2 + (i + 0.5) / N * math.pi * 2
			local f = (i + 0.5) / N
			local c = if f <= before then L.rgb(253, 138, 180, 0.42) elseif f <= after then L.PINK else L.rgb(255, 255, 255, 0.14)
			Draw.shape("circle", cx + math.cos(a) * r - 5, cy + math.sin(a) * r - 5, 10, 10, c)
		end
		L.T(gained, cx, cy - 40, 52, "condensed", L.PINK, "center", 0.8)
		L.T("RANK POINTS TONIGHT", cx, cy + 28, 11, "condensed", L.DIM, "center", 1.4)
		L.T(string.upper(m.rank), cx, cy + r + 34, 16, "condensed", L.WHITE, "center", 1.2)
		L.T(next_line, cx, cy + r + 62, 14, "plain", L.DIM, "center")
		local bx, bw = x + w - 48 - 400, 400
		L.T("WHERE THE POINTS CAME FROM", bx, y + 180, 12, "condensed", L.DIM, nil, 1.2)
		for i, l in m.lines or {} do
			local ly = y + 222 + (i - 1) * 52
			L.T(L.fit(l.words, bw - 90, 15), bx, ly + 6, 15, "plain", L.WHITE)
			local p = string.format("%+d", l.points)
			local tw = L.chip_width(p, 13)
			L.chip(p, bx + bw - tw, ly, if l.points >= 0 then L.rgb(253, 138, 180, 0.18) else L.INK3, if l.points >= 0 then L.PINK else L.FAINT, 13)
			if i < #m.lines then
				Draw.rect(bx, ly + 40, bw, 1, L.LINE)
			end
		end
		L.hints(keys, x + w - 48, y + h - 64, true)
		return
	end
	Draw.rect(0, 0, SW, SH, L.rgb(6, 6, 10, 0.72))
	local cx, cy, r = SW / 2, 470, 150
	L.T(string.upper("Off duty  ·  " .. m.callsign .. "  ·  " .. m.length), cx, 150, 11, "condensed", L.DIM, "center", 3.0)
	local N = 36
	local step = math.pi * 2 / N
	for k = 0, N - 1 do
		local a1 = -math.pi / 2 + k * step + step * 0.18
		local a2 = a1 + step * 0.64
		local f = (k + 0.5) / N
		local c = if f <= before then L.fade(L.ACCENT, 0.4) elseif f <= after then L.ACCENT else L.rgb(255, 255, 255, 0.14)
		Draw.line(cx + math.cos(a1) * r, cy + math.sin(a1) * r, cx + math.cos(a2) * r, cy + math.sin(a2) * r, 6, c)
	end
	L.T(gained, cx, cy - 44, 56, "condensed", L.ACCENT, "center", 1.0)
	L.T("RANK POINTS TONIGHT", cx, cy + 26, 9, "condensed", L.FAINT, "center", 2.4)
	L.T(string.upper(m.rank), cx, cy + r + 44, 14, "condensed", L.WHITE, "center", 2.4)
	L.T(next_line, cx, cy + r + 72, 14, "plain", L.DIM, "center")
	local bx, bw = cx + 290, 420
	L.T("WHERE THEY CAME FROM", bx, cy - 140, 9, "condensed", L.FAINT, nil, 2.4)
	for i, l in m.lines or {} do
		local y = cy - 104 + (i - 1) * 44
		L.T(L.fit(l.words, bw - 70, 15), bx, y, 15, "plain", L.WHITE)
		L.T(string.format("%+d", l.points), bx + bw, y, 15, "condensed", if l.points >= 0 then L.ACCENT else L.FAINT, "right", 1.0)
		Draw.rect(bx, y + 30, bw, 1, L.rgb(255, 255, 255, 0.1))
	end
	local sx = cx - 290
	L.T("THE SHIFT", sx, cy - 140, 9, "condensed", L.FAINT, "right", 2.4)
	for i, st in m.stats or {} do
		local y = cy - 104 + (i - 1) * 44
		local label = string.upper(st.label)
		L.T(label, sx, y + 3, 10, "condensed", L.DIM, "right", 2.4)
		L.T(tostring(st.n), sx - L.W(label, 10, "condensed", 2.4) - 18, y - 2, 20, "condensed", L.WHITE, "right", 1.0)
		Draw.rect(sx - 200, y + 30, 200, 1, L.rgb(255, 255, 255, 0.1))
	end
	L.hints(keys, cx - L.hints_width(keys) / 2, cy + r + 150)
end

-- Lines and notices ----------------------------------------------------------------

-- What the game's tip box, cards and big messages showed, in the look
-- (display.luau hands them over from police_duty's HUD). m: {lines = {{text,
-- a}} newest last, card = {title, body, a}?, big = {title, body, a}?}, `a`
-- how far each has faded in. Each is drawn whole or not at all, in the pieces
-- the screen under it left this frame (the game draws ~400 a frame, a letter
-- each): one that doesn't fit waits. Places: the big one in the middle,
-- under the top screens; a card at the top right, above a stop's plate card;
-- lines at the bottom middle, newest lowest. Returns whether the big one and
-- the card were drawn, and how many lines (newest first).
local PIECES = 352 -- of the kit's 360 a frame
local function letters(text: string): number
	local _, n = string.gsub(text, "%S", "")
	return n
end
local function all_letters(said: any): number
	local n = 0
	for _, l in said.lines do
		n += letters(l)
	end
	return n
end

function Screens.notes(L: any, m: any): (boolean, boolean, number)
	local Draw = L.Draw
	if L.style == "bodycam" then
		return Body.notes(L, m)
	end
	local SW, SH = L.sw(), L.sh()
	local room = PIECES - (if type(Draw.count) == "function" then Draw.count() else 0)
	local panels = L.style == "panels"
	local drew_big, drew_card, drew_lines = false, false, 0
	local b = m.big
	if b ~= nil then
		local title = string.upper(b.title)
		local cx, y, a = SW / 2, 272, b.a
		if panels then
			local said = L.wrap(b.body, 640, 15, 3)
			local cost = 2 + letters(title) + all_letters(said)
			if cost <= room then
				room -= cost
				drew_big = true
				local n = #said.lines
				local w = math.max(520, L.W(title, 30, "condensed", 1.4) + 96, said.w + 96)
				local h = if n > 0 then 82 + (n - 1) * 24 + 15 + 30 else 90
				L.panel(cx - w / 2, y, w, h, L.fade(L.INK2, a))
				Draw.rect(cx - w / 2, y, w, 6, L.fade(L.PINK, a))
				L.T(title, cx, y + 30, 30, "condensed", L.fade(L.WHITE, a), "center", 1.4)
				for i, l in said.lines do
					L.T(l, cx, y + 82 + (i - 1) * 24, 15, "plain", L.fade(L.DIM, a), "center")
				end
			end
		else
			local said = L.wrap(b.body, 760, 16, 3)
			local cost = 3 + 2 * letters(title) + all_letters(said)
			if cost <= room then
				room -= cost
				drew_big = true
				local n = #said.lines
				local bw = math.max(L.W(title, 32, "condensed", 2.0), said.w)
				local h = if n > 0 then 64 + (n - 1) * 27 + 16 else 32
				L.backdrop(cx - bw / 2, y, bw, h, a)
				L.TS(title, cx, y, 32, "condensed", L.fade(L.WHITE, a), "center", 2.0)
				Draw.rect(cx - 50, y + 48, 100, 1, L.fade(L.ACCENT, a))
				for i, l in said.lines do
					L.T(l, cx, y + 64 + (i - 1) * 27, 16, "plain", L.fade(L.WHITE, 0.92 * a), "center")
				end
			end
		end
	end
	local c = m.card
	if c ~= nil then
		local title = string.upper(c.title)
		local a = c.a
		if panels then
			local w = 430
			local x, y = SW - 48 - w, 40
			local head = L.fit(title, w - 48, 12, "condensed", 1.2)
			local said = L.wrap(c.body, w - 48, 13, 3)
			local cost = 2 + letters(head) + all_letters(said)
			if cost <= room then
				room -= cost
				drew_card = true
				local n = #said.lines
				local h = if n > 0 then 38 + (n - 1) * 20 + 13 + 17 else 45 -- 3 lines end above a stop's plate card
				L.panel(x, y, w, h, L.fade(L.INK, a))
				Draw.rect(x, y, 4, h, L.fade(L.PINK, a))
				L.T(head, x + 24, y + 16, 12, "condensed", L.fade(L.PINK, a), nil, 1.2)
				for i, l in said.lines do
					L.T(l, x + 24, y + 38 + (i - 1) * 20, 13, "plain", L.fade(L.WHITE, a))
				end
			end
		else
			local xr, y = SW - 64, 48
			local head = L.fit(title, 460, 11, "condensed", 2.2)
			local said = L.wrap(c.body, 460, 15, 3)
			local cost = 3 + letters(head) + all_letters(said)
			if cost <= room then
				room -= cost
				drew_card = true
				local n = #said.lines
				local h = if n > 0 then 24 + (n - 1) * 24 + 15 else 11
				local bw = math.max(L.W(head, 11, "condensed", 2.2), said.w)
				L.backdrop(xr - bw, y, bw, h, a)
				Draw.rect(xr + 14, y - 2, 2, h + 4, L.fade(L.ACCENT, a)) -- a light bar's edge
				L.T(head, xr, y, 11, "condensed", L.fade(L.ACCENT, a), "right", 2.2)
				for i, l in said.lines do
					L.T(l, xr, y + 24 + (i - 1) * 24, 15, "plain", L.fade(L.WHITE, a), "right")
				end
			end
		end
	end
	local ls = m.lines
	if #ls > 0 then
		local cx = SW / 2
		if panels then
			local bottom = SH - 170
			for i = #ls, 1, -1 do
				local said = L.wrap(ls[i].text, 820, 14, 2)
				local cost = 2 + all_letters(said)
				if cost > room then
					break
				end
				room -= cost
				drew_lines += 1
				local n = #said.lines
				local h = 42 + (n - 1) * 22
				local w = said.w + 56
				local y = bottom - h
				local a = ls[i].a * (if i < #ls then 0.7 else 1)
				L.panel(cx - w / 2, y, w, h, L.fade(L.INK, a))
				Draw.rect(cx - w / 2, y, 3, h, L.fade(L.PINK, a))
				for k, l in said.lines do
					L.T(l, cx, y + 14 + (k - 1) * 22, 14, "plain", L.fade(L.WHITE, a), "center")
				end
				bottom = y - 6
			end
		else
			local blocks: { any } = {}
			local cost = 2
			for i = #ls, 1, -1 do
				local said = L.wrap(ls[i].text, 900, 16, 2)
				local more = all_letters(said)
				if cost + more > room then
					break
				end
				cost += more
				table.insert(blocks, 1, { said = said, a = ls[i].a * (if i < #ls then 0.6 else 1) })
			end
			if #blocks > 0 then
				room -= cost
				drew_lines = #blocks
				local total, widest = 0, 0
				for k, bl in blocks do
					total += (if k > 1 then 14 else 0) + (#bl.said.lines - 1) * 26 + 16
					widest = math.max(widest, bl.said.w)
				end
				local y = SH - 180 - total
				L.backdrop(cx - widest / 2, y, widest, total, blocks[#blocks].a)
				for _, bl in blocks do
					for j, l in bl.said.lines do
						L.T(l, cx, y + (j - 1) * 26, 16, "plain", L.fade(L.WHITE, bl.a), "center")
					end
					y += (#bl.said.lines - 1) * 26 + 16 + 14
				end
			end
		end
	end
	return drew_big, drew_card, drew_lines
end

-- The bodycam look -------------------------------------------------------------------

-- (look.luau "bodycam".) Every screen above hands over to one of these. The
-- screen reads as an officer's body camera shows it: a REC stamp top left,
-- viewfinder ticks in the corners, focus brackets around what's picked, a
-- waveform while the radio talks, and captions at the bottom.

local STAMP_X, STAMP_Y = 76, 70

-- Viewfinder ticks in three corners (the map has the bottom left one).
local function body_ticks(L: any, c: any)
	L.focus(40, 36, L.sw() - 80, L.sh() - 72, 30, 2, c, "no_bl")
end
body_ticks = steady(body_ticks)

-- The REC stamp: the dot, what's being recorded (`mode`, in red; nil: REC)
-- and its clock, your lights as two ticks after it, your callsign, and one
-- line under it.
local function body_stamp(L: any, callsign: string, under: string, clock: string, mode: string?, lights: boolean)
	local Draw = L.Draw
	local x, y = STAMP_X, STAMP_Y
	L.shadow(x, y, 300, 84)
	Draw.shape("circle", x, y, 12, 12, L.fade(L.RED, 0.7 + 0.3 * math.abs(math.sin(L.t * 2.2))))
	local lx = x + 22
	local word = mode or "REC"
	L.T(word, lx, y + 1, 10, "condensed", if mode ~= nil then L.RED else L.WHITE, nil, 2.6)
	lx += L.W(word, 10, "condensed", 2.6) + 16
	if clock ~= "" then
		L.T(clock, lx, y + 1, 10, "condensed", L.DIM, nil, 2.2)
		lx += L.W(clock, 10, "condensed", 2.2) + 18
	end
	if lights then
		local flip = math.floor(L.t * 6) % 2 == 0
		Draw.rect(lx, y + 1, 16, 10, if flip then L.RED else L.fade(L.RED, 0.25))
		Draw.rect(lx + 20, y + 1, 16, 10, if flip then L.fade(L.BLUE, 0.25) else L.BLUE)
	end
	L.T(string.upper(callsign), x, y + 30, 24, "condensed", L.WHITE, nil, 1.8)
	if under ~= "" then
		L.T(L.fit(string.upper(under), 520, 10, "condensed", 2.4), x, y + 68, 10, "condensed", L.DIM, nil, 2.4)
	end
end
body_stamp = steady(body_stamp)

-- The radio's last lines under the stamp: who, then what they said. The
-- newest is bright, with a waveform in the margin; at most three, the older
-- ones a line each.
local function body_radio(L: any, entries: { any }, x: number, y: number)
	local last = #entries
	if last == 0 then
		return
	end
	local WRAP = 560
	local said: { any } = {}
	said[last] = L.wrap(entries[last].words, WRAP, 14, 4)
	local first = if #said[last].lines <= 2 then math.max(1, last - 2) else last
	local col, total, widest = 0, 0, 0
	for i = first, last do
		if i < last then
			said[i] = L.wrap(entries[i].words, WRAP, 14, 1)
		end
		col = math.max(col, L.W(string.upper(entries[i].who), 10, "condensed", 1.8))
		total += #said[i].lines * 24 + 6
		widest = math.max(widest, said[i].w)
	end
	L.shadow(x, y, col + 16 + widest, total - 6, 0.9)
	local ey = y
	for i = first, last do
		local e = entries[i]
		local fresh = i == last
		local alpha = if fresh then 1 else 0.6
		local c = if e.dispatch then L.DIM else L.ACCENT
		if fresh then
			L.wave(x - 36, ey + 1, 5, 12, c)
		end
		L.T(string.upper(e.who), x, ey + 3, 10, "condensed", L.fade(c, alpha), nil, 1.8)
		for n, line in said[i].lines do
			L.T(line, x + col + 16, ey + (n - 1) * 24, 14, "plain", L.fade(L.WHITE, alpha))
		end
		ey += #said[i].lines * 24 + 6
	end
end

-- What's said, as a caption: who (small, to the left of the first line) and
-- the words in the middle, ending at `last_y`. Returns the top.
local function body_caption(L: any, who: string, line: string, last_y: number, alpha: number?, who_color: any?): number
	local a = alpha or 1
	local cx = L.sw() / 2
	local said = L.wrap(line, 900, 18, 3)
	local top = last_y - (#said.lines - 1) * 30
	L.shadow(cx - said.w / 2, top, said.w, (#said.lines - 1) * 30 + 18, 1.2, true, a)
	if who ~= "" and #said.lines > 0 then
		L.T(string.upper(who), cx - L.W(said.lines[1], 18) / 2 - 18, top + 5, 10, "condensed", L.fade(who_color or L.ACCENT, a), "right", 1.8)
	end
	for n, l in said.lines do
		L.T(l, cx, top + (n - 1) * 30, 18, "plain", L.fade(L.WHITE, a), "center")
	end
	return top
end

function Body.hud(L: any, m: any)
	body_ticks(L, L.FAINT)
	local mode = if m.status ~= nil and m.status ~= "Patrol" then string.upper(m.status) else nil
	local under = m.agency or ""
	if m.reader ~= nil then
		under = if under ~= "" then under .. "  ·  " .. m.reader else m.reader -- the plate reader's last read
	end
	body_stamp(L, m.callsign or "", under, m.time or "", mode, m.lights == true)
	if not m.slim and m.radio ~= nil and #m.radio > 0 then
		body_radio(L, m.radio, STAMP_X, 196)
	end
end

-- A call: Dispatch's waveform runs out with the time to answer.
function Body.call(L: any, m: any)
	local cx, y = L.sw() / 2, 84
	local frac = if m.total ~= nil and m.total > 0 then math.clamp((m.left or 0) / m.total, 0, 1) else 1
	local title = L.fit(string.upper(m.title or ""), 760, 28, "condensed", 2.0)
	local said = L.wrap(m.text or "", 600, 15, 2)
	-- under the words: how far, what's known, and the time left
	local parts: { { any } } = {}
	if m.dist ~= nil then
		table.insert(parts, { string.upper(m.dist), L.DIM })
	end
	for _, tg in m.tags or {} do
		table.insert(parts, { string.upper(tg.text), if tg.danger then L.RED else L.DIM })
	end
	table.insert(parts, if m.offered then { string.format("ANSWER IN %d S", math.ceil(m.left or 0)), L.WHITE } else { "WAYPOINT SET", L.ACCENT })
	local GAP = 14
	local slash = L.W("/", 11, "condensed")
	local row_w = (#parts - 1) * (slash + GAP * 2)
	for _, p in parts do
		row_w += L.W(p[1], 11, "condensed", 2.2)
	end
	local keys = call_keys(m)
	local by = y + 108 + #said.lines * 27 + 8
	local h = by + 11 - y + (if #keys > 0 then 60 else 0)
	local w = math.max(L.W(title, 28, "condensed", 2.0), said.w, row_w, 420)
	L.shadow(cx - w / 2, y, w, h, 1.1, true)
	local bars = 28
	local ww = bars * 6 - 3
	L.wave(cx - ww / 2, y, bars, 30, L.WHITE, frac)
	L.T("DISPATCH", cx - ww / 2 - 22, y + 10, 10, "condensed", L.DIM, "right", 2.6)
	L.T(string.format("CODE %d", m.code or 2), cx + ww / 2 + 22, y + 10, 10, "condensed", if m.code == 3 then L.RED else L.ACCENT, nil, 2.6)
	L.T(title, cx, y + 56, 28, "condensed", L.WHITE, "center", 2.0)
	for i, l in said.lines do
		L.T(l, cx, y + 108 + (i - 1) * 27, 15, "plain", L.DIM, "center")
	end
	local px = cx - row_w / 2
	for i, p in parts do
		if i > 1 then
			L.T("/", px + GAP, by, 11, "condensed", L.FAINT)
			px += slash + GAP * 2
		end
		L.T(p[1], px, by, 11, "condensed", p[2], nil, 2.2)
		px += L.W(p[1], 11, "condensed", 2.2)
	end
	if #keys > 0 then
		L.hints(keys, cx - L.hints_width(keys) / 2, by + 34)
	end
end

-- A plate check as a tag on the right: a spine with a tick at each end, the
-- plate large, and what Dispatch found under it, a mark by each.
local PLATE_SHORT: { [string]: string } = { ["Driver's licence"] = "Licence", ["You notice"] = "Notice" }

local function body_plate(L: any, card: any, xr: number, py: number)
	local Draw = L.Draw
	local rows = card_rows(L, card)
	local h = 138 + #rows * 32
	L.shadow(xr - 330, py, 330, h, 1.2, true)
	Draw.rect(xr + 18, py, 2, h, L.DIM)
	Draw.rect(xr + 8, py, 10, 2, L.DIM)
	Draw.rect(xr + 8, py + h - 2, 10, 2, L.DIM)
	L.T("PLATE CHECK", xr, py + 2, 11, "condensed", L.DIM, "right", 2.6)
	L.T(L.fit(string.upper(card.plate or ""), 360, 44, "condensed", 3.0), xr, py + 30, 44, "condensed", L.WHITE, "right", 3.0)
	L.T(L.fit(card.model or "Vehicle", 380, 15), xr, py + 96, 15, "plain", L.WHITE, "right")
	for i, r in rows do
		if not has_room(L, count_letters(r[1]) + count_letters(r[2]) + 2) then
			break -- the stop's own list of results has them
		end
		local ry = py + 138 + (i - 1) * 32
		local kind = r[3]
		local col = if kind == "ok" then L.rgb(120, 230, 160) elseif kind == "bad" then L.RED elseif kind == "warn" then L.AMBER else L.FAINT
		if kind == "none" then
			Draw.shape("ring", xr - 10, ry + 2, 11, 11, col)
		else
			Draw.shape("circle", xr - 9, ry + 3, 9, 9, col)
		end
		local face = if kind == "ok" or kind == "none" then "plain" else "bold"
		local value = L.fit(r[2], 250, 13, face)
		L.T(value, xr - 22, ry, 13, face, if kind == "ok" then L.WHITE else col, "right")
		L.T(string.upper(PLATE_SHORT[r[1]] or r[1]), xr - 22 - L.W(value, 13, face) - 14, ry + 2, 10, "condensed", L.DIM, "right", 2.0)
	end
end

function Body.stop(L: any, m: any, hud: any)
	local Draw = L.Draw
	local cur = math.clamp(m.step or 2, 1, #STEPS)
	body_ticks(L, L.FAINT)
	-- under your callsign: the plate and how far the car is (the plate tag has the plate once it's up)
	local under = if m.card == nil and m.plate ~= nil and m.plate ~= "" then "Plate " .. m.plate else ""
	if m.dist ~= nil then
		under = if under ~= "" then under .. "  /  " .. m.dist else m.dist
	end
	body_stamp(L, if hud ~= nil then hud.callsign or "" else "", under, if hud ~= nil then hud.time or "" else "", "TRAFFIC STOP",
		hud ~= nil and hud.lights == true)
	local x, y = STAMP_X, 204
	L.shadow(x, y, 280, #STEPS * 32 + 30, 0.9)
	for i, s in STEPS do
		local ly = y + (i - 1) * 32
		if i < cur then
			Draw.shape("check", x - 1, ly + 1, 13, 13, L.DIM)
			L.T(s, x + 26, ly, 14, "plain", L.rgb(255, 255, 255, 0.62))
		elseif i == cur then
			Draw.rect(x, ly + 6, 14, 3, L.RED)
			L.T(s, x + 26, ly, 14, "bold", L.WHITE)
		else
			Draw.rect(x + 4, ly + 6, 6, 2, L.DIM)
			L.T(s, x + 26, ly, 14, "plain", L.DIM)
		end
	end
	L.hint({ "btn_dpad_left" }, "End stop", x, y + #STEPS * 32 + 8)
	local checks = m.checks or {}
	if #checks > 0 then
		local cy = y + #STEPS * 32 + 60
		L.shadow(x, cy - 10, 320, #checks * 28 + 20, 0.9)
		check_list(L, checks, x, cy, 28, 13, "plain")
	end
	if m.card ~= nil then
		body_plate(L, m.card, L.sw() - 96, 190)
	end
end

-- Talking: who they are over them, what you can say in a list on the right
-- (the pick in focus brackets), and what was said as a caption.
function Body.talk(L: any, m: any)
	local Draw = L.Draw
	local SW, SH = L.sw(), L.sh()
	local items_n, items_c, warn = {}, {}, false
	for _, n in m.notes or {} do
		warn = warn or n.warn == true
	end
	for _, n in m.notes or {} do
		table.insert(items_n, { text = string.upper(n.text), col = if warn then L.AMBER else L.ACCENT })
	end
	for _, c in m.checks or {} do
		table.insert(items_c, { text = string.upper(c.text), col = tone_col(L, c.tone) })
	end
	local SEP = "  /  "
	local lines_n = flow_lines(L, items_n, 440, 10, 2.0, SEP, 2)
	local lines_c = flow_lines(L, items_c, 440, 10, 2.0, SEP, 3)
	local extra = math.max(#lines_n + #lines_c - 1, 0) * 18
	local rows = m.rows or {}
	local x, w, pitch = SW - 640, 540, 40
	local bottom = SH - 290
	local y0 = bottom - #rows * pitch
	-- the tag over the person, kept above the list's title
	local hi = if #rows > 0 then y0 - 38 - 30 - 74 - extra else SH - 620 - extra
	local tx, ty = 1120, math.min(300, hi)
	if m.at ~= nil then
		tx = math.clamp(m.at.x, 260, SW - 260)
		ty = math.clamp(m.at.y - 150 - extra, 120, math.max(120, hi))
	end
	body_ticks(L, L.FAINT)
	if m.hud ~= nil then
		local h = m.hud
		body_stamp(L, h.callsign or "", h.agency or "", h.time or "", if h.status ~= nil and h.status ~= "Patrol" then string.upper(h.status) else nil,
			h.lights == true)
	end
	L.shadow(tx - 150, ty, 300, 52 + extra, 1.1)
	L.T(L.fit(string.upper(m.name or "Person"), 420, 14, "condensed", 2.0), tx, ty, 14, "condensed", L.WHITE, "center", 2.0)
	if m.facts ~= nil then
		L.T(L.fit(string.upper(m.facts), 440, 10, "condensed", 2.0), tx, ty + 24, 10, "condensed", L.DIM, "center", 2.0)
	end
	Draw.rect(tx - 1, ty + 62 + extra, 2, 12, L.WHITE)

	local cut: { string } = {}
	local widest = 0
	for i, q in rows do
		local face = if i == m.hl then "bold" else "plain"
		cut[i] = L.fit(q.words, w - 20, 16, face)
		widest = math.max(widest, L.W(cut[i], 16, face))
	end
	if #rows > 0 then
		L.shadow(x - 70, y0 - 40, widest + 100, #rows * pitch + 80, 1.4, true)
		L.T(string.upper(m.title or "Talk"), x, y0 - 38, 11, "condensed", L.DIM, nil, 2.6)
	end
	for i, q in rows do
		local ry = y0 + (i - 1) * pitch
		local on = i == m.hl
		local face = if on then "bold" else "plain"
		local words = cut[i]
		local ww = L.W(words, 16, face)
		L.T(if q.result ~= nil then q.result.tag elseif q.done then "ASKED" else q.group, x - 28, ry + 4, 10, "condensed",
			if q.result ~= nil then tone_col(L, q.result.tone) elseif on then L.ACCENT else L.FAINT, "right", 2.0)
		if on then
			L.focus(x - 18, glide(L, "talk", ry) - 12, glide(L, "talk_w", ww) + 36, 40, 10, 2, L.ACCENT)
		end
		L.T(words, x, ry, 16, face, if q.done or q.off then L.FAINT elseif on then L.WHITE else L.DIM)
		if q.done then
			Draw.shape("check", x + ww + 12, ry + 3, 13, 10, L.FAINT)
		end
	end
	local keys = talk_keys(m)
	if #rows > 0 then
		L.hints(keys, x, bottom + 14)
	else
		L.hints(keys, SW - 76, SH - 80, true)
	end
	if m.subtitle ~= nil and sub_fits(L, m.subtitle.line or "", 900, 18) then
		body_caption(L, m.subtitle.who or "", m.subtitle.line or "", SH - 150, nil, said_color(L, m.subtitle.kind))
	end
	-- the tag's lines after the list, the keys and what's said: each drawn whole while the frame has room
	draw_flow(L, lines_c, tx, ty + 42 + #lines_n * 18, 10, 2.0, SEP, 18) -- what the checks found first: the notes may wait
	draw_flow(L, lines_n, tx, ty + 42, 10, 2.0, SEP, 18)
end

-- What's said with no talk list up: a caption, as on the talk screen.
function Body.subtitle(L: any, m: any)
	if sub_fits(L, m.line or "", 900, 18) then
		body_caption(L, m.who or "", m.line or "", L.sh() - 150, nil, said_color(L, m.kind))
	end
end

-- Backup: the units in a strip, the pick in focus brackets.
function Body.strip(L: any, m: any)
	local SW, SH = L.sw(), L.sh()
	local slots = m.slots or {}
	local sel = math.clamp(m.sel or 1, 1, math.max(1, #slots))
	local cell, gap = 168, 14
	local first, visible = strip_window(#slots, sel, SW, cell + gap)
	local total = visible * cell + math.max(0, visible - 1) * gap
	local x0, y = (SW - total) / 2, SH - 300
	local hw = math.min(SW - 96, math.max(total, 900))
	local hx = (SW - hw) / 2
	-- the screen's bottom darkens under the strip, as the light bar's does (no edges to see)
	L.shade_bottom(y - 290, 0.55, 200)
	L.T(L.fit(string.upper(m.head or ""), hw - 160, 13, "condensed", 2.4), hx, y - 70, 13, "condensed", L.WHITE, nil, 2.4)
	L.T(if m.code3 then "CODE 3" else "CODE 2", hx + hw, y - 70, 11, "condensed", L.ACCENT, "right", 2.6)
	L.T(L.fit(m.sub or "", hw, 14), hx, y - 42, 14, "plain", L.DIM)
	for i = first, first + visible - 1 do
		local s = slots[i]
		local sx = x0 + (i - first) * (cell + gap)
		local mid = sx + cell / 2
		local on = i == sel
		local dull = s.busy or s.off
		local tint = if on then L.rgb(255, 255, 255) elseif dull then L.rgb(150, 152, 160, 0.4) else L.rgb(176, 180, 190, 0.9)
		slot_icon(L, s, mid - 64, y + 2, tint)
		L.T(L.fit(string.upper(s.label), cell - 12, 11, "condensed", 2.0), mid, y + 80, 11, "condensed",
			if on then L.WHITE elseif dull then L.FAINT else L.DIM, "center", 2.0)
		if s.status ~= nil and s.status ~= "" then
			L.T(L.fit(string.upper(s.status), cell - 12, 10, "condensed", 2.0), mid, y + 102, 10, "condensed",
				if on then L.ACCENT elseif dull then L.fade(L.RED, 0.75) else L.FAINT, "center", 2.0)
		end
		if on then
			L.focus(glide(L, "strip", sx), y - 12, cell, 144, 14, 2, L.ACCENT)
		end
	end
	if visible < #slots then L.T(string.format("%d / %d", sel, #slots), x0, y + 144, 11, "plain", L.DIM) end
	local keys = strip_keys()
	L.hints(keys, SW / 2 - L.hints_width(keys) / 2, y + 150)
end

-- The radio's list pages: the pick in focus brackets.
function Body.list(L: any, m: any)
	local rows = m.rows or {}
	local n = #rows
	local visible = m.visible or 9
	local top = m.top or 1
	local shown = math.min(n, visible)
	local pitch, w = 38, math.min(560, L.sw() - STAMP_X - 48)
	local h = 60 + shown * pitch + (if n > visible then 30 else 0) + 50
	local x, y = STAMP_X, (L.sh() - h) / 2 + 40
	L.shade_left(x + w + 40, 0.55, 240)
	L.T(string.upper(m.title or ""), x, y + 14, 11, "condensed", L.DIM, nil, 2.6)
	if m.value ~= nil then
		L.T(string.upper(m.value), x + w - 10, y + 14, 11, "condensed", if m.value_hot then L.RED else L.ACCENT, "right", 2.4)
	end
	local ry = y + 60
	for i = top, math.min(n, top + visible - 1) do
		local r = rows[i]
		local on = i == m.hl
		local face = if on then "bold" else "plain"
		local lines, cap = list_words(L, r.words, w - 30, 15, face)
		if on then
			local width = 0
			for _, words in lines do width = math.max(width, L.W(words, cap, face)) end
			L.focus(x - 16, glide(L, "list", ry) - 2, glide(L, "list_w", width) + 32, 36, 9, 2, L.ACCENT)
		end
		draw_list_words(L, lines, x, ry, cap, face, if r.off then L.FAINT elseif on then L.WHITE else L.DIM)
		ry += pitch
	end
	if n > visible then
		L.T(string.format("%d / %d", m.hl, n), x, ry + 6, 11, "plain", L.FAINT)
		ry += 30
	end
	L.hints({ { { "btn_dpad_left" }, m.back or "Close" }, { { "btn_dpad_right" }, "Select" } }, x, ry + 14)
end

-- A pursuit: the ticks go red, the distance leads, and the signal bars are
-- how close you are to losing the car (none left at `lost_at`).
function Body.pursuit(L: any, m: any, hud: any)
	local Draw = L.Draw
	local SW, SH = L.sw(), L.sh()
	local lost = m.lost_at or 450
	local d = m.dist
	body_ticks(L, L.fade(L.RED, 0.9))
	body_stamp(L, if hud ~= nil then hud.callsign or "" else "", if hud ~= nil then hud.agency or "" else "", m.time or "", "PURSUIT", true)
	if m.radio ~= nil and #m.radio > 0 then
		body_radio(L, m.radio, STAMP_X, 196)
	end
	local cx, y = SW / 2, 78
	L.shadow(cx - 220, y, 440, 116, 1.1)
	local dist = if d ~= nil then tostring(math.floor(d + 0.5)) else "--"
	local dw = L.W(dist, 50, "condensed", 1.0)
	local bars = if d ~= nil then math.clamp(5 - math.floor(d / lost * 5), 0, 5) else 0
	local close = bars <= 1
	L.T(dist, cx, y, 50, "condensed", L.WHITE, "center", 1.0)
	L.T("M", cx + dw / 2 + 10, y + 34, 14, "condensed", L.DIM, nil, 2.0)
	L.signal(cx - dw / 2 - 86, y + 16, bars, if close then L.RED else L.WHITE)
	L.T("CONTACT", cx - dw / 2 - 98, y + 26, 10, "condensed", L.DIM, "right", 2.4)
	L.T(string.format("LOST AT %d M", lost), cx + dw / 2 + 62, y + 26, 10, "condensed", if close then L.RED else L.DIM, nil, 2.2)
	local car = string.upper(m.car or "Vehicle") .. (if m.plate ~= nil then "   /   " .. string.upper(m.plate) else "")
	L.T(L.fit(car, 760, 11, "condensed", 2.6), cx, y + 78, 11, "condensed", L.WHITE, "center", 2.6)
	if m.at ~= nil then
		-- over the car: a small T and how far, no frame around it
		local ax, ay = m.at.x, m.at.y
		Draw.rect(ax - 6, ay - 24, 12, 2, L.RED)
		Draw.rect(ax - 1, ay - 22, 2, 14, L.RED)
		if d ~= nil then
			L.TS(dist .. " M", ax, ay - 42, 10, "condensed", L.rgb(255, 255, 255, 0.9), "center", 1.6)
		end
	end
	L.hints({ { { "btn_dpad_down" }, "Double-tap: backup" } }, SW - 76, SH - 80, true)
end

-- End of shift: the recording ends. Your rank ring is the lens ring.
function Body.shift(L: any, m: any)
	local Draw = L.Draw
	local SW, SH = L.sw(), L.sh()
	local before, after = math.clamp(m.before or 0, 0, 1), math.clamp(m.after or 0, 0, 1)
	local next_line = if m.next ~= nil then string.format("%d more to %s", m.to_next, m.next) else "The top rank"
	Draw.rect(0, 0, SW, SH, L.rgb(4, 6, 10, 0.78))
	body_ticks(L, L.GHOST)
	local cx, cy, r = SW / 2, 470, 150
	local head = "RECORDING ENDED"
	Draw.rect(cx - L.W(head, 10, "condensed", 3.0) / 2 - 22, 128, 10, 10, L.FAINT)
	L.T(head, cx, 128, 10, "condensed", L.DIM, "center", 3.0)
	L.T(string.upper((m.callsign or "") .. "   /   " .. (m.length or "")), cx, 158, 10, "condensed", L.DIM, "center", 2.6)
	local N = 40
	for k = 0, N - 1 do
		local f = (k + 0.5) / N
		local a = -math.pi / 2 + f * math.pi * 2
		local r1 = r - (if k % 4 == 0 then 16 else 9)
		local c = if f <= before then L.FAINT elseif f <= after then L.ACCENT else L.GHOST
		Draw.line(cx + math.cos(a) * r1, cy + math.sin(a) * r1, cx + math.cos(a) * r, cy + math.sin(a) * r, 3, c)
	end
	L.T(string.format("%+d", m.points or 0), cx, cy - 46, 56, "condensed", L.ACCENT, "center", 1.0)
	L.T("RANK POINTS", cx, cy + 28, 10, "condensed", L.DIM, "center", 2.6)
	L.T(string.upper(m.rank or ""), cx, cy + r + 40, 14, "condensed", L.WHITE, "center", 2.6)
	L.T(next_line, cx, cy + r + 68, 14, "plain", L.DIM, "center")
	local sx = cx - 300
	for i, st in m.stats or {} do
		local y = cy - 130 + (i - 1) * 54
		L.T(tostring(st.n), sx - 110, y, 30, "condensed", L.WHITE, "right", 0.6)
		L.T(string.upper(st.label), sx - 96, y + 14, 10, "condensed", L.DIM, nil, 2.4)
	end
	local bx, bw = cx + 290, 440
	L.T("FROM THE FOOTAGE", bx, cy - 140, 10, "condensed", L.DIM, nil, 2.6)
	for i, l in m.lines or {} do
		local y = cy - 104 + (i - 1) * 44
		L.T(L.fit(l.words, bw - 70, 14), bx, y, 14, "plain", L.WHITE)
		L.T(string.format("%+d", l.points), bx + bw, y, 15, "condensed", if l.points >= 0 then L.ACCENT else L.FAINT, "right", 1.0)
		Draw.rect(bx, y + 30, bw, 1, L.rgb(255, 255, 255, 0.1))
	end
	local keys = { { { "btn_a" }, "Sign off" } }
	L.hints(keys, cx - L.hints_width(keys) / 2, SH - 150)
end

-- Lines and notices: a big one in focus brackets, a card as a tag on the
-- right (a spine, a waveform by its name), lines as captions with the shift
-- clock they came at. Each is whole or not drawn, as in the other looks.
function Body.notes(L: any, m: any): (boolean, boolean, number)
	local Draw = L.Draw
	local SW, SH = L.sw(), L.sh()
	local room = PIECES - (if type(Draw.count) == "function" then Draw.count() else 0)
	local drew_big, drew_card, drew_lines = false, false, 0
	local b = m.big
	if b ~= nil then
		local title = string.upper(b.title)
		local said = L.wrap(b.body, 760, 15, 3)
		local cost = 3 + 8 + letters(title) + all_letters(said)
		if cost <= room then
			room -= cost
			drew_big = true
			local cx, y, a = SW / 2, 284, b.a
			local tw = L.W(title, 34, "condensed", 4.0)
			local n = #said.lines
			L.shadow(cx - math.max(tw + 88, said.w) / 2, y - 22, math.max(tw + 88, said.w), if n > 0 then 106 + (n - 1) * 26 + 15 else 78, 1.1, true, a)
			L.focus(cx - tw / 2 - 44, y - 22, tw + 88, 78, 16, 2, L.fade(L.WHITE, a))
			L.T(title, cx, y, 34, "condensed", L.fade(L.WHITE, a), "center", 4.0)
			for i, l in said.lines do
				L.T(l, cx, y + 84 + (i - 1) * 26, 15, "plain", L.fade(L.WHITE, 0.9 * a), "center")
			end
		end
	end
	local c = m.card
	if c ~= nil then
		local xr, y, a = SW - 96, 84, c.a -- under the corner tick
		local head = L.fit(string.upper(c.title), 300, 14, "condensed", 1.8)
		local said = L.wrap(c.body, 400, 14, 3)
		local cost = 3 + 3 + 8 + letters(head) + all_letters(said)
		if cost <= room then
			room -= cost
			drew_card = true
			local n = #said.lines
			local h = if n > 0 then 30 + (n - 1) * 23 + 14 else 14 -- three lines end above a stop's plate tag
			local bw = math.max(L.W(head, 14, "condensed", 1.8) + 64, said.w)
			L.shadow(xr - bw, y, bw, h, 1.3, true, a)
			Draw.rect(xr + 18, y - 2, 2, h + 4, L.fade(L.DIM, a))
			Draw.rect(xr + 8, y - 2, 10, 2, L.fade(L.DIM, a))
			Draw.rect(xr + 8, y + h, 10, 2, L.fade(L.DIM, a))
			L.T(head, xr, y, 14, "condensed", L.fade(L.ACCENT, a), "right", 1.8)
			L.wave(xr - L.W(head, 14, "condensed", 1.8) - 16 - 45, y - 2, 8, 18, L.fade(L.ACCENT, a))
			for i, l in said.lines do
				L.T(l, xr, y + 30 + (i - 1) * 23, 14, "plain", L.fade(L.WHITE, a), "right")
			end
		end
	end
	local ls = m.lines
	if #ls > 0 then
		local cx = SW / 2
		local blocks: { any } = {}
		local cost = 3
		for i = #ls, 1, -1 do
			local said = L.wrap(ls[i].text, 860, 16, 2)
			local more = all_letters(said) + letters(ls[i].stamp or "")
			if cost + more > room then
				break
			end
			cost += more
			table.insert(blocks, 1, { said = said, stamp = ls[i].stamp, a = ls[i].a, newest = i == #ls })
		end
		if #blocks > 0 then
			room -= cost
			drew_lines = #blocks
			local total, widest = 0, 0
			for k, bl in blocks do
				total += (if k > 1 then 12 else 0) + (#bl.said.lines - 1) * 26 + 16
				widest = math.max(widest, bl.said.w)
			end
			local y = SH - 170 - total
			L.shadow(cx - widest / 2, y, widest, total, 1.1, true, blocks[#blocks].a)
			for _, bl in blocks do
				local a = bl.a
				if bl.stamp ~= nil and bl.stamp ~= "" and #bl.said.lines > 0 then
					L.T(bl.stamp, cx - L.W(bl.said.lines[1], 16) / 2 - 18, y + 4, 10, "condensed",
						L.fade(if bl.newest then L.DIM else L.FAINT, a), "right", 1.8)
				end
				for j, l in bl.said.lines do
					L.T(l, cx, y + (j - 1) * 26, 16, "plain", L.fade(if bl.newest then L.WHITE else L.DIM, a), "center")
				end
				y += (#bl.said.lines - 1) * 26 + 16 + 12
			end
		end
	end
	return drew_big, drew_card, drew_lines
end

return Screens
