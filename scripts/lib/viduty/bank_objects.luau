local BankObjects = {}

local MODELS = {
	safe = {
		"0x351331870B3FB175", -- vise-validate: model-hash (prop_am_safety_box_s_01a)
	},
	vault = {
		"0xDF4269CA6C8976CA", -- vise-validate: model-hash (int_ter2b_vault_door)
		"0x2F6D2CB2A3DAAC33", -- vise-validate: model-hash (des_vaultdoor_001)
		"0xA735FFF4F72D69CF", -- vise-validate: model-hash (prop_am_safety_box_l_01a)
	},
}

local function nonzero(value: any): boolean
	if type(value) == "string" then
		local digits = value:gsub("^0[xX]", "")
		return digits ~= "" and digits:find("[^0]") ~= nil
	end
	return type(value) == "number" and value ~= 0
end

function BankObjects.allow_location(call, hash): boolean
	local checked, blocked = call("MISC::_IS_UNAVAILABLE_CONTENT_LOCATION", "u32->b", hash)
	return checked and blocked == true and call("MISC::_SET_UNAVAILABLE_CONTENT_LOCATION", "u32,b->", hash, false)
end

function BankObjects.restore_location(call, hash): boolean
	return call("MISC::_SET_UNAVAILABLE_CONTENT_LOCATION", "u32,b->", hash, true)
end

local function registered_door(call, entity)
	local read, is_door = call("OBJECT::_IS_PROP_A_DOOR", "h->b", entity)
	if not read or is_door ~= true then return nil end
	local ok, door = call("OBJECT::_GET_DOOR_FROM_ENTITY", "h->u64", entity)
	if ok and nonzero(door) then return door end
	return nil
end

local function matching_object(call, valid, position, point, model, radius, handle)
	if not valid(handle) then return nil end
	local got, asset = call("ENTITY::GET_ENTITY_MODEL", "h->u64", handle)
	local x, y, z = position(handle)
	if got and type(asset) == "string" and string.upper(asset) == string.upper(model) and x ~= nil and y ~= nil and z ~= nil then
		local d = math.sqrt((x - point[1]) ^ 2 + (y - point[2]) ^ 2 + (z - point[3]) ^ 2)
		if d <= radius then return handle, { x, y, z }, d end
	end
	return nil
end

local function find_model(call, valid, position, point, model, radius)
	for _, mission_objects in { false, true } do
		local ok, handle = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h",
			point[1], point[2], point[3], radius, model, 0, mission_objects)
		if ok then
			local entity, at, distance = matching_object(call, valid, position, point, model, radius, handle)
			if entity then return entity, at, distance end
		end
	end
	return nil
end

function BankObjects.find(call, valid, position, point, kind)
	local best, best_model, distance = nil, nil, 12.0
	for _, model in MODELS[kind] do
		local handle, _, d = find_model(call, valid, position, point, model, distance)
		if handle and d < distance then
			best, best_model, distance = handle, model, d
		end
	end
	return best, best_model
end

-- limit: how many entities near the point are looked at (32; a store full of props needs more).
function BankObjects.nearby_doors(call, valid, point, radius, visit, limit)
	local ok, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if not ok or type(set) ~= "number" or set < 0 then return end
	local queried = call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32",
		point[1], point[2], point[3], radius, set, 3)
	if queried then
		local sized, size = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		for index = 0, math.min(if sized and type(size) == "number" then size else 0, limit or 32) - 1 do
			local got, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", index, set)
			if not got then continue end
			local resolved, entity = call("MISC::_GET_OBJECT_FROM_INDEXED_ITEM", "i32->h", item)
			if not resolved or not valid(entity) then continue end
			local door = registered_door(call, entity)
			if door ~= nil then visit(entity, door) end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
end

function BankObjects.entrance(call, valid, position, centre, hash, models, nearby, radius)
	radius = radius or 38.0
	local entries = {}
	local wanted = {}
	for _, name in models or { "prop_am_door_fleeca_01a_l", "prop_am_door_fleeca_01a_r" } do
		local model = string.upper(hash(name))
		local entity, pos = find_model(call, valid, position, centre, model, radius)
		if entity and math.abs(pos[3] - centre[3]) <= 4 then
			table.insert(entries, { entity = entity, point = pos, model = model })
		else
			wanted[model] = true
		end
	end
	if next(wanted) ~= nil then
		local ok, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if ok and type(set) == "number" and set >= 0 then
			local sample = nearby or centre
			if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", sample[1], sample[2], sample[3], 12, set, 3) then
				local sized, size = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
				for i = 0, math.min(if sized and type(size) == "number" then size else 0, 96) - 1 do
					local got, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
					if not got then continue end
					local resolved, entity = call("MISC::_GET_OBJECT_FROM_INDEXED_ITEM", "i32->h", item)
					if not resolved or not valid(entity) then continue end
					local matched, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entity)
					if not matched or type(model) ~= "string" then continue end
					model = string.upper(model)
					if wanted[model] then
						local x, y, z = position(entity)
						if x ~= nil and y ~= nil and z ~= nil and math.abs(z - centre[3]) <= 4
							and (x - centre[1]) ^ 2 + (y - centre[2]) ^ 2 <= radius ^ 2 then
							table.insert(entries, { entity = entity, point = { x, y, z }, model = model })
							wanted[model] = nil
							if next(wanted) == nil then break end
						end
					end
				end
			end
			call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		end
	end
	if #entries == 0 then return nil end
	for _, entry in entries do
		entry.door = registered_door(call, entry.entity)
	end
	local a, b = entries[1].point, if entries[2] then entries[2].point else entries[1].point
	if (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 > 25 or math.abs(a[3] - b[3]) > 1 then
		return nil
	end
	return { doors = entries, point = { (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2 } }
end

function BankObjects.player_damaged_entry(call, valid, entrance, player): boolean
	for _, entry in entrance.doors do
		if valid(entry.entity) then
			local ok, damaged = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", "h,h,b,b->b",
				entry.entity, player, false, false)
			if ok and damaged == true then return true end
		end
	end
	return false
end

function BankObjects.break_entry(call, valid, entrance, preserve: boolean?, clear_leaves: boolean?)
	local cleared = 0
	for _, entry in entrance.doors do
		if not valid(entry.entity) then continue end
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entry.entity)
		if not ok or type(model) ~= "string" or string.upper(model) ~= entry.model then continue end
		local checked, disabled = call("ENTITY::GET_ENTITY_COLLISION_DISABLED", "h->b", entry.entity)
		if not checked or type(disabled) ~= "boolean" then continue end
		if not disabled then
			if not preserve and not clear_leaves then
				call("OBJECT::BREAK_ALL_OBJECT_FRAGMENT_BONES", "h->", entry.entity)
			end
			if call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", entry.entity, false, true, true) then
				entry.changed_collision = true
			end
		end
		local confirmed, clear = call("ENTITY::GET_ENTITY_COLLISION_DISABLED", "h->b", entry.entity)
		if confirmed and clear == true then
			if clear_leaves and not entry.hidden then
				entry.hidden = call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", entry.entity, false)
			end
			cleared += 1
		end
	end
	return cleared > 0 and cleared == #entrance.doors
end

function BankObjects.open_entry(call, entrance, inside, clearance)
	local opened = 0
	for _, entry in entrance.doors do
		if entry.changed_collision then
			local checked, disabled = call("ENTITY::GET_ENTITY_COLLISION_DISABLED", "h->b", entry.entity)
			if checked and disabled == true then
				opened += 1
				continue
			end
		end
		if entry.door == nil then continue end
		local ok, physics = call("OBJECT::DOOR_SYSTEM_GET_IS_PHYSICS_LOADED", "u64->b", entry.door)
		if not ok or physics ~= true then continue end
		local checked, locked = call("OBJECT::_IS_LOCKED_DOOR", "u64->b", entry.door)
		local read, ratio = call("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", entry.door)
		if not checked or type(locked) ~= "boolean" or not read or type(ratio) ~= "number" then continue end
		if not locked and math.abs(ratio) >= (clearance or 0.75) then
			opened += 1
		else
			if entry.original == nil then entry.original = { locked = locked, ratio = ratio } end
			if locked then
				call("OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", entry.door, true, 0, 1, 0)
			end
			if not locked or call("OBJECT::_SET_DOOR_LOCK_STATE", "u64,i32->", entry.door, 0) then
				-- (2026-12-19: was _SET_DOOR_RATIO_AWAY_FROM_POSITION first, signature "u64,f32,b,v3,u8->":
				-- VISE refused it every time (u8 is no signature type), so this open-ratio call,
				-- the one that ran live, always did the work. The away-from-position native
				-- (rva 0x03CD6EB0, "u64,f32,b,v3,i32->" by its 6 cells) has never run: trace its
				-- handler before using it.)
				call("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", entry.door, 1.0, true, 2)
			end
		end
	end
	return opened > 0 and opened == #entrance.doors
end

function BankObjects.entry_clear(call, outside, inside)
	local dx, dy = inside[1] - outside[1], inside[2] - outside[2]
	local span = math.sqrt(dx*dx + dy*dy)
	if span < 0.1 or span > 4 then return nil end
	local hit, point, normal, entity = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
	local ignore = string.rep("\0", 16)
	for _, side in { 0, -0.48, 0.48 } do
		local sx, sy = -dy / span * side, dx / span * side
		local ok, q = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
			"v3,v3,i32,h,i32->i32", outside[1] + sx, outside[2] + sy, math.max(outside[3], inside[3]) + 0.95,
			inside[1] + sx, inside[2] + sy, inside[3] + 0.95, 17, ignore, 7)
		if not ok or type(q) ~= "number" or q <= 0 then return nil end
		buffer.writeu32(hit, 0, 0)
		local ready, state = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->u32",
			q, hit, point, normal, entity, false)
		if not ready or state ~= 2 then return nil end
		if buffer.readu32(hit, 0) == 0 then return true end
	end
	return false
end

function BankObjects.restore_entry(call, entrance)
	local pending = false
	for _, entry in entrance.doors do
		if entry.changed_collision then
			if call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", entry.entity, true, true, true) then
				entry.changed_collision = nil
			else
				pending = true
			end
		end
		if entry.hidden then
			if call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", entry.entity, true) then
				entry.hidden = nil
			else
				pending = true
			end
		end
		local original = entry.original
		if original == nil then continue end
		local ok, loaded = call("OBJECT::DOOR_SYSTEM_GET_IS_PHYSICS_LOADED", "u64->b", entry.door)
		if ok and loaded == true and original.locked then
			call("OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", entry.door, true, 1, 1, 0)
		end
		if ok and loaded == true
			and call("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", entry.door, original.ratio, true, 2)
			and (not original.locked or call("OBJECT::_SET_DOOR_LOCK_STATE", "u64,i32->", entry.door, 1)) then
			entry.original = nil
		else
			pending = true
		end
	end
	return not pending
end

function BankObjects.player_inside(call, player, inside, x, y, z, entrance_open, lobby)
	if lobby ~= nil then
		local found, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", lobby[1], lobby[2], lobby[3])
		if found and type(id) == "number" and id > 0 then
			local checked, current = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", player)
			if checked and current == id then return true end
		end
	end
	local ok, interior = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", inside[1], inside[2], inside[3])
	if ok and type(interior) == "number" and interior > 0 then
		local found, current = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", player)
		return found and current == interior
	end
	return entrance_open == true and (x - inside[1]) ^ 2 + (y - inside[2]) ^ 2 + (z - inside[3]) ^ 2 <= 9
end

function BankObjects.breach(call, valid, position, point, kind)
	local handle, model = BankObjects.find(call, valid, position, point, kind)
	if handle == nil then return nil end
	local door = registered_door(call, handle)
	if door ~= nil then
		local ready, active = call("OBJECT::DOOR_SYSTEM_GET_IS_PHYSICS_LOADED", "u64->b", door)
		if ready and active == true and call("OBJECT::_SET_DOOR_LOCK_STATE", "u64,i32->", door, 0) then
			call("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", door, 1.0, true, 2)
		end
	else
		door = nil
	end
	return { door = door, entity = handle, model = string.upper(model) }
end

function BankObjects.is_open(call, target): boolean
	local checked, disabled = call("ENTITY::GET_ENTITY_COLLISION_DISABLED", "h->b", target.entity)
	if checked and disabled == true then return true end
	if target.door ~= nil then
		local ok, ratio = call("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", target.door)
		return ok and type(ratio) == "number" and math.abs(ratio) >= 0.75
	end
	return false
end

return BankObjects
