local Parking = {}

local function distance(ax, ay, az, bx, by, bz)
	if ax == nil or ay == nil or az == nil or bx == nil or by == nil or bz == nil then
		return math.huge
	end
	return math.sqrt((ax - bx)^2 + (ay - by)^2 + (az - bz)^2)
end

function Parking.target(call, valid, pos, me, selected)
	local function equals(name, sig, expected, ...)
		local ok, value = call(name, sig, ...)
		return ok and value == expected
	end

	local function outdoors(h)
		return equals("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", 0, h)
			and equals("ENTITY::IS_ENTITY_IN_WATER", "h->b", false, h)
	end

	local function eligible(h)
		if not valid(h) or not equals("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", true, h) or not outdoors(h)
			or not equals("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", false, h)
			or not equals("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", false, h) then
			return false
		end
		local ok, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", h)
		local checked, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", h, -1)
		return ok and type(speed) == "number" and speed <= 0.8 and checked and not valid(driver)
			and equals("VEHICLE::GET_VEHICLE_NUMBER_OF_PASSENGERS", "h->i32", 0, h)
	end


	local function available(vehicle)
		return eligible(vehicle) and equals("ENTITY::IS_ENTITY_ATTACHED", "h->b", false, vehicle)
	end

	local x, y, z = pos(me)
	local radius = 5
	if x == nil or y == nil or z == nil or not outdoors(me)
		or not equals("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", false, me, false, true, false) then
		return nil
	end
	if selected ~= nil then
		if not available(selected) then return nil end
		local tx, ty, tz = pos(selected)
		return if distance(x, y, z, tx, ty, tz) <= radius then selected else nil
	end

	local ok, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if not ok or type(set) ~= "number" or set <= 0 then return nil end
	local best, best_distance = nil, radius
	if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, radius, set, 2) then
		local got, count = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		for i = 0, math.min(if got and type(count) == "number" then count else 0, 32) - 1 do
			local indexed, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
			if not indexed then continue end
			local read, vehicle = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
			if not read or not available(vehicle) then continue end
			local tx, ty, tz = pos(vehicle)
			local d = distance(x, y, z, tx, ty, tz)
			if d < best_distance then best, best_distance = vehicle, d end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return best
end

return Parking
