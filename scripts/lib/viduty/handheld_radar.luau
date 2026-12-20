local Radar = require("viduty/radar")
local Handheld = {}
local attackControls = { 0x07CE1E61, 0x215BD5F2, 0x72C288E6, 0x1BFC061D }

local function controls(read, call)
	local usingPad = read("pad_is_down", "LT")
	local usingMouse = read("is_down", "MOUSE2")
	for _, action in attackControls do
		call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, action, true)
	end
	if not usingPad and not usingMouse then return false, false end
	call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, 0xE30CD707, true)
	return (usingPad and read("pad_just_pressed", "RT")) or (usingMouse and read("just_pressed", "MOUSE1")),
		(usingPad and read("pad_just_pressed", "X")) or (usingMouse and read("just_pressed", "R"))
end

function Handheld.new(ctx)
	local call, vise = ctx.call, ctx.vise
	local tool = {}
	local carrier, reading
	local sampleMs, noticeMs = 0, 0
	local hit, point, normal, entity = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
	local range = 100

	local function sample(me)
		local pos, x, y, z = call("CAMERA::GET_GAMEPLAY_CAM_COORD", "->v3")
		local rot, pitch, _, yaw = call("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", 2)
		if not pos or not rot or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number"
			or type(pitch) ~= "number" or type(yaw) ~= "number" then return nil end
		local dx, dy, dz = -math.sin(yaw) * math.cos(pitch), math.cos(yaw) * math.cos(pitch), math.sin(pitch)
		local cast, probe = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
			"v3,v3,i32,h,i32->i32", x, y, z, x + dx * range, y + dy * range, z + dz * range, -1, me, 0)
		if not cast or type(probe) ~= "number" or probe <= 0 then return nil end
		buffer.fill(hit, 0, 0)
		buffer.fill(entity, 0, 0)
		local ok, result = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32",
			probe, hit, point, normal, entity, false)
		if not ok or result ~= 2 or buffer.readu32(hit, 0) == 0 then return nil end
		local car = buffer.readstring(entity, 0, 16)
		if not vise.native.handle_valid(car) then return nil end
		local isVehicle, vehicle = call("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", car)
		if not isVehicle or vehicle ~= true then return nil end
		local driver = ctx.driver(car, me)
		if driver == nil then return nil end
		local read, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", car)
		local limitOk, limit = call("VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE", "h,b->f32", car, false)
		local metric = ctx.metric()
		local text = if read and type(speed) == "number" then Radar.format(speed, metric) else nil
		if text == nil then return nil end
		local violation = if limitOk and type(limit) == "number" then Radar.citation(speed, limit, metric) else nil
		return { car = car, driver = driver, speed = speed, limit = if limitOk then limit else nil, text = text,
			limitText = if limitOk and type(limit) == "number" and limit >= 2 and limit <= 45 then Radar.format(limit, metric) else nil,
			violation = violation }
	end

	function tool.active()
		return carrier ~= nil
	end

	function tool.holster()
		carrier, reading = nil, nil
		sampleMs, noticeMs = 0, 0
	end

	function tool.toggle(me)
		if carrier == me then
			tool.holster()
			ctx.status("Handheld radar put away.")
			return
		end
		local ok, onFoot = call("PED::IS_PED_ON_FOOT", "h->b", me)
		if not ok or onFoot ~= true then
			ctx.status("Get out of the vehicle to equip the handheld radar.")
			return
		end
		carrier = me
		ctx.status("Radar ready. Hold LT or right mouse to aim. RT or left mouse to clock. X or R while aiming requests enforcement.")
	end

	function tool.tick(me, dt, read)
		if carrier == nil then return end
		if carrier ~= me then tool.holster(); return end
		local ok, onFoot = call("PED::IS_PED_ON_FOOT", "h->b", me)
		local checked, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", me)
		if not ok or onFoot ~= true or not checked or dead ~= false then tool.holster(); return end
		local scan, request = false, false
		if read ~= nil then scan, request = controls(read, call) end
		sampleMs += dt
		noticeMs += dt
		if reading and sampleMs > 8000 then reading = nil end
		if scan and noticeMs >= 200 then
			noticeMs = 0
			reading = sample(me)
			sampleMs = 0
			if reading then
				ctx.status("Radar: " .. reading.text .. (if reading.limitText then " | Limit " .. reading.limitText else ""))
			else
				ctx.status("No eligible vehicle in the radar sight.")
			end
		end
		if request then
			if reading == nil then
				ctx.status("Clock a vehicle before requesting enforcement.")
			elseif reading.violation == nil then
				ctx.status("Enforcement requires a reading above a known speed limit.")
			else
				local current = reading
				reading = nil
				if ctx.dispatch(me, current) then tool.holster() end
			end
		end
	end

	return tool
end

return Handheld
