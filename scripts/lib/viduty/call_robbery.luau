-- viDuty: the store robbery, the first remade call (on callkit.luau).
-- Design: docs/superpowers/specs/2026-12-16-store-robbery-design.md.
--   The call    a robbery in progress at a 24/7. A fair drive time from your distance sets
--               when the robbers have the cash; how late you get near decides what you find:
--               robbing (gun on the clerk), leaving (cash in hand, heading out), fleeing
--               (outside, running or at the car), gone (the getaway, nearby).
--   The crew    one or two robbers, a pistol or a knife each, and a getaway: a driver waiting
--               in a car, their own parked car, or on foot.
--   Smart       each robber notices only what they could see or hear (callkit_sense.luau)
--               and then picks what makes sense (callkit_brain.luau): carry on, grab and go,
--               run for the car, run on foot, fight, give up.
-- Running and fighting are police_duty's resist (the chase, Order when you're close, the
-- escape at 150 m); a car getaway is traffic.luau's pursuit (police.suspect_car); someone who
-- gives up is stopped the way a raid's surrender is (hands up, Interact to cuff).
-- Test variants (afk.callout {kind = "store_robbery", variant = ...}): the words in a
-- variant's name force the cast: one/two, gun/knife, driver/parked/foot, bold/nervous.
local Cars: { [string]: { string } } = require("viduty/radio_cars")
local People = require("viduty/people")
local BankObjects = require("viduty/bank_objects")

local R = {}
R.title = "Store robbery"
R.code = 3
R.route = "Robbery in progress. A siren will warn them: decide how you arrive."

-- The stores. x, y, z: a spot inside, a step in from the door; clerk: the clerk's own spot
-- behind the counter, x, y, z, heading (radians; they face the customers). Seen live
-- 2026-12-16: a store's clerk is only in the world while you're near, in the store's
-- interior. z is a person's origin (~1 m above the floor). checked = its point and clerk were
-- read in the game (tools/afk/stores_probe.luau); live = the robbery has run there.
-- key: the store's test name (a test call's variant "at:<key>" picks it).
R.STORES = {
	{ key = "key_lento", name = "the 24/7 in Key Lento", x = -2005.4, y = -5353.8, z = 6.3,
		clerk = { -2001.8, -5346.8, 6.3, 3.13 }, checked = true, live = true },
	-- 2026-12-19: read by tools/afk/stores_probe.luau + stores_close_probe.luau (the clerk:
	-- the one person standing still in the store's own interior, at the same spot in both
	-- passes; x, y, z: 1.5 m in from the entrance in front of the counter, else 3.9 m in front
	-- of the clerk). live = true: the whole call ran there in live check 4 (2026-12-19): the
	-- store's own clerk found at ~105 m, both robbers inside and robbing before you came.
	-- checked = false: the call ran there live (2026-12-19, live check 3) but the
	-- store's own clerk wasn't there until you were close, so the robbery only began as you
	-- walked up (ocean_beach, the liquor stores, vice_city).
	{ key = "vice_dale", name = "the 24/7 in West Leonida", x = -4485.1, y = 228.4, z = 10.4,
		clerk = { -4491.0, 227.7, 10.4, 4.49 }, checked = true, live = true },
	{ key = "west_kalaga", name = "the 24/7 in North County", x = -4044.4, y = 7175.8, z = 65.8,
		clerk = { -4048.3, 7176.0, 65.8, 4.67 }, checked = true, live = true },
	{ key = "southwind_xero", name = "the Xero station in Southwind", x = -6382.8, y = -6399.6, z = 2.7,
		clerk = { -6383.6, -6393.6, 2.7, 3.49 }, checked = true, live = true },
	{ key = "ocean_beach", name = "the store on Ocean Beach", x = 1804.8, y = 314.7, z = 3.8,
		clerk = { 1802.0, 316.9, 3.8, 3.02 }, checked = false },
	{ key = "ob_liquor", name = "Ocean Beach Liquor", x = 1674.7, y = 391.3, z = 3.4,
		clerk = { 1670.9, 392.1, 3.4, 4.51 }, checked = true, live = true },
	{ key = "bayside_liquor", name = "Uncle Jack's Liquor in Bayside", x = -398.4, y = 1261.9, z = 3.1,
		clerk = { -398.9, 1265.7, 3.1, 3.25 }, checked = false },
	{ key = "tequesta_liquor", name = "Uncle Jack's Liquor in Tequesta", x = -822.0, y = -970.1, z = 2.8,
		clerk = { -821.2, -967.7, 2.8, 2.68 }, checked = false },
	{ key = "lado_sul_liquor", name = "Discount Liquors in Lado Sul", x = -1986.4, y = -2158.2, z = 5.0,
		clerk = { -1988.6, -2157.1, 5.0, 4.14 }, checked = false },
	{ key = "kl_liquor", name = "One Stop Liquor in Key Lento", x = -3097.2, y = -6515.9, z = 4.4,
		clerk = { -3099.6, -6512.7, 4.4, 3.78 }, checked = false },
	{ key = "little_cuba_ron", name = "the RON station in Little Cuba", x = -1047.2, y = 216.7, z = 3.2,
		clerk = { -1049.2, 218.7, 3.2, 3.14 }, checked = true, live = true },
	{ key = "vice_city", name = "the corner store in Vice City", x = -896.0, y = 103.2, z = 12.0,
		clerk = { -893.6, 105.6, 12.0, 1.60 }, checked = false },
	{ key = "washington_beach", name = "the Xero station on Washington Beach", x = 937.0, y = 2910.1, z = 6.5,
		clerk = { 934.8, 2913.3, 6.5, 3.74 }, checked = true, live = true },
	-- Not usable yet (no clerk spot read: several people standing still, or no spot to look
	-- from); the map's point for each.
	{ key = "emerald_springs", name = "the 24/7 in Emerald Springs", x = -3357.0, y = 2797.6, z = 12.9 },
	{ key = "belville", name = "the 24/7 in Central Leonida", x = -1798.2, y = 2701.8, z = 18.9 },
	{ key = "millport", name = "the 24/7 in Millport", x = -1403.1, y = 6347.5, z = 43.0 },
	{ key = "port_gellhorn", name = "the 24/7 in West County", x = -6357.0, y = 3531.6, z = 7.1 },
	{ key = "gellhorn_liquor", name = "Uncle Jack's Liquor in Port Gellhorn", x = -6373.6, y = 3860.9, z = 18.5 },
	{ key = "ambrosia_liquor", name = "Ambrosia Liquors", x = -3224.3, y = 4261.9, z = 29.9 },
	{ key = "three_sheets", name = "Bebidas Three Sheets", x = -2476.3, y = -5972.1, z = 5.2 },
	{ key = "hamlet_globe", name = "the Globe Oil station in Hamlet", x = -2806.1, y = -3423.0, z = 5.3 },
	{ key = "arrow_west", name = "the Arrow gas station", x = -8463.5, y = 1992.3, z = 2.7 },
}
R.CHECKED_ONLY = true -- only stores checked in the game (with their clerk's spot) get calls
R.LIVE_ONLY = true -- and of those only the ones where the whole call has run live (others: test calls only)
do
	local ok, settings = pcall(require, "viduty/settings")
	R.MORE_STORES = not (ok and type(settings) == "table" and settings.robbery_more_stores == false)
end
R.NEAR_M = 2500.0 -- a store within this is preferred
R.TOO_NEAR_M = 90.0 -- never one you're standing at
R.TWO = 0.4 -- two robbers
R.PISTOL = 0.8 -- a pistol, else a knife
R.FORCE_DRIVER_NEXT = true -- TEMP 2026-12-17: the user's pursuit-brain test
R.DRIVER, R.PARKED = 0.35, 0.30 -- a waiting driver; their own parked car; the rest on foot
R.MIN_SHOW_S = 10.0 -- staged while robbing: at least this much robbery left to see
R.AIM_S = 6.0 -- the gun is on the clerk at least this long before the cash is theirs
R.CLERK_M = 22.0 -- the clerk is looked for this far around the store
R.CLERK_WAIT_S = 6.0 -- no clerk by then: one is made
R.CLERK_NEAR_M = 40.0 -- a store with an interior: its clerk is waited for until you're this near
R.CAR_M = 45.0 -- a parked car this near can be the getaway
R.CAR_TRY_S = 25.0 -- never reached the car: on foot
R.CAR_WAIT_S = 6.0 -- the one at the wheel waits this long for a partner who's coming
R.WARN_S = 1.2 -- a warning takes this long to land (a shout, a horn)
R.WARN_M = 45.0
R.CORNER_M = 11.0 -- you this near the counter: you're in the store or its doorway
R.STORE_M = 9.0 -- a robber this near the counter is inside
R.CHASE_M = 55.0 -- a runner this near you is a foot chase (police_duty's: Order when close, lost at 150 m)
R.AWAY_M = 170.0 -- a runner you never got near, this far from the store
R.LOST_M = 220.0 -- and this far from you: got away
R.CAR_GONE_M = 450.0
R.DOOR_M = 18.0 -- the store's doors: this near its point
R.DOOR_NEAR_M = 90.0 -- you this near: its doors are looked at (their physics loads near)
R.DOOR_CAR_M = 30.0 -- a waiting driver's car: on the road this near the door
R.DRIVER_OUT_M = 10.0 -- no road that near: the waiting driver's car is made this far out of the door, facing away
R.DOOR_LOOK = 200 -- the store's doors: this many things near it are looked at
R.DOOR_NEAR_POINT_M = 12.0 -- a door this near the store's point is one of its doors
R.DOOR_PASS_M = 5.0 -- a door this near the point is the way in: if the game keeps it locked, it's made passable
R.RUN_OUT_M = 35.0 -- the driver's warning with you further than this from the store: the crew runs out for the car
R.CHASE_START_M = 150.0 -- the getaway drives off with you this near: a pursuit at once
R.REACT_S = 0.6 -- a seen cue must hold this long before it lands (a look, a double take)
R.REACT_IN_S = 1.2 -- inside, busy with the clerk
R.GLANCE_S = 1.5 -- a look round from the counter lasts this long
-- 2026-12-17 (user: "they almost always run out instantly ... more just holding a gun inside.
-- They dont aim at the clerk or hold hostages"): the robbery holds until you've seen it, the
-- gun stays on the clerk, a second robber is the lookout at the door, and a robber trapped
-- inside with someone in reach takes a hostage (Brain.standoff).
R.HOLD_S = 40.0 -- staged while robbing: the robbery lasts this much longer than the clock said...
R.SEE_M = 45.0 -- ...and once you're this near the store,
R.SHOWN_S = 30.0 -- at least this much robbery is left to watch
R.DOOR_BLOCK_M = 30.0 -- an officer this near the door: the way out is blocked (out of it they'd run into you)
R.HURRY_S = 10.0 -- police seen: the register emptied within this
R.AIM_REFRESH_S = 1.5 -- the aim on the clerk (or on you, holding a hostage) is renewed this often
R.SHOUT_S = 5.0 -- shouting at the clerk / at you this often
R.HOSTAGE_M = 7.0 -- someone this near can be grabbed
R.SHIELD_FORWARD = 0.55 -- the hostage this far in front of the robber, between them and you
R.GRAB_M = 1.3 -- the robber has hold of the hostage once this near (they walk over first)
R.GRAB_S = 8.0 -- can't get to them in this long: gives up on the grab
R.PIN_SLACK_M = 0.3 -- a held hostage further than this from their place is put back
R.WALK_OUT_M = 22.0 -- on foot: let the hostage go this far from the door
R.INTERIOR_LOOK_M = 150.0 -- a store's interior not known at staging: looked up again within this
R.SITE_NATIVES = false -- the game's robbery-site lookups: on once a probe has seen them live
local ROBBERS = { "a_m_x_aa_localdaywear_casual_mixed_mid_00", "a_m_x_aa_townersstreet_casual_mixed_low_00",
	"a_m_x_aa_localbeachpop_mixed_mixed_mid_00" }
local CLERKS = { "a_f_x_aa_localdaywear_casual_mixed_mid_00", "a_m_x_aa_localdaywear_casual_mixed_mid_00" }
local CAR_MODELS = { "0x3E06C57806FDECD2", "0x81C17FD1616D25F4", "0xF6A2671DB763F034" } -- Asterope, Akane, Allander
local PISTOL, KNIFE, UNARMED = 0x5875B5DC, 0x6B992EEE, 0x5595784F
local FULL_AUTO = 0xC6EE6B4C
local GETAWAY_SPEED, GETAWAY_FLAGS = 26.0, 0x104083 -- (scene.luau's getaway, live)
local INTIMIDATED_TASK = 106
local EMPTY_HANDLE = string.rep(string.char(0), 16)
local HANDS_UP, COWER = 3, 5 -- _TASK_INTIMIDATED_2 kinds
local SPEECH = {
	scared = { "GENERIC_FRIGHTENED_HIGH", "GENERIC_FRIGHTENED_MED", "SCREAM_PANIC" },
	angry = { "GENERIC_INSULT_HIGH", "GENERIC_CURSE_HIGH", "GENERIC_FUCK_YOU" },
	shocked = { "GENERIC_SHOCKED_HIGH", "GENERIC_SHOCKED_MED" },
}

-- The store a test call asks for: "at:<key>" in its variant (any store, checked or not).
function R.store(key: string): any
	for _, s in R.STORES do
		if s.key == key then
			return s
		end
	end
	return nil
end

-- A store calls can go to: checked in the game, with its clerk's spot, and the call seen live there.
-- (The setting robbery_more_stores off: the Key Lento store only, as before 2026-12-19.)
function R.usable(s: any): boolean
	if R.MORE_STORES == false and s.key ~= "key_lento" then
		return false
	end
	return s.clerk ~= nil and (s.checked == true or not R.CHECKED_ONLY) and (s.live == true or not R.LIVE_ONLY)
end

-- The store for a call from (px, py): one within NEAR_M at random, else the nearest.
-- A test's variant "at:<key>" names the store.
function R.plan(K: any, px: number, py: number, _pz: number, variant: string?): any
	local s = nil
	local forced = if type(variant) == "string" then string.match(variant, "at:([%w_]+)") else nil
	if forced ~= nil then
		s = R.store(forced)
		if s == nil then
			return nil
		end
	else
		local near, best, best_d = {}, nil, math.huge
		for _, q in R.STORES do
			local d = K.dist(px, py, q.x, q.y)
			if d >= R.TOO_NEAR_M and R.usable(q) then
				if d <= R.NEAR_M then
					table.insert(near, q)
				end
				if d < best_d then
					best, best_d = q, d
				end
			end
		end
		s = if #near > 0 then near[math.random(#near)] else best
	end
	if s == nil then
		return nil
	end
	return { x = s.x, y = s.y, z = s.z, name = s.name, key = s.key, title = R.title, clerk = s.clerk,
		text = string.format("Armed robbery in progress at %s. The clerk hit the panic button. Respond Code 3.", s.name) }
end

function R.new(K: any, plan: any, c: any)
	local call, position, secs, valid, dead, dist, emit, to_hex = K.call, K.position, K.secs, K.valid, K.dead, K.dist, K.emit, K.to_hex
	local Brain = K.Brain
	local px, py, pz = plan.x, plan.y, plan.z
	local inst = {}
	local crew: { any } = {} -- the robbers, then the driver
	local st: any = { getaway = "foot", car = nil, car_words = nil, clerk = nil, clerk_made = false, customers = {},
		has_cash = false, cash_at = math.huge, stage = nil, staged_at = 0, cx = px, cy = py, cz = pz,
		drove = false, car_away = false, taken = false, over_at = nil, told = {},
		spot = plan.clerk, interior = nil, near_at = nil, hostage = nil, hostage_taken = false, hostage_freed = false, seen_store = false }
	if st.spot ~= nil then
		st.cx, st.cy, st.cz = st.spot[1], st.spot[2], st.spot[3]
	end

	local function words(v: string, a: string, b: string, odds: number): boolean
		if string.find(v, a, 1, true) then
			return true
		elseif string.find(v, b, 1, true) then
			return false
		end
		return math.random() < odds
	end
	local v = tostring(c.variant or "")
	local two = words(v, "two", "one", R.TWO)
	local named = string.find(v, "foot", 1, true) or string.find(v, "parked", 1, true)
	if R.FORCE_DRIVER_NEXT and not named then
		R.FORCE_DRIVER_NEXT = false -- (a test: the next robbery after a load has a waiting driver)
		st.getaway = "driver"
	elseif string.find(v, "driver", 1, true) then
		st.getaway = "driver"
	elseif string.find(v, "parked", 1, true) then
		st.getaway = "parked"
	elseif not string.find(v, "foot", 1, true) then
		local g = math.random()
		st.getaway = if g < R.DRIVER then "driver" elseif g < R.DRIVER + R.PARKED then "parked" else "foot"
	end
	for n = 1, if two then 2 else 1 do
		local nerve = if string.find(v, "bold", 1, true) then 0.9 elseif string.find(v, "nervous", 1, true) then 0.15
			else 0.3 + 0.65 * math.random() -- (2026-12-17, user: they give up too easily: armed robbers are committed)
		table.insert(crew, { n = n, role = "robber", weapon = if words(v, "gun", "knife", R.PISTOL) then "gun" else "knife",
			nerve = nerve, greed = math.random(), aware = 0, saw = false, state = "pending", choice = nil, since = 0,
			model = ROBBERS[math.random(#ROBBERS)], label = if two then (if n == 1 then "the robber" else "the lookout") else "the robber",
			lookout = two and n == 2 })
	end
	if st.getaway == "driver" then
		table.insert(crew, { n = #crew + 1, role = "driver", weapon = nil, nerve = 0.5, greed = 0, aware = 0, saw = false,
			state = "pending", choice = nil, since = 0, model = ROBBERS[math.random(#ROBBERS)], label = "the driver" })
	end
	K.log(string.format("the cast: %d robber(s) (%s), getaway %s", if two then 2 else 1,
		table.concat((function() local t = {} for _, m in crew do if m.role == "robber" then table.insert(t, string.format("%s nerve %.2f greed %.2f", m.weapon, m.nerve, m.greed)) end end return t end)(), "; "),
		st.getaway))

	local function mine(ped: string): any
		for _, m in crew do
			if m.ped == ped then
				return m
			end
		end
		return nil
	end
	local function loose(m: any): boolean
		return m.state == "free" or m.state == "in_car"
	end
	local function resolved(m: any): boolean
		return m.state == "arrested" or m.state == "dead" or m.state == "escaped" or m.state == "let_go" or m.state == "lost"
	end
	local function tell(key: string, title: string, body: string)
		if not st.told[key] then
			st.told[key] = true
			K.notify(title, body, "call")
		end
	end

	local refused: { [string]: boolean } = {}
	local function speak(ped: string?, mood: string)
		if ped == nil or not valid(ped) then
			return
		end
		local names = SPEECH[mood]
		local start = math.random(#names)
		for n = 0, 1 do
			local name = names[(start + n - 1) % #names + 1]
			if not refused[name] then
				local record = buffer.create(96)
				buffer.writeu32(record, 0x10, K.vise.joaat(string.lower(name)))
				buffer.writeu32(record, 0x14, 0)
				buffer.writeu32(record, 0x1C, K.vise.joaat("speech_params_force"))
				buffer.writeu32(record, 0x24, 4)
				buffer.writeu8(record, 0x3C, 2)
				buffer.writeu8(record, 0x44, 2)
				buffer.writeu8(record, 0x45, 1)
				buffer.writeu8(record, 0x46, 1)
				local ok, played = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,buf->b", ped, record)
				if ok and played == true then
					return
				end
				refused[name] = true
			end
		end
	end

	local safe_buf = buffer.create(16)
	-- A spot people can stand on near a point; the point itself when the game has none.
	local function safe(x: number, y: number, z: number, snap: number): (number, number, number, boolean)
		local ok, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", x, y, z, true, safe_buf, 0)
		if ok and found == true then
			local sx, sy, sz = buffer.readf32(safe_buf, 0), buffer.readf32(safe_buf, 4), buffer.readf32(safe_buf, 8)
			if sx == sx and sy == sy and sz == sz and dist(sx, sy, x, y) <= snap and math.abs(sz - z) <= 3 then
				return sx, sy, sz, true
			end
		end
		return x, y, z, false
	end

	-- The store's floor is in: a walkable spot at the clerk's spot, within 0.8 m and 1 m up or
	-- down (the rule since 2026-12-17, kept). Else says why, for the log.
	-- (Live check 5, 2026-12-19, Key Lento: from 106 m and 60 m the nearest walkable spot was
	-- 2.7 m off, 0.2 m up, so this never passed and its robbers were made only at the door.
	-- A 3 m rule would pass there, but making them that early is not seen live: not done.)
	local function store_floor(): (boolean, string)
		local c = st.spot
		local ok, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", c[1], c[2], c[3], true, safe_buf, 0)
		if ok and found == true then
			local sx, sy, sz = buffer.readf32(safe_buf, 0), buffer.readf32(safe_buf, 4), buffer.readf32(safe_buf, 8)
			if sx == sx and sy == sy and sz == sz then
				local off, up = dist(sx, sy, c[1], c[2]), sz - c[3]
				if off <= 0.8 and math.abs(up) <= 1.0 then
					return true, ""
				end
				return false, string.format("nearest walkable %.1f m off, %.1f m %s", off, math.abs(up), if up < 0 then "down" else "up")
			end
		end
		return false, "no walkable spot"
	end

	local node_pos, node_dir = buffer.create(16), buffer.create(4)
	-- A road spot within `reach` of a point (the lookup only answers near a road).
	local function road(x: number, y: number, z: number, reach: number): (number?, number?, number?, number?)
		for ring = 0, 2 do
			for step = 0, if ring == 0 then 0 else 7 do
				local a = step * math.pi / 4
				local qx, qy = x + math.cos(a) * ring * 18, y + math.sin(a) * ring * 18
				local ok, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b", qx, qy, z, node_pos, node_dir, 1)
				if ok and found == true then
					local nx, ny, nz, h = buffer.readf32(node_pos, 0), buffer.readf32(node_pos, 4), buffer.readf32(node_pos, 8),
						buffer.readf32(node_dir, 0)
					if nx == nx and ny == ny and nz == nz and h == h and dist(nx, ny, x, y) <= reach and math.abs(nz - z) <= 6 then
						return nx, ny, nz, h
					end
				end
			end
		end
		return nil, nil, nil, nil
	end

	local function castable(ped: string): boolean
		local _, human = call("PED::IS_PED_HUMAN", "h->b", ped)
		local _, cop = call("PED::_IS_PED_A_COP", "h->b", ped)
		local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, true, false)
		local _, cuffed = call("TASK::IS_PED_CUFFED", "h->b", ped)
		return human == true and cop == false and riding == false and cuffed ~= true and not dead(ped)
	end

	-- The game's own robbery site at this store (its register), when the lookups are on.
	local function find_site()
		if not R.SITE_NATIVES or st.site_tried then
			return
		end
		st.site_tried = true
		local ok, n = call("SCRIPT::_GET_LOADED_ROBBERY_SITE_COUNT", "->i32")
		if not ok or type(n) ~= "number" then
			return
		end
		local buf = buffer.create(64)
		local best_d = 40.0
		for i = 0, math.min(n, 64) - 1 do
			local ok_i, got = call("SCRIPT::_GET_LOADED_ROBBERY_SITE_INFO", "i32,buf->b", i, buf)
			if ok_i and got == true then
				local x, y, z = buffer.readf32(buf, 8), buffer.readf32(buf, 12), buffer.readf32(buf, 16)
				local d = dist(x, y, px, py)
				if x == x and y == y and d < best_d then
					best_d = d
					st.site = buffer.readu32(buf, 24)
					st.cx, st.cy, st.cz = x, y, z
				end
			end
		end
		K.log(string.format("the game's robbery sites: %d loaded, %s", n,
			if st.site ~= nil then string.format("this store's is 0x%08X, %.1f m from the call's point", st.site, best_d) else "none at this store"))
	end

	-- The store's own clerk: whoever stands nearest the register.
	local function find_clerk(you: any): string?
		if st.interior ~= nil then
			-- A store with an interior: someone inside it, at the clerk's spot when it's known.
			local found, found_score = nil, math.huge
			for _, ped in K.people_near(px, py, pz, 32) do
				if ped ~= you.me and mine(ped) == nil and castable(ped) then
					local _, inside = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", ped)
					local x, y = position(ped)
					if inside == st.interior and x ~= nil and y ~= nil then
						local score
						if st.spot ~= nil then
							score = dist(x, y, st.spot[1], st.spot[2])
							if score > 3.5 then
								score = math.huge
							end
						else
							local _, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", ped)
							score = dist(x, y, px, py) + (if type(speed) == "number" and speed > 0.5 then 20 else 0)
						end
						if score < found_score then
							found, found_score = ped, score
						end
					end
				end
			end
			return found
		end
		local best, best_score = nil, 60.0
		for _, ped in K.people_near(st.cx, st.cy, st.cz, R.CLERK_M) do
			if ped ~= you.me and mine(ped) == nil and castable(ped) then
				local x, y, z = position(ped)
				if x ~= nil and y ~= nil and z ~= nil and math.abs(z - st.cz) <= 3.5 then
					local score = dist(x, y, st.cx, st.cy)
					local _, inside = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", ped)
					local indoors = type(inside) == "number" and inside ~= 0
					if indoors then
						score -= 25
					end
					-- (A checked store whose interior isn't known yet: only someone indoors at the
					-- clerk's spot, never a passer-by outside, as on 2026-12-16.)
					if st.spot ~= nil and (not indoors or score + 25 > 3.5) then
						score = math.huge
					end
					local _, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", ped)
					if type(speed) == "number" and speed > 0.5 then
						score += 20
					end
					if st.site ~= nil then
						local ok, member = call("SCRIPT::_IS_MEMBER_OF_ROBBERY_SITE", "h,u32,b->b", ped, st.site, false)
						if ok and member == true then
							score -= 100
						end
					end
					if score < best_score then
						best, best_score = ped, score
					end
				end
			end
		end
		return best
	end

	local function cower(ped: string, threat: string, kind: number): boolean
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
		local ok, given = call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", ped, threat, kind, false, false, false, false, false)
		if not (ok and given == true) then
			call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", ped, 28000, threat, -1, 0)
			return false
		end
		return true
	end

	local function set_clerk(ped: string, made: boolean, you: any)
		st.clerk, st.clerk_made = ped, made
		-- The interior is in: the robbers waiting for it are made now, in their places.
		for _, m in crew do
			if m.make_inside ~= nil then
				local make = m.make_inside
				m.make_inside = nil
				make()
			end
		end
		local x, y, z = position(ped)
		if x ~= nil and y ~= nil and z ~= nil then
			st.cx, st.cy, st.cz = x, y, z
		end
		K.keep(ped)
		emit("police.victim", { person = to_hex(ped) }) -- (backup's officers check on them once it's over)
		local _, facing = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
		K.log(string.format("the clerk: %s, %.1f m from the call's point (at %.1f, %.1f, %.1f facing %.2f)",
			if made then "made (the store had none)" else "the store's own", dist(st.cx, st.cy, px, py), st.cx, st.cy, st.cz,
			if type(facing) == "number" then facing else -9))
		-- Whoever else is in the store: up to two customers who get down.
		-- (A store with an interior: anyone inside it, wherever they stand.)
		local around = if st.interior ~= nil then K.people_near(px, py, pz, 32) else K.people_near(st.cx, st.cy, st.cz, R.STORE_M)
		for _, other in around do
			if #st.customers < 2 and other ~= ped and other ~= you.me and mine(other) == nil and castable(other) then
				local _, inside = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", other)
				if st.interior == nil or inside == st.interior then
					table.insert(st.customers, other)
					K.keep(other)
				end
			end
		end
	end

	local function clerk_react()
		local threat = nil
		for _, m in crew do
			if m.role == "robber" and m.ped ~= nil and valid(m.ped) and loose(m) then
				threat = m.ped
				break
			end
		end
		if threat == nil or st.clerk == nil or not valid(st.clerk) or dead(st.clerk) or st.clerk == st.hostage then
			return
		end
		st.clerk_task = if cower(st.clerk, threat, HANDS_UP) then "intimidated" else "hands"
		st.clerk_at = secs()
		speak(st.clerk, "scared")
		for _, ped in st.customers do
			if valid(ped) and not dead(ped) and ped ~= st.hostage and not st.cowered then
				cower(ped, threat, COWER)
			end
		end
		st.cowered = true
		K.log(string.format("the clerk has their hands up (%s), %d customer(s) down", st.clerk_task, #st.customers))
	end

	-- The store's people back to their day (the robbers have gone or it's over).
	local function calm()
		if st.calmed then
			return
		end
		st.calmed = true
		-- They get up, but keep ignoring you until the call ends (seen live 2026-12-17: let
		-- go, the store's people turned on you, an armed officer, instead).
		if st.clerk ~= nil and valid(st.clerk) and not dead(st.clerk) and st.clerk_task ~= "free" then
			-- (A freed hostage is left running from it.)
			call("TASK::CLEAR_PED_TASKS", "h,b->", st.clerk, false)
		end
		for _, ped in st.customers do
			if valid(ped) and not dead(ped) and ped ~= st.hostage then
				call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
			end
		end
	end

	-- The call's over: the store's people are the game's again.
	local function release_store()
		if st.pinned ~= nil then
			call("INTERIOR::UNPIN_INTERIOR", "i32->", st.pinned)
			st.pinned = nil
		end
		if st.clerk ~= nil and valid(st.clerk) and not dead(st.clerk) then
			call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", st.clerk, false)
			if st.clerk_made then
				K.free(st.clerk)
			end
		end
		for _, ped in st.customers do
			K.free(ped)
		end
	end

	-- A robber's own weapon in their hand (the give is queued: drawn a moment later).
	local function draw(m: any)
		local item = if m.weapon == "gun" then PISTOL else KNIFE
		if m.weapon == "gun" then
			local ok_a, ammo = call("WEAPON::GET_PED_AMMO_TYPE_FROM_WEAPON", "h,u32->u32", m.ped, item)
			if ok_a and type(ammo) == "number" and ammo ~= 0 then
				call("WEAPON::SET_PED_AMMO_BY_TYPE", "h,u32,i32,u32->", m.ped, ammo, 60, 0)
			end
		end
		call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", m.ped, item, true, 0, false, false, 4)
		m.armed = true
	end

	-- From the counter towards the door (the way out, and where a lookout faces).
	local function out_dir(): (number, number)
		if st.spot ~= nil then
			local len = dist(px, py, st.spot[1], st.spot[2])
			if len > 0.5 then
				return (px - st.spot[1]) / len, (py - st.spot[2]) / len
			end
		end
		return 0.0, 1.0
	end

	-- Robbing: the gun on the clerk from in front of the counter (renewed every AIM_REFRESH_S:
	-- the aiming walk ends when they get there, a step back and forth keeps it on), shouting
	-- at them now and then. The lookout faces the street from inside the door instead.
	local function rob_task(m: any)
		local now = secs()
		if m.lookout then
			m.robbing, m.aim_task_at = true, now
			local ox, oy = out_dir()
			call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", m.ped, px + ox * 12, py + oy * 12, pz, 4000)
			return
		end
		if st.clerk == nil or not valid(st.clerk) then
			return
		end
		m.robbing, m.aim_task_at = true, now
		if m.weapon == "gun" and st.spot ~= nil then
			local fx, fy = -math.sin(st.spot[4]), math.cos(st.spot[4]) -- the clerk's facing: towards the customers
			m.step = not m.step
			local out = if m.step then 1.9 else 2.4
			call("TASK::TASK_GO_TO_COORD_WHILE_AIMING_AT_ENTITY", "h,v3,h,f32,f32,i32,i32,u32,h->", m.ped,
				st.spot[1] + fx * out, st.spot[2] + fy * out, st.spot[3], st.clerk, 1.0, 0.2, 0, 0, FULL_AUTO, EMPTY_HANDLE)
		elseif m.weapon == "gun" then
			call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", m.ped, st.clerk, st.clerk, 1.0,
				if m.step then 1.6 else 2.2, 0, 0, FULL_AUTO)
			m.step = not m.step
		else
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", m.ped, st.clerk, -1, 1.6, 1.0)
		end
		if m.shout_at == nil or now - m.shout_at >= R.SHOUT_S then
			m.shout_at = now
			speak(m.ped, "angry")
		end
		if st.aim_at == nil then
			st.aim_at = now
		end
	end

	local pin_hostage: (any, boolean) -> ()

	-- Someone to grab: the clerk, else the nearest customer, within HOSTAGE_M.
	local function hostage_target(m: any): string?
		local x, y = position(m.ped)
		if x == nil or y == nil then
			return nil
		end
		for _, o in crew do
			if o ~= m and o.hostage ~= nil then
				return nil -- (one hostage at a time: the partner already has one)
			end
		end
		-- (The lookout, at the door, only grabs someone right by them: the clerk is the
		-- robber at the counter's.)
		local best, best_d = nil, if m.lookout then 3.5 else R.HOSTAGE_M
		local function try(ped: string?)
			if ped ~= nil and valid(ped) and not dead(ped) then
				local hx, hy = position(ped)
				if hx ~= nil and hy ~= nil then
					local d = dist(x, y, hx, hy)
					if d <= best_d then
						best, best_d = ped, d
					end
				end
			end
		end
		try(st.clerk)
		for _, ped in st.customers do
			try(ped)
		end
		return best
	end

	-- The shield in place: the hostage kept in front of the robber (their own legs follow),
	-- the robber's gun on you over their shoulder, renewed every AIM_REFRESH_S.
	local function shield_task(m: any, wx: number?, wy: number?, wz: number?)
		local h = m.hostage
		local you = K.you
		if h == nil or not valid(h) or you == nil then
			return
		end
		m.aim_task_at = secs()
		local x, y, z = position(m.ped)
		if wx == nil then
			wx, wy, wz = x, y, z
		end
		if wx ~= nil and wy ~= nil and wz ~= nil then
			call("TASK::TASK_GO_TO_COORD_WHILE_AIMING_AT_ENTITY", "h,v3,h,f32,f32,i32,i32,u32,h->", m.ped, wx, wy, wz, you.me,
				1.0, 0.3, 0, 0, FULL_AUTO, EMPTY_HANDLE)
		end
	end

	-- The robber walks to the one they're grabbing, gun on you (a knife: just goes).
	local function grab_step(m: any)
		local h, you = m.hostage, K.you
		if h == nil or not valid(h) then
			return
		end
		m.grab_task_at = secs()
		if m.weapon == "gun" and you ~= nil then
			call("TASK::TASK_GO_TO_ENTITY_WHILE_AIMING_AT_ENTITY", "h,h,h,f32,f32,i32,i32,u32->", m.ped, h, you.me, 1.0,
				R.GRAB_M * 0.6, 0, 0, FULL_AUTO)
		else
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", m.ped, h, -1, R.GRAB_M * 0.6, 1.0)
		end
	end

	-- A held hostage stays right in front of the robber, between them and you, hands up
	-- and facing you; put back whenever they've drifted (standing still: once, then steady).
	pin_hostage = function(m: any, force: boolean)
		local h, you = m.hostage, K.you
		if h == nil or not valid(h) or you == nil then
			return
		end
		local x, y, z = position(m.ped)
		local hx, hy = position(h)
		if x == nil or y == nil or z == nil or hx == nil or hy == nil then
			return
		end
		local dx, dy = you.x - x, you.y - y
		local len = math.sqrt(dx * dx + dy * dy)
		if len < 0.5 then
			dx, dy = hx - x, hy - y
			len = math.max(math.sqrt(dx * dx + dy * dy), 0.01)
		end
		local sx, sy = x + dx / len * R.SHIELD_FORWARD, y + dy / len * R.SHIELD_FORWARD
		if force or dist(hx, hy, sx, sy) > R.PIN_SLACK_M then
			call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", h, sx, sy, z, false, false, false, 0.0)
		end
		local now = secs()
		if force or m.pin_task_at == nil or now - m.pin_task_at >= 20 then
			m.pin_task_at = now
			call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", h, 28000, you.me, -1, 0)
		end
	end

	local function take_hostage(m: any): boolean
		local h = hostage_target(m)
		if h == nil then
			return false
		end
		m.hostage, st.hostage, st.hostage_taken = h, h, true
		m.hostage_at, m.walking, m.wps, m.aimed_since, m.backed_since = secs(), false, nil, nil, nil
		m.robbing, m.grabbing, m.grab_task_at, m.pin_task_at = false, true, nil, nil
		-- (Live 2026-12-17: the clerk behind the counter was told to walk to a spot in front
		-- of the robber, couldn't get round the counter and just stood there: "it just says
		-- that". Now the robber goes to them; they freeze, hands up, until grabbed.)
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", h, true)
		call("TASK::CLEAR_PED_TASKS", "h,b->", h, false)
		call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", h, 28000, m.ped, -1, 0)
		K.keep(h)
		grab_step(m)
		speak(m.ped, "angry")
		local who = if h == st.clerk then "the clerk" else "a customer"
		m.hostage_words = who
		K.mark(m.ped, "suspect", m.desc, true)
		K.log(string.format("%s goes for %s to take them hostage", m.label, who))
		return true
	end

	-- In reach: the robber has them. Held in front from now on (pin_hostage).
	local function grabbed(m: any)
		local h = m.hostage
		m.grabbing, m.hostage_at, m.pin_task_at = false, secs(), nil
		pin_hostage(m, true)
		shield_task(m, nil, nil, nil)
		speak(h, "scared")
		tell("hostage", "Hostage taken", string.format("%s has grabbed %s as a shield. Back off and they'll try to walk out with them; keep your gun on them and order them to let go. Don't rush them.",
			string.upper(string.sub(m.label, 1, 1)) .. string.sub(m.label, 2), m.hostage_words or "the clerk"))
		emit("police.victim", { person = to_hex(h) })
		K.log(string.format("%s takes %s hostage (held in front of them)", m.label, m.hostage_words or "the clerk"))
	end

	local function release_hostage(m: any, why: string)
		local h = m.hostage
		if h == nil then
			return
		end
		m.hostage, m.walking, m.wps = nil, false, nil
		if st.hostage == h then
			st.hostage = nil
		end
		if valid(h) and not dead(h) then
			st.hostage_freed = true
			call("TASK::CLEAR_PED_TASKS", "h,b->", h, false)
			if m.ped ~= nil and valid(m.ped) then
				call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", h, m.ped, 0, 0)
				call("PED::SET_PED_KEEP_TASK", "h,b->", h, true)
			end
			speak(h, "scared")
			K.line(string.format("The hostage (%s) is free.", m.hostage_words or "the clerk"))
		end
		if h == st.clerk then
			st.clerk_task = "free" -- (not put back to hands up: they're getting away from it)
		end
		K.log(string.format("%s lets the hostage go (%s)", m.label, why))
	end

	local function made(m: any, ped: string?)
		if ped == nil or m.state ~= "pending" then
			m.state = "lost"
			if ped ~= nil then
				K.free(ped) -- (dropped while they were being made: the car fell through)
			end
			return
		end
		m.ped, m.state, m.since = ped, "free", secs()
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
		m.desc = People.describe(K.people.who(ped))
		if m.weapon ~= nil then
			local ok, r = call("VISE::_GIVE_ITEM_TO_PED", "h,u32,i32->i32", ped, if m.weapon == "gun" then PISTOL else KNIFE, 1)
			K.log(string.format("%s: a %s given (%s)", m.label, m.weapon, if ok then tostring(r) else "failed: " .. tostring(r)))
			m.draw_at = secs() + 0.5
		end
		-- Their thinking answers an order, not the street odds (resist.luau).
		emit("police.profile", { person = to_hex(ped), kind = "robbery", kit = true,
			find = if m.weapon == "gun" then "a pistol" elseif m.weapon == "knife" then "a knife" else nil, charge = "armed robbery" })
		if m.start ~= nil then
			m.start(m)
		end
	end

	-- The getaway car: a parked one near the store, else one of theirs put on the road outside.
	local function parked_car(): string?
		local best, best_d = nil, R.CAR_M
		for _, car in K.vehicles_near(px, py, pz, R.CAR_M) do
			local _, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
			local _, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", car)
			local _, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", car)
			local _, drivable = call("VEHICLE::IS_VEHICLE_DRIVEABLE", "h,b,b->b", car, false, false)
			local x, y, z = position(car)
			if not valid(driver) and law ~= true and running == false and drivable == true and x ~= nil and y ~= nil and z ~= nil
				and math.abs(z - pz) <= 3 then
				local d = dist(x, y, px, py)
				if d < best_d then
					best, best_d = car, d
				end
			end
		end
		return best
	end

	local function car_named(car: string)
		local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
		local entry = if ok and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] else nil
		st.car_words = if entry ~= nil then entry[2] else "car"
	end

	local function seat_driver(m: any)
		if st.car == nil or not valid(st.car) or m.ped == nil then
			return
		end
		call("PED::SET_PED_INTO_VEHICLE", "h,h,i32->", m.ped, st.car, -1)
		call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", st.car, true, true, false)
		m.seated = true
	end

	local function no_car(why: string)
		if st.getaway ~= "foot" then
			K.log("no getaway car (" .. why .. "): on foot")
			st.getaway = "foot"
			for _, m in crew do
				if m.role == "driver" and m.state == "pending" then
					m.state = "lost"
				end
			end
		end
	end

	local function seat_for(m: any): number
		if st.getaway == "driver" then
			return m.n - 1 -- the front passenger, then the back
		end
		local other = crew[if m.n == 1 then 2 else 1]
		if m.n == 1 or other == nil or other.role ~= "robber" or not loose(other) then
			return -1
		end
		return 0
	end

	local function to_car(m: any)
		m.going, m.go_at, m.seat = "car", secs(), seat_for(m)
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", m.ped, true)
		if st.getaway == "parked" then
			call("VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", st.car, 1)
		end
		call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", m.ped, st.car, 30000, m.seat, 2.0, 0)
		call("PED::SET_PED_KEEP_TASK", "h,b->", m.ped, true)
	end

	local function stop_resist(m: any)
		if m.resisting ~= nil then
			emit("police.chase_off", { person = to_hex(m.ped), release = true })
			m.resisting = nil
		end
	end

	local function resist(m: any, how: string)
		stop_resist(m)
		m.resisting = how
		-- police_duty's own chase or fight from here; an order is its to answer again.
		emit("police.profile", { person = to_hex(m.ped), kind = "robbery", raid_suspect = true,
			find = if m.weapon == "gun" then "a pistol" elseif m.weapon == "knife" then "a knife" else nil, charge = "armed robbery" })
		emit("police.resist_now", { person = to_hex(m.ped), how = how, set = if m.weapon == "gun" then "gun" else nil })
		K.mark(m.ped, "suspect", m.desc, true)
	end

	local function give_up(m: any, why: string)
		stop_resist(m)
		m.state, m.going = "gave_up", nil
		call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", m.ped, true)
		call("TASK::CLEAR_PED_TASKS", "h,b->", m.ped, false)
		if m.weapon ~= nil then
			call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", m.ped, UNARMED, true, 0, false, false, 4)
		end
		call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", m.ped, 28000, K.you.me, -1, 0)
		m.hands_at = secs()
		emit("police.profile", { person = to_hex(m.ped), kind = "robbery", raid_suspect = true,
			find = if m.weapon == "gun" then "a pistol" elseif m.weapon == "knife" then "a knife" else nil, charge = "armed robbery" })
		emit("police.stopped", { person = to_hex(m.ped) })
		K.mark(m.ped, "suspect", m.desc, true)
		emit("police.surrender", { person = to_hex(m.ped) }) -- (backup's officers cuff them if you don't)
		speak(m.ped, "scared")
		K.line(string.format("%s gives up: hands up. Cuff them.", string.upper(string.sub(m.label, 1, 1)) .. string.sub(m.label, 2)))
		K.log(string.format("%s gives up (%s)", m.label, why))
	end

	-- The car goes: whoever is at the wheel drives, and it's a pursuit when you light them up.
	local function drive_off(who: any, why: string)
		if st.car_away or st.car == nil or not valid(st.car) then
			return
		end
		st.car_away, st.away_at, st.wheel = true, secs(), who
		call("VEHICLE::SET_DISABLE_PRETEND_OCCUPANTS", "h,b->", st.car, true)
		call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", st.car, true, true, false)
		call("PED::SET_DRIVER_AGGRESSIVENESS", "h,f32->", who.ped, 1.0)
		call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", who.ped, st.car, GETAWAY_SPEED, GETAWAY_FLAGS, false)
		local you = K.you
		local cx, cy = position(st.car)
		st.chased = you ~= nil and cx ~= nil and cy ~= nil and dist(cx, cy, you.x, you.y) <= R.CHASE_START_M
		-- Near enough: the call turns into a pursuit at once (traffic.luau starts it: the car
		-- won't stop); further off, it's a pursuit when you light them up.
		-- The robbers aboard with guns: the pursuit brain lets them shoot from the car.
		local shooters = {}
		for _, m in crew do
			if m ~= who and m.state == "in_car" and m.weapon == "gun" and m.ped ~= nil and valid(m.ped) then
				table.insert(shooters, to_hex(m.ped))
			end
		end
		emit("police.suspect_car", { car = to_hex(st.car), person = to_hex(who.ped), on = true, stolen = st.getaway == "parked" and not st.car_made,
			blip = false, run = true, charge = "Armed robbery", chase = st.chased, armed = who.weapon == "gun", shooters = shooters })
		K.mark(who.ped, "suspect", who.desc, true)
		emit("police.radio", { tone = "reader_alert" })
		local aboard = 0
		for _, m in crew do
			if m.state == "in_car" or m == who then
				aboard += 1
			end
		end
		if st.chased then
			K.notify("Pursuit", string.format("The robbers are fleeing in a %s, %d aboard. Stay on them and box the car in.",
				st.car_words or "car", aboard), "call")
		else
			K.notify("Suspects fleeing in a car", string.format("%s, %d aboard. Light them up to stop them: they'll run.",
				st.car_words or "A car", aboard), "call")
		end
		K.log(string.format("the car drives off with %d aboard (%s)", aboard, why))
	end

	local function near_you(m: any): number
		local x, y, z = position(m.ped)
		local you = K.you
		if x == nil or y == nil or z == nil or you == nil then
			return math.huge
		end
		return math.sqrt((x - you.x) ^ 2 + (y - you.y) ^ 2 + (z - you.z) ^ 2)
	end

	-- What a robber's choice makes them do, once per change.
	local function act(m: any, choice: string, why: string)
		if choice == "hostage" and not take_hostage(m) then
			return -- (nobody to grab after all: the brain thinks again next time without it)
		end
		if choice ~= "hostage" and m.hostage ~= nil then
			release_hostage(m, why)
		end
		K.log(string.format("%s: %s (%s)%s", m.label, choice, why, if m.choice ~= nil then ", was " .. m.choice else ""))
		m.choice, m.since = choice, secs()
		if choice == "hostage" then
			return
		elseif choice == "carry_on" then
			rob_task(m)
		elseif choice == "grab_go" then
			-- Hurry: half the time that was left, ten seconds at most.
			local left = st.cash_at - secs()
			st.cash_at = secs() + math.min(left * 0.5, R.HURRY_S)
			st.hurried = true
			speak(m.ped, "angry")
			if not m.robbing then
				rob_task(m)
			end
		elseif choice == "leave" or choice == "run_car" or choice == "run_foot" then
			m.robbing = false
			local car_ok = st.getaway ~= "foot" and st.car ~= nil and valid(st.car) and not st.car_away and not m.no_car
			if choice ~= "run_foot" and car_ok then
				stop_resist(m)
				to_car(m)
			elseif choice == "leave" and st.stage == "gone" then
				-- A way off already and nobody about: walking, to blend in.
				m.going = "off"
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", m.ped, true)
				call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", m.ped, 10.0, 0)
			elseif choice == "run_foot" and near_you(m) <= R.CHASE_M then
				m.going = "foot"
				resist(m, "flee")
			else
				-- Away at a run with no officer near: no chase on them until you close in
				-- (think_robber), so a siren a block off doesn't end in "they got away".
				m.going = "off"
				call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", m.ped, true)
				call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", m.ped, if choice == "leave" and st.clerk ~= nil and valid(st.clerk) then st.clerk
					else K.you.me, 0, 0)
				call("PED::SET_PED_KEEP_TASK", "h,b->", m.ped, true)
				if st.arrived then
					K.mark(m.ped, "suspect", m.desc, true) -- (people at the store point the way)
				end
			end
		elseif choice == "fight" then
			m.robbing, m.going = false, nil
			resist(m, if m.weapon ~= nil then "armed" else "fight")
		elseif choice == "give_up" then
			give_up(m, why)
		end
	end

	-- Put in place when you get near. late: seconds past the fair time.
	function inst.stage(late: number, stage: string)
		local now = secs()
		st.stage, st.staged_at = stage, now
		if stage == "robbing" then
			-- Long enough that you get to see it (and longer once you're there: inst.think).
			st.cash_at = now + math.max(-late, R.MIN_SHOW_S) + R.HOLD_S
		else
			st.has_cash, st.cash_at, st.taken = true, now, true
		end
		local you = K.you
		find_site()
		local ok_i, inside = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", px, py, pz)
		st.interior = if ok_i and type(inside) == "number" and inside ~= 0 then inside else nil
		K.log(string.format("the store: %s, the clerk's spot %s", if st.interior ~= nil then "interior " .. tostring(st.interior) else "no interior at its point",
			if st.spot ~= nil then "known" else "not known"))
		-- Held in memory while the call is on, as station_access.luau does for a station: the
		-- store's inside loads well before you're at the door (live 2026-12-17 it came in at
		-- ~30 m, and the robbers with it: "they spawn in super late").
		if st.interior ~= nil and st.pinned == nil and call("INTERIOR::PIN_INTERIOR_IN_MEMORY", "i32->", st.interior) then
			st.pinned = st.interior
		end
		-- The getaway car first: where the crew starts can depend on it.
		if st.getaway ~= "foot" then
			-- A waiting driver sits in their own car on the road right outside the door
			-- (user 2026-12-17: "a car waiting right out side the door with a driver"); a
			-- parked getaway is a car parked near the store.
			-- (Live 2026-12-17 the nearest road was 54 m from the door: a car parked in the
			-- store's lot is nearer, so a waiting driver gets in one of those first.)
			local ox, oy = out_dir()
			local door_x, door_y = px + ox * 6, py + oy * 6
			local dnx, dny, dnz, dh = nil, nil, nil, nil
			if st.getaway == "driver" then
				dnx, dny, dnz, dh = road(door_x, door_y, pz, R.DOOR_CAR_M)
				if dnx == nil then
					-- Right outside the door, facing away from the store (user 2026-12-17: "a car
					-- waiting right out side the door"; a road spot 52 m off wasn't seen at all).
					dnx, dny, dnz = px + ox * R.DRIVER_OUT_M, py + oy * R.DRIVER_OUT_M, pz
					dh = math.deg(math.atan2(-ox, oy))
					st.car_at_door = true
				end
			end
			-- A waiting driver's car is made for them, not one parked in the lot: live 2026-12-17
			-- three getaways from cars parked nose-in couldn't get out with you there (0-3 m/s).
			st.car = if dnx ~= nil then nil else parked_car()
			if st.car ~= nil then
				car_named(st.car)
				local cx0, cy0 = position(st.car)
				K.log(string.format("the getaway car: a parked %s, %.0f m from the store", tostring(st.car_words),
					if cx0 ~= nil and cy0 ~= nil then dist(cx0, cy0, px, py) else -1))
				if st.getaway == "driver" then
					for _, m in crew do
						if m.role == "driver" and m.ped ~= nil and not m.seated then
							seat_driver(m)
						end
					end
				end
			else
				local nx, ny, nz, h = dnx, dny, dnz, dh
				if nx == nil then
					nx, ny, nz, h = road(px, py, pz, 70)
				end
				if nx ~= nil and ny ~= nil and nz ~= nil and (you == nil or dist(nx, ny, you.x, you.y) > 25) then
					st.car_pending = true
					st.car_x, st.car_y, st.car_z = nx, ny, nz
					K.make("car", CAR_MODELS[math.random(#CAR_MODELS)], nx, ny, nz + 0.5, h or 0, function(car, why)
						st.car_pending = false
						if car == nil then
							no_car(tostring(why))
							return
						end
						st.car, st.car_made = car, true
						car_named(car)
						K.log(string.format("the getaway car: their own %s, %s (%.0f m from the door)",
							tostring(st.car_words), if st.car_at_door then "waiting outside the door, facing away" else "put on the road outside",
							dist(nx, ny, door_x, door_y)))
						for _, m in crew do
							if m.role == "driver" and m.ped ~= nil and not m.seated then
								seat_driver(m)
							end
						end
					end)
				else
					no_car("no parked car and no road spot near the store")
				end
			end
		end
		-- Where they are: inside for robbing and leaving; for fleeing, outside on their way
		-- (by the car when there is one); for gone, in the car already or a way down the street.
		local ax, ay = 0.0, 1.0 -- away from you
		if you ~= nil then
			local len = math.max(dist(px, py, you.x, you.y), 1)
			ax, ay = (px - you.x) / len, (py - you.y) / len
		end
		local car_x, car_y, car_z = st.car_x, st.car_y, st.car_z
		if st.car ~= nil then
			car_x, car_y, car_z = position(st.car)
		end
		local out_of_store = stage == "fleeing" or stage == "gone"
		for _, m in crew do
			if m.state ~= "pending" then
				continue
			end
			local x, y, z, snap = px, py, pz, 8
			local by_car = st.getaway ~= "foot" and car_x ~= nil and car_y ~= nil and car_z ~= nil and (m.role == "driver" or out_of_store)
			if by_car then
				-- Between the car and the store: next to it, or a few steps short of it.
				local len = math.max(dist(px, py, car_x, car_y), 1)
				local tx, ty = (px - car_x) / len, (py - car_y) / len
				local out = if m.role == "driver" then 1.8 elseif stage == "fleeing" then math.min(8 + 3 * m.n, len) else 2.5 + m.n
				x, y, z = car_x + tx * out, car_y + ty * out, car_z
			elseif stage == "gone" then
				local out = 55 + 12 * m.n
				x, y, snap = px + ax * out + ay * 3 * (m.n - 1), py + ay * out - ax * 3 * (m.n - 1), 30
			elseif stage == "fleeing" then
				local out = 14 + 4 * m.n
				x, y = px + ax * out + ay * 3 * (m.n - 1), py + ay * out - ax * 3 * (m.n - 1)
			elseif m.lookout then
				-- Just inside the door, a step in from the store's point, watching the street
				-- (seen live 2026-12-16: put beside the first robber they could land outside).
				local ox, oy = out_dir()
				x, y, z, snap = px - ox * 1.0, py - oy * 1.0, pz, 2.0
			elseif st.spot ~= nil then
				-- In front of the counter, across from the clerk.
				local fx, fy = -math.sin(st.spot[4]), math.cos(st.spot[4])
				x, y, z, snap = st.spot[1] + fx * 2.4, st.spot[2] + fy * 2.4, st.spot[3], 2.0
				m.at_counter = true
			else
				x, y = px + 1.2 * (m.n - 1), py + 0.9 * (m.n - 1)
			end
			if m.role == "driver" then
				m.start = seat_driver
			elseif stage == "gone" and by_car then
				m.start = function(r: any)
					if st.car ~= nil and valid(st.car) then
						r.seat = seat_for(r)
						call("PED::SET_PED_INTO_VEHICLE", "h,h,i32->", r.ped, st.car, r.seat)
						r.state = "in_car"
					end
				end
			elseif out_of_store then
				m.start = function(r: any)
					K.mark(r.ped, "suspect", r.desc, true) -- (witnesses are pointing them out)
				end
			end
			-- In a store with an interior: placed exactly (the floor isn't there to snap to
			-- until the interior is in), and only made once it's in, with its clerk
			-- (seen live 2026-12-17: made at 103 m, before the interior came in at ~30 m, they
			-- were put out on the street).
			-- (A checked store, its clerk's spot known, is a store with an inside even when its
			-- interior isn't known yet from where you are.)
			local inside_store = m.role == "robber" and not out_of_store and (st.interior ~= nil or st.spot ~= nil)
			local sx, sy, sz, on_ground = x, y, z, true
			if not inside_store then
				sx, sy, sz, on_ground = safe(x, y, z, snap)
			end
			if m.role == "robber" and out_of_store and not on_ground then
				sx, sy, sz = safe(px, py, pz, 8) -- no footing out there: they start at the store, on their way out
			end
			local heading = math.atan2(-ax, ay) -- facing away from you (forward is (-sin, cos))
			if m.at_counter then
				heading = st.spot[4] + math.pi -- facing the clerk
			elseif m.lookout and not out_of_store then
				local ox, oy = out_dir()
				heading = math.atan2(-ox, oy) -- facing the street
			end
			local function make()
				m.place = { sx, sy, sz }
				K.make("ped", K.vise.mm3_64(m.model), sx, sy, sz + (if inside_store then 0.1 else 0.3), heading, function(ped, _why)
					made(m, ped)
					if ped ~= nil and inside_store then
						m.check_in_at = secs() + 1.5
					end
				end)
			end
			if inside_store and st.clerk == nil then
				m.make_inside = make
				-- The driver's warning while they're still waiting to be made inside (the store
				-- comes in only ~30 m off): they've run out of the door, for the car.
				m.make_out = function()
					local ox, oy = out_dir()
					local qx, qy, qz = safe(px + ox * 3, py + oy * 3, pz, 6)
					m.place, m.start, m.at_counter = { qx, qy, qz }, nil, false
					K.make("ped", K.vise.mm3_64(m.model), qx, qy, qz + 0.3, math.atan2(-ox, oy), function(ped, _why)
						made(m, ped)
					end)
				end
			else
				make()
			end
		end
		if stage == "fleeing" then
			tell("fleeing", "Suspects are leaving the store", "They're out and on the move. Look for them around the store.")
		end
		if stage == "gone" then
			tell("gone", "Suspects have left the store", "They're on the move nearby. Witnesses are pointing them out: look for them.")
		end
	end

	local function officers_seen(m: any, x: number, y: number, z: number, now: number): number
		if not m.saw then
			return 0
		end
		if m.cops_at == nil or now - m.cops_at >= 2.0 then
			m.cops_at, m.cops = now, 0
			for _, ped in K.people_near(x, y, z, 35.0) do
				if ped ~= K.you.me then
					local _, cop = call("PED::_IS_PED_A_COP", "h->b", ped)
					if cop == true and not dead(ped) then
						m.cops += 1
					end
				end
			end
		end
		return 1 + (m.cops or 0)
	end

	local function partner_state(m: any): string
		local any_ok, any_down = false, false
		for _, o in crew do
			if o ~= m and o.role == "robber" then
				if loose(o) then
					any_ok = true
				elseif o.state == "gave_up" or o.state == "arrested" or o.state == "dead" then
					any_down = true
				end
			end
		end
		return if any_down then "down" elseif any_ok then "ok" else "none"
	end

	local function warn_others(m: any, now: number)
		local x, y = position(m.ped)
		for _, o in crew do
			-- (The driver's call also reaches a robber not made yet: live 2026-12-17 the driver
			-- warned before the robbers were in the world, and the warning was lost.)
			local reach = (o.ped ~= nil and loose(o)) or (m.role == "driver" and o.state == "pending")
			if o ~= m and reach and o.aware < Brain.ALERTED and o.warned_at == nil then
				local ox, oy = nil, nil
				if o.ped ~= nil then
					ox, oy = position(o.ped)
				end
				-- (The waiting driver phones them: any distance. Live 2026-12-17 the car was 54 m off,
				-- the warning never landed and the robber kept robbing till you were at the door.)
				if m.role == "driver" or (x ~= nil and y ~= nil and ox ~= nil and oy ~= nil and dist(x, y, ox, oy) <= R.WARN_M) then
					o.warned_at = now + R.WARN_S + 0.6 * math.random()
					-- (Live 2026-12-17: robbers made only once you were at the door got the warning
					-- there, cornered: never a run for the car. Warned with you still out of sight,
					-- they come out now.)
					local you = K.you
					-- (A siren only: lights alone, or a quiet arrival, and they're still inside for you
					-- to walk in on: "A siren will warn them: decide how you arrive.")
					if m.role == "driver" and m.heard_siren and o.make_inside ~= nil and o.make_out ~= nil and you ~= nil
						and dist(you.x, you.y, px, py) > R.RUN_OUT_M then
						o.make_inside = nil
						o.make_out()
						K.log(string.format("%s: out of the door on the driver's warning (you %.0f m off)", o.label, dist(you.x, you.y, px, py)))
					end
				end
			end
		end
	end

	local function resolve(m: any, state: string, why: string)
		if m.state == state then
			return
		end
		K.log(string.format("%s: %s (%s)", m.label, state, why))
		if m.hostage ~= nil then
			release_hostage(m, state)
		end
		m.state = state
		if state == "escaped" or state == "let_go" then
			if m.had_cash == nil then
				m.had_cash = st.has_cash
			end
			if m.ped ~= nil then
				K.mark(m.ped, "suspect", m.desc, false)
			end
		end
	end

	local function in_car(m: any): boolean
		local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", m.ped, false, true, false)
		return riding == true
	end

	-- One robber, four times a second.
	local function think_robber(m: any, you: any, now: number)
		local x, y, z = position(m.ped)
		if x == nil or y == nil or z == nil then
			return
		end
		if m.draw_at ~= nil and now >= m.draw_at and not m.armed then
			draw(m)
			m.drawn_check = now
		elseif m.armed and not m.drawn and m.drawn_check ~= nil and now - m.drawn_check >= 1.0 and m.state == "free" then
			-- The give is queued: the gun may not have been there to draw. Again until it's in hand
			-- (seen live 2026-12-16: the robber stood empty-handed, the gun out only later).
			m.drawn_check = now
			local item = if m.weapon == "gun" then PISTOL else KNIFE
			local ok_w, held = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", m.ped)
			m.draw_tries = (m.draw_tries or 0) + 1
			if not ok_w or held == item or m.draw_tries > 12 then
				m.drawn = true
				K.log(string.format("%s: the %s %s", m.label, m.weapon, if ok_w and held == item then "is in their hand" else "may not be in their hand"))
			else
				draw(m)
				if m.choice == "carry_on" or m.choice == "grab_go" then
					m.robbing, m.faced = false, false -- (the task again, with the gun now there)
				end
			end
		end
		if m.state == "in_car" then
			-- A passenger of a car that stopped for good: out, and thinking again without it.
			if st.car_away and st.car ~= nil and valid(st.car) and m ~= st.wheel then
				local _, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", st.car)
				if type(speed) == "number" and speed > 6 then
					st.drove = true
				end
				if st.drove and type(speed) == "number" and speed < 1.0 then
					m.still = (m.still or 0) + 1
					if m.still >= 12 then
						call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", m.ped, 0, 0)
						m.state, m.no_car, m.choice, m.going, m.left_at = "free", true, nil, nil, now
						m.aware, m.saw = Brain.ALERTED, true
						K.log(m.label .. " bails out of the stopped car")
					end
				else
					m.still = 0
				end
			end
			return
		end
		if m.left_at ~= nil and now - m.left_at < 2.0 then
			return -- (getting out)
		end
		-- What they notice. Inside the store they face the counter and look round now and
		-- then (the nervous ones more often): coming in behind them can go unseen.
		local ordered = m.ordered_at ~= nil and now - m.ordered_at <= 2.0
		local warned = m.warned_at ~= nil and now >= m.warned_at
		local _, room = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", m.ped)
		local indoors = type(room) == "number" and room ~= 0
		-- Made inside: still out of the store a moment later, they're put back in their place.
		if m.check_in_at ~= nil and now >= m.check_in_at then
			m.check_in_at = nil
			local px2, py2 = x, y
			if room == st.interior then
				K.log(string.format("%s is inside the store", m.label))
			elseif m.place ~= nil then
				call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", m.ped, m.place[1], m.place[2], m.place[3], false, false, false, 0.0)
				K.log(string.format("%s was put outside the store (%.1f m from their place): moved back in",
					m.label, dist(px2, py2, m.place[1], m.place[2])))
				m.robbing = false
			end
		end
		if m.glance_next == nil then
			m.glance_next = now + 1 + math.random() * 3
		end
		if now >= m.glance_next then
			m.glance_until = now + R.GLANCE_S
			m.glance_next = now + 3 + 7 * m.nerve + math.random() * 3
		end
		-- (The lookout's whole job is watching the street.)
		local glancing = m.lookout or m.aware > Brain.UNAWARE or (m.glance_until ~= nil and now < m.glance_until)
		local cues, d, view = K.sense.cues(you, m.ped, x, y, z, { ordered = ordered, warned = warned, indoors = indoors, glancing = glancing })
		local level, seen, what = Brain.notice(cues)
		-- A sight needs a moment to land: a quick flash past the window doesn't alert anyone.
		if level == Brain.ALERTED and seen and m.aware < Brain.ALERTED and not cues.aimed and not cues.ordered and d > Brain.CLOSE_M then
			if m.spot_since == nil then
				m.spot_since = now
			end
			if now - m.spot_since < (if indoors then R.REACT_IN_S else R.REACT_S) then
				level, seen = m.aware, false
			end
		elseif not seen then
			m.spot_since = nil
		end
		if seen then
			m.saw = true
		end
		if level > m.aware then
			m.aware = level
			K.log(string.format("%s is %s: %s (you %.0f m off%s)", m.label, if level == Brain.ALERTED then "alerted" else "uneasy", what, d,
				if view then ", in view" else ""))
			if level == Brain.ALERTED then
				warn_others(m, now)
				speak(m.ped, "shocked")
			end
		end
		if view and d <= 40 and m.ped ~= nil then
			K.mark(m.ped, "suspect", m.desc, true)
		end
		-- What they do about it.
		local inside = dist(x, y, st.cx, st.cy) <= R.STORE_M or (st.interior ~= nil and room == st.interior)
		-- Holding a hostage: the standoff decides, nothing else.
		if m.hostage ~= nil then
			local h = m.hostage
			local reach = 99
			if valid(h) then
				local hx, hy = position(h)
				if hx ~= nil and hy ~= nil then
					reach = dist(x, y, hx, hy)
				end
			end
			if not valid(h) or dead(h) then
				release_hostage(m, "the hostage is gone")
				m.choice = nil
			elseif m.grabbing and reach > R.GRAB_M and now - (m.hostage_at or now) > R.GRAB_S then
				release_hostage(m, "couldn't get to them")
				m.grabbing, m.choice = false, nil
			elseif m.grabbing and reach > R.GRAB_M then
				if m.grab_task_at == nil or now - m.grab_task_at >= 1.5 then
					grab_step(m)
				end
			else
				if m.grabbing then
					grabbed(m)
				end
				if cues.aimed then
					m.aimed_since = m.aimed_since or now
				else
					m.aimed_since = nil
				end
				if d >= Brain.BACK_M and not cues.aimed then
					m.backed_since = m.backed_since or now
				else
					m.backed_since = nil
				end
				local how, why = Brain.standoff({ police_m = d, gun_on_me = cues.aimed == true, ordered = ordered,
					aimed_for = if m.aimed_since ~= nil then now - m.aimed_since else 0,
					backed_for = if m.backed_since ~= nil then now - m.backed_since else 0,
					held = now - (m.hostage_at or now), nerve = m.nerve, seen = officers_seen(m, x, y, z, now),
					shots = you.shot_ago <= 10, partner = partner_state(m), walking = m.walking == true })
				if how ~= m.stand then
					K.log(string.format("%s, holding the hostage: %s (%s)", m.label, how, why))
					m.stand = how
				end
				if how == "release" then
					act(m, "give_up", why)
				elseif how == "fight" then
					act(m, "fight", why)
				elseif how == "walk_out" then
					if not m.walking then
						-- Out of the door, then to the car (theirs, if they can still reach it) or
						-- a way down the street away from you, where the hostage is let go.
						m.walking = true
						call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->", h, m.ped,
							0.0, R.SHIELD_FORWARD, 0.0, 1.0, -1, 0.25, false, false, true, false, false)
						local ox, oy = out_dir()
						m.wps = { { px + ox * 2.0, py + oy * 2.0, pz } }
						local car_ok = st.getaway ~= "foot" and st.car ~= nil and valid(st.car) and not st.car_away and not m.no_car
						if car_ok then
							local cx, cy, cz = position(st.car :: string)
							if cx ~= nil and cy ~= nil and cz ~= nil then
								table.insert(m.wps, { cx, cy, cz, car = true })
							end
						end
						if #m.wps == 1 then
							local ax, ay = ox, oy
							local len = dist(px, py, you.x, you.y)
							if len > 1 then
								ax, ay = (px - you.x) / len, (py - you.y) / len
							end
							local sx, sy, sz = safe(px + ax * R.WALK_OUT_M, py + ay * R.WALK_OUT_M, pz, 8)
							table.insert(m.wps, { sx, sy, sz })
						end
						K.line(string.format("%s is walking the hostage out. Hold back, or close in with your gun on them.",
							string.upper(string.sub(m.label, 1, 1)) .. string.sub(m.label, 2)))
					end
					local wp = m.wps ~= nil and m.wps[1] or nil
					if wp ~= nil and dist(x, y, wp[1], wp[2]) <= (if wp.car then 4.0 else 1.5) then
						table.remove(m.wps, 1)
						m.aim_task_at = nil
						if #m.wps == 0 then
							-- Out: the hostage pushed away, and off they go.
							local car_ok = wp.car == true and st.car ~= nil and valid(st.car) and not st.car_away
							act(m, if car_ok then "run_car" else "run_foot", "out with the hostage: lets them go and runs")
							return
						end
						wp = m.wps[1]
					end
					if wp ~= nil and (m.aim_task_at == nil or now - m.aim_task_at >= 2.0) then
						shield_task(m, wp[1], wp[2], wp[3])
					end
					if reach > 2.0 then
						pin_hostage(m, true) -- (fell behind: back in front)
						call("TASK::TASK_FOLLOW_TO_OFFSET_OF_ENTITY", "h,h,v3,f32,i32,f32,b,b,b,b,b->", h, m.ped,
							0.0, R.SHIELD_FORWARD, 0.0, 1.0, -1, 0.25, false, false, true, false, false)
					end
				else
					if m.walking then
						m.walking = false
						m.aim_task_at, m.pin_task_at = nil, nil
					end
					pin_hostage(m, false)
					if m.aim_task_at == nil or now - m.aim_task_at >= R.AIM_REFRESH_S then
						shield_task(m, nil, nil, nil)
					end
					if m.shout_at == nil or now - m.shout_at >= R.SHOUT_S then
						m.shout_at = now
						speak(m.ped, "angry")
					end
				end
				return
			end
		end
		-- Trapped: inside with an officer in there, or at or near the door (seen, or the
		-- lookout's warning said so): running out of the front isn't a way out.
		local you_in = dist(you.x, you.y, st.cx, st.cy) <= R.CORNER_M
		local door_blocked = dist(you.x, you.y, px, py) <= R.DOOR_BLOCK_M
		local cornered = inside and (m.saw or warned) and (you_in or door_blocked)
		local car_ok = st.getaway ~= "foot" and st.car ~= nil and valid(st.car) and not st.car_away and not m.no_car
		if car_ok then
			local cx, cy = position(st.car)
			if cx == nil or cy == nil then
				car_ok = false
			else
				-- They can get to it before you get to it, and you aren't standing at it.
				local yours, theirs = dist(you.x, you.y, cx, cy), dist(x, y, cx, cy)
				car_ok = (not m.saw) or (yours > 8 and theirs < yours + 6)
			end
		end
		local view_of: any = { aware = m.aware, seen = officers_seen(m, x, y, z, now), has_cash = st.has_cash,
			cash_left = math.max(st.cash_at - now, 0), armed = m.weapon, nerve = m.nerve, greed = m.greed,
			cornered = cornered, hostage_ok = cornered and m.weapon ~= nil and hostage_target(m) ~= nil,
			in_store = inside and st.stage ~= "fleeing" and st.stage ~= "gone",
			police_m = if m.saw then d else math.huge, gun_on_me = cues.aimed == true, ordered = ordered, car = car_ok,
			partner = partner_state(m), shots = you.shot_ago <= 10, now = m.choice, held = now - m.since }
		local choice, why = Brain.decide(view_of)
		if choice ~= m.choice then
			act(m, choice, why)
		end
		-- Keeping at it.
		if m.choice == "hostage" then
			-- (Taken this think: the shield task is already given.)
		elseif m.choice == "carry_on" or m.choice == "grab_go" then
			if m.lookout then
				if not m.robbing then
					rob_task(m)
				end
			elseif st.clerk ~= nil and (not m.robbing or m.aim_task_at == nil or now - m.aim_task_at >= R.AIM_REFRESH_S) then
				rob_task(m) -- (renewed: the gun stays on the clerk)
			elseif not m.robbing and st.clerk == nil and st.spot ~= nil and m.armed and not m.faced then
				-- The clerk isn't in the world yet (you're far): at the counter, facing it.
				m.faced = true
				call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", m.ped, st.spot[1], st.spot[2], st.spot[3], -1)
				if st.aim_at == nil then
					st.aim_at = now
				end
			end
		elseif m.going == "car" then
			if in_car(m) then
				m.state, m.going = "in_car", nil
				K.log(m.label .. " is in the car")
			elseif not car_ok or now - m.go_at > R.CAR_TRY_S then
				m.no_car = true -- (the brain sends them on foot at the next think)
				m.going = nil
				call("TASK::CLEAR_PED_TASKS", "h,b->", m.ped, false)
				K.log(m.label .. " can't get to the car")
			else
				local cx, cy = position(st.car)
				local near = cx ~= nil and cy ~= nil and dist(x, y, cx, cy) <= 4.0
				if near and m.door_at == nil then
					m.door_at = now
				elseif near and now - m.door_at > 7 then
					call("PED::SET_PED_INTO_VEHICLE", "h,h,i32->", m.ped, st.car, m.seat) -- stuck at the door: in they go
				elseif now - (m.tasked_at or m.go_at) >= 4 then
					m.tasked_at = now
					call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", m.ped, st.car, 30000, m.seat, 2.0, 0)
				end
			end
		elseif m.going == "off" then
			if m.choice == "run_foot" and d <= R.CHASE_M then
				-- You've closed in on a runner: a foot chase from here.
				m.going = "foot"
				resist(m, "flee")
			elseif dist(x, y, px, py) >= R.AWAY_M and d >= R.LOST_M then
				resolve(m, "escaped", "away before you got near")
			end
		end
	end

	local function think_driver(m: any, you: any, now: number)
		if st.car == nil or not valid(st.car) then
			if not st.car_pending then
				resolve(m, "escaped", "no car to wait in")
				K.free(m.ped)
			end
			return
		end
		if not m.seated then
			seat_driver(m)
		end
		if st.car_away then
			return
		end
		local x, y, z = position(m.ped)
		if x == nil or y == nil or z == nil then
			return
		end
		local cues, d = K.sense.cues(you, m.ped, x, y, z, nil)
		local level, seen, what = Brain.notice(cues)
		if seen then
			m.saw = true
		end
		if level > m.aware then
			m.aware = level
			if string.find(tostring(what), "siren", 1, true) ~= nil then
				m.heard_siren = true
			end
			K.log(string.format("the driver is %s: %s (you %.0f m off)", if level == Brain.ALERTED then "alerted" else "uneasy", what, d))
		end
		local free, aboard = 0, 0
		for _, o in crew do
			if o.role == "robber" then
				if o.state == "in_car" then
					aboard += 1
				elseif o.state == "free" or o.state == "pending" then
					free += 1
				end
			end
		end
		local police_m = if m.saw then d else math.huge
		if police_m <= 15 then
			m.near_since = m.near_since or now
		else
			m.near_since = nil
		end
		local choice, why = Brain.driver({ aware = m.aware, police_m = police_m, free = free, aboard = aboard,
			warned = m.warned == true, near_s = if m.near_since ~= nil then now - m.near_since else 0 })
		if choice == "warn" then
			m.warned = true
			warn_others(m, now)
			speak(m.ped, "shocked")
			K.log("the driver warns the others")
		elseif choice == "leave" then
			drive_off(m, why)
		end
	end

	-- Four times a second once staged.

	-- The store's doors. The game locks a store after trouble there (user 2026-12-17: "the
	-- stores can be locked after a disturbance"): you couldn't get in, nor the robbers out to
	-- their car. While the call is on, any locked door of the store (a door within DOOR_M of
	-- its point that opens into its interior) is unlocked, as station_access.luau unlocks
	-- station doors (the same door natives). Left unlocked after: relocking it with you
	-- inside would shut you in.
	local doors: { [string]: any } = {}
	local doors_found, doors_scan_at, doors_next = 0, -math.huge, 0
	local function store_doors(now: number)
		local you = K.you
		if now < doors_next or you == nil or dist(you.x, you.y, px, py) > R.DOOR_NEAR_M then
			return
		end
		doors_next = now + 1.0
		if doors_found == 0 and now - doors_scan_at >= 3.0 then
			doors_scan_at = now
			BankObjects.nearby_doors(call, valid, { px, py, pz }, R.DOOR_M, function(entity: string, door: any)
				if doors[entity] ~= nil then
					return
				end
				local x, y, z = position(entity)
				-- (Only doors near the point: the interior lookup answers for a box round the
				-- whole building, 30-55 m, so it can't tell the store's doors from a neighbour's.)
				if x ~= nil and y ~= nil and z ~= nil and math.abs(z - pz) <= 4 and dist(x, y, px, py) <= R.DOOR_NEAR_POINT_M then
					doors[entity] = { door = door, entry = { doors = { { entity = entity, door = door } } }, passable = false,
						near = dist(x, y, px, py) <= R.DOOR_PASS_M }
					doors_found += 1
				end
			end, R.DOOR_LOOK) -- (live 2026-12-17 the door wasn't among the first 32 things there: locked, not found)
			if doors_found > 0 then
				K.log(string.format("the store's doors: %d found", doors_found))
			end
		end
		for entity, d in doors do
			if not valid(entity) then
				continue
			end
			local ok_p, physics = call("OBJECT::DOOR_SYSTEM_GET_IS_PHYSICS_LOADED", "u64->b", d.door)
			if not ok_p or physics ~= true then
				continue
			end
			-- Unlocked and held open, as a station's doors are (BankObjects.open_entry): live
			-- 2026-12-17 unlocking alone left the door shut to you and the robbers.
			if d.first == nil then
				d.first = now
				local _, locked = call("OBJECT::_IS_LOCKED_DOOR", "u64->b", d.door)
				K.log("the store's door: " .. (if locked == true then "locked: opening it" else "not locked: holding it open"))
			end
			local open = BankObjects.open_entry(call, d.entry, { px, py, pz })
			if open and not d.open then
				d.open = true
				K.log(string.format("the store's door is open (%.1f s)", now - d.first))
			elseif not open and not d.open and not d.stuck and now - d.first >= 5 then
				d.stuck = true
				local _, locked = call("OBJECT::_IS_LOCKED_DOOR", "u64->b", d.door)
				local _, ratio = call("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", d.door)
				-- The game keeps it locked (a store shut after trouble): made passable instead,
				-- left standing (no collision, as spikes.luau's strips), put back when the call ends.
				local passable = d.near and call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", entity, false, true, true)
				d.passable = passable
				K.log(string.format("the store's door: still shut after 5 s (locked %s, open %s): %s", tostring(locked), tostring(ratio),
					if passable then "made passable" elseif d.near then "could not be made passable" else "left (not the way in)"))
			end
		end
	end

	function inst.think(_dt: number, _late: number)
		local you, now = K.you, secs()
		store_doors(now)
		-- A checked store whose interior wasn't known when it was staged: looked up again as you
		-- come near (it streams in late), then held in memory as at staging.
		if st.interior == nil and st.spot ~= nil and st.stage ~= nil and (st.interior_look == nil or now - st.interior_look >= 1.0)
			and dist(you.x, you.y, px, py) <= R.INTERIOR_LOOK_M then
			st.interior_look = now
			local ok_i, inside = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", px, py, pz)
			if ok_i and type(inside) == "number" and inside ~= 0 then
				st.interior = inside
				K.log(string.format("the store: interior %d, known now (you %.0f m off)", inside, dist(you.x, you.y, px, py)))
				if st.pinned == nil and call("INTERIOR::PIN_INTERIOR_IN_MEMORY", "i32->", inside) then
					st.pinned = inside
				end
			end
		end
		-- You've come near enough to see in: at least SHOWN_S of the robbery left to see.
		if st.stage == "robbing" and not st.seen_store and not st.has_cash and dist(you.x, you.y, px, py) <= R.SEE_M then
			st.seen_store = true
			if not st.hurried then -- (they know you're coming: no waiting for you)
				st.cash_at = math.max(st.cash_at, now + R.SHOWN_S)
			end
			K.log(string.format("you're near the store: the robbery has %.0f s left", st.cash_at - now))
		end
		-- The clerk, once the store's people are there.
		-- (Not while someone is still being made: a new person is in the world a moment
		-- before they're ours, and would be taken for the clerk or a customer.)
		if st.clerk == nil and (st.stage == "robbing" or st.stage == "leaving") and #c.queue == 0 then
			if st.clerk_look == nil or now - st.clerk_look >= 1.0 then
				st.clerk_look = now
				local ped = find_clerk(you)
				if ped ~= nil then
					set_clerk(ped, false, you)
				elseif st.interior ~= nil or st.spot ~= nil then
					-- The store's own clerk comes with its interior, when you're near. Still nobody
					-- behind the counter a few seconds after that: one of ours, where the spot is known.
					if st.near_at == nil and dist(you.x, you.y, px, py) <= R.CLERK_NEAR_M then
						st.near_at = now
					end
					-- (Pinned: the store's floor at the clerk's spot is there before you are.)
					if st.near_at == nil and st.pinned ~= nil and st.spot ~= nil then
						local floor_in, why = store_floor()
						if floor_in then
							st.near_at = now
							K.log(string.format("the store's inside is in (you %.0f m off)", dist(you.x, you.y, px, py)))
						elseif (st.floor_told or 0) < 3 and now - (st.floor_told_at or -math.huge) >= 5 then
							-- (Live check 4: Key Lento's never came in from 105 m: why, in the log.)
							st.floor_told, st.floor_told_at = (st.floor_told or 0) + 1, now
							K.log(string.format("the store's inside: not in yet (%s; you %.0f m off)", why, dist(you.x, you.y, px, py)))
						end
					end
					if st.spot ~= nil and st.near_at ~= nil and now - st.near_at >= R.CLERK_WAIT_S and not st.clerk_asked then
						st.clerk_asked = true
						K.make("ped", K.vise.mm3_64(CLERKS[math.random(#CLERKS)]), st.spot[1], st.spot[2], st.spot[3] + 0.1, st.spot[4], function(made_ped, _why)
							if made_ped ~= nil then
								set_clerk(made_ped, true, you)
							end
						end)
					end
				elseif now - st.staged_at >= R.CLERK_WAIT_S and not st.clerk_asked then
					st.clerk_asked = true
					local sx, sy, sz = safe(px + 2.5, py, pz, 8)
					K.make("ped", K.vise.mm3_64(CLERKS[math.random(#CLERKS)]), sx, sy, sz + 0.3, 0, function(made_ped, _why)
						if made_ped ~= nil then
							set_clerk(made_ped, true, you)
						end
					end)
				end
			end
		elseif st.clerk ~= nil and st.clerk_task == nil and not st.calmed then
			clerk_react()
		elseif st.clerk_task == "hands" and not st.calmed and now - st.clerk_at >= 24 then
			clerk_react()
		elseif st.clerk_task == "intimidated" and not st.calmed and now - st.clerk_at >= 4 then
			-- The game's own reaction ended (or never started): hands up the plain way.
			local ok, status = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", st.clerk, INTIMIDATED_TASK, false)
			st.clerk_at = now
			if ok and status ~= 0 and status ~= 1 and valid(st.clerk) and not dead(st.clerk) then
				clerk_react()
			end
		end
		-- The cash: theirs once the gun has been on the clerk long enough.
		if not st.has_cash and st.aim_at ~= nil and now >= st.cash_at and now - st.aim_at >= R.AIM_S then
			for _, m in crew do
				if m.role == "robber" and m.state == "free" and m.ped ~= nil and valid(m.ped) and not dead(m.ped)
					and (m.choice == nil or m.choice == "carry_on" or m.choice == "grab_go") then
					st.has_cash, st.taken, m.had_cash = true, true, true
					K.log("the robbers have the cash")
					break
				end
			end
		end
		local robbers_near = false
		for _, m in crew do
			if m.ped == nil or resolved(m) then
				continue
			end
			if not valid(m.ped) then
				resolve(m, "escaped", "gone from the world")
				continue
			end
			if dead(m.ped) then
				stop_resist(m)
				resolve(m, "dead", "shot")
				continue
			end
			if m.state == "gave_up" then
				local _, cuffed = call("TASK::IS_PED_CUFFED", "h->b", m.ped)
				if cuffed == true then
					resolve(m, "arrested", "cuffed")
				elseif not m.ordered_down and now - m.hands_at >= 25 then
					m.hands_at = now
					call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", m.ped, 28000, you.me, -1, 0)
				end
				continue
			end
			if m.role == "driver" then
				think_driver(m, you, now)
			else
				think_robber(m, you, now)
				local x, y = position(m.ped)
				if m.state == "free" and (m.robbing or (x ~= nil and y ~= nil and dist(x, y, st.cx, st.cy) <= R.STORE_M + 6)) then
					robbers_near = true
				end
			end
		end
		-- Their own car: whoever is at the wheel goes when the rest are in or not coming.
		if st.getaway == "parked" and st.car ~= nil and valid(st.car) and not st.car_away then
			local wheel, coming = nil, 0
			for _, m in crew do
				if m.state == "in_car" and m.seat == -1 then
					wheel = m
				elseif m.state == "free" and m.going == "car" then
					coming += 1
				end
			end
			if wheel ~= nil then
				wheel.wheel_at = wheel.wheel_at or now
				if coming == 0 or now - wheel.wheel_at >= R.CAR_WAIT_S then
					drive_off(wheel, if coming == 0 then "everyone's in" else "done waiting")
				end
			end
		end
		-- The car got clean away (nobody lit it up): everyone aboard with it.
		if st.car_away then
			local cx, cy = nil, nil
			if st.car ~= nil and valid(st.car) then
				cx, cy = position(st.car)
			end
			if (cx == nil or cy == nil or dist(cx, cy, you.x, you.y) >= R.CAR_GONE_M) and not (st.chased and cx ~= nil) then
				for _, m in crew do
					if m.state == "in_car" or m == st.wheel then
						if not resolved(m) then
							resolve(m, "escaped", "the car got away")
						end
					end
				end
			end
		end
		-- The store's people get up once no robber is left in there.
		if robbers_near then
			st.clear_since = nil
		else
			st.clear_since = st.clear_since or now
		end
		if st.clerk_task ~= nil and not st.calmed and st.hostage == nil and st.clear_since ~= nil and now - st.clear_since >= 4 then
			calm()
		end
		-- No clerk could be had at all: they empty the register themselves.
		if st.aim_at == nil and now - st.staged_at >= 20 then
			st.aim_at = now
		end
		-- Everyone accounted for and nobody in custody: it ends on its own.
		local all, held = true, false
		for _, m in crew do
			if not resolved(m) then
				all = false
			end
			if m.state == "arrested" or m.state == "dead" then
				held = true
			end
		end
		local nobody = true
		for _, m in crew do
			if m.role == "robber" and m.state ~= "lost" then
				nobody = false
			end
		end
		if nobody then
			K.line("Dispatch: the store reports the suspects are gone. Call cancelled.")
			K.over("dropped")
			return
		end
		if all and not held and #c.queue == 0 then
			st.over_at = st.over_at or now + 4
			if now >= st.over_at then
				K.code4("everyone got away")
			end
		end
	end

	function inst.event(event: string, ped: string, _p: any)
		local m = mine(ped)
		if m == nil then
			return
		end
		if event == "police.kit_order" then
			m.ordered_at = secs()
		elseif event == "police.order" or event == "police.officer_order" then
			-- police_duty (or a backup officer) put them down (a runner caught, a fighter who had
			-- enough, one who gave up).
			if m.hostage ~= nil then
				release_hostage(m, "put down")
			end
			if m.state ~= "gave_up" then
				m.resisting, m.going = nil, nil
				m.state, m.choice, m.hands_at, m.ordered_down = "gave_up", "give_up", secs(), true
				K.mark(m.ped, "suspect", m.desc, true)
				emit("police.surrender", { person = to_hex(m.ped) })
				K.log(m.label .. " is down (ordered" .. (if event == "police.officer_order" then " by an officer)" else ")"))
			else
				m.ordered_down = true
			end
		elseif event == "police.arrested" or event == "police.booked" then
			m.resisting = nil
			resolve(m, "arrested", event)
		elseif event == "police.escaped" then
			m.resisting = nil
			resolve(m, "escaped", "got away from you")
			if m == st.wheel or m.state == "in_car" then
				for _, o in crew do
					if o.state == "in_car" then
						resolve(o, "escaped", "the car got away")
					end
				end
			end
		elseif event == "police.let_go" or event == "police.released" then
			if m.state == "gave_up" then
				resolve(m, "let_go", "you let them go")
			end
		end
	end

	-- You're at the store: whoever already ran is pointed out.
	function inst.arrived()
		st.arrived = true
		local running = 0
		for _, m in crew do
			if m.role == "robber" and m.ped ~= nil and m.state == "free" and m.going == "off" then
				K.mark(m.ped, "suspect", m.desc, true)
				running += 1
			end
		end
		if running > 0 then
			tell("ran", "Suspects ran from the store", "People are pointing the way they went: they're on your map. Go after them.")
		end
	end

	function inst.following(): boolean
		return st.car_away and st.wheel ~= nil and not resolved(st.wheel) and st.car ~= nil and valid(st.car)
	end

	function inst.where(): (number?, number?, number?)
		if inst.following() then
			return position(st.car)
		end
		return nil, nil, nil
	end

	function inst.brief(arrived: boolean): (string, string, string?, boolean)
		local running, waiting, free = 0, 0, 0
		local all = true
		for _, m in crew do
			if not resolved(m) then
				all = false
			end
			if m.state == "gave_up" then
				waiting += 1
			elseif loose(m) and m.ped ~= nil then
				free += 1
				if m.going == "foot" or m.going == "car" or m.going == "off" or m.state == "in_car" or m.resisting == "flee" then
					running += 1
				end
			end
		end
		if all then
			return "done", "Done here. Clear the call: Code 4 on the Dispatch panel.", nil, false
		elseif st.hostage ~= nil then
			return "scene", "A robber has a hostage. Back off and they'll walk out; keep your gun on them and order them to let go. Don't rush them.", nil, false
		elseif st.car_away and inst.following() then
			return "scene", "The suspects are getting away in a car. Light them up and stop them.", nil, true
		elseif waiting > 0 and free == 0 then
			return "scene", "A suspect has given up. Cuff them.", nil, false
		elseif running > 0 then
			return "scene", "Suspects are running. Go after them.", nil, true
		elseif not arrived then
			return "route", R.route, nil, false
		end
		return "scene", "Robbery in progress. Stop the suspects.", nil, false
	end

	function inst.summary(_asked: boolean): (string, string, boolean)
		local arrested, down, escaped, left, surrendered = 0, 0, 0, 0, 0
		local cash_gone = false
		for _, m in crew do
			if m.state == "arrested" then
				arrested += 1
			elseif m.state == "dead" then
				down += 1
			elseif m.state == "lost" then
				-- (never made)
			elseif m.state == "escaped" or m.state == "let_go" then
				escaped += 1
				if m.role == "robber" and (m.had_cash or st.taken) then
					cash_gone = true
				end
			elseif m.state == "gave_up" then
				surrendered += 1 -- gave up, never cuffed
			else
				left += 1 -- cleared with them still loose
				if m.role == "robber" and st.taken then
					cash_gone = true
				end
			end
		end
		local n = arrested + down + escaped + left + surrendered
		local parts = {}
		if arrested > 0 then table.insert(parts, string.format("%d in custody", arrested)) end
		if down > 0 then table.insert(parts, string.format("%d down", down)) end
		if surrendered > 0 then table.insert(parts, string.format("%d gave up but wasn't taken in", surrendered)) end
		if escaped + left > 0 then table.insert(parts, string.format("%d got away", escaped + left)) end
		local clerk_ok = st.clerk == nil or not valid(st.clerk) or not dead(st.clerk)
		local hurt = 0
		for _, ped in st.customers do
			if valid(ped) and dead(ped) then
				hurt += 1
			end
		end
		local text = string.format("%d suspect%s: %s. %s %s", n, if n == 1 then "" else "s", if #parts > 0 then table.concat(parts, ", ") else "none found",
			if not st.taken then "Nothing was taken." elseif cash_gone then "The cash is gone." else "The cash was recovered.",
			if not clerk_ok then "The clerk was killed." elseif hurt > 0 then "A customer was killed." else "Nobody in the store was hurt.")
		if st.hostage_taken then
			text ..= if st.hostage_freed then " A hostage was taken and got away safe." else " A hostage was taken."
		end
		local r = if not clerk_ok or hurt > 0 or arrested + down == 0 then "poor" elseif escaped + left + surrendered > 0 then "fair" else "good"
		return text, r, arrested > 0
	end

	function inst.clean(_how: string)
		calm()
		release_store()
		-- A door made passable gets its collision back (left unlocked: relocking could shut you in).
		for entity, d in doors do
			if d.passable and valid(entity) then
				call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", entity, true, true, true)
			end
		end
		if st.car ~= nil and valid(st.car) and st.car_away then
			emit("police.suspect_car", { car = to_hex(st.car), on = false })
		end
		for _, m in crew do
			if m.ped ~= nil and valid(m.ped) and not dead(m.ped) then
				local _, cuffed = call("TASK::IS_PED_CUFFED", "h->b", m.ped)
				if m.state == "arrested" or cuffed == true then
					continue -- yours: police_arrest has them
				end
				if m.resisting ~= nil then
					emit("police.chase_off", { person = to_hex(m.ped), release = true })
				end
				if m.state == "gave_up" then
					emit("police.drop", { person = to_hex(m.ped) })
					emit("police.released", { person = to_hex(m.ped) })
				end
				if m.weapon ~= nil then
					call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", m.ped, UNARMED, true, 0, false, false, 4)
				end
				if m.state ~= "in_car" and m ~= st.wheel then
					K.free(m.ped)
				end
			end
		end
	end

	return inst
end

return R
