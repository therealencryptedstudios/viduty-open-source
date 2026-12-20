-- viDuty: records. Everything you do on duty goes in the record book
-- (lib/viduty/recordbook.luau) that the police computer shows: the people
-- whose ID you checked (warrants, licence, charges, their stops, tickets and
-- arrests), the plates you ran, the log of stops, tickets, arrests, calls and
-- pursuits, the BOLOs (a car or a person who got away), and the shift's
-- counts. Saved in this part's storage (records.*), so it all survives a
-- restart. No tick of its own: VISE gives a script 8 tick handlers and the
-- parts use them all, so this runs on a repeating timer (once per VISE tick,
-- its own budget, natives allowed).
--
-- Works with the other parts through the bus only (handles as hex):
--   in:  police.duty {on}                  a shift starts or ends
--        police.order {person}             a stop (police_duty)
--        police.pulled_over {person, car?, plate?, model?, radar?} a traffic stop
--        police.id {person, text?, name?}  an ID checked (text: police_duty's answer)
--        police.licence_run {person, status}   traffic: the licence check's answer
--        police.plate_run {person?, car?, plate, model?, owner?, stolen?}  traffic: a plate run
--        police.ticket {person, offence}   police.arrested {person}
--        police.booked {person, name?, charges?, days?, station?, by?}  station, or by = the transport unit
--        police.let_go / police.released {person}   police.resist {person, how}
--        police.escaped {person, car?}     a runner got away: a BOLO
--        police.pursuit {person, car, on, how?, plate?}  a chase; how = "lost" makes a BOLO
--        police.high_risk {person, car, on}  traffic: a high-risk stop (logged when it starts)
--        police.call {title}, police.notify {kind = "call", body}, police.profile {person, warrant?}
--                                          Dispatch's call (until police.call_info exists)
--        police.call_info {id, title, text?, where?, state?, people?}  police.call_end {id, result?, how?, summary?}
--        dispatch.luau's calls (one police.call_end per police.call_start; id a number):
--        police.call_start {id, kind, title, text, code (2|3), x, y, z}   police.call_arrive {id}
--        police.call_person {id, person, role, desc?, name?, on, seen?}   police.call_clue {id, text}
--        police.call_outcome {id, person?, outcome, text}   police.call_code4 {id, title, summary, rating}
--        (call_end's how: "code4" | "missed" | "dropped")
--        police.bolo {kind?, text, detail?, plate?, car?, way?, person?, from?, x?, y?}  another part's BOLO
--                    (x, y: where it was last seen, when there's no car or person to look at)
--                                          (a call's car: {id, from = "call", text, car, plate, way, partial};
--                                          partial = true: plate is its first letters only, "plate starts ABC")
--        (call_outcome "escaped": a BOLO for that person, from their call_person desc)
--        police.charges {person, name?, charges, days?}  police_duty's answer to police.charges_ask
--        police.plate_ask {plate, car?}    asks whether a plate is known (answered at once, only for a plate run before)
--        police.pursuit_lost {person, car, x, y, z, radius, on}  traffic: a lost chase's search area
--        police.witnessed {id, kind, title, suspect, x, y, z, charge}  world.luau: a crime you stepped in on (a call)
--        afk.records {what, e?, p?}        AFK test runs: "clear" empties the book; "event" hands
--                                          records alone event e with payload p (no other part
--                                          hears it, so made-up people touch no natives elsewhere)
--   out: police.id_ask {person}            the name on someone's ID (police_duty answers)
--        police.charges_ask {person}       the charges on someone (police_duty answers)
--        police.plate_known {plate, known, stolen?, owner?, model?}  the answer to police.plate_ask
--        police.line {text}                a BOLO match, said at the bottom of the screen
--        police.records {version}          the book changed (the computer redraws)

return function(vise: any)
local Book = require("viduty/recordbook")
local Settings = require("viduty/settings")
local Util = require("viduty/util")

local ON = (Settings :: any).records_on ~= false
-- Batch routine changes because each write saves the whole file (about 2-4 ms live).
local SAVE_EVERY_MS = math.clamp(tonumber((Settings :: any).records_save_s) or 60, 15, 300) * 1000
local TIMER_MS = 100 -- the timer: events are handled this often
local PER_RUN = 8 -- events handled at most per run (the rest next time): a burst is spread over frames
local QUEUE_MAX = 200
local STATS_EVERY_MS = 60000

local to_hex, from_hex = Util.to_hex, Util.from_hex

local function log(message: string)
	vise.log("police_records: " .. message)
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
	log("records are off (settings.luau records_on)")
	return
end

-- The book's play clock runs on VISE's uptime (seconds, with fractions).
Book.uptime = function(): number
	local ok, s = pcall(vise.stats)
	return if ok and type(s) == "table" and type(s.uptime_ms) == "number" then s.uptime_ms / 1000 else 0
end
Book.load_begin(vise.storage, log) -- read over the first runs (see run and recordbook.luau)

type Person = Book.Person
-- Session state, by handle (raw): who they are in the book, their stop.
type Stop = { t: number, kind: string, plate: string?, model: string?, out: string?, counted: boolean }
local who_of: { [string]: string } = {} -- handle -> person key
local stops: { [string]: Stop } = {}
local ids_counted: { [string]: boolean } = {}
local sex_of: { [string]: boolean | string } = {} -- true man, false woman, "?" unknown
local plates_counted: { [string]: boolean } = {}
local car_plate: { [string]: string } = {} -- car handle -> plate (traffic told us)
local id_answer: { [string]: { text: string?, name: string? } } = {}
local charges_answer: { [string]: { charges: string?, days: number?, name: string? } } = {}
local on_duty = false

-- A handle from an event: hex (32 digits) or, inside the mod, the raw 16 bytes.
local function handle_of(v: any): string?
	if type(v) ~= "string" then
		return nil
	end
	if #v == 32 and string.match(v, "^%x+$") then
		return from_hex(v)
	end
	if #v == 16 then
		return v
	end
	return nil
end

local function valid(h: string?): boolean
	if h == nil then
		return false
	end
	local ok, yes = pcall(vise.native.handle_valid, h)
	return ok and yes == true
end

-- "a man", "a woman", or "someone": read once per person.
local function sort_of(h: string): string
	local s = sex_of[h]
	if s == nil then
		local ok, male = false, nil
		if valid(h) then
			ok, male = call("PED::IS_PED_MALE", "h->b", h)
		end
		s = if ok and type(male) == "boolean" then male else "?"
		sex_of[h] = s
	end
	return if s == true then "a man" elseif s == false then "a woman" else "someone"
end

local function person_of(h: string): Person?
	local key = who_of[h]
	return if key ~= nil then Book.people[key] else nil
end

-- The name for a log line: their name, or "a man (no ID)".
local function name_of(h: string): string
	local p = person_of(h)
	if p ~= nil then
		return p.n
	end
	return sort_of(h) .. " (no ID)"
end

-- Reads police_duty's ID text: "Marcus Reyes, born 3/14/1988. WANTED: burglary." / "No warrants."
local function parse_id(text: string, name: string?): (string?, string?, string?)
	local n = name
	if n == nil or n == "" then
		n = string.match(text, "^(.-), born")
	end
	local born = string.match(text, "born (%d+/%d+/%d+)")
	local warrant = string.match(text, "WANTED: (.-)%.")
	return n, born, warrant
end

-- The ID of someone (police_duty answers police.id_ask at once).
local function ask_id(h: string): Person?
	local p = person_of(h)
	if p ~= nil then
		return p
	end
	if not valid(h) then
		return nil
	end
	id_answer[to_hex(h)] = nil
	vise.events.emit("police.id_ask", { person = to_hex(h) })
	-- the answer came through the queue too; take it now
	local a = id_answer[to_hex(h)]
	if a ~= nil and type(a.text) == "string" then
		local n, born, warrant = parse_id(a.text, a.name)
		if n ~= nil then
			local q = Book.person(n, born)
			q.w = warrant
			who_of[h] = Book.person_key(n, born)
			return q
		end
	end
	return nil
end

local function bolo_match(kind: string, plate: string?, key: string?)
	local fit, part = Book.bolo_for_plate(plate)
	if fit ~= nil then
		local text = string.format("BOLO %d %s: %s", fit.id, if part then "may match" else "matches", fit.x)
		vise.events.emit("police.line", { text = "Computer: " .. text .. "." })
		Book.add_log("bolo", text .. ".")
		log("bolo match (" .. kind .. (if part then ", first letters" else "") .. "): " .. fit.x)
		return
	end
	for _, b in Book.bolos do
		if b.on and key ~= nil and b.who == key then
			local text = string.format("BOLO %d matches: %s", b.id, b.x)
			vise.events.emit("police.line", { text = "Computer: " .. text .. "." })
			Book.add_log("bolo", text .. ".")
			log("bolo match (" .. kind .. "): " .. b.x)
			return
		end
	end
end

-- The plate traffic.luau gives a car (made from its handle: no native gives
-- the real one). The same function as traffic's make_plate, so both agree.
local plate_of = Util.plate_for

local Cars: { [string]: { string } } = require("viduty/radio_cars")
local function model_of(car: string?): string?
	if car == nil or not valid(car) then
		return nil
	end
	local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
	if ok and type(model) == "string" then
		local e = Cars[string.upper(string.sub(model, 3))]
		return if e ~= nil then e[2] else nil
	end
	return nil
end

-- Calls ------------------------------------------------------------------------

-- Dispatch sends police.call_start (and police.call with it): once one came,
-- police.call no longer starts calls, so a call is counted once.
local started_calls = false
local bolo_for: { [string]: boolean } = {} -- people (hex) a got-away BOLO went out for this session

local function close_call(result: string, summary: string?, rating: string?)
	local c = Book.call
	if c == nil then
		return
	end
	Book.call = nil
	local answered = result ~= "missed" and result ~= "cancelled" and result ~= "got away" and result ~= "dropped"
	if answered then
		Book.count("closed")
	end
	if summary ~= nil then
		summary = string.sub((string.gsub(summary, "[%.%s]+$", "")), 1, 160)
	end
	Book.last_call = { title = c.title, result = result, t = Book.now(), s = Book.shift_no(), summary = summary,
		rating = if type(rating) == "string" then rating else nil }
	Book.add_log("call", string.format("%s: %s.", tostring(c.title), summary or result))
	log(string.format("call closed: %s (%s)", tostring(c.title), result))
end

-- The entry for person hx (hex) among the call's people.
local function call_person(c: any, hx: string): any
	for _, w in (if type(c.people) == "table" then c.people else {}) do
		if type(w) == "table" and w.person == hx then
			return w
		end
	end
	return nil
end

-- Whether a call event p is about the call on now.
local function this_call(p: any): any
	local c = Book.call
	return if c ~= nil and (p.id == nil or p.id == c.id) then c else nil
end

-- Whether h is the suspect of a call that ends with them (a call from
-- police.call_start ends only with its police.call_end).
-- Where h is now (x, y), or where you are when h is gone: a BOLO's last-seen spot.
local function spot_of(h: string?): (number?, number?)
	local ok, me = call("PLAYER::PLAYER_PED_ID", "->h")
	for _, e in { h, if ok then me else nil } do
		if e ~= nil and valid(e) then
			local got, x, y = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
			if got and type(x) == "number" and type(y) == "number" then
				return math.floor(x + 0.5), math.floor(y + 0.5)
			end
		end
	end
	return nil, nil
end

-- The BOLO out on a plate, if any.
local function active_bolo(plate: string?): any
	if plate == nil then
		return nil
	end
	for _, b in Book.bolos do
		if b.on and b.plate == plate then
			return b
		end
	end
	return nil
end

local lost_at: { [string]: { number } } = {} -- plate -> where the search for a lost car is (police.pursuit_lost)

local function mark_spot(b: any, h: string?)
	local x, y = spot_of(h)
	if x ~= nil then
		b.px, b.py = x, y
		Book.changed()
	end
end

-- police.profile {person, kind, warrant?}: the next call's suspect (it comes first)
local PROFILE_WAIT_S = 10
local profile_wait: any = nil
local function use_profile(c: any)
	local w = profile_wait
	if w == nil or Book.now() - w.t > PROFILE_WAIT_S then
		profile_wait = nil
		return
	end
	profile_wait = nil
	local hx = to_hex(w.h)
	c.suspect = hx
	c.warrant = w.p.warrant
	c.kind = c.kind or w.p.kind
	c.people = if type(c.people) == "table" then c.people else {}
	if call_person(c, hx) == nil then
		table.insert(c.people, 1, { role = "suspect", person = hx, desc = sort_of(w.h) })
	end
	Book.changed()
end

local function call_suspect(h: string): boolean
	local c: any = Book.call
	return c ~= nil and not c.started and c.suspect ~= nil and c.suspect == to_hex(h)
end

-- Stops ------------------------------------------------------------------------

local function open_stop(h: string, kind: string): Stop
	local s = stops[h]
	if s == nil then
		s = { t = Book.now(), kind = kind, counted = false }
		stops[h] = s
	end
	if kind == "traffic" then
		s.kind = "traffic"
	end
	if not s.counted then
		s.counted = true
		Book.count("stops")
	end
	local c: any = Book.call
	if c ~= nil and not c.started and c.suspect == to_hex(h) and c.state == "new" then
		c.state = "on scene" -- you stopped the call's suspect
		Book.changed()
	end
	return s
end

-- The stop ends with what you did: "ticket", "arrest", "let go", "ran".
local function close_stop(h: string, out: string, detail: string?)
	local s = stops[h]
	if s == nil or s.out ~= nil then
		return
	end
	s.out = out
	local where = if s.kind == "traffic" then "traffic stop" else "stop on foot"
	local name = name_of(h)
	local car = if s.plate ~= nil then string.format(" (%s%s)", if s.model ~= nil then s.model .. ", " else "", s.plate) else ""
	local text = string.format("%s, %s%s: %s%s.", name, where, car, out, if detail ~= nil then ", " .. detail else "")
	Book.add_log(if out == "ticket" then "ticket" elseif out == "arrest" then "arrest" else "stop", text)
	local p = person_of(h)
	if p ~= nil then
		p.stops += 1
		Book.note_person(p, "stop", string.format("%s%s: %s%s.", if s.kind == "traffic" then "Traffic stop" else "Stopped on foot",
			car, out, if detail ~= nil then ", " .. detail else ""))
	end
	if s.plate ~= nil then
		local v = Book.vehicles[s.plate]
		if v ~= nil then
			Book.note_vehicle(v, "stop", string.format("Stopped: %s, %s.", name, out))
		end
	end
	log("stop ended: " .. text)
end

-- Events -------------------------------------------------------------------------

local queue: { { e: string, p: any } } = {}
local dropped = 0
local save_now = false
local last_save_error: string? = nil

local parking_to_confirm: { { text: string, vehicle: string, plate: string } } = {}
local function parking_result(text: string)
	vise.events.emit("police.parking_result", { text = text })
end

local function record_parking(p: any)
	if Book.read_only() ~= nil then
		parking_result("Records is read-only. The citation could not be saved.")
		return
	end
	local shift = Book.shift
	local car = handle_of(p.car)
	if not on_duty or shift == nil or shift.ended ~= nil or car == nil then
		parking_result("The parking citation could not be recorded. Check the vehicle and your duty status.")
		return
	end
	if type(p.plate) ~= "string" or p.plate ~= Util.plate_for(car)
		or type(p.model) ~= "string" or type(p.offence) ~= "string"
		or type(p.amount) ~= "number" or p.amount < 1 or p.amount > 500 or p.amount % 1 ~= 0 then return end
	local key = p.car .. ":" .. p.model
	local parking = shift.parking or {}
	if parking[key] then
		parking_result("This vehicle already has a parking citation for this shift.")
		return
	end
	parking[key] = true
	shift.parking = parking
	local v = Book.vehicle(p.plate, model_of(car), "citation")
	local detail = string.format("%s ($%d)", p.offence, p.amount)
	Book.note_vehicle(v, "ticket", detail)
	Book.count("tickets")
	Book.add_log("ticket", "Parking citation " .. p.plate .. " · " .. detail)
	table.insert(parking_to_confirm, { vehicle = p.car, plate = p.plate, text = "Parking citation saved for " .. p.plate .. " · " .. detail .. "." })
	save_now = true
end

local function handle(e: string, p: any)
	local h = handle_of(p.person)
	if e == "police.duty" then
		local now = p.on == true
		if now and not on_duty then
			local s = Book.start_shift()
			if s.stops == 0 and s.ids == 0 and (Book.now() - s.start) < 5 then
				Book.add_log("shift", string.format("Shift %d started.", s.n))
				log(string.format("shift %d started", s.n))
			else
				log(string.format("shift %d goes on (loaded while on duty)", s.n))
			end
		elseif not now and on_duty then
			if Book.call ~= nil then
				close_call("dropped", "dropped, off duty")
			end
			local s = Book.end_shift()
			if s ~= nil then
				Book.add_log("shift", string.format("Shift %d ended: %d stops, %d tickets, %d arrests, %d calls.", s.n, s.stops,
					s.tickets, s.arrests, s.calls))
				log(string.format("shift %d ended", s.n))
			end
			save_now = true
			table.clear(stops)
			if #parking_to_confirm == 0 then Book.save(vise.storage) end
		end
		on_duty = now
	elseif e == "afk.records" then
		if p.what == "clear" then
			Book.clear()
			table.clear(parking_to_confirm)
			log("the book was cleared (AFK run)")
		end
	elseif e == "police.call" then
		local c: any = Book.call
		local pw = if profile_wait ~= nil and Book.now() - profile_wait.t <= PROFILE_WAIT_S then profile_wait else nil
		if started_calls then
			-- police.call_start makes the call
		elseif c ~= nil and (c.title ~= p.title or (pw ~= nil and c.suspect ~= nil and c.suspect ~= to_hex(pw.h))) then
			close_call("cancelled", "replaced by a new call")
		end
		if Book.call == nil then
			Book.call = { id = "dispatch", title = tostring(p.title or "Call"), t = Book.now(), state = "new", people = {} }
			Book.count("calls")
			Book.add_log("call", "Call: " .. tostring(p.title or "a call") .. ".")
			log("call: " .. tostring(p.title))
		end
		if not started_calls and Book.call ~= nil then
			use_profile(Book.call)
		end
	elseif e == "police.notify" then
		local c = Book.call
		if p.kind == "call" and c ~= nil and type(p.body) == "string" and (not started_calls or c.text == nil) then
			c.text = (string.gsub(p.body, "%s*Waypoint set%.%s*$", ""))
			Book.changed()
		end
	elseif e == "police.profile" then
		-- dispatch.luau sends the suspect just BEFORE its police.call (live 07:20: the
		-- call had no suspect, so the arrest didn't close it): kept for that call
		if h ~= nil then
			profile_wait = { h = h, p = p, t = Book.now() }
			local c: any = Book.call
			if c ~= nil and c.started then
				use_profile(c) -- a call_start call that is already there
			end
		end
	elseif e == "police.call_info" then
		local c = Book.call
		if c == nil or (p.id ~= nil and c.id ~= p.id) then
			if c ~= nil then
				close_call("cancelled", "replaced by a new call")
			end
			c = { id = p.id, title = tostring(p.title or "Call"), t = Book.now(), state = "new", people = {} }
			Book.call = c
			Book.count("calls")
			Book.add_log("call", "Call: " .. tostring(p.title or "a call") .. ".")
		end
		local cc: any = c
		for _, k in { "title", "code", "text", "where", "state", "x", "y", "z", "priority" } do
			if p[k] ~= nil then
				cc[k] = p[k]
			end
		end
		if type(p.people) == "table" then
			cc.people = p.people
			for _, w in p.people do
				if type(w) == "table" and w.role == "suspect" and type(w.person) == "string" then
					cc.suspect = w.person
				end
			end
		end
		Book.changed()
	elseif e == "police.call_start" then
		-- dispatch.luau: a call (police.call may have come just before it: one call, counted once)
		started_calls = true
		local c = Book.call
		local same = c ~= nil and (c.id == p.id or (c.id == "dispatch" and (c.title == p.title or Book.now() - (c.t or 0) <= 5)))
		if c ~= nil and not same then
			close_call("cancelled", "replaced by a new call")
			c = nil
		end
		if c == nil then
			c = { t = Book.now(), state = "new", people = {} }
			Book.call = c
			Book.count("calls")
			Book.add_log("call", "Call: " .. tostring(p.title or "a call") .. ".")
		end
		local cc: any = c
		cc.id = p.id
		cc.started = true
		cc.title = tostring(p.title or cc.title or "Call")
		cc.kind = p.kind or cc.kind
		if type(p.text) == "string" then
			cc.text = p.text
		end
		if type(p.code) == "number" then
			cc.code = string.format("Code %d", p.code) -- 3: lights and siren; 2: lights, no siren
		end
		if type(p.x) == "number" and type(p.y) == "number" then
			cc.x, cc.y, cc.z = p.x, p.y, p.z
		end
		Book.changed()
		log(string.format("call %s started: %s (%s)", tostring(p.id), tostring(cc.title), tostring(cc.code)))
	elseif e == "police.call_arrive" then
		local c = this_call(p)
		if c ~= nil then
			c.state = "on scene"
			Book.changed()
		end
	elseif e == "police.call_person" then
		local c = this_call(p)
		if c ~= nil and type(p.person) == "string" then
			c.people = if type(c.people) == "table" then c.people else {}
			local w = call_person(c, p.person)
			if w == nil and #c.people < 6 then
				w = { person = p.person, desc = if h ~= nil then sort_of(h) else nil }
				table.insert(c.people, w)
			end
			if w ~= nil then
				w.role = if type(p.role) == "string" then p.role else w.role
				if type(p.desc) == "string" and p.desc ~= "" then
					w.desc = p.desc
				end
				if type(p.name) == "string" then
					w.name = p.name
				end
				w.gone = if p.on == false then true else nil
				if w.role == "suspect" then
					c.suspect = p.person
				end
				Book.changed()
			end
		end
	elseif e == "police.call_clue" then
		local c = this_call(p)
		if c ~= nil and type(p.text) == "string" then
			c.clues = if type(c.clues) == "table" then c.clues else {}
			table.insert(c.clues, string.sub(p.text, 1, 120))
			while #c.clues > 4 do
				table.remove(c.clues, 1)
			end
			Book.changed()
			log("call clue: " .. p.text)
		end
	elseif e == "police.call_outcome" then
		local c = this_call(p)
		-- a call's suspect got away: a BOLO from what they look like (once per person)
		if c ~= nil and p.outcome == "escaped" and type(p.person) == "string" and not bolo_for[p.person] then
			bolo_for[p.person] = true
			local w = call_person(c, p.person)
			local q = if h ~= nil then person_of(h) else nil
			local who = if q ~= nil then q.n elseif w ~= nil and type(w.name) == "string" then w.name
				elseif w ~= nil and type(w.desc) == "string" then w.desc elseif h ~= nil then sort_of(h) else "The suspect"
			local b = Book.add_bolo("person", who, string.format("Got away from a call: %s.%s", tostring(c.title),
				if q ~= nil and q.w ~= nil then " Wanted for " .. q.w .. "." else ""), "call", nil, if h ~= nil then who_of[h] else nil)
			mark_spot(b, h)
			Book.count("bolos")
			Book.add_log("bolo", string.format("BOLO out: %s, got away from a call.", who))
			log("BOLO for a call's suspect who got away")
		end
		if c ~= nil then
			local text = if type(p.text) == "string" then p.text else tostring(p.outcome or "done")
			c.outcomes = if type(c.outcomes) == "table" then c.outcomes else {}
			table.insert(c.outcomes, string.sub(text, 1, 120))
			while #c.outcomes > 4 do
				table.remove(c.outcomes, 1)
			end
			Book.changed()
		end
	elseif e == "police.call_code4" then
		local c = this_call(p)
		if c ~= nil then
			c.summary = if type(p.summary) == "string" then p.summary else nil
			c.rating = if type(p.rating) == "string" then p.rating else nil
			Book.changed()
		end
	elseif e == "police.call_end" then
		local c = this_call(p)
		if c ~= nil then
			local result = if type(p.result) == "string" then p.result
				elseif p.how == "code4" then "Code 4"
				elseif type(p.how) == "string" then p.how else "closed"
			local summary = if type(p.summary) == "string" then p.summary elseif type(c.summary) == "string" then c.summary else nil
			close_call(result, summary, c.rating)
		end
	elseif e == "police.witnessed" then
		-- a crime you stepped in on (world.luau): it becomes the call on the computer
		local c = Book.call
		local id = "seen:" .. tostring(p.id or "")
		if c ~= nil and c.id ~= id then
			close_call("cancelled", "you stepped in on a crime")
		end
		local suspect = handle_of(p.suspect)
		if Book.call == nil then
			Book.count("calls")
			Book.add_log("call", "You stepped in: " .. tostring(p.title or "a crime") .. ".")
		end
		Book.call = { id = id, title = tostring(p.title or "Crime in progress"), t = Book.now(), state = "on scene",
			code = "Seen by you", x = p.x, y = p.y, z = p.z,
			text = string.format("You saw it happen%s. Deal with the suspect.", if type(p.charge) == "string" then " (" .. p.charge .. ")" else ""),
			suspect = if suspect ~= nil then to_hex(suspect) else nil,
			people = if suspect ~= nil then { { role = "suspect", person = to_hex(suspect), desc = sort_of(suspect) } } else {} }
		Book.changed()
		log("call (seen by you): " .. tostring(p.title))
	elseif e == "police.bolo" then
		-- another part's lookout; a call's car (dispatch.luau): {id, from = "call", text, car, plate, way}
		-- partial = true: plate is only the first letters the caller saw (a hit and run)
		local car = handle_of(p.car)
		local partial = p.partial == true and type(p.plate) == "string"
		local pp = if partial then string.upper(p.plate) else nil
		local plate = if partial then nil elseif type(p.plate) == "string" then p.plate
			elseif car ~= nil then (car_plate[car] or plate_of(car)) else nil
		local kind = if p.kind == "person" or (plate == nil and pp == nil and car == nil) then "person" else "vehicle"
		local text = tostring(p.text or "BOLO")
		local title = text
		local model = model_of(car) or (if type(p.model) == "string" then p.model else nil)
		if kind == "vehicle" and plate ~= nil then
			title = string.format("%s, %s", model or "Car", plate)
		elseif kind == "vehicle" and pp ~= nil then
			title = string.format("%s, plate starts %s", model or "Car", pp)
		end
		local detail = tostring(p.detail or text)
		if type(p.way) == "string" and p.way ~= "" then
			detail = string.gsub(detail, "[%.%s]*$", "") .. string.format(". Heading %s.", p.way)
		end
		local b = Book.add_bolo(kind, title, detail, tostring(p.from or "call"), plate, if h ~= nil then who_of[h] else nil)
		if pp ~= nil then
			(b :: any).pp = pp
		end
		mark_spot(b, car or h)
		if b.px == nil and type(p.x) == "number" and type(p.y) == "number" then
			-- no one to look at: the place the sender gives (a caller's sighting)
			b.px, b.py = p.x, p.y
		end
		if plate ~= nil then
			Book.note_vehicle(Book.vehicle(plate, model_of(car), "stop"), "bolo", "BOLO out: " .. string.sub(text, 1, 80))
		end
		Book.count("bolos")
		Book.add_log("bolo", "BOLO out: " .. title .. ".")
	elseif e == "police.plate_ask" then
		-- answered in the listener (it needs no natives)
	elseif e == "police.parking_citation" then
		record_parking(p)
	elseif h == nil then
		return
	elseif e == "police.order" then
		open_stop(h, "foot")
	elseif e == "police.pulled_over" then
		local s = open_stop(h, "traffic")
		local car = handle_of(p.car)
		local plate = if type(p.plate) == "string" then p.plate elseif car ~= nil then plate_of(car) else nil
		local model = if type(p.model) == "string" then p.model else model_of(car)
		s.plate, s.model = plate, model
		if car ~= nil and plate ~= nil then
			car_plate[car] = plate
		end
		if plate ~= nil then
			local v = Book.vehicle(plate, model, "stop")
			local reading = p.radar
			Book.note_vehicle(v, "stop", if type(reading) == "string" and #reading <= 24
				then "Pulled over. Radar at stop: " .. reading .. "." else "Pulled over.")
			bolo_match("vehicle", plate, nil)
		end
	elseif e == "police.id" then
		local text = p.text
		if type(text) ~= "string" then
			ask_id(h) -- the talk list's Ask for ID: police_duty answers with the text
			return
		end
		local n, born, warrant = parse_id(text, p.name)
		if n == nil then
			return
		end
		local key = Book.person_key(n, born)
		local fresh = Book.people[key] == nil
		local q = Book.person(n, born)
		who_of[h] = key
		if q.m == nil then
			local s = sort_of(h)
			q.m = if s == "a man" then true elseif s == "a woman" then false else nil
		end
		q.w = warrant
		warrant = Book.active_warrant(q)
		if not ids_counted[h] then
			ids_counted[h] = true
			Book.count("ids")
			local s = stops[h]
			Book.note_person(q, "id", if warrant ~= nil then "ID checked: WANTED for " .. warrant .. "."
				elseif fresh then "ID checked: no warrants." else "ID checked again: no warrants.")
			if warrant ~= nil then
				Book.add_log("id", string.format("ID: %s is wanted for %s.", n, warrant))
			end
			log(string.format("ID: %s (%s)%s%s", n, born or "?", if warrant ~= nil then ", WANTED: " .. warrant else "",
				if s ~= nil then ", " .. s.kind .. " stop" else ""))
		end
		-- someone on the call: the computer shows them by name from now on
		local c = Book.call
		if c ~= nil and type(c.people) == "table" then
			local hx = to_hex(h)
			for _, w in c.people do
				if type(w) == "table" and w.person == hx and w.name ~= n then
					w.name = n
					Book.changed()
				end
			end
		end
		bolo_match("person", nil, key)
	elseif e == "police.licence_run" then
		local q = person_of(h) or ask_id(h)
		if q ~= nil and type(p.status) == "string" then
			q.lic = p.status
			Book.note_person(q, "licence", "Licence checked: " .. p.status .. ".")
		end
	elseif e == "police.plate_run" then
		local plate = if type(p.plate) == "string" then p.plate else nil
		local car = handle_of(p.car)
		if plate == nil and car ~= nil then
			plate = plate_of(car)
		end
		if plate == nil then
			return
		end
		local v = Book.vehicle(plate, if type(p.model) == "string" then p.model else model_of(car), "stop")
		if type(p.owner) == "string" then
			v.o = p.owner
		end
		if type(p.stolen) == "boolean" then
			v.st = p.stolen
		end
		v.n += 1
		if not plates_counted[plate] then
			plates_counted[plate] = true
			Book.count("plates")
		end
		Book.note_vehicle(v, "plate", if v.st then "Plate run: REPORTED STOLEN." else "Plate run: no reports.")
		if v.st then
			Book.add_log("plate", string.format("Plate %s: %s, reported stolen.", plate, v.md or "a car"))
		end
		bolo_match("vehicle", plate, nil)
	elseif e == "police.ticket" then
		local q = person_of(h) or ask_id(h)
		local offence = tostring(p.offence or "a ticket")
		if stops[h] == nil then
			open_stop(h, "foot")
		end
		Book.count("tickets")
		if q ~= nil then
			q.tickets += 1
			local detail = if type(p.amount) == "number" then string.format("%s ($%d)", offence, p.amount) else offence
			if type(p.evidence) == "string" then detail ..= " · " .. p.evidence end
			Book.file_case(q, detail, "Citation")
		end
		local stopped = stops[h]
		if stopped ~= nil and stopped.plate ~= nil and type(p.evidence) == "string" then
			local detail = if type(p.amount) == "number" then string.format("%s ($%d)", offence, p.amount) else offence
			Book.note_vehicle(Book.vehicle(stopped.plate, stopped.model, "citation"), "ticket", detail .. " · " .. p.evidence)
		end
		local stopped = stops[h]
		if stopped ~= nil and stopped.plate ~= nil and type(p.evidence) == "string" then
			local detail = if type(p.amount) == "number" then string.format("%s ($%d)", offence, p.amount) else offence
			Book.note_vehicle(Book.vehicle(stopped.plate, stopped.model, "citation"), "ticket", detail .. " · " .. p.evidence)
		end
		close_stop(h, "ticket", offence)
		if call_suspect(h) then
			close_call("ticket", "ticket given")
		end
	elseif e == "police.arrested" then
		local q = person_of(h) or ask_id(h)
		charges_answer[to_hex(h)] = nil
		vise.events.emit("police.charges_ask", { person = to_hex(h) })
		local a = charges_answer[to_hex(h)]
		local charges = if a ~= nil and type(a.charges) == "string" and a.charges ~= "" then a.charges else nil
		Book.count("arrests")
		if q ~= nil then
			q.arrests += 1
			q.ch = charges
			q.d = if a ~= nil then a.days else nil
			Book.clear_bolo(nil, who_of[h])
		end
		local s = stops[h]
		if s == nil then
			s = open_stop(h, "foot")
		end
		if s.plate ~= nil then
			Book.clear_bolo(s.plate, nil)
		end
		local was_closed = s.out ~= nil
		close_stop(h, "arrest", charges)
		if was_closed then
			-- the stop ended earlier (they got away first): the arrest still goes in
			Book.add_log("arrest", string.format("%s arrested%s.", name_of(h), if charges ~= nil then ": " .. charges else ""))
			if q ~= nil then
				Book.note_person(q, "arrest", string.format("Arrested%s.", if charges ~= nil then ": " .. charges else ""))
			end
		end
		if call_suspect(h) then
			close_call("arrest", "suspect arrested")
		end
	elseif e == "police.charges" then
		local q = person_of(h)
		if q ~= nil and type(p.charges) == "string" and p.charges ~= "" then
			q.ch = p.charges
			q.d = if type(p.days) == "number" then p.days else q.d
			Book.changed()
		end
	elseif e == "police.booked" then
		local q = person_of(h) or ask_id(h)
		Book.count("booked")
		local days = if type(p.days) == "number" then p.days elseif q ~= nil then q.d else nil
		local where = if type(p.station) == "string" then " at " .. p.station
			elseif type(p.by) == "string" then ", taken in by " .. p.by else ""
		local who = if q ~= nil then q.n elseif type(p.name) == "string" then p.name else name_of(h)
		local text = string.format("%s booked%s%s.", who, where,
			if days ~= nil then string.format(": %d days", days) else "")
		Book.add_log("booked", text)
		if q ~= nil and q.ch == nil and type(p.charges) == "string" then
			q.ch = p.charges
		end
		if q ~= nil then
			local served = Book.serve_warrants(q)
			local charge = if type(p.charges) == "string" and p.charges ~= "" then p.charges else q.ch
			if charge ~= nil and not served then
				Book.file_case(q, charge, "Booking")
			end
			Book.note_person(q, "booked", string.format("Booked%s%s.", where, if days ~= nil then string.format(", %d days", days) else ""))
		end
	elseif e == "police.let_go" or e == "police.released" then
		local s = stops[h]
		if s ~= nil and s.out == nil then
			close_stop(h, "let go")
			Book.count("warnings")
		end
		if call_suspect(h) then
			close_call("let go", "let go")
		end
	elseif e == "police.resist" then
		local how = if p.how == "flee" then "ran" else "fought you"
		local q = person_of(h)
		if q ~= nil then
			Book.note_person(q, "resist", if p.how == "flee" then "Ran from you." else "Fought you.")
		end
		Book.add_log("stop", string.format("%s %s.", name_of(h), how))
	elseif e == "police.escaped" then
		local car = handle_of(p.car)
		local s = stops[h]
		local plate = if car ~= nil then (car_plate[car] or plate_of(car)) elseif s ~= nil then s.plate else nil
		local q = person_of(h)
		local key = who_of[h]
		-- a lost pursuit's BOLO (the search ran out) or a call's got-away BOLO may be out already
		local fresh = if plate ~= nil then active_bolo(plate) == nil else not bolo_for[to_hex(h)]
		if plate ~= nil and not fresh then
			Book.add_log("bolo", string.format("%s got away: the BOLO stays out.", plate))
		elseif plate ~= nil then
			local model = (s and s.model) or model_of(car) or "a car"
			local v = Book.vehicle(plate, if model ~= "a car" then model else nil, "stop")
			local driver = if q ~= nil then q.n .. (if q.w ~= nil then ", wanted for " .. q.w else "") else sort_of(h)
			mark_spot(Book.add_bolo("vehicle", string.format("%s, %s", model, plate),
				string.format("Fled from a traffic stop. Driver: %s. Do not chase alone.", driver), "ran", plate, key),
				if car ~= nil then car else h)
			Book.note_vehicle(v, "bolo", "Got away from a stop: BOLO out.")
			Book.add_log("bolo", string.format("BOLO out: %s, %s, got away.", model, plate))
		elseif fresh then
			bolo_for[to_hex(h)] = true
			local who = if q ~= nil then q.n else sort_of(h)
			mark_spot(Book.add_bolo("person", who,
				string.format("Ran from you on foot%s.", if q ~= nil and q.w ~= nil then ". Wanted for " .. q.w else ""), "ran", nil, key), h)
			Book.add_log("bolo", string.format("BOLO out: %s, ran on foot.", who))
		end
		if fresh then
			Book.count("bolos")
			if q ~= nil then
				Book.note_person(q, "bolo", "Got away: BOLO out.")
			end
		end
		close_stop(h, "got away")
		if call_suspect(h) then
			close_call("got away", "the suspect got away")
		end
	elseif e == "police.pursuit_lost" then
		-- traffic: the chase is lost and a search starts round x, y (the BOLO's last-seen spot)
		local car = handle_of(p.car)
		local plate = if type(p.plate) == "string" then p.plate elseif car ~= nil then (car_plate[car] or plate_of(car)) else nil
		if plate ~= nil and type(p.x) == "number" and type(p.y) == "number" then
			lost_at[plate] = { math.floor(p.x + 0.5), math.floor(p.y + 0.5) }
			local b = active_bolo(plate)
			if b ~= nil then
				b.px, b.py = lost_at[plate][1], lost_at[plate][2]
				Book.changed()
			end
		end
	elseif e == "police.high_risk" then
		-- traffic: a high-risk stop (driver out at gunpoint) starts
		local car = handle_of(p.car)
		if p.on == true and car ~= nil then
			local plate = car_plate[car] or plate_of(car)
			local model = model_of(car)
			Book.add_log("stop", string.format("High-risk stop: %s%s.", model or "a car", if plate ~= nil then ", " .. plate else ""))
			if plate ~= nil then
				Book.note_vehicle(Book.vehicle(plate, model, "stop"), "stop", "High-risk stop.")
			end
		end
	elseif e == "police.pursuit" then
		local car = handle_of(p.car)
		local plate = if type(p.plate) == "string" then p.plate elseif car ~= nil then (car_plate[car] or plate_of(car)) else nil
		local model = if type(p.model) == "string" then p.model else model_of(car)
		local out = active_bolo(plate)
		if p.on == true and out ~= nil and out.from == "pursuit" then
			-- the lost car was found again: the same chase goes on
			out.on = false
			vise.events.emit("police.map.clear", { id = "bolo:" .. out.id })
			Book.add_log("pursuit", string.format("Pursuit back on: %s, found again (BOLO %d cleared).", plate, out.id))
			Book.changed()
		elseif p.on == true then
			if out ~= nil then
				Book.add_log("bolo", string.format("BOLO %d: %s seen, pursuit on.", out.id, plate))
			end
			Book.count("pursuits")
			Book.add_log("pursuit", string.format("Pursuit: %s%s.", model or "a car", if plate ~= nil then ", " .. plate else ""))
			if plate ~= nil then
				Book.note_vehicle(Book.vehicle(plate, model, "stop"), "pursuit", "Pursuit started.")
			end
		else
			local how = if type(p.how) == "string" then p.how else nil
			if how ~= nil then
				Book.add_log("pursuit", string.format("Pursuit over: %s%s, %s.", model or "a car", if plate ~= nil then ", " .. plate else "", how))
			end
			if (how == "lost" or how == "got away") and plate ~= nil then
				local q = person_of(h)
				local b = Book.add_bolo("vehicle", string.format("%s, %s", model or "Car", plate),
					string.format("Lost in a pursuit.%s", if q ~= nil then " Driver: " .. q.n .. "." else ""), "pursuit", plate, who_of[h])
				local at = lost_at[plate]
				if at ~= nil then
					b.px, b.py = at[1], at[2]
				else
					mark_spot(b, car)
				end
				Book.count("bolos")
			end
		end
	end
end

-- Answers that must come back at once (the asker reads them in the same call).
-- Events from the mod's own parts take no VISE subscription (VISE gives the
-- whole mod 64); afk.records comes from the AFK driver (another script).
local on_local = vise.events.on_local or vise.events.on

on_local("police.id", function(p: any)
	if type(p) == "table" and type(p.person) == "string" and type(p.text) == "string" then
		id_answer[p.person] = { text = p.text, name = p.name }
	end
end)
on_local("police.charges", function(p: any)
	if type(p) == "table" and type(p.person) == "string" then
		charges_answer[p.person] = { charges = p.charges, days = p.days, name = p.name }
	end
end)
on_local("police.plate_ask", function(p: any)
	-- only a plate run before is answered (traffic then keeps its owner and stolen report);
	-- otherwise nothing, and traffic makes them up as usual
	if type(p) == "table" and type(p.plate) == "string" then
		local v = Book.vehicles[p.plate]
		if v ~= nil and (v.src ~= "citation" or v.n > 0) and type(v.st) == "boolean" then
			vise.events.emit("police.plate_known", { plate = p.plate, known = true, stolen = v.st,
				owner = v.o, model = v.md })
		end
	end
end)

for _, e in { "police.duty", "police.order", "police.pulled_over", "police.id", "police.licence_run", "police.plate_run",
	"police.ticket", "police.parking_citation", "police.arrested", "police.booked", "police.charges", "police.let_go", "police.released",
	"police.resist", "police.escaped", "police.pursuit", "police.call", "police.notify", "police.profile",
	"police.call_info", "police.call_end", "police.bolo", "police.witnessed", "police.call_start", "police.call_arrive",
	"police.call_person", "police.call_clue", "police.call_outcome", "police.call_code4", "police.high_risk",
	"police.pursuit_lost", "afk.records" } do
	local on = if e == "afk.records" then vise.events.on else on_local
	on(e, function(payload: any)
		local name, p = e, if type(payload) == "table" then payload else {}
		if name == "afk.records" and p.what == "event" and type(p.e) == "string" and string.sub(p.e, 1, 7) == "police." then
			name, p = p.e, if type(p.p) == "table" then p.p else {}
		end
		if name == "police.notify" and p.kind ~= "call" then
			return -- only a call's text is kept
		end
		if #queue >= QUEUE_MAX then
			if name == "police.parking_citation" then parking_result("Records is busy. Try issuing the citation again.") end
			dropped += 1
			return
		end
		table.insert(queue, { e = name, p = p })
	end)
end

-- The timer: events, saving, a line a minute about the cost.
local since_save = 0
local since_stats = 0
local handled, runs, most_us, save_us = 0, 0, 0, 0
local last_version = Book.version
local clock = Book.uptime

local LOAD_PER_RUN = 30 -- saved entries decoded a run until the book is read (about 200 steps each)

local function run()
	if not Book.loaded then
		Book.load_step(LOAD_PER_RUN) -- events wait in the queue until it's read
		if not Book.loaded then
			return
		end
	end
	local t0 = clock()
	local n = 0
	while #queue > 0 and n < PER_RUN do
		local item = table.remove(queue, 1)
		n += 1
		local ok, err = pcall(handle, item.e, item.p)
		if not ok then
			log(string.format("%s failed: %s", item.e, tostring(err)))
		elseif item.e == "police.ticket" or item.e == "police.arrested" or item.e == "police.booked" then
			-- Dispatch already saves these counts. Save the matching records once per batch.
			save_now = true
		end
	end
	handled += n
	Book.update_court(Book.now())
	since_save += TIMER_MS
	since_stats += TIMER_MS
	if Book.dirty and (since_save >= SAVE_EVERY_MS or save_now) then
		since_save, save_now = 0, false
		local s0 = clock()
		local saved = Book.save(vise.storage)
		save_us = math.max(save_us, (clock() - s0) * 1e6)
		if not saved then
			local why = tostring((Book :: any).save_error or "storage full?")
			if why ~= last_save_error then -- once per reason, not every save
				last_save_error = why
				log("the record book could not be saved: " .. why)
				if Book.read_only() ~= nil then
					vise.events.emit("police.line", { text = "Computer: the saved records could not be read, so new records are not kept this session." })
				end
			end
			if #parking_to_confirm > 0 then
				if Book.read_only() ~= nil then
					table.clear(parking_to_confirm)
				else
					Book.dirty = true
				end
			end
		else
			last_save_error = nil
			for _, ticket in parking_to_confirm do
				parking_result(ticket.text)
				local car = handle_of(ticket.vehicle)
				if car ~= nil and Util.plate_for(car) == ticket.plate then
					vise.events.emit("viduty.parking_paper", ticket.vehicle)
				end
			end
			table.clear(parking_to_confirm)
		end
		local b: any = Book
		if (b.trimmed or 0) > 0 then
			log(string.format("records over their share of the save: %d of the oldest let go, about %d KiB now", b.trimmed,
				math.floor((b.bytes or 0) / 1024)))
		end
	end
	if Book.version ~= last_version then
		last_version = Book.version
		vise.events.emit("police.records", { version = Book.version })
	end
	local us = (clock() - t0) * 1e6
	if n > 0 then
		runs += 1
		most_us = math.max(most_us, us)
	end
	if since_stats >= STATS_EVERY_MS then
		since_stats = 0
		if handled > 0 or dropped > 0 then
			log(string.format("last minute: %d events in %d runs, slowest %.2f ms (saving at most %.2f ms)%s; the book takes about %.1f KiB of the save",
				handled, runs, most_us / 1000, save_us / 1000, if dropped > 0 then string.format(", %d dropped (queue full)", dropped) else "",
				((Book :: any).bytes or 0) / 1024))
		end
		handled, runs, most_us, save_us, dropped = 0, 0, 0, 0, 0
	end
end

if vise.timer ~= nil and vise.timer.every ~= nil then
	vise.timer.every(TIMER_MS, function()
		local ok, err = pcall(run)
		if not ok then
			log("run failed: " .. tostring(err))
		end
	end)
else
	log("no vise.timer: records can't run")
end

end
