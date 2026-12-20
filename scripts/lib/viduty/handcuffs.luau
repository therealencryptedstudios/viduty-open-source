--!strict
-- Visible handcuffs (user 2026-12-15, after Florinida FR): the game's own handcuff
-- model (prop_am_ped_handcuffs_01a; names from the NotHGM gta6-hash-database) on the
-- right wrist of anyone arrest.luau cuffs, taken off when the game no longer has them
-- cuffed or they're gone. The cuffing itself stays the game's (TASK::_CUFF_PED): this is
-- only the look.
--
-- How (each native but one live elsewhere in viDuty or NEST): the model is asked for with
-- VISE::_CREATE_OBJECT at the wrist and found with OBJECT::GET_CLOSEST_OBJECT_OF_TYPE
-- (spikes.luau), its collision off (ENTITY::SET_ENTITY_COLLISION), pinned with
-- ENTITY::ATTACH_ENTITY_TO_ENTITY (arrest, k9, nest_wear), and taken off with
-- ENTITY::DETACH_ENTITY + OBJECT::DELETE_OBJECT. New here: the wrist bone,
-- ENTITY::GET_ENTITY_BONE_INDEX_BY_NAME "h,i32->i32" (VISE's profile: corroborated), named
-- by the lowercase joaat of SKEL_R_Hand (vise.joaat); Florinida FR calls it live the same
-- way. A bone index outside 1-1023, or one more than 2.3 m from the person, is not used.
-- Where the ring sits on the wrist (the ring's centre 6.4 cm from the model's pivot, the
-- ring turned a quarter turn about Y, in radians) is Florinida FR's measurement of the
-- model; settings.luau cuffs_offset / cuffs_turn tune it.
local Settings = require("viduty/settings")

local Handcuffs = {}

local MODEL_NAME = "prop_am_ped_handcuffs_01a"
local WRIST = "SKEL_R_Hand"
local ATTACH_SIG = "h,h,i32,v3,v3,b,b,b,b,i32->"
local ORDER = 2 -- the rotation order the other pins use
local FIND_M = 3.0 -- a cuff asked for is looked for this far from the wrist
local ASK_MOST = 4 -- asks per person before giving up on them
local LOOK_POLLS = 4 -- polls a cuff asked for is looked for before asking again
local WRIST_NEAR_M = 2.3

local function vec(v: any, d: { number }): { number }
	if type(v) == "table" and type(v[1]) == "number" and type(v[2]) == "number" and type(v[3]) == "number" then
		return { v[1], v[2], v[3] }
	end
	return d
end
local OFFSET = vec((Settings :: any).cuffs_offset, { 0, 0, 0.064 })
local TURN = vec((Settings :: any).cuffs_turn, { 0, math.pi / 2, 0 })

type Worn = {
	obj: string?, -- the cuff object, once pinned
	bone: number?, -- the wrist bone index
	asks: number, -- asks made
	look: number, -- polls left to look for the one asked for
	gave_up: boolean?,
}

export type Cuffs = {
	poll: (people: { [string]: any }) -> (),
	count: () -> number,
	clear: () -> (),
}

local function i32(h: number): number
	if h >= 2 ^ 31 then
		return h - 2 ^ 32
	end
	return h
end

-- v: VISE (a stand-in in the fake-game check; the global vise otherwise).
function Handcuffs.new(call: (string, string, ...any) -> (boolean, any, any, any), log: (string) -> (), v: any?): Cuffs
	local V: any = v or vise
	local on = (Settings :: any).visible_cuffs ~= false
	local model: string? = nil
	local model_ok: boolean? = nil
	local worn: { [string]: Worn } = {}
	local mine: { [string]: string } = {} -- object -> the person it's on

	local function pick_model(): boolean
		if model_ok ~= nil then
			return model_ok
		end
		local m = V.mm3_64(MODEL_NAME)
		local ok, known = call("STREAMING::IS_MODEL_VALID", "u64->b", m)
		model_ok = ok and known == true
		model = m
		log("handcuffs: the model " .. MODEL_NAME .. " (" .. tostring(m) .. ")" .. (if model_ok then " is known" else " is not known: no cuffs shown"))
		return model_ok :: boolean
	end

	local function exists(h: string?): boolean
		return h ~= nil and V.native.handle_valid(h)
	end

	local function remove(obj: string?, person: string?)
		if obj == nil then
			return
		end
		mine[obj] = nil
		if exists(obj) then
			if person ~= nil and exists(person) then
				call("ENTITY::DETACH_ENTITY", "h,b,b->", obj, false, false)
			end
			call("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(obj))
		end
	end

	local function wrist_of(person: string): (number?, number, number, number)
		local ok, b = call("ENTITY::GET_ENTITY_BONE_INDEX_BY_NAME", "h,i32->i32", person, i32(V.joaat(WRIST)))
		if not ok or type(b) ~= "number" or b <= 0 or b >= 1024 then
			log("handcuffs: no wrist bone (" .. tostring(b) .. ")")
			return nil, 0, 0, 0
		end
		local okb, x, y, z = call("ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE", "h,i32->v3", person, b)
		local okp, px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", person, false)
		if not okb or not okp or type(x) ~= "number" or type(px) ~= "number" then
			return nil, 0, 0, 0
		end
		local d = math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2)
		if d > WRIST_NEAR_M then
			log(string.format("handcuffs: wrist bone %d is %.1f m from them: not used", b, d))
			return nil, 0, 0, 0
		end
		return b, x, y, z
	end

	local function pin(person: string, w: Worn, obj: string)
		call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", obj, false, false, false)
		local ok = call("ENTITY::ATTACH_ENTITY_TO_ENTITY", ATTACH_SIG, obj, person, w.bone or -1,
			OFFSET[1], OFFSET[2], OFFSET[3], TURN[1], TURN[2], TURN[3], false, false, false, false, ORDER)
		if ok then
			w.obj = obj
			w.look = 0
			mine[obj] = person
			log(string.format("handcuffs: on their wrist (bone %d)", w.bone or -1))
		else
			remove(obj, nil)
		end
	end

	-- A cuff object near the wrist that isn't on anyone else (one from an earlier load still
	-- pinned to them comes back the same way).
	local function find(person: string, x: number, y: number, z: number): string?
		for _, mission in { true, false } do
			local ok, h = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", x, y, z, FIND_M, model, 0, mission)
			if ok and type(h) == "string" and exists(h) and mine[h] == nil then
				local got, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", h)
				if got and type(m) == "string" and string.upper(m) == string.upper(model :: string) then
					return h
				end
			end
		end
		return nil
	end

	local function wear(person: string)
		local w = worn[person]
		if w == nil then
			w = { asks = 0, look = 0 }
			worn[person] = w
		end
		if w.gave_up or (w.obj ~= nil and exists(w.obj)) then
			return
		end
		if w.obj ~= nil then
			-- the object went (the game cleared it): a new one
			mine[w.obj] = nil
			w.obj = nil
			log("handcuffs: their cuffs went; asking again")
		end
		local b, x, y, z = wrist_of(person)
		if b == nil then
			w.gave_up = true
			return
		end
		w.bone = b
		local found = find(person, x, y, z)
		if found ~= nil then
			pin(person, w, found)
			return
		end
		if w.look > 0 then
			w.look -= 1
			return
		end
		if w.asks >= ASK_MOST then
			w.gave_up = true
			log("handcuffs: the game didn't make the cuffs after " .. ASK_MOST .. " asks")
			return
		end
		w.asks += 1
		local ok, q = call("VISE::_CREATE_OBJECT", "u64,v3,b->i32", model, x, y, z, false)
		w.look = LOOK_POLLS
		log(string.format("handcuffs: asked for (%d of %d)%s", w.asks, ASK_MOST, if ok and q == 1 then "" else ", not taken"))
	end

	local function take_off(person: string, why: string)
		local w = worn[person]
		worn[person] = nil
		if w ~= nil and w.obj ~= nil then
			remove(w.obj, person)
			log("handcuffs: off (" .. why .. ")")
		end
	end

	local c = {}

	-- people: arrest.luau's arrested table (person -> state). Everyone in it the game has
	-- cuffed wears the model; anyone else wearing it has it taken off.
	function c.poll(people: { [string]: any })
		if not on then
			return
		end
		for person in worn do
			if people[person] == nil then
				take_off(person, "no longer arrested")
			end
		end
		for person in people do
			if not exists(person) then
				take_off(person, "they're gone")
			else
				local ok, cuffed = call("TASK::IS_PED_CUFFED", "h->b", person)
				if ok and cuffed == true then
					if pick_model() then
						wear(person)
					end
				elseif worn[person] ~= nil then
					take_off(person, "uncuffed")
				end
			end
		end
	end

	function c.count(): number
		local n = 0
		for _ in mine do
			n += 1
		end
		return n
	end

	function c.clear()
		for person in table.clone(worn) do
			take_off(person, "cleared")
		end
	end

	return c :: Cuffs
end

return Handcuffs
