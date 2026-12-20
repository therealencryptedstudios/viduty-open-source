--!strict
-- viDuty: the Police Profile part (profile_core.luau has the rules). It holds the profile on
-- the hub (Hub.police_profile: talk and resist read your tier from it, talk reports bribes and
-- pocketed finds to it), swaps the game's Criminal Profile for it on duty, and judges the
-- force you use on the people around you.
--   in:  police.duty {on, ped_type}  police.you_fired  police.ticket  police.booked
--   out: police.notify {kind = "profile"} (a tier change)
return function(vise: any)
local Core = require("viduty/profile_core")
local Hub = require("viduty/hub")
local Util = require("viduty/util")
local Pace = require("viduty/pace")
local Prof = require("viduty/prof")

local POLL_MS = 500
local WALLET = 0x96F2DE61 -- PATHSET_PLAYER_CURRENCY (VISE's cookbook)

local function log(m: string)
	vise.log("police_profile: " .. m)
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

local function valid(h: string?): boolean
	if h == nil then
		return false
	end
	local ok, yes = pcall(vise.native.handle_valid, h)
	return ok and yes == true
end

local clock_s = 0.0
local function now(): number
	local ok, st = pcall(vise.stats)
	if ok and type(st) == "table" and type(st.uptime_ms) == "number" then
		clock_s = st.uptime_ms / 1000
	else
		clock_s += POLL_MS / 1000
	end
	return clock_s
end

local ped_type: number? = nil

-- The people among the entities near you (as backup.luau's people_near).
local function people_near(me: string, radius: number): { string }
	local out: { string } = {}
	local kind = ped_type
	local ok_c, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, false)
	if kind == nil or not ok_c or type(x) ~= "number" then
		return out
	end
	local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if not ok_set then
		return out
	end
	if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, radius, set, kind) then
		local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
		for i = 0, (if ok_n then n else 0) - 1 do
			local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
			if ok_item then
				local ok_ped, p = call("MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
				if ok_ped and valid(p) and p ~= me then
					table.insert(out, p)
				end
			end
		end
	end
	call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return out
end

-- Our faces in the game's text: each tier's picture as a map sprite (bare, no plate), its
-- token handed to the rules (Core.sprite_token). Made at the first polls (map calls run on
-- the script thread, not at load); the game's own faces stay if VISE can't. One face a
-- poll (2026-12-19: all 9 in one go was a 61 ms frame live; each loads a picture).
local FACES_PER_POLL = 1
local faces_tries = 0
local faces_unavailable = 0
local face_hashes: { [number]: number } = {} -- tier -> our face's map sprite
local faces_made = { next = 1, tokens = {} :: { [number]: string }, hashes = {} :: { [number]: number }, slots = {} :: { string } }
local function make_faces(): { [number]: string }?
	local map = if type(vise.gameui) == "table" then vise.gameui.map else nil
	if type(map) ~= "table" or type(map.sprite_add) ~= "function" then
		return {} -- this VISE has no map sprites: the game's faces
	end
	local made = faces_made
	local added = 0
	while made.next <= #Core.TIERS and added < FACES_PER_POLL do
		local t = made.next
		local tier = Core.TIERS[t]
		local ok, h, why = pcall(map.sprite_add, "profile_" .. tier.face, { image = Core.face_path(t), frame = "none" })
		local token = if ok and type(h) == "number" then Core.sprite_token(h) else nil
		if token == nil then
			local reason = tostring(if ok then why else h)
			if reason == "unavailable" then
				faces_unavailable += 1
				if faces_unavailable < 10 then
					return nil -- not on the script thread yet: next poll
				end
			end
			log(string.format("our face for %s is not a map sprite (%s, %s): the game's faces", tier.name, tostring(h), reason))
			return {}
		end
		made.tokens[t] = token
		made.hashes[t] = h
		table.insert(made.slots, tostring(h - Core.SPRITE_FIRST))
		made.next = t + 1
		added += 1
	end
	if made.next <= #Core.TIERS then
		return nil -- the rest at the next polls
	end
	log("our 9 faces are map sprites (slots " .. table.concat(made.slots, ",") .. "), drawn in the profile words")
	face_hashes = made.hashes
	return made.tokens
end

-- On duty the game's own profile faces (BLIP_EMOJI_TEMPERAMENT_*: the pause menu's profile
-- and wherever else the game draws them) draw your tier's face, through VISE's map sprite
-- swap. Off duty, and when the script stops, they are the game's again.
local GAME_FACES = { "01", "02", "03", "04", "05", "IRREDEEMABLE" }
local swapped: number? = nil -- the sprite the game's faces draw now (nil: the game's own)
local swap_off = false
local function swap_faces(want: number?): string?
	local map = if type(vise.gameui) == "table" then vise.gameui.map else nil
	local swap = if type(map) == "table" then map.sprite_swap else nil
	if type(swap) ~= "function" then
		return "no swap in this VISE"
	end
	local failed: string? = nil
	for _, name in GAME_FACES do
		for _, suffix in { "", "_ANIMATED" } do
			local ok, done, why = pcall(swap, "BLIP_EMOJI_TEMPERAMENT_" .. name .. suffix, want)
			local reason = if not ok then tostring(done) elseif done == true then nil else tostring(why)
			if reason ~= nil and not (want == nil and reason == "not_found") then
				failed = failed or reason
			end
		end
	end
	return failed
end

local function show_faces(want: number?)
	if want == swapped or swap_off then
		return
	end
	local failed = swap_faces(want)
	if failed == "unavailable" then
		return -- not on the script thread yet: next poll
	end
	if failed ~= nil then
		swap_off = true
		log("the game's profile faces stay the game's (" .. failed .. ")")
		if want ~= nil then
			swap_faces(nil)
		end
		swapped = nil
		return
	end
	if (want == nil) ~= (swapped == nil) then
		log(if want ~= nil then "on duty the game's profile faces are yours" else "the game's profile faces are the game's again")
	end
	swapped = want
end

-- A tier change: a game card with the tier's face. The picture is let go a while after
-- (VISE holds 16 pictures for every script together).
local CARD_S, LET_GO_S = 8, 20
local pictures: { [string]: number } = {} -- key -> when last shown
local function face_card(t: number)
	local gameui = vise.gameui
	if type(gameui) ~= "table" or type(gameui.notice) ~= "function" then
		return
	end
	local picture: any = Core.face_path(t)
	if type(gameui.picture_load) == "function" then
		local ok, key, why = pcall(gameui.picture_load, picture)
		if ok and type(key) == "string" then
			picture = key
			pictures[key] = now()
		else
			log("the face picture didn't load (" .. tostring(if ok then why else key) .. ")")
			return
		end
	end
	local ok, id, why = pcall(gameui.notice, "card", "Police Profile", Core.TIERS[t].name, picture, CARD_S)
	if not ok or type(id) ~= "number" then
		log("the face card didn't show (" .. tostring(if ok then why else id) .. ")")
	end
end

local function let_go_pictures()
	local release = if type(vise.gameui) == "table" then vise.gameui.picture_release else nil
	if type(release) ~= "function" then
		return
	end
	local t = now()
	for key, at in pictures do
		if t - at >= LET_GO_S then
			local ok, done, why = pcall(release, key)
			if (ok and done == true) or (ok and why ~= "unavailable") or not ok then
				pictures[key] = nil -- (a refusal other than "not yet": leave it to VISE)
			end
		end
	end
end

local cash_ok: boolean? = nil
local function add_cash(amount: number): boolean
	if cash_ok == nil then
		local ok, found = pcall(vise.native.resolve, "VISE::_ADD_CASH")
		cash_ok = ok and found ~= nil and found ~= false
		if not cash_ok then
			log("this VISE has no VISE::_ADD_CASH: bribes and pocketed cash don't reach your wallet")
		end
	end
	if not cash_ok then
		return false
	end
	local ok, balance = call("VISE::_ADD_CASH", "u32,i64->i64", WALLET, amount)
	return ok and type(balance) == "number" and balance >= 0
end

local profile = Core.new({
	call = call,
	log = log,
	storage = vise.storage,
	now = now,
	notify = function(text: string, tier: number?)
		-- no title: the text is whole ("Police Profile:" in bold, or the tier sentence)
		vise.events.emit("police.notify", { title = "", body = text, kind = "profile" })
		if tier ~= nil then
			face_card(tier)
		end
	end,
	me = function(): string?
		local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
		return if ok and valid(ped) then ped else nil
	end,
	people_near = people_near,
	valid = valid,
	add_cash = add_cash,
})
;(Hub :: any).police_profile = profile

if not profile.enabled() then
	log("the Police Profile is off (settings.luau police_profile)")
	return
end

local on_local = vise.events.on_local or vise.events.on
local duty_on = false
vise.events.on("police.duty", function(p: any)
	if type(p) ~= "table" then
		return
	end
	if type(p.ped_type) == "number" then
		ped_type = p.ped_type
	end
	duty_on = p.on == true
	profile.duty(duty_on)
end)
on_local("police.you_fired", function(_p: any)
	profile.fired()
end)
vise.events.on("police.ticket", function(_p: any)
	profile.act("ticket")
end)
vise.events.on("police.booked", function(_p: any)
	profile.act("booked")
end)

local faces_done = false
-- One heavier step a poll (2026-12-19 live: the poll that made the last face also read
-- the profile and swapped the game's 12 faces: 17-36 ms in one frame). Timed in pieces.
local function poll()
	if not faces_done then
		faces_tries += 1
		local t0 = Prof.now()
		local tokens = make_faces()
		Prof.span("profile faces", t0)
		if tokens ~= nil then
			faces_done = true
			profile.set_faces(tokens)
			return -- the profile and the game's faces at the next poll
		end
	end
	Prof.call("profile read", profile.poll)
	Prof.call("profile game faces", show_faces, if duty_on then face_hashes[profile.tier()] else nil)
	let_go_pictures()
end
-- At its turn: the heavier jobs take a frame each (pace.luau).
if not Util.every(vise.timer, POLL_MS, function()
	Pace.run(vise.timer, "profile", poll)
end, function(n: number, err: string)
	if n <= 3 then
		log("poll failed: " .. err)
	end
end) then
	log("no timer: the Police Profile isn't kept")
end

log("loaded") -- (no natives at load: the character is read at the first poll)
end
