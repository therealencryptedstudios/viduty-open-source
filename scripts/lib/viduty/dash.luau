--!strict
-- Vehicle radar and plate reader at the bottom right while you're on duty in a
-- police car. The housing is one sheet, icons/viduty_vehicle_radar.png (its
-- design: assets/cockpit-radar/radar.html); every live readout is drawn over
-- it from police.radar / police.reader (reader.luau). radar_console.luau is
-- its menu (F9 / L3 + R3); the size there scales it on top of dash_scale.
local Settings = require("viduty/settings")

local Dash = {}

local S: any = Settings
local ON = S.dash_units ~= false
local RADAR_ON = S.traffic_radar ~= false
local METRIC = S.traffic_radar_metric == true
local SCALE = math.clamp(tonumber(S.dash_scale) or 1, 0.6, 1.4)

local SHEET = "lib/viduty/icons/viduty_vehicle_radar.png"
local WIDTH, COMBINED_HEIGHT, READER_HEIGHT, RADAR_HEIGHT = 600, 326, 180, 224
-- Atlas coordinates are in design units, half the texture resolution.
local function uv(x: number, y: number, w: number, h: number): { number }
	return { x / 1024, y / 1024, (x + w) / 1024, (y + h) / 1024 }
end
local COMBINED_UV = uv(0, 0, WIDTH, COMBINED_HEIGHT)
local RADAR_UV = uv(0, 520, WIDTH, RADAR_HEIGHT)
local READER_UV = uv(0, 330, WIDTH, READER_HEIGHT)
local DIGIT_UV: { [number]: { number } } = {}
for i = 0, 10 do
	DIGIT_UV[i] = uv(620 + i * 24, 2, 24, 40) -- 0-9 and dash
end

local PIECES = 352 -- of the kit's 360 pieces per frame
local ALIVE_S = 1.5
local HOLD_S = 45
local FLASH_S = 8
local READ_BLINK_S = 0.25
local OVER_MPS = 2.2

local RED = { 255, 71, 65, 1 }
local DIM_RED = { 255, 71, 65, 0.35 }
local DIM_AMBER = { 255, 187, 69, 0.4 }
local AMBER = { 255, 187, 69, 1 }
local GREEN = { 67, 242, 143, 1 }
local WHITE = { 230, 245, 255, 1 }
local QUIET = { 167, 185, 207, 1 }

local HITS: { [string]: { string } } = {
	stolen = { "STOLEN", "STOLEN VEHICLES" },
	wanted = { "WANTED", "WANTED PERSONS" },
	bolo = { "BOLO", "BOLO MATCH" },
	hotlist = { "HOTLIST", "RADAR HOTLIST" },
	suspended = { "SUSPENDED", "DMV: SUSPENDED LICENCE" },
	expired = { "EXPIRED", "DMV: EXPIRED REGISTRATION" },
	uninsured = { "NO INS", "DMV: NO INSURANCE ON FILE" },
}
local RED_KINDS = { stolen = true, wanted = true, bolo = true, hotlist = true }

-- State --------------------------------------------------------------------------

type Cam = { plate: string, model: string?, kind: string?, reason: string? }
type Hit = { plate: string, kind: string, cam: string, at: number, where: string?, dist: number?, reason: string? }

local radar: any = nil -- the last police.radar sample
local radar_at = -99.0
local cams: { [string]: Cam? } = { front = nil, rear = nil }
local hit: Hit? = nil
local reads, hits = 0, 0
local read_at = -99.0

function Dash.camera(name: string): Cam?
	return cams[name]
end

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
	local reason = if type(p.hit) == "string" then p.hit else nil
	if kind ~= nil then
		hit = { plate = p.plate, kind = kind, cam = cam, at = now, where = nil, dist = nil, reason = reason }
	elseif h ~= nil and h.cam == cam and now - h.at < HOLD_S then
		return -- a hit holds its camera
	end
	cams[cam] = { plate = p.plate, model = model, kind = kind, reason = reason }
end

function Dash.track(p: any, _now: number)
	local h = hit
	local console = if radar ~= nil then radar.console else nil
	if console ~= nil and console.source ~= "Game" then return end
	if type(p) ~= "table" or h == nil or p.plate ~= h.plate then
		return
	end
	if p.gone == true or p.stopped == true then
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

local function speed(mps: any, metric: boolean): string
	if type(mps) ~= "number" or mps ~= mps then
		return "--"
	end
	return tostring(math.clamp(math.round(mps * (if metric then 3.6 else 2.236936292)), 0, 999))
end

local function limit_speed(mps: number, metric: boolean): number
	if metric then
		return math.round(mps * 3.6 / 10) * 10
	end
	return math.round(mps * 2.236936292 / 5) * 5
end

local function antenna(a: any): any
	return if type(a) == "table" and type(a.speed) == "number" then a else nil
end

local function direction(a: any): string
	return (if a.same then "SAME" else "OPP") .. (if a.closing then " / CLOSING" else " / AWAY")
end

local function footer(h: Hit?, now: number, metric: boolean, console: any): (string, { number })
	if h == nil then
		local color = if now - read_at < READ_BLINK_S then GREEN else QUIET
		local total = if console then console.reads else reads
		local count = if console then console.hits else hits
		local listed = if console then string.format("  /  %d LISTED", console.listed) else ""
		return string.format("%d READS  /  %d HITS", total, count) .. listed, color
	end
	local parts = { h.plate, if h.kind == "hotlist" and h.reason then string.upper(h.reason) else HITS[h.kind][2] }
	if h.where ~= nil then
		table.insert(parts, string.upper((string.gsub(h.where, "%.$", ""))))
	end
	if h.dist ~= nil then
		table.insert(parts, if metric then string.format("%d M", math.round(h.dist))
			else string.format("%d FT", math.round(h.dist * 3.28084)))
	end
	return table.concat(parts, "  /  "), if RED_KINDS[h.kind] then RED else AMBER
end

function Dash.draw(L: any, now: number)
	if not Dash.showing(now) then
		return
	end
	local D = L.Draw
	local pic = D.picture(SHEET)
	if pic == nil then
		return
	end
	local budget = PIECES - (if type(D.count) == "function" then D.count() else 0)
	if budget < 1 then
		return
	end
	local console = radar.console
	local powered = console == nil or console.powered ~= false
	local metric = if console ~= nil then console.metric == true else METRIC
	local unit = if metric then "KM/H" else "MPH"
	local radar_up = RADAR_ON and radar.radar ~= false
	local reader_up = console == nil or console.reader ~= false
	local combined = radar_up and reader_up
	local height = if combined then COMBINED_HEIGHT elseif radar_up then RADAR_HEIGHT else READER_HEIGHT
	local brightness = if console ~= nil then console.brightness / 100 else 1
	local meter_top = if combined then 0 else -102
	local panel_uv = if combined then COMBINED_UV elseif radar_up then RADAR_UV else READER_UV
	local function tint(color: { number }): { number }
		if brightness == 1 then return color end
		return { math.round(color[1] * brightness), math.round(color[2] * brightness),
			math.round(color[3] * brightness), color[4] }
	end
	local sw, sh = L.sw(), L.sh()
	local size = if console ~= nil and type(console.size) == "number" then math.clamp(console.size, 75, 135) / 100 else 1
	local s = math.min(SCALE * size, sw / (WIDTH + 56), sh / (height + 48))
	local x, y = sw - (WIDTH + 28) * s, sh - (height + 24) * s
	D.image(pic, x, y, WIDTH * s, height * s, tint({255, 255, 255, if powered then 1 else 0.45}), panel_uv)
	budget -= 1

	local function label(value: string, dx: number, dy: number, cap: number, max_width: number, color: { number }, align: string?)
		local _, cost = string.gsub(value, "%S", "")
		if cost <= budget then
			L.T(value, x + dx * s, y + dy * s, cap * s, "condensed", tint(color), align, 0, max_width * s)
			budget -= cost
		end
	end

	local function digits(value: string, cx: number, color: { number })
		if #value > budget then
			return
		end
		for index = 1, #value do
			local d = tonumber(string.sub(value, index, index)) or 10
			local dx = cx + (index - 1 - #value / 2) * 24
			D.image(pic, x + dx * s, y + (188 + meter_top) * s, 24 * s, 40 * s, tint(color), DIGIT_UV[d])
		end
		budget -= #value
	end

	local blink = math.floor((L.t or now) * 4) % 2 == 0
	label("F9 / L3 + R3", 470, 24, 11, 125, WHITE, "right")
	if not powered then
		label("RADAR OFF", WIDTH / 2, height / 2, 24, 260, WHITE, "center")
		return
	end

	local h = hit
	if h ~= nil and now - h.at >= HOLD_S then
		hit, h = nil, nil
	end
	local flashing = h ~= nil and now - h.at < FLASH_S

	local function camera(name: string, left: number)
		local held_camera = if console ~= nil then console.holds[name] else nil
		local c = held_camera or cams[name]
		if c == nil then
			label("SCANNING", left + 120, 99, 13, 220, QUIET, "center")
			return
		end
		local kind = c.kind
		local alert = if kind == nil then GREEN elseif RED_KINDS[kind] then RED else AMBER
		local held = h ~= nil and h.cam == name and h.plate == c.plate
		local plate_color = if held_camera then AMBER elseif not held then WHITE elseif flashing and not blink
			then (if kind ~= nil and RED_KINDS[kind] then DIM_RED else DIM_AMBER)
			else alert
		label(c.plate, left + 120, 91, 24, 220, plate_color, "center")
		local verdict = if held_camera then "HELD" elseif kind ~= nil then HITS[kind][1] else "CLEAR"
		label(verdict, left + 235, 67, 9, 73, if held_camera then AMBER else alert, "right")
		label(string.upper(c.model or "Vehicle"), left + 120, 124, 10, 224, QUIET, "center")
	end
	if reader_up then
		if h ~= nil and h.cam == "rear" then
			camera("rear", 308)
			camera("front", 52)
		else
			camera("front", 52)
			camera("rear", 308)
		end
	end

	if radar_up then
		local front, rear = antenna(radar.front), antenna(radar.rear)
		local select_front = console == nil or console.front
		local primary = if select_front then front else rear
		local secondary = if select_front then rear else front
		if console == nil and primary == nil then primary, secondary, select_front = rear, nil, false end
		local limit = if type(radar.limit) == "number" then radar.limit else nil
		local manually_locked = if console ~= nil then console.manualLock else nil
		local locked = radar.lock == true or manually_locked ~= nil
		local over = primary ~= nil and limit ~= nil and primary.speed > limit + OVER_MPS
		digits(speed(if primary ~= nil then primary.speed else nil, metric), 130, if over and not locked and not blink then DIM_RED else RED)
		digits(speed(if manually_locked ~= nil then manually_locked elseif primary ~= nil then primary.fast else nil, metric), 300, AMBER)
		digits(speed(radar.patrol, metric), 470, GREEN)
		local unit_text = if limit == nil then unit else string.format("LIMIT %d %s", limit_speed(limit, metric), unit)
		label(unit_text, 470, 236 + meter_top, 11, 155, QUIET, "center")
		if secondary ~= nil then
			label((if select_front then "REAR " else "FRONT ") .. speed(secondary.speed, metric), 130, 236 + meter_top, 11, 155, RED, "center")
		end
		if locked then
			label(if manually_locked ~= nil then "LOCKED SPEED" else "STOP LOCK", 300, 236 + meter_top, 11, 155, AMBER, "center")
		elseif secondary ~= nil then
			label((if select_front then "REAR FAST " else "FRONT FAST ") .. speed(secondary.fast, metric), 300, 236 + meter_top, 11, 155, AMBER, "center")
		end
		local active = if select_front then "FRONT" else "REAR"
		if primary ~= nil then
			active ..= "  /  " .. direction(primary)
		elseif console ~= nil then
			active ..= if console.same then "  /  SAME" else "  /  OPP"
		end
		label(active, 60, 264 + meter_top, 10, 240, QUIET)
		local signal = if primary ~= nil then primary.signal or 5 else 0
		label(string.format("SIGNAL %d/5", signal), 540, 264 + meter_top, 10, 110, QUIET, "right")
		if console ~= nil and not console.audio then label("MUTED", 300, 264 + meter_top, 10, 90, QUIET, "center") end
	end

	local status, status_color = footer(if reader_up then h else nil, now, metric, console)
	if not reader_up then status = "PLATE READER OFF" end
	if console ~= nil and console.source ~= "Game" then status = string.upper(console.source) .. "  /  " .. status end
	label(status, WIDTH / 2, height - (if radar_up then 24 else 17), 10, 480, status_color, "center")
end

return Dash
