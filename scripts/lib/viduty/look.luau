--!strict
-- viDuty: the looks of viDuty's own screens (require("viduty/look");
-- Look.new(UI, style)), drawn with VISE's UI kit. "lightbar": no boxes,
-- words on soft shadows, hairlines, one gold accent and coral for danger, the
-- HUD a row of light-bar segments at the top. "panels": dark panels,
-- coloured chips and the game's pink. "bodycam": the screen as an officer's
-- body camera shows it (a REC stamp, viewfinder ticks, focus brackets, a
-- radio waveform, captions), white with red for recording and danger and ice
-- blue for police. screens.luau draws every screen with these pieces;
-- display.luau and radiopanel.luau pick the style (settings.luau: ui_style).
-- UI units: the screen is 1080 high.

local Controls = require("viduty/controls")
local Look = {}

export type Color = { number }

local function rgb(r: number, g: number, b: number, a: number?): Color
	return { r, g, b, a or 1 }
end
Look.rgb = rgb

local function fade(c: Color, alpha: number): Color
	return { c[1], c[2], c[3], (c[4] or 1) * alpha }
end
Look.fade = fade

-- The backup units' pictures: one sheet of 3 x 6 cells of 256 x 128, drawn at
-- half size so they stay sharp (made by showcase/2026-12-11-ui-concepts/icons/
-- make_backup_units.py). 1 patrol car, 2 tactical truck, 3 prisoner transport,
-- 4 ambulance, 5 run a plate, 6 code 4, 7 spike strip, 8 specialist units,
-- 9 tow carrier, 10 coroner, 11 air unit, 12 a unit ahead, 13 major response,
-- 14 answer a call, 15 pass a call on, 16 more. The path is from the scripts
-- folder (VISE reads pictures from there).
Look.SHEET = "lib/viduty/icons/backup_units.png"
Look.SHEET_ROWS = 6
Look.ICON = { patrol = 1, tactical = 2, transport = 3, ems = 4, plate = 5, code4 = 6, spikes = 7, specialists = 8,
	tow = 9, coroner = 10, air = 11, ahead = 12, major = 13, call = 14, pass = 15, more = 16 }

-- A screen coming in: 0..1 eased so it starts fast and settles.
function Look.ease(t: number): number
	local u = 1 - math.clamp(t, 0, 1)
	return 1 - u * u * u
end

function Look.new(UI: any, style: string)
	local Kit = UI.draw
	local C = UI.look.colors
	-- Every piece goes through `fx`: a screen coming in or going is drawn a
	-- little see-through and a little off its place (L.fx_set), and settles.
	-- With fx at rest (a = 1, no shift) a piece is passed on as it is.
	local fx = { a = 1, dx = 0, dy = 0 }
	local function tint(c: Color?): Color?
		if fx.a >= 1 then
			return c
		elseif c == nil then
			return { 255, 255, 255, fx.a }
		end
		return { c[1], c[2], c[3], (c[4] or 1) * fx.a }
	end
	local Draw: any = setmetatable({
		rect = function(x: number, y: number, w: number, h: number, c: Color?, heading: number?)
			return Kit.rect(x + fx.dx, y + fx.dy, w, h, tint(c), heading)
		end,
		line = function(x1: number, y1: number, x2: number, y2: number, thick: number, c: Color?)
			return Kit.line(x1 + fx.dx, y1 + fx.dy, x2 + fx.dx, y2 + fx.dy, thick, tint(c))
		end,
		shape = function(name: string, x: number, y: number, w: number, h: number, c: Color?, heading: number?)
			return Kit.shape(name, x + fx.dx, y + fx.dy, w, h, tint(c), heading)
		end,
		round_rect = function(x: number, y: number, w: number, h: number, r: number, c: Color?)
			return Kit.round_rect(x + fx.dx, y + fx.dy, w, h, r, tint(c))
		end,
		image = function(pic: any, x: number, y: number, w: number, h: number, c: Color?, uv: any)
			return Kit.image(pic, x + fx.dx, y + fx.dy, w, h, tint(c), uv)
		end,
		icon = function(name: string, x: number, y: number, w: number, h: number, c: Color?, part: any)
			return Kit.icon(name, x + fx.dx, y + fx.dy, w, h, tint(c), part)
		end,
	}, { __index = Kit })
	local L: { [string]: any } = { style = style, UI = UI, Draw = Draw, t = 0 }
	L.rgb, L.fade = rgb, fade
	L.ease = Look.ease

	-- What's drawn from now on: `a` see-through (1: solid), shifted by dx, dy.
	function L.fx_set(a: number, dx: number?, dy: number?)
		fx.a = math.clamp(a, 0, 1)
		fx.dx, fx.dy = math.floor((dx or 0) + 0.5), math.floor((dy or 0) + 0.5)
	end
	-- For pieces that stay put while a screen changes round them (your
	-- callsign): fx at rest until L.fx_back(a, dx, dy) with what this returned.
	function L.fx_rest(): (number, number, number)
		local a, dx, dy = fx.a, fx.dx, fx.dy
		fx.a, fx.dx, fx.dy = 1, 0, 0
		return a, dx, dy
	end
	function L.fx_back(a: number, dx: number, dy: number)
		fx.a, fx.dx, fx.dy = a, dx, dy
	end
	function L.fx_alpha(): number
		return fx.a
	end

	-- Colours. The light bar's and the panels' share names where they mean the same.
	L.WHITE = C.text
	if style == "panels" then
		L.DIM = rgb(255, 255, 255, 0.66)
		L.FAINT = rgb(255, 255, 255, 0.36)
		L.RED = rgb(236, 64, 74)
		L.BLUE = rgb(64, 132, 255)
		L.ACCENT = C.pink
	elseif style == "bodycam" then
		L.DIM = rgb(255, 255, 255, 0.8)
		L.FAINT = rgb(255, 255, 255, 0.58)
		L.RED = rgb(255, 64, 56) -- recording, and danger
		L.BLUE = rgb(64, 128, 255)
		L.ACCENT = rgb(140, 200, 255) -- ice blue: police, and what's picked
	else
		-- brighter than the panels' (no panel behind the words here): see-through
		-- white at a third vanished over a bright street (live 2026-12-11)
		L.DIM = rgb(255, 255, 255, 0.8)
		L.FAINT = rgb(255, 255, 255, 0.58)
		L.RED = rgb(255, 58, 64)
		L.BLUE = rgb(64, 128, 255)
		L.ACCENT = rgb(232, 194, 106) -- badge gold
	end
	L.HAIR = rgb(255, 255, 255, 0.2)
	L.GHOST = rgb(255, 255, 255, 0.18)
	L.CORAL = rgb(255, 106, 96)
	L.INK = rgb(20, 20, 30, 0.9)
	L.INK2 = rgb(34, 34, 48, 0.94)
	L.INK3 = rgb(48, 48, 66, 0.96)
	L.LINE = rgb(255, 255, 255, 0.12)
	L.DARK = rgb(18, 18, 26)
	L.GREEN = rgb(52, 196, 118)
	L.AMBER = rgb(250, 178, 56)
	L.PINK = C.pink
	L.PAPER = rgb(242, 240, 234)

	function L.sw(): number
		return Draw.width()
	end
	function L.sh(): number
		return Draw.height()
	end

	-- Text with its cap height `cap` (UI units), top at `y`.
	function L.T(text: string, x: number, y: number, cap: number, face: string?, color: Color?, align: string?,
		tracking: number?, max_width: number?)
		return UI.text(text, x + fx.dx, y + fx.dy, {
			size = Draw.cap_size(cap, face),
			face = face or "plain",
			capline = true,
			color = tint(color or L.WHITE),
			align = align,
			tracking = tracking,
			max_width = max_width,
		})
	end

	-- L.T with a dark drop shadow under it, for words over the open world (the
	-- top bar against a bright sky). A box behind them looked like a grey slab.
	function L.TS(text: string, x: number, y: number, cap: number, face: string?, color: Color?, align: string?,
		tracking: number?, max_width: number?)
		local a = if color ~= nil then (color[4] or 1) else 1
		local off = math.max(2, cap / 7)
		L.T(text, x + off, y + off, cap, face, rgb(0, 0, 0, 0.75 * a), align, tracking, max_width)
		return L.T(text, x, y, cap, face, color, align, tracking, max_width)
	end

	-- Kept results (widths, cuts, wrapped lines): the same words are measured
	-- every frame, and VISE gives a frame 20000 steps (a measure walks every
	-- letter). Past `limit` entries the newest set becomes the old one and a
	-- result found there comes back: emptied all at once, the next frame had
	-- to measure everything again (words that change, like a distance, fill it).
	local function keeper(limit: number)
		local new, old, count = {}, {}, 0
		local K = {}
		function K.put(key: string, v: any)
			if count >= limit then
				old, new, count = new, {}, 0
			end
			new[key] = v
			count += 1
		end
		function K.get(key: string): any
			local v = new[key]
			if v == nil then
				v = old[key]
				if v ~= nil then
					K.put(key, v)
				end
			end
			return v
		end
		return K
	end

	local widths = keeper(512)
	function L.W(text: string, cap: number, face: string?, tracking: number?): number
		local key = text .. "\0" .. cap .. "\0" .. (face or "") .. "\0" .. (tracking or 0)
		local known = widths.get(key)
		if known ~= nil then
			return known
		end
		local w = Draw.measure(text, Draw.cap_size(cap, face), face or "plain", tracking)
		widths.put(key, w)
		return w
	end

	-- `text` cut to fit `w` (with "..." when cut), at a space when that leaves
	-- the line mostly full: the words' widths are kept, so a first cut costs
	-- about one measure of the line. A letter search (each try measured again)
	-- is only for one long word: cutting long radio lines that way every frame
	-- ran out of VISE's steps (live 2026-12-11). The cut is kept.
	local fits = keeper(256)
	function L.fit(text: string, w: number, cap: number, face: string?, tracking: number?): string
		local key = table.concat({ text, tostring(w), tostring(cap), face or "", tostring(tracking or 0) }, "\0")
		local known = fits.get(key)
		if known ~= nil then
			return known
		end
		local out = text
		if L.W(text, cap, face, tracking) > w then
			local room = w - L.W("...", cap, face, tracking)
			local cut, cut_w = "", 0
			for gap, word in string.gmatch(text, "(%s*)(%S+)") do
				local add = L.W(gap .. word, cap, face, tracking) + (if cut == "" then 0 else tracking or 0)
				if cut_w + add > room then
					break
				end
				cut, cut_w = cut .. gap .. word, cut_w + add
			end
			if cut ~= "" and cut_w >= room * 0.6 then
				out = cut .. "..."
			else
				-- the longest start of `text` that fits with "..." after it: 0 to #text - 1 bytes
				local lo, hi = 0, #text - 1
				while lo < hi do
					local mid = (lo + hi + 1) // 2
					if L.W(string.sub(text, 1, mid) .. "...", cap, face, tracking) <= w then
						lo = mid
					else
						hi = mid - 1
					end
				end
				-- not inside a letter of more than one byte (a "·", an accent)
				while lo > 1 do
					local b = string.byte(text, lo + 1) or 0
					if b < 0x80 or b >= 0xC0 then
						break
					end
					lo -= 1
				end
				out = (string.gsub(string.sub(text, 1, math.max(lo, 1)), "%s+$", "")) .. "..."
			end
		end
		fits.put(key, out)
		return out
	end

	-- `text` broken at spaces into lines no wider than `w`, at most `max_lines`
	-- of them (the last cut with "..." when there's more), and the widest
	-- line's width. Each word is measured once and the result is kept, like
	-- L.fit's cuts (the same lines are drawn every frame).
	local wraps = keeper(64)
	function L.wrap(text: string, w: number, cap: number, max_lines: number?, face: string?): { lines: { string }, w: number }
		local key = table.concat({ text, tostring(w), tostring(cap), tostring(max_lines or 0), face or "" }, "\0")
		local known = wraps.get(key)
		if known ~= nil then
			return known
		end
		local most = math.max(max_lines or 99, 1)
		local dots = L.W("...", cap, face)
		local lines: { string } = {}
		local widths_of: { number } = {}
		local line, line_w = "", 0
		local cut = false
		for word in string.gmatch(text, "%S+") do
			local add = if line == "" then L.W(word, cap, face) else L.W(" " .. word, cap, face)
			-- the last line keeps room for "..." (words may follow)
			local room = if #lines == most - 1 then w - dots else w
			if line == "" or line_w + add <= room then
				line, line_w = if line == "" then word else line .. " " .. word, line_w + add
			elseif #lines < most - 1 then
				table.insert(lines, line)
				table.insert(widths_of, line_w)
				line, line_w = word, L.W(word, cap, face)
			else
				cut = true -- more than fits in `most` lines
				break
			end
		end
		if line ~= "" then
			if cut then
				line, line_w = line .. "...", line_w + dots
			end
			table.insert(lines, line)
			table.insert(widths_of, line_w)
		end
		local widest = 0
		for i, l in lines do
			if widths_of[i] > w then -- one word longer than the line
				lines[i] = L.fit(l, w, cap, face)
				widths_of[i] = L.W(lines[i], cap, face)
			end
			widest = math.max(widest, widths_of[i])
		end
		local out = { lines = lines, w = widest }
		wraps.put(key, out)
		return out
	end

	-- A soft shadow under words, so they read over a bright sky without a box.
	function L.scrim(x: number, y: number, w: number, h: number, alpha: number?)
		Draw.shape("soft", x, y, w, h, rgb(0, 0, 0, alpha or 0.42))
	end

	-- The bottom of the screen darkened from `top` down: clear at `top`, `alpha`
	-- black `soft` lower and even to the bottom edge. Full width, so it has no
	-- edges to see: a dark box behind words looked like a slab (live).
	function L.shade_bottom(top: number, alpha: number?, soft: number?)
		local a, s = alpha or 0.55, soft or 220
		local W, H = Draw.width(), Draw.height()
		Draw.shape("fade_down", 0, top, W, s, rgb(0, 0, 0, a), 180) -- turned: clear at its top
		if top + s < H then
			Draw.rect(0, top + s, W, H - top - s, rgb(0, 0, 0, a))
		end
	end

	-- The left of the screen darkened, full height: even out to `right`, then
	-- fading to clear over `soft`.
	function L.shade_left(right: number, alpha: number?, soft: number?)
		local a, s = alpha or 0.55, soft or 260
		if right > 0 then
			Draw.rect(0, 0, right, Draw.height(), rgb(0, 0, 0, a))
		end
		Draw.shape("fade_right", math.max(right, 0), 0, s, Draw.height(), rgb(0, 0, 0, a))
	end

	-- Light bar: soft shadows behind a block of words floating over the world
	-- (x, y, w, h: where the words are), deeper in the middle; no edges.
	-- `alpha` fades it with words coming in or going (1: all there).
	function L.backdrop(x: number, y: number, w: number, h: number, alpha: number?)
		local a = alpha or 1
		local cx, cy = x + w / 2, y + h / 2
		local ow, oh = w * 2.4 + 140, h * 2 + 100
		local iw, ih = w * 1.6 + 60, h * 1.4 + 40
		Draw.shape("soft", cx - ow / 2, cy - oh / 2, ow, oh, rgb(0, 0, 0, 0.5 * a))
		Draw.shape("soft", cx - iw / 2, cy - ih / 2, iw, ih, rgb(0, 0, 0, 0.4 * a))
	end

	-- Bodycam: shadows under words (x, y, w, h: where the words are). The soft
	-- shape is clear by half way out, so each is about twice the words' size;
	-- `deep` adds one close around a block of several lines. `strength` darkens
	-- it (1), `alpha` fades it with words coming in or going.
	function L.shadow(x: number, y: number, w: number, h: number, strength: number?, deep: boolean?, alpha: number?)
		local s, a = strength or 1, alpha or 1
		local cx, cy = x + w / 2, y + h / 2
		local ow, oh = w * 2.2 + 140, h * 2 + 110
		local iw, ih = w * 1.5 + 60, h * 1.4 + 50
		Draw.shape("soft", cx - ow / 2, cy - oh / 2, ow, oh, rgb(0, 0, 0, math.min(1, 0.55 * s) * a))
		Draw.shape("soft", cx - iw / 2, cy - ih / 2, iw, ih, rgb(0, 0, 0, math.min(1, 0.5 * s) * a))
		if deep then
			local tw, th = w * 1.25 + 40, h * 1.15 + 40
			Draw.shape("soft", cx - tw / 2, cy - th / 2, tw, th, rgb(0, 0, 0, 0.42 * a))
		end
	end

	-- Bodycam: focus brackets, four corners `len` long, as a camera marks what
	-- it holds. `corners` leaves some out: "no_bl" has no bottom left one (the
	-- map is there).
	function L.focus(x: number, y: number, w: number, h: number, len: number, thick: number, c: Color, corners: string?)
		Draw.rect(x, y, len, thick, c)
		Draw.rect(x, y + thick, thick, len - thick, c)
		Draw.rect(x + w - len, y, len, thick, c)
		Draw.rect(x + w - thick, y + thick, thick, len - thick, c)
		Draw.rect(x + w - len, y + h - thick, len, thick, c)
		Draw.rect(x + w - thick, y + h - len, thick, len - thick, c)
		if corners ~= "no_bl" then
			Draw.rect(x, y + h - thick, len, thick, c)
			Draw.rect(x, y + h - len, thick, len - thick, c)
		end
	end

	-- Bodycam: the radio waveform, `bars` bars that move while someone talks.
	-- `left` (0..1) is how much of them stays lit: a call's time to answer.
	-- Its width.
	function L.wave(x: number, y: number, bars: number, h: number, c: Color, left: number?): number
		for k = 0, bars - 1 do
			local a = math.abs(math.sin(k * 1.31 + L.t * 5.0)) * 0.6 + math.abs(math.sin(k * 0.47 + 1.3)) * 0.4
			local bh = math.max(2, math.floor(h * (0.15 + 0.85 * a)))
			local lit = left == nil or (k + 0.5) / bars <= left
			Draw.rect(x + k * 6, y + (h - bh) / 2, 3, bh, if lit then c else L.GHOST)
		end
		return bars * 6 - 3
	end

	-- Bodycam: five signal bars, `n` of them lit.
	function L.signal(x: number, y: number, n: number, c: Color)
		for k = 1, 5 do
			local bh = 4 + k * 5
			Draw.rect(x + (k - 1) * 9, y + 29 - bh, 5, bh, if k <= n then c else L.GHOST)
		end
	end

	-- What someone says (or an answer) at the bottom middle, wrapped to at most
	-- `max_lines` lines (3) that end at `last_y`, with who says it above: on a
	-- panel in the panels look; over the screen's dark bottom in the light
	-- bar's (Screens.talk darkens it), the name shadowed. Returns the top.
	function L.subtitle(who: string, line: string, cx: number, last_y: number, who_color: Color, wrap_w: number?,
		max_lines: number?): number
		local said = L.wrap(line, wrap_w or 980, 20, max_lines or 3)
		local top = last_y - (#said.lines - 1) * 30
		local up = string.upper(who)
		if style == "panels" then
			local pw = math.max(said.w, L.W(up, 12, "condensed", 1.4)) + 64
			L.panel(cx - pw / 2, top - 52, pw, (last_y + 40) - (top - 52), L.INK)
			L.T(up, cx, top - 32, 12, "condensed", who_color, "center", 1.4)
		else
			L.TS(up, cx, top - 26, 11, "condensed", who_color, "center", 3.0)
		end
		for n, l in said.lines do
			L.T(l, cx, top + (n - 1) * 30, 20, "plain", L.WHITE, "center") -- no letter shadows: the game draws only ~400 pieces a frame
		end
		return if style == "panels" then top - 52 else top - 26
	end

	function L.panel(x: number, y: number, w: number, h: number, fill: Color?)
		Draw.rect(x, y, w, h, fill or L.INK)
	end

	function L.button(name: string, x: number, y: number, h: number): number
		local label = Controls.button(name)
		if label ~= nil then
			local cap = h * 0.42
			local w = math.max(h, L.W(string.upper(label), cap, "heavy") + 12)
			Draw.round_rect(x, y + 3, w, h - 6, 4, L.INK)
			L.T(string.upper(label), x + w / 2, y + (h - cap) / 2, cap, "heavy", L.WHITE, "center")
			return w
		end
		local bw, bh = Draw.button_size(name, h)
		Draw.icon(name, x, y + (h - bh) / 2, bw, bh)
		return bw
	end

	-- A button hint: its buttons (joined by "+") and the words. Its width.
	local HINT = if style == "panels" then { h = 30, cap = 12, track = 0.8, gap = 28 } else { h = 26, cap = 10, track = 1.2, gap = 26 }
	function L.hint(buttons: { string }, words: string, x: number, y: number, color: Color?): number
		local bx = x
		for i, b in buttons do
			if i > 1 then
				L.T("+", bx + 1, y + HINT.h / 2 - 4, HINT.cap, "heavy", L.FAINT)
				bx += 14
			end
			bx += L.button(b, bx, y, HINT.h) + 5
		end
		local up = string.upper(words)
		L.T(up, bx + 4, y + (HINT.h - HINT.cap) / 2, HINT.cap, "heavy", color or (if style == "panels" then L.WHITE else L.DIM),
			nil, HINT.track)
		return bx + 4 + L.W(up, HINT.cap, "heavy", HINT.track) - x
	end

	function L.hints_width(items: { { any } }): number
		local w = 0
		for i, h in items do
			if i > 1 then
				w += HINT.gap
			end
			for k, b in h[1] do
				if k > 1 then
					w += 14
				end
				local label = Controls.button(b)
				w += (if label ~= nil then math.max(HINT.h, L.W(string.upper(label), HINT.h * 0.42, "heavy") + 12)
					else Draw.button_size(b, HINT.h)) + 5
			end
			w += 4 + L.W(string.upper(h[2]), HINT.cap, "heavy", HINT.track)
		end
		return w
	end

	-- A row of hints from `x` (or right-aligned to `x` with right = true).
	function L.hints(items: { { any } }, x: number, y: number, right: boolean?)
		local hx = if right then x - L.hints_width(items) else x
		for i, h in items do
			if i > 1 then
				hx += HINT.gap
			end
			hx += L.hint(h[1], h[2], hx, y, h[3])
		end
	end

	-- The light bar: twelve thin segments. "lights" flashes red and blue, "call"
	-- lights `lit` of them in the accent from the middle out (a countdown),
	-- anything else leaves them dim.
	local SEG_W, SEG_H, SEG_GAP, SEGS = 26, 4, 4, 12
	local housing, unlit = rgb(0, 0, 0, 0.55), rgb(255, 255, 255, 0.4)
	local dim_red, dim_blue = fade(L.RED, 0.25), fade(L.BLUE, 0.25)
	function L.lightbar(cx: number, y: number, mode: string, lit: number?)
		local total = SEGS * SEG_W + (SEGS - 1) * SEG_GAP
		local x0 = cx - total / 2
		local phase = math.floor(L.t * 6) % 2
		-- a dark housing behind the segments, so they read against the sky (one
		-- piece: the game draws only ~400 a frame)
		Draw.rect(x0 - 3, y - 3, total + 6, SEG_H + 6, housing)
		for i = 0, SEGS - 1 do
			local c = unlit
			if mode == "lights" then
				if i < SEGS / 2 then
					c = if phase == 0 then L.RED else dim_red
				else
					c = if phase == 1 then L.BLUE else dim_blue
				end
			elseif mode == "call" and math.abs(i - (SEGS - 1) / 2) < (lit or SEGS) / 2 then
				c = L.ACCENT
			end
			Draw.rect(x0 + i * (SEG_W + SEG_GAP), y, SEG_W, SEG_H, c)
		end
	end

	-- Someone talking on the radio: three bars that move (light bar), five (panels).
	function L.voice(x: number, y: number, c: Color)
		if style == "panels" then
			for i = 0, 4 do
				local hgt = 4 + math.abs(math.sin(L.t * 9 + i * 1.7)) * 14
				Draw.rect(x + i * 6, y + 18 - hgt, 4, hgt, c)
			end
			return
		end
		for i = 0, 2 do
			local h = 3 + math.abs(math.sin(L.t * 10 + i * 2.1)) * 8
			Draw.rect(x + i * 4, y + 10 - h, 2, h, c)
		end
	end

	-- Panels: a chip of words on a colour. Its width.
	function L.chip(text: string, x: number, y: number, bg: Color, fg: Color?, cap: number?): number
		local c = cap or 12
		local pad = 8
		local w = L.W(text, c, "condensed", 0.9) + pad * 2
		Draw.rect(x, y, w, c + 14, bg)
		L.T(text, x + pad, y + 7, c, "condensed", fg or L.WHITE, nil, 0.9)
		return w
	end

	function L.chip_width(text: string, cap: number?): number
		return L.W(text, cap or 12, "condensed", 0.9) + 16
	end

	-- Panels: the left edge flashes red and blue with your lights.
	function L.light_edge(x: number, y: number, h: number, on: boolean)
		if not on then
			Draw.rect(x, y, 5, h, L.FAINT)
			return
		end
		local flip = math.floor(L.t * 4) % 2 == 0
		Draw.rect(x, y, 5, h / 2, if flip then L.RED else L.BLUE)
		Draw.rect(x, y + h / 2, 5, h / 2, if flip then L.BLUE else L.RED)
	end

	function L.status_dot(x: number, y: number, color: Color, kind: string)
		Draw.shape("circle", x, y, 22, 22, color)
		if kind == "ok" then
			Draw.shape("check", x + 5, y + 6, 12, 10, L.DARK)
		elseif kind == "warn" then
			L.T("!", x + 11, y + 5, 12, "heavy", L.DARK, "center")
		elseif kind == "bad" then
			L.T("X", x + 11, y + 5, 11, "heavy", L.WHITE, "center")
		end
	end

	-- A backup unit's picture (Look.ICON), 128 x 64 at x, y, tinted `c`.
	function L.unit_icon(i: number, x: number, y: number, c: Color)
		local p = Draw.picture(Look.SHEET)
		if p == nil then
			return false
		end
		local col, row, rows = (i - 1) % 3, math.floor((i - 1) / 3), Look.SHEET_ROWS
		Draw.image(p, math.floor(x), math.floor(y), 128, 64, c, { col / 3, row / rows, (col + 1) / 3, (row + 1) / rows })
		return true
	end

	-- What a slot with no picture shows in the same 128 x 64: "more" three
	-- lines, "crew" three heads, "call" a radio wave.
	function L.glyph(kind: string, x: number, y: number, c: Color)
		if kind == "more" then
			for k = 0, 2 do
				Draw.rect(x + 40, y + 18 + k * 13, 48, 4, c)
			end
		elseif kind == "crew" then -- specialist units: three heads
			Draw.shape("circle", x + 34, y + 22, 18, 18, c)
			Draw.shape("circle", x + 55, y + 14, 18, 18, c)
			Draw.shape("circle", x + 76, y + 22, 18, 18, c)
			Draw.rect(x + 30, y + 44, 68, 6, c)
		elseif kind == "call" then
			Draw.shape("circle", x + 56, y + 24, 16, 16, c)
			Draw.shape("ring", x + 44, y + 12, 40, 40, c)
			Draw.shape("ring", x + 32, y, 64, 64, fade(c, 0.5))
		else
			Draw.shape("ring", x + 44, y + 12, 40, 40, c)
		end
	end

	-- A plate: the state's name, the number, the county.
	function L.plate(x: number, y: number, w: number, h: number, text: string)
		if style == "panels" then
			Draw.round_rect(x, y, w, h, 10, L.PAPER)
			Draw.round_rect(x + 5, y + 5, w - 10, h - 10, 7, rgb(255, 255, 255))
			L.T("LEONIDA", x + w / 2, y + 14, 13, "condensed", L.RED, "center", 3.0)
			L.T(text, x + w / 2, y + 40, 46, "condensed", rgb(24, 40, 90), "center", 3.0, w - 20)
			L.T("VICE-DADE COUNTY", x + w / 2, y + h - 24, 9, "condensed", rgb(24, 40, 90, 0.7), "center", 1.6)
			return
		end
		Draw.round_rect(x, y, w, h, 6, rgb(240, 238, 232))
		L.T("LEONIDA", x + w / 2, y + 9, 8, "condensed", rgb(200, 60, 60), "center", 2.4)
		L.T(text, x + w / 2, y + 27, 30, "condensed", rgb(26, 40, 84), "center", 2.0, w - 12)
		L.T("VICE-DADE", x + w / 2, y + h - 15, 6, "condensed", rgb(26, 40, 84, 0.6), "center", 1.6)
	end

	return L
end

return Look
