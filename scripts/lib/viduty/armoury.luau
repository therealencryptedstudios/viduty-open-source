local Book = require("viduty/recordbook")
local Equipment = require("viduty/equipment")

local Armoury = {}
Armoury.ranks = {
	{ name = "Patrol Officer", points = 0 },
	{ name = "Senior Officer", points = 15 },
	{ name = "Sergeant", points = 40 },
}

local stock = {
	{ id = "pistol", price = 350, rank = 1 },
	{ id = "baton", price = 75, rank = 1 },
	{ id = "flashlight", price = 50, rank = 1 },
	{ id = "binoculars", price = 125, rank = 1 },
	{ id = "shocker", price = 600, rank = 2 },
	{ id = "sidearm_es9", price = 500, rank = 2 },
	{ id = "shotgun", price = 900, rank = 2 },
	{ id = "shotgun_gorse", price = 1200, rank = 3 },
	{ id = "smg_vf5", price = 1400, rank = 3 },
	{ id = "carbine", price = 1600, rank = 3 },
}

function Armoury.rank()
	local function points(counts)
		if counts == nil then return 0 end
		return (counts.stops or 0) + 2 * (counts.booked or 0) + 3 * (counts.closed or 0)
	end
	local xp = points(Book.career)
	if Book.shift ~= nil and Book.shift.ended == nil then
		xp += points(Book.shift)
	end
	local index = 1
	for i, rank in Armoury.ranks do
		if xp < rank.points then break end
		index = i
	end
	return index, xp
end

-- Buying (devboard "Armoury: make buying work", 2026-12-15): from the game's own wallet
-- through VISE's natives, no handler of our own. VISE::_ADD_CASH "u32,i64->i64" (official
-- VISE, PR #191) reads the wallet with 0 and takes the price with a negative amount.
-- VISE::_GIVE_ITEM_TO_PED "h,u32,i32,i32->i32" (ped, item, count, fit; newer VISE) puts the
-- weapon in the inventory; fit 0 = only if its carry slot has room, so it never swaps out a
-- weapon you carry. Its give is queued: the shop checks the inventory on the next ticks and
-- only then takes the money (Armoury.settle), so a give that never lands costs nothing.
-- (The weapon-collection give lands on nobody from a VISE script, seen live 2026-12-15.)
-- The price comes from the wallet when it holds enough, else by card from the bank (live
-- 15 Dec: the save's wallet was $0).
local WALLET, BANK = 0x96F2DE61, 0x545AA73A -- PATHSET_PLAYER_CURRENCY, _BANK
local FIT_ROOM = 0
Armoury.WAIT_S = 6 -- seconds the inventory has to show the bought weapon

local function balance(call, bucket: number): number?
	local ok, cash = call("VISE::_ADD_CASH", "u32,i64->i64", bucket, 0)
	if ok and type(cash) == "number" and cash >= 0 then
		return cash
	end
	return nil
end

-- The wallet and the bank (nil: unreadable).
function Armoury.cash(call): (number?, number?)
	return balance(call, WALLET), balance(call, BANK)
end

-- Where the price would come from: "wallet", "bank" or nil (not enough in either).
local function source(call, price: number): (string?, number?)
	local wallet, bank = Armoury.cash(call)
	if wallet ~= nil and wallet >= price then
		return "wallet", wallet
	elseif bank ~= nil and bank >= price then
		return "bank", bank
	end
	return nil, nil
end

-- Starts a purchase: "given" (the give is queued: settle it on the next ticks) or one of the
-- locker's result words (owned, funds, refused, unavailable): nothing was charged.
function Armoury.start(call, me: string, item: { weapon: number, price: number }): string
	local _, owned = Equipment.owns_weapon(call, me, item.weapon)
	if owned then
		return "owned"
	end
	local wallet, bank = Armoury.cash(call)
	if wallet == nil and bank == nil then
		return "unavailable"
	end
	if source(call, item.price) == nil then
		return "funds"
	end
	local ok_give, given = call("VISE::_GIVE_ITEM_TO_PED", "h,u32,i32,i32->i32", me, item.weapon, 1, FIT_ROOM)
	if not ok_give then
		return "unavailable" -- a VISE without the give native
	end
	if given ~= 1 then
		return "refused"
	end
	return "given"
end

-- A queued purchase, each tick: nil while the weapon hasn't shown up yet; "bought" (and
-- "wallet" or "bank": where the price came from) once it is in the inventory and paid for;
-- "settlement" when it arrived but neither could take the price.
function Armoury.settle(call, me: string, item: { weapon: number, price: number }): (string?, string?)
	local checked, owned = Equipment.owns_weapon(call, me, item.weapon)
	if not checked or not owned then
		return nil, nil
	end
	local from, before = source(call, item.price)
	if from == nil or before == nil then
		return "settlement", nil
	end
	local ok_pay, left = call("VISE::_ADD_CASH", "u32,i64->i64", if from == "bank" then BANK else WALLET, -item.price)
	if not ok_pay or type(left) ~= "number" or left < 0 or left > before - item.price then
		return "settlement", nil
	end
	return "bought", from
end

function Armoury.catalogue()
	local result = {}
	for _, entry in stock do
		local item = Equipment.find_gear(entry.id)
		if item and item.weapon then
			table.insert(result, { id = entry.id, name = item.name, weapon = item.weapon, price = entry.price, rank = entry.rank })
		end
	end
	return result
end

return Armoury
