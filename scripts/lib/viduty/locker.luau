-- viDuty: a police station's locker room (require("viduty/locker");
-- Locker.new(ctx)), run by the duty part. The "Locker room" prompt at every
-- station (lib/viduty/stations.luau; map.luau makes the prompts) opens it:
-- your shift starts and ends here. Drawn as the radio panel is
-- (lib/viduty/radiopanel.luau, D-pad up / down, right chooses, left goes
-- back), or the game's list when the panel can't be drawn.
--
-- Off duty: Start shift (the station's agency), and the uniform and patrol
-- car you want for it. On duty: End shift, a new uniform or patrol car now,
-- and your gear (lib/viduty/equipment.luau's, handed out by agency.luau).
-- Choices are kept with the duty kit's own (storage equipment_uniform /
-- equipment_vehicle in the duty part): off duty they're kept for the shift,
-- on duty they go to agency.luau as police.equipment_pick and happen now.
--
-- Events out: police.station_shift {station, agency} then police.duty_set
-- {on = true, by = "locker"} (Start shift); police.duty_set {on = false, by
-- = "locker"} (End shift); police.equipment_pick {kind, agency?, index?, id?};
-- police.list {open, by = "locker"} (the other parts hold their lists and
-- the radio panel while it's up); police.line {text}.

local Stations = require("viduty/stations")
local Agencies = require("viduty/agencies")
local Equipment = require("viduty/equipment")
local Armoury = require("viduty/armoury")
local RadioPanel = require("viduty/radiopanel")
local ListMenu = require("viduty/listmenu")

local Locker = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
type Row = { key: string, words: string, off: boolean?, [string]: any }

local AWAY_M = 30 -- this far from the station: the locker room closes
local CHECK_TICKS = 30 -- how often that's checked
local LIST_GAP = 6 -- ticks between the game's list closing and its next page

-- ctx.menu: a stand-in for the panel (tools/viduty_locker_check.luau).
function Locker.new(ctx: { call: Call, log: (string) -> (), vise: any, menu: any?, stored_weapons: (() -> any)? })
	local call, vise = ctx.call, ctx.vise
	local function log(m: string)
		ctx.log("locker: " .. m)
	end
	local function line(text: string)
		vise.events.emit("police.line", { text = text })
	end
	local panel = ctx.menu or RadioPanel.new({ call = call, log = ctx.log, vise = vise })
	local list = ListMenu.new({ call = call, log = ctx.log, vise = vise, by = "locker" })
	local menu: any = panel
	local station: Stations.Station? = nil
	local page = "main"
	local on_duty = false
	local up = false -- the locker room is open (a page may be on its way on the game's list)
	local want: { page: string, row: number?, wait: number }? = nil -- the game's list: the next page
	local ticks = 0
	local weapon_output = buffer.create(8)
	local buying: any = nil
	local order: any = nil
	local results = {
		bought = "Added to your inventory. Select Equip in Weapon Locker.",
		owned = "Already in your inventory. No charge.",
		funds = "Not enough money in your wallet or bank. No charge.",
		refused = "No free slot for it: put a weapon in the Weapon Locker first. No charge.",
		unavailable = "The armoury can't reach your wallet or inventory right now (it needs a newer VISE). No charge.",
		unconfirmed = "Inventory did not confirm delivery. No charge.",
		settlement = "The weapon arrived, but the wallet could not confirm payment.",
		busy = "A purchase is already in progress. No charge.",
	}
	local function bought(item: any, status: string, from: string?)
		local message = item.name .. ": " .. (results[status] or "Unknown purchase result.")
		if from == "bank" then
			message ..= " Paid by card from your bank."
		end
		log(string.format("armoury: %s for $%d: %s%s", item.name, item.price, status, if from then " (" .. from .. ")" else ""))
		line(message)
	end

	local function storage(key: string): any
		return vise.storage.get(key)
	end

	local function station_agency(): Agencies.Agency
		local s = station :: Stations.Station
		return Agencies.get(s.agency) or Agencies.LIST[1]
	end
	-- Whose kit "your agency's" is: on duty this shift's, off duty the station's.
	local function own_agency(): Agencies.Agency
		if on_duty then
			local key = storage("agency")
			local a = if type(key) == "string" then Agencies.get(key) else nil
			if a ~= nil then
				return a
			end
		end
		return station_agency()
	end

	local function uniform_name(): string
		local key = storage("equipment_uniform")
		local a = if type(key) == "string" then Agencies.get(key) else nil
		return (a or own_agency()).short
	end
	local function car_name(): string
		local v = storage("equipment_vehicle")
		if type(v) == "table" and type(v.id) == "string" then
			local car = Equipment.find_special(v.id)
			if car ~= nil then
				return car.name
			end
		elseif type(v) == "table" and type(v.agency) == "string" then
			local a = Agencies.get(v.agency)
			local car = if a ~= nil and type(v.index) == "number" then a.cars[v.index] else nil
			if a ~= nil and car ~= nil then
				return car.name .. " | " .. a.short
			end
		end
		local a = own_agency()
		return a.car.name .. " | " .. a.short
	end

	local function rows_for(which: string): { Row }
		local rows: { Row } = {}
		local home = station_agency()
		local stored = if ctx.stored_weapons and (which == "gear" or which == "armoury") then ctx.stored_weapons() or {} else {}
		if which == "main" then
			if on_duty then
				table.insert(rows, { key = "end", words = "End shift" })
			else
				table.insert(rows, { key = "start", words = "Start shift: " .. home.short })
			end
			table.insert(rows, { key = "page", page = "uniform", words = "Uniform: " .. uniform_name() })
			table.insert(rows, { key = "page", page = "car", words = "Patrol car: " .. car_name() })
			if on_duty then
				table.insert(rows, { key = "page", page = "gear", words = "Weapon Locker" })
				table.insert(rows, { key = "page", page = "ammo", words = "Refill Ammo" })
				-- Paid from the game's wallet (Armoury.buy, 2026-12-15).
				table.insert(rows, { key = "page", page = "armoury", words = "Armoury shop" })
				table.insert(rows, { key = "pick", kind = "gear", id = "armour", words = "Replenish body armour" })
			end
			table.insert(rows, { key = "close", words = "Leave" })
			return rows
		elseif which == "uniform" then
			table.insert(rows, { key = "pick", kind = "uniform", agency = home.key, words = home.short .. " (this station)" })
			for _, a in Agencies.LIST do
				if a.key ~= home.key then
					table.insert(rows, { key = "pick", kind = "uniform", agency = a.key, words = a.short })
				end
			end
		elseif which == "car" then
			for i, car in home.cars do
				table.insert(rows, { key = "pick", kind = "vehicle", agency = home.key, index = i, words = car.name .. " | " .. home.short })
			end
			for _, car in Equipment.special do
				table.insert(rows, { key = "pick", kind = "vehicle", id = car.id, words = car.name })
			end
			for _, a in Agencies.LIST do
				if a.key ~= home.key then
					for i, car in a.cars do
						table.insert(rows, { key = "pick", kind = "vehicle", agency = a.key, index = i, words = car.name .. " | " .. a.short })
					end
				end
			end
		elseif which == "armoury" then
			local rank = Armoury.rank()
			local has_ped, ped = call("PLAYER::PLAYER_PED_ID", "->h")
			for _, entry in Armoury.catalogue() do
				local checked, owned = false, false
				if has_ped and ped ~= nil then
					checked, owned = Equipment.owns_weapon(call, ped, entry.weapon)
				end
				if owned or (type(stored[entry.id]) == "table" and stored[entry.id].weapon == entry.weapon) then
					table.insert(rows, { key = "page", page = "gear", words = entry.name .. " | Owned" })
				else
					local unlocked = rank >= entry.rank
					local label = if not checked then "Inventory unavailable"
						elseif unlocked then "$" .. entry.price else Armoury.ranks[entry.rank].name
					table.insert(rows, { key = "order", item = entry, words = entry.name .. " | " .. label,
						off = not checked or not unlocked })
				end
			end
		elseif which == "purchase" and order ~= nil then
			table.insert(rows, { key = "purchase", words = "Buy " .. order.name .. " for $" .. order.price })
		elseif which == "gear" or which == "ammo" then
			local has_ped, ped = call("PLAYER::PLAYER_PED_ID", "->h")
			if has_ped and vise.native.handle_valid(ped) then
				local selected, active = Equipment.weapon_selection(call, ped, weapon_output)
				local carried = if which == "gear" then Equipment.carried_weapons(call, ped) else {}
				for _, item in Equipment.gear do
					if item.id == "handheld_radar" and which == "gear" then
						table.insert(rows, { key = "pick", kind = "gear", id = item.id, action = "equip",
							words = item.name .. " | Equip" })
						table.insert(rows, { key = "pick", kind = "gear", id = item.id, action = "unequip",
							words = item.name .. " | Put Away" })
					elseif item.weapon ~= nil then
						local _, owned = Equipment.owns_weapon(call, ped, item.weapon)
						local saved = stored[item.id]
						local in_locker = type(saved) == "table" and saved.weapon == item.weapon
						local equipped = selected == item.weapon or active == item.weapon
						if which == "ammo" and owned and item.ammo then
							table.insert(rows, { key = "pick", kind = "gear", id = item.id, action = "refill",
								words = item.name .. (if equipped then "" else " | Equip first"), off = not equipped })
						elseif which == "gear" and (in_locker or owned or item.supply ~= nil) then
							if not in_locker and (equipped or carried[item.weapon]) then
								table.insert(rows, { key = "pick", kind = "gear", id = item.id, action = "unequip",
									words = item.name .. " | Put Away" })
							end
							if in_locker or not equipped then
								table.insert(rows, { key = "pick", kind = "gear", id = item.id,
									action = if in_locker or owned then "equip" else nil,
									words = item.name .. (if in_locker then " | Take Out" elseif owned then " | Equip" else " | Issue service weapon") })
							end
						end
					end
				end
			end
		end
		table.insert(rows, { key = "back", words = "Back" })
		return rows
	end

	local TITLES = { main = "Locker room", uniform = "Uniforms", car = "Motor pool", gear = "Weapon Locker", ammo = "Refill Ammo", armoury = "Armoury shop", purchase = "Confirm purchase" }

	local function show(which: string, row: number?)
		local s = station :: Stations.Station
		page = which
		local rows = rows_for(which)
		local first = math.clamp(row or 1, 1, #rows)
		if menu == panel then
			local subtitle = s.name
			if which == "armoury" then
				local rank, points = Armoury.rank()
				subtitle = Armoury.ranks[rank].name .. " | " .. points .. " XP"
			end
			panel.title(TITLES[which] or "Locker room", subtitle, false, if which == "main" then "Close" else "Back")
			panel.layout("list")
			if panel.open(rows, first) then
				return
			end
			log("the panel can't be drawn (no UI kit): the game's list from now on")
			menu = list
		end
		if list.is_open() then
			list.close("next page")
			want = { page = which, row = row, wait = LIST_GAP }
			return
		end
		if not list.open(rows, first) then
			line("The locker room can't be shown just now.")
			want = nil
			up = false
			vise.events.emit("police.list", { open = false, by = "locker" })
		end
	end

	local function shut(why: string)
		if menu.is_open() then
			menu.close(why)
		end
		want = nil
		if up then
			up = false
			log("closed (" .. why .. ")")
			vise.events.emit("police.list", { open = false, by = "locker" })
		end
	end

	-- A choice off duty: kept for the shift (the same keys agency.luau keeps).
	local function keep(row: Row)
		local home = station_agency()
		if row.kind == "uniform" then
			if row.agency == home.key then
				vise.storage.remove("equipment_uniform")
			else
				vise.storage.set("equipment_uniform", row.agency)
			end
			line("Locker room: " .. uniform_name() .. " uniform for your shift.")
		elseif row.kind == "vehicle" then
			if row.id ~= nil then
				vise.storage.set("equipment_vehicle", { id = row.id })
			elseif row.agency == home.key and row.index == 1 then
				vise.storage.remove("equipment_vehicle")
			else
				vise.storage.set("equipment_vehicle", { agency = row.agency, index = row.index })
			end
			line("Motor pool: " .. car_name() .. " for your shift.")
		end
	end

	-- A choice on duty: agency.luau does it now (and keeps it).
	local function now(row: Row)
		local own = own_agency()
		local agency = row.agency
		if row.kind == "uniform" and agency == own.key then
			agency = nil -- your agency's own: nothing kept
		elseif row.kind == "vehicle" and row.id == nil and agency == own.key and row.index == 1 then
			agency = nil
		end
		vise.events.emit("police.equipment_pick", { kind = row.kind, agency = agency,
			index = if agency ~= nil then row.index else nil, id = row.id, action = row.action, source = "locker" })
	end

	local function pick(row: Row)
		local s = station :: Stations.Station
		log(string.format("%s: %s", page, row.words))
		if row.off then return end
		if row.key == "order" then
			if not row.off and on_duty then
				order = row.item
				show("purchase", 1)
			end
		elseif row.key == "purchase" then
			local item = order
			if item == nil or not on_duty or Armoury.rank() < item.rank then return end
			if buying ~= nil then
				line("An armoury purchase is already pending.")
				return
			end
			order = nil
			shut("purchase requested")
			local has_ped, me = call("PLAYER::PLAYER_PED_ID", "->h")
			local status = if has_ped and type(me) == "string" then Armoury.start(call, me, item) else "unavailable"
			if status == "given" then
				buying = { item = item, name = item.name, remaining = Armoury.WAIT_S }
				line("The armoury is issuing " .. item.name .. "...")
			else
				bought(item, status)
			end
		elseif row.key == "close" then
			shut("Leave")
		elseif row.key == "back" then
			if page == "purchase" then
				show("armoury", 1)
			else
				show("main", if page == "uniform" then 2 elseif page == "car" then 3 elseif page == "gear" then 4 elseif page == "ammo" then 5 elseif page == "armoury" then 6 else 1)
			end
		elseif row.key == "page" then
			show(row.page, 1)
		elseif row.key == "start" then
			shut("Start shift")
			local home = station_agency()
			log(string.format("shift starts at %s with %s", s.title, home.name))
			vise.events.emit("police.station_shift", { station = s.name, agency = home.key })
			vise.events.emit("police.duty_set", { on = true, by = "locker" })
		elseif row.key == "end" then
			shut("End shift")
			log("shift ends at " .. s.title)
			vise.events.emit("police.duty_set", { on = false, by = "locker" })
		elseif row.key == "pick" then
			if on_duty then
				now(row)
				shut(row.words)
			else
				keep(row)
				show("main", if row.kind == "uniform" then 2 else 3)
			end
		end
	end

	local m = {}

	-- Opens the locker room of the station named `name`.
	function m.open(name: string, duty: boolean)
		local s = Stations.get(name)
		if s == nil then
			log("no station " .. tostring(name))
			return
		end
		station, on_duty = s, duty
		if not up then
			up = true
			vise.events.emit("police.list", { open = true, by = "locker" })
		end
		log(string.format("open at %s (%s)", s.title, if duty then "on duty" else "off duty"))
		show("main", 1)
	end

	function m.is_open(): boolean
		return up
	end

	function m.close(why: string)
		shut(why)
	end

	-- Every tick (the duty part's): the presses, and the locker room closes
	-- once you walk away or the duty state changes under it.
	function m.tick(duty: boolean, me: string?, dt: number?)
		if buying ~= nil then
			local b = buying
			local status, from = nil, nil
			if me ~= nil then
				status, from = Armoury.settle(call, me, b.item)
			end
			b.remaining -= dt or 0
			if status == nil and b.remaining <= 0 then
				status = "unconfirmed"
			end
			if status ~= nil then
				buying = nil
				bought(b.item, status, from)
			end
		end
		if not up then
			menu.tick() -- (the panel keeps the D-pad off until it's let go)
			return
		end
		if duty ~= on_duty then
			shut(if duty then "on duty" else "off duty")
			return
		end
		ticks += 1
		if ticks % CHECK_TICKS == 0 and me ~= nil and station ~= nil then
			local s = station :: Stations.Station
			local ok, x, y = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
			if ok and type(x) == "number" and type(y) == "number" and math.sqrt((x - s.x) ^ 2 + (y - s.y) ^ 2) > AWAY_M then
				shut("walked away")
				return
			end
		end
		local w = want
		if w ~= nil then
			w.wait -= 1
			if w.wait <= 0 then
				want = nil
				show(w.page, w.row)
			end
			return
		end
		local what, row = menu.tick()
		if what == "pick" and row ~= nil then
			pick(row)
		elseif what == "cancel" then
			if page == "main" then
				shut("cancel")
			else
				show(if page == "purchase" then "armoury" else "main", 1)
			end
		elseif not menu.is_open() then
			shut("closed by itself") -- the panel's own timer
		end
	end

	return m
end

return Locker
