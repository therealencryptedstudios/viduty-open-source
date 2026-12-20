-- viDuty: the plate reader in your patrol car (an ALPR). On duty, in a police
-- car, it reads the plate of every car that comes near (ahead, behind,
-- passing either way) and checks it by itself. Most come back clean and only
-- flick past on the duty display. A hit beeps, shows a card with what it is
-- and where the car is, and marks the car on the map until you deal with it
-- or it gets away:
--   stolen      reported stolen: a high-risk stop; some drive off when lit up
--   wanted      the owner has a warrant: their ID shows it; some won't stop
--   suspended   the owner's licence is suspended: the licence check says so
--   expired     the registration ran out: a ticket ("Expired registration")
--   uninsured   no insurance on file: a ticket ("No insurance")
--   bolo        the plate matches one of your BOLOs
-- Pulling a hit's car over is a stop with a reason (rank points, the shift
-- report's "Plate reader stops"). A plate the reader read is the same car
-- when you stop it: the stop takes the reader's facts (police.plate_ask), so
-- a car it read as clean is not stolen a minute later.
--
-- No tick of its own (the parts hold the script's 8): a timer. Only game
-- calls the traffic part and the police computer already make.
--
-- Works with the other parts through the bus only (handles as hex):
--   in:  police.duty {on}                 police.patrol_car {car}
--        police.pulled_over {person, car} a stop: of a hit's car, it counts
--        police.stop_over, police.pursuit {on}   no new hits meanwhile
--        police.plate_ask {plate, car?}   traffic: what the reader read (answered at once)
--        police.reader_force {kind}       tests: the next read is that hit
--        police.suspect_car {car, on}     another part's wanted car: the reader leaves it alone
--   out: police.reader {plate, hit?, kind?, model?, cam, total, hits}   a read, for the duty
--                                         display and the dash units (display.luau, dash.luau); {off}
--        police.reader_track {plate, where, dist} a hit's car, every scan; {plate, gone | stopped}
--        police.radar {front?, rear?, patrol, limit?, lock?}   the radar, ~3 a second (dash.luau);
--                                         an antenna {speed, closing, same, fast?} (m/s); {radar = false}; {off}
--        police.reader_stop {plate, kind} a hit's car was pulled over (dispatch counts it)
--        police.notify, police.radio {tone}, police.map.set / police.map.clear
--        police.suspect_car {car, person, on, stolen?, run?, licence?, blip}   traffic's hook
--        police.warrant_set {person, warrant}   duty: the owner's warrant, on their ID
--        police.fines_add {person, fines} talk: the ticket this stop is for
--        police.plate_known {plate, known, stolen, owner?}   the answer to police.plate_ask

return function(vise: any)
local Book = require("viduty/recordbook")
local Settings = require("viduty/settings")
local Util = require("viduty/util")
local Pace = require("viduty/pace")
local Cars: { [string]: { string } } = require("viduty/radio_cars")

local S: any = Settings
local ON = S.reader_on ~= false
local RANGE_M = math.clamp(tonumber(S.reader_range_m) or 24, 10, 40)
local HIT_ONE_IN = math.max(4, math.floor(tonumber(S.reader_hit_one_in) or 45))
local QUIET_S = math.max(0, tonumber(S.reader_quiet_s) or 75) -- no new hit sooner than this after the last
local SCAN_MS = 500
local PER_SCAN = 3 -- new cars read at most per scan (a handful of game calls each)
local REREAD_S = 300 -- a car is read again after this long
local SEEN_MAX = 400
local READS_MAX = 300 -- plates remembered this session (clean ones too)
local HIT_S = 240 -- a hit's car is followed this long
local LOST_M = 230 -- or until it is this far away
local HITS_MAX = 2 -- hits followed at once
local POLICE_CLASS = 18
local NOT_ROAD_CLASSES = { [13] = true, [14] = true, [15] = true, [16] = true, [21] = true } -- as traffic.luau
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT: the vehicle type

-- What a hit is: how often (of the hits), the words, the tone, and whether the map shows it red.
local KINDS: { [string]: any } = {
	stolen = { weight = 15, red = true, short = "Reported stolen", words = "REPORTED STOLEN" },
	wanted = { weight = 20, red = true, short = "Owner wanted", words = "Owner %s is WANTED: %s" },
	suspended = { weight = 20, red = false, short = "Owner suspended", words = "Owner %s: licence SUSPENDED" },
	expired = { weight = 25, red = false, short = "Registration expired", words = "Registration EXPIRED" },
	uninsured = { weight = 20, red = false, short = "No insurance", words = "NO INSURANCE on file" },
	bolo = { weight = 0, red = true, short = "BOLO match", words = "%s BOLO %d: %s" },
}
local ROLLED = { "stolen", "wanted", "suspended", "expired", "uninsured" }
local WARRANTS = { "failure to appear", "unpaid fines", "theft", "assault", "burglary" }
local FINES = { expired = { "Expired registration", 120 }, uninsured = { "No insurance", 300 } }
local RUNS_ONE_IN = { stolen = 3, wanted = 4, suspended = 6 } -- of these hits, one in N drives off when lit up

local to_hex, from_hex = Util.to_hex, Util.from_hex

local function log(message: string)
	vise.log("police_reader: " .. message)
end

if not ON then
	log("the plate reader is off (settings.luau reader_on)")
	return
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

local function clock(): number
	local ok, s = pcall(vise.stats)
	if ok and type(s) == "table" and type(s.uptime_ms) == "number" then
		return s.uptime_ms / 1000
	end
	return 0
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
	return if ok and valid(ped) then ped else nil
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

-- Your patrol car (police.patrol_car) counts as police even when the game
-- doesn't count it (as computer.luau).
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
	return if ok and valid(car) then car else nil
end

-- Same as traffic.luau's make_plate (and records.luau's): a car's plate from its handle.
local plate_of = Util.plate_for

local function model_of(car: string): string?
	local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
	if ok and type(model) == "string" then
		local e = Cars[string.upper(string.sub(model, 3))]
		if e ~= nil then
			return e[2]
		end
	end
	return nil
end

-- The cars around a point (traffic.luau's scan, the same game calls).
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

-- A living person driving a road car that isn't police (as traffic.luau's stoppable_driver).
local function driver_of(car: string, me: string): string?
	local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
	if not ok_c or NOT_ROAD_CLASSES[class] then
		return nil
	end
	local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
	if not ok_d or not valid(driver) or driver == me then
		return nil
	end
	local ok_h, human = call("PED::IS_PED_HUMAN", "h->b", driver)
	local ok_dead, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", driver)
	if not ok_h or human ~= true or not ok_dead or dead == true then
		return nil
	end
	return driver
end

-- State ---------------------------------------------------------------------------

type Read = { stolen: boolean, owner: string?, kind: string?, at: number }
type Hit = { car: string, driver: string, plate: string, kind: string, model: string?, at: number, stopped: boolean, map_id: string?,
	hooked: boolean } -- hooked: police.suspect_car went out for it

local on_duty = false
local stop_on = false -- a traffic stop is under way
local chasing = false
local reads: { [string]: Read } = {} -- by plate
local reads_n = 0
local seen: { [string]: number } = {} -- car -> when it was read
local seen_n = 0
local hits: { [string]: Hit } = {} -- car -> its hit, while it is followed
local last_hit_at = -1000
local forced: string? = nil -- police.reader_force: the next read is this hit
local claimed: { [string]: boolean } = {} -- cars another part marked wanted (police.suspect_car): theirs
local sending = false -- our own police.suspect_car is going out
local total, total_hits = 0, 0
local was_reading = false
local here_x, here_y, here_fx, here_fy = 0, 0, 0, 1 -- your car this scan: where, which way

local function hit_count(): number
	local n = 0
	for _ in hits do
		n += 1
	end
	return n
end

local function remember(plate: string, r: Read)
	if reads[plate] == nil then
		reads_n += 1
		if reads_n > READS_MAX then
			-- the clean ones go (a hit's facts are in the record book as well)
			for p, old in reads do
				if old.kind == nil then
					reads[p] = nil
					reads_n -= 1
				end
			end
		end
	end
	reads[plate] = r
end

local function pick_kind(): string
	local sum = 0
	for _, k in ROLLED do
		sum += KINDS[k].weight
	end
	local n = math.random(sum)
	for _, k in ROLLED do
		n -= KINDS[k].weight
		if n <= 0 then
			return k
		end
	end
	return ROLLED[#ROLLED]
end

-- "Ahead, going your way." from where the car is and which way it points, and how far it is.
local function whereabouts(mine: string, car: string): (string, number?)
	local x, y = position(mine)
	local fx, fy = forward(mine)
	local cx, cy = position(car)
	if x == nil or y == nil or fx == nil or fy == nil or cx == nil or cy == nil then
		return "Close to you.", nil
	end
	local dx, dy = cx - x, cy - y
	local dist = math.sqrt(dx * dx + dy * dy)
	local along = dx * fx + dy * fy
	local side = dx * fy - dy * fx -- to your right when over 0
	local place = if math.abs(side) > math.abs(along) and math.abs(side) > 2.5 then (if side > 0 then "On your right" else "On your left")
		elseif along >= 0 then "Ahead" else "Behind you"
	local ox, oy = forward(car)
	if ox == nil or oy == nil then
		return place .. ".", dist
	end
	local same = ox * fx + oy * fy
	return place .. (if same > 0.4 then ", going your way." elseif same < -0.4 then ", coming the other way." else ", crossing."), dist
end

-- Which camera read the car: the front one (ahead of your car) or the rear one.
local function camera_of(car: string): string
	local cx, cy = position(car)
	if cx == nil or cy == nil then
		return "front"
	end
	return if (cx - here_x) * here_fx + (cy - here_y) * here_fy >= 0 then "front" else "rear"
end

local function drop_hit(h: Hit, why: string, say: boolean)
	hits[h.car] = nil
	vise.events.emit("police.reader_track", { plate = h.plate, gone = true })
	if h.hooked then
		sending = true
		vise.events.emit("police.suspect_car", { car = to_hex(h.car), on = false })
		sending = false
	end
	if h.map_id ~= nil then
		vise.events.emit("police.map.clear", { id = h.map_id })
	end
	if FINES[h.kind] ~= nil and not h.stopped then
		vise.events.emit("police.fines_add", { person = to_hex(h.driver), fines = {} }) -- never stopped: their ticket list is the usual one
	end
	log(string.format("hit %s (%s) dropped: %s", h.plate, h.kind, why))
	if say then
		vise.events.emit("police.line", { text = string.format("Plate reader: %s is out of range.", h.plate) })
	end
end

local function raise_hit(mine: string, car: string, driver: string, plate: string, model: string?, kind: string, bolo: any, part: boolean?)
	local K = KINDS[kind]
	local v = Book.vehicle(plate, model, "reader")
	local detail: string
	local hx, dhx = to_hex(car), to_hex(driver)
	-- Whether they run when you light them up: decided here for a stolen car and a wanted or
	-- suspended owner (false = they stop); the stop's own small roll for the rest (nil).
	local run: any = nil
	local one_in = RUNS_ONE_IN[kind]
	if one_in ~= nil then
		run = if math.random(one_in) ~= 1 then false elseif kind == "stolen" then true else kind
	end
	if kind == "stolen" then
		v.st = true
		detail = K.words
	elseif kind == "wanted" then
		local warrant = WARRANTS[math.random(#WARRANTS)]
		v.fl = "Owner wanted: " .. warrant
		detail = string.format(K.words, tostring(v.o or "unknown"), warrant)
		vise.events.emit("police.warrant_set", { person = dhx, warrant = warrant })
	elseif kind == "suspended" then
		v.fl = "Owner's licence suspended"
		detail = string.format(K.words, tostring(v.o or "unknown"))
	elseif kind == "expired" then
		v.reg = "Expired"
		detail = K.words
	elseif kind == "uninsured" then
		v.ins = "None on file"
		detail = K.words
	else
		detail = string.format(K.words, if part then "MAY MATCH" else "MATCHES", bolo.id, tostring(bolo.x))
	end
	if kind ~= "stolen" and kind ~= "bolo" then
		v.st = false -- the reader checked: not reported stolen
	end
	v.n += 1
	Book.count("plates")
	Book.note_vehicle(v, "reader", "Plate reader hit: " .. detail .. ".")
	Book.add_log("plate", string.format("Plate reader: %s%s. %s.", plate, if model ~= nil then ", " .. model else "", detail))
	remember(plate, { stolen = v.st == true, owner = v.o, kind = kind, at = clock() })

	-- (a BOLO's car is its own part's: found, not taken over)
	local h: Hit = { car = car, driver = driver, plate = plate, kind = kind, model = model, at = clock(), stopped = false,
		hooked = kind ~= "bolo" }
	hits[car] = h
	last_hit_at = h.at
	total_hits += 1
	if h.hooked then
		-- traffic's hook: lit up, it is this car with these facts
		sending = true
		vise.events.emit("police.suspect_car", { car = hx, person = dhx, on = true, blip = K.red, stolen = kind == "stolen",
			run = run, licence = if kind == "suspended" then "suspended" else nil })
		sending = false
	end
	if FINES[kind] ~= nil then
		vise.events.emit("police.fines_add", { person = dhx, fines = { FINES[kind] } })
	end
	if not (K.red and h.hooked) then
		h.map_id = "reader:" .. hx
		vise.events.emit("police.map.set", { id = h.map_id, kind = "point", entity = hx, name = "Plate reader hit", owner = "reader", seconds = HIT_S })
	end
	local where, dist = whereabouts(mine, car)
	vise.events.emit("police.radio", { tone = if K.red then "reader_alert" else "reader_hit" })
	vise.events.emit("police.reader", { plate = plate, hit = K.short, kind = kind, model = model, cam = camera_of(car),
		total = total, hits = total_hits })
	vise.events.emit("police.reader_track", { plate = plate, where = where, dist = dist })
	local body = string.format("%s%s. %s. %s", plate, if model ~= nil then ", " .. model else "", detail, where)
	if vise.events.emit("police.notify", { title = "Plate reader", body = body, kind = "call", short = plate .. "\n" .. K.short }) == 0 then
		vise.events.emit("police.line", { text = "Plate reader: " .. body })
	end
	log(string.format("HIT %s (%s%s): %s; %s%s", plate, model or "model unknown", if run ~= nil and run ~= false then ", will run" else "", kind, where,
		if bolo ~= nil then " BOLO " .. tostring(bolo.id) else ""))
end

-- One car, read once: its plate checked.
local function read(mine: string, me: string, car: string, now: number)
	if seen[car] == nil then
		seen_n += 1
	end
	seen[car] = now
	if is_police_car(car) then
		return
	end
	local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", car)
	if not ok_c or NOT_ROAD_CLASSES[class] then
		return
	end
	local plate = plate_of(car)
	total += 1
	local driver = driver_of(car, me)
	local known = Book.vehicles[plate]
	local before = reads[plate]
	local bolo, part = Book.bolo_for_plate(plate)
	local can_hit = driver ~= nil and hits[car] == nil and not claimed[car] and not stop_on and not chasing and hit_count() < HITS_MAX
	local kind: string? = nil
	if can_hit then
		if forced ~= nil and KINDS[forced] ~= nil and forced ~= "bolo" then
			kind, forced = forced, nil
		elseif bolo ~= nil then
			kind = "bolo"
		elseif known ~= nil and known.st == true and (before == nil or now - before.at > REREAD_S) then
			kind = "stolen" -- a car the book has as stolen, still on the road
		elseif known == nil and before == nil and now - last_hit_at >= QUIET_S and math.random(HIT_ONE_IN) == 1 then
			kind = pick_kind()
		end
	end
	if kind ~= nil and driver ~= nil then
		raise_hit(mine, car, driver, plate, model_of(car), kind, bolo, part)
		return
	end
	if before == nil then
		remember(plate, { stolen = known ~= nil and known.st == true, owner = if known ~= nil then known.o else nil, at = now })
	end
	vise.events.emit("police.reader", { plate = plate, model = model_of(car), cam = camera_of(car), total = total, hits = total_hits })
end

local function scan()
	if not on_duty then
		return
	end
	local me = player_ped()
	local mine = if me ~= nil then car_using(me) else nil
	local reading = me ~= nil and mine ~= nil and is_police_car(mine)
	if reading ~= was_reading then
		was_reading = reading
		log(if reading then "reading (you're in a police car)" else string.format("not reading (%d plates read, %d hits so far)", total, total_hits))
		if not reading then
			vise.events.emit("police.reader", { off = true })
		end
	end
	local now = clock()
	-- the hits followed: stopped, gone, too far or too old
	for _, h in hits do
		local gone = not valid(h.car) or not valid(h.driver)
		local far = false
		if not gone and me ~= nil then
			local x, y = position(me)
			local cx, cy = position(h.car)
			far = x == nil or y == nil or cx == nil or cy == nil or math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2) > LOST_M
		end
		if gone then
			drop_hit(h, "the car is gone", not h.stopped)
		elseif far then
			drop_hit(h, "too far", not h.stopped)
		elseif now - h.at > HIT_S and not stop_on and not chasing then
			drop_hit(h, "not stopped in time", false)
		end
	end
	if not reading or me == nil or mine == nil then
		return
	end
	local x, y, z = position(mine)
	local fx, fy = forward(mine)
	if x == nil or y == nil or z == nil or fx == nil or fy == nil then
		return
	end
	here_x, here_y, here_fx, here_fy = x, y, fx, fy
	-- where the hits' cars are now (the dash units' bottom line)
	for _, h in hits do
		if not h.stopped then
			local where, dist = whereabouts(mine, h.car)
			vise.events.emit("police.reader_track", { plate = h.plate, where = where, dist = dist })
		end
	end
	if seen_n > SEEN_MAX then
		for car, at in seen do
			if now - at > REREAD_S or not valid(car) then
				seen[car] = nil
				seen_n -= 1
			end
		end
		if seen_n > SEEN_MAX then
			table.clear(seen)
			seen_n = 0
		end
		for car in claimed do
			if not valid(car) then
				claimed[car] = nil
			end
		end
	end
	local left = PER_SCAN
	for _, car in cars_near(x, y, z, RANGE_M) do
		if left <= 0 then
			break
		end
		local at = seen[car]
		if car ~= mine and (at == nil or now - at > REREAD_S) then
			left -= 1
			read(mine, me, car, now)
		end
	end
end

-- The radar (the dash units, dash.luau) ----------------------------------------------
-- A few times a second while the reader reads: each antenna's target (the
-- nearest moving car in its beam, ahead or behind: its speed, closing or going
-- away, your way or not), the fastest car in that beam, your own speed and
-- the road's limit. A stop locks the readings it began with until it's over.

local DASH = S.dash_units ~= false
local RADAR = S.traffic_radar ~= false
local RADAR_MS = 300
local RADAR_M = 60
local RADAR_CARS = 32 -- cars looked at a sample, at most
local BEAM_M, BEAM_WIDENS = 2.5, 0.12 -- the beam's half width beside your car, and how much it widens a metre on
local MOVING_MPS = 1 -- a parked car gives no reading
local LIMIT_EVERY = 3 -- the road's limit every third sample
local radar_live = false
local locked: { any }? = nil -- the readings a stop began with
local limit_mps: number? = nil
local samples = 0
local limit_told = 0

local function speed_of(e: string): number?
	local ok, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", e)
	return if ok and type(v) == "number" and v == v and v < 200 then v else nil
end

local function radar_sample()
	if not on_duty or not was_reading then
		if radar_live then
			radar_live = false
			locked = nil
			vise.events.emit("police.radar", { off = true })
		end
		return
	end
	radar_live = true
	if not RADAR then
		vise.events.emit("police.radar", { radar = false })
		return
	end
	local me = player_ped()
	local mine = if me ~= nil then car_using(me) else nil
	if mine == nil then
		return
	end
	local x, y, z = position(mine)
	local fx, fy = forward(mine)
	if x == nil or y == nil or z == nil or fx == nil or fy == nil then
		return
	end
	local patrol = speed_of(mine) or 0
	samples += 1
	if samples % LIMIT_EVERY == 1 then
		if limit_told == 0 then
			limit_told = 1
			log("radar: the road's limit, a first read (VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE)")
		end
		local ok, v = call("VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE", "h,b->f32", mine, false)
		limit_mps = if ok and type(v) == "number" and v >= 2 and v <= 60 then v else nil
		if limit_told == 1 then
			limit_told = 2
			log("radar: the road's limit read: " .. tostring(v))
		end
	end
	-- the nearest moving car in each beam ([1] ahead, [2] behind), and the fastest
	local near: { any } = {}
	local fastest = { 0, 0 }
	local n = 0
	for _, car in cars_near(x, y, z, RADAR_M) do
		if car ~= mine then
			n += 1
			if n > RADAR_CARS then
				break
			end
			local cx, cy = position(car)
			if cx ~= nil and cy ~= nil then
				local dx, dy = cx - x, cy - y
				local along = dx * fx + dy * fy
				local d = math.abs(along)
				if d > 3 and math.abs(dx * fy - dy * fx) <= BEAM_M + d * BEAM_WIDENS then
					local sp = speed_of(car)
					if sp ~= nil and sp >= MOVING_MPS then
						local i = if along > 0 then 1 else 2
						local t = near[i]
						if t == nil or d < t.d then
							near[i] = { car = car, d = d, speed = sp }
						end
						fastest[i] = math.max(fastest[i], sp)
					end
				end
			end
		end
	end
	local out: { any } = {}
	for i = 1, 2 do
		local t = near[i]
		if t ~= nil then
			local ox, oy = forward(t.car)
			local same = ox == nil or oy == nil or ox * fx + oy * fy >= 0
			local closing = if i == 1 then (not same or t.speed < patrol - 0.3) else (same and t.speed > patrol + 0.3)
			out[i] = { speed = t.speed, closing = closing, same = same, fast = if fastest[i] > t.speed + 0.5 then fastest[i] else nil }
		end
	end
	if stop_on then
		local l = locked or { out[1], out[2] }
		locked = l
		out = l
	else
		locked = nil
	end
	vise.events.emit("police.radar", { front = out[1], rear = out[2], patrol = patrol, limit = limit_mps, lock = if stop_on then true else nil })
end

-- Events ---------------------------------------------------------------------------

local on_local = vise.events.on_local or vise.events.on

vise.events.on("police.duty", function(p: any)
	on_duty = type(p) == "table" and p.on == true
	if not on_duty then
		for _, h in hits do
			drop_hit(h, "off duty", false)
		end
		stop_on, chasing, was_reading = false, false, false
		vise.events.emit("police.reader", { off = true })
		if total > 0 then
			log(string.format("off duty: %d plates read, %d hits", total, total_hits))
		end
	end
end)
on_local("police.patrol_car", function(p: any)
	if type(p) == "table" and type(p.car) == "string" then
		patrol_hex = p.car
	end
end)
on_local("police.pulled_over", function(p: any)
	stop_on = true
	if type(p) ~= "table" or type(p.car) ~= "string" then
		return
	end
	local h = hits[from_hex(p.car)]
	if h ~= nil and not h.stopped then
		h.stopped = true
		if h.map_id ~= nil then
			vise.events.emit("police.map.clear", { id = h.map_id })
			h.map_id = nil
		end
		vise.events.emit("police.reader_stop", { plate = h.plate, kind = h.kind })
		vise.events.emit("police.reader_track", { plate = h.plate, stopped = true })
		log(string.format("hit %s (%s): pulled over %d s after the read", h.plate, h.kind, math.floor(clock() - h.at)))
	end
end)
on_local("police.stop_over", function(_p: any)
	stop_on = false
	for _, h in hits do
		if h.stopped then
			drop_hit(h, "the stop is over", false)
		end
	end
end)
on_local("police.pursuit", function(p: any)
	chasing = type(p) == "table" and p.on == true
end)
-- A stop asks what is known of a plate: what the reader read, clean or not.
on_local("police.plate_ask", function(p: any)
	if type(p) ~= "table" or type(p.plate) ~= "string" then
		return
	end
	local r = reads[p.plate]
	if r ~= nil then
		vise.events.emit("police.plate_known", { plate = p.plate, known = true, stolen = r.stolen, owner = r.owner, by = "reader" })
	end
end)
on_local("police.reader_force", function(p: any)
	if type(p) == "table" and type(p.kind) == "string" and KINDS[p.kind] ~= nil then
		forced = p.kind
		log("forced: the next read is a " .. p.kind .. " hit")
	end
end)
-- Another part's wanted car (a crime on the road, a call's car): the reader leaves it to them.
on_local("police.suspect_car", function(p: any)
	if sending or type(p) ~= "table" or type(p.car) ~= "string" then
		return
	end
	claimed[from_hex(p.car)] = if p.on == true then true else nil
end)

-- At its turn: the heavier jobs take a frame each (pace.luau).
if not Util.every(vise.timer, SCAN_MS, function() Pace.run(vise.timer, "reader", scan) end, function(n: number, err: string)
	log(string.format("a scan failed (%d so far): %s", n, err))
end) then
	log("no timer: the plate reader stays off")
	return
end
if DASH and not Util.every(vise.timer, RADAR_MS, radar_sample, function(n: number, err: string)
	log(string.format("a radar sample failed (%d so far): %s", n, err))
end) then
	log("no timer: no radar for the dash units")
end
log(string.format("loaded: reads plates within %d m of your police car; one read in %d is a hit, at most one every %d s%s",
	RANGE_M, HIT_ONE_IN, QUIET_S, if DASH then (if RADAR then "; radar on the dash" else "; dash units, no radar") else ""))
end
