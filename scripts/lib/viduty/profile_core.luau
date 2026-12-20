--!strict
-- viDuty: the Police Profile (user 2026-12-15: "a criminal profile system for police ... it
-- should basically determine how corrupt you are, civilians will react differently to how
-- corrupt u are"; "if you shoot somebody it should account for if they had a weapon, what
-- type of weapon"). require("viduty/profile_core"); Profile.new(ctx). The part that runs it
-- is profile.luau; talk (convo.luau) and resist.luau read the tier through Hub.profile.
--
-- The score: -100 (Rotten) to +100 (Exemplary), 0 at the start, kept for Jason and Lucia
-- apart, in nine tiers, each with its own face (lib/viduty/icons/profile_<face>.png, the
-- user's art). On duty the game's score (-100 to +10, its bands: VISE's plugins/vise-menu
-- criminal_profile.hpp, Professional above -11, then -41, -71) is set to ours, held between
-- -70 (see GAME_FLOOR) and +10, so the pause menu's Jason & Lucia row shows our tier, with
-- our face where the part could make it a map sprite (see Profile.SPRITE_TOKENS), else the
-- game's own face for the band; every word the game has for its
-- profile and tiers reads ours (VISE::_SET_TEXT_LABEL on the game's labels, as the Dispatch
-- phone texts do). Each change pops up in the game's tip box with the game's own change
-- icons (~BLIP_EMOJI_TEMPERAMENT_...~ drawn in its text); a tier change as the game words it. The game's own score is put aside when you go on duty and
-- put back when you go off: nothing you do on duty changes it (the game moving it while on
-- duty is undone at the next poll). A score put aside survives a crash or quit in storage and
-- is put back at the next load off duty.
--
-- Natives: PLAYER::_GET_PLAYER_CHARACTER_HASH (live, kit.luau);
-- PLAYER::_GET_STORY_CHARACTER_TEMPERAMENT_VALUE "i32->f32" and _SET_..._VALUE "u32,f32->"
-- (VISE's profile; VISE's menu calls them live), keyed by joaat("jason") / joaat("lucia");
-- VISE::_SET_TEXT_LABEL / _CLEAR_TEXT_LABEL (live). The Irredeemable condition is never set
-- (VISE marks its setter unconfirmed): its labels get the tier's words instead.
--
-- What moves it: Profile.ACTS (bribes, pocketing finds, letting wanted people go; turning a
-- bribe down, bookings, tickets, reading rights) and force, judged by Profile.judge from what
-- the person had (a gun, a melee weapon, nothing) and was doing (shooting or attacking you,
-- running, cuffed), what you used (gun, taser, fists, your car) and whether they died. Only
-- good police work raises it: time on duty alone doesn't (the user's call, 2026-12-15).
local Settings = require("viduty/settings")

local Profile = {}

local MIN, MAX = -100, 100
Profile.MIN, Profile.MAX = MIN, MAX
local GAME_MAX = 10 -- the game's own score tops out here

-- `face`: the picture (icons/profile_<face>.png); `game`: the game's face for it when ours
-- can't be drawn (~BLIP_EMOJI_TEMPERAMENT_04~ Professional .. 01 Psychopath).
export type Tier = { name: string, above: number, face: string, game: string }
Profile.TIERS = {
	{ name = "Exemplary", above = 74, face = "exemplary", game = "04" },
	{ name = "Commended", above = 49, face = "commended", game = "04" },
	{ name = "Trusted", above = 19, face = "trusted", game = "04" },
	{ name = "By the Book", above = -11, face = "by_the_book", game = "04" },
	{ name = "Cutting Corners", above = -31, face = "cutting_corners", game = "03" },
	{ name = "On the Take", above = -51, face = "on_the_take", game = "03" },
	{ name = "Bent", above = -71, face = "bent", game = "02" },
	{ name = "Dirty", above = -91, face = "dirty", game = "01" },
	{ name = "Rotten", above = -math.huge, face = "rotten", game = "01" },
} :: { Tier }

function Profile.face_path(t: number): string
	return "lib/viduty/icons/profile_" .. Profile.TIERS[t].face .. ".png"
end

-- How people meet you, by tier (convo.luau: a talk's starting trust and stress; resist.luau:
-- the odds of running or fighting; convo.luau: the odds of a bribe being offered).
-- Cutting Corners is neutral: what everyone gets with the profile off.
Profile.TRUST = { 3, 2, 2, 1, 0, -1, -1, -2, -3 }
Profile.STRESS = { -2, -2, -1, -1, 0, 1, 1, 2, 3 }
Profile.RESIST = { 0.6, 0.7, 0.8, 0.85, 1.0, 1.15, 1.3, 1.6, 1.9 }
Profile.BRIBE = { 0.2, 0.35, 0.5, 0.6, 1.0, 1.25, 1.5, 2.0, 2.4 }
local NEUTRAL = 5

-- The tier each of the game's bands reads when your score is in another band.
local BAND_TIER = { 4, 5, 7, 8 }

-- The game's band of its own score: Professional, Hostile, Brutal, Psychopath.
local function band_of(v: number): number
	return if v > -11 then 1 elseif v > -41 then 2 elseif v > -71 then 3 else 4
end

-- Our faces in the game's text: VISE makes a picture a map sprite with the key 0x4D535052 +
-- slot (vise.gameui.map.sprite_add), and the game's text draws ~BLIP_<name>~ as the map
-- sprite joaat("BLIP_<name>") (its sprites are keyed so: joaat("BLIP_HOUSE") is the
-- safehouse). Each name here hashes to one slot's key (found offline, meet in the middle).
Profile.SPRITE_FIRST = 0x4D535052
Profile.SPRITE_TOKENS = {
	"BLIP_VD_0VJ076X", "BLIP_VD_168Y6ZL", "BLIP_VD_205Z39O", "BLIP_VD_2UUZS4A",
	"BLIP_VD_2VOJBX6", "BLIP_VD_273PGSB", "BLIP_VD_32I2LLB", "BLIP_VD_428G1EW",
	"BLIP_VD_1LNSN4F", "BLIP_VD_0N5M08K", "BLIP_VD_1SKVP6J", "BLIP_VD_00FZQE2",
	"BLIP_VD_0H03ZBY", "BLIP_VD_11HE539", "BLIP_VD_1MN4XRS", "BLIP_VD_0DZONXJ",
	"BLIP_VD_1086HTE", "BLIP_VD_07XC5NO", "BLIP_VD_0664FLT", "BLIP_VD_0UKT5ZE",
	"BLIP_VD_0ANEH3X", "BLIP_VD_0STLI37", "BLIP_VD_0CCQNAL", "BLIP_VD_0J7KJWT",
	"BLIP_VD_26VESLW", "BLIP_VD_0K8MGZ1", "BLIP_VD_0U7LZT7", "BLIP_VD_1F1M4A9",
	"BLIP_VD_22BNRKA", "BLIP_VD_0L605JF", "BLIP_VD_0J6PMUY", "BLIP_VD_1FSE94I",
	"BLIP_VD_2THPGJ2", "BLIP_VD_3LS2ORU", "BLIP_VD_42Y8CN6", "BLIP_VD_30R0U98",
	"BLIP_VD_3EP1DSK", "BLIP_VD_11KFLL0", "BLIP_VD_2LK7NVU", "BLIP_VD_0S9C17I",
	"BLIP_VD_0540XQB", "BLIP_VD_07B2ZYD", "BLIP_VD_32JHJPP", "BLIP_VD_0HU3ZNG",
	"BLIP_VD_0EM503K", "BLIP_VD_0EVUMRW", "BLIP_VD_2AFQLY4", "BLIP_VD_0H75FO7",
	"BLIP_VD_3QFPOT6", "BLIP_VD_1PVVREO", "BLIP_VD_5I3LHKQ", "BLIP_VD_AF43PRI",
	"BLIP_VD_0A0YLRO", "BLIP_VD_4H9OVJ2", "BLIP_VD_1RJFLC9", "BLIP_VD_1BV47K6",
	"BLIP_VD_16M85P0", "BLIP_VD_1EFIBT4", "BLIP_VD_07I0Q4Y", "BLIP_VD_049MJII",
	"BLIP_VD_27IGCYM", "BLIP_VD_1BHME1W", "BLIP_VD_25V5F9Z", "BLIP_VD_2NNPL4Y",
}

-- The text token for a custom map sprite's hash (nil: not one of VISE's slots).
function Profile.sprite_token(hash: number): string?
	local name = Profile.SPRITE_TOKENS[hash - Profile.SPRITE_FIRST + 1]
	return if name ~= nil then "~" .. name .. "~" else nil
end

-- The game's labels for its profile words (the 1.0.2.1 text dump, pt-BR; a label's id is the
-- same in every language: every "Perfil Criminal", Profissional, Hostil, Brutal, Psicopata,
-- Irremediavel). On duty all of them read ours. Index i is the game's tier i (5: Irredeemable,
-- which reads your tier).
Profile.LABELS = {
	name = { 0x80E43468, 0xE4BD127A },
	tiers = {
		{ 0x1A91038B, 0x45E6082B, 0x772E3BDE, 0x8C65664C, 0x9E8F0A19, 0xD1B37DF5, 0xDDAEB7BA, 0xE2CC8D63, 0xE8486950 },
		{ 0x44EE83C8, 0x456B5865, 0x7F237831, 0x8D2F90AE, 0xB1E40E50 },
		{ 0x579CFCC8, 0x6CB8BB1A, 0x7E7AB41A, 0x83263D6D, 0x93ED4909, 0x9DF0847A },
		{ 0x21E7915E, 0x3E6CC7FC, 0x8E8DD15B, 0xE1C78EB3, 0xFD08A2D5 },
		{ 0x3493A44F, 0x3DE37D27, 0x954AC006, 0xC1F20546 },
	},
	-- The tier's face, then its name (the profile row): game tier i.
	faced = { 0x15C91306, 0x5F2AC14F, 0x1AB9D9BF, 0x80DA2EBA, 0xF89186C3 },
	-- The name, then a change icon: { label, game tier, icon }.
	marked = {
		{ 0x034C7489, 1, "POSITIVE" }, { 0xB5C4A9CF, 1, "POSITIVE" }, { 0x1524DB0D, 1, "VERY_POSITIVE" },
		{ 0x59CDFE2B, 1, "VERY_POSITIVE" }, { 0xE592688F, 1, "VERY_POSITIVE" }, { 0x873B1C4C, 2, "SMALL_NEGATIVE" },
		{ 0x4E4770D4, 3, "NEGATIVE" }, { 0x5DBE2526, 3, "NEGATIVE" }, { 0xE727C9F5, 3, "NEGATIVE" },
		{ 0xE4B2450C, 3, "VERY_NEGATIVE" }, { 0x7C889544, 4, "NEGATIVE" }, { 0x7CB6C196, 4, "VERY_NEGATIVE" },
		{ 0x4C548771, 5, "IRREDEEMABLE_TICKER" },
	},
	-- The game's own "<name> now has a Hostile Criminal Profile ..." and "<name> has become a
	-- Psychopath" lines: { label, whose }. They read our sentence for the tier you're in.
	news = { { 0x0AFDC8D6, "Jason" }, { 0x510CD70D, "Jason" }, { 0x83E8A573, "Jason" }, { 0x52B87568, "Lucia" } },
}

local function icon(name: string): string
	return "~BLIP_EMOJI_TEMPERAMENT_" .. name .. "~"
end
Profile.icon = icon

-- The icon for a change of `d` points, as the game marks its own ("No fatalities" POSITIVE).
function Profile.change_icon(d: number): string
	return icon(if d >= 4 then "VERY_POSITIVE" elseif d > 0 then "POSITIVE"
		elseif d <= -15 then "VERY_NEGATIVE" elseif d <= -6 then "NEGATIVE" else "SMALL_NEGATIVE")
end

-- The game's score on duty never goes below this: its Psychopath band (and the floor) feed the
-- game's own Irredeemable, which is permanent in the save. Dirty and Rotten show in the Brutal
-- band, with their own words and face.
local GAME_FLOOR = -70

-- PersChar hash (PLAYER::_GET_PLAYER_CHARACTER_HASH) -> the profile's key and name.
local CHARS: { [number]: { key: number, name: string } } = {
	[0x072B3FF4] = { key = 0x257E5BAC, name = "Jason" }, -- player_jason, joaat("jason")
	[0xD058819F] = { key = 0x2FE5AF54, name = "Lucia" }, -- player_lucia, joaat("lucia")
}

-- Things you do: the score change, the words for a tier change ("as a result of ...") and the
-- pop-up's words.
Profile.ACTS = {
	bribe = { -12, "taking bribes", "Took a bribe" },
	bribe_wanted = { -18, "taking bribes", "Took a bribe from a wanted person" },
	pocket_cash = { -8, "pocketing evidence", "Pocketed seized cash" },
	pocket_find = { -10, "pocketing evidence", "Pocketed evidence" },
	let_wanted_go = { -10, "letting wanted people go", "Let a wanted person go" },
	refused_bribe = { 4, "turning down bribes", "Turned down a bribe" },
	booked = { 3, "clean police work", "Booked a suspect" },
	ticket = { 1, "clean police work", "Wrote a ticket" },
	rights = { 1, "clean police work", "Read them their rights" },
} :: { [string]: { any } }

-- How fast the score moves: every change above is scaled by these as it's made. The ranks
-- are 20-30 points wide, and at full size a few bookings or one bribe moved you a whole rank
-- (user 2026-12-16: "WAYYY too quick"). Good work counts a quarter: about 25 bookings from
-- By the Book to Trusted. Bad acts count 40%: falling stays quicker than climbing, but one
-- bribe no longer drops a rank (about three do).
Profile.GAIN_PACE = 0.25
Profile.LOSS_PACE = 0.4

local HOLD_TOL = 0.5 -- the game's score this far from ours is put back
local CHAR_EVERY_S = 5 -- the character is read again this often
local THREAT_S = 3 -- a weapon seen, a shot, an attack: counts this long
local FLEE_S = 2
local JUDGED_S = 8 -- someone hurt again within this is the same use of force
local KILL_EXTRA = 0.5 -- dying after being judged: half the change again
local FORGET_S = 30
local RADIUS_GUN, RADIUS_CAR, RADIUS_NEAR = 40, 20, 10
local SCAN_MOST = 16
local FIRED_S = 2 -- a shot of yours this recent: the hurt came from your gun
local KNIFE_NEAR_M = 10 -- a melee weapon closer than this, attacking, is a deadly threat
local SHOCKER = 0xF591E1D5 -- the Coil Shocker (units.luau)
local MELEE_FLAG, THROWN_FLAG, GUN_FLAG = 1, 2, 4 -- WEAPON::IS_PED_ARMED flags
local ARMED_KINDS = { { GUN_FLAG, "gun" }, { THROWN_FLAG, "explosive" }, { MELEE_FLAG, "melee" } }
local REACH_M = 3 -- a hit, not a shot: you were this close
local TASER_M = 12 -- the Shocker's reach
local CAR_M = 8 -- your car hit them: they were this close to you

export type Force = {
	used: string, -- "gun" | "taser" | "melee" | "vehicle"
	had: string?, -- "gun" | "explosive" | "melee" | nil (unarmed)
	threat: boolean?, -- shooting, or attacking you with what they had
	fighting: boolean?, -- in a fight with you
	fleeing: boolean?,
	cuffed: boolean?,
	killed: boolean?,
	dist: number?,
}

-- A use of force: the score change (0: justified) and what it was, in words.
function Profile.judge(f: Force): (number, string)
	local d, what = 0, ""
	local verb = if f.used == "gun" then "shooting" elseif f.used == "taser" then "tasing"
		elseif f.used == "vehicle" then "running over" else "beating"
	if f.had == "gun" or f.had == "explosive" then
		if f.fleeing and not f.threat and not f.fighting and f.used == "gun" then
			return -4, verb .. " someone with a " .. f.had .. " who was running away"
		end
		return 0, verb .. " someone with a " .. f.had
	end
	if f.had == "melee" then
		if f.used ~= "gun" and f.used ~= "vehicle" then
			return 0, verb .. " someone with a weapon"
		end
		if (f.threat or f.fighting) and (f.dist or 0) <= KNIFE_NEAR_M then
			return 0, verb .. " someone attacking with a weapon"
		end
		d, what = if f.fleeing then -10 else -6, verb .. " someone with a melee weapon who " .. (if f.fleeing then "was running" else "wasn't attacking")
	elseif f.cuffed then
		d = if f.used == "gun" then -35 elseif f.used == "vehicle" then -20 elseif f.used == "taser" then -12 else -10
		what = verb .. " someone in cuffs"
	elseif f.fighting or f.threat then
		d = if f.used == "gun" then -10 elseif f.used == "vehicle" then -8 else 0
		what = verb .. " an unarmed person in a fight"
	elseif f.fleeing then
		d = if f.used == "gun" then -18 elseif f.used == "vehicle" then -12 else 0
		what = verb .. " an unarmed person who was running"
	else
		d = if f.used == "gun" then -25 elseif f.used == "vehicle" then -10 elseif f.used == "taser" then -6 else -5
		what = verb .. " an unarmed person"
	end
	if f.killed and d < 0 then
		d = math.floor(d * (1 + KILL_EXTRA))
		what ..= " (killed)"
	end
	return d, what
end

function Profile.tier_of(score: number): number
	for i, t in Profile.TIERS do
		if score > t.above then
			return i
		end
	end
	return #Profile.TIERS
end

local function hex(n: number): string
	return string.format("%08X", n)
end

export type Ctx = {
	call: (string, string, ...any) -> (boolean, any, any, any),
	log: (string) -> (),
	storage: any, -- the part's storage: get / set / remove
	now: () -> number, -- seconds
	notify: (string, number?) -> (), -- a pop-up's words; the new tier when it's a tier change
	me: () -> string?, -- your ped
	people_near: (me: string, radius: number) -> { string },
	valid: (string) -> boolean,
	add_cash: ((number) -> boolean)?,
}

type Seen = {
	hp: number?, dead: boolean?, stunned: boolean?, animal: boolean?, armed: string?, armed_at: number, threat_at: number, fight_at: number,
	flee_at: number, cuffed: boolean?, seen_at: number, judged_at: number?, judged_d: number?, killed_done: boolean?,
}

function Profile.new(ctx: Ctx): any
	local call, log, storage, now = ctx.call, ctx.log, ctx.storage, ctx.now
	local on = (Settings :: any).police_profile ~= false
	local c = {}
	local on_duty = false
	local char: { key: number, name: string }? = nil
	local char_at = -math.huge
	local real: { key: number, value: number }? = nil -- the game's own score, put aside
	local labelled: number? = nil -- the tier the labels show (nil: the game's words)
	local held_logged = false
	local moved_logged_at = -math.huge
	local fired_at = -math.huge
	local seen: { [string]: Seen } = {}
	local spared: { [string]: number } = {} -- person -> time: a bribe already covers letting them go
	local faces: { [number]: string } = {} -- tier -> our face's text token (set_faces)

	-- A tier's face in the game's text: ours, else the game's for its band.
	local function face(t: number): string
		return faces[t] or icon(Profile.TIERS[t].game)
	end

	do
		local r = storage.get("real")
		if type(r) == "table" and type(r.key) == "number" and type(r.value) == "number" then
			real = { key = r.key, value = r.value }
		end
	end

	local function who(): { key: number, name: string }?
		local t = now()
		if t - char_at >= CHAR_EVERY_S then
			char_at = t
			local ok, h = call("PLAYER::_GET_PLAYER_CHARACTER_HASH", "i32->u32", 0)
			char = if ok and type(h) == "number" then CHARS[h] else nil
		end
		return char
	end

	local function score_key(): string
		local ch = char
		return "score." .. (if ch ~= nil then hex(ch.key) else "player")
	end

	function c.score(): number
		who()
		local s = storage.get(score_key())
		return if type(s) == "number" then math.clamp(s, MIN, MAX) else 0
	end

	function c.tier(): number
		if not on then
			return NEUTRAL -- as viDuty always played
		end
		return Profile.tier_of(c.score())
	end

	function c.tier_name(): string
		return Profile.TIERS[Profile.tier_of(c.score())].name
	end

	-- What people do differently because of your profile (neutral when it's off).
	function c.factor(what: string): number
		local t = (Profile :: any)[string.upper(what)]
		return if type(t) == "table" then t[c.tier()] else 0
	end

	local function set_label(h: number, words: string)
		call("VISE::_SET_TEXT_LABEL", "u32,str->b", h, words)
	end

	-- "Jason now has a Bent (face) Police Profile", bold as the game writes its own.
	local function sentence(name: string?, t: number, why: string?): string
		local tname = Profile.TIERS[t].name
		local article = if string.find("AEIOU", string.sub(tname, 1, 1), 1, true) then "an" else "a"
		local s = string.format("%s now %s %s ~b~%s %s~b~ Police Profile", name or "You", if name then "has" else "have",
			article, tname, face(t))
		return if why then s .. " as a result of " .. why .. "." else s .. "."
	end

	-- Every label the game shows its profile with, read as ours: the band the game's score is
	-- in (and Irredeemable) reads your tier, the other bands their own tier's words.
	local function each_label(fn: (number, string) -> ())
		local t = Profile.tier_of(c.score())
		local g = band_of(math.clamp(c.score(), GAME_FLOOR, GAME_MAX)) -- the band the game shows
		local function ours(i: number): number
			return if i == g or i == 5 then t else BAND_TIER[i]
		end
		for _, h in Profile.LABELS.name do
			fn(h, "Police Profile")
		end
		for i, list in Profile.LABELS.tiers do
			for _, h in list do
				fn(h, Profile.TIERS[ours(i)].name)
			end
		end
		for i, h in Profile.LABELS.faced do
			fn(h, face(ours(i)) .. " " .. Profile.TIERS[ours(i)].name)
		end
		-- (the pause menu's row reads "BENT" then a face: likely one of these, so ours goes
		-- where the game's change icon was)
		for _, m in Profile.LABELS.marked do
			local mt = ours(m[2])
			fn(m[1], Profile.TIERS[mt].name .. " " .. (faces[mt] or icon(m[3])))
		end
		for _, n in Profile.LABELS.news do
			fn(n[1], sentence(n[2], t))
		end
	end

	local function show_labels()
		local t = Profile.tier_of(c.score())
		if labelled == t then
			return
		end
		each_label(set_label)
		labelled = t
		log("profile: the game's profile words read Police Profile, " .. Profile.TIERS[t].name)
	end

	local function clear_labels()
		if labelled == nil then
			return
		end
		each_label(function(h: number, _w: string)
			call("VISE::_CLEAR_TEXT_LABEL", "u32->b", h)
		end)
		labelled = nil
		log("profile: the game's profile words are the game's again")
	end

	local function game_value(key: number): number?
		local ok, v = call("PLAYER::_GET_STORY_CHARACTER_TEMPERAMENT_VALUE", "i32->f32", key)
		if ok and type(v) == "number" and v == v and v >= MIN - 1 and v <= MAX + 1 then
			return v
		end
		return nil
	end

	local function set_game(key: number, v: number)
		call("PLAYER::_SET_STORY_CHARACTER_TEMPERAMENT_VALUE", "u32,f32->", key, v)
	end

	-- What the game's score shows for ours on duty.
	local function game_shows(s: number): number
		return math.clamp(s, GAME_FLOOR, GAME_MAX)
	end

	-- The game's own score back, as it was before duty.
	local function put_back()
		local r = real
		if r == nil then
			return
		end
		set_game(r.key, r.value)
		local v = game_value(r.key)
		log(string.format("profile: the game's Criminal Profile is back at %.1f (read %s)", r.value, tostring(v)))
		real = nil
		storage.remove("real")
	end

	-- On duty: the game's score is ours while you work.
	local function hold()
		local ch = who()
		if ch == nil then
			return
		end
		if real ~= nil and (real :: any).key ~= ch.key then
			put_back() -- the other character's
		end
		if real == nil then
			local v = game_value(ch.key)
			if v == nil then
				return -- not ready yet: next poll
			end
			real = { key = ch.key, value = v }
			storage.set("real", { key = ch.key, value = v })
			held_logged = false
			log(string.format("profile: %s's Criminal Profile (%.1f) is put aside while on duty", ch.name, v))
		end
		show_labels() -- the words first: a game line the change sets off reads ours
		local want = game_shows(c.score())
		local v = game_value(ch.key)
		if v ~= nil and math.abs(v - want) > HOLD_TOL then
			set_game(ch.key, want)
			if not held_logged then
				held_logged = true
				log(string.format("profile: the game's profile shows your Police Profile (%.1f, %s)", want, c.tier_name()))
			elseif now() - moved_logged_at >= 60 then
				-- (the game nudges it back every poll on its own: once a minute is plenty)
				moved_logged_at = now()
				log(string.format("profile: the game moved it to %.1f on duty; put back to %.1f", v, want))
			end
		end
	end

	-- `line`: the pop-up's words (nil: no pop-up unless the tier changes).
	function c.change(delta: number, why: string, detail: string?, line: string?)
		if not on or delta == 0 then
			return
		end
		who()
		local before = c.score()
		local scaled = delta * (if delta > 0 then Profile.GAIN_PACE else Profile.LOSS_PACE)
		local after = math.clamp(before + scaled, MIN, MAX)
		storage.set(score_key(), after)
		local t0, t1 = Profile.tier_of(before), Profile.tier_of(after)
		log(string.format("profile: %+.2f (%s, %+d at full pace): %.1f -> %.1f, %s", scaled, detail or why, delta,
			before, after, Profile.TIERS[t1].name))
		if t0 ~= t1 then
			ctx.notify(sentence(if char ~= nil then (char :: any).name else nil, t1, why), t1)
		elseif line ~= nil then
			ctx.notify(string.format("~b~Police Profile:~b~ %s %s", line, Profile.change_icon(delta)))
		end
		if on_duty and char ~= nil and real ~= nil then
			show_labels()
			set_game((char :: any).key, game_shows(after))
		end
	end

	function c.act(what: string, p: any?)
		local a = Profile.ACTS[what]
		if a == nil then
			return
		end
		local person = if type(p) == "table" and type(p.person) == "string" then p.person else nil
		if what == "let_wanted_go" and person ~= nil and spared[person] ~= nil and now() - spared[person] < 10 then
			return -- the bribe that let them go counted already
		end
		if (what == "bribe" or what == "bribe_wanted") and person ~= nil then
			spared[person] = now()
		end
		c.change(a[1], a[2], nil, a[3])
		local cash = if type(p) == "table" and type(p.amount) == "number" then math.floor(p.amount) else 0
		if cash > 0 and ctx.add_cash ~= nil and (a[1] :: number) < 0 then
			local ok = (ctx.add_cash :: any)(cash)
			log(string.format("profile: $%d into your wallet%s", cash, if ok then "" else " (the game didn't take it)"))
		end
	end

	function c.duty(now_on: boolean)
		if now_on == on_duty then
			return
		end
		on_duty = now_on
		if on_duty then
			char_at = -math.huge
		else
			put_back()
			clear_labels()
			seen = {}
		end
	end

	function c.fired()
		fired_at = now()
	end

	-- People near you: what they hold and do, and whether you just hurt them.
	local function watch(me: string)
		local t = now()
		local _, shooting_now = call("PED::IS_PED_SHOOTING", "h->b", me)
		if shooting_now == true then
			fired_at = t
		end
		local _, gun = call("WEAPON::IS_PED_ARMED", "h,i32->b", me, GUN_FLAG)
		local _, in_car = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", me, false, false, false)
		local radius = if gun == true then RADIUS_GUN elseif in_car == true then RADIUS_CAR else RADIUS_NEAR
		local list = ctx.people_near(me, radius)
		local _, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", me, false)
		local my_car = if in_car == true and type(car) == "string" and ctx.valid(car) then car else nil
		for i, p in list do
			if i > SCAN_MOST then
				break
			end
			local s = seen[p]
			if s == nil then
				-- People only: the dog, a deer on the road aren't judged (asked once each).
				local _, human = call("PED::IS_PED_HUMAN", "h->b", p)
				s = { armed_at = -math.huge, threat_at = -math.huge, fight_at = -math.huge, flee_at = -math.huge, seen_at = t,
					animal = human == false }
				seen[p] = s
			end
			if s.animal then
				s.seen_at = t
				continue
			end
			s.seen_at = t
			local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", p)
			local _, hp = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", p)
			dead = dead == true
			if not dead then
				local armed: string? = nil
				for _, kind in ARMED_KINDS do
					local _, yes = call("WEAPON::IS_PED_ARMED", "h,i32->b", p, kind[1])
					if yes == true then
						armed = kind[2]
						break
					end
				end
				if armed ~= nil then
					s.armed, s.armed_at = armed, t
				end
				local _, shooting = call("PED::IS_PED_SHOOTING", "h->b", p)
				if shooting == true then
					s.threat_at = t
				end
				local _, fight = call("PED::IS_PED_IN_COMBAT", "h,h->b", p, me)
				if fight == true then
					s.fight_at = t
				end
				local _, flee = call("PED::IS_PED_FLEEING", "h->b", p)
				if flee == true then
					s.flee_at = t
				end
				local _, cuffed = call("TASK::IS_PED_CUFFED", "h->b", p)
				s.cuffed = cuffed == true
			end
			local stun = false
			if not dead then
				local _, st = call("PED::IS_PED_BEING_STUNNED", "h,i32->b", p, 0)
				stun = st == true
			end
			local stunned = stun and not s.stunned
			s.stunned = stun
			local hurt = (type(hp) == "number" and s.hp ~= nil and hp < (s.hp :: number) - 2) or stunned
			local died = dead and s.dead == false
			if (hurt or died) and (s.judged_at == nil or t - (s.judged_at :: number) > JUDGED_S) then
				local _, by_me = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", "h,h,b,b->b", p, me, false, false)
				local by_car = false
				if by_me ~= true and my_car ~= nil then
					local _, hit = call("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", "h,h,b,b->b", p, my_car, false, false)
					by_car = hit == true
				end
				if by_me == true or by_car then
					local _, held = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", me)
					local _, px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", p, false)
					local _, mx, my, mz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, false)
					local dist = if type(px) == "number" and type(mx) == "number"
						then math.sqrt((px - mx) ^ 2 + (py - my) ^ 2 + (pz - mz) ^ 2) else math.huge
					local fired = t - fired_at <= FIRED_S
					-- What you did it with, and only if it was you just now: the game's "damaged
					-- by" stays true after the first hit, so a later hurt by someone else would
					-- count too without fresh signs (a shot of yours, you in reach, your car close).
					local used: string? = nil
					if held == SHOCKER and (fired or stunned) and dist <= TASER_M then
						used = "taser"
					elseif fired and gun == true then
						used = "gun"
					elseif by_car and in_car == true and dist <= CAR_M then
						used = "vehicle"
					elseif in_car ~= true and dist <= REACH_M then
						used = "melee"
					end
					if used == nil then
						s.hp = if type(hp) == "number" then hp else s.hp
						s.dead = dead
						continue
					end
					local f: Force = {
						used = used :: string,
						had = if t - s.armed_at <= THREAT_S then s.armed else nil,
						threat = t - s.threat_at <= THREAT_S,
						fighting = t - s.fight_at <= THREAT_S,
						fleeing = t - s.flee_at <= FLEE_S,
						cuffed = s.cuffed,
						killed = dead,
						dist = dist,
					}
					local d, what = Profile.judge(f)
					s.judged_at, s.judged_d, s.killed_done = t, d, dead
					log(string.format("profile: force: %s%s: %s", what, if dist < math.huge then string.format(" at %.0f m", dist) else "",
						if d == 0 then "justified" else string.format("%+d", d)))
					if d < 0 then
						c.change(d, "excessive force", what, "Excessive force: " .. what)
					end
				end
			elseif died and s.judged_at ~= nil and t - (s.judged_at :: number) <= JUDGED_S and not s.killed_done then
				s.killed_done = true
				local extra = math.floor((s.judged_d or 0) * KILL_EXTRA)
				if extra < 0 then
					c.change(extra, "excessive force", "they died of it", "Excessive force: they died of it")
				end
			end
			if type(hp) == "number" then
				s.hp = hp
			end
			s.dead = dead
		end
		for p, s in seen do
			if t - s.seen_at > FORGET_S or not ctx.valid(p) then
				seen[p] = nil
			end
		end
	end

	-- Every half second or so from the part.
	function c.poll()
		if not on then
			return
		end
		if not on_duty then
			if real ~= nil then
				put_back() -- left over from a game that ended on duty
				clear_labels()
			end
			return
		end
		hold()
		local me = ctx.me()
		if me ~= nil then
			watch(me)
		end
	end

	function c.enabled(): boolean
		return on
	end

	-- Our faces as text tokens (tier -> token; Profile.sprite_token): the labels are written
	-- again at the next poll on duty.
	function c.set_faces(tokens: { [number]: string })
		faces = tokens
		labelled = nil
	end

	return c
end

return Profile
