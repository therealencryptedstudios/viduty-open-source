-- viDuty: conversations (require("viduty/convo")). Everyone you deal with on
-- duty (someone you stopped on foot, a driver at their window or out of the
-- car, someone in cuffs, a witness, victim or suspect at a call) is talked to:
-- you pick what your character says from a short list, they answer in
-- character, and what they said decides what you can say next. talk.luau
-- shows the list and plays each exchange as subtitles (subtitles.luau); this
-- file decides the lines and what they change.
--
-- Each person has, rolled once: a mood (calm, annoyed, nervous, hostile,
-- drink, drunk, scared), a temper (straight, slick, hothead, quiet, talker),
-- stress and trust (0-10, moved by what you say), and what they know or hide:
-- a warrant and what's in their pockets (people.peek, the same rolls the ID
-- and the frisk show later), a driver's blood alcohol, the car's contents,
-- their answer to a search and whether the car is stolen (the traffic stop's
-- own rolls, roadside.luau). Someone hiding something lies, by their temper,
-- their stress and how much they trust you, and keeps to the lie until
-- pressed: pressed, they own up, stick to it, or get angry; pushed too far
-- they warn you, then run or fight (police.resist_now). Calming them,
-- asking them to be straight or reading the room changes the odds.
--
-- What comes out of it feeds the rest: a search agreed to or refused and a
-- breath test refused (the stop's record, so roadside.luau's search and test
-- take it from there), drinking owned up to or smelled (cause to search), a
-- car's contents owned up to (cause), a confession, someone calmed. Each is
-- also sent as police.convo_outcome {person, what, topic} on the bus.
--
-- Lines: voice_lines.luau (the sheet "viDuty voice lines"): yours by the
-- character you play (Jason or Lucia), theirs with their voice (m1, f1, ...).
-- Recordings: lib/viduty/voice/jason/, lucia/ and npcs/<voice>/; voice_have.luau
-- says how many voices there are and which wordings are recorded (picked first).
--
-- For callouts (another part can give a witness, victim or suspect their own
-- topics and facts): Convo.profile(person, profile), or the bus event
-- police.convo_profile {person = hex, ...the same fields}. See Convo.profile.
local Lines = require("viduty/voice_lines")
local Have = require("viduty/voice_have")
local VoiceModels = require("viduty/voice_models")
local VoicePrint = require("viduty/voice_print")
local VoiceSound = require("viduty/voice_sound")
local Hub = require("viduty/hub")

local Convo = {}

local KEEP = 32 -- people remembered
local MAX_TALK = 4 -- what you can say on the talk page (follow-ups first)
local SCENE_TALK = 3 -- the usual questions added to a call's own rows (talk.luau has 12 labels, a scene up to 8)
-- The usual questions for someone in a call's scene, by their part in it (follow-ups to what they
-- just said come first): a suspect gets the on-foot questions, the rest what fits a witness.
local SCENE_KEYS: { [string]: { string } } = {
	suspect = { "c_calm", "c_press", "c_nervous", "c_straight", "c_doing", "c_where", "c_carrying", "c_record", "c_anything" },
	witness = { "c_calm", "c_straight", "c_doing", "c_anything" },
}
local TEMPERS = { { "straight", 35 }, { "slick", 25 }, { "hothead", 15 }, { "quiet", 15 }, { "talker", 10 } }
local LIE_BASE = { straight = 0.2, slick = 0.85, hothead = 0.55, quiet = 0.5, talker = 0.35 }
local STRESS0 = { calm = 1, annoyed = 3, nervous = 5, hostile = 6, drunk = 3, drink = 2, scared = 6 }
local TRUST0 = { calm = 6, annoyed = 3, nervous = 4, hostile = 1, drunk = 5, drink = 5, scared = 6 }
local FOOT_DRUNK_ONE_IN = 14 -- someone stopped on foot who's had too much
local LIMIT = 0.08

local ctx: any = nil -- {call, log, emit}
-- Make the voice we pick for a person their voice in the game too (AUDIO::SET_AMBIENT_VOICE_NAME).
local SET_GAME_VOICE = true
local persons: { [string]: any } = {}
local made = 0
local profiles: { [string]: any } = {}
local roles: { [string]: string } = {} -- police.call_person: witness, victim, suspect, caller
local me_said: { [string]: number } = {}
local me_set, me_name = "jason", "Jason"

local function log(m: string)
	if ctx ~= nil then
		ctx.log("convo: " .. m)
	end
end

local function to_hex(s: string): string
	return (string.gsub(s, ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

-- Its own random numbers, one stream a person (math.random stays the other
-- parts'): Park-Miller from a hash of the key.
local function stream(key: string): (n: number?) -> number
	local h = 0
	for i = 1, #key do
		h = (h + string.byte(key, i)) % 4294967296
		h = (h + bit32.lshift(h, 10)) % 4294967296
		h = bit32.bxor(h, bit32.rshift(h, 6))
	end
	h = (h + bit32.lshift(h, 3)) % 4294967296
	h = bit32.bxor(h, bit32.rshift(h, 11))
	local state = h % 2147483646 + 1
	return function(n: number?): number
		state = state * 48271 % 2147483647
		local u = (state - 1) / 2147483646
		return if n ~= nil then math.floor(u * n) + 1 else u
	end
end

local function emit(name: string, payload: any)
	if ctx ~= nil then
		pcall(ctx.emit, name, payload)
	end
end

-- ctx: call(name, sig, ...) -> ok, ..., log(line), emit(name, payload).
function Convo.setup(c: any)
	ctx = c
end

-- Who you are: Jason or Lucia (the character's sex: the game's two leads).
function Convo.player()
	if ctx == nil then
		return
	end
	local ok, ped = ctx.call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and ped ~= nil then
		local ok_m, male = ctx.call("PED::IS_PED_MALE", "h->b", ped)
		if ok_m and male == false then
			me_set, me_name = "lucia", "Lucia"
		elseif ok_m and male == true then
			me_set, me_name = "jason", "Jason"
		end
	end
end

-- A wording of one of the lines, and its file; nil when the sheet has no such moment.
local function wording(set: string, moment: string, n: number?): (string?, number)
	local list = (Lines :: any)[set]
	list = if list ~= nil then list[moment] else nil
	if list == nil or #list == 0 then
		return nil, 0
	end
	local k = math.clamp(n or 1, 1, #list)
	return list[k], k
end

local function count_of(set: string, moment: string): number
	local list = (Lines :: any)[set]
	list = if list ~= nil then list[moment] else nil
	return if list ~= nil then #list else 0
end

-- A recorded line that says the same thing, for a line with no recording yet:
-- moment and wording ("me" = yours, as Jason or Lucia; "npc" = theirs). Once a
-- line's own recording lands (voice_have.luau), that one is said again.
local STAND_IN: { [string]: { [string]: { any } } } = {
	npc = {
		hello_calm = { "greeted", 1 }, hello_nervous = { "greeted", 1 }, -- "Uh, hi officer. Is something wrong?"
		hello_annoyed = { "greeted", 2 }, hello_hostile = { "greeted", 2 }, -- "Seriously? What is it now?"
		window_calm = { "driver_greet", 1 }, window_nervous = { "driver_greet", 1 }, -- "Hi officer. Was I doing something?"
		window_annoyed = { "greeted", 2 }, window_hostile = { "greeted", 2 },
		id_give_after = { "id_give", 1 }, licence_give = { "id_give", 1 }, -- "Yeah, yeah, here. It's all there."
		doing_honest = { "where_ordinary", 1 }, from_honest = { "where_ordinary", 1 }, -- "Just heading home from work, officer."
		doing_evasive = { "where_evasive", 1 }, from_evasive = { "where_evasive", 1 }, -- "Oh, you know. Around. Nowhere special."
		thanks_bye = { "let_go", 1 }, -- "Thanks, officer. Have a good one."
		-- Every other answer says what a recorded one says, so no one is left silent. These
		-- work as the recordings land (the second batch on the voice sheet): a line is only
		-- swapped in once the line it stands in for is recorded for every voice.
		window_drunk = { "hello_drunk", 1 }, drunk_ramble = { "hello_drunk", 1 },
		why_stopped_me = { "hello_hostile", 1 }, why_nervous = { "hello_nervous", 1 }, nervous_honest = { "hello_nervous", 1 },
		why_guess = { "window_calm", 1 },
		live_yes = { "doing_honest", 1 },
		items_none = { "carry_none", 1 }, anything_no = { "carry_none", 1 }, drink_none = { "carry_none", 1 }, frisk_clear = { "carry_none", 1 },
		items_lie = { "carry_lie", 1 }, drink_lie = { "carry_lie", 1 }, nervous_lie = { "carry_lie", 1 },
		items_admit = { "carry_admit", 1 },
		found_admit = { "press_confess", 1 }, straight_yes = { "press_confess", 1 }, record_honest = { "press_confess", 1 },
		drink_caught = { "press_confess", 1 }, drink_few = { "press_confess", 1 }, drink_one = { "press_confess", 1 },
		side_confess = { "press_confess", 1 },
		drink_deny_again = { "press_hold", 1 },
		search_yes = { "pockets_yes", 1 }, search_no = { "pockets_no", 1 }, search_no_nervous = { "pockets_no", 1 },
		search_protest = { "frisk_object", 1 }, explained = { "frisk_ok", 1 },
		straight_no = { "id_refuse", 1 }, rights_lawyer = { "id_refuse", 1 },
		press_angry = { "calm_no", 1 }, back_off = { "calm_no", 1 }, moving_on = { "calm_ok", 1 },
		hands_ok = { "out_comply", 1 }, wait_ok = { "out_comply", 1 }, wait_there = { "out_comply", 1 },
		licence_fumble = { "id_give", 1 }, name_give = { "id_give", 1 },
		what_victim = { "what_witness", 1 }, saw_some = { "what_witness", 1 }, saw_scared = { "saw_no", 1 },
		way_vague = { "describe_vague", 1 }, ambulance_thanks = { "reassured", 1 },
	},
	me = {
		move_on = { "let_go", 2 }, -- "Go on, man. Just stay outta trouble."
		detain = { "flee_stop", 2 }, -- "Police! Stop right there!"
	},
}

local function recorded(set: string, moment: string): number
	local have = (Have :: any)[set]
	return if have ~= nil then have[moment] or 0 else 0
end

-- The moment and wording to say: a stand-in when the line has no recording.
local function stand_in(kind: string, set: string, moment: string, n: number?): (string, number?)
	local sub = STAND_IN[kind][moment]
	if sub ~= nil and recorded(set, moment) == 0 and recorded(set, sub[1]) >= sub[2] then
		return sub[1], sub[2]
	end
	return moment, n
end

-- How many wordings to pick from when none is asked for: the recorded ones
-- (the first n) when there are any, else all of them.
local function pick_of(set: string, moment: string, cnt: number): number
	local have = (Have :: any)[set]
	local n = if have ~= nil then have[moment] or 0 else 0
	return if n >= 1 and n <= cnt then n else cnt
end

-- Which recorded set a person says their lines from (voice_have.luau). A full voice has
-- every line. The others have the first batch: a voice whose tag number leaves 1, 2 or 3
-- divided by 4 says the styled version (jumpy, mouthy, easy), the rest the plain lines.
local STYLE_OF: { [number]: string } = { [1] = "jumpy", [2] = "mouthy", [3] = "easy" }
local function voice_set(P: any): string
	if (Have :: any).full ~= nil and (Have :: any).full[P.voice] then
		return "npc_full"
	end
	local num = tonumber(string.match(tostring(P.voice), "%d+") or "0") or 0
	local style: string? = STYLE_OF[num % 4]
	if style ~= nil then
		return "npc_" .. style
	end
	return "npc"
end

-- The name a line is recorded under in a set: the styled name when the set has it (the
-- styled voices' own lines), else the plain one; nil when neither is recorded.
local function recorded_name(set: string, moment: string): string?
	local suffix = if set == "npc_full" then "" else string.sub(set, 4) -- "npc" -> "", "npc_jumpy" -> "_jumpy"
	if recorded(set, moment .. suffix) >= 1 then
		return moment .. suffix
	end
	if recorded(set, moment) >= 1 then
		return moment
	end
	return nil
end

-- The moment to say from a set: the line itself when recorded, else a stand-in that is
-- recorded (STAND_IN), else the line itself (its file is missing, so only the subtitle shows).
local function pick_moment(set: string, asked: string, n0: number?): (string, number?)
	local own = recorded_name(set, asked)
	local sub = STAND_IN.npc[asked]
	if own == nil and sub ~= nil then
		local alt = recorded_name(set, sub[1])
		if alt ~= nil and recorded(set, alt) >= sub[2] then
			return alt, sub[2]
		end
	end
	if own ~= nil then
		return own, n0
	end
	return asked, n0
end

-- The name over their words: their name once their ID was seen, else what they are.
local function label(P: any): string
	local prof = profiles[P.who]
	if prof ~= nil and type(prof.name) == "string" and prof.name ~= "" then
		return prof.name
	end
	local people = Hub.people
	if people ~= nil then
		local ok, name = pcall(people.name, P.who)
		if ok and type(name) == "string" then
			return name
		end
	end
	local role = P.role
	if role == "witness" then
		return "Witness"
	elseif role == "victim" then
		return "Victim"
	elseif role == "caller" then
		return "Caller"
	elseif role == "suspect" then
		return "Suspect"
	elseif P.kind == "driver" or P.motorist then
		return "Driver"
	end
	return if P.male then "Man" else "Woman"
end

-- An exchange: the lines in order, and what it does.
local function exchange(P: any): any
	local X = { lines = {}, act = nil, ends = false, follow = {}, P = P }
	function X.me(asked: string, n0: number?)
		local moment, n = stand_in("me", me_set, asked, n0)
		local cnt = count_of(me_set, moment)
		if cnt == 0 then
			log("no line of yours for " .. moment)
			return
		end
		local k = n
		if k == nil then
			me_said[moment] = (me_said[moment] or 0) + 1
			k = (me_said[moment] - 1) % pick_of(me_set, moment, cnt) + 1
		end
		local text, kk = wording(me_set, moment, k)
		if text ~= nil then
			table.insert(X.lines, {
				who = me_name, text = text, kind = "me", file = string.format("%s/%s_%s_%02d.opus", me_set, me_set, moment, kk),
				id = string.format("%s_%s_%02d", me_set, moment, kk),
			})
		end
	end
	function X.them(asked: string, n0: number?)
		local hset = voice_set(P)
		local moment, n = pick_moment(hset, asked, n0)
		local cnt = count_of("npc", moment)
		if cnt == 0 then
			log("no line of theirs for " .. moment)
			return
		end
		local k = n
		if k == nil then
			P.said[moment] = (P.said[moment] or 0) + 1
			k = (P.vseed + P.said[moment] - 2) % pick_of(hset, moment, cnt) + 1
		end
		local text, kk = wording("npc", moment, k)
		if text ~= nil then
			table.insert(X.lines, {
				who = label(P), text = text, kind = "them", file = string.format("npcs/%s/%s_%s_%02d.opus", P.voice, P.voice, moment, kk),
				id = string.format("npc_%s_%02d (%s)", moment, kk, P.voice), from = P.who,
			})
			P.last = asked
		end
	end
	-- Words of a callout's own (no recording): yours or theirs.
	function X.own(kind: string, text: string)
		table.insert(X.lines, { who = if kind == "me" then me_name else label(P), text = text, kind = kind })
	end
	function X.follow_up(...: string)
		for _, k in { ... } do
			table.insert(X.follow, k)
		end
	end
	return X
end

local function outcome(P: any, what: string, topic: string?)
	log(string.format("%s: outcome %s%s", label(P), what, if topic ~= nil then " (" .. topic .. ")" else ""))
	emit("police.convo_outcome", { person = to_hex(P.who), what = what, topic = topic })
end

local function bump(P: any, stress: number, trust: number)
	P.stress = math.clamp(P.stress + stress, 0, 10)
	P.trust = math.clamp(P.trust + trust, 0, 10)
end

-- The traffic stop's record of a driver (roadside.luau), or nil.
local function rec_of(P: any): any
	local rs = Hub.roadside
	if rs == nil then
		return nil
	end
	local ok, rec = pcall(rs.record, P.who)
	return if ok then rec else nil
end

-- What an ID or a frisk would show (people.peek), without showing it.
local function peek(who: string, what: string): any
	local people = Hub.people
	if people == nil or people.peek == nil then
		return nil
	end
	local ok, r = pcall(people.peek, who, what)
	return if ok then r else nil
end

-- What a frisk found that you could keep for yourself (the Police Profile): their cash, or
-- a find that is a crime (its charge goes with it).
local function pocketable(who: string): { cash: number?, what: string, charge: string? }?
	local r = peek(who, "frisk")
	if type(r) ~= "table" or type(r.text) ~= "string" or string.sub(r.text, 1, 6) ~= "Found " then
		return nil
	end
	local cash = string.match(r.text, "^Found %$(%d+) in cash")
	if cash ~= nil then
		return { cash = tonumber(cash), what = "the cash" }
	end
	if type(r.charge) == "string" and string.find(r.charge, "warrant", 1, true) == nil then
		-- "a pill bottle with someone else's name on it" -> "the pill bottle" (a list row is short)
		local what = string.match(r.text, "^Found (.-)%.") or "find"
		what = (string.gsub(what, "^an? ", ""))
		what = (string.gsub(what, " with .*$", ""))
		return { what = "the " .. what, charge = r.charge }
	end
	return nil
end

-- Whether their ID check turned up a warrant (it is among their charges).
local function warrant_known(who: string): boolean
	local people = Hub.people
	if people == nil or people.charges == nil then
		return false
	end
	local ok, charges = pcall(people.charges, who)
	return ok and type(charges) == "string" and string.find(charges, "warrant for", 1, true) ~= nil
end

-- Something your Police Profile counts (profile_core.luau Profile.ACTS).
local function conduct(what: string, p: any?)
	local prof = Hub.police_profile
	if prof ~= nil and prof.act ~= nil then
		local ok, err = pcall(prof.act, what, p)
		if not ok then
			log("police profile: " .. tostring(err))
		end
	end
end

-- How your Police Profile moves people (profile_core.luau Profile.TRUST and the rest).
local function profile_factor(what: string, neutral: number): number
	local prof = Hub.police_profile
	if prof == nil or prof.factor == nil then
		return neutral
	end
	local ok, f = pcall(prof.factor, what)
	return if ok and type(f) == "number" then f else neutral
end

-- What a driver's car holds that's against the law.
local function car_crime(rec: any): boolean
	if rec == nil then
		return false
	end
	for _, f in rec.finds or {} do
		if f.charge ~= nil then
			return true
		end
	end
	return false
end

local function roll_temper(P: any)
	local r = P.rand(100)
	local acc = 0
	for _, t in TEMPERS do
		acc += t[2]
		if r <= acc then
			P.temper = t[1]
			return
		end
	end
end

-- Each person's voice, once picked (a call scene asks for it too: Convo.voice_of).
local voices_of: { [string]: string } = {}

-- Whether a recorded voice sounds like a man (or a woman): by the measured pitch of the
-- recordings (voice_sound.luau), never by the folder's letter, which is only a guess.
local male_sounding: { [string]: boolean }? = nil
local function sounds_like(tag: string, male: boolean): boolean
	if male_sounding == nil then
		local t = {}
		for _, v in (VoiceSound.male :: any) do
			t[v] = true
		end
		male_sounding = t
	end
	return ((male_sounding :: any)[tag] == true) == male
end

-- Which recorded voices are a person's own. Every person carries a voice group (a few
-- voices made for their kind of person) and the game gives them one of it when they
-- first speak. Asked whether they have a line the game answers for their voice, or
-- before they have one for the whole group, and voice_print.luau is a tree of such
-- questions that ends at the folders made from those voices. The leaf's two check
-- lines (one all of it has, one none has) catch a read that answers the same to
-- everything. nil: not read (no game, the call refused, an odd read); an empty list:
-- read, and none of theirs is recorded.
local function game_voices(who: string): ({ string }?, string)
	if ctx == nil or ctx.call == nil then
		return nil, "no game"
	end
	local function has(line: number): boolean?
		local okc, ok, yes = pcall(ctx.call, "AUDIO::DOES_CONTEXT_EXIST_FOR_THIS_PED", "h,u32,b->b", who, line, false)
		if not (okc and ok) then
			return nil
		end
		return yes == true
	end
	local at, asked, bits = 1, 0, ""
	while at > 0 do
		local line = VoicePrint.line(at)
		if line == nil or asked >= 40 then
			return nil, "odd tree"
		end
		local yes = has(line)
		if yes == nil then
			return nil, "refused"
		end
		asked += 1
		bits ..= if yes then "1" else "0"
		at = if yes then VoicePrint.yes(at) else VoicePrint.no(at)
	end
	local words = VoicePrint.tags(-at)
	if words == nil then
		return nil, "odd tree"
	end
	local all, none = VoicePrint.has(-at), VoicePrint.lacks(-at)
	if all ~= 0 and has(all) ~= true then
		return nil, string.format("leaf %d after %s, but a line of theirs is missing", -at, bits)
	end
	if none ~= 0 and has(none) ~= false then
		return nil, string.format("leaf %d after %s, but they have a line they should not", -at, bits)
	end
	local tags = {}
	for tag in string.gmatch(words, "%S+") do
		table.insert(tags, tag)
	end
	return tags, string.format("leaf %d after %s", -at, bits)
end

-- Full-conversation voices matching a sex (Have.full filtered by sounds_like, sorted).
local full_by_sex: { male: { string }, female: { string } }? = nil
local function full_voices_for(male: boolean): { string }
	if full_by_sex == nil then
		local m, f = {}, {}
		local full = (Have :: any).full
		if type(full) == "table" then
			for tag, ok in full do
				if ok == true then
					if sounds_like(tag, true) then
						table.insert(m, tag)
					else
						table.insert(f, tag)
					end
				end
			end
			table.sort(m)
			table.sort(f)
		end
		full_by_sex = { male = m, female = f }
	end
	local cached = full_by_sex :: { male: { string }, female: { string } }
	return if male then cached.male else cached.female
end

local function apply_game_voice(who: string, tag: string): string
	local name = VoicePrint.name(tag)
	if not SET_GAME_VOICE or name == nil or ctx == nil or ctx.call == nil then
		return "not set in the game"
	end
	local okc, ok = pcall(ctx.call, "AUDIO::SET_AMBIENT_VOICE_NAME", "h,u32->", who, name)
	return if okc and ok then "set in the game" else "the game refused it"
end

-- Their voice. One of their own (game_voices): the game would take any of them when
-- they first speak, so we take one (of `prefer` if any is: a call's voices, else one
-- of Have.full if any is) and make it theirs in the game too, so the game's lines for
-- them and ours are one voice. Not read, none of theirs recorded, or none that sounds
-- like their sex: a voice that does sound like their sex (preferring `prefer`, then
-- voice_models.luau, then Have.full by model/r, else VoiceSound), and set it in the
-- game as well so ambient speech stays in the same voice.
local function voice_for(who: string, male: boolean, r: number, prefer: { [string]: boolean }?): string
	local read, how_read = game_voices(who)
	local model: number? = nil
	if ctx ~= nil then
		local okc, ok, m = pcall(ctx.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", who)
		local hex = if okc and ok and type(m) == "string" then string.match(m, "^0[xX](%x+)$") else nil
		if hex ~= nil then
			model = tonumber(string.sub(hex, -8), 16) -- the low 32 bits: voice_models' keys
		end
	end
	local function said(voice: string, how: string): string
		if ctx ~= nil and ctx.log ~= nil then
			ctx.log(string.format("talk voice %s for a %s, model %s (%s); their own: %s: %s", voice, if male then "man" else "woman",
				if model ~= nil then string.format("0x%08X", model) else "unknown", how,
				if read == nil then "unread" elseif #read == 0 then "none recorded" else table.concat(read, " "), how_read))
		end
		return voice
	end
	-- (only those of theirs whose recording sounds like their sex: some recordings of a
	-- woman's voice sound like a man and the other way round)
	local own = {}
	for _, tag in read or {} do
		if sounds_like(tag, male) then
			table.insert(own, tag)
		end
	end
	local wrong_sex = read ~= nil and #read > 0 and #own == 0
	if #own > 0 then
		local mine = own
		local full = (Have :: any).full
		if prefer ~= nil then
			local liked = {}
			for _, tag in own do
				if prefer[tag] then
					table.insert(liked, tag)
				end
			end
			if #liked > 0 then
				mine = liked
			end
		elseif type(full) == "table" then
			local rich = {}
			for _, tag in own do
				if full[tag] then
					table.insert(rich, tag)
				end
			end
			if #rich > 0 then
				mine = rich
			end
		end
		local tag = mine[r % #mine + 1]
		return said(tag, "their own, " .. apply_game_voice(who, tag))
	end
	local why = if wrong_sex then ", their own sound like the other sex" else ""
	if prefer ~= nil then
		local pref_list = {}
		for tag, ok in prefer do
			if ok == true and sounds_like(tag, male) then
				table.insert(pref_list, tag)
			end
		end
		if #pref_list > 0 then
			table.sort(pref_list)
			local key = if model ~= nil then model else r
			local tag = pref_list[key % #pref_list + 1]
			return said(tag, "call pool, " .. apply_game_voice(who, tag) .. why)
		end
	end
	local listed = if model ~= nil then (VoiceModels :: any)[model] else nil
	if type(listed) == "string" and sounds_like(listed, male) then
		return said(listed, "listed, " .. apply_game_voice(who, listed) .. why)
	end
	local full_list = full_voices_for(male)
	local list: { string } = if #full_list > 0 then full_list elseif male then VoiceSound.male :: any else VoiceSound.female :: any
	local tag = if model == nil then list[r % #list + 1] else list[model % #list + 1]
	local how = if model == nil then "no model read" else "by model"
	return said(tag, how .. ", " .. apply_game_voice(who, tag) .. why)
end

-- Someone new: who they are and what they hide.
local function new_person(who: string, kind: string, motorist: boolean): any
	made += 1
	local rand = stream(who .. "convo" .. tostring(made))
	local male: boolean? = nil
	local people = Hub.people
	if people ~= nil then
		local ok, w = pcall(people.who, who)
		if ok and type(w) == "table" then
			male = w.male
		end
	end
	if male == nil then
		male = rand(2) == 1
	end
	-- One of the recorded voices for their sex, kept for the whole talk.
	local voice = voices_of[who] or voice_for(who, male, rand(1000), nil)
	voices_of[who] = voice
	local P: any = {
		who = who, order = made, rand = rand, male = male, voice = voice, kind = kind,
		motorist = motorist, role = roles[who], mood = "calm", temper = "straight", stress = 2, trust = 5,
		hide = {}, lied = {}, admitted = {}, asked = {}, follow = {}, said = {}, vseed = rand(7), page = "talk",
		greeted = false, bac = 0, warned = false, refused = {}, done = {},
	}
	roll_temper(P)
	local rec = if kind == "driver" or motorist then rec_of(P) else nil
	local id = peek(who, "id")
	local frisk = peek(who, "frisk")
	P.wanted = if type(id) == "table" then id.warrant else nil
	P.carry = if type(frisk) == "table" and frisk.charge ~= nil then frisk else nil
	P.pocket = if type(frisk) == "table" then frisk else nil
	if rec ~= nil then
		P.bac = rec.bac or 0
		P.mood = rec.mood or "calm"
		P.hide.car = car_crime(rec)
		P.hide.stolen = rec.stolen == true
		P.consent = rec.consent == true
	elseif P.role == "witness" or P.role == "victim" or P.role == "caller" then
		P.mood = "scared"
	else
		local hiding = P.wanted ~= nil or P.carry ~= nil
		if rand(FOOT_DRUNK_ONE_IN) == 1 and P.role == nil then
			P.mood = "drunk"
			P.bac = 0.1 + rand() * 0.1
		elseif hiding then
			local r = rand(100)
			P.mood = if r <= 55 then "nervous" elseif r <= 80 then "hostile" else "calm"
		else
			local r = rand(100)
			P.mood = if r <= 55 then "calm" elseif r <= 88 then "annoyed" else "nervous"
		end
		P.consent = rand() < (if hiding then 0.3 else 0.8)
	end
	if P.role == "suspect" and P.mood == "calm" then
		P.mood = "nervous"
	end
	local prof = profiles[who]
	if prof ~= nil then
		if type(prof.mood) == "string" and STRESS0[prof.mood] ~= nil then
			P.mood = prof.mood
		end
		if type(prof.temper) == "string" and LIE_BASE[prof.temper] ~= nil then
			P.temper = prof.temper
		end
	end
	if P.mood == "drunk" and rand(2) == 1 then
		P.temper = "talker"
	end
	P.hide.warrant = P.wanted ~= nil
	P.hide.carry = P.carry ~= nil
	P.hide.drink = (P.bac or 0) > 0
	local hiding = P.hide.warrant or P.hide.carry or P.hide.car or P.hide.stolen
	P.stress = math.clamp((STRESS0[P.mood] or 2) + (if hiding then 2 else 0), 0, 10)
	P.trust = TRUST0[P.mood] or 5
	-- Your Police Profile: a clean officer is trusted, a dirty one feared.
	P.trust = math.clamp(P.trust + profile_factor("trust", 0), 0, 10)
	P.stress = math.clamp(P.stress + profile_factor("stress", 0), 0, 10)
	if P.temper == "hothead" then
		bump(P, 1, -1)
	elseif P.temper == "straight" then
		bump(P, 0, 1)
	end
	log(string.format("%s %s: %s, %s, stress %d, trust %d%s%s%s%s%s", kind, if motorist then "(out of the car)" else "",
		P.mood, P.temper, P.stress, P.trust, if P.wanted ~= nil then ", warrant" else "", if P.carry ~= nil then ", carrying" else "",
		if P.hide.car then ", car holds something" else "", if P.hide.stolen then ", stolen car" else "",
		if (P.bac or 0) > 0 then string.format(", blood alcohol %.2f", P.bac) else ""))
	persons[who] = P
	for h, q in persons do
		if q.order <= made - KEEP then
			persons[h] = nil
		end
	end
	return P
end

-- They lie about `what` (now): by temper, trust and stress; once they've
-- owned up, never again, and a lie told is kept to until pressed.
local function lies(P: any, what: string): boolean
	if P.admitted[what] then
		return false
	end
	if P.lied[what] then
		return true
	end
	local p = (LIE_BASE[P.temper] or 0.5) - 0.06 * (P.trust - 4) + 0.03 * (P.stress - 5)
	if P.straight then
		p -= 0.25
	end
	return P.rand() < math.clamp(p, 0.05, 0.95)
end

local function lie(P: any, what: string)
	P.lied[what] = true
	log(string.format("%s lies about %s", label(P), what))
end

local function admit(P: any, what: string, topic: string)
	P.admitted[what] = true
	P.lied[what] = nil
	outcome(P, "admitted_" .. what, topic)
	if what == "drink" then
		local rec = rec_of(P)
		if rec ~= nil then
			rec.seen = true -- cause, as the smell is
		elseif (P.bac or 0) >= LIMIT then
			emit("police.charge", { person = to_hex(P.who), what = "public intoxication" })
		end
	elseif what == "car" then
		local rec = rec_of(P)
		if rec ~= nil then
			rec.admitted = true -- cause to search (roadside.luau)
		end
	end
end

local function any_lie(P: any): boolean
	for _ in P.lied do
		return true
	end
	return false
end

local function hiding(P: any): boolean
	for k, v in P.hide do
		if v and not P.admitted[k] then
			return true
		end
	end
	return false
end

-- Pushed too far: a warning first, then they run or fight (on foot only).
local function boil(P: any, X: any): boolean
	if P.stress < 9 or not (P.temper == "hothead" or P.mood == "hostile" or hiding(P)) then
		return false
	end
	if P.kind ~= "foot" and not P.motorist then
		return false -- in their seat: they won't get out to fight
	end
	if not P.warned then
		P.warned = true
		X.them("back_off")
		X.follow_up("c_calm", "c_warn")
		log(label(P) .. " is close to running or fighting")
		return true
	end
	local fight = P.temper == "hothead" and P.rand(10) <= 4
	X.them(if fight then "fight" else "flee")
	X.ends = true
	X.resist = if fight then "fight" else "flee"
	outcome(P, if fight then "fought" else "ran")
	return true
end

-- Your topics: what you can say, where, and what it does --------------------------------

-- row: the list's words; group: its chip; kinds: where it's offered as a
-- base topic (follow-ups are offered by an answer); act: the action it does.
type Topic = { row: string, group: string, kinds: { [string]: boolean }?, act: string?, keep: boolean? }
local T: { [string]: Topic } = {
	-- talking (once each, unless an answer offers it again)
	c_explain = { row = "Explain the stop", group = "SAY" },
	c_doing = { row = "What are you doing here?", group = "ASK", kinds = { foot = true } },
	c_where = { row = "Where are you headed?", group = "ASK", kinds = { foot = true } },
	c_live = { row = "Do you live nearby?", group = "ASK" },
	c_carrying = { row = "Anything on you?", group = "ASK", kinds = { foot = true, motorist = true, cuffed = false } },
	c_pockets = { row = "Mind if I check your pockets?", group = "ASK" },
	c_record = { row = "Been in trouble before?", group = "ASK", kinds = { foot = true } },
	c_drink = { row = "Been drinking?", group = "ASK", kinds = { driver = true, motorist = true } },
	c_how_many = { row = "How many?", group = "ASK" },
	c_smell = { row = "\"I can smell it on you\"", group = "SAY" },
	c_why = { row = "Know why I stopped you?", group = "ASK", kinds = { driver = true } },
	c_from = { row = "Where are you coming from?", group = "ASK", kinds = { driver = true } },
	c_owner = { row = "Is this your car?", group = "ASK", kinds = { driver = true, motorist = true } },
	c_items = { row = "Anything in the car?", group = "ASK", kinds = { driver = true, motorist = true } },
	c_search_anyway = { row = "Search it anyway", group = "CHECK", act = "search" },
	c_hands = { row = "Hands on the wheel", group = "ORDER" },
	c_nervous = { row = "\"You seem nervous\"", group = "ASK" },
	c_calm = { row = "Calm them down", group = "SAY", keep = true },
	c_press = { row = "\"I'm not buying that\"", group = "SAY", keep = true },
	c_straight = { row = "Ask them to be honest", group = "SAY" },
	c_warn = { row = "Warn them", group = "SAY" },
	c_whose = { row = "Whose is this?", group = "ASK" },
	c_clear = { row = "\"You're clean\"", group = "SAY" },
	c_warrant = { row = "\"You've got a warrant\"", group = "SAY" },
	c_insist_id = { row = "Insist on the ID", group = "ORDER", act = "id" },
	c_insist_breath = { row = "Insist on the test", group = "ORDER", act = "breath" },
	c_insist_out = { row = "Order them out again", group = "ORDER", act = "out" },
	c_anything = { row = "Anything else?", group = "ASK" },
	c_rights = { row = "Read them their rights", group = "SAY", kinds = { cuffed = true } },
	c_side = { row = "Their side of it?", group = "ASK", kinds = { cuffed = true } },
	c_realname = { row = "What's your real name?", group = "ASK", keep = true }, -- (after a fake ID)
	-- the Police Profile (profile.luau): a bribe offered, a find kept
	c_bribe_take = { row = "Take the money", group = "DECIDE" },
	c_bribe_no = { row = "Turn it down", group = "SAY" },
	c_pocket = { row = "Keep it for yourself", group = "DECIDE" },
	-- actions (the talk list's own keys: talk.luau does them as before)
	id = { row = "Ask for ID", group = "CHECK", act = "id", keep = true },
	frisk = { row = "Pat them down", group = "CHECK", act = "frisk" },
	licence = { row = "Licence and registration", group = "CHECK", act = "licence", keep = true },
	plate = { row = "Run the plate", group = "CHECK", act = "plate", keep = true },
	breath = { row = "Breath test", group = "CHECK", act = "breath", keep = true },
	sober = { row = "Sobriety tests", group = "CHECK", act = "sober", keep = true },
	search = { row = "Search the car", group = "CHECK", act = "search", keep = true },
	out = { row = "Step out of the car", group = "ORDER", act = "out" },
	ticket = { row = "Write a ticket", group = "DECIDE", act = "ticket", keep = true },
	let_go = { row = "Let them go", group = "DECIDE", act = "let_go" },
	arrest = { row = "Arrest", group = "DECIDE", act = "arrest" },
	escort = { row = "Escort", group = "DECIDE", act = "escort", keep = true },
	uncuff = { row = "Uncuff", group = "DECIDE", act = "uncuff" },
}
Convo.TOPICS = T

-- The order base topics are offered in, by who you talk to.
local BASE = {
	foot = { "c_doing", "c_where", "c_carrying", "c_record" },
	driver = { "c_why", "c_drink", "c_from", "c_items", "c_owner" },
	motorist = { "c_drink", "c_carrying", "c_items", "c_owner" },
	cuffed = { "c_rights", "c_side" },
}
local ACTIONS = {
	foot = { "id", "frisk", "ticket", "let_go", "arrest" },
	driver = { "licence", "plate", "breath", "search", "out", "ticket", "let_go" },
	motorist = { "id", "frisk", "breath", "sober", "search", "ticket", "let_go", "arrest" },
	cuffed = { "id", "frisk", "escort", "uncuff", "let_go" },
}

-- What a scene's own rows (a Dispatch call, scene.luau) have you say.
local SCENE_SAY: { [string]: string } = {
	s_what = "ask_what_happened", s_who = "ask_describe", s_way = "ask_which_way", s_hurt = "ask_hurt",
	s_ems = "call_ambulance", s_name = "ask_name", s_story = "ask_side", s_confront = "press", s_warn = "move_on",
	s_detain = "detain", s_reassure = "reassure",
}

-- The answers -------------------------------------------------------------------------

local function hello(P: any, X: any, at_window: boolean)
	local m = P.mood
	if at_window then
		local k = if m == "drink" then "calm" elseif m == "scared" then "nervous" else m
		X.them("window_" .. k)
	else
		local k = if m == "drink" then "calm" else m
		X.them("hello_" .. k)
	end
	if m == "hostile" and not at_window then
		X.follow_up("c_explain")
	end
	if m == "drunk" then
		P.signs = true
	end
end

-- A callout topic they lied about, owned up to: its true answer now.
local function profile_truth(P: any, key: string, X: any)
	local prof = profiles[P.who]
	for _, t in (if prof ~= nil then prof.topics or {} else {}) do
		if t.key == key then
			if type(t.reply) == "string" then
				X.them(t.reply)
			elseif type(t.answer) == "string" then
				X.own("them", t.answer)
			elseif type(t.answer) == "table" and #t.answer > 0 then
				X.own("them", tostring(t.answer[1]))
			end
			emit("police.convo_said", { person = to_hex(P.who), topic = key, truth = true })
		end
	end
end

-- The answer to one of your topics: lines into X and what it changes.
-- A bribe (the Police Profile): someone about to be ticketed or arrested may offer you
-- money instead, once. More often the dirtier your profile is (word gets around), when
-- they have something to hide, and from a slick talker; less from someone hostile.
local BRIBE_ODDS = { ticket = 0.10, arrest = 0.18 }
local BRIBE_CASH = { ticket = { 40, 250 }, arrest = { 150, 900 } }
local BRIBE_WORDS = {
	"Look, officer... I've got $%d on me. Can we forget this happened?",
	"How about $%d, and you never saw me?",
	"Here. $%d. Buy yourself something nice. We good?",
	"I can make this worth your while. $%d, right now.",
}
local function offers_bribe(P: any, key: string, X: any): boolean
	if P.bribe_asked or P.kind == "cuffed" or BRIBE_ODDS[key] == nil then
		return false
	end
	P.bribe_asked = true
	local f = profile_factor("bribe", 1)
	local p = BRIBE_ODDS[key] * f
	if P.wanted ~= nil or hiding(P) then
		p += 0.08 * f
	end
	if P.temper == "slick" then
		p += 0.06
	elseif P.temper == "straight" then
		p -= 0.06
	end
	if P.mood == "hostile" then
		p *= 0.5
	end
	if P.rand() >= math.clamp(p, 0, 0.6) then
		return false
	end
	local lo, hi = BRIBE_CASH[key][1], BRIBE_CASH[key][2]
	if P.wanted ~= nil then
		lo, hi = lo * 2, hi * 2
	end
	P.bribe = 10 * (lo // 10 + P.rand(hi // 10 - lo // 10 + 1) - 1)
	P.bribe_for = key
	X.own("them", string.format(BRIBE_WORDS[P.rand(#BRIBE_WORDS)], P.bribe))
	X.follow_up("c_bribe_take", "c_bribe_no")
	log(string.format("%s offers a $%d bribe instead of the %s", label(P), P.bribe, key))
	return true
end

local function answer(P: any, key: string, X: any)
	local rec = rec_of(P)
	if key == "c_explain" then
		X.me("explain_stop")
		X.them("explained")
		bump(P, -1, 1)
	elseif key == "c_doing" then
		X.me("ask_doing")
		local what = if P.hide.carry then "carry" else "warrant"
		if hiding(P) and lies(P, what) then
			lie(P, what)
			X.them("doing_evasive")
			P.evasive = true
			X.follow_up("c_press")
		else
			X.them("doing_honest")
			X.follow_up("c_live")
		end
	elseif key == "c_where" then
		X.me("ask_where")
		local what = if P.hide.carry then "carry" elseif P.hide.warrant then "warrant" else nil
		local evasive = if what ~= nil then lies(P, what) else P.rand(8) == 1
		X.them(if evasive then "where_evasive" else "where_ordinary")
		if evasive then
			if what ~= nil then
				lie(P, what)
			end
			P.evasive = true
			bump(P, 1, 0)
			X.follow_up("c_press")
		end
	elseif key == "c_live" then
		X.me("ask_live")
		X.them(if P.rand(2) == 1 then "live_yes" else "live_no")
	elseif key == "c_carrying" then
		X.me("ask_carrying")
		if P.carry ~= nil then
			if lies(P, "carry") then
				lie(P, "carry")
				X.them("carry_lie")
				bump(P, 1, 0)
				X.follow_up("c_pockets", "c_press")
			else
				admit(P, "carry", key)
				X.them("carry_admit")
				X.follow_up("frisk")
			end
		else
			X.them("carry_none")
			X.follow_up("c_pockets")
		end
	elseif key == "c_pockets" then
		X.me("ask_pockets")
		local yes = P.consent or P.trust >= 8 or P.admitted.carry
		if P.carry ~= nil and not P.admitted.carry and P.trust < 8 then
			yes = P.rand(10) <= 3
		end
		X.them(if yes then "pockets_yes" else "pockets_no")
		outcome(P, if yes then "frisk_consent" else "frisk_refused", key)
		P.frisk_consent = yes
		X.follow_up("frisk")
	elseif key == "c_record" then
		X.me("ask_record")
		if P.wanted ~= nil then
			if lies(P, "warrant") then
				lie(P, "warrant")
				X.them("record_lie")
				bump(P, 1, 0)
			else
				admit(P, "warrant", key)
				X.them("record_honest")
			end
		else
			X.them(if P.rand(5) == 1 then "record_honest" else "record_clean")
		end
	elseif key == "c_drink" then
		X.me("ask_drink")
		local bac = P.bac or 0
		if bac <= 0 then
			X.them("drink_none")
		elseif lies(P, "drink") then
			lie(P, "drink")
			X.them("drink_lie")
			X.follow_up("c_smell")
		else
			admit(P, "drink", key)
			X.them(if bac < LIMIT then "drink_one" else "drink_few")
			X.follow_up("c_how_many", "breath")
		end
	elseif key == "c_how_many" then
		X.me("ask_how_many")
		X.them(if (P.bac or 0) < LIMIT then "drink_one" else "drink_few")
		X.follow_up("breath")
	elseif key == "c_smell" then
		X.me("smell_alcohol")
		if rec ~= nil then
			rec.seen = true
		end
		P.signs = true
		local own_up = P.rand() < 0.35 + 0.06 * P.trust - 0.02 * P.stress
		if own_up then
			admit(P, "drink", key)
			X.them("drink_caught")
		else
			X.them("drink_deny_again")
			bump(P, 1, -1)
		end
		X.follow_up("breath")
	elseif key == "c_why" then
		X.me("ask_why_stopped")
		local m = P.mood
		X.them(if m == "annoyed" or m == "hostile" then "why_dunno" elseif m == "nervous" then "why_nervous" else "why_guess")
	elseif key == "c_from" then
		X.me("ask_where_from")
		local what = if P.hide.drink then "drink" elseif P.hide.car then "car" else "stolen"
		if hiding(P) and lies(P, what) then
			lie(P, what)
			X.them("from_evasive")
			P.evasive = true
			bump(P, 1, 0)
			X.follow_up("c_press")
		else
			X.them("from_honest")
		end
	elseif key == "c_owner" then
		X.me("ask_car_owner")
		if P.hide.stolen then
			lie(P, "stolen")
			X.them("car_borrowed")
			bump(P, 1, 0)
			X.follow_up("plate")
		else
			X.them("car_mine")
		end
	elseif key == "c_items" then
		X.me("ask_car_items")
		if P.hide.car then
			if lies(P, "car") then
				lie(P, "car")
				X.them("items_lie")
				bump(P, 1, 0)
			else
				admit(P, "car", key)
				X.them("items_admit")
			end
		else
			X.them("items_none")
		end
		X.follow_up("search")
	elseif key == "search" or key == "c_search_anyway" then
		if rec == nil then
			X.act = "search" -- roadside.luau says there's no car of theirs
			return
		end
		if rec.searched ~= nil or rec.how ~= nil or rec.pending ~= nil then
			X.act = "search" -- under way or done: roadside.luau says how it stands
			return
		end
		if rec.asked or key == "c_search_anyway" then
			if P.cause_ok then
				X.me("search_anyway")
				X.them("search_protest")
				bump(P, 2, -2)
				X.act = "search"
			else
				X.me("ask_search")
				X.them("search_no")
				X.act = "search" -- roadside.luau says there's no cause
			end
			return
		end
		X.me("ask_search")
		local yes = rec.consent == true or (P.trust >= 8 and not hiding(P)) or P.admitted.car
		if yes then
			X.them("search_yes")
			rec.consent = true
			rec.spoken = true -- the ask and the yes were said here: roadside doesn't say them again
			outcome(P, "search_consent", key)
			X.act = "search"
		else
			X.them(if P.mood == "nervous" then "search_no_nervous" else "search_no")
			rec.asked = true
			rec.consent = false
			outcome(P, "search_refused", key)
			bump(P, 1, -1)
			X.follow_up("c_search_anyway")
		end
	elseif key == "c_hands" then
		X.me("hands_visible")
		X.them("hands_ok")
		bump(P, -1, 0)
	elseif key == "c_nervous" then
		X.me("ask_nervous")
		if hiding(P) and lies(P, "nerves") then
			X.them("nervous_lie")
			X.follow_up("c_press", "c_straight")
		else
			X.them("nervous_honest")
			bump(P, -1, 1)
		end
	elseif key == "c_calm" then
		X.me("calm_down")
		if P.temper == "hothead" and P.stress >= 8 and P.rand(2) == 1 then
			X.them("calm_no")
			bump(P, 1, 0)
		else
			X.them("calm_ok")
			bump(P, -3, 1)
			P.calmed = true
			if P.mood == "hostile" then
				P.mood = "annoyed"
			end
			outcome(P, "calmed", key)
		end
	elseif key == "c_press" then
		X.me("press")
		local evidence = P.found or P.signs or (rec ~= nil and (rec.failed or rec.known_stolen))
		local own_up = P.rand() < 0.15 + 0.07 * P.trust - 0.02 * P.stress + (if evidence then 0.25 else 0)
		if any_lie(P) and own_up then
			X.them("press_confess")
			local first: string? = nil
			for what in table.clone(P.lied) do
				admit(P, what, key)
				if string.sub(what, 1, 2) == "p_" then
					profile_truth(P, string.sub(what, 3), X)
				else
					first = first or what
				end
			end
			-- and what it was, in their words
			if first == "drink" then
				X.them("drink_caught")
			elseif first == "carry" then
				X.them("carry_admit")
				X.follow_up("frisk")
			elseif first == "car" then
				X.them("items_admit")
				X.follow_up("search")
			elseif first == "warrant" then
				X.them("record_honest")
			end
			bump(P, -2, 1)
		else
			bump(P, 2, -1)
			if not boil(P, X) then
				X.them(if P.stress >= 7 and (P.temper == "hothead" or P.mood == "hostile") then "press_angry" else "press_hold")
			end
		end
	elseif key == "c_straight" then
		X.me("be_straight")
		if not hiding(P) or P.rand() < 0.35 + 0.07 * P.trust then
			X.them("straight_yes")
			P.straight = true
			bump(P, -1, 2)
		else
			X.them("straight_no")
			bump(P, 1, -1)
		end
	elseif key == "c_warn" then
		X.me("warn_cuffs")
		if P.stress >= 9 and P.temper == "hothead" and P.rand(2) == 1 then
			P.warned = true
			bump(P, 1, 0)
			boil(P, X)
		else
			X.them("calm_ok")
			bump(P, -2, 0)
			outcome(P, "backed_down", key)
		end
	elseif key == "c_whose" then
		X.me("ask_whose")
		if P.lied.carry or P.temper == "slick" then
			X.them("frisk_found", 1)
			bump(P, 1, -1)
		else
			X.them("found_admit")
			admit(P, "carry", key)
		end
	elseif key == "c_clear" then
		X.me("frisk_clear")
		X.them("frisk_clear")
	elseif key == "c_warrant" then
		X.me("id_warrant")
		X.them("warrant", if P.admitted.warrant then 2 else 1)
		bump(P, 2, 0)
		if not boil(P, X) then
			X.follow_up("arrest", "c_calm")
		end
	elseif key == "c_realname" then
		-- (Verify last ID found their card fake) More likely each time you ask, less if wanted.
		X.own("me", "What's your real name?")
		local idr = peek(P.who, "id")
		P.name_asks = (P.name_asks or 0) + 1
		local give = P.rand() < 0.35 + 0.25 * (P.name_asks - 1) + 0.04 * (P.trust - 5) - (if P.wanted ~= nil then 0.15 else 0)
		if give and type(idr) == "table" and type(idr.name) == "string" then
			idr.real_told = true
			X.own("them", "...Fine. It's " .. idr.name .. ".")
			bump(P, 1, 1)
			emit("police.real_name", { person = to_hex(P.who) })
		else
			local n = P.rand(3)
			X.own("them", if n == 1 then "That's my name. It's on the card." elseif n == 2 then "I don't have to tell you anything."
				else "I told you already.")
			bump(P, 1, -1)
		end
	elseif key == "c_anything" then
		X.me("ask_anything_else")
		if hiding(P) and P.trust >= 7 and P.rand(2) == 1 then
			X.them("press_confess")
			for what in table.clone(P.lied) do
				admit(P, what, key)
			end
			if P.carry ~= nil and not P.admitted.carry then
				admit(P, "carry", key)
				X.them("carry_admit")
			end
		else
			X.them("anything_no")
		end
	elseif key == "c_rights" then
		X.me("rights")
		X.them(if P.mood == "hostile" or P.temper == "slick" then "rights_lawyer" else "rights_yes")
		if not P.read_rights then
			conduct("rights", { person = P.who })
		end
		P.read_rights = true
	elseif key == "c_side" then
		X.me("ask_side")
		local confess = (hiding(P) or P.found) and P.rand() < 0.25 + 0.06 * P.trust - (if P.read_rights then 0.05 else 0)
		if confess then
			X.them("side_confess")
			outcome(P, "confessed", key)
		else
			X.them("side_deny")
		end
	-- the Police Profile's choices
	elseif key == "c_bribe_take" then
		local cash = P.bribe or 0
		X.own("me", "Hand it over. Now get out of here.")
		X.own("them", "Pleasure doing business, officer.")
		conduct(if P.wanted ~= nil and warrant_known(P.who) then "bribe_wanted" else "bribe", { person = P.who, amount = cash })
		outcome(P, "bribe_taken", key)
		P.bribe = nil
		X.act = "let_go"
	elseif key == "c_bribe_no" then
		X.own("me", "Put your money away. That's bribery.")
		X.own("them", if P.mood == "hostile" then "Whatever. Your loss." else "Okay, okay! I didn't mean anything by it.")
		local people = Hub.people
		if people ~= nil and people.add_charge ~= nil then
			pcall(people.add_charge, P.who, "attempted bribery")
		end
		conduct("refused_bribe", { person = P.who })
		outcome(P, "bribe_refused", key)
		bump(P, 2, -1)
		P.bribe = nil
		X.follow_up(P.bribe_for or "ticket")
	elseif key == "c_pocket" then
		local f = pocketable(P.who)
		if f ~= nil then
			P.pocketed = true
			if f.cash ~= nil then
				X.own("me", "This is evidence now. I'll take care of it.")
				X.own("them", if P.mood == "hostile" or P.temper == "hothead" then "That's my money! You're a thief!" else "Hey... that's my money.")
				conduct("pocket_cash", { person = P.who, amount = f.cash })
				bump(P, 2, -2)
			else
				X.own("me", "I didn't find anything. Neither did you.")
				X.own("them", "...Right. Thanks, officer.")
				local people = Hub.people
				if f.charge ~= nil and people ~= nil and people.drop_charge ~= nil then
					pcall(people.drop_charge, P.who, f.charge)
				end
				conduct("pocket_find", { person = P.who })
				P.carry = nil
				P.found = nil
			end
			outcome(P, "pocketed", key)
		end
	-- actions, said out loud first
	elseif key == "id" or key == "c_insist_id" then
		if key == "id" and P.refused.id == nil and P.mood == "hostile" and P.stress >= 6 and P.trust <= 3 then
			X.me("ask_id")
			X.them("id_refuse")
			P.refused.id = true
			bump(P, 1, -1)
			X.follow_up("c_insist_id", "c_calm")
			return
		end
		if key == "c_insist_id" then
			X.me("insist_id")
			bump(P, 1, 0)
			if boil(P, X) then
				return
			end
			X.them("id_give_after")
		else
			X.me("ask_id")
			X.them("id_give", if P.trust >= 5 then 2 else 1)
		end
		X.act = "id"
		P.done.id = true
		local idr = peek(P.who, "id")
		if P.wanted ~= nil and not (type(idr) == "table" and idr.fake) then -- (a fake card hides it)
			X.follow_up("c_warrant")
		end
	elseif key == "frisk" then
		X.me("frisk")
		local object = not P.frisk_consent and (P.temper == "hothead" or P.mood == "hostile") and P.stress >= 5
		X.them(if object then "frisk_object" else "frisk_ok")
		X.act = "frisk"
		P.done.frisk = true
		local found = P.pocket ~= nil and type(P.pocket.text) == "string" and string.sub(P.pocket.text, 1, 5) == "Found"
		if P.carry ~= nil then
			P.found = true
			bump(P, 2, 0)
			X.follow_up("c_whose")
		elseif not found then
			X.follow_up("c_clear")
		end
	elseif key == "licence" then
		X.me("ask_licence")
		X.them(if P.mood == "drunk" or P.mood == "nervous" then "licence_fumble" else "licence_give")
		X.act = "licence"
		P.done.licence = true
	elseif key == "plate" then
		X.me("wait_here")
		if P.mood ~= "hostile" then
			X.them("wait_ok")
		end
		X.act = "plate"
		P.done.plate = true
	elseif key == "breath" or key == "c_insist_breath" then
		if rec ~= nil and rec.test == nil and not rec.tested then
			if key == "breath" and rec.refuses_test then
				X.me("ask_breath")
				X.them("breath_refuse")
				rec.refuses_test = false
				rec.seen = true
				P.refused.breath = true
				outcome(P, "breath_refused", key)
				X.follow_up("c_insist_breath")
				return
			end
			X.me(if key == "c_insist_breath" then "insist_breath" else "ask_breath")
			X.them("breath_agree")
		end
		X.act = "breath"
	elseif key == "sober" then
		X.act = "sober"
	elseif key == "out" or key == "c_insist_out" then
		if key == "out" and P.refused.out == nil and P.mood == "hostile" and P.stress >= 6 then
			X.me("order_out")
			X.them("out_refuse")
			P.refused.out = true
			bump(P, 1, -1)
			X.follow_up("c_insist_out")
			return
		end
		X.me(if key == "c_insist_out" then "out_insist" else "order_out")
		X.them("out_comply")
		X.act = "out"
	elseif key == "ticket" then
		X.me(if P.kind == "driver" or P.motorist then "traffic_ticket" else "ticket")
		if offers_bribe(P, key, X) then
			return
		end
		X.act = "ticket"
	elseif key == "let_go" then
		X.me(if P.kind == "driver" then "driver_let_go" else "let_go")
		X.them("let_go", if P.trust >= 4 then 1 else 2)
		X.act = "let_go"
		if warrant_known(P.who) then
			conduct("let_wanted_go", { person = P.who })
		end
	elseif key == "arrest" then
		X.me("arrest")
		if offers_bribe(P, key, X) then
			return
		end
		X.them("arrested")
		X.act = "arrest"
	elseif key == "escort" then
		X.me("escort")
		X.act = "escort"
	elseif key == "uncuff" then
		X.me("uncuff")
		X.them("let_go", 1)
		X.act = "uncuff"
		if warrant_known(P.who) then
			conduct("let_wanted_go", { person = P.who })
		end
	end
end

-- The public side ---------------------------------------------------------------------

local function kind_of(c: any): string
	if c.cuffed then
		return "cuffed"
	elseif c.driver then
		return "driver"
	end
	return "foot"
end

-- The person you talk to (made the first time). c: {driver, motorist, cuffed}.
local function person(who: string, c: any): any
	local kind = kind_of(c)
	local motorist = kind == "foot" and c.motorist == true
	local P = persons[who]
	if P == nil then
		P = new_person(who, kind, motorist)
	end
	if P.kind ~= kind then
		log(string.format("%s: now %s (was %s)", label(P), kind, P.kind))
		P.kind = kind
		P.page = "talk"
	end
	P.motorist = motorist
	P.role = roles[who] or P.role
	-- a driver's car: is there cause to search it without consent?
	local rec = rec_of(P)
	if rec ~= nil then
		local charges = ""
		local people = Hub.people
		if people ~= nil then
			local ok, ch = pcall(people.charges, who)
			charges = if ok and type(ch) == "string" then ch else ""
		end
		P.cause_ok = rec.failed or rec.known_stolen or rec.seen or rec.evaded or rec.admitted or charges ~= ""
	end
	return P
end

-- How often a talk on foot opens with a spoken hello (yours and theirs).
local GREET_CHANCE = 0.4

-- The talk opens on someone: the first time, a greeting (yours and theirs) as
-- an exchange; nil once you've talked. c: {driver, motorist, cuffed, scene}.
function Convo.open(who: string, c: any): any
	Convo.player()
	local P = person(who, c)
	if P.greeted then
		return nil
	end
	P.greeted = true
	-- Not every talk opens with small talk (user 2026-12-17: "there should not ALWAYS be
	-- voicelines when i interact with people"): never with a suspect (a robber who just gave
	-- up is not asked "Got a sec?"), and on foot only some of the time. A traffic stop keeps
	-- its greeting (that routine was signed off live).
	if P.role == "suspect" and not c.cuffed then
		return nil
	end
	if P.kind ~= "driver" and P.kind ~= "cuffed" and math.random() >= GREET_CHANCE then
		if P.mood == "drunk" then
			P.signs = true
		end
		return nil
	end
	local X = exchange(P)
	if c.scene then
		X.me("call_contact")
		if P.role == "witness" or P.role == "victim" or P.role == "caller" then
			X.them("hello_scared")
		else
			hello(P, X, false)
		end
	elseif P.kind == "driver" then
		X.me("driver_greet")
		hello(P, X, true)
	elseif P.kind == "cuffed" then
		return nil
	else
		X.me("greet")
		hello(P, X, false)
	end
	P.follow = X.follow
	return X
end

-- A driver you walk up to at their window speaks first (police_traffic).
-- At gunpoint (devboard "Gunpoint commands", 2026-12-15): your recorded command, "Drop it!" to
-- someone holding a weapon, else "Get on the ground!" (the get_down lines, never heard before).
function Convo.gunpoint(who: string, armed: boolean): any
	Convo.player()
	local P = person(who, {})
	local X = exchange(P)
	X.me(if armed then "armed" else "get_down")
	return X
end

function Convo.window(who: string): any
	Convo.player()
	local P = person(who, { driver = true })
	if P.greeted then
		return nil
	end
	P.greeted = true
	local X = exchange(P)
	hello(P, X, true)
	P.follow = X.follow
	return X
end

local function shown(P: any, key: string, c: any): boolean
	local t = T[key]
	if t == nil then
		return false
	end
	if (P.asked[key] or 0) > 0 and not t.keep then
		return false
	end
	if key == "c_calm" then
		return P.stress >= 6 or P.mood == "hostile"
	elseif key == "c_press" then
		return any_lie(P) or P.evasive == true
	elseif key == "c_straight" then
		return (any_lie(P) or P.stress >= 5) and not P.straight
	elseif key == "c_nervous" then
		return P.stress >= 5 and P.kind ~= "cuffed"
	elseif key == "c_warn" then
		return P.stress >= 8 or P.warned
	elseif key == "c_hands" then
		return P.kind == "driver" and P.stress >= 5
	elseif key == "c_anything" then
		local n = 0
		for _ in P.asked do
			n += 1
		end
		return n >= 3
	elseif key == "c_smell" then
		return (P.bac or 0) > 0 and P.lied.drink == true
	elseif key == "c_search_anyway" then
		return P.cause_ok == true
	elseif key == "c_bribe_take" or key == "c_bribe_no" then
		return P.bribe ~= nil
	elseif key == "c_pocket" then
		return P.done.frisk == true and not P.pocketed and pocketable(P.who) ~= nil
	elseif key == "breath" or key == "search" then
		return P.kind == "driver" or P.motorist
	elseif key == "sober" then
		return P.motorist == true -- on foot: out of the car
	elseif key == "frisk" then
		return not P.done.frisk or P.kind == "cuffed"
	elseif key == "c_drink" and P.kind == "foot" and not P.motorist then
		return P.mood == "drunk"
	end
	return true
end

local function row(P: any, key: string, c: any): any
	local t = T[key]
	local words = t.row
	if key == "let_go" and P.kind == "driver" then
		words = "Let them drive off"
	elseif key == "c_bribe_take" and P.bribe ~= nil then
		words = string.format("Take the $%d", P.bribe)
	elseif key == "c_pocket" then
		local f = pocketable(P.who)
		if f ~= nil then
			words = if f.cash ~= nil then string.format("Pocket the $%d", f.cash) else "Pocket " .. f.what
		end
	end
	return { key = key, words = words, group = t.group, done = (P.asked[key] or 0) > 0 and t.act == nil, convo = true }
end

-- The rows of the list for someone: the talk page (follow-ups to what they
-- just said first, then what you haven't asked yet, and "More") or the
-- actions page. c: {driver, motorist, cuffed, scene = their scene rows?}.
function Convo.rows(who: string, c: any): { any }
	local P = person(who, c)
	local rows = {}
	local seen: { [string]: boolean } = {}
	local function add(key: string)
		if not seen[key] and shown(P, key, c) then
			seen[key] = true
			table.insert(rows, row(P, key, c))
		end
	end
	local kind = if P.motorist then "motorist" else P.kind
	local prof = profiles[who]
	if c.scene ~= nil then
		-- A Dispatch call's own rows: what you say for each (SCENE_SAY), the scene answers.
		for _, r in c.scene do
			table.insert(rows, { key = r.key, words = r.words, scene = r.scene, std = r.std, convo = true,
				group = if r.std then (T[r.key] and T[r.key].group) else nil })
		end
		if prof ~= nil then
			for _, t in prof.topics or {} do
				if Convo.topic_shown(P, t) then
					table.insert(rows, 1, { key = "c_p_" .. t.key, words = t.row, group = t.group or "ASK", convo = true })
				end
			end
		end
		-- The usual questions too, after the call's own rows (devboard "Deeper talk", 2026-12-15):
		-- the answers, moods and lies of an ordinary stop on foot. Not for the cuffed (their rows
		-- are talk.luau's) or a raid's people (their scene rows are all there is).
		if #c.scene > 0 and P.kind == "foot" and P.role ~= nil then
			for _, r in rows do
				seen[r.key] = true
			end
			local extra = 0
			local function more(key: string)
				if extra < SCENE_TALK and not seen[key] and shown(P, key, c) then
					seen[key] = true
					table.insert(rows, row(P, key, c))
					extra += 1
				end
			end
			for _, k in P.follow do
				if T[k] ~= nil and T[k].act == nil then
					more(k)
				end
			end
			for _, k in SCENE_KEYS[if P.role == "suspect" then "suspect" else "witness"] do
				more(k)
			end
		end
		return rows
	end
	if P.page == "actions" then
		for _, k in ACTIONS[kind] or {} do
			add(k)
		end
		table.insert(rows, { key = "c_talk", words = "Back to talking", group = "BACK", convo = true })
		return rows
	end
	if prof ~= nil then
		for _, t in prof.topics or {} do
			if #rows < MAX_TALK and Convo.topic_shown(P, t) then
				table.insert(rows, { key = "c_p_" .. t.key, words = t.row, group = t.group or "ASK", convo = true })
				seen["c_p_" .. t.key] = true
			end
		end
	end
	local idr = peek(who, "id")
	if type(idr) == "table" and idr.fake_found and not idr.real_told then
		add("c_realname")
	end
	add("c_bribe_take")
	add("c_bribe_no")
	add("c_pocket")
	for _, k in P.follow do
		if #rows < MAX_TALK then
			add(k)
		end
	end
	local extra = 0
	for _, k in { "c_calm", "c_press", "c_nervous", "c_hands" } do
		if #rows < MAX_TALK and extra < 2 and not seen[k] and shown(P, k, c) then
			add(k)
			extra += 1
		end
	end
	for _, k in BASE[kind] or {} do
		if #rows < MAX_TALK then
			add(k)
		end
	end
	for _, k in { "c_straight", "c_anything" } do
		if #rows < MAX_TALK then
			add(k)
		end
	end
	-- the first step most stops take, until it's done
	local first = if kind == "driver" then "licence" elseif kind == "cuffed" then "escort" else "id"
	if not P.done[first] then
		add(first)
	end
	table.insert(rows, { key = "c_actions", words = "More: checks and decisions", group = "MORE", convo = true })
	return rows
end

-- A row picked: the exchange to play (X.lines, X.act, X.ends, X.resist) or a
-- page change (X.page, no lines). c as for Convo.rows.
function Convo.pick(who: string, key: string, c: any): any
	local P = person(who, c)
	local X = exchange(P)
	if key == "c_actions" or key == "c_talk" then
		P.page = if key == "c_actions" then "actions" else "talk"
		X.page = P.page
		return X
	end
	P.asked[key] = (P.asked[key] or 0) + 1
	local before_s, before_t = P.stress, P.trust
	if string.sub(key, 1, 4) == "c_p_" then
		Convo.profile_answer(P, string.sub(key, 5), X)
	elseif c.scene ~= nil and T[key] == nil or (c.scene ~= nil and string.sub(key, 1, 2) == "s_") then
		local m = SCENE_SAY[key]
		if key == "s_thank" then
			m = "wait_over_there"
			for _, r in c.scene do
				if r.key == key and string.find(r.words, "go", 1, true) then
					m = "thank_witness"
				end
			end
		end
		if m ~= nil then
			X.me(m)
		end
		X.act = key -- talk.luau: the scene's own row, as before
		X.scene = true
	else
		answer(P, key, X)
	end
	-- the page goes back to talking once something was said
	if #X.lines > 0 then
		P.page = "talk"
	end
	P.follow = X.follow
	if P.stress ~= before_s or P.trust ~= before_t then
		log(string.format("%s: %s -> stress %d, trust %d", label(P), key, P.stress, P.trust))
	end
	return X
end

-- A ticket written (the offence picked): what they say to it.
function Convo.fined(who: string): any
	local P = persons[who]
	if P == nil then
		return nil
	end
	local X = exchange(P)
	X.them("ticket", if P.mood == "hostile" or P.mood == "annoyed" then 1 elseif P.trust >= 6 then 3 else 2)
	return X
end

-- What you see on them, for the talk screen's tag: {{text, warn}}.
function Convo.notes(who: string): { any }
	local P = persons[who]
	local out = {}
	if P == nil then
		return out
	end
	local s = P.stress
	local mood = if P.mood == "drunk" and P.signs then "Drunk"
		elseif s >= 9 then "On edge" elseif s >= 7 then "Agitated" elseif s >= 5 then "Nervous"
		elseif P.mood == "scared" then "Shaken" elseif s <= 2 then "Relaxed" else "Calm"
	table.insert(out, { text = mood, warn = s >= 7 })
	if P.trust >= 7 then
		table.insert(out, { text = "Cooperative" })
	elseif P.trust <= 2 then
		table.insert(out, { text = "Uncooperative", warn = true })
	end
	if P.admitted.drink then
		table.insert(out, { text = "Admits drinking", warn = true })
	end
	if any_lie(P) and P.evasive then
		table.insert(out, { text = "Evasive", warn = true })
	end
	return out
end

-- Whether a person is someone you talk to now (for the log).
-- Their voice folder (m1.., f1..): the one their talk uses, picked now if they
-- haven't spoken yet (of `prefer` when one of their own voices is in it). `tag`
-- given: that voice is theirs from here on (a person a call made for one of its voices).
function Convo.voice_of(who: string, male: boolean, tag: string?, prefer: { [string]: boolean }?): string
	if tag ~= nil then
		voices_of[who] = tag
	end
	local v = voices_of[who]
	if v == nil then
		v = voice_for(who, male, math.random(1000), prefer)
		voices_of[who] = v
	end
	return v
end

-- One of a person's recorded conversation lines for a moment, in their voice (a call's
-- victim answering "Are you hurt?" with the sheet's hurt_yes, devboard "Deeper talk",
-- 2026-12-15): its words and file, the words exactly as recorded; nil when their voice
-- has no recording of it.
function Convo.moment_line(who: string, male: boolean, moment: string): (string?, string?)
	local v = Convo.voice_of(who, male)
	local set = voice_set({ voice = v })
	local name = recorded_name(set, moment)
	if name == nil then
		return nil, nil
	end
	local cnt = count_of("npc", name)
	if cnt == 0 then
		return nil, nil
	end
	local text, kk = wording("npc", name, math.random(pick_of(set, name, cnt)))
	if text == nil then
		return nil, nil
	end
	return text, string.format("npcs/%s/%s_%s_%02d.opus", v, v, name, kk)
end

-- Whether a recorded voice sounds like a man (true) or a woman (false).
function Convo.voice_sounds(tag: string, male: boolean): boolean
	return sounds_like(tag, male)
end

-- Give a person a recorded voice as their game voice too (a call's person whose own
-- voice did not record that call's lines), so the game's lines and ours are one voice.
-- The folder is theirs from here on either way; the log says what the game reads after.
function Convo.give_voice(who: string, tag: string): boolean
	voices_of[who] = tag
	local P = persons[who]
	if P ~= nil then
		P.voice = tag
	end
	local name = VoicePrint.name(tag)
	if name == nil or ctx == nil or ctx.call == nil then
		return false
	end
	local okc, ok = pcall(ctx.call, "AUDIO::SET_AMBIENT_VOICE_NAME", "h,u32->", who, name)
	local read, how = game_voices(who)
	local took = false
	for _, t in read or {} do
		took = took or t == tag
	end
	log(string.format("voice %s given (%s); the game now reads %s: %s", tag, if okc and ok then "set" else "refused",
		if read == nil then "unread" elseif #read == 0 then "none recorded" else table.concat(read, " "), how))
	return took
end

function Convo.known(who: string): boolean
	return persons[who] ~= nil
end

-- Gone for good (let go, booked): forgotten.
function Convo.forget(who: string)
	persons[who] = nil
	profiles[who] = nil
	roles[who] = nil
	voices_of[who] = nil
end

-- police.call_person {person, role}: a scene's people (scene.luau).
function Convo.role(who: string, role: string?)
	roles[who] = role
	local P = persons[who]
	if P ~= nil then
		P.role = role
	end
end

-- Callouts' own topics ------------------------------------------------------------------
--
-- Convo.profile(person, profile) gives someone their own topics and facts
-- (nil clears them). profile:
--   role   "witness" | "victim" | "suspect" | "caller" (their greeting, their label)
--   name   shown over their words instead of "Witness" (nil: their ID's name once seen)
--   mood   "calm" | "annoyed" | "nervous" | "hostile" | "scared" | "drunk" (nil: rolled)
--   temper "straight" | "slick" | "hothead" | "quiet" | "talker" (nil: rolled)
--   topics { {
--     key     its own name (a pick is sent as police.convo_said {person, topic = key, truth})
--     row     the list's words ("What did you see?")
--     group   the chip: "ASK" (default), "SAY", "CHECK", "ORDER", "DECIDE"
--     say     one of your recorded moments (voice_lines.luau, e.g. "ask_saw"; words
--             that aren't a moment are said as they are), or
--     line    your own words (a subtitle without a recording)
--     reply   one of their recorded moments (e.g. "saw_some"; or words, as say), or
--     answer  their words: a string, or a list (the next one each time it's asked)
--     lie     their words while they lie (temper, stress and trust decide; pressing
--             with "I'm not buying that" can turn it into the answer)
--     after   another topic's key: offered only once that one was answered
--     calm    true: they only answer truly once their stress is under 6
--     again   true: offered again after it was answered
--     act     one of talk.luau's actions to do after the answer ("id", "frisk", "let_go", ...)
--     ends    true: the talk ends after it
--   } }
-- The topics come first on their talk page; a scene's own rows still show after them.
function Convo.profile(who: string, prof: any)
	if prof == nil then
		profiles[who] = nil
		return
	end
	profiles[who] = prof
	if type(prof.role) == "string" then
		Convo.role(who, prof.role)
	end
	local P = persons[who]
	if P ~= nil then
		if type(prof.mood) == "string" and STRESS0[prof.mood] ~= nil then
			P.mood = prof.mood
		end
		if type(prof.temper) == "string" and LIE_BASE[prof.temper] ~= nil then
			P.temper = prof.temper
		end
	end
	log(string.format("a profile with %d topic(s) for someone (%s)", #(prof.topics or {}), tostring(prof.role)))
end

function Convo.topic_shown(P: any, t: any): boolean
	if type(t) ~= "table" or type(t.key) ~= "string" or type(t.row) ~= "string" then
		return false
	end
	local key = "c_p_" .. t.key
	if (P.asked[key] or 0) > 0 and not t.again then
		return false
	end
	if type(t.after) == "string" and (P.asked["c_p_" .. t.after] or 0) == 0 then
		return false
	end
	return true
end

function Convo.profile_answer(P: any, key: string, X: any)
	local prof = profiles[P.who]
	local t: any = nil
	for _, q in (if prof ~= nil then prof.topics or {} else {}) do
		if q.key == key then
			t = q
		end
	end
	if t == nil then
		return
	end
	-- say / reply: a moment on the sheet, else taken as the words themselves
	if type(t.say) == "string" then
		if count_of(me_set, t.say) > 0 then
			X.me(t.say)
		else
			X.own("me", t.say)
		end
	elseif type(t.line) == "string" then
		X.own("me", t.line)
	end
	local truth = true
	if type(t.lie) == "string" and (lies(P, "p_" .. key) or (t.calm and P.stress >= 6)) then
		truth = false
		lie(P, "p_" .. key)
		X.own("them", t.lie)
		X.follow_up("c_press")
	elseif type(t.reply) == "string" then
		if count_of("npc", t.reply) > 0 then
			X.them(t.reply)
		else
			X.own("them", t.reply)
		end
	elseif type(t.answer) == "string" then
		X.own("them", t.answer)
	elseif type(t.answer) == "table" and #t.answer > 0 then
		local n = (P.asked["c_p_" .. key] - 1) % #t.answer + 1
		X.own("them", tostring(t.answer[n]))
	end
	if truth then
		P.lied["p_" .. key] = nil
	end
	emit("police.convo_said", { person = to_hex(P.who), topic = key, truth = truth })
	if type(t.act) == "string" then
		X.act = t.act
	end
	if t.ends then
		X.ends = true
	end
end

return Convo
