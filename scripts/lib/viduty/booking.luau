-- viDuty: booking, for police_arrest (require("viduty/booking");
-- Booking.new(ctx)). With someone riding in the back, your waypoint goes to
-- the nearest police station (unless you have one); stopping there hands them
-- over: out, faded, moved to the state prison. (Blips and deletes need a game
-- script.) Design: docs\superpowers\specs\2026-12-08-booking-design.md.
local Util = require("viduty/util")
local Stations = require("viduty/stations")

local Booking = {}

-- Every police station (lib/viduty/stations.luau: the game's place list).
local STATIONS = Stations.LIST
Booking.STATIONS = STATIONS
local PRISON = { x = -5140.4, y = 1632.0, z = 26.1 }
local STATION_M = 40.0 -- stopped this near a station: the people in the back are booked
local WAYPOINT = true -- false: no GPS waypoint is set (the revert switch)
local FADE_STEP = 17 -- alpha a tick: gone in half a second

-- ctx: call, log, notice(text), say(state, line), position(entity),
-- arrested (police_arrest's table, shared), free_checks, vise (the script's).
-- A sentence in days, as words: days under 60, else months.
function Booking.sentence(days: number): string
	if days < 60 then
		return string.format("%d day%s", days, if days == 1 then "" else "s")
	end
	local months = math.floor(days / 30 + 0.5)
	return string.format("%d months", months)
end

function Booking.nearest(x: number, y: number, z: number)
	local best, near = STATIONS[1], math.huge
	for _, station in STATIONS do
		local d = math.sqrt((x - station.x) ^ 2 + (y - station.y) ^ 2 + (z - station.z) ^ 2)
		if d < near then best, near = station, d end
	end
	return best, near
end

local INTERIOR_SAMPLES = { {0, 0, 0}, {0, 0, 1}, {2, 0, 1}, {-2, 0, 1}, {0, 2, 1}, {0, -2, 1} }

function Booking.interior_at(call, x, y, z)
	local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", x, y, z)
	return if ok and type(id) == "number" and id > 0 then id else nil
end

function Booking.station_interior(call, station)
	for _, offset in INTERIOR_SAMPLES do
		local id = Booking.interior_at(call, station.x + offset[1], station.y + offset[2], station.z + offset[3])
		if id ~= nil then return id end
	end
	return nil
end

function Booking.entity_interior(call, entity)
	local ok, id = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", entity)
	return if ok and type(id) == "number" and id > 0 then id else nil
end

function Booking.new(ctx: any)
	local vise = ctx.vise
	-- police_duty's answer to police.charges_ask (see kit.fade).
	local sheet: any = nil
	vise.events.on("police.charges", function(p: any)
		if type(p) == "table" then
			sheet = p
		end
	end)
	local call, log, notice, say, position, arrested = ctx.call, ctx.log, ctx.notice, ctx.say, ctx.position, ctx.arrested
	local route: string? = nil -- the station named on screen for this ride
	local route_ours = false -- the waypoint is ours to take off
	local far_said = false -- this stop near a station was logged as too far
	local gone: { person: string, at: number }? = nil -- the last one moved away, looked at once later
	local fading: { [string]: number } = {} -- booked and out of the car: the alpha they have left
	local booked_at: { [string]: string } = {} -- the station each booked person was handed in at

	local kit = {}

	-- Twice a second while someone rides with you (or a route is still up).
	function kit.run(me: string?, car: string?)
		local riders: { string } = {}
		if car ~= nil then
			for person, state in arrested do
				if state.phase == "in" and state.car == car and string.sub(state.car_said or "", 1, 11) == "in your car" then
					table.insert(riders, person)
				end
			end
		end
		if #riders == 0 or me == nil or car == nil then
			if route ~= nil and route_ours then
				call("MAP::SET_WAYPOINT_OFF", "->")
			end
			route, route_ours = nil, false
			return
		end
		local x, y = position(me)
		if x == nil or y == nil then
			return
		end
		local best, near = STATIONS[1], math.huge
		for _, s in STATIONS do
			local m = math.sqrt((x - s.x) ^ 2 + (y - s.y) ^ 2)
			if m < near then
				best, near = s, m
			end
		end
		local name = best.title
		if route == nil then
			route = name
			local ok, active = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
			route_ours = WAYPOINT and ok and active == false and call("HUD::_SET_NEW_WAYPOINT_AT_COORD", "f32,f32,f32,i32->", best.x, best.y, best.z, 0)
			notice("Take them to " .. name .. ".")
		end
		if near > 300 then
			return
		end
		local ok, stopped = call("VEHICLE::IS_VEHICLE_STOPPED", "h->b", car)
		if not ok or stopped ~= true then
			far_said = false
			return
		end
		if near > STATION_M then
			if not far_said then
				far_said = true
				log(string.format("stopped %.0f m from %s's point: too far to book", near, name))
			end
			return
		end
		for _, person in riders do
			local state = arrested[person]
			if call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", person, 0, 0) then
				state.booked, state.phase, state.paused_at, state.car_tries, state.out_checks = true, "out", 0, 1, ctx.free_checks
				booked_at[person] = name
				say(state, "booked; getting out")
			end
		end
		notice("Booked at " .. name .. ".")
		log(string.format("booked %d at %s, %.0f m from its point", #riders, name, near))
	end

	-- Whether a route to a station is up.
	function kit.routing(): boolean
		return route ~= nil
	end

	-- A booked person out of the car: they fade out and are moved away.
	function kit.fade(person: string)
		fading[person] = 255
		-- The booking sheet: police_duty answers at once with what was found.
		sheet = nil
		vise.events.emit("police.charges_ask", { person = Util.to_hex(person) })
		local s = sheet
		-- Counted by police_dispatch; the police computer keeps the record.
		vise.events.emit("police.booked", { person = Util.to_hex(person),
			name = if s ~= nil and type(s.name) == "string" then s.name else nil,
			charges = if s ~= nil and type(s.charges) == "string" and s.charges ~= "" then s.charges else nil,
			days = if s ~= nil and type(s.days) == "number" then s.days else nil,
			station = booked_at[person] })
		booked_at[person] = nil
		local name = if s ~= nil and type(s.name) == "string" then s.name else "Unidentified person"
		local text
		if s ~= nil and type(s.charges) == "string" and s.charges ~= "" then
			local days = if type(s.days) == "number" then s.days else 0
			text = string.format("%s. Charges: %s. Sentence: %s.", name, s.charges, Booking.sentence(days))
		else
			text = name .. ". No charges found: held for questioning and released after 24 hours."
		end
		log("booking sheet: " .. text)
		vise.events.emit("police.notify", { title = "Booked", body = text, kind = "booked" })
	end

	function kit.fading(): boolean
		return next(fading) ~= nil
	end

	-- Every tick while someone fades.
	function kit.step_fading(ticks: number)
		for person, alpha in fading do
			alpha -= FADE_STEP
			if not vise.native.handle_valid(person) then
				fading[person] = nil
			elseif alpha > 0 then
				fading[person] = alpha
				call("ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", person, alpha, false)
			else
				fading[person] = nil
				local moved = call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", person, PRISON.x, PRISON.y, PRISON.z, false, false, false, 0.0)
				call("ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", person, 255, false)
				vise.events.emit("police.unhold", { person = Util.to_hex(person) })
				gone = { person = person, at = ticks + 600 }
				log(if moved then "booked person: faded out and moved to the state prison" else "booked person: the move to the prison failed")
			end
		end
	end

	-- Twice a second: the last one moved away is looked at once, 600 ticks later.
	function kit.check_gone(ticks: number)
		if gone ~= nil and ticks >= gone.at then
			log("booked person: " .. (if vise.native.handle_valid(gone.person) then "still in the game 20 s later" else "taken off by the game"))
			gone = nil
		end
	end

	return kit
end

return Booking
