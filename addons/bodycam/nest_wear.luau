-- NEST WREN 2, worn: the camera itself on your chest while you are on duty.
--
-- A model of the WREN 2 (the Nest body camera of the Bodycam mod) sits on
-- the right of your chest, facing ahead and moving with your body, where the
-- Bodycam view sits. With viDuty it is there while you are on duty; see
-- SETTINGS.wear.
--
-- How (game version 1.0.2.1):
--   the camera is the game prop prop_am_camera_action_01a with its model
--   swapped: mods\stream\prop_am_camera_action_01a.zdr (built from
--   model\nest_wren2.obj, see the README) is streamed by vise-vfs instead of
--   the game's own. Without that file you wear the game's small action camera.
--   The script spawns the prop (VISE::_CREATE_OBJECT), finds it
--   (OBJECT::GET_CLOSEST_OBJECT_OF_TYPE) and pins it to your chest bone
--   (ENTITY::ATTACH_ENTITY_TO_ENTITY), checking that every pin holds
--   (ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY). The bone's own axes are not known, so
--   the script measures them: it pins the camera at the bone and reads the
--   camera's axes (ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS). The
--   camera's place is given from the bone itself: out through your chest, up
--   the line to your neck (the next bone, fixed to the chest bone) and to
--   your right. Your body's own position is not used for it: standing "still"
--   the chest sways and twists a good 10 degrees against it, and a place
--   measured from it lands centimetres off, or on the wrong side of your
--   chest when you are turned. Which of the bone's axes points to your right
--   is read over a few looks and kept between games, as is how the game reads
--   a turn (its unit and axis order).
--   viDuty says when you go on or off duty (vise.events "police.duty"); on
--   its first tick this script asks (vise.events "police.ask_stopped").
--
-- Install: this file in the game's VISE scripts folder (VISE v0.5.2 or newer),
-- and, for the WREN 2 model, prop_am_camera_action_01a.zdr in mods\stream
-- (with vise-vfs.asi).
--
-- vise.log lines start with "nest_wear: ".

-- Settings: change a value and save the file; VISE reloads the script.
local SETTINGS = {
	-- When you wear the camera: "duty" (while viDuty has you on duty),
	-- "always", or "never".
	wear = "duty",

	-- Where the camera's middle sits, in metres from your chest bone (the top
	-- of your spine, at the back of your chest): to your right, out through
	-- your chest to the front, and up the line to your neck. From the bone,
	-- the camera keeps its spot on your shirt however you stand, turn or
	-- lean. If it sinks into your chest, raise `out`; if it floats in front
	-- of you, lower it.
	side = 0.08,
	out = 0.195,
	up = 0.037,

	-- How far it leans, in degrees, against that line to your neck (which
	-- itself leans about 17 degrees forward when you stand, so -17 is
	-- upright): its top away from your chest (positive) or into it, and its
	-- top to your right (positive) or left. The chest slopes back toward the
	-- collar, so the camera's top leans in a little more.
	pitch = -23.5,
	roll = 0,

	-- Fit it by hand while you wear it, watching it: F4 starts, then
	-- Page Up / Page Down move it out from your chest or in (3 mm a press),
	-- Home / End lean its top out or in (2 degrees), Insert / Delete move it
	-- up or down (5 mm), Backspace undoes the whole hand fit, and F4 again
	-- keeps it. The hand fit is added to the numbers above and kept between
	-- games. "" for no key.
	fit_key = "F4",
}

local LOG = "nest_wear: "
-- Its own model (mods/stream/addon/nest_wren2.zdr + .ztyp) when the game
-- knows it, else the stock prop the camera model stands in for
-- (mods/stream/prop_am_camera_action_01a.zdr).
local MODELS = { "nest_wren2", "prop_am_camera_action_01a" }
local model_i = 0 -- 0: not chosen yet
local MODEL = ""
local MISSES_BEFORE_STOCK = 2 -- spawns of its own model that never came before the stock one is used
local OFFSET = "ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS"
local ATTACH_SIG = "h,h,i32,v3,v3,b,b,b,b,i32->"
local LIFT = 0.038 -- the camera's middle above the model's origin
local BONES_MOST = 400
local FIND_RADIUS = 1.5 -- around the spot: a camera an earlier load of this script left on you
local SPAWN_WAIT_S = 6 -- a spawn not found by then is asked for again
-- A request that is still loading arrives later (VISE::_CREATE_OBJECT does not
-- give the object back): every request is remembered this long, the first
-- camera to arrive is worn and any later one is deleted. Cameras are asked
-- for as static props, which the game makes with their origin at the very
-- spot asked for (in mid-air at your chest): a camera of the model this close
-- to a spot asked for is the answer to that request.
local PENDING_S = 300
local REPLY_RADIUS = 0.1
local PIN_TRIES = 3 -- pins that do not hold before the camera is given up
local DELETE_TRIES = 5 -- deletes of a camera the game still shows afterwards
local SWEEP_S = 1
local SPAWN_TRIES = 4
-- At game start vise-vfs swaps the model in only once it has hooked the
-- game's streaming, which can be seconds after scripts start: a camera asked
-- for before that loads the game's own model, and vise-vfs then leaves the
-- stock one in for the whole game ("skipped_loaded"). So while the model is
-- not loaded yet, the first camera waits until the script has run this long.
local START_WAIT_S = 30
local SETTLE_TICKS = 2 -- ticks after a pin before the camera's axes are read
local SETTLE_S = 0.12
local STILL_S = 0.6 -- standing still this long before measuring
local TEST_TURN = { 25, 40, 55 } -- tells the game's unit and axis order apart
local TEST_OFFSET = { 0.05, 0.10, 0.15 } -- and the frame an offset is in
local ORDERS = { 2, 0, 1, 3, 4, 5 } -- rotation orders to try, the usual one first
local MATCH = 0.1 -- how close a reading must come to count
local FRAME_NEAR = 0.05 -- a test pin's offset frame: the bone found this close
local UNDECIDED_MOST = 3 -- test pins whose frame could not be told before the next order is tried
local CHECK_S = 1
local BONE_AT = "ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE"
local LOOKS = 6 -- looks at which bone axis points to your right before it is kept
local LOOK_S = 1

local function log(m: string)
	vise.log(LOG .. m)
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

local function number(name: string, default: number, low: number, high: number): number
	local v = (SETTINGS :: any)[name]
	if type(v) == "number" and v == v then
		return math.clamp(v, low, high)
	end
	log("setting " .. name .. " should be a number: using " .. tostring(default))
	return default
end
local function word(name: string, default: string, allowed: { string }): string
	local v = (SETTINGS :: any)[name]
	if type(v) == "string" and table.find(allowed, v) ~= nil then
		return v
	end
	log("setting " .. name .. " is not one of its values: using " .. default)
	return default
end

local S = {
	wear = word("wear", "duty", { "duty", "always", "never" }),
	side = number("side", 0.08, -0.3, 0.3),
	out = number("out", 0.195, -0.3, 0.5),
	up = number("up", 0.037, -0.5, 0.5),
	pitch = math.rad(number("pitch", -23.5, -80, 80)),
	roll = math.rad(number("roll", 0, -60, 60)),
	fit_key = if type((SETTINGS :: any).fit_key) == "string" then (SETTINGS :: any).fit_key :: string else "F4",
}

-- The hand fit (SETTINGS.fit_key): added to the settings, kept between games.
local hand: { [string]: number } = { forward = 0, pitch = 0, height = 0 } -- metres, degrees, metres
do
	local v = vise.storage.get("hand")
	if type(v) == "string" then
		local f, p, h = string.match(v, "^([^|]+)|([^|]+)|([^|]+)$")
		hand.forward, hand.pitch, hand.height = tonumber(f) or 0, tonumber(p) or 0, tonumber(h) or 0
	end
end
local HAND_STEP: { [string]: number } = { forward = 0.003, pitch = 2, height = 0.005 }
local HAND_MOST: { [string]: number } = { forward = 0.08, pitch = 40, height = 0.15 }

-- Vectors and 3 x 3 matrices (columns are axes: m[row][column]).
type V = { number }
type M = { { number } }
local function sub(a: V, b: V): V
	return { a[1] - b[1], a[2] - b[2], a[3] - b[3] }
end
local function add(a: V, b: V, k: number?): V
	local s = k or 1
	return { a[1] + b[1] * s, a[2] + b[2] * s, a[3] + b[3] * s }
end
local function dot(a: V, b: V): number
	return a[1] * b[1] + a[2] * b[2] + a[3] * b[3]
end
local function len(a: V): number
	return math.sqrt(dot(a, a))
end
local function cols(x: V, y: V, z: V): M
	return { { x[1], y[1], z[1] }, { x[2], y[2], z[2] }, { x[3], y[3], z[3] } }
end
local function col(m: M, c: number): V
	return { m[1][c], m[2][c], m[3][c] }
end
local function mul(a: M, b: M): M
	local out = {}
	for r = 1, 3 do
		out[r] = {}
		for c = 1, 3 do
			out[r][c] = a[r][1] * b[1][c] + a[r][2] * b[2][c] + a[r][3] * b[3][c]
		end
	end
	return out
end
local function tr(a: M): M
	return { { a[1][1], a[2][1], a[3][1] }, { a[1][2], a[2][2], a[3][2] }, { a[1][3], a[2][3], a[3][3] } }
end
local function apply(a: M, v: V): V
	return { dot(a[1], v), dot(a[2], v), dot(a[3], v) }
end
local function apart(a: M, b: M): number
	local s = 0
	for r = 1, 3 do
		for c = 1, 3 do
			s += (a[r][c] - b[r][c]) ^ 2
		end
	end
	return math.sqrt(s)
end
local function turn_about(axis: number, a: number): M
	local c, s = math.cos(a), math.sin(a)
	if axis == 1 then
		return { { 1, 0, 0 }, { 0, c, -s }, { 0, s, c } }
	elseif axis == 2 then
		return { { c, 0, s }, { 0, 1, 0 }, { -s, 0, c } }
	end
	return { { c, -s, 0 }, { s, c, 0 }, { 0, 0, 1 } }
end
-- Turn orders: about axis p[1] first, then p[2], then p[3] (each about the
-- fixed axes): m = R(p3) R(p2) R(p1). `ang` is by axis (x, y, z), radians.
local PERMS = { { 1, 2, 3 }, { 1, 3, 2 }, { 2, 1, 3 }, { 2, 3, 1 }, { 3, 1, 2 }, { 3, 2, 1 } }
local function compose(p: { number }, ang: V): M
	return mul(turn_about(p[3], ang[p[3]]), mul(turn_about(p[2], ang[p[2]]), turn_about(p[1], ang[p[1]])))
end
local function decompose(p: { number }, m: M): V
	local i, j, k = p[1], p[2], p[3]
	local s = if (j - i) % 3 == 1 then 1 else -1
	local ang = { 0, 0, 0 }
	ang[j] = math.asin(math.clamp(-s * m[k][i], -1, 1))
	ang[i] = math.atan2(s * m[k][j], m[k][k])
	ang[k] = math.atan2(s * m[j][i], m[i][i])
	return ang
end

-- How this game reads an attach: rotation order, unit, axis order, and the
-- frame of the offset ("bone" or "self"). Kept between games.
type Fit = { order: number, unit: string, perm: number, frame: string }
local function fit_load(): Fit?
	local v = vise.storage.get("fit")
	if type(v) ~= "string" then
		return nil
	end
	local o, u, p, f = string.match(v, "^(%d)|(%a+)|(%d)|(%a+)$")
	if o == nil then
		return nil
	end
	return { order = tonumber(o) :: number, unit = u :: string, perm = tonumber(p) :: number, frame = f :: string }
end
local fit: Fit? = fit_load()

local function player(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and type(ped) == "string" and vise.native.handle_valid(ped) then
		return ped
	end
	return nil
end

local function exists(e: string): boolean
	local ok, yes = call("ENTITY::DOES_ENTITY_EXIST", "h->b", e)
	return ok and yes == true
end

-- An entity's place and axes in the world, read from three points of it.
type Frame = { o: V, m: M }
local function frame(e: string): Frame?
	local pts = {}
	for i, at in { { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } } do
		local ok, x, y, z = call(OFFSET, "h,v3->v3", e, at[1], at[2], at[3])
		if not ok or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
			return nil
		end
		pts[i] = { x, y, z }
	end
	return { o = pts[1], m = cols(sub(pts[2], pts[1]), sub(pts[3], pts[1]), sub(pts[4], pts[1])) }
end

-- The chest bone: the top of the spine at chest height. The spine is a run of
-- bones on the body's middle line, each the next index and 4-20 cm above the
-- one before. Helper bones near it on the middle line (on the player 116 and
-- 198, at 0.45-0.46 m) do not bend with the chest: a camera pinned to one
-- stays upright and floats off you when you lean or crouch.
local function chest_bone(ped: string, body: Frame): (number?, boolean)
	local mid: { [number]: number } = {} -- bones on the middle line: index -> height
	local missing, read = 0, 0
	local inv = tr(body.m)
	for i = 0, BONES_MOST - 1 do
		local ok, x, y, z = call("ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE", "h,i32->v3", ped, i)
		if not ok or type(x) ~= "number" or (x == 0 and y == 0 and z == 0) then
			missing += 1
			if missing >= 8 then
				break
			end
		else
			missing = 0
			read += 1
			local l = apply(inv, sub({ x, y, z }, body.o))
			-- standing, the chest sways a good 3 cm to either side
			if math.abs(l[1]) < 0.06 and math.abs(l[2]) < 0.14 then
				mid[i] = l[3]
			end
		end
	end
	local function step(i: number): boolean -- bone i is 4-20 cm above bone i - 1, both on the middle line
		local a, b = mid[i], mid[i - 1]
		return a ~= nil and b ~= nil and a - b >= 0.04 and a - b <= 0.2
	end
	local best, best_z, how = nil, -1, "the top of the spine"
	for i, z in mid do
		if z > 0.27 and z < 0.46 and z > best_z and step(i) and step(i - 1) then
			best, best_z = i, z
		end
	end
	if best == nil then
		how = "no spine seen: the highest on the middle line"
		for i, z in mid do
			if z > 0.27 and z < 0.46 and z > best_z then
				best, best_z = i, z
			end
		end
	end
	local line: { string } = {}
	for i = 0, BONES_MOST - 1 do
		local z = mid[i]
		if z ~= nil and z > 0 and z < 0.7 and #line < 24 then
			table.insert(line, string.format("%d@%.2f", i, z))
		end
	end
	log(string.format("chest bone %s of %d read (%.2f up, %s); middle line: %s", tostring(best), read, best_z, how,
		table.concat(line, " ")))
	return best, best ~= nil and how == "the top of the spine"
end

-- Roughly where the camera hangs, in the world: where one is asked for and
-- where one left by an earlier load of this script is looked for.
local function spot(body: Frame): V
	return add(add(add(body.o, col(body.m, 1), 0.08), col(body.m, 2), 0.15), col(body.m, 3), 0.40)
end

local function unit_of(u: string): number
	return if u == "deg" then 180 / math.pi else 1
end

local obj: string? = nil
local ped_of: string? = nil
local bone: number? = nil
local stage = "none" -- none, spawning, zero, test, final, worn
local tries = 0
local next_spawn = 0
local spawned_s = 0
local pending: { { at: V, t: number, model: string } } = {} -- where cameras were asked for, when, and which model
local since_sweep = 0
local pinned_ticks = 0
local pinned_s = 0
local order_try = 1
local bone_m: Frame? = nil -- the bone's axes, read with the camera pinned at it
local bone_fresh = false -- the bone was read again, standing still, for this measuring
-- Your chest in the chest bone's own terms: `u` is the line to the next bone
-- up (the neck) in the bone's frame and `n` its length, `k` and `s` the bone
-- axis that points to your right and its sign. `sure`: read over LOOKS looks.
type Chest = { bone: number, k: number, s: number, u: V, n: number, sure: boolean, looks: number, votes: { [number]: number } }
local chest: Chest? = nil
local pin_loc: M? = nil -- the camera's axes in the bone's frame, as pinned
local look_s = 0
local fitting = false -- fitting by hand (SETTINGS.fit_key)
local still_s = 0
local clock = 0
local since_check = 0
local on_duty = false
local asked = false
local told_wait = false
local told_busy = false
local pin_fails = 0 -- pins in a row that did not hold
local undecided = 0 -- test pins whose offset frame could not be told
local leftover: { { h: string, tries: number } } = {} -- deleted cameras the game still showed

-- Your chest's own axes in the chest bone's frame (columns: to your right,
-- out through your chest, up the line to your neck).
local function chest_axes(c: Chest): M
	local u = c.u
	local r = { 0, 0, 0 }
	r[c.k] = c.s
	r = add(r, u, -dot(r, u))
	local l = len(r)
	r = { r[1] / l, r[2] / l, r[3] / l }
	return cols(r, { u[2] * r[3] - u[3] * r[2], u[3] * r[1] - u[1] * r[3], u[1] * r[2] - u[2] * r[1] }, u)
end

-- Where the camera should be, in the chest bone's frame: the model's origin
-- and axes. Nothing here depends on how you stand.
local function chest_pin(c: Chest): (V, M)
	local axes = chest_axes(c)
	local pitch = S.pitch + math.rad(hand.pitch)
	local a = mul(turn_about(2, S.roll), turn_about(1, -pitch))
	local middle = { S.side, S.out + hand.forward, S.up + hand.height }
	return apply(axes, add(middle, col(a, 3), -LIFT)), mul(axes, a)
end

-- The next bone up from the chest bone (the neck), in the bone's frame. It is
-- fixed to the chest bone: the same whatever you do.
local function next_bone(ped: string, b: Frame): V?
	if bone == nil then
		return nil
	end
	local ok, x, y, z = call(BONE_AT, "h,i32->v3", ped, bone + 1)
	if not ok or type(x) ~= "number" or (x == 0 and y == 0 and z == 0) then
		return nil
	end
	local n = apply(tr(b.m), sub({ x, y, z }, b.o))
	local l = len(n)
	return if l >= 0.04 and l <= 0.25 then n else nil
end

-- Which of the bone's axes points to your right: of the two that lie across
-- the line to your neck, the one closest to your body's right. Good while
-- your chest is turned less than 45 degrees against your body.
local function sideways(body: Frame, bm: M, u: V): (number, number)
	local along = 1
	for c = 2, 3 do
		if math.abs(u[c]) > math.abs(u[along]) then
			along = c
		end
	end
	local rb = mul(tr(body.m), bm)
	local k, most = 1, -1
	for c = 1, 3 do
		if c ~= along and math.abs(rb[1][c]) > most then
			k, most = c, math.abs(rb[1][c])
		end
	end
	return k, if rb[1][k] < 0 then -1 else 1
end

-- Is this kept chest the one worn now? The bone matches and, while you
-- stand still (moving, the camera's place is read a frame behind the bones),
-- so does the line to the neck.
local function same_chest(c: Chest, n: V?): boolean
	if c.bone ~= bone then
		return false
	end
	if still_s < STILL_S or c.n == 0 then
		return true
	end
	if n == nil then
		return false
	end
	local l = len(n)
	return math.abs(l - c.n) < 0.012 and dot(n, c.u) / l > 0.995
end

local function chest_load(): Chest?
	local v = vise.storage.get("chest")
	if type(v) ~= "string" then
		return nil
	end
	local p: { number } = {}
	for part in string.gmatch(v, "[^|]+") do
		local x = tonumber(part)
		if x == nil then
			return nil
		end
		table.insert(p, x)
	end
	if #p ~= 7 or p[2] < 1 or p[2] > 3 or (p[3] ~= 1 and p[3] ~= -1) or len({ p[4], p[5], p[6] }) < 0.9 then
		return nil
	end
	return { bone = p[1], k = p[2], s = p[3], u = { p[4], p[5], p[6] }, n = p[7], sure = true, looks = LOOKS, votes = {} }
end
local kept_chest: Chest? = chest_load()
local function chest_keep(c: Chest)
	c.sure = true
	kept_chest = c
	local function r4(x: number): number
		return math.floor(x * 10000 + 0.5) / 10000 + 0 -- no "-0.0000"
	end
	if vise.storage.set("chest", string.format("%d|%d|%d|%.4f|%.4f|%.4f|%.4f", c.bone, c.k, c.s, r4(c.u[1]), r4(c.u[2]), r4(c.u[3]), c.n)) == false then
		log("storage would not keep your chest's terms: used now, read again next game")
	end
	log(string.format("your chest in the bone's terms, kept: bone %d, its axis %d (%+d) points to your right, the neck %.1f cm along %.3f %.3f %.3f",
		c.bone, c.k, c.s, c.n * 100, c.u[1], c.u[2], c.u[3]))
end

-- Pins the camera to the bone. False when the call failed; whether a pin
-- held is read once it settled (holds).
local function pin(off: V, rot: V, order: number): boolean
	pinned_ticks, pinned_s = 0, 0
	return (call("ENTITY::ATTACH_ENTITY_TO_ENTITY", ATTACH_SIG, obj, ped_of, bone or -1,
		off[1], off[2], off[3], rot[1], rot[2], rot[3], false, false, false, false, order))
end

local function settled(): boolean
	return pinned_ticks >= SETTLE_TICKS and pinned_s >= SETTLE_S
end

local function attached(h: string): boolean
	local ok, yes = call("ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY", "h,h->b", h, ped_of)
	return ok and yes == true
end

-- Detaches and deletes a camera; one the game still shows afterwards is
-- deleted again later (up to DELETE_TRIES times).
local function drop(h: string)
	if not exists(h) then
		return
	end
	call("ENTITY::DETACH_ENTITY", "h,b,b->", h, false, false)
	call("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(h))
	if exists(h) then
		table.insert(leftover, { h = h, tries = 1 })
	end
end

local function drop_leftover()
	local keep = {}
	for _, e in leftover do
		if exists(e.h) then
			if e.tries < DELETE_TRIES then
				call("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(e.h))
				e.tries += 1
				table.insert(keep, e)
			else
				log(string.format("a camera would not go after %d deletes: leaving it", e.tries))
			end
		end
	end
	leftover = keep
end

-- The nearest camera of the model (default: the one in use) within `radius`
-- of a place.
local function find(at: V, radius: number, model: string?): string?
	local want = model or MODEL
	for _, mission in { true, false } do
		local ok, h = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", at[1], at[2], at[3], radius, want, 0, mission)
		if ok and type(h) == "string" and vise.native.handle_valid(h) and exists(h) then
			local got, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", h)
			if got and type(m) == "string" and string.upper(m) == string.upper(want) then
				return h
			end
		end
	end
	return nil
end

-- Takes the camera off and deletes it, and any that already came for open
-- requests. One still loading then comes later and is deleted while the
-- script runs (after it is unloaded it stays).
local function remove(why: string)
	local had = obj
	if had ~= nil then
		drop(had)
		log("off (" .. why .. ")")
	end
	for _, e in pending do
		local h = find(e.at, REPLY_RADIUS, e.model)
		if h ~= nil and h ~= had then
			drop(h)
		end
	end
	obj, bone_m = nil, nil
	if stage ~= "given_up" then
		stage = "none"
	end
	bone_fresh = false
	pin_fails, undecided = 0, 0
end

-- Stops trying until the script is loaded again. A camera asked for before
-- can still come, and is worn then.
local function give_up(why: string)
	log(why .. ": giving up until the script is loaded again")
	local had = obj
	if had ~= nil then
		drop(had)
	end
	obj, bone_m = nil, nil
	stage = "given_up"
	pin_fails, undecided = 0, 0
end

-- After a pin settled: true when the camera is on you. Else the pin is made
-- again (`again`), and after PIN_TRIES pins that did not hold the camera is
-- given up.
local function holds(o: string, again: () -> ()): boolean
	if attached(o) then
		pin_fails = 0
		return true
	end
	pin_fails += 1
	if pin_fails >= PIN_TRIES then
		give_up(string.format("the camera did not stay on you after %d pins", pin_fails))
	else
		again()
	end
	return false
end

-- A camera that came for one of our requests, newest request first, and its
-- model; that request is closed. Requests older than PENDING_S are forgotten.
local function find_asked(): (string?, string?)
	for i = #pending, 1, -1 do
		local e = pending[i]
		if clock - e.t >= PENDING_S then
			table.remove(pending, i)
		else
			local h = find(e.at, REPLY_RADIUS, e.model)
			if h ~= nil then
				table.remove(pending, i)
				return h, e.model
			end
		end
	end
	return nil, nil
end

-- Wears a camera that came: pinned at the bone first. One of a model the
-- script had moved on from is worn too.
local function take(h: string, model: string?)
	obj, tries = h, 0
	if model ~= nil and string.upper(model) ~= string.upper(MODEL) then
		for i, name in MODELS do
			if string.upper(vise.mm3_64(name)) == string.upper(model) then
				model_i, MODEL = i, model
				log("the model " .. name .. " came after all: wearing it")
			end
		end
	end
	call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", h, false, false, false)
	pin({ 0, 0, 0 }, { 0, 0, 0 }, 2)
	stage = "zero"
end

-- Deletes cameras that arrive for requests after one is already worn (or
-- after none is wanted any more); forgets requests older than PENDING_S.
-- While the worn camera has gone, a late one is left for the next request.
local function sweep()
	local worn = obj
	if worn ~= nil and not exists(worn) then
		return
	end
	local keep = {}
	for _, e in pending do
		if clock - e.t < PENDING_S then
			local h = find(e.at, REPLY_RADIUS, e.model)
			if h ~= nil and h ~= worn then
				drop(h)
				log(string.format("a camera asked for %.0f s ago came after another: deleted it", clock - e.t))
			else
				table.insert(keep, e)
			end
		end
	end
	pending = keep
end

-- Pins the camera on your chest: the offset and turn in the bone's frame.
local function place(c: Chest, f: Fit, again: boolean?)
	local off, loc = chest_pin(c)
	pin_loc = loc
	if f.frame == "self" then
		off = apply(tr(loc), off)
	end
	local ang = decompose(PERMS[f.perm], loc)
	local k = unit_of(f.unit)
	if pin(off, { ang[1] * k, ang[2] * k, ang[3] * k }, f.order) and not again then
		stage = "final"
	end
end

-- While worn and not yet sure which bone axis points to your right: a look a
-- second while you stand, and after LOOKS of them the axis most looks named
-- is kept. A first look taken while your chest was turned far round (the
-- camera then sits round your side) is put right here.
local function look(ped: string, dt: number)
	local c, loc, f = chest, pin_loc, fit
	if c == nil or c.sure or loc == nil or f == nil or obj == nil then
		return
	end
	look_s += dt
	if look_s < LOOK_S or still_s < STILL_S then
		return
	end
	look_s = 0
	local cam, body = frame(obj), frame(ped)
	if cam == nil or body == nil then
		return
	end
	local k, s = sideways(body, mul(cam.m, tr(loc)), c.u)
	c.votes[k * s] = (c.votes[k * s] or 0) + 1
	c.looks += 1
	if c.looks < LOOKS then
		return
	end
	local win, most = 0, 0
	for key, n in c.votes do
		if n > most then
			win, most = key, n
		end
	end
	if most * 2 <= c.looks and c.looks < LOOKS * 2 then
		return -- no axis has most of the looks yet
	end
	local wk, ws = math.abs(win), if win < 0 then -1 else 1
	if wk ~= c.k or ws ~= c.s then
		log(string.format("over %d looks the bone's axis %d (%+d) points to your right, not %d (%+d) as first read: moving the camera",
			c.looks, wk, ws, c.k, c.s))
		c.k, c.s = wk, ws
		place(c, f, true)
	end
	chest_keep(c)
end

-- Reads the test pin: which unit, axis order and offset frame the game used.
-- The offset frame is told against the bone's position read now, in the same
-- pose: your chest moves between the pin at the bone and the test pin.
local function read_test(ped: string): boolean
	local b = bone_m :: Frame
	local now = frame(obj :: string)
	if now == nil then
		return false
	end
	local got = mul(tr(b.m), now.m)
	local best, best_d = nil, math.huge
	for _, u in { "rad", "deg" } do
		local k = 1 / unit_of(u)
		for p = 1, #PERMS do
			local d = apart(got, compose(PERMS[p], { TEST_TURN[1] * k, TEST_TURN[2] * k, TEST_TURN[3] * k }))
			if d < best_d then
				best, best_d = { u, p }, d
			end
		end
	end
	local order = ORDERS[order_try]
	if best ~= nil and best_d < MATCH then
		local ok_b, bx, by, bz = call(BONE_AT, "h,i32->v3", ped, bone or -1)
		if not ok_b or type(bx) ~= "number" or type(by) ~= "number" or type(bz) ~= "number" then
			return false
		end
		-- the bone's axes now, from the camera and the turn just read; where
		-- the bone would be if the offset were in its frame, or the camera's
		local ku = 1 / unit_of(best[1] :: string)
		local turn = compose(PERMS[best[2] :: number], { TEST_TURN[1] * ku, TEST_TURN[2] * ku, TEST_TURN[3] * ku })
		local at = { bx, by, bz }
		local d_bone = len(sub(sub(now.o, apply(mul(now.m, tr(turn)), TEST_OFFSET)), at))
		local d_self = len(sub(sub(now.o, apply(now.m, TEST_OFFSET)), at))
		local near, far = math.min(d_bone, d_self), math.max(d_bone, d_self)
		if near > FRAME_NEAR or far - near < FRAME_NEAR then
			undecided += 1
			log(string.format("the test pin's offset fits neither frame well (bone %.3f m, camera %.3f m)%s", d_bone, d_self,
				if undecided >= UNDECIDED_MOST then ": trying the next order" else ": testing again"))
			if undecided >= UNDECIDED_MOST then
				undecided = 0
				order_try += 1
			end
			return false
		end
		local frame_is = if d_bone < d_self then "bone" else "self"
		fit = { order = order, unit = best[1], perm = best[2], frame = frame_is }
		local f = fit :: Fit
		if vise.storage.set("fit", string.format("%d|%s|%d|%s", f.order, f.unit, f.perm, f.frame)) == false then
			log("storage would not keep how the game reads a pin: used now, measured again next game")
		end
		log(string.format("the game reads a pin's turn in %s, order %d = axes %d%d%d (off by %.3f), its offset in the %s frame (the bone %.3f m from where that puts it, %.3f m in the other)",
			f.unit, order, PERMS[f.perm][1], PERMS[f.perm][2], PERMS[f.perm][3], best_d, frame_is, near, far))
		return true
	end
	log(string.format("rotation order %d read as nothing known (closest %.3f); the camera's axes in the bone's: %.2f %.2f %.2f / %.2f %.2f %.2f / %.2f %.2f %.2f",
		order, best_d, got[1][1], got[1][2], got[1][3], got[2][1], got[2][2], got[2][3], got[3][1], got[3][2], got[3][3]))
	order_try += 1
	return false
end

-- Fitting by hand: keys move the worn camera from where the settings put it.
local function pressed(key: string): boolean
	local input = (vise :: any).input
	if type(input) ~= "table" or type(input.just_pressed) ~= "function" then
		return false
	end
	local ok, down = pcall(input.just_pressed, key)
	return ok and down == true
end

local function tip(words: string)
	local ui = (vise :: any).gameui
	if type(ui) == "table" and type(ui.notice) == "function" then
		pcall(ui.notice, "tip", nil, words, nil, 8)
	end
end

local function save_hand()
	if vise.storage.set("hand", string.format("%.3f|%.1f|%.3f", hand.forward, hand.pitch, hand.height)) == false then
		log("storage would not keep the hand fit: it is used until the script is loaded again")
	end
	log(string.format("hand fit kept: %+.1f cm out, %+.0f degrees lean, %+.1f cm up", hand.forward * 100, hand.pitch,
		hand.height * 100))
end

local NUDGES = {
	{ "PAGEUP", "forward", 1 },
	{ "PAGEDOWN", "forward", -1 },
	{ "HOME", "pitch", 1 },
	{ "END", "pitch", -1 },
	{ "INSERT", "height", 1 },
	{ "DELETE", "height", -1 },
}

local function fit_keys()
	if pressed(S.fit_key) then
		fitting = not fitting
		if fitting then
			log("fitting by hand")
			tip("NEST camera fit: Page Up/Down out or in, Home/End lean, Insert/Delete up or down, Backspace undo, "
				.. S.fit_key .. " keep")
		else
			save_hand()
			tip("NEST camera fit kept")
		end
		return
	end
	local f = fit
	local c = chest
	if not fitting or f == nil or c == nil then
		return
	end
	local moved = false
	for _, n in NUDGES do
		if pressed(n[1]) then
			local what = n[2] :: string
			hand[what] = math.clamp(hand[what] + (n[3] :: number) * HAND_STEP[what], -HAND_MOST[what], HAND_MOST[what])
			moved = true
		end
	end
	if pressed("BACKSPACE") then
		hand.forward, hand.pitch, hand.height = 0, 0, 0
		moved = true
	end
	if moved then
		place(c, f, true)
	end
end

local function wanted(ped: string): boolean
	if S.wear == "never" then
		return false
	end
	if S.wear == "duty" and not on_duty then
		return false
	end
	local ok, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
	return ok and dead ~= true
end

local function standing_still(ped: string): boolean
	local ok_v, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, true, false, false)
	local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", ped)
	return ok_v and riding == false and ok_s and type(speed) == "number" and speed < 0.2
end

vise.events.on("police.duty", function(p: any)
	local now = type(p) == "table" and p.on == true
	if now ~= on_duty then
		log(if now then "you are on duty" else "you are off duty")
	end
	on_duty = now
end)

vise.on_tick(function(dt: number)
	clock += dt
	if not asked then
		asked = true
		vise.events.emit("police.ask_stopped", {})
	end
	local ped = player()
	if ped == nil then
		return
	end
	if ped_of ~= nil and ped ~= ped_of then
		remove("you are someone else now")
		bone, chest = nil, nil
	end
	ped_of = ped
	since_sweep += dt
	if since_sweep >= SWEEP_S then
		local to_sweep = #pending > 0 and (obj ~= nil or not wanted(ped))
		if to_sweep or #leftover > 0 then
			since_sweep = 0
			drop_leftover()
			if to_sweep then
				sweep()
			end
		end
	end
	if not wanted(ped) then
		if obj ~= nil then
			remove(if S.wear == "duty" and not on_duty then "off duty" else "not worn now")
		end
		return
	end
	if obj ~= nil and stage ~= "spawning" then
		pinned_ticks += 1
		pinned_s += dt
		since_check += dt
		if since_check >= CHECK_S then
			since_check = 0
			if not exists(obj) then
				log("the camera is gone: making another")
				obj, stage, bone_m = nil, "none", nil
				bone_fresh = false
				return
			end
		end
	end
	still_s = if standing_still(ped) then still_s + dt else 0
	if stage == "worn" and not fitting then
		look(ped, dt)
	end
	if stage == "worn" and S.fit_key ~= "" then
		fit_keys()
	elseif fitting then
		fitting = false -- the camera came off: the fit so far is kept
		save_hand()
	end

	if stage == "given_up" then
		-- a camera asked for before can still come
		local h, model = find_asked()
		if h ~= nil then
			log("a camera asked for earlier came after all")
			take(h, model)
		end
		return
	end

	if stage == "none" then
		if clock < next_spawn then
			return
		end
		if model_i == 0 then
			for i, name in MODELS do
				local ok, valid = call("STREAMING::IS_MODEL_VALID", "u64->b", vise.mm3_64(name))
				if (ok and valid == true) or i == #MODELS then
					model_i, MODEL = i, vise.mm3_64(name)
					log(string.format("model %s%s", name, if ok and valid == true then "" else " (the game knows none of them)"))
					break
				end
			end
		end
		if tries >= SPAWN_TRIES then
			give_up(string.format("no camera after %d tries", tries))
			return
		end
		local body = frame(ped)
		if body == nil then
			return
		end
		if bone == nil then
			local read, sure = chest_bone(ped, body)
			local k = kept_chest
			if not sure and k ~= nil then
				-- mid-step or turned, the spine is not on your middle line
				log(string.format("no spine seen just now: the chest bone kept from before (%d) is used", k.bone))
				read = k.bone
			end
			bone = read
		end
		local where = spot(body)
		-- one left on you by an earlier load of this script
		local old = find(where, FIND_RADIUS)
		if old ~= nil and attached(old) then
			log(string.format("found a camera already on you: taking it, pinning it to bone %s", tostring(bone)))
			take(old)
			return
		end
		if clock < START_WAIT_S then
			local ok_l, loaded = call("STREAMING::HAS_MODEL_LOADED", "u64->b", MODEL)
			if not (ok_l and loaded == true) then
				if not told_wait then
					told_wait = true
					log(string.format("the game has just started: the camera comes in %.0f s, once vise-vfs can swap its model in",
						START_WAIT_S - clock))
				end
				return
			end
		end
		local ok, queued = call("VISE::_CREATE_OBJECT", "u64,v3,b->i32", MODEL, where[1], where[2], where[3], false)
		if ok and queued == 0 then
			-- not sent to the game (every spawn slot busy): asked again soon
			if not told_busy then
				told_busy = true
				log("the game is busy with other spawns: asking again")
			end
			next_spawn = clock + 2
			return
		end
		tries += 1
		spawned_s = 0
		table.insert(pending, { at = where, t = clock, model = MODEL })
		log(string.format("asked for the camera (try %d): %s", tries, if ok then "queued" else "the call failed"))
		stage = "spawning"
		return
	end

	if stage == "spawning" then
		spawned_s += dt
		local h, model = find_asked()
		if h ~= nil then
			log(string.format("the camera is here after %.1f s; pinning it to bone %s", spawned_s, tostring(bone)))
			take(h, model)
		elseif spawned_s > SPAWN_WAIT_S then
			log("the camera did not come")
			stage, next_spawn = "none", clock + 2
			if model_i < #MODELS and tries >= MISSES_BEFORE_STOCK then
				model_i += 1
				MODEL, tries = vise.mm3_64(MODELS[model_i]), 0
				log("trying the model " .. MODELS[model_i] .. " instead")
			end
		end
		return
	end

	local o = obj :: string
	if stage == "zero" then
		-- pinned at the bone itself: the camera's axes are the bone's now
		if not settled() or not holds(o, function()
			pin({ 0, 0, 0 }, { 0, 0, 0 }, 2)
		end) then
			return
		end
		local b = frame(o)
		local body = frame(ped)
		if b == nil or body == nil then
			return
		end
		local f = fit
		local n = next_bone(ped, b)
		-- your chest in the bone's terms, known from before (this game or an
		-- earlier one): the camera goes on at once, however you stand or move
		local c = chest
		if c == nil or not same_chest(c, n) then
			local k = kept_chest
			c = if k ~= nil and same_chest(k, n) then k else nil
		end
		if c ~= nil and f ~= nil then
			chest = c
			place(c, f)
			return
		end
		-- to measure: only while you stand still (not mid-step or mid-turn)
		if still_s < STILL_S then
			return
		end
		if not bone_fresh then
			-- The bone was picked when the camera was asked for. It is read
			-- again here, standing still: clothes put on since then (a uniform
			-- at the start of duty) may have changed the skeleton.
			bone_fresh = true
			local now, sure = chest_bone(ped, body)
			if now ~= nil and sure and now ~= bone then
				log(string.format("the chest is bone %d now (it was %s): pinning the camera there", now, tostring(bone)))
				bone = now
				pin({ 0, 0, 0 }, { 0, 0, 0 }, 2)
				return
			end
		end
		bone_m = b
		if f == nil then
			if order_try <= #ORDERS then
				if pin(TEST_OFFSET, TEST_TURN, ORDERS[order_try]) then
					stage = "test"
				end
			else
				give_up("no rotation order read as known")
			end
			return
		end
		-- the line to the neck; without a neck bone, the bone axis closest to
		-- your body's up
		local u, far = { 0, 0, 0 }, 0
		if n ~= nil and dot(apply(b.m, n), col(body.m, 3)) > 0.5 * len(n) then
			far = len(n)
			u = { n[1] / far, n[2] / far, n[3] / far }
		else
			local rb = mul(tr(body.m), b.m)
			local a = 1
			for i = 2, 3 do
				if math.abs(rb[3][i]) > math.abs(rb[3][a]) then
					a = i
				end
			end
			u[a] = if rb[3][a] < 0 then -1 else 1
		end
		local k, s = sideways(body, b.m, u)
		local new: Chest = { bone = bone :: number, k = k, s = s, u = u, n = far, sure = false, looks = 1, votes = { [k * s] = 1 } }
		chest = new
		log(string.format("your chest in the bone's terms: the bone's axis %d (%+d) points to your right (first look), %s",
			k, s, if far > 0 then string.format("the neck is %.1f cm along %.3f %.3f %.3f", far * 100, u[1], u[2], u[3])
				else "no neck bone: up is its axis closest to your body's up"))
		place(new, f)
		return
	end

	if stage == "test" then
		if not settled() or not holds(o, function()
			pin(TEST_OFFSET, TEST_TURN, ORDERS[order_try])
		end) then
			return
		end
		read_test(ped)
		pin({ 0, 0, 0 }, { 0, 0, 0 }, 2)
		stage = "zero"
		return
	end

	if stage == "final" then
		if not settled() or not holds(o, function()
			local c, f = chest, fit
			if c ~= nil and f ~= nil then
				place(c, f, true)
			end
		end) then
			return
		end
		-- A check that does not depend on how you stand: the bone's place
		-- and the line to the neck as the pinned camera gives them, against
		-- the game's own bone positions.
		local now, c, loc, f = frame(o), chest, pin_loc, fit
		local ok_b, bx, by, bz = call(BONE_AT, "h,i32->v3", ped, bone or -1)
		if now ~= nil and c ~= nil and loc ~= nil and f ~= nil and ok_b and type(bx) == "number" then
			local off = chest_pin(c)
			local bm = mul(now.m, tr(loc))
			local at = sub(now.o, apply(bm, off))
			local away = len(sub(at, { bx, by, bz }))
			local turned = 0
			local ok_n, nx, ny, nz = call(BONE_AT, "h,i32->v3", ped, (bone :: number) + 1)
			if c.n > 0 and ok_n and type(nx) == "number" then
				local line = sub({ nx, ny, nz }, { bx, by, bz })
				turned = math.deg(math.acos(math.clamp(dot(apply(bm, c.u), line) / math.max(len(line), 0.001), -1, 1)))
			end
			log(string.format("on your chest: %.1f cm and %.1f degrees from where it should be (%.1f cm to your right of the chest bone, %.1f out, %.1f up, leaning %.1f degrees)",
				away * 100, turned, S.side * 100, (S.out + hand.forward) * 100, (S.up + hand.height) * 100,
				math.deg(S.pitch) + hand.pitch))
		end
		stage = "worn"
		pcall(vise.events.emit, "nest.worn", { model = MODELS[model_i] })
		return
	end
end)

vise.on_unload(function(reason: any)
	if reason ~= "shutdown" then
		pcall(remove, "script " .. tostring(reason))
	end
end)

log(string.format("loaded: wear %s; a fit %s; hand fit %+.1f cm out, %+.0f degrees lean, %+.1f cm up; fit key %s", S.wear,
	if fit ~= nil then "kept from before" else "to measure", hand.forward * 100, hand.pitch, hand.height * 100,
	if S.fit_key == "" then "none" else S.fit_key))
