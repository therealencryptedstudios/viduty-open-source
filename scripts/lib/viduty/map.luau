-- viDuty: the game's map. Blips on the minimap and the pause map for what
-- you're dealing with, in the game's own police look, named "viDuty: ..." so
-- they sit together in the pause map's list.
--
-- What shows by itself (from events the other parts already send):
--   - on duty: the police stations you book people at (booking.luau's list);
--   - your patrol car (police.patrol_car), hidden while you sit in it;
--   - backup units (police.unit, backup.luau), on their car, until they leave;
--   - a car you're chasing (police.pursuit), a high-risk stop's car
--     (police.high_risk) and a wanted car on the road (police.suspect_car),
--     red, until that ends; a suspect in a crime you stepped in on
--     (police.witnessed);
--   - the callouts part's calls: police.call_area {id, x, y, z, radius, on,
--     title} a circle named as the call; police.call_person {id, person, role,
--     on} a red blip on the suspect, a friendly one on a victim, witness or
--     caller; police.call_end {id} takes all of that call's blips down. Once
--     one is heard, the circle below (made from police.profile) stops;
--   - a Dispatch call (police.profile, named by police.call): a circle round
--     where the suspect was; within SPOT_M of them, or once they're stopped,
--     the circle goes and a red blip goes on them, until they're dealt with
--     (arrested, booked, ticketed, let go, released, escaped) or gone; also a
--     red blip on anyone who runs or fights (police.resist).
-- Off duty, everything goes. At each station (lib/viduty/stations.luau), a
-- "Locker room" prompt: a press sends police.locker {station}, and the
-- locker room (lib/viduty/locker.luau) is where your shift starts and ends.
--
-- For other parts (the bus; handles as hex like everywhere else):
--   in:  police.map.set {id, kind, x?, y?, z?, entity?, radius?, route?, name?, owner?, seconds?, style?}
--          id      your own key ("call", "suspect:<hex>", "unit:Adam-12");
--                  sending the same id again moves or changes that blip
--          kind    "call"     a call's spot (the game's crime marker)
--                  "area"     a circle only (needs radius): where to look
--                  "suspect"  someone you're after (red, the game's enemy)
--                  "unit"     a police unit (the game's police badge)
--                  "heli"     a police helicopter
--                  "ems"      an ambulance or medic (the game's friendly)
--                  "car"      your patrol car (the game's patrol car)
--                  "station"  a police station or booking point
--                  "person"   someone at a scene: victim, witness (the game's friendly)
--                  "point"    anything else (the game's yellow objective)
--          entity  a hex handle: the blip follows that person or car and
--                  goes by itself when the handle stops being valid
--          x, y, z a place (z may be 0), when there's no entity
--          radius  metres: a circle round the spot too ("call", "suspect",
--                  "point"; "area" is only the circle)
--          route   true: the game's GPS route to it (one route at a time;
--                  the last asked wins); it goes when the blip goes
--          name    words after "viDuty: " in the pause map's list (from a
--                  small fixed set: each distinct name keeps a text label;
--                  more than LABELS distinct names fall back to the kind's)
--          owner   your part's name, so police.map.clear {owner} can sweep
--          style   a blip style hash of the game's (blip_data), for tests
--          seconds the blip goes by itself after this long
--        police.map.clear {id} | {prefix} | {owner} | {all = true}
--        police.map.route {id} | {off = true}: route to a blip you set, or none
--   The answer to an emit is the number of listeners: 0 means no map part.
--   Blips need nothing back: a removed or ended thing just sends clear.
--
-- How (game 1.0.2.1): MAP::BLIP_ADD_FOR_COORDS / _FOR_ENTITY / _FOR_RADIUS with
-- the game's own blip styles (names matched to the hashes in the game's
-- data/ui/loose/map/data/blip_data, 2026-12-11): BLIP_STYLE_CRIME 0x16C6A167,
-- BLIP_STYLE_CRIME_RADIUS 0x3ED1133E, BLIP_STYLE_ENEMY 0x318C617C,
-- BLIP_STYLE_COP 0xA0ED772A (sprite BLIP_LAW), BLIP_STYLE_LAW_HELI 0xDB747668,
-- BLIP_STYLE_FRIENDLY 0xFAAB68A9, BLIP_STYLE_PATROL_CAR 0x3928EDAA,
-- BLIP_STYLE_RADIUS 0xB38A23C0, BLIP_STYLE_OBJECTIVE 0x1857A152. Names:
-- MAP::_BLIP_SET_TEXT_BY_HASH with a text label VISE::_SET_TEXT_LABEL gave our
-- words (labels whose own text is a bare "_" placeholder, which no blip
-- uses). Routes: MAP::_PLAYER_ADD_ROUTE_TO_BLIP (mode 0: the same core as
-- HUD::_SET_NEW_WAYPOINT_AT_COORD, which viDuty uses live; traced: the
-- player's GPS component and the blip are null-checked, no script lookups).
-- A blip belongs to the game script VISE was ticking in: REMOVE_BLIP and
-- DOES_BLIP_EXIST only act under that script, so a removal the game refused
-- is tried again every pass until the blip is gone (as VISE's GameUI.map),
-- MAP::GET_BLIP_COORDS (any script) says whether one is still there, and a
-- blip the game dropped (its script ended, a save load) is made again.
-- The radius and entity adds go through the same script-resource path as the
-- coords add (0xA54D90 then 0xD3B910), which VISE's GameUI uses live.
--
-- All the work runs on timers (the script's 8 tick handlers are taken),
-- which VISE runs on the script thread right before the ticks. Events only
-- queue work. Cost: logged once a minute on duty.
return function(vise: any)
local Util = require("viduty/util")
local Pace = require("viduty/pace")
local Settings = require("viduty/settings")
local Booking = require("viduty/booking")
local Prompts = require("viduty/prompts")

local ON = Settings.map_blips ~= false -- the whole map part
local STATIONS_ON = Settings.map_stations ~= false
local ROUTES_ON = Settings.map_routes ~= false
local CALLS_ON = Settings.map_calls ~= false -- Dispatch calls: a search circle, then the suspect
local CALL_RADIUS_M = Settings.map_call_radius_m or 60 -- the search circle round a call
local CALL_OFFSET_M = 20 -- the circle's middle is up to this far from where the suspect was
local SPOT_M = 30 -- this close to a call's suspect: the circle goes, a blip goes on them
local CALL_MS = 11 * 60000 -- a call's blips go after this (Dispatch gives up at 10 minutes)
-- A "Locker room" prompt at each station (the game's own interact button, only
-- there): a press opens the locker room (lib/viduty/locker.luau, police.locker
-- {station}), where your shift starts and ends.
local STATION_PROMPTS_ON = Settings.duty_at_stations ~= false
local PROMPT_NEAR_M, PROMPT_FAR_M = 40, 60 -- a station's prompt is made this near, taken down this far
local PASS_MS = 250 -- the timer: queued work and the patrol car's hiding
local CHECK_MS = 2000 -- each blip: still there? its thing still valid?
local COST_MS = 60000 -- the cost line, once a minute on duty
local GIVE_UP = 240 -- removal tries (one a pass: a minute) before a blip is left

local STYLE = {
	call = 0x16C6A167, -- BLIP_STYLE_CRIME
	area = 0x3ED1133E, -- BLIP_STYLE_CRIME_RADIUS
	suspect = 0x1857A152, -- BLIP_STYLE_OBJECTIVE (ENEMY never draws: the game draws it only for a person it has noticed)
	unit = 0xFAAB68A9, -- BLIP_STYLE_FRIENDLY (COP never draws, as ENEMY)
	heli = 0xFAAB68A9, -- BLIP_STYLE_FRIENDLY (LAW_HELI never draws, as COP)
	ems = 0xFAAB68A9, -- BLIP_STYLE_FRIENDLY
	car = 0x3928EDAA, -- BLIP_STYLE_PATROL_CAR
	station = 0xFAAB68A9, -- BLIP_STYLE_FRIENDLY (the COP badge never draws)
	point = 0x1857A152, -- BLIP_STYLE_OBJECTIVE
	person = 0xFAAB68A9, -- BLIP_STYLE_FRIENDLY: a victim, witness or caller at a scene
}
local AREA_STYLE = {
	call = 0x3ED1133E, -- BLIP_STYLE_CRIME_RADIUS
	area = 0x3ED1133E,
	suspect = 0x3ED1133E,
	point = 0xB38A23C0, -- BLIP_STYLE_RADIUS
}
local NAME = {
	call = "Call", area = "Search area", suspect = "Suspect", unit = "Backup unit", heli = "Air unit",
	ems = "Ambulance", car = "Patrol car", station = "Police station", point = "Waypoint", person = "Witness",
}
-- Text labels whose own words are a bare "_" (placeholders; no blip uses
-- them): ours for as long as viDuty runs, cleared off duty.
local LABELS = { 0x0AC50830, 0x1D1FACE5, 0x27A2C1EB, 0x3D58ED57, 0x4EFEC722, 0x59D9A658, 0x70D85455,
	0x8AB08809, 0xA68537C2, 0xBABDE6F7, 0xC86B8252, 0xD074938C }
local PREFIX = "viDuty: "

local function log(m: string)
	vise.log("viduty map: " .. m)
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

type Want = {
	id: string, kind: string, style: number, x: number?, y: number?, z: number?, entity: string?,
	radius: number?, route: boolean, name: string, owner: string?,
	blip: number?, area: number?, hidden: boolean, made: number, check_at: number, until_ms: number?, told: boolean?, follow: boolean?,
}

local wants: { [string]: Want } = {} -- id -> what should be on the map
local queue: { { op: string, p: any } } = {} -- events, done on the next pass
local leaving: { [number]: number } = {} -- game blip id -> removal tries left
local labels: { [string]: number } = {} -- name -> its label (set)
local route_id: string? = nil -- the blip our GPS route goes to
local on_duty = false
local car_hex: string? = nil -- your patrol car
local call_person: string? = nil -- the open Dispatch call's suspect (hex), until spotted or over
local call_title: string? = nil -- its title (police.call), the circle's name
-- The callouts part's calls (police.call_area / call_person / call_end), once
-- one is heard: they replace the circle made from police.profile.
local callouts = false
local call_people: { [string]: { [string]: boolean } } = {} -- call id -> its people's blip ids
local clock_ms = 0 -- time on this script's timer
local cost_sum, cost_n, cost_max, cost_from = 0, 0, 0, 0
local stale = vise.storage.get("ids") -- game blip ids the last load left
local ready = false -- natives work (the first pass)
local saved_ids = "" -- what storage holds, so it's written only on a change

local function now_ms(): number
	local ok, st = pcall(function() return vise.stats() end)
	return if ok and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms else 0
end

local function ids_save()
	local list = {}
	for _, w in wants do
		for _, b in { w.blip, w.area } do
			if b ~= nil then
				table.insert(list, tostring(b))
			end
		end
	end
	for b in leaving do
		table.insert(list, tostring(b))
	end
	local text = table.concat(list, ",")
	if text == saved_ids then
		return
	end
	saved_ids = text
	if text == "" then
		vise.storage.remove("ids")
	else
		vise.storage.set("ids", text)
	end
end

local function words(text: string): buffer
	local b = buffer.create(#text + 1) -- zero-filled: ends with the NUL
	buffer.writestring(b, 0, text)
	return b
end

-- The label that shows `name` (set on first use), or nil when the pool is used up.
local function label_for(name: string): number?
	local have = labels[name]
	if have ~= nil then
		return have
	end
	local used = 0
	for _ in labels do
		used += 1
	end
	local label = LABELS[used + 1]
	if used >= #LABELS then
		-- All taken: one whose name no blip shows now gets the new words.
		local free: string? = nil
		for n in labels do
			local in_use = false
			for _, w in wants do
				if w.name == n then
					in_use = true
					break
				end
			end
			if not in_use then
				free = n
				break
			end
		end
		if free == nil then
			return nil
		end
		label = labels[free]
		labels[free] = nil
	end
	local ok, set = call("VISE::_SET_TEXT_LABEL", "u32,buf->b", label, words(PREFIX .. name))
	if not ok or set ~= true then
		log(string.format("no name for blips (label 0x%08X: %s)", label, tostring(set)))
		return nil
	end
	labels[name] = label
	return label
end

local function labels_clear()
	for _, label in labels do
		call("VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
	end
	table.clear(labels)
end

-- Whether game blip `id` is still on the map (under any script).
local function alive(id: number): boolean
	local ok, x, y, z = call("MAP::GET_BLIP_COORDS", "i32->v3", id)
	if ok and (x ~= 0 or y ~= 0 or z ~= 0) then
		return true
	end
	local ok_e, there = call("MAP::DOES_BLIP_EXIST", "i32->b", id)
	return ok_e and there == true
end

-- REMOVE_BLIP takes the id by reference and zeroes it when it removed it.
local function try_remove(id: number): boolean
	local b = buffer.create(4)
	buffer.writei32(b, 0, id)
	local ok = call("MAP::REMOVE_BLIP", "buf->", b)
	return ok and buffer.readi32(b, 0) == 0
end

local function drop(id: number?)
	if id ~= nil and not try_remove(id) then
		leaving[id] = GIVE_UP -- made under another game script: tried again each pass
	end
end

local function route_off()
	if route_id ~= nil then
		route_id = nil
		local ok, active = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
		if ok and active == true then
			call("MAP::SET_WAYPOINT_OFF", "->")
		end
	end
end

local function unmake(w: Want, why: string)
	if w.blip ~= nil or w.area ~= nil then
		drop(w.blip)
		drop(w.area)
		log(string.format("- %s %q (%s)", w.kind, w.id, why))
	end
	w.blip, w.area = nil, nil
	if route_id == w.id then
		route_off()
	end
end

local function route_to(w: Want)
	if not ROUTES_ON or w.blip == nil then
		return
	end
	if call("MAP::_PLAYER_ADD_ROUTE_TO_BLIP", "i32,i32->", 0, w.blip) then
		route_id = w.id
		log(string.format("route to %s %q", w.kind, w.id))
	end
end

-- Puts `w` on the map: its blip (and its circle).
local function make(w: Want): boolean
	local entity = if w.entity ~= nil then Util.from_hex(w.entity) else nil
	if entity ~= nil and not vise.native.handle_valid(entity) then
		return false
	end
	local ok, id
	if w.kind == "area" then
		ok, id = true, nil
	elseif entity ~= nil then
		if not w.follow then
			ok, id = call("MAP::BLIP_ADD_FOR_ENTITY", "u32,h,u32,i32,v3,b->i32", w.style, entity, 0, 0, 0, 0, 0, false)
			if ok and id == 0 then
				-- The game made none on it (seen on the patrol car): a blip at
				-- its place instead, moved with it every pass.
				w.follow = true
				log(string.format("%s %q: the game puts no blip on it; a blip follows it instead", w.kind, w.id))
			end
		end
		if w.follow then
			local ok_e, ex, ey, ez = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
			if ok_e and type(ex) == "number" and type(ey) == "number" then
				ok, id = call("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", w.style, ex, ey, ez or 0)
			else
				ok, id = false, "no position"
			end
		end
	else
		ok, id = call("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", w.style, w.x or 0, w.y or 0, w.z or 0)
	end
	if not (ok and type(id) == "number" and id ~= 0) and w.kind ~= "area" and not w.told then
		w.told = true
		log(string.format("%s %q: no blip from the game (%s)", w.kind, w.id,
			if not ok then "call failed: " .. tostring(id) else "it gave " .. tostring(id)))
	end
	if ok and type(id) == "number" and id ~= 0 then
		w.blip = id
		local label = label_for(w.name)
		if label ~= nil then
			call("MAP::_BLIP_SET_TEXT_BY_HASH", "i32,u32->", id, label)
		end
	end
	if w.radius ~= nil and w.x ~= nil and AREA_STYLE[w.kind] ~= nil then
		local ok_a, area = call("MAP::BLIP_ADD_FOR_RADIUS", "u32,v3,f32,b->i32", AREA_STYLE[w.kind],
			w.x, w.y or 0, w.z or 0, w.radius, false)
		if ok_a and type(area) == "number" and area ~= 0 then
			w.area = area
			if w.blip == nil then
				local label = label_for(w.name)
				if label ~= nil then
					call("MAP::_BLIP_SET_TEXT_BY_HASH", "i32,u32->", area, label)
				end
			end
		end
	end
	if w.blip == nil and w.area == nil then
		return false
	end
	w.made += 1
	log(string.format("+ %s %q:%s%s%s%s", w.kind, w.id,
		if w.blip ~= nil then string.format(" blip %d", w.blip) else "",
		if w.area ~= nil then string.format("%s circle %d (%.0f m)", if w.blip ~= nil then "," else "", w.area, w.radius or 0) else "",
		if entity ~= nil and w.follow then " following it" elseif entity ~= nil then " on an entity" else string.format(" at (%.0f, %.0f)", w.x or 0, w.y or 0),
		if w.made > 1 then string.format(" (again, %d)", w.made) else ""))
	if w.route then
		route_to(w)
	end
	return true
end

local function number(v: any): number?
	return if type(v) == "number" and v == v and math.abs(v) < 1e6 then v else nil
end

-- police.map.set, on a pass.
local function set(p: any)
	if type(p) ~= "table" or type(p.id) ~= "string" or p.id == "" then
		return
	end
	local kind = if type(p.kind) == "string" and STYLE[p.kind] ~= nil then p.kind else "point"
	local entity = if type(p.entity) == "string" and #p.entity == 32 then p.entity else nil
	local x, y, z = number(p.x), number(p.y), number(p.z)
	if entity == nil and (x == nil or y == nil) then
		log(string.format("set %q: no place and no entity", p.id))
		return
	end
	local radius = number(p.radius)
	if kind == "area" and radius == nil then
		radius = 60
	end
	local style = if type(p.style) == "number" and p.style >= 0 and p.style < 2 ^ 32 then p.style else STYLE[kind]
	local name = if type(p.name) == "string" and p.name ~= "" and #p.name <= 40 then p.name else NAME[kind]
	local old = wants[p.id]
	if old ~= nil then
		-- The same thing moved a little: only the circle or nothing changes.
		local same = old.kind == kind and old.entity == entity and old.style == style
			and old.radius == radius
			and (entity ~= nil or (math.abs((old.x or 0) - (x or 0)) < 2 and math.abs((old.y or 0) - (y or 0)) < 2))
		if same and old.name ~= name then
			-- Only its name: the blip stays, its words change.
			old.name = name
			local label = label_for(name)
			local named = old.blip or old.area
			if label ~= nil and named ~= nil then
				call("MAP::_BLIP_SET_TEXT_BY_HASH", "i32,u32->", named, label)
				log(string.format("%s %q is now %q", kind, p.id, name))
			end
		end
		if same then
			old.route = p.route == true
			if number(p.seconds) ~= nil and p.seconds > 0 then
				old.until_ms = clock_ms + p.seconds * 1000
			end
			if old.route and route_id ~= old.id then
				route_to(old)
			end
			return
		end
		unmake(old, "changed")
	end
	local w: Want = {
		id = p.id, kind = kind, style = style, x = x, y = y, z = z or 0, entity = entity, radius = radius,
		route = p.route == true, name = name, owner = if type(p.owner) == "string" then p.owner else nil,
		blip = nil, area = nil, hidden = false, made = 0, check_at = clock_ms + CHECK_MS,
		until_ms = if number(p.seconds) ~= nil and p.seconds > 0 then clock_ms + p.seconds * 1000 else nil,
	}
	wants[p.id] = w
	if not make(w) then
		log(string.format("%s %q: the game made no blip yet (tried again in %d s)", kind, p.id, CHECK_MS // 1000))
	end
end

local function clear(match: (w: Want) -> boolean, why: string)
	for id, w in wants do
		if match(w) then
			unmake(w, why)
			wants[id] = nil
		end
	end
end

local function clear_event(p: any)
	if type(p) ~= "table" then
		return
	end
	if p.all == true then
		clear(function() return true end, "cleared")
	elseif type(p.id) == "string" then
		clear(function(w) return w.id == p.id end, "cleared")
	elseif type(p.prefix) == "string" then
		clear(function(w) return string.sub(w.id, 1, #p.prefix) == p.prefix end, "cleared")
	elseif type(p.owner) == "string" then
		clear(function(w) return w.owner == p.owner end, "cleared")
	end
end

local function stations()
	if not STATIONS_ON then
		return
	end
	for _, s in Booking.STATIONS do
		set({ id = "station:" .. s.name, kind = "station", x = s.x, y = s.y, z = s.z, owner = "map" })
	end
end

local function all_off(why: string)
	clear(function() return true end, why)
	route_off()
	labels_clear()
	car_hex = nil
	call_person, call_title = nil, nil
	call_people = {}
end

-- Events: queued for the next pass (some come while the parts load).
-- Only police.map.* may come from other scripts (the AFK driver); the rest is
-- the mod's own, heard inside it (on_local), so the map takes 3 of VISE's 64
-- subscriptions a script may hold.
local listen_local = vise.events.on_local or vise.events.on
local listen_external = vise.events.on_external or vise.events.on
local function on(name: string, op: string)
	local listen = if string.sub(name, 1, 11) == "police.map." then listen_external else listen_local
	listen(name, function(p: any)
		if ON then
			table.insert(queue, { op = op, p = p })
		end
	end)
end
on("police.map.set", "set")
on("police.map.clear", "clear")
on("police.map.route", "route")
on("police.duty", "duty")
on("police.patrol_car", "car")
on("police.unit", "unit")
on("police.pursuit", "pursuit")
on("police.high_risk", "high_risk") -- traffic: {person, car, on}
on("police.suspect_car", "suspect_car") -- world: {car, person, on, blip?} a wanted car (none while blip = false)
on("police.witnessed", "witnessed") -- world: {suspect, title, ...} a crime you stepped in on
for _, ended in { "police.arrested", "police.booked", "police.let_go", "police.released", "police.escaped",
	"police.ticket" } do
	on(ended, "ended")
end
if CALLS_ON then
	-- The callouts part (dispatch.luau on night/callouts): its call's area, the
	-- people at the scene by role, the end of the call.
	on("police.call_area", "call_area") -- {id, x, y, z, radius, on, title}
	on("police.call_person", "call_who") -- {id, person, role = suspect|victim|witness|caller, on}
	on("police.call_end", "call_end") -- {id}
	on("police.profile", "profile") -- Dispatch: a call's suspect (emitted as the call starts)
	on("police.call", "call_name") -- Dispatch: the call's title, as it shows
	for _, found in { "police.order", "police.stopped", "police.hold", "police.resist" } do
		on(found, "found") -- stopped, cuffed, running or fighting: a blip on them
	end
end

local function position(entity: any): (number?, number?, number?)
	local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
	if ok and type(x) == "number" and type(y) == "number" then
		return x, y, z
	end
	return nil, nil, nil
end

-- A red blip on a call's suspect (they're found), for as long as the call could last.
local function suspect_on(person: string)
	if wants["suspect:" .. person] == nil then
		set({ id = "suspect:" .. person, kind = "suspect", entity = person, owner = "dispatch", seconds = CALL_MS / 1000 })
	end
end

-- Dispatch's call: a circle round where its suspect was, named as the call.
local function call_circle(person: string)
	local entity = Util.from_hex(person)
	if entity == nil or not vise.native.handle_valid(entity) then
		return
	end
	local x, y, z = position(entity)
	if x == nil or y == nil then
		return
	end
	local a, d = math.random() * 2 * math.pi, math.random() * CALL_OFFSET_M
	call_person = person
	set({ id = "call", kind = "call", x = x + math.cos(a) * d, y = y + math.sin(a) * d, z = z, radius = CALL_RADIUS_M,
		owner = "dispatch", name = call_title, seconds = CALL_MS / 1000 })
end

local function handle(op: string, p: any)
	if op == "duty" then
		local now = type(p) == "table" and p.on == true
		if now and not on_duty then
			on_duty = true
			stations()
		elseif not now and on_duty then
			on_duty = false
			all_off("off duty")
		end
	elseif not on_duty then
		return -- nothing on the map off duty
	elseif op == "set" then
		set(p)
	elseif op == "clear" then
		clear_event(p)
	elseif op == "route" then
		if type(p) == "table" and p.off == true then
			route_off()
		elseif type(p) == "table" and type(p.id) == "string" and wants[p.id] ~= nil then
			route_to(wants[p.id])
		end
	elseif op == "car" and type(p) == "table" and type(p.car) == "string" then
		car_hex = p.car
		set({ id = "patrol_car", kind = "car", entity = p.car, owner = "map" })
	elseif op == "unit" and type(p) == "table" and type(p.name) == "string" then
		local id = "unit:" .. p.name
		if p.status == "gone" or p.status == "leaving" or type(p.car) ~= "string" then
			clear(function(w) return w.id == id end, "unit " .. tostring(p.status))
		else
			local kind = if p.kind == "ems" then "ems" elseif p.kind == "air" or p.kind == "heli" then "heli" else "unit"
			-- backup.luau's police.unit {name, kind, what, status, car}: `what` is
			-- its own name for the unit ("Prisoner transport", "Ambulance").
			set({ id = id, kind = kind, entity = p.car, owner = "backup",
				name = if type(p.what) == "string" and p.what ~= "" then p.what
					elseif p.kind == "transport" then "Prisoner transport" elseif p.kind == "tactical" then "Tactical team" else nil })
		end
	elseif op == "pursuit" and type(p) == "table" and type(p.car) == "string" then
		local id = "pursuit:" .. p.car
		if p.on == true then
			set({ id = id, kind = "suspect", entity = p.car, owner = "traffic", name = "Fleeing vehicle" })
		else
			clear(function(w) return w.id == id end, "chase over")
		end
	elseif (op == "high_risk" or op == "suspect_car") and type(p) == "table" and type(p.car) == "string" and #p.car == 32 then
		local id = op .. ":" .. p.car
		if p.on == true and p.blip == false then
			return -- world sends a wanted car early with blip = false: it shows once you step in
		end
		if p.on == true then
			set({ id = id, kind = "suspect", entity = p.car, owner = if op == "high_risk" then "traffic" else "world",
				name = if op == "high_risk" then "High-risk stop" else "Wanted vehicle" })
		else
			clear(function(w) return w.id == id end, if op == "high_risk" then "stop over" else "no longer wanted")
		end
	elseif op == "witnessed" and type(p) == "table" and type(p.suspect) == "string" and #p.suspect == 32 then
		suspect_on(p.suspect)
	elseif op == "ended" and type(p) == "table" and type(p.person) == "string" then
		local id = "suspect:" .. p.person
		clear(function(w) return w.id == id or w.entity == p.person and w.kind == "suspect" end, "dealt with")
		if call_person == p.person then
			call_person = nil
			clear(function(w) return w.id == "call" end, "dealt with")
		end
	elseif op == "call_area" and type(p) == "table" and p.id ~= nil then
		if not callouts then
			callouts = true -- from now on the callouts part draws its calls
			call_person = nil
			clear(function(w) return w.id == "call" end, "the callouts part draws calls")
		end
		local id = "call3:" .. tostring(p.id)
		if p.on == false then
			clear(function(w) return w.id == id end, "call area off")
		else
			set({ id = id, kind = "call", x = p.x, y = p.y, z = p.z, radius = number(p.radius) or CALL_RADIUS_M,
				owner = "callouts", name = if type(p.title) == "string" then p.title else nil, seconds = CALL_MS / 1000 })
		end
	elseif op == "call_who" and type(p) == "table" and p.id ~= nil and type(p.person) == "string" and #p.person == 32 then
		local cid = tostring(p.id)
		local suspect = p.role == "suspect"
		-- A suspect's blip is the same one Dispatch's and the arrest events use.
		local id = if suspect then "suspect:" .. p.person else "call3:" .. cid .. ":" .. p.person
		if p.on == false then
			clear(function(w) return w.id == id end, "left the scene")
			if call_people[cid] ~= nil then
				call_people[cid][id] = nil
			end
		else
			local role = if type(p.role) == "string" and p.role ~= "" then p.role else "witness"
			set({ id = id, kind = if suspect then "suspect" else "person", entity = p.person, owner = "callouts",
				name = if type(p.desc) == "string" and p.desc ~= "" then p.desc else string.upper(string.sub(role, 1, 1)) .. string.sub(role, 2), seconds = CALL_MS / 1000 })
			call_people[cid] = call_people[cid] or {}
			call_people[cid][id] = true
		end
	elseif op == "call_end" and type(p) == "table" and p.id ~= nil then
		local cid = tostring(p.id)
		local people = call_people[cid] or {}
		call_people[cid] = nil
		clear(function(w)
			return people[w.id] == true or w.id == "call3:" .. cid
				or string.sub(w.id, 1, #cid + 7) == "call3:" .. cid .. ":"
		end, "call over")
	elseif op == "profile" and type(p) == "table" and type(p.person) == "string" and #p.person == 32 then
		call_title = nil
		if not callouts then
			call_circle(p.person)
		end
	elseif op == "call_name" and type(p) == "table" and type(p.title) == "string" then
		call_title = p.title
		local w = wants["call"]
		if w ~= nil and w.owner == "dispatch" then
			set({ id = "call", kind = "call", x = w.x, y = w.y, z = w.z, radius = w.radius, owner = "dispatch",
				name = p.title, seconds = math.max(1, ((w.until_ms or clock_ms) - clock_ms) / 1000) })
		end
	elseif op == "found" and type(p) == "table" and type(p.person) == "string" and #p.person == 32 then
		if call_person == p.person then
			call_person = nil
			clear(function(w) return w.id == "call" end, "suspect found")
			suspect_on(p.person)
		elseif wants["suspect:" .. p.person] == nil and (p.how ~= nil) then
			suspect_on(p.person) -- police.resist: running or fighting
		end
	end
end

-- Every CHECK_MS for each blip: its thing still there, the blip still there.
local function check(w: Want)
	if w.until_ms ~= nil and clock_ms >= w.until_ms then
		unmake(w, "its time is up")
		wants[w.id] = nil
		if w.id == "call" then
			call_person = nil
		end
		return
	end
	if w.entity ~= nil and not vise.native.handle_valid(Util.from_hex(w.entity)) then
		unmake(w, "its entity is gone")
		wants[w.id] = nil
		return
	end
	if w.hidden then
		return
	end
	local lost = (w.blip ~= nil and not alive(w.blip)) or (w.area ~= nil and not alive(w.area))
	if w.blip == nil and w.area == nil then
		lost = true
	end
	if lost then
		w.blip, w.area = nil, nil -- the game dropped it: its script ended, or a save load
		make(w)
	end
end

-- A locker room press can come and go between map passes. Check active
-- prompts every tick and keep the station search on the slower map timer.
local prompts = Prompts.new(call, vise.storage, "station_prompts")
local station_prompt: { [string]: { id: number, on: boolean } } = {} -- station name -> its prompt
local prompts_ready = false
local prompt_check_at = 0
local locker_open = false
listen_local("police.list", function(p: any)
	if type(p) == "table" and p.by == "locker" then
		locker_open = p.open == true
	end
end)

local duty_now = false -- police.duty, heard at once (the blips' on_duty waits for a pass)
listen_local("police.duty", function(p: any)
	duty_now = type(p) == "table" and p.on == true
end)

local function station_prompts_off()
	for name, sp in station_prompt do
		prompts.remove(sp.id)
		station_prompt[name] = nil
	end
end

-- An AFK test run can't press the game's Interact: its driver sends
-- afk.press {button = "station"}, taken as a press on the prompt you're at
-- (the same stand-in the talk list uses; nobody sends it in play). Heard
-- inside the mod: duty.luau already brings afk.press in from the driver.
local afk_station = false
listen_local("afk.press", function(p: any)
	if type(p) == "table" and p.button == "station" then
		afk_station = true
	end
end)

local function check_station_press()
	for name, sp in station_prompt do
		local stand_in = afk_station
		if stand_in or prompts.pressed(sp.id) then
			afk_station = false
			log(string.format("\"Locker room\" pressed at %s%s", name, if stand_in then " (AFK stand-in)" else ""))
			station_prompts_off() -- a prompt is pressed once: a fresh one at the next check
			vise.events.emit("police.locker", { station = name })
			prompt_check_at = clock_ms + CHECK_MS
			return
		end
	end
end

-- Every tick while a station's prompt is up; with none up (most of the time) only every
-- STATION_IDLE_MS (2026-12-19: idle work slowed down; a new prompt is read within that).
local STATION_IDLE_MS = 100
local function station_wait_ms(): number
	return if next(station_prompt) ~= nil then 1 else STATION_IDLE_MS
end
local checking_each_tick = STATION_PROMPTS_ON and Util.every(vise.timer, station_wait_ms, check_station_press, function(n: number, err: string)
	log(string.format("station prompt check failed (%d so far): %s", n, err))
end)

local function station_prompts_pass()
	if not prompts_ready then
		if not vise.native.available() then
			return
		end
		prompts_ready = true
		prompts.clean() -- what an earlier load left
	end
	if not checking_each_tick then
		check_station_press()
	end
	if locker_open or clock_ms < prompt_check_at then
		return
	end
	prompt_check_at = clock_ms + CHECK_MS
	local ok_p, me = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok_p or not vise.native.handle_valid(me) then
		return
	end
	local mx, my = position(me)
	if mx == nil or my == nil then
		return
	end
	for _, s in Booking.STATIONS do
		local d = math.sqrt((s.x - mx) ^ 2 + (s.y - my) ^ 2)
		local sp = station_prompt[s.name]
		if sp ~= nil and d > PROMPT_FAR_M then
			prompts.remove(sp.id)
			station_prompt[s.name] = nil
			sp = nil
		end
		if sp == nil and d <= PROMPT_NEAR_M then
			local words = "Locker room"
			local id = prompts.make(s.x, s.y, s.z, words)
			if id ~= nil then
				station_prompt[s.name] = { id = id, on = duty_now }
				log(string.format("%q prompt at %s (%.0f m away)", words, s.name, d))
			end
		end
	end
end

local function pass()
	if not ON then
		return
	end
	if not ready then
		if not vise.native.available() then
			return
		end
		ready = true
		if type(stale) == "string" then
			for id in string.gmatch(stale, "%-?%d+") do
				leaving[tonumber(id) :: number] = GIVE_UP
			end
			log("blips the last load left: taken down")
		end
		stale = nil
	end
	local t0 = now_ms()
	local work = queue
	queue = {}
	for _, item in work do
		handle(item.op, item.p)
	end
	-- Blips that follow their entity by hand (the game put none on it):
	-- SET_BLIP_COORDS, only ever on a blip made at coordinates here.
	for _, w in wants do
		if w.follow and w.blip ~= nil and w.entity ~= nil and not w.hidden then
			local e = Util.from_hex(w.entity)
			if e ~= nil and vise.native.handle_valid(e) then
				local ok_e, ex, ey, ez = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
				if ok_e and type(ex) == "number" and type(ey) == "number" then
					call("MAP::SET_BLIP_COORDS", "i32,v3->b", w.blip, ex, ey, ez or 0)
				end
			end
		end
	end
	-- Removals the game refused under the script we ticked in.
	for id, tries in leaving do
		if try_remove(id) or not alive(id) then
			leaving[id] = nil
		elseif tries <= 1 then
			leaving[id] = nil
			log(string.format("blip %d would not go (made under another game script)", id))
		else
			leaving[id] = tries - 1
		end
	end
	-- Your patrol car's blip hides while you sit in it.
	local me_car: string? = nil
	local car_w = wants["patrol_car"]
	if car_w ~= nil then
		local ok_p, me = call("PLAYER::PLAYER_PED_ID", "->h")
		if ok_p and vise.native.handle_valid(me) then
			local ok_c, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
			if ok_c and type(car) == "string" and vise.native.handle_valid(car) then
				me_car = Util.to_hex(car)
			end
		end
		local inside = me_car ~= nil and me_car == car_w.entity
		if inside and not car_w.hidden then
			unmake(car_w, "you're in it")
			car_w.hidden = true
		elseif not inside and car_w.hidden then
			car_w.hidden = false
			make(car_w)
		end
	end
	-- A call's suspect close by: the circle goes, a blip on them.
	local cw = wants["call"]
	if call_person ~= nil and cw ~= nil and clock_ms >= cw.check_at then
		local entity = Util.from_hex(call_person)
		if entity == nil or not vise.native.handle_valid(entity) then
			call_person = nil
			clear(function(w) return w.id == "call" end, "the suspect is gone")
		else
			local ok_p, me = call("PLAYER::PLAYER_PED_ID", "->h")
			local mx, my = nil, nil
			if ok_p and vise.native.handle_valid(me) then
				mx, my = position(me)
			end
			local sx, sy = position(entity)
			if mx ~= nil and my ~= nil and sx ~= nil and sy ~= nil then
				local d = math.sqrt((sx - mx) ^ 2 + (sy - my) ^ 2)
				if d <= SPOT_M then
					local person = call_person :: string
					call_person = nil
					clear(function(w) return w.id == "call" end, string.format("suspect spotted, %.0f m", d))
					suspect_on(person)
				end
			end
		end
	end
	for _, w in wants do
		if clock_ms >= w.check_at then
			w.check_at = clock_ms + CHECK_MS
			check(w)
		end
	end
	ids_save()
	local t1 = now_ms()
	if on_duty then
		local spent = t1 - t0
		cost_sum += spent
		cost_n += 1
		cost_max = math.max(cost_max, spent)
		if clock_ms - cost_from >= COST_MS then
			local n = 0
			for _ in wants do
				n += 1
			end
			log(string.format("tick cost: %d passes in %.0f s, %.2f ms a pass, slowest %d ms; %d blip(s) wanted",
				cost_n, (clock_ms - cost_from) / 1000, cost_sum / math.max(cost_n, 1), cost_max, n))
			cost_sum, cost_n, cost_max, cost_from = 0, 0, 0, clock_ms
		end
	else
		cost_from = clock_ms
	end
end

if (ON or STATION_PROMPTS_ON) and vise.timer ~= nil then
	local function pass_safe()
		local ok, err = pcall(pass)
		if not ok then
			log("pass failed: " .. tostring(err))
		end
		if STATION_PROMPTS_ON then
			local ok_s, err_s = pcall(station_prompts_pass)
			if not ok_s then
				log("station prompts failed: " .. tostring(err_s))
			end
		end
	end
	-- At its turn: the heavier jobs take a frame each (pace.luau); the clock keeps the beat.
	vise.timer.every(PASS_MS, function()
		clock_ms += PASS_MS
		Pace.run(vise.timer, "map", pass_safe)
	end)
	-- Already on duty when this loads (a reload): duty.luau answers police.ask_stopped with police.duty.
	vise.events.emit("police.ask_stopped", {})
end

end
