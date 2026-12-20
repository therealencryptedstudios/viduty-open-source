--!strict
-- viDuty: the dash units at the bottom right while you're on duty in a police
-- car (require("viduty/dash")): the NEST Harrier 2X radar and, above it, the
-- NEST Osprey plate reader.
--   radar   front and rear antenna: the target's speed (red; flashes over the
--           road's limit), an arrow for closing or going away, Same or Opp
--           (its way), the fastest car in the beam (amber); your own speed
--           (green), the road's limit (amber), Lock while a stop has the reading
--   reader  the front and rear camera's last plate on a Leonida plate, the
--           car, CLEAR or what the hit is; a hit holds its camera, flashes it
--           red and says on the bottom line which list it's on and where the
--           car is; the READ lamp blinks with every read, HIT with a hit
-- Pictures: one sheet, icons/dash_units.png (tools/ui/dash_units.html, at
-- 2x); the digits, the plates' numbers and the words are drawn over them.
-- display.luau hands it the events and draws it last, in the pieces the
-- screens and notes left (each letter is one): short of room it leaves out
-- the words first, then the reader's plates; never half a word.
--   police.radar        {off} | {radar = false} | {front?, rear?, patrol, limit?, lock?}   reader.luau, ~3 a second
--                       an antenna: {speed, closing, same, fast?} (m/s)
--   police.reader       {plate, model?, cam?, kind?, total?, hits?} a read | {off}
--   police.reader_track {plate, where?, dist?} | {plate, gone} | {plate, stopped}   a hit's car
local Settings = require("viduty/settings")

local Dash = {}

local S: any = Settings
local ON = S.dash_units ~= false
local RADAR_ON = S.traffic_radar ~= false
local METRIC = S.traffic_radar_metric == true
local SCALE = math.clamp(tonumber(S.dash_scale) or 1, 0.6, 1.4)

local SHEET = "lib/viduty/icons/dash_units.png"
local AW, AH = 1024, 512 -- the sheet in its own units (the picture is twice that)
local CELL = {
	radar = { 0, 0, 540, 160 }, reader = { 0, 170, 460, 190 }, plate = { 560, 0, 150, 76 },
	glow = { 820, 90, 24, 24 }, arrow = { 852, 96, 12, 9 }, halo = { 870, 90, 64, 40 },
}
local RADAR_W, RADAR_H = 540, 160
local READER_W, READER_H = 460, 190
local MARGIN_X, MARGIN_Y, GAP = 28, 24, 10
local PIECES = 352 -- of the kit's 360 a frame (screens.luau's)
local RADAR_MOST = 36 -- the radar's pieces, every lamp and digit lit
local ALIVE_S = 1.5 -- no radar sample for this long: you left the car
local HOLD_S = 45 -- a hit holds its camera this long at most
local FLASH_S = 8 -- and flashes this long
local READ_BLINK_S = 0.25
local OVER_MPS = 2.2 -- the target flashes this far over the limit (5 mph)

local function rgb(r: number, g: number, b: number, a: number?): { number }
	return { r, g, b, a or 1 }
end
local function fade(c: { number }, a: number): { number }
	return { c[1], c[2], c[3], (c[4] or 1) * a }
end
local RED, AMBER, GREEN = rgb(255, 54, 36), rgb(255, 146, 28), rgb(70, 255, 120)
local LED_RED, LED_GREEN, LED_AMBER = rgb(255, 70, 60), rgb(80, 255, 130), rgb(255, 170, 40)
local PLATE_INK = rgb(26, 40, 84)
-- made once, not every frame (the script's memory is 8 MiB)
local FADED: { [any]: { [number]: { number } } } = {}
local function faded(c: { number }, a: number): { number }
	local by = FADED[c]
	if by == nil then
		by = {}
		FADED[c] = by
	end
	local f = by[a]
	if f == nil then
		f = fade(c, a)
		by[a] = f
	end
	return f
end
local DIGIT: { [number]: { number } } = {}
for i = 0, 10 do
	DIGIT[i] = { 560 + i * 24, 90, 24, 40 } -- 0-9, then "-"
end
local UVS: { [any]: { number } } = {}
local UVS_TURNED: { [any]: { number } } = {}
local function uv_of(c: { number }, turned: boolean?): { number }
	local cache = if turned then UVS_TURNED else UVS
	local uv = cache[c]
	if uv == nil then
		uv = { c[1] / AW, c[2] / AH, (c[1] + c[3]) / AW, (c[2] + c[4]) / AH }
		if turned then
			uv = { uv[3], uv[4], uv[1], uv[2] } -- turned round
		end
		cache[c] = uv
	end
	return uv
end
local WORDS = rgb(225, 228, 234)
local QUIET = rgb(150, 156, 166)

-- What each hit says: on its camera, the list it is on (the bottom line), and
-- on its camera when the frame is short of pieces.
local HITS: { [string]: { string } } = {
	stolen = { "HIT  ·  STOLEN VEHICLE", "STOLEN VEHICLES", "STOLEN" },
	wanted = { "HIT  ·  OWNER WANTED", "WANTED PERSONS", "WANTED" },
	bolo = { "HIT  ·  BOLO MATCH", "BOLO", "BOLO" },
	suspended = { "LICENCE SUSPENDED", "DMV: SUSPENDED LICENCE", "SUSPENDED" },
	expired = { "REG EXPIRED", "DMV: EXPIRED REGISTRATION", "EXPIRED" },
	uninsured = { "NO INSURANCE", "DMV: NO INSURANCE ON FILE", "NO INS" },
}
local RED_KINDS = { stolen = true, wanted = true, bolo = true }

-- State --------------------------------------------------------------------------

type Cam = { plate: string, model: string?, kind: string?, at: number }
type Hit = { plate: string, kind: string, cam: string, at: number, where: string?, dist: number?, held: boolean }

local radar: any = nil -- the last police.radar sample
local radar_at = -99.0
local cams: { [string]: Cam? } = { front = nil, rear = nil }
local hit: Hit? = nil
local reads, hits = 0, 0
local read_at = -99.0

local function clear()
	radar, radar_at = nil, -99
	cams.front, cams.rear = nil, nil
	hit = nil
end

-- Whether the units are on at all (settings.luau dash_units).
function Dash.on(): boolean
	return ON
end

-- Whether the units are up: on, and you're in a police car on duty (the radar's samples come).
function Dash.showing(now: number): boolean
	return ON and radar ~= nil and now - radar_at < ALIVE_S
end

function Dash.radar(p: any, now: number)
	if type(p) ~= "table" then
		return
	end
	if p.off == true then
		clear()
		return
	end
	radar, radar_at = p, now
end

function Dash.reader(p: any, now: number)
	if type(p) ~= "table" then
		return
	end
	if p.off == true then
		cams.front, cams.rear, hit = nil, nil, nil
		return
	end
	if type(p.plate) ~= "string" then
		return
	end
	if type(p.total) == "number" then
		reads = p.total
	end
	if type(p.hits) == "number" then
		hits = p.hits
	end
	read_at = now
	local cam = if p.cam == "rear" then "rear" else "front"
	local kind = if type(p.kind) == "string" and HITS[p.kind] ~= nil then p.kind else nil
	local model = if type(p.model) == "string" then p.model else nil
	local h = hit
	if kind ~= nil then
		cams[cam] = { plate = p.plate, model = model, kind = kind, at = now }
		hit = { plate = p.plate, kind = kind, cam = cam, at = now, where = nil, dist = nil, held = true }
		return
	end
	if h ~= nil and h.held and h.cam == cam and now - h.at < HOLD_S then
		return -- a hit holds its camera
	end
	cams[cam] = { plate = p.plate, model = model, kind = nil, at = now }
end

function Dash.track(p: any, _now: number)
	local h = hit
	if type(p) ~= "table" or h == nil or p.plate ~= h.plate then
		return
	end
	if p.gone == true or p.stopped == true then
		h.held = false
		hit = nil
		return
	end
	if type(p.where) == "string" then
		h.where = p.where
	end
	if type(p.dist) == "number" then
		h.dist = p.dist
	end
end

-- Drawing ------------------------------------------------------------------------

local function letters(text: string): number
	local _, n = string.gsub(text, "%S", "")
	return n
end

local function speed_number(mps: number): number
	return math.round(mps * (if METRIC then 3.6 else 2.236936292))
end

local function limit_number(mps: number): number
	-- signs come in fives (mph) or tens (km/h)
	if METRIC then
		return math.round(mps * 3.6 / 10) * 10
	end
	return math.round(mps * 2.236936292 / 5) * 5
end

local function car_words(model: string?): string
	return string.upper(model or "Vehicle")
end

local function where_words(h: Hit): string
	local parts = { HITS[h.kind][2] }
	if h.where ~= nil then
		local w = string.upper((string.gsub(h.where, "%.$", "")))
		table.insert(parts, w)
	end
	if h.dist ~= nil then
		table.insert(parts, if METRIC then string.format("%d M", math.round(h.dist)) else string.format("%d FT", math.round(h.dist * 3.28084)))
	end
	return table.concat(parts, "  ·  ")
end

-- Draws the units (display.luau, last in the frame). L: the look (look.luau).
function Dash.draw(L: any, now: number)
	if not Dash.showing(now) then
		return
	end
	local D = L.Draw
	local pic = D.picture(SHEET)
	if pic == nil then
		return
	end
	local function room(): number
		return PIECES - (if type(D.count) == "function" then D.count() else 0)
	end
	local s = SCALE
	local t = L.t or now
	local blink = math.floor(t * 4) % 2 == 0
	local h = hit
	if h ~= nil and now - h.at >= HOLD_S then
		h.held = false
		hit = nil
		h = nil
	end
	local flashing = h ~= nil and now - h.at < FLASH_S

	local function img(c: { number }, x: number, y: number, w: number?, h_: number?, col: any?, flip: boolean?)
		D.image(pic, x, y, w or c[3] * s, h_ or c[4] * s, col, uv_of(c, flip))
	end
	local function lamp(x: number, y: number, c: any)
		img(CELL.glow, x - 9 * s, y - 9 * s, 18 * s, 18 * s, c)
	end
	-- `text` (digits, "-" or blanks) in a window of `n` digits, to its right
	local function digits(text: string, n: number, wx: number, wy: number, ww: number, wh: number, c: any)
		local k = wh / 40
		local cw = 24 * k * 1.05
		local x0 = wx + (ww - n * cw) / 2
		local pad = string.rep(" ", math.max(0, n - #text)) .. string.sub(text, -n)
		img(CELL.halo, wx + 6 * s, wy + 4 * s, ww - 12 * s, wh - 8 * s, faded(c, 0.22))
		for d = 1, n do
			local ch = string.sub(pad, d, d)
			local i = if ch == "-" then 10 else tonumber(ch)
			if i ~= nil then
				img(DIGIT[i], x0 + (d - 1) * cw, wy, 24 * k, 40 * k, c)
			end
		end
	end

	local SW, SH = L.sw(), L.sh()
	local radar_up = RADAR_ON and radar.radar ~= false
	if room() < (if radar_up then RADAR_MOST else 0) + 9 then
		return -- not even the radar and the reader's case: none of it (no half a unit)
	end
	local rx, ry = SW - (RADAR_W + MARGIN_X) * s, SH - (RADAR_H + MARGIN_Y) * s
	local px = SW - (READER_W + MARGIN_X) * s
	local py = if radar_up then ry - (READER_H + GAP) * s else SH - (READER_H + MARGIN_Y) * s

	-- the radar (RADAR_MOST pieces at most)
	if radar_up then
		img(CELL.radar, rx, ry)
		local limit = if type(radar.limit) == "number" then radar.limit else nil
		for row, a in { radar.front, radar.rear } do
			local oy = (if row == 1 then 0 else 70) * s
			lamp(rx + 24.5 * s, ry + oy + 60.5 * s, LED_AMBER) -- transmitting
			if type(a) == "table" and type(a.speed) == "number" then
				lamp(rx + 24.5 * s, ry + oy + (if a.same then 34.5 else 47.5) * s, LED_AMBER)
				local over = limit ~= nil and a.speed > limit + OVER_MPS
				digits(tostring(speed_number(a.speed)), 3, rx + 72 * s, ry + oy + 18 * s, 96 * s, 48 * s,
					if over and not blink and radar.lock ~= true then faded(RED, 0.35) else RED)
				if a.closing then
					img(CELL.arrow, rx + 174 * s, ry + oy + 46 * s, 12 * s, 9 * s, RED, true)
				else
					img(CELL.arrow, rx + 174 * s, ry + oy + 26 * s, 12 * s, 9 * s, RED)
				end
				if type(a.fast) == "number" then
					digits(tostring(speed_number(a.fast)), 3, rx + 194 * s, ry + oy + 18 * s, 96 * s, 48 * s, AMBER)
					lamp(rx + 302.5 * s, ry + oy + 30.5 * s, LED_AMBER)
				end
			end
			if radar.lock == true then
				lamp(rx + 302.5 * s, ry + oy + 50.5 * s, LED_RED)
			end
		end
		if type(radar.patrol) == "number" then
			digits(tostring(speed_number(radar.patrol)), 3, rx + 372 * s, ry + 18 * s, 96 * s, 48 * s, GREEN)
		end
		digits(if limit ~= nil then tostring(limit_number(limit)) else "--", 2, rx + 372 * s, ry + 88 * s, 66 * s, 36 * s, AMBER)
		lamp(rx + 484.5 * s, ry + 34.5 * s, LED_GREEN)
		if flashing then
			lamp(rx + 484.5 * s, ry + 100.5 * s, if blink then LED_RED else faded(LED_RED, 0.3))
		end
	end

	-- the plate reader: what fits of it in the room left. Short of pieces, the
	-- hit's camera goes first (its plate, what it is), then the other plate,
	-- the bottom line, the cars' names; each drawn whole or not at all.
	local used = 4 + (if h ~= nil then 5 else 0) -- the reader, its lamps, a held camera's frame
	local budget = room() - used
	local function take(n: number): boolean
		if budget >= n then
			budget -= n
			return true
		end
		return false
	end
	local shown: { any } = {}
	for side, name in { "front", "rear" } do
		local c = cams[name]
		if c ~= nil then
			local e = { side = side, c = c, status = if c.kind ~= nil then HITS[c.kind][1] else "CLEAR",
				held = h ~= nil and h.cam == name and h.plate == c.plate, plate_on = false, status_on = false, car_on = false }
			if e.held then
				table.insert(shown, 1, e)
			else
				table.insert(shown, e)
			end
		end
	end
	for _, e in shown do
		e.plate_on = take(1 + letters(e.c.plate))
		e.status_on = e.plate_on and take(letters(e.status))
		if e.plate_on and not e.status_on and e.c.kind ~= nil then
			e.status = HITS[e.c.kind][3]
			e.status_on = take(letters(e.status))
		end
		if not e.status_on then
			break -- the hit's camera first: nothing of the other while it's short
		end
	end
	local bottom = if h ~= nil then where_words(h)
		else string.format("%d READS  ·  %d HITS  ·  4 HOTLISTS LOADED", reads, hits)
	local bottom_on = take(letters(bottom))
	for _, e in shown do
		e.car_on = e.status_on and take(letters(car_words(e.c.model)))
	end

	img(CELL.reader, px, py)
	lamp(px + 322.5 * s, py + 13.5 * s, LED_GREEN)
	if now - read_at < READ_BLINK_S then
		lamp(px + 366.5 * s, py + 13.5 * s, LED_GREEN)
	end
	if h ~= nil then
		lamp(px + 414.5 * s, py + 13.5 * s, if flashing and not blink then faded(LED_RED, 0.3) else LED_RED)
	end
	for _, e in shown do
		local c = e.c
		local wx, wy = px + (if e.side == 1 then 18 else 234) * s, py + 32 * s
		if e.held and h ~= nil then
			local on = not flashing or blink
			local col = if RED_KINDS[h.kind] then RED else AMBER
			D.rect(wx, wy, 208 * s, 118 * s, faded(col, if on then 0.2 else 0.08))
			local edge = if on then col else faded(col, 0.45)
			D.rect(wx, wy, 208 * s, 2 * s, edge)
			D.rect(wx, wy + 116 * s, 208 * s, 2 * s, edge)
			D.rect(wx, wy, 2 * s, 118 * s, edge)
			D.rect(wx + 206 * s, wy, 2 * s, 118 * s, edge)
		end
		if e.plate_on then
			local pw, ph = 135 * s, 68.4 * s
			local plx, ply = wx + (208 * s - pw) / 2, wy + 17 * s
			img(CELL.plate, plx, ply, pw, ph)
			L.T(c.plate, plx + pw / 2, ply + 20.7 * s, 20.7 * s, "condensed", PLATE_INK, "center", 0, pw - 4 * s)
		end
		if e.car_on then
			L.T(car_words(c.model), wx + 104 * s, wy + 92 * s, 8 * s, "condensed", WORDS, "center", 1.2, 190 * s)
		end
		if e.status_on then
			local sc = if c.kind == nil then GREEN elseif RED_KINDS[c.kind] then RED else AMBER
			L.T(e.status, wx + 9 * s, wy + 106 * s, 7.5 * s, "condensed", sc, nil, 1.6, 190 * s)
		end
	end
	if bottom_on then
		L.T(bottom, px + 20 * s, py + 172 * s, 7.5 * s, "condensed", if h ~= nil then (if RED_KINDS[h.kind] then RED else AMBER) else QUIET,
			nil, 1.6, 420 * s)
	end
end

return Dash
