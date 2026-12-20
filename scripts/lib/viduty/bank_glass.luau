local BankGlass = {}

local DOWNTOWN_PANE = "viduty_dn20_fleeca_glass"

local MATERIALS = {
	"GLASS_CLEAR", "GLASS_OPAQUE", "GLASS_COVERED",
	"GLASS_TEMPERED_CLEAR", "GLASS_TEMPERED_OPAQUE",
	"GLASS_BULLETPROOF_CLEAR", "GLASS_BULLETPROOF_OPAQUE",
}

local function near(point, x, y, z, radius)
	return math.abs(z - point[3]) <= 9 and (x - point[1]) ^ 2 + (y - point[2]) ^ 2 <= radius ^ 2
end

function BankGlass.new(call, log, vise)
	local melee_action = vise.joaat("input_melee_attack")
	local pane_model = vise.mm3_64(DOWNTOWN_PANE)
	local materials = {}
	for _, name in MATERIALS do
		materials[vise.joaat(name)] = true
		materials[vise.joaat(string.lower(name))] = true
	end
	local hit, coords, normal, material, entity_out =
		buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
	local active_site, last_entity
	local last_attempt = -math.huge
	local reported_static = {}

	return function(player, site, px, py, pz, tick)
		if site ~= active_site then
			active_site, last_entity, last_attempt, reported_static = site, nil, -math.huge, {}
		end
		if site == nil or not near(site.centre, px, py, pz, 53) then return end
		local fired, shooting = call("PED::IS_PED_SHOOTING", "h->b", player)
		shooting = fired and shooting == true
		if shooting and tick - last_attempt < 3 then return end
		if not shooting then
			local checked, melee = call("PAD::IS_CONTROL_JUST_PRESSED", "i32,u32->b", 0, melee_action)
			if not checked or melee ~= true then return end
		end
		last_attempt = tick

		local rotated, pitch, _, yaw = call("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", 2)
		if not rotated or type(pitch) ~= "number" or type(yaw) ~= "number" then return end
		local dx, dy, dz = -math.sin(yaw) * math.cos(pitch), math.cos(yaw) * math.cos(pitch), math.sin(pitch)
		local x, y, z = px, py, pz + 1
		if shooting then
			local ok, cx, cy, cz = call("CAMERA::GET_GAMEPLAY_CAM_COORD", "->v3")
			if not ok or type(cx) ~= "number" or type(cy) ~= "number" or type(cz) ~= "number" then return end
			x, y, z = cx, cy, cz
		end
		local range = if shooting then 33 else 2.4
		local cast, probe = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
			"v3,v3,i32,h,i32->i32", x, y, z, x + dx * range, y + dy * range, z + dz * range, -1, player, 0)
		if not cast or type(probe) ~= "number" or probe <= 0 then return end

		buffer.writeu32(hit, 0, 0)
		buffer.writeu32(material, 0, 0)
		buffer.fill(entity_out, 0, 0)
		local ready, status = call("SHAPETEST::GET_SHAPE_TEST_RESULT_INCLUDING_MATERIAL",
			"i32,buf,buf,buf,buf,buf->u32", probe, hit, coords, normal, material, entity_out)
		if not ready or status ~= 2 or buffer.readu32(hit, 0) == 0 then return end
		local is_glass = materials[buffer.readu32(material, 0)]
		local hx, hy, hz = buffer.readf32(coords, 0), buffer.readf32(coords, 4), buffer.readf32(coords, 8)
		if not near(site.centre, hx, hy, hz, 47)
			or (hx - px) ^ 2 + (hy - py) ^ 2 + (hz - pz) ^ 2 > (if shooting then 30 ^ 2 else 3 ^ 2) then return end
		local entity = buffer.readstring(entity_out, 0, 16)
		if not vise.native.handle_valid(entity)
			and hx >= -720.41 and hx <= -720.28 and hz >= 3.04 and hz <= 4.16
			and ((hy >= -173.76 and hy <= -170.43) or (hy >= -169.46 and hy <= -166.12)) then
			local found, pane = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h",
				-720.375, -167.787, 3.35, 0.3, pane_model, 0, false)
			if found and vise.native.handle_valid(pane) then entity = pane end
		end
		if not vise.native.handle_valid(entity) then
			if is_glass and (reported_static.count or 0) < 12 then
				local cell = string.format("%d/%d/%d", math.floor(hx), math.floor(hy), math.floor(hz))
				if not reported_static[cell] then
					reported_static[cell] = true
					reported_static.count = (reported_static.count or 0) + 1
					log(string.format("Fleeca glass: baked impact at %.2f, %.2f, %.2f (material %08X)",
						hx, hy, hz, buffer.readu32(material, 0)))
				end
			end
			return
		end
		local typed, kind = call("ENTITY::GET_ENTITY_TYPE", "h->i32", entity)
		if not typed or kind ~= 3 then return end
		local matched, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entity)
		if matched and type(model) == "string" and string.lower(model) == string.lower(pane_model) then
			if entity == last_entity then return end
			call("PHYSICS::BREAK_ENTITY_GLASS", "h,v3,f32,v3,u64,i32,b->",
				entity, hx, hy, hz, 0.5, dx, dy, dz, 0, 0, false)
			if not call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", entity, false, true, true) then return end
			if not call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", entity, false) then
				call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", entity, true, true, true)
				return
			end
			last_entity = entity
			log(string.format("Downtown Fleeca pane opened at %.2f, %.2f, %.2f", hx, hy, hz))
			return
		end
		if not is_glass then return end
		if call("PHYSICS::BREAK_ENTITY_GLASS", "h,v3,f32,v3,u64,i32,b->",
			entity, hx, hy, hz, 0.5, dx, dy, dz, 0, 0, false) and last_entity ~= entity then
			last_entity = entity
			log(string.format("Fleeca glass: break requested at %.2f, %.2f, %.2f", hx, hy, hz))
		end
		return entity
	end
end

return BankGlass
