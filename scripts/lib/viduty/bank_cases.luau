local Cases = {}

local DYE_DAMAGE_PACK = 0x7A0FACD1
Cases.DYE_MINUTES = 7 * 24 * 60

function Cases.stain(call, ped)
	return call("PED::APPLY_PED_DAMAGE_PACK", "h,u32,f32,f32->", ped, DYE_DAMAGE_PACK, 0.0, 1.0)
end

function Cases.expire_stains(call, stains, minute)
	if minute == nil then return end
	for ped, expires in stains do
		if minute >= expires then
			local ok, exists = call("ENTITY::DOES_ENTITY_EXIST", "h->b", ped)
			if ok and (not exists or call("PED::_CLEAR_PED_SPECIFIC_DAMAGE_PACK", "h,u32,b->", ped, DYE_DAMAGE_PACK, false)) then
				stains[ped] = nil
			end
		end
	end
end

function Cases.pack(x, y, z, metres)
	return { x = x, y = y, z = z, distance = metres }
end

function Cases.pack_outcome(pack, x, y, z, has_jammer)
	local dx, dy, dz = x - pack.x, y - pack.y, z - pack.z
	if dx * dx + dy * dy + dz * dz < pack.distance * pack.distance then
		return nil
	end
	return if has_jammer() then "jammed" else "burst"
end

function Cases.has_jammer(call, ped, item)
	local ok, inventory = call("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", ped)
	if not ok or type(inventory) ~= "number" or inventory <= 0 then return false end
	local found, quantity = call("INVENTORY::_INVENTORY_GET_ITEM_QUANTITY_WITH_ITEMID", "i32,u32,b->u64", inventory, item, false)
	if not found then return false end
	if type(quantity) == "string" then
		quantity = tonumber(quantity:gsub("^0[xX]", ""):gsub("^0+", ""), 16)
	end
	return type(quantity) == "number" and quantity > 0 and quantity <= 0x7FFFFFFF
end

function Cases.minute(call)
	local values = {}
	for i, field in { "CLOCK::GET_CLOCK_YEAR", "CLOCK::GET_CLOCK_MONTH", "CLOCK::GET_CLOCK_DAY_OF_MONTH", "CLOCK::GET_CLOCK_HOURS", "CLOCK::GET_CLOCK_MINUTES" } do
		local ok, value = call(field, "->i32")
		if not ok or type(value) ~= "number" then return nil end
		values[i] = value
	end
	local year, month, day, hour, minute = table.unpack(values)
	if month < 0 or month > 11 or day < 1 or day > 31 then return nil end
	local lengths = { 31, if year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0) then 29 else 28,
		31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
	local prev = year - 1
	local days = 365 * prev + prev // 4 - prev // 100 + prev // 400
	for i = 1, month do days += lengths[i] end
	return ((days + day - 1) * 24 + hour) * 60 + minute
end

function Cases.marked(case, minute)
	return type(case.dye_until) == "number" and (minute == nil or minute < case.dye_until)
end

function Cases.save(storage, case)
	local queue = storage.get("bank_fugitives") or {}
	for _, old in queue do
		if old.id == case.id then return end
	end
	table.insert(queue, case)
	storage.set("bank_fugitives", queue)
end

function Cases.next(storage, minute)
	local queue = storage.get("bank_fugitives") or {}
	for _, case in queue do
		if minute ~= nil and minute >= case.seen_after then return case end
	end
	return nil
end

function Cases.resolve(storage, id)
	local queue = storage.get("bank_fugitives") or {}
	for i = #queue, 1, -1 do
		if queue[i].id == id then table.remove(queue, i) end
	end
	if #queue > 0 then storage.set("bank_fugitives", queue) else storage.remove("bank_fugitives") end
end

return Cases
