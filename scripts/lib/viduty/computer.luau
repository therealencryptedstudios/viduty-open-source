-- viDuty: the police computer in your patrol car (an MDT), drawn in the game's
-- own look by VISE's UI kit (scripts/lib/ui_kit*.luau): the map section's
-- page, with the tab names in a bar at the top.
--
--   Call      the call under way: what, where, how far, who's involved
--   People    everyone whose ID you checked, this shift and before: warrants,
--             licence, stops, tickets, arrests; A opens their full record
--   Vehicles  the plates you ran (owner, stolen, registration, insurance);
--             "Run the plate ahead" checks the car in front of yours
--   Records   recent stops, tickets, arrests, calls and pursuits, by kind
--   BOLO      be-on-the-lookouts from runners, pursuits and calls; X clears one
--   Shift     this shift's counts and the career's
--
-- Open it with F7 (settings.luau computer_key) or the radio menu's "Police
-- computer" row (police.computer {open}), in your patrol car or within a few
-- metres of it, slow or stopped. LB / RB (Q / E) change tab, the D-pad or the
-- arrows move, A / Enter opens, B / Backspace goes back and closes.
--
-- The book behind it is lib/viduty/recordbook.luau (records.luau fills it).
-- The UI kit is loaded the first time the computer opens and draws only while
-- it is open: closed, the part reads one key a tick and asks where your car
-- is once a second. VISE gives a script 8 tick handlers and the parts use
-- them all, so this runs on a repeating timer instead (once per VISE tick).
--
-- Works with the other parts through the bus only (handles as hex):
--   in:  police.duty {on}                 on or off duty
--        police.computer {open?, close?, by?}  open it (the radio menu's row) or close it
--        police.patrol_car {car}          the patrol car the duty kit parked for you
--        police.list {open}               a list menu opened (the computer closes) or closed
--        afk.computer {open?, close?, tab?, key?, keyboard?}  AFK test runs: open, show a tab, press a menu key,
--                                          keyboard false = only the controller moves the menu
--   out: police.line {text}               why it didn't open, a plate run's answer
--        police.radio {lines}             the dispatcher reads a plate run back
--        police.map.set {id = "bolo:<n>", kind = "area", x, y, radius, route, name, owner = "computer", seconds}
--                                          A on a BOLO: its last-seen spot on the map (map.luau)
--        police.map.clear {id}             the BOLO was cleared
--        police.hint_clear {by}            the duty part's hint box goes when the computer opens
--        police.computer_state {open}     it opened or closed (other parts may stay quiet meanwhile)

return function(vise: any)
local Book = require("viduty/recordbook")
local Settings = require("viduty/settings")
local Util = require("viduty/util")
local UIKit = require("viduty/uikit")
local Cars: { [string]: { string } } = require("viduty/radio_cars")

local S: any = Settings
local ON = S.computer_on ~= false
local KEY: string = if type(S.computer_key) == "string" then S.computer_key else "F7"
local NEAR_M: number = if type(S.computer_near_m) == "number" then S.computer_near_m else 6.0
local OPEN_SPEED = 4.0 -- m/s: faster than this and it won't open
-- While it's open, the game's other controls are off each frame (shooting,
-- aiming, driving, walking, the phone, the camera): game_actions.luau says which.
local LOCK = S.computer_lock_controls ~= false
local LOCK_LIST: { number } = if LOCK then require("viduty/game_actions") else {}
local CLOSE_SPEED = 9.0 -- m/s: it closes when the car gets going (eyes on the road)
local CAR_EVERY_MS = 1000 -- closed and on duty: where your car is, this often
local SLOW_MS = 200 -- the slow timer: a plate run's answer, your car
local REFRESH_MS = 500 -- open: the shown tab's words are made again this often
local AFTER_MS = 600 -- after it closes, the kit keeps the menu buttons from the game until let go
local LIST_ROWS = 8 -- a list shows this many rows (the game draws 400 sprites a frame, a letter each)
local LOG_CHARS = 230 -- the Records and History logs show entries up to this many letters
local SHEET_MARGIN = 64 -- the sheet's values end this far (in the kit's units) from the screen's right edge
local CALL_GLYPHS = 225 -- letters the Call tab's sheet and text share (the page's own take about 120 more; the kit's cap is 360)
local PLATE_RUN_MS = 2600 -- Dispatch takes this long to answer a plate run
local AHEAD_M = 30.0 -- "the plate ahead": a car at most this far in front of yours
local STATS_EVERY_MS = 60000
local POLICE_CLASS = 18
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT's entity type for vehicles (as traffic.luau)

local FILTERS = { "All", "Stops", "Tickets", "Arrests", "Calls", "Pursuits" }
local FILTER_KINDS: { [string]: { [string]: boolean } } = {
	Stops = { stop = true, id = true },
	Tickets = { ticket = true },
	Arrests = { arrest = true, booked = true },
	Calls = { call = true },
	Pursuits = { pursuit = true, bolo = true, plate = true },
}
local TABS = { "Call", "People", "Vehicles", "Records", "BOLO", "Shift", "Court" }

local to_hex, from_hex = Util.to_hex, Util.from_hex

local function log(message: string)
	vise.log("police_computer: " .. message)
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

if not ON then
	log("the computer is off (settings.luau computer_on)")
	return
end

-- Seconds since VISE started, with fractions, and the last tick's cost of all
-- scripts together in microseconds (VISE's Luau has no os library).
local function clock(): (number, number)
	local ok, s = pcall(vise.stats)
	if ok and type(s) == "table" and type(s.uptime_ms) == "number" then
		return s.uptime_ms / 1000, tonumber(s.last_tick_us) or 0
	end
	return 0, 0
end

local function valid(h: string?): boolean
	if h == nil then
		return false
	end
	local ok, yes = pcall(vise.native.handle_valid, h)
	return ok and yes == true
end

local function player_ped(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and valid(ped) then
		return ped
	end
	return nil
end

local function position(e: string): (number?, number?, number?)
	local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
	if ok and type(x) == "number" then
		return x, y, z
	end
	return nil, nil, nil
end

local function forward(e: string): (number?, number?)
	local ok, x, y = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", e)
	if ok and type(x) == "number" and type(y) == "number" then
		local len = math.sqrt(x * x + y * y)
		if len > 0.001 then
			return x / len, y / len
		end
	end
	return nil, nil
end

local function speed(e: string): number
	local ok, s = call("ENTITY::GET_ENTITY_SPEED", "h->f32", e)
	return if ok and type(s) == "number" then s else 0
end

-- Your patrol car (police.patrol_car) counts as police even when the game
-- doesn't count it (Key Lento's white car, 2026-12-11).
local patrol_hex: string? = nil
local function is_police_car(car: string): boolean
	if patrol_hex ~= nil and to_hex(car) == patrol_hex then
		return true
	end
	local ok, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
	if ok and law == true then
		return true
	end
	local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
	return ok_c and class == POLICE_CLASS
end

local function car_using(me: string): string?
	local ok, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
	if ok and valid(car) then
		return car
	end
	return nil
end

local function distance(a: string, b: string): number?
	local ax, ay, az = position(a)
	local bx, by, bz = position(b)
	if ax == nil or bx == nil or ay == nil or by == nil or az == nil or bz == nil then
		return nil
	end
	return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2 + (az - bz) ^ 2)
end

-- "north-east" from a step east (dx) and north (dy).
local COMPASS = { "north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west" }
local function compass(dx: number, dy: number): string
	local a = math.deg(math.atan2(dx, dy)) % 360 -- 0 = north, 90 = east
	return COMPASS[math.floor((a + 22.5) / 45) % 8 + 1]
end

-- Same as traffic.luau's make_plate (and records.luau's): a car's plate from its handle.
local plate_of = Util.plate_for

-- The model's words and its radio clip ("car_buffalo"), or nil.
local function model_of(car: string): (string?, string?)
	local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
	if ok and type(model) == "string" then
		local e = Cars[string.upper(string.sub(model, 3))]
		if e ~= nil then
			return e[2], "car_" .. e[1]
		end
	end
	return nil, nil
end

-- The cars around a point (traffic.luau's scan, the same natives).
local function cars_near(x: number, y: number, z: number, r: number): { string }
	local list: { string } = {}
	local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if not ok_set then
		return list
	end
	if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, r, set, VEHICLES) then
		local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		for i = 0, (if ok_n then n else 0) - 1 do
			local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
			if ok_item then
				local ok_car, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
				if ok_car and valid(car) then
					table.insert(list, car)
				end
			end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return list
end

-- The nearest car in front of `mine` (within AHEAD_M, roughly in its line).
local function car_ahead(mine: string): string?
	local x, y, z = position(mine)
	local fx, fy = forward(mine)
	if x == nil or y == nil or z == nil or fx == nil or fy == nil then
		return nil
	end
	local best, best_score = nil, math.huge
	for _, car in cars_near(x + fx * AHEAD_M * 0.5, y + fy * AHEAD_M * 0.5, z, AHEAD_M * 0.75) do
		if car ~= mine then
			local cx, cy = position(car)
			if cx ~= nil and cy ~= nil then
				local dx, dy = cx - x, cy - y
				local d = math.sqrt(dx * dx + dy * dy)
				local along = dx * fx + dy * fy
				local side = math.abs(dx * fy - dy * fx)
				if along > 2 and d <= AHEAD_M and side <= 3.5 + along * 0.15 then
					local score = along + side * 3
					if score < best_score then
						best, best_score = car, score
					end
				end
			end
		end
	end
	return best
end

-- State ---------------------------------------------------------------------------

local on_duty = false
local my_car: string? = nil -- the police car you were last in (or the one the duty kit parked)
local UI: any = nil -- the kit, loaded on first open
local kit_failed: string? = nil
local page: any = nil -- the computer's page
local sub: any = nil -- a person's or vehicle's record page, when open
local is_open = false
local opened_by = "" -- "key", "radio", "afk" ...
local opened_at = 0
local after_ms = 0 -- ms left of ticking the kit after it closed
local refresh_ms = 0
local shown_version = -1
local shown_tab = 0
local shown_filter = 0
local want_open: string? = nil -- "key", "radio", "afk": open on the next tick
local want_close: string? = nil
local afk_tab: number? = nil
local car_ms = 0
local plate_run: { plate: string, car: string, model: string?, clip: string?, left: number }? = nil
local plate_note: string? = nil -- the last plate run's answer, on its row

-- Cost, while open: a line a minute and one when it closes.
local stats = { ticks = 0, total_us = 0, most_us = 0, pieces = 0, since = 0, all_us = 0 }
local closed_us, closed_n = 0, 0 -- all scripts' tick cost while it's closed (sampled), for the close line

local function line(text: string)
	vise.events.emit("police.line", { text = text })
end

-- Words ----------------------------------------------------------------------------

local function count(n: number, one: string, many: string): string
	return string.format("%d %s", n, if n == 1 then one else many)
end

local function age_of(born: string?): number?
	local y = if born ~= nil then tonumber(string.match(born, "(%d+)$")) else nil
	if y == nil then
		return nil
	end
	-- the mod's dates of birth count back from 2026 (people.luau AGE_YEAR)
	return math.max(0, 2026 - y)
end

local function cap_words(s: string): string
	return (string.gsub(s, "^%l", string.upper))
end

-- The call tab's sheet, the words on its left, and a log line about it.
-- The kit draws every letter as one of the game's script sprites (360 a
-- frame at most, shared): long texts are cut to a number of letters.
local function glyphs(text: string): number
	local _, n = string.gsub(text, "%S", "")
	return n
end

-- One paragraph cut to at most n letters (not counting spaces), at a word,
-- with "..." when cut.
local function clip_text(text: string, n: number): string
	if glyphs(text) <= n then
		return text
	end
	local out, used = {}, 0
	for word in string.gmatch(text, "%S+") do
		local g = glyphs(word)
		if used + g + 3 > n then
			break
		end
		table.insert(out, word)
		used += g
	end
	return table.concat(out, " ") .. "..."
end

local function call_view(): ({ [string]: any }, string, string)
	local c = Book.call
	local rows = {}
	if c == nil then
		local last = Book.last_call
		local s = Book.shift
		table.insert(rows, { label = "Status", value = if on_duty then "Available" else "Off duty" })
		if last ~= nil then
			table.insert(rows, { label = "Last call", value = tostring(last.title) })
			table.insert(rows, { label = "Result", value = cap_words(tostring(last.result or "closed")) })
			if type(last.rating) == "string" then
				table.insert(rows, { label = "Rating", value = cap_words(last.rating) })
			end
			table.insert(rows, { label = "Closed", value = Book.ago(tonumber(last.t) or 0, last.s) })
		end
		if s ~= nil and s.ended == nil then
			table.insert(rows, { label = "Calls this shift", value = string.format("%d of %d answered", s.closed, s.calls) })
		end
		local text = if on_duty then "No call right now. Dispatch sends one every few minutes while you're on duty; it shows here, with where it is and who's involved."
			else "You're off duty. Go on duty and Dispatch sends you calls."
		if last ~= nil and type(last.summary) == "string" and last.summary ~= "" then
			text = string.format("**Last call:** %s.\n%s", clip_text(last.summary, 150), text)
		end
		return { title = "No active call", rows = rows }, text, "no call"
	end
	local suspect = if type(c.suspect) == "string" then from_hex(c.suspect) else nil
	local status = tostring(c.state or "new")
	local me = player_ped()
	local dist_text = nil
	local tx, ty = nil, nil
	if suspect ~= nil and valid(suspect) then
		tx, ty = position(suspect)
	elseif type(c.x) == "number" and type(c.y) == "number" then
		tx, ty = c.x, c.y
	end
	if me ~= nil and tx ~= nil and ty ~= nil then
		local mx, my = position(me)
		if mx ~= nil and my ~= nil then
			local d = math.sqrt((tx - mx) ^ 2 + (ty - my) ^ 2)
			dist_text = string.format("%d m %s", math.floor(d + 0.5), compass(tx - mx, ty - my))
			if status == "new" or status == "en route" then
				status = if d <= 40 then "On scene" else "En route"
			end
		end
	end
	table.insert(rows, { label = "Status", value = cap_words(status) })
	table.insert(rows, { label = "Received", value = Book.ago(c.t or 0, nil) })
	if type(c.code) == "string" then
		table.insert(rows, { label = "Code", value = c.code })
	end
	if type(c.where) == "string" then
		table.insert(rows, { label = "Where", value = c.where })
	end
	table.insert(rows, { label = "Distance", value = dist_text or "Waypoint on your map" })
	-- the people involved: the suspect by name once you have their ID
	local people = if type(c.people) == "table" then c.people else {}
	local shown = 0
	for _, w in people do
		if type(w) == "table" and shown < 4 then
			shown += 1
			-- their name once you checked their ID (records.luau writes it), else what they look like
			local name = if type(w.name) == "string" then w.name else nil
			local what = name or (if type(w.desc) == "string" then cap_words(w.desc) else "Unknown")
			if w.gone == true then
				what ..= " (left)"
			end
			table.insert(rows, { label = cap_words(tostring(w.role or "involved")), value = what })
		end
	end
	if type(c.warrant) == "string" then
		table.insert(rows, { label = "Wanted for", value = c.warrant, icon = "star" })
	end
	-- the call text, then what you found out and what happened so far, in the
	-- letters the sheet leaves (CALL_GLYPHS in all)
	local budget = CALL_GLYPHS
	for _, r in rows do
		budget -= glyphs(tostring(r.label)) + glyphs(tostring(r.value))
	end
	budget = math.max(60, budget)
	local text = clip_text(if type(c.text) == "string" then c.text else tostring(c.title), budget)
	budget -= glyphs(text)
	for _, part in { { "So far", c.outcomes }, { "Found out", c.clues } } do
		local list = part[2]
		if type(list) == "table" and #list > 0 and budget >= 30 then
			local items = {}
			for i = #list, 1, -1 do
				table.insert(items, (string.gsub(tostring(list[i]), "[%.%s]+$", "")))
			end
			local more = clip_text(table.concat(items, "; ") .. ".", budget - #part[1] - 1)
			text ..= string.format("\n**%s:** %s", part[1], more)
			budget -= glyphs(more) + #part[1] + 1
		end
	end
	return { title = tostring(c.title), rows = rows }, text, string.format("%s, %s", tostring(c.title), dist_text or "no distance")
end

local function shift_view(): ({ [string]: any }, string)
	local s = Book.shift
	local rows = {}
	local title
	if s == nil then
		title = "No shift yet"
	else
		local mins = if s.ended ~= nil then math.floor(((s.ended or 0) - s.start) / 60) else math.floor((Book.now() - s.start) / 60)
		title = string.format("Shift %d", s.n)
		table.insert(rows, { label = if s.ended ~= nil then "Worked" else "On duty", value = if mins >= 60
			then string.format("%d h %02d min", mins // 60, mins % 60) else string.format("%d min", math.max(0, mins)) })
		table.insert(rows, { label = "Calls answered", value = string.format("%d of %d", s.closed, s.calls) })
		table.insert(rows, { label = "Stops", value = tostring(s.stops) })
		table.insert(rows, { label = "IDs checked", value = tostring(s.ids) })
		table.insert(rows, { label = "Plates run", value = tostring(s.plates) })
		table.insert(rows, { label = "Tickets", value = tostring(s.tickets) })
		table.insert(rows, { label = "Arrests", value = tostring(s.arrests) })
		table.insert(rows, { label = "Booked", value = tostring(s.booked) })
		table.insert(rows, { label = "Pursuits", value = tostring(s.pursuits) })
		table.insert(rows, { label = "BOLOs out", value = tostring(s.bolos) })
	end
	local c = Book.career
	local text
	if c ~= nil and (c.shifts or 0) > 0 then
		text = string.format("**Career:** %s, %s, %s, %s and %s answered.", count(c.shifts or 0, "shift", "shifts"),
			count(c.stops, "stop", "stops"), count(c.tickets, "ticket", "tickets"), count(c.arrests, "arrest", "arrests"),
			count(c.closed, "call", "calls"))
	else
		text = "**Career:** this is your first shift on record."
	end
	return { title = title, rows = rows }, text
end

local function person_detail(p: Book.Person): { [string]: any }
	local lines = {}
	local age = age_of(p.b)
	table.insert(lines, string.format("Born %s%s%s", p.b or "?", if age ~= nil then string.format(" (%d)", age) else "",
		if p.m == true then ", male" elseif p.m == false then ", female" else ""))
	local warrant = Book.active_warrant(p)
	table.insert(lines, if warrant ~= nil then "**Warrant:** " .. warrant else "No warrants")
	if p.lic ~= nil then
		table.insert(lines, "Licence: " .. p.lic)
	end
	table.insert(lines, string.format("%s, %s, %s", count(p.stops, "stop", "stops"), count(p.tickets, "ticket", "tickets"),
		count(p.arrests, "arrest", "arrests")))
	table.insert(lines, "Last seen " .. Book.ago(p.last, nil))
	return { title = p.n, body = table.concat(lines, "\n") }
end

local function vehicle_detail(v: Book.Vehicle): { [string]: any }
	local lines = {}
	table.insert(lines, "**" .. (v.md or "Make unknown") .. "**")
	table.insert(lines, "Owner: " .. (v.o or "unknown"))
	table.insert(lines, string.format("Registration %s, insurance %s", string.lower(v.reg), string.lower(v.ins)))
	table.insert(lines, if v.st then "**REPORTED STOLEN**" else "No reports")
	table.insert(lines, string.format("Checked %s, last %s", count(v.n, "time", "times"), Book.ago(v.last, nil)))
	return { title = v.p, body = table.concat(lines, "\n") }
end

-- Log entries, newest first, up to LOG_CHARS letters: { text, filter }.
local function log_entries(list: { Book.Entry }, kinds: { [string]: boolean }?, filter: string): { any }
	local out = {}
	local used = 0
	for _, e in list do
		if kinds == nil or kinds[e.k] then
			local text = string.format("**%s** %s", Book.ago(e.t, e.s), e.x)
			used += #text
			if #out > 0 and used > LOG_CHARS then
				break
			end
			table.insert(out, { text = text, filter = filter })
		end
	end
	return out
end

-- Pages -------------------------------------------------------------------------------

local open_record -- (kind, key): a person's or a vehicle's record page

local function people_rows(): { any }
	local rows = {}
	for _, p in Book.sorted(Book.people) do
		local key = Book.person_key(p.n, p.b)
		table.insert(rows, UI.action(p.n, function()
			open_record("person", key)
		end, { id = "p:" .. key, badge = if Book.active_warrant(p) ~= nil then "Wanted" else nil, detail = person_detail(p) }))
		if #rows >= 30 then
			break
		end
	end
	if #rows == 0 then
		table.insert(rows, UI.action("No IDs on record", nil, { id = "none", desc =
			"Ask someone for their ID from the talk list: everyone you check is kept here, with their warrants, licence, stops, tickets and arrests." }))
	end
	return rows
end

local run_plate_ahead -- below

local function vehicle_rows(): { any }
	local rows = {}
	local run_desc = plate_note or "Checks the plate of the car in front of your patrol car with Dispatch: owner, registration, insurance, stolen."
	table.insert(rows, UI.action(if plate_run ~= nil then "Running " .. plate_run.plate .. "..." else "Run the plate ahead", function()
		run_plate_ahead()
	end, { id = "run", detail = { title = "Plate check", body = run_desc } }))
	for _, v in Book.sorted(Book.vehicles) do
		local plate = v.p
		table.insert(rows, UI.action(plate, function()
			open_record("vehicle", plate)
		end, { id = "v:" .. plate, badge = if v.st then "Stolen" else nil, detail = vehicle_detail(v) }))
		if #rows >= 30 then
			break
		end
	end
	return rows
end

-- How far and which way a spot is from you, e.g. "420 m north-east".
local function from_me(x: any, y: any): string?
	local me = player_ped()
	if me == nil or type(x) ~= "number" or type(y) ~= "number" then
		return nil
	end
	local mx, my = position(me)
	if mx == nil or my == nil then
		return nil
	end
	local d = math.sqrt((x - mx) ^ 2 + (y - my) ^ 2)
	if d < 30 then
		return "close to you"
	end
	return string.format("%d m %s", math.floor(d + 0.5), compass(x - mx, y - my))
end

-- A on a BOLO: its last-seen spot as a circle on the map with a route
-- (police.map.set, the map part of track 6), for ten minutes.
local BOLO_MAP_S = 600
local function bolo_on_map(b: any)
	local n = vise.events.emit("police.map.set", { id = "bolo:" .. b.id, kind = "area", x = b.px, y = b.py, z = 0,
		radius = 150, route = true, name = "BOLO", owner = "computer", seconds = BOLO_MAP_S })
	local far = from_me(b.px, b.py)
	line(if n > 0 then string.format("BOLO %d: last seen %s. It's on your map.", b.id, far or "nearby")
		else string.format("BOLO %d: last seen %s.", b.id, far or "nearby"))
	log(string.format("BOLO %d shown on the map (%d listener(s)), %s", b.id, n, far or "no distance"))
end

local function bolo_rows(): { any }
	local rows = {}
	for _, on in { true, false } do
		for _, b in Book.bolos do
			if b.on == on then
				local far = if type(b.px) == "number" then from_me(b.px, b.py) else nil
				local body = string.format("**%s**\n%s\nOut %s, from %s.%s%s", b.x, b.d, Book.ago(b.t, b.s),
					if b.from == "ran" then "a stop" else b.from, if far ~= nil then "\nLast seen " .. far .. "." else "",
					if on then "" else "\nCleared.")
				local show = if on and far ~= nil then function()
					bolo_on_map(b)
				end else nil
				table.insert(rows, UI.action(b.x, show, { id = "b:" .. b.id, bolo = b.id, disabled = not on,
					badge = if on then "BOLO " .. b.id else "Cleared", detail = { title = string.format("BOLO %d: %s", b.id, b.k), body = body } }))
			end
		end
	end
	if #rows == 0 then
		table.insert(rows, UI.action("No BOLOs out", nil, { id = "none", desc =
			"A car that gets away from a stop or a pursuit, or someone who outruns you, goes out as a BOLO here: be on the lookout. A plate you run or an ID you check that matches one says so." }))
	end
	return rows
end

-- Fills the shown tab (and the call's distance) from the book.
local function court_rows(): { any }
	local rows = {}
	for i = #Book.cases, 1, -1 do
		local c = Book.cases[i]
		local status = c.result or (if c.warrant == "Active" then "Warrant active" else "Awaiting review")
		table.insert(rows, UI.action(string.format("%03d  %s", c.id, c.name), nil, {
			id = "case:" .. c.id, badge = status,
			detail = { title = c.charge, body = c.kind .. " · " .. status },
		}))
	end
	if #rows == 0 then
		table.insert(rows, UI.action("No cases on file", nil, { id = "court-empty",
			detail = { title = "Court docket", body = "Citations and bookings appear here. Open a charged person's record to file a warrant." },
		}))
	end
	return rows
end

local function refresh(force: boolean?)
	if page == nil then
		return
	end
	local tab = page.tabs[page.tab]
	local name = TABS[page.tab]
	if not force and Book.version == shown_version and page.tab == shown_tab and name ~= "Call"
		and not (name == "Records" and tab.list ~= nil and tab.list.selected ~= shown_filter) and plate_run == nil then
		return
	end
	local changed_tab = page.tab ~= shown_tab
	shown_version, shown_tab = Book.version, page.tab
	local note = ""
	if name == "Call" then
		local sheet, text, what = call_view()
		tab.sheet = sheet
		tab.left = text
		note = what
	elseif name == "People" then
		tab.list:set_rows(people_rows())
		note = string.format("%d on record", #tab.list.rows)
	elseif name == "Vehicles" then
		tab.list:set_rows(vehicle_rows())
		note = string.format("%d on record", #tab.list.rows - 1)
	elseif name == "Records" then
		local i = tab.list.selected
		shown_filter = i
		local f = FILTERS[i] or "All"
		tab.rows = log_entries(Book.log, FILTER_KINDS[f], f)
		note = string.format("%s, %d shown of %d", f, #tab.rows, #Book.log)
	elseif name == "BOLO" then
		tab.list:set_rows(bolo_rows())
		note = string.format("%d out", Book.active_bolos())
	elseif name == "Court" then
		tab.list:set_rows(court_rows())
		note = string.format("%d on file", #Book.cases)
	elseif name == "Shift" then
		local sheet, text = shift_view()
		tab.sheet = sheet
		tab.left = text
		note = sheet.title
	end
	if changed_tab then
		log(string.format("tab %s (%s)", name, note))
	end
end

-- Words on a sheet's left (the space the game fills with a picture).
local function draw_left(text: string, heading: string)
	local Parts, Look = UI.parts, UI.look
	local M = Look.map
	local x = M.image_x + Look.u(60)
	Parts.heading(heading, x, Look.u(206), M.title_cap, M.title_tracking)
	Parts.body(text, x, Look.u(262), Look.u(860), 0)
end

local function make_page()
	local tabs = {
		{ name = "Call", sheet = { title = "", rows = {} } },
		{ name = "People", rows = {} },
		{ name = "Vehicles", rows = {} },
		{ name = "Records", filters = FILTERS, rows = {}, empty = "Nothing on record yet. Stops, tickets, arrests, calls and pursuits show here." },
		{ name = "BOLO", rows = {} },
		{ name = "Shift", sheet = { title = "", rows = {} } },
		{ name = "Court", rows = {} },
	}
	local p = UI.page({
		bar = "top",
		tabs = tabs,
		on_key = function(pg: any, action: string, row: any)
			if action == "alt" and TABS[pg.tab] == "BOLO" and row ~= nil and row.bolo ~= nil then
				for _, b in Book.bolos do
					if b.id == row.bolo and b.on then
						b.on = false
						vise.events.emit("police.map.clear", { id = "bolo:" .. b.id })
						Book.changed()
						Book.add_log("bolo", string.format("BOLO %d cleared: %s.", b.id, b.x))
						log(string.format("BOLO %d cleared from the computer", b.id))
					end
				end
				refresh(true)
			end
		end,
	})
	local base_draw = p.draw
	local base_update = p.update
	p.update = function(self: any, dt: number): boolean
		local keep = base_update(self, dt)
		local tab = self.tabs[self.tab]
		if keep and (self.tab ~= shown_tab
			or (TABS[self.tab] == "Records" and tab.list ~= nil and tab.list.selected ~= shown_filter)) then
			refresh(true)
		end
		return keep
	end
	p.draw = function(self: any, on_top: boolean?)
		local G = UI.look.page
		local keep = G.list_bottom
		G.list_bottom = G.list_top + G.pitch * LIST_ROWS
		-- the sheet's values end short of the screen's edge (the kit's measured
		-- right edge is at it)
		local M = UI.look.map
		local keep_right = M.sheet_right
		M.sheet_right = math.min(keep_right, UI.draw.width() - UI.look.u(SHEET_MARGIN))
		local name = TABS[self.tab]
		-- the button hints for the shown tab
		local list = self.tabs[self.tab].list
		local row = if list ~= nil then list.rows[list.selected] else nil
		self.extra_hints = if name == "People" or name == "Vehicles" then { { "accept", "Open" } }
			elseif name == "BOLO" and row ~= nil and row.bolo ~= nil and not row.disabled then
				(if row.on_select ~= nil then { { "accept", "Show on map" }, { "alt", "Clear BOLO" } } else { { "alt", "Clear BOLO" } })
			else nil
		base_draw(self, on_top)
		G.list_bottom = keep
		M.sheet_right = keep_right
		local tab = self.tabs[self.tab]
		if type(tab.left) == "string" then
			draw_left(tab.left, if name == "Call" then "Dispatch" else "Officer")
		end
	end
	return p
end

-- A person's or a vehicle's record: its sheet, and its history as a log.
open_record = function(kind: string, key: string)
	local title, rows, history = "", {}, {}
	local actions = {}
	if kind == "person" then
		local p = Book.people[key]
		if p == nil then
			return
		end
		local age = age_of(p.b)
		local warrant = Book.active_warrant(p)
		title = p.n
		rows = {
			{ label = "Born", value = (p.b or "?") .. (if age ~= nil then string.format(" (%d)", age) else "") },
			{ label = "Sex", value = if p.m == true then "Male" elseif p.m == false then "Female" else "Unknown" },
			{ label = "Warrant", value = warrant or "None", icon = if warrant ~= nil then "star" else nil },
			{ label = "Licence", value = if p.lic ~= nil then cap_words(p.lic) else "Not checked" },
			{ label = "Charges", value = p.ch or "None" },
			{ label = "Stops", value = tostring(p.stops) },
			{ label = "Tickets", value = tostring(p.tickets) },
			{ label = "Arrests", value = tostring(p.arrests) },
			{ label = "First seen", value = Book.ago(p.first, nil) },
		}
		history = p.h
		if p.ch ~= nil and p.ch ~= "" and warrant == nil then
			table.insert(actions, UI.action("File warrant", function()
				if Book.active_warrant(p) == nil and Book.file_case(p, p.ch or "", "Warrant request") then
					actions[1] = UI.action("Warrant filed", nil, { id = "warrant" })
					local tab = sub and sub.tabs[3]
					if tab ~= nil then tab.list:set_rows(actions) end
				end
			end, { id = "warrant", detail = { title = "File warrant", body = "Open a warrant for the charges on this record. Booking the subject serves the warrant." } }))
		end
	else
		local v = Book.vehicles[key]
		if v == nil then
			return
		end
		title = v.p
		rows = {
			{ label = "Vehicle", value = v.md or "Unknown" },
			{ label = "Owner", value = v.o or "Unknown" },
			{ label = "Stolen", value = if v.st then "Reported stolen" else "No reports", icon = if v.st then "star" else nil },
			{ label = "Registration", value = v.reg },
			{ label = "Insurance", value = v.ins },
			{ label = "Checked", value = count(v.n, "time", "times") },
			{ label = "Last seen", value = Book.ago(v.last, nil) },
		}
		history = v.h
		local owner_key: string? = nil
		if v.o ~= nil and v.o ~= "" then
			for candidate, person in Book.people do
				if string.lower(person.n) == string.lower(v.o) then
					if owner_key ~= nil then
						owner_key = nil
						break
					end
					owner_key = candidate
				end
			end
		end
		if owner_key ~= nil then
			local linked = owner_key
			table.insert(actions, UI.action("Open registered owner", function()
				open_record("person", linked)
			end, { id = "owner" }))
		end
	end
	local tabs = {
		{ name = "Record", sheet = { title = title, rows = rows } },
		{ name = "History", filters = { "All" }, rows = log_entries(history, nil, "All"), empty = "Nothing yet." },
	}
	if #actions > 0 then
		table.insert(tabs, { name = "Actions", rows = actions })
	end
	local r = UI.page({
		bar = "top",
		tabs = tabs,
	})
	local base_draw = r.draw
	r.draw = function(self: any, on_top: boolean?)
		local M = UI.look.map
		local keep_right = M.sheet_right
		M.sheet_right = math.min(keep_right, UI.draw.width() - UI.look.u(SHEET_MARGIN))
		base_draw(self, on_top)
		M.sheet_right = keep_right
		if self.tab == 1 then
			draw_left(if kind == "person" then "What's on file from your stops, ID checks and arrests. History has each one."
				else "What's on file from plate checks and your stops. History has each one.", if kind == "person" then "Person" else "Vehicle")
		end
	end
	local previous = sub or page
	r.parent = page
	sub = r
	UI.replace(previous, r)
	log(string.format("record opened: %s %s (%d history lines)", kind, title, #history))
end

-- The plate ahead -----------------------------------------------------------------

run_plate_ahead = function()
	if plate_run ~= nil then
		return
	end
	local me = player_ped()
	local mine = if me ~= nil then car_using(me) else nil
	if mine == nil then
		plate_note = "You need to be in your patrol car to run the plate ahead."
		refresh(true)
		return
	end
	local car = car_ahead(mine)
	if car == nil then
		plate_note = "No car in front of you. Pull up behind one and try again."
		log("plate ahead: no car in front")
		refresh(true)
		return
	end
	local plate = plate_of(car)
	local model, clip = model_of(car)
	plate_run = { plate = plate, car = car, model = model, clip = clip, left = PLATE_RUN_MS }
	plate_note = string.format("Dispatch is checking %s%s.", plate, if model ~= nil then " (" .. model .. ")" else "")
	log(string.format("plate ahead: running %s (%s)", plate, model or "model unknown"))
	refresh(true)
end

local function plate_answer()
	local r = plate_run
	if r == nil then
		return
	end
	plate_run = nil
	local fresh = Book.vehicles[r.plate] == nil
	local v = Book.vehicle(r.plate, r.model, "computer")
	v.n += 1
	Book.count("plates")
	Book.note_vehicle(v, "plate", if v.st then "Plate run from the car: REPORTED STOLEN." else "Plate run from the car: no reports.")
	if v.st then
		Book.add_log("plate", string.format("Plate %s: %s, reported stolen.", r.plate, v.md or "a car"))
	end
	-- a BOLO for this plate?
	local bolo, part = Book.bolo_for_plate(r.plate)
	-- (a line: about 15 words at most; the owner and papers are on the computer)
	plate_note = string.format("%s: %s. %s%s", r.plate, v.md or "make unknown",
		if v.st then "REPORTED STOLEN." else "No reports.",
		if bolo == nil then "" elseif part then string.format(" May match BOLO %d (starts %s)!", bolo.id, tostring(bolo.pp))
		else string.format(" Matches BOLO %d!", bolo.id))
	-- the dispatcher reads it back, as for a traffic stop's plate run
	local lines = if r.clip ~= nil then { "ret_on", r.clip } else { "ret_plain" }
	table.insert(lines, if v.st then "ret_stolen" else "ret_clean")
	vise.events.emit("police.radio", { lines = lines })
	line("Plate " .. plate_note)
	log(string.format("plate ahead: %s %s, %s%s%s", r.plate, if fresh then "new" else "known", if v.st then "STOLEN" else "clean",
		if bolo ~= nil then ", BOLO " .. bolo.id else "", if valid(r.car) then "" else " (the car is gone)"))
	if page ~= nil then
		refresh(true)
		local list = page.tabs[3].list
		if list ~= nil then
			list:select("v:" .. r.plate)
		end
	end
end

-- Opening and closing --------------------------------------------------------------

-- The kit comes from lib/viduty/uikit.luau, with the car's D-pad and bumper
-- reads wrapped in (live 2026-12-11 10:3x).
local function load_kit(): boolean
	if UI ~= nil then
		return true
	end
	if kit_failed ~= nil then
		return false
	end
	local before = gcinfo()
	local kit, why = UIKit.load(log)
	if kit == nil then
		kit_failed = why or "no kit"
		return false
	end
	UI = kit
	local ok_p, p = pcall(make_page)
	if not ok_p then
		kit_failed = tostring(p)
		log("the computer's page didn't build: " .. kit_failed)
		UI = nil
		return false
	end
	page = p
	log(string.format("UI kit %s loaded (memory +%d KiB, now %d KiB)", tostring(kit.version), math.floor(gcinfo() - before), math.floor(gcinfo())))
	return true
end

local function can_open(): (boolean, string)
	if not on_duty then
		return false, "Go on duty to use the police computer."
	end
	local me = player_ped()
	if me == nil then
		return false, "no player"
	end
	local car = car_using(me)
	if car ~= nil and is_police_car(car) then
		my_car = car
		if speed(car) > OPEN_SPEED then
			return false, "Slow down to use the computer."
		end
		return true, "in the car"
	end
	if my_car ~= nil and valid(my_car) then
		local d = distance(me, my_car)
		if d ~= nil and d <= NEAR_M then
			return true, string.format("by the car, %.1f m", d)
		end
	end
	return false, "The police computer is in your patrol car."
end

local list_up = false -- a list menu is open (police.list)

local function open(by: string)
	if is_open then
		return
	end
	local ok, why = can_open()
	if ok and list_up and by ~= "afk" and by ~= "radio" then
		-- a list menu (the talk list) holds the same keys
		ok, why = false, "Close the list first."
	end
	if not ok and by ~= "afk" then
		line(why)
		log(string.format("not opened (%s): %s", by, why))
		return
	end
	if not load_kit() then
		line("The police computer can't start: the UI kit isn't there.")
		return
	end
	shown_tab, shown_version = 0, -1
	if afk_tab ~= nil then
		page:set_tab(afk_tab)
		afk_tab = nil
	end
	refresh(true)
	UI.focus(page)
	is_open = true
	opened_by = by
	opened_at = clock()
	stats.ticks, stats.total_us, stats.most_us, stats.pieces, stats.since, stats.all_us = 0, 0, 0, 0, 0, 0
	vise.events.emit("police.computer_state", { open = true })
	-- a hint box (a call, the shift report) would cover the bottom of the screen
	-- and take the same A: it goes (the call and the shift are on the computer)
	vise.events.emit("police.hint_clear", { by = "the police computer" })
	log(string.format("opened (%s, %s), tab %s", by, why, TABS[page.tab]))
end

local function closed(why: string)
	if not is_open then
		return
	end
	is_open = false
	sub = nil
	after_ms = AFTER_MS
	local secs = clock() - opened_at
	local n = math.max(1, stats.ticks)
	log(string.format("closed (%s) after %.0f s: %d ticks, %.2f ms a tick on average, %.2f ms at most, %d pieces at most; all scripts %.2f ms a tick open, %.2f ms closed",
		why, secs, stats.ticks, stats.total_us / n / 1000, stats.most_us / 1000, stats.pieces, stats.all_us / n / 1000,
		if closed_n > 0 then closed_us / closed_n / 1000 else 0))
	closed_us, closed_n = 0, 0
	vise.events.emit("police.computer_state", { open = false })
end

local function close(why: string)
	if is_open and UI ~= nil then
		UI.close_all()
	end
	closed(why)
end

-- Events -----------------------------------------------------------------------------

local test_key: string? = nil -- afk.computer {key}: a menu key held for one tick, then let go
local test_stage = 0

-- Events from the mod's own parts take no VISE subscription (64 for the whole
-- mod); afk.computer comes from the AFK driver (another script).
local on_local = vise.events.on_local or vise.events.on

on_local("police.duty", function(p: any)
	local now = type(p) == "table" and p.on == true
	if on_duty and not now then
		want_close = "off duty"
	end
	on_duty = now
end)
-- police.list {open, by}: a list menu (the talk list, the radio menu) opened or
-- closed. One over the other would share the keys: the computer closes.
on_local("police.list", function(p: any)
	list_up = type(p) == "table" and p.open == true
	if list_up and is_open then
		want_close = "a list opened"
	end
end)
on_local("police.patrol_car", function(p: any)
	if type(p) == "table" and type(p.car) == "string" then
		my_car = from_hex(p.car)
		patrol_hex = p.car
	end
end)
on_local("police.computer", function(p: any)
	if type(p) ~= "table" then
		return
	end
	if p.close == true then
		want_close = "asked"
	elseif p.open ~= false then
		want_open = if type(p.by) == "string" then p.by else "event"
	end
end)
vise.events.on("afk.computer", function(p: any)
	if type(p) ~= "table" then
		return
	end
	if type(p.tab) == "number" then
		afk_tab = math.clamp(math.floor(p.tab), 1, #TABS)
		if is_open and page ~= nil and sub == nil then
			page:set_tab(afk_tab)
			afk_tab = nil
			refresh(true)
		end
	end
	if p.close == true then
		want_close = "afk"
	elseif p.open == true then
		-- by = "radio": as the radio menu's row opens it (in or by your patrol car)
		want_open = if p.by == "radio" then "radio" else "afk"
	end
	if type(p.key) == "string" then
		-- up, down, left, right, accept, back, alt, extra, tab_left, tab_right
		test_key, test_stage = p.key, 0
	end
	if type(p.keyboard) == "boolean" and UI ~= nil and UI.input ~= nil and UI.input.keyboard ~= nil then
		-- false: only the controller's buttons (the game's actions, the pad) move the menu
		UI.input.keyboard(p.keyboard)
		log("test: keyboard reads " .. (if p.keyboard then "on" else "off (controller only)"))
	end
end)

-- The ticks --------------------------------------------------------------------------

local key_was = false
local function key_pressed(): boolean
	local ok, down = pcall(vise.input.is_down, KEY)
	local now = ok and down == true
	local edge = now and not key_was
	key_was = now
	return edge
end

local last: number? = nil -- the clock at the last drawn tick

local function draw_tick()
	local now, all_us = clock()
	local dt_ms = if last ~= nil then math.clamp((now - last) * 1000, 0, 250) else 16
	last = now
	if test_key ~= nil and UI ~= nil then
		if test_stage == 0 then
			UI.input.set_test({ [test_key] = true })
		elseif test_stage == 1 then
			UI.input.set_test({})
		else
			UI.input.set_test(nil)
			log("test key " .. test_key)
			test_key = nil
		end
		test_stage += 1
	end
	if not is_open then
		-- the kit keeps the menu buttons from the game until they're let go
		after_ms -= dt_ms
		UIKit.tick(dt_ms / 1000)
		return
	end
	refresh_ms -= dt_ms
	if refresh_ms <= 0 then
		refresh_ms = REFRESH_MS
		if sub ~= nil and not UI.is_open(sub) then
			sub = nil
			refresh(true)
		elseif sub == nil then
			refresh(false)
		end
		-- the car got going: eyes on the road
		local me = player_ped()
		local car = if me ~= nil then car_using(me) else nil
		if car ~= nil and speed(car) > CLOSE_SPEED then
			line("Computer closed: eyes on the road.")
			close("driving")
			return
		end
		-- you walked off, or got into a car that isn't a police car
		if opened_by ~= "afk" and me ~= nil and (car == nil or not is_police_car(car)) then
			local d = if my_car ~= nil and valid(my_car) then distance(me, my_car) else nil
			if d == nil or d > NEAR_M + 4 then
				close("walked away")
				return
			end
		end
	end
	if LOCK then
		local nc = vise.native.call
		for _, h in LOCK_LIST do
			pcall(nc, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, false)
		end
	end
	UIKit.tick(dt_ms / 1000)
	if not UI.busy() then
		closed("B")
	end
	local us = (clock() - now) * 1e6
	stats.ticks += 1
	stats.total_us += us
	stats.most_us = math.max(stats.most_us, us)
	stats.all_us += all_us
	local ok_c, n = pcall(UI.draw.count)
	if ok_c and type(n) == "number" then
		stats.pieces = math.max(stats.pieces, n)
	end
	stats.since += dt_ms
	if stats.since >= STATS_EVERY_MS then
		stats.since = 0
		log(string.format("open: %d ticks, %.2f ms a tick on average, %.2f ms at most, %d pieces at most; all scripts %.2f ms a tick",
			stats.ticks, if stats.ticks > 0 then stats.total_us / stats.ticks / 1000 else 0, stats.most_us / 1000, stats.pieces,
			if stats.ticks > 0 then stats.all_us / stats.ticks / 1000 else 0))
	end
end

-- Every VISE tick: the key, and (only while it's open or just closed) the kit.
local function fast_tick()
	if key_pressed() then
		if is_open then
			want_close = "key"
		else
			want_open = "key"
		end
	end
	if want_close ~= nil then
		local why = want_close
		want_close = nil
		want_open = nil
		close(why)
	end
	if want_open ~= nil then
		local by = want_open
		want_open = nil
		open(by)
		last = nil
	end
	if is_open or (after_ms > 0 and UI ~= nil) then
		draw_tick()
	else
		last = nil
	end
end

-- A few times a second: the plate run's answer, and (closed, on duty) your car.
local function slow_tick()
	if plate_run ~= nil then
		plate_run.left -= SLOW_MS
		if plate_run.left <= 0 then
			plate_answer()
		end
	end
	if not is_open and on_duty then
		local _, all_us = clock()
		closed_us += all_us
		closed_n += 1
		car_ms -= SLOW_MS
		if car_ms <= 0 then
			car_ms = CAR_EVERY_MS
			local me = player_ped()
			local car = if me ~= nil then car_using(me) else nil
			if car ~= nil and is_police_car(car) then
				my_car = car
			end
		end
	end
end

local function guarded(fn: () -> (), what: string): () -> ()
	return function()
		local ok, err = pcall(fn)
		if not ok then
			log(what .. " failed: " .. tostring(err))
			if is_open then
				pcall(close, "a fault")
			end
		end
	end
end

-- On Util.every, not vise.timer.every: a run that takes too many of VISE's
-- steps loses that run only (a repeating timer that fails is cancelled).
local function told(what: string): (number, string) -> ()
	return function(n: number, e: string)
		log(string.format("%s failed (%d so far): %s", what, n, e))
		if is_open then
			pcall(close, "a fault")
		end
	end
end
if Util.every(vise.timer, 1, guarded(fast_tick, "tick"), told("tick"))
	and Util.every(vise.timer, SLOW_MS, guarded(slow_tick, "slow tick"), told("slow tick")) then
	log(string.format("ready: %s or the radio menu opens it in your patrol car", KEY))
else
	log("no vise.timer: the computer can't run")
end
end
