local Recovery = {}

Recovery.CARRIER = "0x37BBC46694970469"
Recovery.VAN = "0xFBE64412FD712CE6"
Recovery.OPERATOR = "0x70831D2253DB2CA9"

local MAX_WAIT = 42
local function distance(ax, ay, az, bx, by, bz)
	if ax == nil or ay == nil or az == nil or bx == nil or by == nil or bz == nil then
		return math.huge
	end
	return math.sqrt((ax - bx)^2 + (ay - by)^2 + (az - bz)^2)
end

function Recovery.new(ctx)
	local call, valid, pos = ctx.call, ctx.valid, ctx.position
	local marked
	local svc = {}
	local lo, hi = buffer.create(16), buffer.create(16)
	local hit, point, normal, object = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)

	local function equals(name, sig, expected, ...)
		local ok, value = call(name, sig, ...)
		return ok and value == expected
	end

	local function outdoors(h)
		return equals("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", 0, h)
			and equals("ENTITY::IS_ENTITY_IN_WATER", "h->b", false, h)
	end

	local function towable(h)
		if not valid(h) or not equals("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", true, h) or not outdoors(h)
			or not equals("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", false, h)
			or not equals("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", false, h) then
			return false
		end
		local ok, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", h)
		local checked, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", h, -1)
		return ok and type(speed) == "number" and speed <= 0.8 and checked and not valid(driver)
			and equals("VEHICLE::GET_VEHICLE_NUMBER_OF_PASSENGERS", "h->i32", 0, h)
	end

	local function deceased(h)
		return valid(h) and equals("ENTITY::IS_ENTITY_A_PED", "h->b", true, h)
			and equals("PED::IS_PED_HUMAN", "h->b", true, h)
			and equals("PED::IS_PED_A_PLAYER", "h->b", false, h)
			and equals("ENTITY::IS_ENTITY_DEAD", "h->b", true, h)
			and (ctx.pronounced == nil or ctx.pronounced(h))
			and equals("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", false, h)
			and equals("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", false, h, false, true, false)
			and outdoors(h)
	end

	local function unattached(h)
		return equals("ENTITY::IS_ENTITY_ATTACHED", "h->b", false, h)
	end

	local function nearest(origin, radius, vehicle)
		local kind = if vehicle then 2 else ctx.ped_type()
		if kind == nil then return nil end
		local ok, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok then return nil end
		local best, bestDist = nil, radius
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", origin.x, origin.y, origin.z, radius, set, kind) then
			local got, count = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			local getter = if vehicle then "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM" else "MISC::_GET_PED_FROM_INDEXED_ITEM"
			local eligible = if vehicle then towable else deceased
			for i = 0, math.min(if got and type(count) == "number" then count else 0, 32) - 1 do
				local indexed, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if not indexed then continue end
				local read, entity = call(getter, "i32->h", item)
				if not read or not eligible(entity) or not unattached(entity) then continue end
				local x, y, z = pos(entity)
				local d = distance(origin.x, origin.y, origin.z, x, y, z)
				if d < bestDist then best, bestDist = entity, d end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return best
	end

	function svc.mark(me)
		marked = nil
		local x, y, z = pos(me)
		if x ~= nil and y ~= nil and z ~= nil and outdoors(me)
			and equals("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", false, me, false, true, false) then
			marked = nearest({ x = x, y = y, z = z }, 8, true)
		end
		return marked ~= nil
	end

	-- For the radio's unit strip: is there something here for a crew? Marks nothing.
	function svc.towable_near(me)
		local x, y, z = pos(me)
		if x == nil or y == nil or z == nil or not equals("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", false, me, false, true, false)
			or not outdoors(me) then
			return false
		end
		return nearest({ x = x, y = y, z = z }, 8, true) ~= nil
	end

	function svc.body_near(me)
		local x, y, z = pos(me)
		if x == nil or y == nil or z == nil or not outdoors(me) then return false end
		return nearest({ x = x, y = y, z = z }, 12, false) ~= nil
	end

	function svc.prepare(me, kind, explicit)
		local x, y, z = pos(me)
		if x == nil or y == nil or z == nil or not outdoors(me) then
			return nil, "Recovery needs an outdoor location."
		end
		local tow = kind == "tow"
		local target = explicit or (if tow then marked else nearest({ x = x, y = y, z = z }, 12, false))
		local eligible = if tow then towable else deceased
		if not eligible(target) or not unattached(target) then
			return nil, if tow then "Mark an empty, stationary civilian vehicle first." else "No one nearby has been pronounced dead. Request an ambulance first."
		end
		local tx, ty, tz = pos(target)
		if distance(x, y, z, tx, ty, tz) > (if explicit or not tow then 18 else 120) then
			return nil, "Recovery target is out of range."
		end
		local mx, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", target)
		if not mx or type(model) ~= "string" then return nil, "Could not identify the recovery target." end
		return { target = target, model = model, origin = { x = tx, y = ty, z = tz }, kind = kind, stage = "park", step = 0, cargo = {}, pending = nil }
	end

	local function same_entity(h, model)
		return valid(h) and equals("ENTITY::GET_ENTITY_MODEL", "h->u64", model, h)
	end

	local function attached(h, parent)
		return valid(h) and valid(parent)
			and equals("ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY", "h,h->b", true, h, parent)
	end

	local function attach(h, parent, x, y, z, ped)
		return call("ENTITY::ATTACH_ENTITY_TO_ENTITY", "h,h,i32,v3,v3,b,b,b,b,i32->", h, parent, -1,
			x, y, z, 0, 0, 0, false, false, false, ped, 2)
	end

	local function bounds(model)
		buffer.fill(lo, 0, 0)
		buffer.fill(hi, 0, 0)
		if not call("MISC::GET_MODEL_DIMENSIONS", "u64,buf,buf->", model, lo, hi) then return nil end
		local rear, bottom = buffer.readf32(lo, 4), buffer.readf32(lo, 8)
		local width = buffer.readf32(hi, 0) - buffer.readf32(lo, 0)
		local length, top = buffer.readf32(hi, 4) - rear, buffer.readf32(hi, 8)
		if width > 0 and length > 0 and top > bottom then return rear, bottom, width, length, top end
		return nil
	end

	local function ray(from, to, flags, ignore)
		local ok, test = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
			"v3,v3,i32,h,i32->i32", from[1], from[2], from[3], to[1], to[2], to[3], flags, ignore, 7)
		if not ok or type(test) ~= "number" or test <= 0 then return nil end
		buffer.fill(hit, 0, 0)
		buffer.fill(object, 0, 0)
		local ready, state = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->u32",
			test, hit, point, normal, object, false)
		if not ready or state ~= 2 then return nil end
		return buffer.readu32(hit, 0) ~= 0, buffer.readstring(object, 0, 16), buffer.readf32(point, 8), buffer.readf32(normal, 8)
	end

	local function world(car, x, y, z)
		local ok, a, b, c = call("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", "h,v3->v3", car, x, y, z)
		if ok and type(a) == "number" and type(b) == "number" and type(c) == "number" then return { a, b, c } end
		return nil
	end

	local function deck(car, loadModel, target)
		local _, carBottom, width, length, top = bounds(loadModel)
		local rear, carrierBottom, carrierWidth, carrierLength, carrierTop = bounds(Recovery.CARRIER)
		if rear == nil or carBottom == nil or width > math.min(2.8, carrierWidth) or length > math.min(6.2, carrierLength - 1.4)
			or top - carBottom > 2.8 then return nil end
		local y = rear + length / 2 + 0.25
		local center = world(car, 0, y, 0)
		if center == nil then return nil end
		local tx, ty, tz = pos(target)
		if distance(tx, ty, tz, table.unpack(center)) > 15 then return nil end
		local deckHeight
		for _, fraction in { -0.29, 0.29 } do
			local side = width * fraction
			for _, along in { -length * 0.25, length * 0.25 } do
				local from = world(car, side, y + along, carrierTop + 0.2)
				local to = world(car, side, y + along, carrierBottom)
				if from == nil or to == nil then return nil end
				local didHit, entity, z, up = ray(from, to, 2, target)
				if didHit ~= true or entity ~= car or up < 0.84 or (deckHeight ~= nil and math.abs(deckHeight - z) > 0.28) then
					return nil
				end
				deckHeight = z
			end
		end
		local height = deckHeight - center[3] - carBottom + 0.06
		local dx, dy = center[1] - tx, center[2] - ty
		local span = math.sqrt(dx^2 + dy^2)
		if span > 0.5 then
			for _, side in { -width * 0.45, 0, width * 0.45 } do
				local sx, sy = -dy * side / span, dx * side / span
				local clear, block = ray({ tx + sx, ty + sy, tz + 0.45 },
					{ center[1] + sx, center[2] + sy, deckHeight + 0.45 }, 31, target)
				if clear == nil or (clear and block ~= car) then return nil end
			end
		end
		return y, height
	end

	local function unload(u)
		local data = u.data.recovery
		if data == nil then return end
		if data.pending ~= nil then
			local p = data.pending
			if attached(p.target, p.parent) then call("ENTITY::DETACH_ENTITY", "h,b,b->", p.target, true, true) end
			data.pending = nil
		end
		for _, entity in data.cargo do
			if attached(entity, u.car) then call("ENTITY::DETACH_ENTITY", "h,b,b->", entity, true, true) end
		end
		table.clear(data.cargo)
	end

	function svc.cancel(u)
		if u.data.recovery ~= nil and not u.data.recovery.done then
			unload(u)
			u.data.recovery.done = true
		end
	end

	function svc.reset()
		marked = nil
	end

	function svc.poll(u)
		local data, car, worker = u.data.recovery, u.car, u.crew[1]
		if data == nil or data.done then return end
		local function conclude(ok, reason)
			if not ok then unload(u) end
			data.done = true
			ctx.complete(data.kind, data.originTarget or data.target, ok, reason)
			ctx.dismiss(u, reason)
		end
		if u.phase == "gone" then
			conclude(false, "Recovery unit could not complete the collection.")
			return
		end
		if u.phase == "leaving" then
			if data.stage ~= "depart" then unload(u); data.done = true; return end
			for _, entity in data.cargo do
				if not attached(entity, car) then conclude(false, "The recovery load was lost."); return end
			end
			local x, y, z = pos(car)
			if distance(data.origin.x, data.origin.y, data.origin.z, x, y, z) > 45 and u.driving_off then
				conclude(true, if data.kind == "tow" then "The carrier cleared the scene with the vehicle."
					else string.format("Coroner cleared the scene with %d deceased.", #data.cargo))
			end
			return
		end
		if u.phase ~= "there" then return end
		data.step += 1
		if not valid(car) or not valid(worker) then
			conclude(false, "Recovery crew or vehicle is unavailable.")
			return
		end
		local tow = data.kind == "tow"
		local target = data.target
		local function depart()
			data.stage = "depart"
			ctx.line(if tow then "Vehicle secured. The carrier is moving out." else "Coroner loading complete. The van is moving out.")
			ctx.dismiss(u, "recovery departure")
		end
		if data.step > MAX_WAIT then
			if #data.cargo > 0 and data.pending == nil then depart()
			else conclude(false, "Recovery timed out. Check the scene and request another unit.") end
			return
		end
		if data.stage == "verify" then
			if not same_entity(target, data.model) or not attached(target, car) or not towable(target) then
				conclude(false, "The carrier could not secure that vehicle.")
			elseif data.step >= 3 then
				table.insert(data.cargo, target)
				data.pending = nil
				depart()
			end
			return
		end
		if data.stage == "verify_body" then
			if not deceased(target) or not attached(target, car) then
				conclude(false, "Coroner could not secure the deceased in the van.")
				return
			end
			table.insert(data.cargo, target)
			data.pending = nil
			local nextBody = if #data.cargo < 3 then nearest(data.origin, 14, false) else nil
			if nextBody ~= nil then
				local matched, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", nextBody)
				if matched and type(model) == "string" then
					data.target, data.model, data.stage, data.step = nextBody, model, "walk", 0
					return
				end
			end
			depart()
			return
		end
		if data.stage ~= "carry" and (not same_entity(target, data.model) or not unattached(target)
			or not (if tow then towable(target) else deceased(target))) then
			if #data.cargo > 0 then depart() else conclude(false, "Recovery target moved or is no longer eligible.") end
			return
		end
		local cx, cy, cz = pos(car)
		local tx, ty, tz = pos(target)
		if data.stage == "park" then
			if distance(data.origin.x, data.origin.y, data.origin.z, tx, ty, tz) > 5 then
				conclude(false, "The target moved from the pickup point.")
				return
			end
			local speedOk, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
			if not speedOk or type(speed) ~= "number" or speed > 0.65 then return end
			if distance(cx, cy, cz, tx, ty, tz) > 18 then conclude(false, "The recovery unit could not park close enough."); return end
			if tow then
				local y, z = deck(car, data.model, target)
				if y == nil or z == nil then
					conclude(false, "The carrier could not confirm a clear, level load path.")
					return
				end
				data.pending = { target = target, parent = car }
				if not attach(target, car, 0, y, z, false) then conclude(false, "The carrier attachment was refused."); return end
				data.stage, data.step = "verify", 0
			else
				data.originTarget = target
				data.stage, data.step = "walk", 0
				ctx.out(u)
			end
		elseif data.stage == "walk" then
			local wx, wy, wz = pos(worker)
			if distance(wx, wy, wz, tx, ty, tz) <= 2 then
				data.pending = { target = target, parent = worker }
				if not attach(target, worker, 0, 0.42, 0.32, true) then conclude(false, "Coroner could not lift the deceased."); return end
				data.stage, data.step = "carry", 0
			elseif data.step % 8 == 2 then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", worker, target, 9000, 1.3, 1.4)
			end
		elseif data.stage == "carry" then
			if not same_entity(target, data.model) or not deceased(target) or not attached(target, worker) then
				conclude(false, "Coroner transfer was interrupted.")
				return
			end
			local wx, wy, wz = pos(worker)
			if distance(wx, wy, wz, cx, cy, cz) <= 4 then
				local slot = #data.cargo
				if not attach(target, car, if slot == 0 then -0.4 else 0.4, -1.4, 0.35, true) then
					conclude(false, "Coroner could not load the van.")
					return
				end
				data.pending.parent = car
				data.stage, data.step = "verify_body", 0
			elseif data.step % 8 == 1 then
				call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", worker, car, 9000, 2.7, 1.4)
			end
		end
	end

	return svc
end

return Recovery
