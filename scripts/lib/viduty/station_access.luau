local BankObjects = require("viduty/bank_objects")
local Booking = require("viduty/booking")
local Util = require("viduty/util")
local Units = require("viduty/units")

local StationAccess = {}
local GATE_MODELS = { "prop_am_gate_policestation_01a" }

function StationAccess.new(call, log, vise)
	local gate
	local parked_interior
	local station_doors = {}
	local unlocked_station
	local patrol
	local scan = 0
	local function valid(entity)
		return type(entity) == "string" and vise.native.handle_valid(entity)
	end
	local function position(entity)
		local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
		if ok then return x, y, z end
		return nil
	end
	local function release_interior()
		if parked_interior ~= nil then
			call("INTERIOR::UNPIN_INTERIOR", "i32->", parked_interior)
			parked_interior = nil
		end
	end
	local function clear_gate()
		if gate == nil then return end
		BankObjects.restore_entry(call, gate)
		for _, entry in gate.doors do
			if entry.was_visible and valid(entry.entity) then
				call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", entry.entity, true)
			end
		end
		gate = nil
	end
	local function door_to_interior(id, x, y, z)
		-- A door pivot can sit outside the volume. Sample both sides.
		for _, offset in { {0, 0}, {1.5, 0}, {-1.5, 0}, {0, 1.5}, {0, -1.5} } do
			if Booking.interior_at(call, x + offset[1], y + offset[2], z + 1) == id then return true end
		end
		return false
	end
	local function open_pedestrian_doors(interior, x, y, z)
		BankObjects.nearby_doors(call, valid, { x, y, z }, 4, function(entity, door)
			if station_doors[entity] ~= nil then return end
			local dx, dy, dz = position(entity)
			if dx == nil or dy == nil or dz == nil or not door_to_interior(interior, dx, dy, dz) then return end
			local point = { dx, dy, dz }
			station_doors[entity] = { point = point, doors = { { entity = entity, door = door, point = point } } }
		end)
		for _, entry in station_doors do
			local point = entry.point
			if (x - point[1]) ^ 2 + (y - point[2]) ^ 2 <= 6 ^ 2 and math.abs(z - point[3]) <= 3 then
				BankObjects.open_entry(call, entry, { x, y, z })
			end
		end
	end
	local on_local = vise.events.on_local or vise.events.on
	on_local("police.patrol_car", function(p)
		if type(p) == "table" and type(p.car) == "string" and #p.car == 32 then
			patrol = Util.from_hex(p.car)
		end
	end)
	return function(player: string, on_duty: boolean)
		local x, y, z = position(player)
		if x == nil or y == nil or z == nil then return end
		if gate and ((x - gate.point[1]) ^ 2 + (y - gate.point[2]) ^ 2 > 32 ^ 2
			or math.abs(z - gate.point[3]) > 12) then
			clear_gate()
		end
		for entity, entry in station_doors do
			local point = entry.point
			if (x - point[1]) ^ 2 + (y - point[2]) ^ 2 > 18 ^ 2 or math.abs(z - point[3]) > 7 then
				if not valid(entity) or BankObjects.restore_entry(call, entry) then
					station_doors[entity] = nil
				end
			end
		end
		if unlocked_station ~= nil and unlocked_station.location ~= nil then
			local d2 = (x - unlocked_station.x) ^ 2 + (y - unlocked_station.y) ^ 2
			if (d2 > 165 ^ 2 or not on_duty and d2 > 45 ^ 2)
				and BankObjects.restore_location(call, unlocked_station.location) then
				unlocked_station = nil
			end
		end
		if not on_duty then
			release_interior()
			return
		end
		local ok, car = call("0xE5D157829F6B52FE", "h,b->h", player, false)
		local inside_vehicle = ok and valid(car)
		local driving = inside_vehicle
		if driving then
			local got, driver = call("0x8F49AC9944BF22DD", "h,i32->h", car, -1)
			driving = got and driver == player
		end
		local police_vehicle, riot = false, false
		if driving then
			local law, marked = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
			local got_model, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
			riot = got_model and type(model) == "string" and string.upper(model) == string.upper(Units.RIOT)
			police_vehicle = riot or car == patrol or law and marked == true
			if police_vehicle then
				local checked, stolen = call("VEHICLE::IS_VEHICLE_STOLEN", "h->b", car)
				if checked and stolen == true and call("VEHICLE::SET_VEHICLE_IS_STOLEN", "h,b->", car, false) then
					log("station access: cleared the stolen flag on an authorized police vehicle")
				end
			end
		end

		local station, distance = Booking.nearest(x, y, z)
		if distance > 240 then
			release_interior()
			return
		end
		scan += 1
		if distance <= 140 and scan % 4 == 0 and station.location ~= nil and BankObjects.allow_location(call, station.location) then
			unlocked_station = station
		end
		if distance > 60 then
			release_interior()
		elseif distance <= 42 and scan % 2 == 0 then
			local id = Booking.station_interior(call, station)
			if id ~= nil then
				if parked_interior ~= id then
					release_interior()
					if call("INTERIOR::PIN_INTERIOR_IN_MEMORY", "i32->", id) then parked_interior = id end
				end
				if not inside_vehicle then open_pedestrian_doors(id, x, y, z) end
			end
		end

		if inside_vehicle and not police_vehicle then return end
		if gate ~= nil and not valid(gate.doors[1].entity) then clear_gate() end
		if gate == nil and distance <= 150 and (riot or scan % 2 == 0) then
			gate = BankObjects.entrance(call, valid, position, { x, y, z }, vise.mm3_64, GATE_MODELS, nil, 32)
		end
		if gate == nil then return end
		local p = gate.point
		local approach = if riot then 29 else 15
		if (x - p[1]) ^ 2 + (y - p[2]) ^ 2 > approach ^ 2 or math.abs(z - p[3]) > 5 then return end
		if BankObjects.open_entry(call, gate, { x, y, z }, if riot then 0.95 else nil) then
			gate.retries = nil
		else
			gate.retries = (gate.retries or 0) + 1
			if gate.retries >= (if riot then 2 else 4) and BankObjects.break_entry(call, valid, gate, true) then
				for _, entry in gate.doors do
					if entry.changed_collision and valid(entry.entity) then
						local checked, visible = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", entry.entity)
						if checked and visible == true and call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", entry.entity, false) then
							entry.was_visible = true
						end
					end
				end
				log("station access: cleared the gate for passage")
			end
		end
	end
end

return StationAccess
