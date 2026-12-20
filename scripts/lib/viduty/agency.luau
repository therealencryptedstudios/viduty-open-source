-- viDuty: the duty kit (require("viduty/agency"); Agency.new(vise) -> {poll},
-- run by the duty part: poll() every POLL_MS from its own loop, as VISE
-- gives a script 8 tick handlers and the parts use them all). Going on duty puts you in the police
-- agency whose area you stand in (lib/viduty/agencies.luau: the game's own
-- jurisdiction map): its uniform goes on (lib/viduty/kit.luau), its patrol
-- car comes (lib/viduty/patrol.luau), and Dispatch greets you by the
-- agency's name. Going off duty: your own clothes back, the car left for the
-- game to clear. A reload on duty finds both again; a game restart on duty
-- dresses you again and brings a new car.
--
-- Hears: police.duty {on} (lib/viduty/duty.luau; the first one after a load
-- is the state as it was, not a change); police.station_shift {station,
-- agency} (lib/viduty/locker.luau: the shift that starts next is that
-- station's agency's).
-- Emits: police.agency {key, name, short, kind, how, area} when you go on
-- duty (how: "station" = the locker room you started at, "area" = the game's
-- map, "near" = an area the table doesn't know yet, the nearest agency;
-- "none" = no answer, "set" = the setting kit_agency); police.uniform {on, agency, checked} (kit.luau);
-- police.patrol_car {car, road, agency, model, again} (patrol.luau);
-- police.line {text} (what you see happen); police.radio {line} (the
-- greeting, once the uniform is on: agency_<key>).
-- Settings (lib/viduty/settings.luau, section Duty kit): kit_uniform,
-- kit_car, kit_greeting, kit_agency.
-- Cost: the poll's time is logged once a minute at most (COST_EVERY_MS).
local Settings = require("viduty/settings")
local Agencies = require("viduty/agencies")
local Kit = require("viduty/kit")
local Patrol = require("viduty/patrol")
local Equipment = require("viduty/equipment")

local Agency = {}
Agency.POLL_MS = 500 -- how often the caller runs poll()

function Agency.new(vise: any)
local POLL_MS = Agency.POLL_MS
local COST_EVERY_MS = 60000
local GREET_WAIT_POLLS = 40 -- polls (20 s): the greeting comes without the uniform after this

local function setting(name: string, default: any): any
	local v = (Settings :: any)[name]
	return if v == nil then default else v
end
local WANT_UNIFORM = setting("kit_uniform", true) ~= false
local WANT_CAR = setting("kit_car", true) ~= false
local WANT_GREETING = setting("kit_greeting", true) ~= false
local LAYER_DESK = setting("kit_layer_desk_over_boat", true) ~= false
local FORCED: string = if type(setting("kit_agency", "auto")) == "string" then setting("kit_agency", "auto") else "auto"

local function log(message: string)
	vise.log("police_agency: " .. message)
end

local warned: { [string]: boolean } = {}
local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
	local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
	if not ok then
		if not warned[name] then
			warned[name] = true
			log(name .. " failed: " .. tostring(a))
		end
		return false, nil, nil, nil
	end
	return true, a, b, c
end

local function line(text: string)
	vise.events.emit("police.line", { text = text })
end

Agencies.init(call)
local kit = Kit.new({ call = call, log = log, status = line, vise = vise, owner = "agency", layer_desk = LAYER_DESK })
local patrol = Patrol.new({ call = call, log = log, status = line, vise = vise, owner = "agency" })

local on: boolean? = nil -- the duty state last heard
-- The world is ready once your position has held still a while: right after a
-- load you can stand for seconds at a placeholder near the map's origin
-- (live 07:05: a car was ordered at -3, 23 before you were placed).
local READY_POLLS = 12 -- polls (6 s) your position holds within READY_M
local ORIGIN_POLLS = 40 -- polls (20 s) when that is within ORIGIN_M of the origin
local READY_M, ORIGIN_M = 2.0, 150.0
local ready = false
local still, last_x, last_y = 0, nil :: number?, nil :: number?
local load_waiting: boolean? = nil -- a load's duty state, kept until the world is ready
local on_waiting = false -- went on duty before the world was ready
local agency: Agencies.Agency? = nil
local station_agency: string? = nil -- police.station_shift: the next shift's agency (a station's locker room)
local equipment_request: any = nil
type Stowed = { weapon: number, clip: number?, ammo: number? }
local stowed_selection = buffer.create(8)
local saved_locker = vise.storage.get("locker_stowed")
local stowed_weapons: { [string]: Stowed } = if type(saved_locker) == "table" then saved_locker else {}
local blocked_weapons: { [number]: boolean } = {}
local blocked_ped: string? = nil
local gear_job: { ped: string, item: any, polls: number, equipping: boolean, action: string?, unarmed: number?,
	active_weapon: buffer, stowed: Stowed? }? = nil
local greet_polls = -1 -- counting to the greeting (-1: none due)
local polls = 0
local cost_ms, cost_max, cost_n, cost_at = 0, 0, 0, 0
local clock = if os ~= nil and os.clock ~= nil then os.clock else nil

local function player_ped(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and vise.native.handle_valid(ped) then
		return ped
	end
	return nil
end

-- The agency for where you stand (or the setting's).
local function pick(me: string?): (Agencies.Agency, string, number?)
	if FORCED ~= "auto" then
		local a = Agencies.get(FORCED)
		if a ~= nil then
			return a, "set", nil
		end
		log("kit_agency \"" .. FORCED .. "\" is no agency key; using where you are")
	end
	local from = station_agency
	station_agency = nil
	local at = if from ~= nil then Agencies.get(from) else nil
	if at ~= nil then
		return at, "station", nil
	end
	local x, y, z = nil, nil, nil
	if me ~= nil then
		local ok, px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
		if ok then
			x, y, z = px, py, pz
		end
	end
	if x == nil or y == nil or z == nil then
		return Agencies.LIST[1], "none", nil
	end
	return Agencies.find(x, y, z)
end

local function tell_agency(a: Agencies.Agency, how: string, area: number?)
	vise.events.emit("police.agency", { key = a.key, name = a.name, short = a.short, kind = a.kind, how = how, area = area })
	vise.storage.set("agency", a.key)
	if area ~= nil then
		vise.storage.set("agency_area", area)
	else
		vise.storage.remove("agency_area")
	end
end

local function selected_uniform(a: Agencies.Agency): Agencies.Agency
	local key = vise.storage.get("equipment_uniform")
	return (if type(key) == "string" then Agencies.get(key) else nil) or a
end

local function selected_vehicle(a: Agencies.Agency, selection: any): Agencies.Agency?
	if type(selection) ~= "table" then return a end
	if selection.id ~= nil then
		local car = Equipment.find_special(selection.id)
		if car == nil then return nil end
		local choice = table.clone(a)
		choice.car = car
		return choice
	end
	if selection.agency == nil then return a end
	local source = if type(selection.agency) == "string" then Agencies.get(selection.agency) else nil
	local index = selection.index
	if source == nil or type(index) ~= "number" or index % 1 ~= 0 or source.cars[index] == nil then return nil end
	local choice = table.clone(source)
	choice.car = source.cars[index]
	return choice
end

local function going_on()
	if not ready then
		on_waiting = true
		return
	end
	local me = player_ped()
	local a, how, area = pick(me)
	agency = a
	log(string.format("on duty with %s (%s%s)", a.name, how, if area ~= nil then string.format(", area %08X", area) else ""))
	tell_agency(a, how, area)
	line(string.format("%s. %s", a.name,
		if WANT_UNIFORM and WANT_CAR then "Your uniform and patrol car are on their way."
		elseif WANT_UNIFORM then "Your uniform is on its way."
		elseif WANT_CAR then "Your patrol car is on its way."
		else "Stay safe out there."))
	if WANT_UNIFORM or type(vise.storage.get("equipment_uniform")) == "string" then
		kit.start(selected_uniform(a))
	end
	if WANT_CAR or type(vise.storage.get("equipment_vehicle")) == "table" then
		patrol.start(selected_vehicle(a, vise.storage.get("equipment_vehicle")) or a)
	end
	greet_polls = if WANT_GREETING then 0 else -1
end

local function going_off()
	equipment_request, gear_job = nil, nil
	greet_polls = -1
	kit.stop("off duty")
	patrol.stop("off duty")
	if agency ~= nil then
		log("off duty from " .. agency.name)
	end
end

local function after_load(now: boolean)
	if not now then
		kit.loaded(false, nil)
		patrol.loaded(false, nil)
		return
	end
	-- The agency of this shift, as kept; else where you stand.
	local kept, kept_area = vise.storage.get("agency"), vise.storage.get("agency_area")
	local a = if type(kept_area) == "number" then Agencies.of_area(kept_area) else nil
	if a ~= nil and a.key ~= kept then
		a = nil
	end
	if a == nil and type(kept) == "string" then
		a = Agencies.get(kept)
	end
	if a == nil then
		local how, area
		a, how, area = pick(player_ped())
		tell_agency(a :: Agencies.Agency, how, area)
	else
		-- kept from before the reload: the other parts (the duty HUD's agency name) hear it again
		tell_agency(a :: Agencies.Agency, "kept", if type(kept_area) == "number" then kept_area else nil)
	end
	agency = a
	log("loaded on duty with " .. (a :: Agencies.Agency).name)
	if WANT_UNIFORM or type(vise.storage.get("equipment_uniform")) == "string" then
		kit.loaded(true, selected_uniform(a :: Agencies.Agency))
	end
	if WANT_CAR or type(vise.storage.get("equipment_vehicle")) == "table" then
		patrol.loaded(true, selected_vehicle(a :: Agencies.Agency, vise.storage.get("equipment_vehicle")) or a)
	end
end

vise.events.on("police.duty", function(p: any)
	local now = type(p) == "table" and p.on == true
	if now == on then
		return
	end
	local was = on
	on = now
	if was == nil then
		load_waiting = now
	elseif now then
		going_on()
	else
		going_off()
	end
end)

-- The greeting: once the uniform is on (or it took too long). Only the kit
-- sends police.uniform: a local listener takes none of VISE's 64 subscriptions.
local on_local = vise.events.on_local or vise.events.on
on_local("police.uniform", function(p: any)
	if type(p) == "table" and p.on == true and greet_polls >= 0 then
		greet_polls = GREET_WAIT_POLLS
	end
end)

on_local("police.station_shift", function(p: any)
	if type(p) == "table" and type(p.agency) == "string" then
		station_agency = p.agency
	end
end)

on_local("police.equipment_pick", function(p: any)
	if on == true and type(p) == "table" then equipment_request = p end
end)

if vise.on_unload then
	vise.on_unload(function(reason)
		if reason == "shutdown" then return end
		local ped = player_ped()
		if ped ~= nil then Equipment.restore_carried_weapons(call, ped, true) end
	end)
end

local function gear_status(message: string)
	log("locker gear: " .. message)
	line(message)
end

local function save_stowed(id: string, snapshot: Stowed?)
	local stowed = table.clone(stowed_weapons)
	stowed[id] = snapshot
	if not vise.storage.set("locker_stowed", stowed) then
		gear_status("The locker could not save its inventory record.")
		return
	end
	stowed_weapons = stowed
end

local function stow_snapshot(me: string, item: any): Stowed
	local clip, ammo
	if item.ammo then clip, ammo = Equipment.read_weapon_ammo(call, me, item.weapon) end
	return { weapon = item.weapon, clip = clip, ammo = ammo }
end

local function prepare_gear(me: string, id: any, action: string?, source: string?)
	if gear_job ~= nil then gear_status("Wait for the current gear request to finish."); return end
	local item = Equipment.find_gear(id)
	if item == nil then return end
	if item.weapon == nil then
		if action ~= nil then return end
		local fitted = false
		for zone = 0, 5 do
			local ok, maximum = call("PED::_GET_PED_MAX_ARMOUR_ON_BODY_PART", "h,i32->f32", me, zone)
			if ok and type(maximum) == "number" and maximum > 0 and maximum < math.huge then
				fitted = call("PED::_FORCE_SET_PED_ARMOUR_ON_BODY_PART", "h,f32,i32,b->", me, maximum, zone, false) or fitted
			end
		end
		gear_status(if fitted then "Body armour replenished." else "Equip body armour first so it can be replenished.")
		return
	end
	local ok, owns = Equipment.owns_weapon(call, me, item.weapon)
	if not ok then gear_status("The game couldn't check your gear."); return end
	if not owns then
		if action ~= nil or item.supply == nil then gear_status(item.name .. " isn't in your inventory. The locker can equip it after you acquire it."); return end
		if not call("WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED", "h,u32,u32->", me, item.supply, 0x066532DD) then
			gear_status("The service pistol request failed.")
			return
		end
	end
	local active_weapon = buffer.create(8)
	local unarmed: number? = nil
	local stowed = stowed_weapons[id]
	if stowed and stowed.weapon ~= item.weapon then stowed = nil end
	if stowed and action ~= "unequip" and (action ~= "equip" or source ~= "locker") then
		gear_status(item.name .. " is stored. Take it from Weapon Locker.")
		return
	end
	if action == "refill" then
		local selected, active = Equipment.weapon_selection(call, me, active_weapon)
		if stowed ~= nil or (selected ~= item.weapon and active ~= item.weapon) or not item.ammo then
			gear_status("Equip " .. item.name .. " from Weapon Locker before refilling it.")
			return
		end
		local _, filled = call("WEAPON::_REFILL_AMMO_IN_CURRENT_PED_WEAPON", "h->b", me)
		gear_status(if filled == true then item.name .. ": ammo refilled." else "Couldn't refill ammo for " .. item.name .. ".")
		return
	end
	if action == "unequip" then
		local snapshot = stowed or stow_snapshot(me, item)
		stowed = snapshot
		local selected, active = Equipment.weapon_selection(call, me, active_weapon)
		if selected == nil and active == nil then
			gear_status("The game couldn't check your selected weapon.")
			return
		end
		if selected ~= item.weapon and active ~= item.weapon then
			local stowed = Equipment.hide_carried_weapon(call, me, item.weapon)
			if stowed then save_stowed(item.id, snapshot) end
			gear_status(item.name .. (if stowed then " put away in the locker." else " is already put away."))
			return
		end
		local checked, hash = call("WEAPON::_GET_DEFAULT_UNARMED_WEAPON_HASH", "h->u32", me)
		if not checked or type(hash) ~= "number" or hash == 0 then
			gear_status("The game couldn't find your unarmed weapon slot.")
			return
		end
		unarmed = hash
	end
	if action == "equip" and stowed ~= nil then
		call("WEAPON::_SET_ALLOW_WEAPON_FOR_PED", "h,u32,b->", me, item.weapon, true)
		blocked_weapons[item.weapon] = nil
	end
	gear_job = { ped = me, item = item, polls = 0, equipping = false, action = action, unarmed = unarmed,
		active_weapon = active_weapon, stowed = stowed }
end

local function poll_gear(me: string)
	local job = gear_job
	if job == nil then return end
	if me ~= job.ped then gear_job = nil; return end
	job.polls += 1
	local item = job.item
	if job.equipping then
		local selected, active, checked_current = Equipment.weapon_selection(call, me, job.active_weapon)
		if job.action == "unequip" then
			if (selected == job.unarmed or selected == 0) and checked_current
				and (active == nil or active == 0 or active == job.unarmed) then
				Equipment.hide_carried_weapon(call, me, item.weapon)
				save_stowed(item.id, job.stowed)
				gear_status(item.name .. " put away in the locker.")
				gear_job = nil
				return
			end
		elseif selected == item.weapon or active == item.weapon then
			if job.stowed and type(job.stowed.clip) == "number" and job.stowed.clip >= 0 then
				local loaded, _, guid = Equipment.read_weapon_ammo(call, me, item.weapon)
				-- The game owns the ammo pool. Never raise a count that fell since stowing.
				if loaded and guid and loaded > job.stowed.clip then
					local ok, set = call("WEAPON::SET_AMMO_IN_CLIP", "h,buf,i32->b", me, guid, job.stowed.clip)
					if not ok or set ~= true then
						gear_status("The game couldn't restore the locker clip count for " .. item.name .. ".")
						gear_job = nil
						return
					end
				end
			end
			if stowed_weapons[item.id] then save_stowed(item.id, nil) end
			Equipment.reveal_carried_weapon(call, me, item.weapon)
			gear_status(item.name .. " equipped.")
			gear_job = nil
			return
		end
	else
		local _, owns = Equipment.owns_weapon(call, me, item.weapon)
		if owns == true then
			local target = job.unarmed or item.weapon
			job.equipping = call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", me, target, true, 0, false, false, 4)
			if job.equipping then job.polls = 0 end
		end
	end
	if job.polls >= 8 then
		if job.action ~= nil then
			local operation = if job.action == "unequip" then "unequip" else "equip"
			gear_status("The game didn't confirm " .. operation .. " for " .. item.name .. ".")
		elseif job.equipping then
			gear_status(item.name .. " is in your inventory. The game didn't confirm equipping it.")
		else
			gear_status("The armoury couldn't issue " .. item.name .. ".")
		end
		gear_job = nil
	end
end

local function select_equipment(me: string, request: any)
	local a = agency
	if on ~= true or a == nil then return end
	local ok, on_foot = call("PED::IS_PED_ON_FOOT", "h->b", me)
	if not ok or not on_foot then
		line("Get out of the vehicle before changing duty equipment.")
		return
	end
	if request.kind == "vehicle" then
		local choice = selected_vehicle(a, request)
		if choice == nil then line("That patrol vehicle isn't in the fleet."); return end
		local accepted, why = patrol.select(choice)
		if not accepted then line(why or "The motor pool is busy."); return end
		if request.id ~= nil then
			vise.storage.set("equipment_vehicle", { id = request.id })
		elseif request.agency == nil then
			vise.storage.remove("equipment_vehicle")
		else
			vise.storage.set("equipment_vehicle", { agency = request.agency, index = request.index })
		end
		line("Motor pool preparing " .. choice.short .. " " .. choice.car.name .. ".")
	elseif request.kind == "uniform" then
		local choice = if request.agency == nil then a elseif type(request.agency) == "string" then Agencies.get(request.agency) else nil
		if choice == nil then line("That uniform isn't in the locker."); return end
		local phase = kit.phase()
		if phase ~= "off" and phase ~= "on" and phase ~= "failed" then
			line("Wait for the current uniform to finish loading.")
			return
		end
		if request.agency == nil then vise.storage.remove("equipment_uniform")
		else vise.storage.set("equipment_uniform", choice.key) end
		kit.start(choice)
		line("Selected " .. choice.short .. " uniform.")
	elseif request.kind == "gear" and request.id ~= "handheld_radar" then
		local action = request.action
		if action == nil or action == "equip" or action == "unequip" or action == "refill" then
			prepare_gear(me, request.id, action, request.source)
		end
	end
end

local function greet()
	greet_polls = -1
	if agency == nil then
		return
	end
	local a = agency :: Agencies.Agency
	vise.events.emit("police.radio", { line = "agency_" .. a.key })
	log("greeting from " .. a.short .. " dispatch")
end

-- Counts how long your position has held still; true once the world is ready.
local function world_ready(me: string?): boolean
	if ready then
		return true
	end
	local x, y
	if me ~= nil then
		local ok, px, py = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
		if ok and type(px) == "number" and type(py) == "number" then
			x, y = px, py
		end
	end
	if x == nil or y == nil then
		still = 0
		return false
	end
	if last_x ~= nil and last_y ~= nil and math.abs(x - last_x) < READY_M and math.abs(y - (last_y :: number)) < READY_M then
		still += 1
	else
		still = 0
	end
	last_x, last_y = x, y
	local need = if math.sqrt(x * x + y * y) < ORIGIN_M then ORIGIN_POLLS else READY_POLLS
	if still < need then
		return false
	end
	ready = true
	log(string.format("the world is ready: you at %.0f, %.0f", x, y))
	if load_waiting ~= nil then
		local now = load_waiting :: boolean
		load_waiting = nil
		after_load(now)
	end
	if on_waiting then
		on_waiting = false
		if on == true then
			going_on()
		end
	end
	return true
end

local function poll()
	do
		local t0 = if clock ~= nil then clock() else 0
		polls += 1
		local me = player_ped()
		if not world_ready(me) then
			return
		end
		if me ~= nil then
			kit.poll(me)
			patrol.poll(me)
			Equipment.restore_carried_weapons(call, me, false)
			if gear_job == nil and polls % 2 == 0 and next(stowed_weapons) ~= nil then
				if blocked_ped ~= me then
					table.clear(blocked_weapons)
					blocked_ped = me
				end
				local selected, active = Equipment.weapon_selection(call, me, stowed_selection)
				for _, stowed in stowed_weapons do
					if type(stowed) ~= "table" or type(stowed.weapon) ~= "number" then continue end
					if on and (selected == stowed.weapon or active == stowed.weapon) then
						local ok, unarmed = call("WEAPON::_GET_DEFAULT_UNARMED_WEAPON_HASH", "h->u32", me)
						if ok and type(unarmed) == "number" and unarmed ~= 0 and unarmed ~= stowed.weapon then
							call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", me, unarmed, true, 0, false, false, 4)
						end
					end
					if not blocked_weapons[stowed.weapon] then
						blocked_weapons[stowed.weapon] = call("WEAPON::_SET_ALLOW_WEAPON_FOR_PED", "h,u32,b->", me, stowed.weapon, false)
					end
					Equipment.keep_stowed_hidden(call, me, stowed.weapon)
				end
			end
			poll_gear(me)
			local request = equipment_request
			equipment_request = nil
			if request ~= nil then select_equipment(me, request) end
		end
		if greet_polls >= 0 then
			greet_polls += 1
			if greet_polls >= GREET_WAIT_POLLS then
				greet()
			end
		end
		if clock == nil then
			-- No clock in this VISE: its own tick numbers instead.
			cost_at += POLL_MS
			if cost_at >= COST_EVERY_MS and on == true and vise.stats ~= nil then
				cost_at = 0
				local ok_s, st = pcall(vise.stats)
				if ok_s and type(st) == "table" then
					log(string.format("tick: last %s us, max %s us (the whole viDuty script, VISE's numbers: max includes its load; uniform %s)", tostring(st.last_tick_us),
						tostring(st.max_tick_us), kit.phase()))
				end
			end
		else
			local ms = (clock() - t0) * 1000
			cost_ms += ms
			cost_n += 1
			cost_max = math.max(cost_max, ms)
			cost_at += POLL_MS
			if cost_at >= COST_EVERY_MS and on == true then
				log(string.format("poll cost: %.2f ms on average, %.2f at most, over %d polls (uniform %s)",
					cost_ms / cost_n, cost_max, cost_n, kit.phase()))
				cost_ms, cost_max, cost_n, cost_at = 0, 0, 0, 0
			end
		end
	end
end

log(string.format("loaded: uniform %s, car %s, greeting %s, agency %s; %d agencies", tostring(WANT_UNIFORM),
	tostring(WANT_CAR), tostring(WANT_GREETING), FORCED, #Agencies.LIST))
return { poll = poll }
end

return Agency
