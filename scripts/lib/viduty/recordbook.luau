-- viDuty: the record book behind the police computer (require("viduty/recordbook")).
-- One book for the whole script: the records part (records.luau) writes it from
-- the bus events, the computer part (computer.luau) reads it. It is saved in
-- the records part's storage (keys records.*), so the computer is not empty
-- after a restart, and capped (settings.luau) so viduty.json stays small: a
-- script gets 64 KiB of storage for all of its parts.
--
--   people    by "name|born": who you checked, their warrant, licence, charges,
--             counts and their last few entries (stops, tickets, arrests ...)
--   vehicles  by plate: model, owner, stolen, registration, insurance, flags:
--             made up once per plate and kept; a traffic stop's facts win
--   log       what happened, newest first (stops, tickets, arrests, calls ...)
--   bolos     be-on-the-lookouts from pursuits, runners and calls
--   shift     this shift's counts; career: every shift's together
--
-- Times are play-clock seconds: how long the game has run with viDuty, kept
-- across restarts (VISE's Luau has no os library; records.luau hands the book
-- VISE's uptime). The computer shows them as "12 min ago" or "shift 3", so the
-- game's own clock never disagrees with them.
local Book = {}

local Settings = require("viduty/settings")

local function setting(name: string, default: number): number
	local v = (Settings :: any)[name]
	return if type(v) == "number" and v >= 1 then math.floor(v) else default
end

local PEOPLE_MAX = setting("records_people_max", 40)
local VEHICLES_MAX = setting("records_vehicles_max", 40)
local LOG_MAX = setting("records_log_max", 60)
local BOLO_MAX = setting("records_bolo_max", 12)
local HISTORY_MAX = 6 -- entries kept on one person or vehicle
local TEXT_MAX = 120 -- characters of one entry
-- The most the records may take of the script's save (VISE gives a script
-- 64 KiB, shared by every part): past it, the people and vehicles not seen
-- for longest go first.
local BUDGET_BYTES = setting("records_storage_kib", 28) * 1024

-- What a plate check makes up for a car nobody told us about (made once per plate).
local INSURANCE = { { "Valid", 84 }, { "Expired", 11 }, { "None on file", 5 } }
local REGISTRATION = { { "Valid", 88 }, { "Expired", 12 } }
local STOLEN_ONE_IN = 18 -- a plate run from the computer on a car nobody stopped
local OWNER_FIRST = { "Marcus", "Tanya", "Derek", "Monica", "Luis", "Crystal", "Victor", "Angela", "Brandon",
	"Jasmine", "Harold", "Gloria", "Diego", "Nicole", "Shawn", "Rosa", "Kevin", "Lisa", "Earl", "Sofia" }
local OWNER_LAST = { "Reyes", "Walker", "Delgado", "Brooks", "Nguyen", "Carter", "Simmons", "Ortiz", "Hayes",
	"Bennett", "Morales", "Fisher", "Coleman", "Price", "Vasquez", "Turner", "Jackson", "Ramirez" }
local COMPANIES = { "Leonida Car Rentals", "Vice Beach Fleet Leasing", "Port Gellhorn Motors (dealer plate)" }

export type Entry = { t: number, k: string, x: string, s: number? }
export type Person = {
	n: string, b: string?, m: boolean?, w: string?, lic: string?, ch: string?, d: number?,
	stops: number, tickets: number, arrests: number, first: number, last: number, h: { Entry },
}
export type Vehicle = {
	p: string, md: string?, o: string?, st: boolean?, ins: string, reg: string, fl: string?,
	n: number, first: number, last: number, h: { Entry }, src: string?,
}
export type Bolo = {
	id: number, t: number, k: string, x: string, d: string, plate: string?, who: string?,
	from: string, on: boolean, s: number?,
}
export type Counts = {
	n: number, start: number, stops: number, ids: number, tickets: number, arrests: number, booked: number,
	calls: number, closed: number, pursuits: number, plates: number, bolos: number, warnings: number,
	ended: number?, minutes: number?, shifts: number?, parking: { [string]: boolean }?,
}

local COUNTS = { "stops", "ids", "tickets", "arrests", "booked", "calls", "closed", "pursuits", "plates", "bolos", "warnings" }

Book.people = {} :: { [string]: Person }
Book.vehicles = {} :: { [string]: Vehicle }
Book.log = {} :: { Entry }
Book.bolos = {} :: { Bolo }
Book.shift = nil :: Counts?
Book.career = nil :: Counts?
-- The call under way (not saved: a call doesn't outlive a restart) and the last one.
Book.call = nil :: { [string]: any }?
Book.last_call = nil :: { [string]: any }?
Book.version = 0 -- bumped on every change: the computer redraws its lists then
Book.dirty = false -- changed since the last save
Book.loaded = false
Book.next_bolo = 1
type CourtCase = {
    id: number, subject: string, name: string, charge: string, kind: string,
    due: number, result: string?, warrant: string?,
}
Book.cases = {} :: { CourtCase }
Book.next_case = 1
local CASE_LIMIT = 40
local HEARING_SECONDS = 300

-- The play clock: the saved clock plus the seconds since the book loaded.
Book.uptime = function(): number
	return 0
end
Book.clock_base = 1 -- the saved clock at load (1, not 0: a time of 0 means unknown)
Book.clock_up = 0 -- Book.uptime() at load

function Book.now(): number
	return math.floor(Book.clock_base + math.max(0, Book.uptime() - Book.clock_up))
end

local function changed()
	Book.version += 1
	Book.dirty = true
end
Book.changed = changed

local function clip(text: string): string
	if #text > TEXT_MAX then
		return string.sub(text, 1, TEXT_MAX - 3) .. "..."
	end
	return text
end

local function zero(n: number): Counts
	local c: any = { n = n, start = Book.now() }
	for _, k in COUNTS do
		c[k] = 0
	end
	return c
end

local function weighted(list: { { any } }): string
	local total = 0
	for _, e in list do
		total += e[2]
	end
	local r = math.random(total)
	for _, e in list do
		r -= e[2]
		if r <= 0 then
			return e[1]
		end
	end
	return list[1][1]
end

-- The shift number (1 for the first shift ever).
function Book.shift_no(): number
	local s = Book.shift
	if s ~= nil then
		return s.n
	end
	local c = Book.career
	return (if c ~= nil then c.shifts or 0 else 0) + 1
end

-- Counts one thing on this shift ("stops", "tickets" ...).
function Book.count(what: string, by: number?)
	local s: any = Book.shift
	if s ~= nil and type(s[what]) == "number" then
		s[what] += by or 1
		changed()
	end
end

-- A new shift (on duty) or the one a reload left running.
function Book.start_shift(): Counts
	local s = Book.shift
	if s ~= nil and s.ended == nil then
		return s
	end
	local c = Book.career
	if c == nil then
		c = zero(0)
		c.shifts = 0
		c.minutes = 0
		Book.career = c
	end
	s = zero((c.shifts or 0) + 1)
	Book.shift = s
	changed()
	return s
end

-- Ends the shift: its counts go on the career.
function Book.end_shift(): Counts?
	local s: any = Book.shift
	if s == nil or s.ended ~= nil then
		return nil
	end
	s.ended = Book.now()
	s.parking = nil
	local c: any = Book.career
	if c == nil then
		c = zero(0)
		c.shifts, c.minutes = 0, 0
		Book.career = c
	end
	for _, k in COUNTS do
		c[k] = (c[k] or 0) + (s[k] or 0)
	end
	c.shifts = (c.shifts or 0) + 1
	if s.start > 0 and s.ended >= s.start then
		c.minutes = (c.minutes or 0) + math.floor((s.ended - s.start) / 60 + 0.5)
	end
	changed()
	return s
end

-- Adds a line to the log (newest first). kind: stop, ticket, arrest, booked,
-- call, pursuit, bolo, id, plate, shift, warning.
function Book.add_log(kind: string, text: string)
	table.insert(Book.log, 1, { t = Book.now(), k = kind, x = clip(text), s = Book.shift_no() })
	while #Book.log > LOG_MAX do
		table.remove(Book.log)
	end
	changed()
end

local function add_history(list: { Entry }, kind: string, text: string)
	table.insert(list, 1, { t = Book.now(), k = kind, x = clip(text), s = Book.shift_no() })
	while #list > HISTORY_MAX do
		table.remove(list)
	end
end

function Book.person_key(name: string, born: string?): string
	return string.lower(name) .. "|" .. (born or "")
end

-- The person with that name and date of birth, made when first seen.
function Book.person(name: string, born: string?): Person
	local key = Book.person_key(name, born)
	local p = Book.people[key]
	if p == nil then
		local t = Book.now()
		p = { n = name, b = born, stops = 0, tickets = 0, arrests = 0, first = t, last = t, h = {} }
		Book.people[key] = p
		changed()
	end
	return p
end

function Book.active_warrant(p: Person): string?
    local key = Book.person_key(p.n, p.b)
    for _, c in Book.cases do
        if c.subject == key and c.warrant == "Active" then
            return c.charge
        end
    end
    return p.w
end

function Book.file_case(p: Person, charge: string, kind: string): boolean
    if not Book.loaded or charge == "" then
        return false
    end
    local key = Book.person_key(p.n, p.b)
    charge = clip(charge)
    for _, c in Book.cases do
        if c.subject == key and c.charge == charge and c.kind == kind and c.result == nil then
            return false
        end
    end
    if #Book.cases >= CASE_LIMIT then
        local oldest: number? = nil
        for i, c in Book.cases do
            if c.result ~= nil then
                oldest = i
                break
            end
        end
        if oldest == nil then return false end
        table.remove(Book.cases, oldest)
    end
    local c: CourtCase = {
        id = Book.next_case, subject = key, name = clip(p.n), charge = clip(charge),
        kind = kind, due = Book.now() + HEARING_SECONDS,
        warrant = if kind == "Warrant request" then "Active" else nil,
    }
    Book.next_case += 1
    table.insert(Book.cases, c)
    Book.add_log("court", string.format("Case %d filed for %s: %s.", c.id, c.name, c.charge))
    return true
end

function Book.serve_warrants(p: Person): boolean
    local key = Book.person_key(p.n, p.b)
    local served = false
    for _, c in Book.cases do
        if c.subject == key and c.warrant == "Active" then
            c.warrant = "Served"
            c.due = Book.now() + HEARING_SECONDS
            Book.add_log("court", string.format("Warrant served on %s in case %d.", c.name, c.id))
            served = true
        end
    end
    return served
end

function Book.update_court(now: number)
    for _, c in Book.cases do
        if c.result == nil and c.warrant ~= "Active" and now >= c.due then
            c.result = if c.kind == "Citation" then "Fine upheld" else "Hearing complete"
            Book.add_log("court", string.format("Case %d: %s (%s).", c.id, c.result, c.name))
        end
    end
end

function Book.note_person(p: Person, kind: string, text: string)
	add_history(p.h, kind, text)
	p.last = Book.now()
	changed()
end

-- The vehicle with that plate: made up once (registration, insurance, an
-- owner, sometimes stolen) unless a traffic stop already said.
function Book.vehicle(plate: string, model: string?, src: string?): Vehicle
	local v = Book.vehicles[plate]
	if v == nil then
		local t = Book.now()
		local owner = if math.random(14) == 1 then COMPANIES[math.random(#COMPANIES)]
			else OWNER_FIRST[math.random(#OWNER_FIRST)] .. " " .. OWNER_LAST[math.random(#OWNER_LAST)]
		v = {
			p = plate, md = model, o = owner, st = math.random(STOLEN_ONE_IN) == 1,
			ins = weighted(INSURANCE), reg = weighted(REGISTRATION), n = 0, first = t, last = t, h = {}, src = src,
		}
		Book.vehicles[plate] = v
		changed()
	elseif model ~= nil and v.md == nil then
		v.md = model
		changed()
	end
	return v
end

function Book.note_vehicle(v: Vehicle, kind: string, text: string)
	add_history(v.h, kind, text)
	v.last = Book.now()
	changed()
end

-- A new BOLO (be on the lookout). kind: "vehicle" or "person"; title: a short
-- line ("Blue Buffalo, 4ABC 123"); detail: the rest; from: pursuit, ran, call.
-- The same plate or person again refreshes the one already out.
function Book.add_bolo(kind: string, title: string, detail: string, from: string, plate: string?, who: string?): Bolo
	for _, b in Book.bolos do
		if b.on and ((plate ~= nil and b.plate == plate) or (who ~= nil and b.who == who)) then
			b.t, b.x, b.d, b.from = Book.now(), clip(title), clip(detail), from
			changed()
			return b
		end
	end
	local b: Bolo = { id = Book.next_bolo, t = Book.now(), k = kind, x = clip(title), d = clip(detail), plate = plate,
		who = who, from = from, on = true, s = Book.shift_no() }
	Book.next_bolo += 1
	table.insert(Book.bolos, 1, b)
	-- the oldest cleared ones go first, then the oldest
	while #Book.bolos > BOLO_MAX do
		local drop = #Book.bolos
		for i = #Book.bolos, 1, -1 do
			if not Book.bolos[i].on then
				drop = i
				break
			end
		end
		table.remove(Book.bolos, drop)
	end
	changed()
	return b
end

-- Clears the BOLOs out for a plate or a person (caught). Returns how many.
function Book.clear_bolo(plate: string?, who: string?): number
	local n = 0
	for _, b in Book.bolos do
		if b.on and ((plate ~= nil and b.plate == plate) or (who ~= nil and b.who == who)) then
			b.on = false
			n += 1
		end
	end
	if n > 0 then
		changed()
	end
	return n
end

function Book.active_bolos(): number
	local n = 0
	for _, b in Book.bolos do
		if b.on then
			n += 1
		end
	end
	return n
end

-- People or vehicles as a list, the most recently seen first.
function Book.sorted(map: { [string]: any }): { any }
	local list = {}
	for _, v in map do
		table.insert(list, v)
	end
	table.sort(list, function(a, b)
		if a.last ~= b.last then
			return a.last > b.last
		end
		return (a.n or a.p or "") < (b.n or b.p or "")
	end)
	return list
end

-- Keeps the book to its caps: the people and vehicles seen longest ago go.
local function cap(map: { [string]: any }, max: number)
	local list = Book.sorted(map)
	for i = max + 1, #list do
		local v = list[i]
		for k, w in map do
			if w == v then
				map[k] = nil
				break
			end
		end
	end
end

-- About how many bytes a record takes in the save file (JSON), cheaply: its
-- texts and a fixed share for the rest (a VISE call may only do so much work,
-- so nothing here walks every value).
local function entries_size(list: { any }?): number
	local n = 2
	for _, e in list or {} do
		n += 44 + (if type(e) == "table" and type(e.x) == "string" then #e.x else 0)
	end
	return n
end
local function record_size(key: string, v: any): number
	local n = #key + 200
	for _, f in { "n", "b", "w", "lic", "ch", "md", "o", "p", "ins", "reg", "src", "d", "x" } do
		local t = v[f]
		if type(t) == "string" then
			n += #t
		end
	end
	return n + entries_size(v.h)
end
Book.record_size = record_size

-- Drops the people and vehicles not seen for longest until the book fits
-- BUDGET_BYTES. Returns the bytes it takes and how many records went.
local function fit(): (number, number)
	local total = entries_size(Book.log) + 900
	for _, c in Book.cases do
		total += #c.name + #c.subject + #c.charge + 150
	end
	for _, bo in Book.bolos do
		total += record_size("", bo)
	end
	local sized: { { key: string, map: { [string]: any }, last: number, bytes: number } } = {}
	for _, map in { Book.people, Book.vehicles } do
		for k, v in map do
			local b = record_size(k, v)
			total += b
			table.insert(sized, { key = k, map = map, last = tonumber(v.last) or 0, bytes = b })
		end
	end
	if total <= BUDGET_BYTES then
		return total, 0
	end
	table.sort(sized, function(a, b)
		return a.last < b.last
	end)
	local dropped = 0
	for _, e in sized do
		if total <= BUDGET_BYTES then
			break
		end
		e.map[e.key] = nil
		total -= e.bytes
		dropped += 1
	end
	while total > BUDGET_BYTES and #Book.log > 10 do
		local e = table.remove(Book.log)
		total -= 44 + (if type(e) == "table" and type(e.x) == "string" then #e.x else 0)
	end
	return total, dropped
end

-- The BOLO out that a plate fits: its whole plate, or the first letters a
-- caller saw (pp, a hit and run). The second value is true for such a part match.
function Book.bolo_for_plate(plate: string?): (any, boolean)
	if plate == nil then
		return nil, false
	end
	for _, b in Book.bolos do
		if b.on and b.plate == plate then
			return b, false
		end
	end
	for _, b in Book.bolos do
		local pp = (b :: any).pp
		if b.on and type(pp) == "string" and pp ~= "" and string.sub(plate, 1, #pp) == pp then
			return b, true
		end
	end
	return nil, false
end

-- How long ago t was, in words, or the shift it was on.
function Book.ago(t: number, shift: number?): string
	local now = Book.now()
	if t <= 0 or now <= 0 then
		return if shift ~= nil then "shift " .. shift else ""
	end
	local s = now - t
	if shift ~= nil and Book.shift ~= nil and shift ~= Book.shift.n and s > 3600 then
		return "shift " .. shift
	end
	if s < 60 then
		return "just now"
	elseif s < 3600 then
		return string.format("%d min ago", s // 60)
	elseif s < 86400 then
		return string.format("%d h ago", s // 3600)
	end
	return string.format("%d days ago", s // 86400)
end

-- Saving -----------------------------------------------------------------------

local LEGACY_KEYS = { "people", "vehicles", "log", "bolos", "shift", "career", "last_call", "next_bolo", "clock", "cases" }

-- The save: ONE storage key, "book". VISE writes the script's whole store to disk
-- on every set (live 07:2x: nine keys took 12 ms a save), and a stored value may
-- hold at most 512 table nodes (40 people with history passed that): so each
-- person, vehicle, log line and BOLO is one string, about 170 nodes in all.
-- Older saves (one key each) are read once; their keys go, one a save.
local BOOK_KEY = "book"
local BOOK_FORMAT = 2

-- A small text form of a value: s<len>:<text>, n<number>;, T, F, {<key><value>...}.
local function enc(v: any, out: { string })
	local t = type(v)
	if t == "string" then
		table.insert(out, "s" .. #v .. ":" .. v)
	elseif t == "number" then
		table.insert(out, "n" .. tostring(v) .. ";")
	elseif t == "boolean" then
		table.insert(out, if v then "T" else "F")
	elseif t == "table" then
		table.insert(out, "{")
		for k, x in v do
			local tk = type(k)
			if (tk == "string" or tk == "number") and (type(x) ~= "function") then
				enc(k, out)
				enc(x, out)
			end
		end
		table.insert(out, "}")
	end
end
local function pack(v: any): string
	local out = {}
	enc(v, out)
	return table.concat(out)
end
-- Reads one value at i; returns it and the next position (nil, nil on bad text).
local function dec(text: string, i: number): (any, number?)
	local c = string.sub(text, i, i)
	if c == "s" then
		local len = string.match(text, "^(%d+):", i + 1)
		if len == nil then
			return nil, nil
		end
		local from = i + 1 + #len + 1
		return string.sub(text, from, from + tonumber(len) - 1), from + tonumber(len)
	elseif c == "n" then
		local num = string.match(text, "^([^;]*);", i + 1)
		if num == nil then
			return nil, nil
		end
		return tonumber(num), i + 1 + #num + 1 -- one unreadable number loses only that field
	elseif c == "T" then
		return true, i + 1
	elseif c == "F" then
		return false, i + 1
	elseif c == "{" then
		local tbl = {}
		local j: number? = i + 1
		while j ~= nil and string.sub(text, j, j) ~= "}" do
			if j > #text then
				return nil, nil
			end
			local k, after_k = dec(text, j)
			if k == nil or after_k == nil then
				return nil, nil
			end
			local x, after_x = dec(text, after_k)
			if after_x == nil then
				return nil, nil
			end
			tbl[k] = x
			j = after_x
		end
		if j == nil then
			return nil, nil
		end
		return tbl, j + 1
	end
	return nil, nil
end
local function unpack_value(text: any): any
	if type(text) ~= "string" then
		return nil
	end
	local ok, v, after = pcall(dec, text, 1)
	return if ok and after == #text + 1 then v else nil
end
Book.pack, Book.unpack = pack, unpack_value -- (tests)

-- Reading the book: Book.load_begin lists the saved entries (cheap), then
-- Book.load_step decodes a few at a time and fills the book once all are
-- read. records.luau steps it from its timer: VISE gives one callback 20000
-- steps, the whole mod's startup shares one, and decoding a 19 KiB book took
-- about 16000 of them (startup failed outright, 2026-12-11). Book.load reads
-- it all at once (the tests).
local reading: any = nil
local load_error: string? = nil
local check_before_create = false
local skipped: { [string]: number } = {}

-- A book that can't be read as a whole (a read error, an unknown format, a
-- broken section) is never saved over: the computer works from what was read,
-- but nothing is written this session. Book.clear lifts it.
local function protect(reason: string)
	load_error = load_error or reason
end

-- One unreadable entry is let go, as before the protection: the rest still saves.
local function skip(what: string)
	skipped[what] = (skipped[what] or 0) + 1
end

-- Why the book is not being saved this session, or nil.
function Book.read_only(): string?
	return load_error
end

function Book.load_begin(storage: any, log: (string) -> ())
	Book.loaded = false
	load_error = nil
	table.clear(skipped)
	local okb, book = pcall(storage.get, BOOK_KEY)
	check_before_create = okb and book == nil
	local old_keys: { string } = {}
	local todo: { { any } } = {}
	local got: { [string]: any } = {}
	if not okb then
		protect("could not read the record book")
	elseif book == nil then
		for _, key in LEGACY_KEYS do
			local ok, v = pcall(storage.get, key)
			if not ok then
				protect("could not read legacy records: " .. key)
			elseif v ~= nil then
				got[key] = v
				table.insert(old_keys, key)
			end
		end
	elseif type(book) ~= "table" or book.v ~= BOOK_FORMAT then
		protect("unsupported record book format")
	else
		got = table.clone(book)
		for _, kind in { "people", "vehicles", "log", "bolos" } do
			local v = book[kind]
			got[kind] = {}
			if type(v) == "table" then
				for key, text in v do
					table.insert(todo, { kind, key, text })
				end
			else
				protect("invalid record collection: " .. kind)
			end
		end
	end
	for _, key in { "clock", "next_bolo" } do
		local value = got[key]
		if (not check_before_create or value ~= nil) and (type(value) ~= "number" or value < 1) then
			skip("counter " .. key) -- finish_load falls back to a safe value
		end
	end
	Book.old_keys = old_keys -- removed one a save
	reading = { log = log, todo = todo, i = 1, got = got, packed = okb and book ~= nil, total = {}, bad = {} }
end

local finish_load: (any) -> ()

-- Decodes up to `most` saved entries; true once the book is read (and filled).
function Book.load_step(most: number): boolean
	local r = reading
	if r == nil then
		return true
	end
	local n = 0
	while r.i <= #r.todo and n < most do
		local item = r.todo[r.i]
		r.i += 1
		n += 1
		local e = unpack_value(item[3])
		r.total[item[1]] = (r.total[item[1]] or 0) + 1
		if type(e) ~= "table" then
			r.bad[item[1]] = (r.bad[item[1]] or 0) + 1
			skip(item[1] .. " entry")
		elseif item[1] == "people" or item[1] == "vehicles" then
			r.got[item[1]][item[2]] = e
		else
			table.insert(r.got[item[1]], e)
		end
	end
	if r.i <= #r.todo then
		return false
	end
	reading = nil
	finish_load(r)
	return true
end

function Book.load(storage: any, log: (string) -> ())
	Book.load_begin(storage, log)
	while not Book.load_step(1000) do
	end
end

finish_load = function(r: any)
	local log = r.log
	for kind, n in r.bad do
		if n == r.total[kind] then
			protect("no readable entries in " .. kind) -- all of them: a format problem, not one damaged entry
		end
	end
	local function get(key: string, packed: boolean?): any
		local v = r.got[key]
		if v == nil then
			return nil
		end
		if r.packed and packed then
			v = unpack_value(v)
		end
		if type(v) ~= "table" then
			if packed then
				skip(key) -- one value (shift, career, last call, cases)
			else
				protect("invalid records: " .. key) -- a whole section
			end
			return nil
		end
		return v
	end
	local people, vehicles, lines, bolos = get("people"), get("vehicles"), get("log"), get("bolos")
	local cases = get("cases", true)
	if type(cases) == "table" then
		for _, c in cases do
			if #Book.cases >= CASE_LIMIT then
				skip("court case over the limit")
				break
			end
			if type(c) == "table" and type(c.id) == "number" and type(c.due) == "number"
				and type(c.subject) == "string" and type(c.charge) == "string"
				and type(c.name) == "string" and type(c.kind) == "string" then
				table.insert(Book.cases, c)
				Book.next_case = math.max(Book.next_case, c.id + 1)
			else
				skip("court case")
			end
		end
	end
	if type(people) == "table" then
		for k, p in people do
			if type(k) == "string" and type(p) == "table" and type(p.n) == "string" then
				p.h = if type(p.h) == "table" then p.h else {}
				p.stops, p.tickets, p.arrests = tonumber(p.stops) or 0, tonumber(p.tickets) or 0, tonumber(p.arrests) or 0
				p.first, p.last = tonumber(p.first) or 0, tonumber(p.last) or 0
				Book.people[k] = p
			else
				skip("person")
			end
		end
	end
	if type(vehicles) == "table" then
		for k, v in vehicles do
			if type(k) == "string" and type(v) == "table" and type(v.p) == "string" then
				v.h = if type(v.h) == "table" then v.h else {}
				v.n, v.first, v.last = tonumber(v.n) or 0, tonumber(v.first) or 0, tonumber(v.last) or 0
				v.ins, v.reg = tostring(v.ins or "Valid"), tostring(v.reg or "Valid")
				Book.vehicles[k] = v
			else
				skip("vehicle")
			end
		end
	end
	if type(lines) == "table" then
		for _, e in lines do
			if type(e) == "table" and type(e.x) == "string" then
				table.insert(Book.log, e)
			else
				skip("log line")
			end
		end
	end
	if type(bolos) == "table" then
		for _, b in bolos do
			if type(b) == "table" and type(b.x) == "string" then
				b.on = b.on == true
				table.insert(Book.bolos, b)
			else
				skip("BOLO")
			end
		end
	end
	local shift, career = get("shift", true), get("career", true)
	Book.shift = if type(shift) == "table" and type(shift.n) == "number" then shift else nil
	Book.career = if type(career) == "table" and type(career.shifts) == "number" then career else nil
	if shift ~= Book.shift or career ~= Book.career then
		skip("shift or career")
	end
	Book.last_call = get("last_call", true)
	local nb = r.got.next_bolo
	Book.next_bolo = if type(nb) == "number" then nb else #Book.bolos + 1
	local clock = r.got.clock
	Book.clock_base = if type(clock) == "number" and clock >= 1 then clock else 1
	Book.clock_up = Book.uptime()
	Book.loaded = true
	Book.dirty = false
	Book.version += 1
	if next(skipped) ~= nil then
		local parts = {}
		for what, n in skipped do
			table.insert(parts, string.format("%d %s", n, what))
		end
		table.sort(parts)
		log("unreadable entries let go: " .. table.concat(parts, ", "))
	end
	if load_error ~= nil then
		log("the record book is not saved this session: " .. load_error)
	end
	local n_people, n_vehicles = 0, 0
	for _ in Book.people do
		n_people += 1
	end
	for _ in Book.vehicles do
		n_vehicles += 1
	end
	log(string.format("records loaded: %d people, %d vehicles, %d log lines, %d BOLOs (%d out), shift %s",
		n_people, n_vehicles, #Book.log, #Book.bolos, Book.active_bolos(),
		if Book.shift ~= nil then tostring(Book.shift.n) .. (if Book.shift.ended ~= nil then " (ended)" else " (on)") else "none"))
end

-- Returns false if the book is protected or storage refused the write.
function Book.save(storage: any): boolean
	if not Book.loaded then
		return true -- still reading the saved book: writing now would lose it
	end
	-- A missing store and a missing key can both read as nil. Check again
	-- before the first write, including migrations from separate keys.
	if check_before_create and load_error == nil then
		local ok, current = pcall(storage.get, BOOK_KEY)
		if not ok or current ~= nil then
			protect("could not confirm the record book is still absent")
		end
	end
	if load_error ~= nil then
		Book.save_error = load_error
		return false
	end
	cap(Book.people, PEOPLE_MAX)
	cap(Book.vehicles, VEHICLES_MAX)
	local bytes, dropped = fit()
	Book.bytes, Book.trimmed = bytes, dropped
	local values: { [string]: any } = {
		people = Book.people, vehicles = Book.vehicles, log = Book.log, bolos = Book.bolos,
		shift = Book.shift, career = Book.career, last_call = Book.last_call, next_bolo = Book.next_bolo,
		clock = Book.now(),
	}
	local function strings(t: any, keyed: boolean): { [any]: string }
		local r = {}
		for k, x in t do
			if keyed then
				r[k] = pack(x)
			else
				table.insert(r, pack(x))
			end
		end
		return r
	end
	local book = {
		v = BOOK_FORMAT,
		people = strings(values.people, true), vehicles = strings(values.vehicles, true),
		log = strings(values.log, false), bolos = strings(values.bolos, false),
		shift = if values.shift ~= nil then pack(values.shift) else nil,
		career = if values.career ~= nil then pack(values.career) else nil,
		last_call = if values.last_call ~= nil then pack(values.last_call) else nil,
		next_bolo = values.next_bolo, clock = values.clock,
		cases = pack(Book.cases),
	}
	local ok, done = pcall(storage.set, BOOK_KEY, book)
	local all = ok and done ~= false
	if all then
		check_before_create = false
	end
	if not ok then
		Book.save_error = tostring(done)
	end
	-- an older save's keys: one a save (each write costs a whole-file write)
	local old: any = (Book :: any).old_keys
	if all and type(old) == "table" and #old > 0 then
		pcall(storage.remove, table.remove(old))
	end
	Book.dirty = not all
	return all
end

-- Wipes everything (the computer's Shift tab can do it; tests too).
function Book.clear()
	load_error, check_before_create, Book.save_error = nil, false, nil -- a new book: saving is allowed again
	table.clear(Book.people)
	table.clear(Book.vehicles)
	table.clear(Book.log)
	table.clear(Book.bolos)
	table.clear(Book.cases)
	Book.next_case = 1
	Book.shift, Book.career, Book.call, Book.last_call = nil, nil, nil, nil
	Book.next_bolo = 1
	changed()
end

return Book
