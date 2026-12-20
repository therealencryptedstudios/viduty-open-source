local Equipment = {}

Equipment.labels = {
	equipment = "Duty equipment",
	vehicle_chooser = "Patrol vehicles",
	special_vehicles = "Special police vehicles",
	uniform_chooser = "Police uniforms",
	gear_chooser = "Police gear",
}

Equipment.special = {
	{ id = "riot", name = "Brute Police Riot", model = "0x0BB9FDEFC4BDE3DB" }, -- vise-validate: model-hash
	{ id = "suv", name = "Marked Montagne response SUV", model = "0xAB8A9425D879B1C4", preset = 0x38332F67 }, -- vise-validate: model-hash
	{ id = "unmarked", name = "Unmarked Lowline", model = "0xE72C86983FEF4C16" }, -- vise-validate: model-hash
}

function Equipment.find_special(id)
	for _, car in Equipment.special do
		if car.id == id then return car end
	end
	return nil
end

Equipment.gear = {
	{ id = "handheld_radar", name = "Handheld radar gun" },
	{ id = "pistol", name = "Klose K17 service pistol", weapon = 0x5875B5DC, supply = 0xADBC0C67, ammo = true },
	{ id = "shocker", name = "Coil Shocker", weapon = 0xF591E1D5, ammo = true },
	{ id = "baton", name = "Baton", weapon = 0x304358ED },
	{ id = "flashlight", name = "Flashlight", weapon = 0xEBA4BBDE },
	{ id = "shotgun", name = "Shrewsbury Drifter", weapon = 0x3A7F4DE1, ammo = true },
	{ id = "carbine", name = "Duke 556", weapon = 0x298D4E30, ammo = true },
	{ id = "sidearm_es9", name = "Girardi ES9 pistol", weapon = 0x362C337E, ammo = true },
	{ id = "smg_vf5", name = "Vom Feuer VF5", weapon = 0x9B877501, ammo = true },
	{ id = "shotgun_gorse", name = "Fortune & Son Gorse 425", weapon = 0x73C0E6BD, ammo = true },
	{ id = "binoculars", name = "Binoculars", weapon = 0x9B1C613C },
	{ id = "armour", name = "Body armour" },
}

function Equipment.owns_weapon(call, ped, weapon)
	local checked, owned = call("WEAPON::HAS_PED_GOT_WEAPON", "h,u32,i32,b->b", ped, weapon, 0, false)
	if checked and owned == true then return true, true end
	local checked_carry, carrying = call("WEAPON::IS_PED_CARRYING_WEAPON", "h,u32->b", ped, weapon)
	return checked or checked_carry, checked_carry and carrying == true
end

function Equipment.weapon_selection(call, ped, output)
	local checked_selected, selected = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped)
	local checked_current, armed = call("WEAPON::GET_CURRENT_PED_WEAPON", "h,buf,i32,b->b", ped, output, 0, false)
	return if checked_selected then selected else nil,
		if checked_current and armed == true then buffer.readu32(output, 0) else nil,
		checked_current
end

local carried_points = { 2, 3, 9, 10 }
local hidden = {}
local hidden_ped
local point_output = buffer.create(8)

local function weapon_at(call, ped, point)
	buffer.fill(point_output, 0, 0)
	local ok, found = call("WEAPON::GET_CURRENT_PED_WEAPON", "h,buf,i32,b->b", ped, point_output, point, false)
	return ok, if ok and found == true then buffer.readu32(point_output, 0) else nil
end

function Equipment.carried_weapons(call, ped)
	local weapons = {}
	for _, point in carried_points do
		local _, weapon = weapon_at(call, ped, point)
		if weapon ~= nil and (hidden_ped ~= ped or hidden[point] ~= weapon) then
			weapons[weapon] = true
		end
	end
	return weapons
end

function Equipment.hide_carried_weapon(call, ped, weapon)
	if hidden_ped ~= ped then table.clear(hidden); hidden_ped = ped end
	local stowed = false
	for _, point in carried_points do
		local _, current = weapon_at(call, ped, point)
		if current == weapon and call("WEAPON::_SET_PED_WEAPON_ATTACH_POINT_VISIBILITY", "h,i32,b->", ped, point, false) then
			hidden[point] = weapon
			stowed = true
		end
	end
	return stowed
end

function Equipment.restore_carried_weapons(call, ped, all)
	if hidden_ped ~= ped or next(hidden) == nil then return end
	for point, weapon in hidden do
		local checked, current = weapon_at(call, ped, point)
		if all or (checked and current ~= nil and current ~= weapon) then
			if call("WEAPON::_SET_PED_WEAPON_ATTACH_POINT_VISIBILITY", "h,i32,b->", ped, point, true) then
				hidden[point] = nil
			end
		end
	end
end

local ammo_points = { 0, 2, 3, 9, 10 }
function Equipment.read_weapon_ammo(call, ped, weapon)
	local guid = buffer.create(16)
	local loaded = buffer.create(8)
	for _, point in ammo_points do
		local _, current = weapon_at(call, ped, point)
		if current == weapon then
			local checked, found = call("WEAPON::GET_PED_WEAPON_GUID_AT_ATTACH_POINT", "h,buf,i32,b->b",
				ped, guid, point, false)
			if checked and found == true then
				local ok, read = call("WEAPON::GET_AMMO_IN_CLIP_BY_INVENTORY_UID", "h,buf,buf->b", ped, loaded, guid)
				if ok and read == true then
					local counted, ammo = call("WEAPON::_GET_AMMO_COUNT_FOR_PED_WEAPON_GUID", "h,buf->i32", ped, guid)
					return buffer.readi32(loaded, 0), if counted and type(ammo) == "number" and ammo >= 0 then ammo else nil, guid
				end
			end
		end
	end
	return nil, nil, nil
end

function Equipment.keep_stowed_hidden(call, ped, weapon)
	Equipment.hide_carried_weapon(call, ped, weapon)
end

function Equipment.reveal_carried_weapon(call, ped, weapon)
	if hidden_ped ~= ped then return end
	for point, current in hidden do
		if current == weapon and call("WEAPON::_SET_PED_WEAPON_ATTACH_POINT_VISIBILITY", "h,i32,b->", ped, point, true) then
			hidden[point] = nil
		end
	end
end

function Equipment.find_gear(id)
	for _, item in Equipment.gear do
		if item.id == id then return item end
	end
	return nil
end

function Equipment.rows(page, agencies)
	local rows = {}
	if page == "equipment" then
		for _, menu in { "vehicle_chooser", "uniform_chooser", "gear_chooser" } do
			table.insert(rows, { key = "equipment_page", kind = menu, words = Equipment.labels[menu] })
		end
	elseif page == "vehicle_chooser" then
		table.insert(rows, { key = "equipment_page", kind = "special_vehicles", words = Equipment.labels.special_vehicles })
		table.insert(rows, { key = "equipment_pick", kind = "vehicle", words = "My agency's patrol car" })
		for _, agency in agencies do
			for i, car in agency.cars do
				table.insert(rows, { key = "equipment_pick", kind = "vehicle", agency = agency.key,
					index = i, words = car.name .. " | " .. agency.short })
			end
		end
	elseif page == "special_vehicles" then
		for _, car in Equipment.special do
			table.insert(rows, { key = "equipment_pick", kind = "vehicle", id = car.id, words = car.name })
		end
	elseif page == "uniform_chooser" then
		table.insert(rows, { key = "equipment_pick", kind = "uniform", words = "My agency's uniform" })
		for _, agency in agencies do
			table.insert(rows, { key = "equipment_pick", kind = "uniform", agency = agency.key, words = agency.short })
		end
	elseif page == "gear_chooser" then
		for _, item in Equipment.gear do
			table.insert(rows, { key = "equipment_pick", kind = "gear", id = item.id, words = item.name })
		end
	end
	table.insert(rows, { key = "back", words = "Back" })
	return rows
end

return Equipment
