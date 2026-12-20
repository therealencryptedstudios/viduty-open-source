-- viDuty: the K9 unit's dog (require("viduty/k9"); K9.new(ctx)), for backup.luau's K9 unit
-- (devboard "K9 unit", 2026-12-15). The unit is a police SUV with one handler. On scene a
-- Belgian Malinois (crm_dog_malinoisbelgian_m_00: the breed real K9 units use, and the one
-- the game dresses as a police dog) comes out of the boot and heels at the handler's side.
-- Two jobs, from the radio while the unit is with you:
--   * Sniff a stopped car: the handler walks the dog round it (six points, a sniff at each).
--     If the stop's roadside record holds drugs the dog sits at the part of the car they're in:
--     a positive alert, which is cause to search (roadside.luau). Else it shows no interest.
--   * Send it after a runner or a fighter: it sprints to them and takes them down. resist.luau
--     ends their run as it does for the taser (on the ground, for the cuffs); the dog guards
--     them, barking, until they're cuffed.
-- When the unit leaves, the dog runs to the boot and rides in it (hidden and attached: nothing
-- is deleted, as deletes need a game script).
--
-- The clips are the game's own medium-dog scenario clips (anim.rpf, clip_creatures.rpf; their
-- names listed with OpenRAGE 2026-12-15, and the Malinois is among the models they fit):
-- sitting@stand_enter "enter" (3.0 s), sitting@base "base" (3.2 s, looped),
-- sniffing_ground@base "base" (8.1 s), barking_vicious@base "base" (4.1 s, looped). They play
-- with PLAY_ENTITY_SCRIPTED_ANIM as arrest.luau's do (clips.luau). A dict that never loads only
-- costs the look: the dog still walks the car and the alert still counts.
-- Natives: every one here is used live on people (the create, follow-to-offset, go-to-entity,
-- stand-still, attach, visibility, collision and clip natives); on a dog they ran first in the
-- AFK run of 2026-12-15 (AFK-REPORT.md).
local Clips = require("viduty/clips")

local K9 = {}

K9.MODEL_NAME = "crm_dog_malinoisbelgian_m_00"
local NAMES = { "Rex", "Bruno", "Diesel", "Koda", "Ranger", "Ace", "Thor", "Rocco", "Zeus", "Nova" }
local DICT = "ambient@scenarios@creatures@land@mammal@dog@medium@"
local LOOPED = 0x20 -- clips.luau's player flag: looped

local BEHIND_M = 3.6 -- the dog comes out this far behind the car (the boot)
local LOAD_POLLS = 20 -- polls (10 s) for the model to load
local FIND_POLLS = 20
local REFUSED_POLLS = 40 -- the game refusing the dog this many polls (20 s): it stays in the car -- and for the dog to appear once asked for
local KEEP_S = 900.0 -- kept from the game's cleanup this long
local HEEL_EVERY = 6 -- polls between the heel task being given again
local HEEL_RIGHT, HEEL_BACK = -0.9, -0.4 -- at the handler's left, a little behind
local HANDLER_RIGHT, HANDLER_BACK = 1.6, -1.6 -- the handler near you, behind your right
-- The walk round a car: six points (metres to the car's right and ahead of its middle), each
-- with the part of the car the dog is at. roadside.luau's spots: drugs in the glovebox or the
-- console come out at the passenger door, on the back seat at the rear passenger door, in the
-- boot at the boot.
local ROUND = {
	{ x = -1.8, y = -1.1, at = "the driver's rear door" },
	{ x = -1.8, y = 1.0, at = "the driver's door" },
	{ x = 0.0, y = 3.4, at = "the front of the car" },
	{ x = 1.8, y = 1.0, at = "the passenger door", spot = "glovebox" },
	{ x = 1.8, y = -1.1, at = "the rear passenger door", spot = "back" },
	{ x = 0.0, y = -3.4, at = "the boot", spot = "boot" },
}
local SPOT_POINT = { glovebox = 4, front = 4, back = 5, boot = 6 }
local AT_M = 1.0 -- at a point when this close
local LEG_POLLS = 14 -- polls a leg may take before the dog is moved on
local SNIFF_POLLS = 5 -- polls of sniffing at each point
local ENTER_POLLS = 6 -- the sit's way down
local ALERT_HOLD_POLLS = 60 -- polls it stays sitting after an alert
local SEND_MAX_M = 120.0 -- a runner further than this: too far for the dog
local BITE_M = 1.7 -- close enough to take them down
local CHASE_EVERY = 4 -- polls between the chase task being given again
local CHASE_POLLS = 90 -- polls (45 s) before the dog gives up
-- Area search (2026-12-16): the dog sweeps two rings round where you stand, nose down at each
-- point; someone hidden (the call says who: police.k9_hidden) within FOUND_M is found, and the
-- dog stands barking at them. The call is told (police.k9_found) and they're known.
local SEARCH_RINGS = { { r = 12.0, n = 5 }, { r = 25.0, n = 7 } }
local FOUND_M = 10.0
local SCENT_M = 45.0
local SEARCH_LEG_POLLS = 16
local SEARCH_SNIFF_POLLS = 3
local GUARD_POLLS = 40 -- polls it guards someone it took down, if nobody cuffs them
local BOARD_POLLS = 14 -- polls to reach the boot before it's put in anyway
local CAR_GONE_M = 8.0 -- the car this far from the dog while it boards: put in at once

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
export type Ctx = {
	call: Call,
	log: (string) -> (),
	vise: any,
	valid: (string?) -> boolean,
	alive: (string?) -> boolean,
	position: (string) -> (number?, number?, number?),
	line: (string) -> (),
	notify: (title: string, body: string, short: string?) -> (),
	peds_near: (x: number, y: number, z: number, model: string) -> { string },
	show: (string) -> (),
	emit: (string, any) -> (),
	to_hex: (string) -> string,
	from_hex: (string) -> string?,
	in_car: (string) -> boolean,
	cuffed: (string) -> boolean,
}

local function dist(ax: number, ay: number, bx: number, by: number): number
	return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

function K9.new(ctx: Ctx)
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local valid, alive, position = ctx.valid, ctx.alive, ctx.position
	local clips = Clips.new(call, log, true)
	local MODEL = vise.mm3_64(K9.MODEL_NAME)
	local CLIP = {
		enter = { dict = vise.joaat(DICT .. "sitting@stand_enter"), clip = vise.joaat("enter") },
		sit = { dict = vise.joaat(DICT .. "sitting@base"), clip = vise.joaat("base") },
		sniff = { dict = vise.joaat(DICT .. "sniffing_ground@base"), clip = vise.joaat("base") },
		bark = { dict = vise.joaat(DICT .. "barking_vicious@base"), clip = vise.joaat("base") },
	}

	-- The one dog (one K9 unit at a time).
	local d: any = nil

	local function heading(e: string): number?
		local ok, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", e)
		return if ok and type(h) == "number" then h else nil
	end

	-- A point `right` metres to an entity's right and `ahead` in front of it.
	local function beside(e: string, right: number, ahead: number): (number?, number?, number?)
		local x, y, z = position(e)
		local h = heading(e)
		if x == nil or y == nil or z == nil or h == nil then
			return nil, nil, nil
		end
		return x + math.cos(h) * right - math.sin(h) * ahead, y + math.sin(h) * right + math.cos(h) * ahead, z
	end

	local function gap(a: string?, b: string?): number?
		if a == nil or b == nil or not valid(a) or not valid(b) then
			return nil
		end
		local ax, ay = position(a)
		local bx, by = position(b)
		if ax == nil or ay == nil or bx == nil or by == nil then
			return nil
		end
		return dist(ax, ay, bx, by)
	end

	-- A clip on the dog, its dict asked for if it isn't in yet (then it plays next time).
	local function play(which: string, looped: boolean?): boolean
		local c = CLIP[which]
		if d == nil or not valid(d.dog) or c == nil then
			return false
		end
		if clips.ready(c.dict, true) ~= "ready" then
			return false
		end
		d.clip = which
		return clips.play(d.dog, c.dict, c.clip, if looped then LOOPED else 0)
	end

	local function stop_clip()
		if d ~= nil and d.clip ~= nil and valid(d.dog) then
			local c = CLIP[d.clip]
			clips.stop(d.dog, c.dict, c.clip)
		end
		if d ~= nil then
			d.clip = nil
		end
	end

	-- The dog to a point by the car: a wander kept inside a 0.4 m circle there, as the sobriety
	-- tests walk a driver (roadside.luau). Live 2026-12-15: follow-to-offset of a parked car
	-- barely moved the dog (1 m in 90 s); it does follow a moving handler.
	local function to_point(car: string, p: any, _pace: number)
		local x, y, z = beside(car, p.x, p.y)
		if x ~= nil and y ~= nil and z ~= nil then
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", d.dog, x, y, z, 0.4, 0.3, 10.0, false)
		end
	end

	local function handler_follow(target: string, right: number, back: number, pace: number)
		if valid(d.handler) and alive(d.handler) and not ctx.in_car(d.handler) then
			call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->", d.handler, target,
				right, back, 0.0, pace, -1, 1.0, false, false, true, false, false)
		end
	end

	local function heel(why: string?)
		stop_clip()
		d.phase, d.polls, d.target = "heel", HEEL_EVERY, nil
		if why ~= nil then
			log("k9: " .. d.name .. " back at heel: " .. why)
		end
	end

	local k = {}

	-- The unit is on scene: the dog is made behind its car.
	function k.arrive(unit: string, car: string, handler: string)
		if d ~= nil and d.phase ~= "gone" then
			return
		end
		d = { unit = unit, car = car, handler = handler, dog = nil, phase = "load", polls = 0, name = NAMES[math.random(#NAMES)],
			before = {}, x = 0, y = 0, z = 0, clip = nil, target = nil, point = 0, alert_point = nil, sniffs = 0, legs = 0,
			driver = nil, bit = false }
		log(string.format("k9: %s's dog %s is to come out of the boot", unit, d.name))
	end

	function k.name(): string?
		return if d ~= nil then d.name else nil
	end

	-- What the dog is doing: nil (no dog), "coming", "ready" (at heel), "sniffing", "alert",
	-- "chasing", "guarding", "boarding", "aboard".
	function k.state(): string?
		if d == nil or d.phase == "gone" then
			return nil
		end
		local p = d.phase
		return if p == "load" or p == "find" then "coming" elseif p == "heel" then "ready"
			elseif p == "sniff" then "sniffing" elseif p == "enter" or p == "alert" then "alert"
			elseif p == "chase" then "chasing" elseif p == "guard" then "guarding" elseif p == "search" then "searching"
			elseif p == "board" then "boarding" else "aboard"
	end

	function k.aboard(): boolean
		return d == nil or d.phase == "aboard" or d.phase == "gone"
	end

	-- Sniff the stopped car of `driver`. false and why: it can't now.
	function k.sniff(driver: string, car: string): (boolean, string?)
		if d == nil or d.phase ~= "heel" then
			return false, if d ~= nil and d.phase ~= "gone" then "The dog is busy." else "No K9 unit on scene."
		end
		if not valid(car) then
			return false, "No stopped car to sniff."
		end
		local reply: any = { person = ctx.to_hex(driver) }
		ctx.emit("police.k9_sniff", reply)
		-- Nearest point first, then round the car the same way each time.
		local best, best_d = 1, math.huge
		local dx, dy = position(d.dog)
		for i, p in ROUND do
			local px, py = beside(car, p.x, p.y)
			if dx ~= nil and dy ~= nil and px ~= nil and py ~= nil and dist(dx, dy, px, py) < best_d then
				best, best_d = i, dist(dx, dy, px, py)
			end
		end
		local spot = if type(reply.spot) == "string" then reply.spot else nil
		d.alert_point = if spot ~= nil then SPOT_POINT[spot] or 4 else nil
		d.target, d.driver = car, driver
		d.phase, d.polls, d.point, d.legs, d.sniffs, d.start = "sniff", 0, best, 0, 0, best
		d.leg_polls = 0
		stop_clip()
		to_point(car, ROUND[best], 1.0)
		handler_follow(d.dog, 0.0, -1.6, 1.0)
		ctx.line(string.format("K9: %s is sniffing round the car.", d.name))
		log(string.format("k9: %s sniffs the car from %s; drugs in it: %s", d.name, ROUND[best].at, tostring(spot)))
		return true
	end

	-- Send the dog after someone running or fighting.
	function k.send(person: string): (boolean, string?)
		if d == nil or (d.phase ~= "heel" and d.phase ~= "alert") then
			return false, if d ~= nil and d.phase ~= "gone" then "The dog is busy." else "No K9 unit on scene."
		end
		if not alive(person) then
			return false, "Nobody to send the dog after."
		end
		if ctx.in_car(person) then
			return false, "The dog can't get them out of a car."
		end
		local g = gap(d.dog, person)
		if g == nil or g > SEND_MAX_M then
			return false, "They're too far away for the dog."
		end
		stop_clip()
		d.phase, d.polls, d.target, d.bit = "chase", 0, person, false
		ctx.line(string.format("K9: \"Police dog! Stop or I'll send the dog!\" %s is away.", d.name))
		log(string.format("k9: %s sent after someone %.0f m away", d.name, g))
		return true
	end

	-- Search the area round you for someone hidden.
	function k.search(me: string): (boolean, string?)
		if d == nil or d.phase ~= "heel" then
			return false, if d ~= nil and d.phase ~= "gone" then "The dog is busy." else "No K9 unit on scene."
		end
		local x, y, z = position(me)
		if x == nil or y == nil or z == nil then
			return false, "The handler can't tell where to start."
		end
		local pts = {}
		for _, ring in SEARCH_RINGS do
			for i = 1, ring.n do
				local a = (i / ring.n) * math.pi * 2
				table.insert(pts, { x = x + math.cos(a) * ring.r, y = y + math.sin(a) * ring.r, z = z })
			end
		end
		-- The scent: anyone hidden within SCENT_M of you is on the route after the first
		-- two points (live 2026-12-16 a second suspect 15 m off the call fell between the rings).
		local reply: any = { hidden = {} }
		ctx.emit("police.k9_hidden", reply)
		local scents = 0
		for _, hex in reply.hidden do
			local ped = ctx.from_hex(hex)
			local hx, hy, hz = nil, nil, nil
			if ped ~= nil then
				hx, hy, hz = position(ped)
			end
			if hx ~= nil and hy ~= nil and hz ~= nil and dist(hx, hy, x, y) <= SCENT_M then
				table.insert(pts, math.min(3, #pts + 1), { x = hx, y = hy, z = hz })
				scents += 1
			end
		end
		log(string.format("k9: %d hidden on the call, %d within %.0f m: on the route", #reply.hidden, scents, SCENT_M))
		stop_clip()
		d.phase, d.polls, d.pts, d.point, d.leg_polls, d.sniffing, d.target = "search", 0, pts, 1, 0, nil, nil
		call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", d.dog, pts[1].x, pts[1].y, pts[1].z, 1.0, 0.2, 10.0, false)
		handler_follow(d.dog, 0.0, -3.0, 2.0)
		ctx.line(string.format("K9: %s is searching the area. Stay back.", d.name))
		log(string.format("k9: %s searches %d points round you", d.name, #pts))
		return true
	end

	local function search_tick()
		d.polls += 1
		-- Anyone hidden near the dog: found.
		if d.polls % 2 == 0 then
			local reply: any = { hidden = {} }
			ctx.emit("police.k9_hidden", reply)
			for _, hex in reply.hidden do
				local ped = ctx.from_hex(hex)
				local g = if ped ~= nil then gap(d.dog, ped) else nil
				if ped ~= nil and g ~= nil and g <= FOUND_M and alive(ped) then
					stop_clip()
					d.phase, d.polls, d.target, d.bit = "guard", 0, ped, false
					call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", d.dog, ped, -1, 2.0, 3.0)
					play("bark", true)
					ctx.emit("police.k9_found", { person = hex })
					ctx.notify("K9 found someone", string.format("%s found someone hiding and is barking at them.", d.name), "Found")
					log(string.format("k9: %s found someone hidden %.0f m off", d.name, g))
					return
				end
			end
		end
		local p = d.pts[d.point]
		if d.sniffing ~= nil then
			d.sniffing -= 1
			if d.sniffing > 0 then
				return
			end
			d.sniffing = nil
			stop_clip()
			if d.point >= #d.pts then
				ctx.notify("K9", string.format("%s searched the area: nobody here.", d.name), "Nothing found")
				log(string.format("k9: %s found nobody", d.name))
				heel("search done")
				return
			end
			d.point += 1
			d.leg_polls = 0
			p = d.pts[d.point]
			call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", d.dog, p.x, p.y, p.z, 1.0, 0.2, 10.0, false)
			return
		end
		d.leg_polls += 1
		local dx, dy = position(d.dog)
		local there = dx ~= nil and dy ~= nil and dist(dx, dy, p.x, p.y) <= 2.0
		if there or d.leg_polls >= SEARCH_LEG_POLLS then
			call("TASK::TASK_STAND_STILL", "h,i32->", d.dog, -1)
			play("sniff")
			d.sniffing = SEARCH_SNIFF_POLLS
		end
		if d.polls % 6 == 0 then
			handler_follow(d.dog, 0.0, -3.0, 2.0)
		end
	end

	-- Back to the car: it rides in the boot (the unit is leaving).
	function k.board(why: string)
		if d == nil or d.phase == "aboard" or d.phase == "gone" or d.phase == "board" then
			return
		end
		if d.dog == nil or not valid(d.dog) then
			d.phase = "gone"
			return
		end
		stop_clip()
		d.phase, d.polls = "board", 0
		log(string.format("k9: %s goes back to the car: %s", d.name, why))
	end

	local function put_in()
		local dog, car = d.dog, d.car
		stop_clip()
		call("TASK::CLEAR_PED_TASKS", "h,b->", dog, false)
		if valid(car) then
			call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", dog, false, true, true)
			-- (the 4th bool true for a person, as recovery.luau attaches bodies)
			call("ENTITY::ATTACH_ENTITY_TO_ENTITY", "h,h,i32,v3,v3,b,b,b,b,i32->", dog, car, -1,
				0.0, -1.4, 0.2, 0.0, 0.0, 0.0, false, false, false, true, 2)
		end
		call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", dog, false)
		d.phase = "aboard"
		log(string.format("k9: %s is in the boot", d.name))
	end

	-- Off duty, or the unit is gone: the dog leaves with it at once.
	function k.clear(why: string)
		if d == nil or d.phase == "gone" then
			return
		end
		if d.dog ~= nil and valid(d.dog) and d.phase ~= "aboard" then
			put_in()
		end
		d.phase = "gone"
		log("k9: cleared: " .. why)
	end

	local function find_tick()
		d.polls += 1
		for _, ped in ctx.peds_near(d.x, d.y, d.z, MODEL) do
			if not d.before[ped] then
				d.dog = ped
				ctx.show(ped)
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
				call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", ped, KEEP_S)
				-- Not hurt (ENTITY::SET_ENTITY_INVINCIBLE, live on the player in the AFK probes): live
				-- 2026-12-15 the dog died twice walking the traffic side of a stopped car (passing cars)
				-- and once a driver drove off over it; a dead dog ends the unit's whole job.
				call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", ped, true)
				-- The handler's side in a fight (as the lost-dog call's dog): it never goes for police.
				if valid(d.handler) then
					local ok, group = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", d.handler)
					if ok and type(group) == "number" then
						call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, group)
					end
				end
				call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", MODEL)
				log(string.format("k9: %s is out after %d poll(s)", d.name, d.polls))
				ctx.line(string.format("K9: %s is out of the car.", d.name))
				heel(nil)
				return
			end
		end
		if d.polls >= FIND_POLLS then
			log("k9: the dog never appeared")
			ctx.line("K9: the handler couldn't get the dog out.")
			d.phase = "gone"
		end
	end

	local function load_tick()
		d.polls += 1
		local ok, loaded = call("STREAMING::HAS_MODEL_LOADED", "u64->b", MODEL)
		if not (ok and loaded == true) then
			call("STREAMING::REQUEST_MODEL", "u64->", MODEL)
			if d.polls >= LOAD_POLLS then
				log("k9: the dog's model didn't load")
				ctx.line("K9: the handler couldn't get the dog out.")
				d.phase = "gone"
			end
			return
		end
		local x, y, z = beside(d.car, 0.0, -BEHIND_M)
		local h = heading(d.car)
		if x == nil or y == nil or z == nil or h == nil then
			log("k9: no place behind the car for the dog (the car is gone?)")
			ctx.line("K9: the handler couldn't get the dog out.")
			d.phase = "gone"
			return
		end
		d.x, d.y, d.z = x, y, z
		for _, ped in ctx.peds_near(x, y, z, MODEL) do
			d.before[ped] = true
		end
		local ok_c, r = call("VISE::_CREATE_PED", "u64,v3,f32->i32", MODEL, x, y, z + 0.3, h + math.pi)
		if not ok_c or (r ~= 1 and r ~= 0) then
			log("k9: the game didn't take the dog: " .. tostring(r))
			ctx.line("K9: the handler couldn't get the dog out.")
			d.phase = "gone"
			return
		end
		if r == 1 then
			d.phase, d.polls = "find", 0
		else
			-- 0: the game took no request this time (seen live once for 2 minutes on end, 2026-12-15,
			-- while a probe beside it was taken at once): asked again each poll, for a while.
			d.refused = (d.refused or 0) + 1
			if d.refused == 1 or d.refused % 10 == 0 then
				log(string.format("k9: the game took no request for the dog (%d time(s))", d.refused))
			end
			if d.refused >= REFUSED_POLLS then
				ctx.line("K9: the handler couldn't get the dog out.")
				d.phase = "gone"
			end
		end
	end

	local function sniff_tick()
		local car = d.target
		if car == nil or not valid(car) then
			heel("the car is gone")
			return
		end
		d.polls += 1
		local p = ROUND[d.point]
		if d.sniffing ~= nil then
			d.sniffing -= 1
			if d.sniffing > 0 then
				return
			end
			d.sniffing = nil
			stop_clip()
			d.legs += 1
			if d.alert_point == d.point and d.legs >= 3 then
				-- The alert: it sits, staring at the door.
				d.phase, d.polls = "enter", 0
				call("TASK::TASK_STAND_STILL", "h,i32->", d.dog, -1)
				play("enter")
				if d.driver ~= nil then
					ctx.emit("police.k9_alert", { person = ctx.to_hex(d.driver) })
				end
				ctx.notify("K9 alert", string.format("%s sits down at %s and won't move: a positive alert for drugs. You have cause to search the car.",
					d.name, p.at), "Positive alert")
				log(string.format("k9: %s alerts at %s", d.name, p.at))
				return
			end
			if d.legs >= #ROUND and d.alert_point == nil then
				ctx.notify("K9", string.format("%s walks the whole car and shows no interest. No alert.", d.name), "No alert")
				log(string.format("k9: %s found nothing", d.name))
				heel("no alert")
				return
			end
			d.point = d.point % #ROUND + 1
			d.leg_polls = 0
			to_point(car, ROUND[d.point], 1.0)
			return
		end
		d.leg_polls += 1
		local px, py = beside(car, p.x, p.y)
		local dx, dy = position(d.dog)
		local there = px ~= nil and py ~= nil and dx ~= nil and dy ~= nil and dist(px, py, dx, dy) <= AT_M
		if there or d.leg_polls >= LEG_POLLS then
			if not there then
				log(string.format("k9: %s didn't reach %s; on to the next", d.name, p.at))
			end
			call("TASK::TASK_STAND_STILL", "h,i32->", d.dog, -1)
			play("sniff")
			d.sniffing = SNIFF_POLLS
		elseif d.leg_polls % 8 == 0 then
			to_point(car, p, 1.0)
		end
		if d.polls % 6 == 0 then
			handler_follow(d.dog, 0.0, -1.6, 1.0)
		end
	end

	local function chase_tick()
		local who = d.target
		d.polls += 1
		if who == nil or not alive(who) or ctx.cuffed(who) then
			heel("nobody to chase")
			return
		end
		if ctx.in_car(who) then
			ctx.line(string.format("K9: %s can't reach them in the car.", d.name))
			heel("they got in a car")
			return
		end
		local g = gap(d.dog, who)
		if g ~= nil and g <= BITE_M then
			d.bit = true
			ctx.emit("police.k9_bite", { person = ctx.to_hex(who) })
			call("TASK::TASK_STAND_STILL", "h,i32->", d.dog, -1)
			play("bark", true)
			d.phase, d.polls = "guard", 0
			log(string.format("k9: %s took them down after %d poll(s)", d.name, d.polls))
			return
		end
		if d.polls >= CHASE_POLLS or g == nil or g > SEND_MAX_M * 1.5 then
			ctx.line(string.format("K9: %s lost them.", d.name))
			heel("lost them")
			return
		end
		if d.polls % CHASE_EVERY == 1 then
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", d.dog, who, -1, 0.5, 3.0)
			handler_follow(d.dog, 0.0, -3.0, 3.0)
		end
	end

	local function guard_tick()
		local who = d.target
		d.polls += 1
		if who == nil or not alive(who) or ctx.cuffed(who) or d.polls >= GUARD_POLLS then
			heel(if who ~= nil and ctx.cuffed(who) then "they're cuffed" else "guarding over")
			return
		end
		local g = gap(d.dog, who)
		if g ~= nil and g > 3.0 then
			-- Up again and off: after them again.
			stop_clip()
			d.phase, d.polls = "chase", 0
			log("k9: the one it took down got away from it: after them again")
		end
	end

	local function board_tick()
		d.polls += 1
		local car = d.car
		local g = gap(d.dog, car)
		local bx, by = beside(car, 0.0, -BEHIND_M + 0.8)
		local dx, dy = position(d.dog)
		local at_boot = bx ~= nil and by ~= nil and dx ~= nil and dy ~= nil and dist(bx, by, dx, dy) <= 1.5
		if not valid(car) or at_boot or d.polls >= BOARD_POLLS or (g ~= nil and g > CAR_GONE_M and d.polls > 2) then
			put_in()
			return
		end
		if d.polls % 4 == 1 then
			to_point(car, { x = 0.0, y = -BEHIND_M + 0.8 }, 3.0)
		end
	end

	-- Every poll (0.5 s). me: you.
	function k.poll(me: string)
		if d == nil or d.phase == "gone" or d.phase == "aboard" then
			return
		end
		if d.phase == "load" then
			load_tick()
			return
		elseif d.phase == "find" then
			find_tick()
			return
		end
		if not valid(d.dog) or not alive(d.dog) then
			ctx.line(if d.dog ~= nil and valid(d.dog) then string.format("K9: %s is down!", d.name) else "K9: the dog is gone.")
			log("k9: the dog is gone or dead")
			d.phase = "gone"
			return
		end
		local p = d.phase
		if p == "heel" then
			d.polls += 1
			if d.polls >= HEEL_EVERY then
				d.polls = 0
				if valid(d.handler) and alive(d.handler) and not ctx.in_car(d.handler) then
					call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->", d.dog, d.handler,
						HEEL_RIGHT, HEEL_BACK, 0.0, 2.0, -1, 0.6, false, false, true, false, false)
					handler_follow(me, HANDLER_RIGHT, HANDLER_BACK, 2.0)
				else
					call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->", d.dog, me,
						HEEL_RIGHT, HEEL_BACK, 0.0, 2.0, -1, 0.6, false, false, true, false, false)
				end
			end
		elseif p == "sniff" then
			sniff_tick()
		elseif p == "search" then
			search_tick()
		elseif p == "enter" then
			d.polls += 1
			if d.polls >= ENTER_POLLS then
				play("sit", true)
				d.phase, d.polls = "alert", 0
			end
		elseif p == "alert" then
			d.polls += 1
			if d.polls >= ALERT_HOLD_POLLS then
				heel("the alert is done")
			end
		elseif p == "chase" then
			chase_tick()
		elseif p == "guard" then
			guard_tick()
		elseif p == "board" then
			board_tick()
		end
	end

	-- For the fake tests.
	k.ROUND = ROUND
	return k
end

return K9
