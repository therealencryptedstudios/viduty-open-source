local Locations = {}

local STORES = {
	{ "24/7 · Key Lento", -2005.4, -5353.8, 8.0 },
	{ "24/7 · West Leonida", -4484.3, 231.0, 10.5 },
	{ "24/7 · West County", -6357.0, 3531.6, 7.1 },
	{ "24/7 · North County", -4042.2, 7178.8, 65.9 },
	{ "24/7 · Central Leonida", -1798.2, 2701.8, 18.9 },
	{ "24/7 · Vice City", -896.8, 104.7, 12.9 },
	{ "24/7 · Ocean Beach", 1807.2, 313.5, 4.0 },
}
local FUEL = {
	{ "24/7 Gas Station", -3371.2, 2815.2, 12.8 },
	{ "24/7 Gas Station", -1426.3, 6359.4, 41.4 },
	{ "Xero Gas and 24/7", 936.4, 2907.6, 6.0 },
	{ "Arrow Gasoline", -8463.5, 1992.3, 2.7 },
}
local MARINAS = {
	{ "Brian's Marina", -2519.2, -5888.1, 3.7 },
	{ "Cpt. O'Malley Marina", -2300.5, 3911.4, 23.5 },
	{ "Royal Bay Marina", -4582.9, -3290.2, 2.7 },
}
-- Keep ambient calls clear of the reported Port Gellhorn story encounter.
local function ambient_site(x, y)
	return (x + 6382.5)^2 + (y - 3213.5)^2 > 55^2
		and (x + 6393)^2 + (y - 2996)^2 > 45^2
end

Locations.ambient_site = ambient_site

local SITES = {
	fuel_driveoff = FUEL,
	store_alarm = STORES,
	wallet_theft = STORES,
	marina_damage = MARINAS,
}

function Locations.pick(kind, x, y)
	local sites = SITES[kind]
	if sites == nil then return nil, false end
	local best, distance = nil, 1150^2
	for _, site in sites do
		local d = (site[2] - x)^2 + (site[3] - y)^2
		if d < distance then best, distance = site, d end
	end
	if best == nil then return nil, true end
	return { name = best[1], centre = { best[2], best[3], best[4] }, exterior = true, evidence = {} }, true
end

function Locations.access(call)
	local safe, road, heading = buffer.create(16), buffer.create(16), buffer.create(4)
	local hit, impact, normal, object = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
	local height, ground_normal = buffer.create(8), buffer.create(16)
	local none = string.rep("\0", 16)

	local function xyz(buf)
		return buffer.readf32(buf, 0), buffer.readf32(buf, 4), buffer.readf32(buf, 8)
	end

	local function probe(ax, ay, az, bx, by, bz, flags, ignore)
		local ok, q = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
			"v3,v3,i32,h,i32->i32", ax, ay, az, bx, by, bz, flags, ignore or none, 7)
		if not ok or type(q) ~= "number" or q <= 0 then return nil end
		buffer.writeu32(hit, 0, 0)
		local read, state = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32",
			q, hit, impact, normal, object, false)
		if not read or state ~= 2 then return nil end
		return buffer.readu32(hit, 0) ~= 0
	end

	local function clear(ax, ay, az, bx, by, bz)
		return probe(ax, ay, az + 1.15, bx, by, bz + 1.15, 17) == false
	end

	local function walkable(x, y, z, max_snap)
		local filled, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", x, y, z, true, safe, 0)
		if not filled or found ~= true then return nil end
		local sx, sy, sz = xyz(safe)
		if (sx - x)^2 + (sy - y)^2 > (max_snap or 3.5)^2 or math.abs(sz - z) > 2.5 then return nil end
		local okI, interior = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", sx, sy, sz)
		local okR, onRoad = call("PATH::IS_POINT_ON_ROAD", "v3->b", sx, sy, sz)
		local okC, loaded = call("ENTITY::HAS_COLLISION_LOADED_AROUND_POSITION", "v3->b", sx, sy, sz)
		if okI and interior == 0 and okR and onRoad == false and okC and loaded == true then return { sx, sy, sz } end
		return nil
	end

	local function road_at(x, y, z)
		local ok, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b", x, y, z, road, heading, 1)
		if not ok or found ~= true then return nil end
		local rx, ry, rz = xyz(road)
		if (rx - x)^2 + (ry - y)^2 > 44^2 or math.abs(rz - z) > 5 then return nil end
		return { rx, ry, rz }
	end

	local access = { walkable = walkable }

	-- A pavement can be navigable but occupied by a parked car.
	function access.occupied(point)
		local x, y, z = table.unpack(point)
		return probe(x, y, z + 2, x, y, z + 0.25, 19)
	end

	function access.crossing_clear(car, from_side, to_side, forward)
		local name = "ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS"
		local a, ax, ay, az = call(name, "h,v3->v3", car, from_side, forward, 0.45)
		local b, bx, by, bz = call(name, "h,v3->v3", car, to_side, forward, 0.45)
		if not (a and b and ax and ay and az and bx and by and bz) then return nil end
		local blocked = probe(ax, ay, az, bx, by, bz, 19, car)
		return if blocked == nil then nil else not blocked
	end

	-- A road node supplies a local height and direction even where the
	-- pedestrian query can't snap to a pavement. Check one side at a time.
	function access.roadside(x, y, z, side, along)
		local node = road_at(x, y, z)
		if not node then return nil, "no road node" end
		local rx, ry, rz = table.unpack(node)
		local h = buffer.readf32(heading, 0)
		if not (math.abs(h) < 100 and math.abs(rz - z) < 2.5 and math.abs(rx) < 1e6 and math.abs(ry) < 1e6) then
			return nil, "invalid road node"
		end
		-- Several lookups around a short street can all snap to the same node.
		rx, ry = rx - math.sin(h) * along, ry + math.cos(h) * along
		local dx, dy = math.cos(h) * side, math.sin(h) * side
		-- A steep verge, a doorway or a wall at the first point off the road: the
		-- pavement a little farther can still do. Three off-road points a call at most.
		local why, tried = "no road edge", 0
		for offset = 3, 15, 2 do
			if tried >= 3 then break end
			local px, py = rx + dx * offset, ry + dy * offset
			local read, road_surface = call("PATH::IS_POINT_ON_ROAD", "v3->b", px, py, rz)
			if not read or road_surface ~= false then continue end
			tried += 1
			local ok, found = call("MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD", "v3,buf,buf->b",
				px, py, rz + 2.5, height, ground_normal)
			local pz, slope
			if ok and found == true then
				pz, slope = buffer.readf32(height, 0), buffer.readf32(ground_normal, 8)
			elseif probe(px, py, rz + 2.5, px, py, rz - 2, 1) then
				pz, slope = buffer.readf32(impact, 8), buffer.readf32(normal, 8)
			else
				why = "ground unavailable"
				continue
			end
			if not (slope >= 0.85 and math.abs(pz - rz) <= 1.5) then
				why = "uneven ground"
				continue
			end
			local checked, interior = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", px, py, pz)
			if not checked or interior ~= 0 then
				why = "interior"
				continue
			end
			if not clear(rx, ry, rz, px, py, pz) then
				why = "obstructed"
				continue
			end
			return { px, py, pz + 0.5 }
		end
		return nil, why
	end

	function access.exterior(x, y, z)
		local route = road_at(x, y, z)
		if route == nil then return nil end
		local rx, ry, rz = table.unpack(route)
		local dx, dy = x - rx, y - ry
		local length = math.sqrt(dx*dx + dy*dy)
		if length < 1 then dx, dy, length = 1, 0, 1 end
		local nx, ny = -dy / length, dx / length
		for _, t in { 0.68, 0.48 } do
			for _, side in { 0, 4, -4 } do
				local q = walkable(rx + dx*t + nx*side, ry + dy*t + ny*side, rz + (z-rz)*t)
				if q ~= nil and (q[1]-x)^2 + (q[2]-y)^2 <= 36^2 and clear(rx, ry, rz, q[1], q[2], q[3]) then
					return q, route
				end
			end
		end
		return nil
	end

	function access.near(origin, x, y, z)
		local q = walkable(x, y, z)
		if q ~= nil and clear(origin[1], origin[2], origin[3], q[1], q[2], q[3]) then return q end
		return nil
	end
	function access.dog_owner(x, y, z)
		local read, ground = call("MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD", "v3,buf,buf->b",
			x, y, z + 20, height, ground_normal)
		if not read or ground ~= true then return nil end
		local gz = buffer.readf32(height, 0)
		if math.abs(gz - z) > 10 then return nil end
		return access.exterior(x, y, gz) or walkable(x, y, gz, 18)
	end

	function access.dog_spot(origin, seed)
		for _, radius in { 18, 11, 6 } do
			for i = 1, 8 do
				local angle = (i + seed) * math.pi / 4
				local point = access.near(origin, origin[1] + radius * math.cos(angle),
					origin[2] + radius * math.sin(angle), origin[3])
				if point and ambient_site(point[1], point[2])
					and (point[1] - origin[1])^2 + (point[2] - origin[2])^2 >= 4^2 then
					return point
				end
			end
		end
		return nil
	end
	return access
end

return Locations
