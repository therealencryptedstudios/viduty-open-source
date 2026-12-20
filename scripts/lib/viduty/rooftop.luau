local Rooftop = {}

local function surface(call, x, y, z)
	local height, normal = buffer.create(4), buffer.create(16)
	local ok, found = call("MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD", "v3,buf,buf->b", x, y, z + 42, height, normal)
	if not ok or found ~= true or buffer.readf32(normal, 8) < 0.85 then return nil end
	local roof = buffer.readf32(height, 0)
	return if roof > z + 4 and roof < z + 34 then roof else nil
end

function Rooftop.probe(call, centre, sides)
	for _, offset in sides do
		local x, y, z = centre[1] + offset[1], centre[2] + offset[2], centre[3]
		local a, b, c = surface(call, x, y, z), surface(call, x + 1.5, y, z), surface(call, x, y + 1.5, z)
		if a ~= nil and b ~= nil and c ~= nil and math.abs(a - b) < 0.25 and math.abs(a - c) < 0.25 then
			local ok, loaded = call("ENTITY::HAS_COLLISION_LOADED_AROUND_POSITION", "v3->b", x, y, a)
			if ok and loaded == true then return { x, y, a + 0.3 } end
		end
	end
	return nil
end

function Rooftop.equip(call, ped): boolean
	-- Collection and loadout used together by the build's emergentsnipertarget program.
	call("WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED", "h,u32,u32->", ped, 0xAFEF2A99, 0x066532DD)
	local ok, weapon = call("WEAPON::GET_BEST_PED_WEAPON", "h,b,b->u32", ped, false, false)
	if ok and type(weapon) == "number" then
		local checked, sniper = call("WEAPON::_IS_WEAPON_SNIPER", "u32->b", weapon)
		if checked and sniper then
			call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, weapon, true, 0, false, false, 4)
			return true
		end
	end
	return false
end

return Rooftop
