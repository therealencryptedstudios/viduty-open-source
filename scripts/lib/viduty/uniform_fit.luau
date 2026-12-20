local Uniform = {}

local GROUPS = {
	{ key = "top", tags = { "shirts", "tshirts", "tanktops", "sweatshirts", "hoodies", "jackets", "coats", "vests", "gilets" } },
	{ key = "legs", tags = { "pants", "shorts", "skirts" } },
	{ key = "shoes", tags = { "boots", "shoes", "socks" } },
	{ key = "headwear", tags = { "hats", "helmets" } },
	{ key = "equipment", tags = { "armorarm", "armorleg", "armortorso", "belts", "holsters", "gloves" } },
	{ key = "suit", tags = { "fullbody", "dress", "costume", "swimsuit" } },
}
local PREFIXES = { "", "alt", "proxy" }
local MAX_ITEMS = 96
local NIL_PAIR = "0x0000000000000000"

local function joaat(key)
	local hash = 0
	for i = 1, #key do
		hash = bit32.band(hash + string.byte(key, i), 0xFFFFFFFF)
		hash = bit32.band(hash + bit32.lshift(hash, 10), 0xFFFFFFFF)
		hash = bit32.bxor(hash, bit32.rshift(hash, 6))
	end
	hash = bit32.band(hash + bit32.lshift(hash, 3), 0xFFFFFFFF)
	hash = bit32.bxor(hash, bit32.rshift(hash, 11))
	return bit32.band(hash + bit32.lshift(hash, 15), 0xFFFFFFFF)
end

for _, group in GROUPS do
	group.hashes = {}
	for _, tag in group.tags do
		for _, prefix in PREFIXES do
			table.insert(group.hashes, joaat(prefix .. tag))
		end
	end
end

local function read(call, coll)
	local items = {}
	for i = 0, MAX_ITEMS do
		local ok, pair = call("VISE::_GET_OUTFIT_COLLECTION_ITEM", "i32,i32->u64", coll, i)
		if not ok then return nil end
		if pair == nil or pair == NIL_PAIR then return items end
		if type(pair) ~= "string" or #pair ~= 18 then return nil end
		table.insert(items, "0x" .. string.upper(string.sub(pair, 3)))
	end
	return nil
end

local function item_keys(items)
	local result = {}
	for _, pair in items do
		result[string.sub(pair, 11)] = true
	end
	return result
end

local function request(call)
	local ok, coll = call("MISC::_REQUEST_OUTFIT_COLLECTION", "->i32")
	if ok and type(coll) == "number" and bit32.band(coll, 0xFFFF) ~= 0xFFFF then return coll end
	return nil
end

local function insert(call, coll, pair)
	local ok, inserted = call("MISC::_INSERT_OUTFIT_COLLECTION_ITEM", "i32,u64->b", coll, pair)
	return ok and inserted == true
end

local function strip(call, coll, hashes)
	for _, hash in hashes do
		if not call("MISC::_REMOVE_OUTFIT_COLLECTION_ITEMS_WITH_TAG", "i32,u32->b", coll, hash) then
			return false
		end
	end
	return true
end

function Uniform.build(call, donor, player, overlay)
	local temporary = {}
	local function collection()
		local handle = request(call)
		if handle ~= nil then table.insert(temporary, handle) end
		return handle
	end
	local function finish(result, evidence)
		for _, handle in temporary do
			if handle ~= result then call("MISC::_RELEASE_OUTFIT_COLLECTION", "i32->", handle) end
		end
		return result, evidence
	end

	local donorItems = read(call, donor)
	if donorItems == nil or #donorItems == 0 then return nil end
	local filtered, dressed = collection(), collection()
	if filtered == nil or dressed == nil then return finish(nil) end
	for _, pair in donorItems do
		if not insert(call, filtered, pair) then return finish(nil) end
	end

	local ok, copied = call("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,i32->b", player, dressed)
	if not ok or copied ~= true then return finish(nil) end
	local original = read(call, dressed)
	local left = read(call, filtered)
	if original == nil or left == nil or #original == 0 then return finish(nil) end

	local clothes, evidence, remove = {}, {}, {}
	for _, group in GROUPS do
		if not strip(call, filtered, group.hashes) then return finish(nil) end
		local after = read(call, filtered)
		if after == nil then return finish(nil) end
		local remaining = item_keys(after)
		local removed = {}
		for _, pair in left do
			if not remaining[string.sub(pair, 11)] then
				table.insert(removed, pair)
				table.insert(clothes, pair)
			end
		end
		left = after
		if #removed > 0 then
			evidence[group.key] = removed
			table.insert(remove, group.hashes)
		end
	end

	if overlay then
		if #clothes == 0 then return finish(nil) end
	elseif evidence.suit == nil and (evidence.top == nil or evidence.legs == nil) then
		return finish(nil)
	end
	-- Cover existing one-piece clothes before putting on separate uniform garments.
	if not overlay and evidence.top ~= nil and evidence.legs ~= nil and evidence.suit == nil then
		table.insert(remove, GROUPS[#GROUPS].hashes)
	end

	for _, hashes in remove do
		if not strip(call, dressed, hashes) then return finish(nil) end
	end
	local retained = read(call, dressed)
	if retained == nil or #retained < math.ceil(#original * 2 / 3) then
		return finish(nil)
	end
	for _, pair in clothes do
		if not insert(call, dressed, pair) then return finish(nil) end
	end
	evidence.appearance = retained
	return finish(dressed, evidence)
end

function Uniform.matches(call, ped, evidence)
	local coll = request(call)
	if coll == nil then return false end
	local ok, copied = call("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,i32->b", ped, coll)
	local items = if ok and copied == true then read(call, coll) else nil
	call("MISC::_RELEASE_OUTFIT_COLLECTION", "i32->", coll)
	if items == nil then return false end
	local equipped = item_keys(items)
	for key, group in evidence do
		local found = 0
		for _, pair in group do
			if equipped[string.sub(pair, 11)] then found += 1 end
		end
		if key == "appearance" then
			if found < math.ceil(#group * 0.8) then return false end
		elseif found == 0 then
			return false
		end
	end
	return true
end

return Uniform
