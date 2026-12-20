-- viDuty call kit: a remade call's life. Dispatch (dispatch.luau) talks to this where it
-- talked to the old engine (scene.luau), for call kinds marked `kit` in calls.luau:
--   begin -> (offered) -> accept -> you drive -> staged when you're near -> the call's own
--   thinking four times a second -> Code 4 or an ending of its own.
-- The clock: a fair drive time from your distance (callkit_brain.luau). How late you are
-- when you get near decides what you find; the call never waits frozen for you and never
-- leaves an empty scene.
-- What a call (call_robbery.luau) gets is `K` below: making people and cars, keeping them,
-- map markers, words, your position and what its people can notice of you.
-- Loaded only when a remade call starts (dispatch.luau): the script's memory is tight.
local Brain = require("viduty/callkit_brain")
local Sense = require("viduty/callkit_sense")
local Util = require("viduty/util")

local Kit = {}

Kit.STAGE_M = 120.0 -- you this close: the scene is put in place (the old engine stages at 110 m)
Kit.ARRIVE_M = 45.0
Kit.COLLISION_M = 320.0
Kit.MISSED_S = 300.0 -- this long past the fair time and still not near: another unit took it
Kit.THINK_S = 0.25
Kit.KEEP_S = 120.0 -- the game's clean-up held off a person for this long, renewed at half
local MAKE_TRIES = 48 -- thinks (12 s) for a model to load or a made person to appear
local VEHICLES = 2 -- _GET_ENTITIES_NEAR_POINT type

-- The remade calls, by kind. Literal module names, so tools can check the paths.
local DEFS: { [string]: () -> any } = {
	store_robbery = function() return require("viduty/call_robbery") end,
}

function Kit.has(kind: string): boolean
	return DEFS[kind] ~= nil
end

function Kit.new(ctx: any)
	local call, position, secs = ctx.call, ctx.position, ctx.secs
	local vise = ctx.vise
	local emit = vise.events.emit
	local to_hex = Util.to_hex
	local sense = Sense.new(ctx)
	local function log(m: string)
		ctx.log("kit: " .. m)
	end
	local function valid(h: any): boolean
		return type(h) == "string" and vise.native.handle_valid(h)
	end
	local function dead(ped: string): boolean
		local ok, d = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
		return ok and d == true
	end
	local function dist(ax: number, ay: number, bx: number, by: number): number
		return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
	end

	-- The running call.
	local c: any = nil
	local engine = {}
	local K: any = { call = call, position = position, secs = secs, valid = valid, dead = dead, dist = dist, emit = emit,
		to_hex = to_hex, sense = sense, vise = vise, people = ctx.people, people_near = ctx.people_near, Brain = Brain }

	function K.log(m: string)
		ctx.log(string.format("call %d: %s", if c ~= nil then c.id else 0, m))
	end
	K.notify = ctx.notify
	K.line = ctx.line
	function K.radio(name: string)
		emit("police.radio", { line = name })
	end

	local function save_kept()
		Util.save_handles(ctx.storage, "kit_people", if c ~= nil then c.kept else {})
	end

	-- Held against the game's clean-up, and ours to let go at the end.
	function K.keep(ped: string)
		call("ENTITY::_ENSURE_ENTITY_IS_HIGH_PRIORITY", "h,b,b->", ped, true, true)
		call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", ped, Kit.KEEP_S)
		c.kept[ped] = true
		save_kept()
	end

	-- A person's map marker and name on the call.
	function K.mark(ped: string, role: string, desc: string?, on: boolean)
		if on then
			if c.marks[ped] ~= nil then
				return
			end
			c.marks[ped] = { role = role, desc = desc }
		elseif c.marks[ped] == nil then
			return
		else
			c.marks[ped] = nil
		end
		emit("police.call_person", { id = c.id, person = to_hex(ped), role = role, desc = desc, on = on })
	end

	local function vehicles_near(x: number, y: number, z: number, radius: number): { string }
		local list: { string } = {}
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return list
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, radius, set, VEHICLES) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, math.min(if ok_n and type(n) == "number" then n else 0, 32) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if ok_item then
					local ok_v, car = call("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
					if ok_v and valid(car) then
						table.insert(list, car)
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return list
	end
	K.vehicles_near = vehicles_near

	-- Makes a person or a car: queued, one at a time (the new one is found by being there
	-- after and not before). done(handle) or done(nil, why).
	function K.make(what: string, model: string, x: number, y: number, z: number, heading: number, done: (string?, string?) -> ())
		table.insert(c.queue, { what = what, model = model, x = x, y = y, z = z, heading = heading, done = done, tries = 0, asked = false })
	end

	local function near_for(q: any): { string }
		if q.what == "car" then
			return vehicles_near(q.x, q.y, q.z, 8.0)
		end
		return ctx.people_near(q.x, q.y, q.z, 6.0)
	end

	local function make_step()
		local q = c.queue[1]
		if q == nil then
			return
		end
		local function over(handle: string?, why: string?)
			table.remove(c.queue, 1)
			if handle == nil then
				K.log(string.format("couldn't make a %s (%s): %s", q.what, q.model, tostring(why)))
			end
			q.done(handle, why)
		end
		q.tries += 1
		if not q.asked then
			local ok, loaded = call("STREAMING::HAS_MODEL_LOADED", "u64->b", q.model)
			if not (ok and loaded == true) then
				call("STREAMING::REQUEST_MODEL", "u64->", q.model)
				c.models[q.model] = true
				if q.tries >= MAKE_TRIES then
					over(nil, "the model didn't load")
				end
				return
			end
			c.models[q.model] = true
			q.before = {}
			for _, e in near_for(q) do
				q.before[e] = true
			end
			local ok_c, r = call(if q.what == "car" then "VISE::_CREATE_VEHICLE" else "VISE::_CREATE_PED", "u64,v3,f32->i32",
				q.model, q.x, q.y, q.z, q.heading)
			if not ok_c then
				over(nil, "this VISE can't make one: " .. tostring(r))
			elseif r == 1 then
				q.asked, q.tries = true, 0
			elseif r ~= 0 or q.tries >= MAKE_TRIES then
				over(nil, "the game didn't take it (" .. tostring(r) .. ")")
			end
			return
		end
		for _, e in near_for(q) do
			if not q.before[e] then
				local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", e)
				if ok_m and type(model) == "string" and string.upper(model) == string.upper(q.model) then
					if q.what == "ped" then
						call("ENTITY::RESET_ENTITY_ALPHA", "h->", e)
						call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", e, true)
						K.keep(e)
					else
						c.cars[e] = true
					end
					K.log(string.format("made a %s after %d think(s)", q.what, q.tries))
					over(e, nil)
					return
				end
			end
		end
		if q.tries >= MAKE_TRIES then
			over(nil, "it didn't appear")
		end
	end

	-- A person back to their day (a call's own tasks off them).
	function K.free(ped: string)
		if not valid(ped) or dead(ped) then
			return
		end
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
		call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
		call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 0)
	end

	-- The call ends on its own (everyone got away, or it's wrapped up without you).
	function K.over(how: string, r: string?)
		engine.finish(how, r)
	end
	function K.code4(why: string)
		engine.code4(why)
	end

	local function clean(how: string, r: string?)
		if c == nil then
			return
		end
		local was = c
		if was.inst ~= nil then
			local ok, err = pcall(was.inst.clean, how)
			if not ok then
				log("clean failed: " .. tostring(err))
			end
		end
		for ped, m in was.marks do
			emit("police.call_person", { id = was.id, person = to_hex(ped), role = m.role, desc = m.desc, on = false })
		end
		for model in was.models do
			call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", model)
		end
		local announced = not was.offered
		if announced then
			emit("police.call_area", { id = was.id, on = false })
		end
		c = nil
		save_kept()
		if announced then
			emit("police.call_end", { id = was.id, how = how })
		end
		ctx.ended(how, r)
	end

	-- Dispatch's side.

	function engine.begin(kind: string, variant: string, px: number, py: number, pz: number, offered: boolean?): (number?, string?)
		if c ~= nil or DEFS[kind] == nil then
			return nil, nil
		end
		local def = DEFS[kind]()
		local plan = def.plan(K, px, py, pz, variant)
		if plan == nil then
			return nil, nil
		end
		c = { id = ctx.new_id(), kind = kind, variant = variant, def = def, plan = plan, title = plan.title or def.title,
			code = def.code or 2, offered = offered == true, started = secs(), fair = Brain.fair_time(dist(px, py, plan.x, plan.y)),
			staged = false, arrived = false, inst = nil, kept = {}, marks = {}, models = {}, cars = {}, queue = {},
			think_at = 0, keep_at = secs() + Kit.KEEP_S / 2, you = nil }
		K.id = c.id
		c.inst = def.new(K, plan, c)
		log(string.format("call %d begins: %s at %s, %.0f m off, fair time %.0f s%s", c.id, kind, plan.name, dist(px, py, plan.x, plan.y),
			c.fair, if c.offered then " (offered)" else ""))
		if not c.offered then
			c.offered = true
			engine.accept()
		end
		return c.id, plan.text
	end

	function engine.accept()
		if c == nil or not c.offered then
			return
		end
		c.offered = false
		c.started = secs()
		local me = ctx.player_ped()
		local mx, my = nil, nil
		if me ~= nil then
			mx, my = position(me)
		end
		if mx ~= nil and my ~= nil then
			c.fair = Brain.fair_time(dist(mx, my, c.plan.x, c.plan.y)) -- (from where you took it)
		end
		emit("police.call_start", { id = c.id, kind = c.kind, title = c.title, text = c.plan.text, code = c.code,
			x = c.plan.x, y = c.plan.y, z = c.plan.z })
		emit("police.call_area", { id = c.id, x = c.plan.x, y = c.plan.y, z = c.plan.z, radius = 40, on = true, title = c.title })
		log(string.format("call %d is yours: fair time %.0f s", c.id, c.fair))
	end

	function engine.active(): boolean
		return c ~= nil
	end

	function engine.where(): (number?, number?, number?)
		if c == nil then
			return nil, nil, nil
		end
		if c.inst ~= nil and c.inst.where ~= nil then
			local x, y, z = c.inst.where()
			if x ~= nil then
				return x, y, z
			end
		end
		return c.plan.x, c.plan.y, c.plan.z
	end

	function engine.arrived(): boolean
		return c ~= nil and c.arrived and (c.inst == nil or c.inst.following == nil or not c.inst.following())
	end

	-- Twice a second from Dispatch while the call is yours: staging and arrival.
	function engine.poll(_list_open: boolean, _line_free: boolean)
		if c == nil or c.offered then
			return
		end
		local me = ctx.player_ped()
		if me == nil then
			return
		end
		local mx, my, mz = position(me)
		if mx == nil or my == nil or mz == nil then
			return
		end
		local d = dist(mx, my, c.plan.x, c.plan.y)
		local late = secs() - c.started - c.fair
		if not c.staged then
			if d <= Kit.COLLISION_M then
				call("STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", c.plan.x, c.plan.y, c.plan.z)
			end
			if d <= Kit.STAGE_M then
				c.staged = true
				log(string.format("call %d staged at %.0f m: %.0f s %s: %s", c.id, d, math.abs(late),
					if late < 0 then "early" else "late", Brain.stage(late)))
				c.inst.stage(late, Brain.stage(late))
			elseif late >= Kit.MISSED_S then
				clean("missed")
				return
			end
		end
		if c.staged and not c.arrived and d <= Kit.ARRIVE_M then
			c.arrived = true
			emit("police.call_arrive", { id = c.id })
			emit("police.call_area", { id = c.id, on = false })
			log(string.format("call %d: you're at the scene (%.0f s %s)", c.id, math.abs(late), if late < 0 then "early" else "late"))
			if c.inst.arrived ~= nil then
				c.inst.arrived()
			end
		end
	end

	-- Every tick from Dispatch while a remade call runs.
	function engine.tick()
		if c == nil or c.offered then
			return
		end
		local me = ctx.player_ped()
		if me == nil then
			return
		end
		sense.tick(me)
		local now = secs()
		if now < c.think_at then
			return
		end
		local dt = math.min(now - (c.thought_at or now), 1.0)
		c.thought_at = now
		c.think_at = now + Kit.THINK_S
		c.you = sense.you(me)
		K.you = c.you
		if now >= c.keep_at then
			c.keep_at = now + Kit.KEEP_S / 2
			for ped in c.kept do
				if valid(ped) then
					call("PED::_BLOCK_PED_CLEANUP_FOR_TIME", "h,f32->", ped, Kit.KEEP_S)
				end
			end
		end
		if not c.staged or c.you == nil then
			return
		end
		make_step()
		local was = c
		local ok, err = pcall(was.inst.think, dt, now - c.started - c.fair)
		if not ok then
			log(string.format("call %d: think failed: %s", was.id, tostring(err)))
			was.fails = (was.fails or 0) + 1
			if was.fails >= 5 and c == was then
				ctx.line("Dispatch: " .. was.title .. ": handled by another unit.")
				clean("dropped")
			end
		end
	end

	function engine.brief(): any
		if c == nil or c.offered then
			return nil
		end
		local step, todo, who, away = "route", c.def.route or "Get to the scene: follow the waypoint.", nil, false
		if c.staged and c.inst.brief ~= nil then
			local s, t, w, a = c.inst.brief(c.arrived)
			if s ~= nil then
				step, todo, who, away = s, t, w, a == true
			end
		end
		return { id = c.id, step = step, todo = todo, who = who, clues = {}, found = 0, away = away }
	end

	function engine.code4(why: string): string?
		if c == nil then
			return nil
		end
		local text, r, custody = "Cleared.", "fair", false
		if c.inst ~= nil and c.staged then
			text, r, custody = c.inst.summary(true)
		elseif not c.staged then
			text, r = "Cleared before you got there.", "poor"
		end
		log(string.format("call %d Code 4 (%s): %s (%s)", c.id, why, text, r))
		emit("police.call_code4", { id = c.id, title = c.title, summary = text, rating = r })
		emit("police.radio", { line = if custody then "code4_custody" else "code4" })
		ctx.notify("Code 4", c.title .. ": " .. text, "call", "Code 4: " .. c.title)
		clean("code4", r)
		return r
	end

	function engine.event(event: string, ped: string?, p: any)
		if c ~= nil and c.inst ~= nil and c.staged and ped ~= nil then
			c.inst.event(event, ped, p)
		end
	end

	function engine.pick(_ped: string, _key: string) end

	function engine.hidden(): { string }
		return {}
	end

	function engine.finish(how: string, r: string?)
		if c ~= nil then
			log(string.format("call %d finished: %s", c.id, how))
			clean(how, r)
		end
	end

	-- People a reload left in a call: back to their day.
	function engine.clean_saved()
		local left: { [string]: boolean } = {}
		Util.load_handles(ctx.storage, "kit_people", left)
		local n = 0
		for ped in left do
			if valid(ped) and not dead(ped) then
				local _, cuffed = call("TASK::IS_PED_CUFFED", "h->b", ped)
				if cuffed ~= true then
					call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
					call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
					call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 0)
					n += 1
				end
			end
		end
		ctx.storage.remove("kit_people")
		if n > 0 then
			log(string.format("%d people a reload left in a call are back to their day", n))
		end
	end

	function engine.describe(): string
		if c == nil then
			return "kit idle"
		end
		return string.format("kit call %d %s%s, %d probes", c.id, c.kind, if c.staged then " staged" else "", sense.probes)
	end

	return engine
end

return Kit
