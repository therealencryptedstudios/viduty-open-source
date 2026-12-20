-- viDuty: police radio (require("viduty/radio")). Three voices:
--   you        lines in the game's own police voice (shouts at a driver, your
--              calls on the radio), through the game's speech native;
--   dispatch   our own lines (lib/viduty/radio/<voice>/<name>.opus: a few dispatchers,
--              one per shift, made by
--              tools/radio/make_lines.py), played with vise.audio.play one
--              after another, so a line can be put together from parts
--              ("... copy your traffic stop on", "a 2019 Bravado Buffalo", "plate",
--              "three", "kilo", ...);
--   the game's dispatcher   its own call-outs of a vehicle or a person (the
--              law reports you hear when you are wanted).
--
-- The game's speech native takes a record. Read from the 1.0.2.1 exe: the
-- line's name hash at +0x10, the voice's at +0x14, the take at +0x18 (0: any),
-- the name hash of a speech setting at +0x1C: "force" makes the line play for
-- sure (without it the game leaves it to chance: 1 of 3 played, live), and
-- "force_frontend" also plays it in your ears, not from a place.
-- The rest is set to what the game itself starts a speech request with:
-- +0x24 = 4 (how audible: its default), +0x3C and +0x44 = 2 (not set),
-- +0x45 and +0x46 = 1. Lines and voices: gta6-runtime-hashes, police_speech.
-- voices: the dispatchers (a folder of clips each); shared: the radio noises; [voice][clip]: milliseconds.
local Lengths: any = require("viduty/radio_lines")
local Prof = require("viduty/prof")
-- The Dispatch calls' own lines (new calls, on scene, Code 4), made apart from the list above
-- (tools/night/callouts/make_call_lines.py): added to it, clip by clip.
do
	local ok, more: any = pcall(require, "viduty/radio_lines_calls")
	if ok and type(more) == "table" then
		Lengths.variants = Lengths.variants or {}
		for name, n in more.variants or {} do
			Lengths.variants[name] = n
		end
		for _, voice in Lengths.voices or {} do
			if type(more[voice]) == "table" and type(Lengths[voice]) == "table" then
				for clip, ms in more[voice] do
					Lengths[voice][clip] = ms
				end
			end
		end
	end
end
-- Model hash (16 hex digits) -> { clip name after "car_", words to show }.
local Cars: { [string]: { string } } = require("viduty/radio_cars")

local Radio = {}

local GAP_TICKS = 120 -- no line of yours sooner than this after the last one (2 to 4 s)

-- Your voice (the one with every line below). You are the only unit.
local VOICE = "0063_l_m_m_dispatch_white_urban_01"

-- What happened -> your lines to pick one from.
local LINES: { [string]: { string } } = {
	pull_over = { "STOP_THE_VEHICLE_HIGH", "PULL_OVER" },
	chase_start = { "I_HAVE_VISUAL", "SUDDEN_VISUAL" },
	chase = { "STOP_THE_VEHICLE_HIGH", "JUST_STOP_HIGH", "I_HAVE_VISUAL", "SUSPECT_WENT_THAT_WAY" },
	lost = { "LOST_VISUAL", "NO_VISUAL" },
	caught = { "NOWHERE_TO_GO" },
	foot = { "FOOT_CHASE", "STOP_RUNNING_CHASE" },
	fight = { "BACK_UP" },
	arrest = { "DISPATCH_ARREST" },
	ticket = { "MOVE_ALONG" },
	backup = { "BACK_UP" },
	-- police_traffic: a high-risk stop's commands, a car search, a breath test.
	hr_start = { "INITIATE_CONTACT_WITH_SUSPECT_HIGH_WANTED", "INITIATE_CONTACT_WITH_SUSPECT_ARMED", "DONT_MOVE_HIGH" },
	hr_engine = { "DONT_MOVE_HIGH", "TALKDOWN_HIGH", "JUST_STOP_HIGH" },
	hr_keys = { "SHOW_ME_YOUR_HANDS_COMBAT", "TALKDOWN_HIGH", "DONT_MOVE_HIGH" },
	hr_out = { "GET_OUT", "TALKDOWN_HIGH" },
	hr_hands = { "SHOW_ME_YOUR_HANDS_COMBAT", "DONT_MOVE_HIGH", "TALKDOWN_HIGH" },
	hr_walk = { "TALKDOWN", "GENERIC_HIGH_FOLLOWUP", "TALKDOWN_HIGH" },
	hr_kneel = { "GET_DOWN_HIGH", "GET_ON_THE_GROUND_COMBAT", "STAY_DOWN" },
	hr_again = { "FINAL_WARNING", "GENERIC_HIGH_FOLLOWUP", "TALKDOWN_ESCALATED" },
	hr_weapon = { "DROP_THE_WEAPON_HIGH", "WEAPON_DRAWN_CALLOUT", "DROP_THE_WEAPON_SNAP" },
	search = { "SEARCHING_RIFF" },
	found = { "SEARCHING_CHECK_THAT_OUT" },
	calm = { "CALM_CIVILIAN", "TALKDOWN_LOW" },
}
-- Shouted at them (from your character); the rest is you on the radio (in your ears).
local OWN: { [string]: boolean } = { pull_over = true, chase = true, caught = true, foot = true, ticket = true,
	hr_start = true, hr_engine = true, hr_keys = true, hr_out = true, hr_hands = true, hr_walk = true, hr_kneel = true,
	hr_again = true, hr_weapon = true, search = true, found = true, calm = true }
-- These don't wait for the gap.
local URGENT: { [string]: boolean } = { chase_start = true, lost = true, caught = true, arrest = true,
	hr_start = true, hr_engine = true, hr_keys = true, hr_out = true, hr_hands = true, hr_walk = true, hr_kneel = true,
	hr_again = true, hr_weapon = true, found = true }

-- The dispatcher's own lines.
local DIR = "lib/viduty/radio/"
local GAP_MS = 90 -- after a part, before the next: the system starts a sound a little late
local AFTER_YOU_MS = 2500 -- the dispatcher answers once your own line is out
local QUEUE_MAX = 40 -- parts waiting; a new line is dropped past this
local SAME_AGAIN_S = 15 -- the same line isn't said twice within this
-- Tones of the car's own kit (lib/viduty/radio/<name>.opus, made by tools/radio/make_tones.sh): milliseconds.
local TONES: { [string]: number } = { reader_hit = 300, reader_alert = 450 }
-- The car pursuits' own lines (which way they head, a search, found again, a crash, giving up),
-- made apart from the list above (tools/night/traffic/make_pursuit_lines.py): added to it, clip by clip.
do
	local ok, more: any = pcall(require, "viduty/radio_lines_pursuit")
	if ok and type(more) == "table" then
		Lengths.variants = Lengths.variants or {}
		for name, n in more.variants or {} do
			Lengths.variants[name] = n
		end
		for _, voice in Lengths.voices or {} do
			if type(more[voice]) == "table" and type(Lengths[voice]) == "table" then
				for clip, ms in more[voice] do
					Lengths[voice][clip] = ms
				end
			end
		end
	end
end
-- A call's title (dispatch) -> the line that sends you to it.
local CALLS: { [string]: string } = { ["Wanted person"] = "call_wanted", Shoplifter = "call_shoplifter",
	Disturbance = "call_disturbance", ["Drunk in public"] = "call_drunk",
	["Shots fired"] = "call_shots", ["Officer needs help"] = "call_officer" }
CALLS["Robbery in progress"] = "call_robbery"
CALLS["Domestic disturbance"] = "call_domestic"
CALLS["Street fight"] = "call_fight"
CALLS["Suspicious person"] = "call_suspicious"
CALLS["Hit and run"] = "call_hitrun"
CALLS["DUI crash"] = "call_dui"
CALLS["Car break-in"] = "call_breakin"
CALLS["Stolen car"] = "call_stolen"

-- who / words: when it plays, police.radio_said {who, clips} tells the screen what's said.
type Item = { clip: string?, voice: string?, ms: number, run: (() -> ())?, who: string?, words: { string }? }

function Radio.new(call: (string, string, ...any) -> (boolean, any, any, any), log: (string) -> (), vise: any, player_ped: () -> string?)
	local ticks = 0
	local last = -GAP_TICKS
	local picks = 0 -- own counter for picking a line: math.random stays the caller's

	local function say(what: string, _about: string?)
		local lines = LINES[what]
		local me = player_ped()
		if lines == nil or me == nil or (ticks - last < GAP_TICKS and not URGENT[what]) then
			return
		end
		last = ticks
		local settings = vise.joaat(if OWN[what] then "speech_params_force" else "speech_params_force_frontend")
		-- The game refuses some lines (live: by the line, not the voice or who listens): try up
		-- to three from the list, starting anywhere, so something is said.
		picks += 1
		local refused = {}
		for n = 0, math.min(#lines, 3) - 1 do
			local line = lines[(picks + n) % #lines + 1]
			local record = buffer.create(96)
			buffer.writeu32(record, 0x10, vise.joaat(string.lower(line)))
			buffer.writeu32(record, 0x14, vise.joaat(VOICE))
			buffer.writeu32(record, 0x1C, settings)
			buffer.writeu32(record, 0x24, 4)
			buffer.writeu8(record, 0x3C, 2)
			buffer.writeu8(record, 0x44, 2)
			buffer.writeu8(record, 0x45, 1)
			buffer.writeu8(record, 0x46, 1)
			local ok, played = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,buf->b", me, record)
			if ok and played then
				log(string.format("radio: %s -> %s: played%s", what, line,
					if #refused > 0 then " (refused: " .. table.concat(refused, ", ") .. ")" else ""))
				return
			end
			table.insert(refused, line)
		end
		log(string.format("radio: %s: nothing played (refused: %s)", what, table.concat(refused, ", ")))
	end

	-- Our own dispatcher. vise.audio.play starts one clip and a second call replaces the
	-- first, so the parts wait their turn here, each for as long as it plays.
	local can_play = type(vise.audio) == "table" and type(vise.timer) == "table"
	local queue: { Item } = {}
	local playing = false
	local due: { () -> () } = {} -- to run in the next tick: they call natives
	local missing: { [string]: boolean } = {}
	local now_s = 0
	local said_at: { [string]: number } = {}
	if can_play then
		pcall(vise.timer.every, 1000, function()
			now_s += 1
		end)
	end

	-- The dispatcher on this shift: one of the voices, the same one until you next go on duty.
	local voices: { string } = Lengths.voices
	local voice: string = voices[1]
	do
		local ok, kept = pcall(vise.storage.get, "radio_voice")
		if ok and type(kept) == "string" and Lengths[kept] ~= nil and table.find(voices, kept) ~= nil then
			voice = kept
		end
	end
	local function new_dispatcher()
		if #voices < 2 then
			return
		end
		-- By the moment you went on duty, and never the one you just had.
		local n = (ticks + now_s) % #voices + 1
		if voices[n] == voice then
			n = n % #voices + 1
		end
		voice = voices[n]
		pcall(vise.storage.set, "radio_voice", voice)
		log("radio: your dispatcher this shift: " .. voice)
	end

	local function next_item()
		local item = table.remove(queue, 1)
		if item == nil then
			playing = false
			return
		end
		playing = true
		local wait = item.ms
		if item.clip ~= nil then
			local t_clip = Prof.now()
			local ok, played = pcall(vise.audio.play, DIR .. (if item.voice ~= nil then item.voice .. "/" else "") .. item.clip .. ".opus")
			Prof.span("radio clip start", t_clip) -- (2026-12-19: is starting a clip what spikes?)
			if not (ok and played) then
				wait = 0
				if not missing[item.clip] then
					missing[item.clip] = true
					log("radio: no sound file for '" .. item.clip .. "'")
				end
			end
		end
		if item.run ~= nil then
			table.insert(due, item.run)
		end
		if item.words ~= nil and #item.words > 0 then
			vise.events.emit("police.radio_said", { who = item.who or "dispatch", clips = item.words })
		end
		if not pcall(vise.timer.after, math.max(wait, 1), next_item) then
			playing = false
			table.clear(queue)
		end
	end

	-- A line has a few wordings (<name>, <name>_2, ...): another one each time, never the one
	-- said last. By the moment, not math.random: that stays the caller's.
	local wordings: { [string]: number } = Lengths.variants or {}
	local last_wording: { [string]: number } = {}
	local varied = 0
	local function vary(clip: string): string
		local n = wordings[clip]
		if n == nil or n < 2 then
			return clip
		end
		varied += 1
		local k = (ticks + now_s + varied) % n + 1
		if k == last_wording[clip] then
			k = k % n + 1
		end
		last_wording[clip] = k
		return if k == 1 then clip else clip .. "_" .. k
	end

	-- A line from the dispatcher: `clips` one after another, between the radio's key-up tone
	-- and the hiss when they let go. It starts `wait_ms` from now (your own line goes first);
	-- `after` runs once it is out (in a tick: it may call natives).
	local function dispatch(clips: { string }, wait_ms: number?, after: (() -> ())?)
		local key = table.concat(clips, " ")
		local again = said_at[key] ~= nil and now_s - said_at[key] < SAME_AGAIN_S
		if not can_play or again or #queue > QUEUE_MAX then
			if after ~= nil then
				table.insert(due, after)
			end
			return
		end
		said_at[key] = now_s
		if wait_ms ~= nil and wait_ms > 0 then
			table.insert(queue, { ms = wait_ms })
		end
		local said = {}
		table.insert(queue, { clip = "open", ms = (Lengths.shared.open or 0) + GAP_MS, who = "dispatch", words = said })
		for _, clip in clips do
			local name = vary(clip)
			local ms = Lengths[voice][name]
			if ms ~= nil then
				table.insert(queue, { clip = name, voice = voice, ms = ms + GAP_MS })
				table.insert(said, name)
			end
		end
		table.insert(queue, { clip = "close", ms = (Lengths.shared.close or 0) + 250, run = after })
		log("radio: dispatcher (" .. voice .. "): " .. table.concat(said, " "))
		if not playing then
			next_item()
		end
	end

	-- What a vehicle is, from its model: the clip that names it ("a 2019 Bravado Buffalo") and
	-- the words to show, or nil for a model the table doesn't have. Kept by handle: a car that
	-- got away may be gone when the dispatcher describes it.
	local known: { [string]: { string } | false } = {}
	local function car_of(car: string?): (string?, string?)
		if car == nil then
			return nil, nil
		end
		local entry = known[car]
		if entry == nil then
			local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", car)
			entry = if ok and type(model) == "string" then Cars[string.upper(string.sub(model, 3))] or false else false
			known[car] = entry
		end
		if entry then
			return "car_" .. entry[1], entry[2]
		end
		return nil, nil
	end
	local function describe(car: string?): string?
		local _, words = car_of(car)
		return words
	end

	-- A traffic stop: the dispatcher reads back the vehicle and its plate, letter by letter.
	local function stop(car: string?, plate_text: string)
		local clip = car_of(car)
		local clips = if clip ~= nil then { "stop_on", clip, "plate" } else { "stop_plain", "plate" }
		for ch in string.gmatch(string.lower(plate_text), "%w") do
			table.insert(clips, ch)
		end
		dispatch(clips, AFTER_YOU_MS)
	end

	-- A plate check: what the plate returns on, and whether it is stolen.
	local function plate(car: string?, stolen: boolean, after: (() -> ())?)
		local clip = car_of(car)
		local clips = if clip ~= nil then { "ret_on", clip } else { "ret_plain" }
		table.insert(clips, if stolen then "ret_stolen" else "ret_clean")
		dispatch(clips, 0, after)
	end

	-- A car runs: all units are told what you are chasing.
	local function pursuit(car: string?, after: (() -> ())?)
		local clip = car_of(car)
		dispatch(if clip ~= nil then { "pursuit_on", clip, "pursuit_air" } else { "pursuit_plain", "pursuit_air" }, AFTER_YOU_MS, after)
	end

	local chases = 0
	-- A chase goes on: mostly your shouts, every third time the dispatcher.
	local function chase(about: string?)
		chases += 1
		if can_play and chases % 3 == 0 then
			dispatch({ "update" }, 0)
		else
			say("chase", about)
		end
	end

	vise.events.on("police.arrested", function(_p: any)
		say("arrest")
		dispatch({ "custody" }, AFTER_YOU_MS + 500)
	end)
	vise.events.on("police.booked", function(_p: any)
		dispatch({ "booked" }, 0)
	end)
	vise.events.on("police.ticket", function(_p: any)
		say("ticket")
		dispatch({ "citation" }, AFTER_YOU_MS)
	end)
	vise.events.on("police.escaped", function(p: any)
		say("lost")
		-- A car that got away: all units get its description.
		local clip = car_of(if type(p) == "table" and type(p.car) == "string" then p.car else nil)
		dispatch(if clip ~= nil then { "lost_on", clip } else { "lost" }, AFTER_YOU_MS)
	end)
	vise.events.on("police.resist", function(p: any)
		if type(p) == "table" and p.how == "flee" then
			say("foot")
			dispatch({ "foot" }, AFTER_YOU_MS)
		else
			say("fight")
			dispatch({ "caution" }, AFTER_YOU_MS)
		end
	end)
	-- Other parts' lines (lib/viduty/backup.luau): `say` one of yours (LINES), then
	-- `line` from the dispatcher; or `lines`, several of the dispatcher's clips in
	-- one go (lib/viduty/computer.luau's plate run: { "ret_on", "car_buffalo", "ret_clean" }).
	vise.events.on("police.radio", function(p: any)
		if type(p) ~= "table" then
			return
		end
		if type(p.say) == "string" then
			say(p.say)
		end
		-- A tone by itself (the plate reader's beep): no key-up, in its turn like any line.
		if type(p.tone) == "string" and TONES[p.tone] ~= nil and can_play and #queue <= QUEUE_MAX then
			table.insert(queue, { clip = p.tone, ms = TONES[p.tone] + 60 })
			if not playing then
				next_item()
			end
		end
		if type(p.line) == "string" then
			dispatch({ p.line }, if type(p.say) == "string" then AFTER_YOU_MS else 0)
		end
		-- Several clips as one line (lib/viduty/scene.luau: a lookout, "bolo", "car_<name>", "bolo_end").
		if type(p.lines) == "table" then
			local clips: { string } = {}
			for _, c in p.lines do
				if type(c) == "string" then
					table.insert(clips, c)
				end
			end
			if #clips > 0 then
				dispatch(clips, if type(p.say) == "string" then AFTER_YOU_MS else 0)
			end
		end
	end)
	vise.events.on("police.call", function(p: any)
		dispatch({ (type(p) == "table" and CALLS[p.title]) or "new_call" }, 0)
	end)
	-- Going on and off duty. The first word of it after a load is the state as it
	-- already was, not a change.
	local on_duty: boolean? = nil
	vise.events.on("police.duty", function(p: any)
		local on = type(p) == "table" and p.on == true
		if on_duty ~= nil and on ~= on_duty then
			if on then
				new_dispatcher()
			end
			dispatch({ if on then "duty_on" else "duty_off" }, 1500)
		end
		on_duty = on
	end)

	-- The game's dispatcher: its own call-outs (the law reports, as when you are wanted) of a
	-- suspect's vehicle, a vehicle and its street, a person.
	-- crime: the game's name for what they did (crime_theft_vehicle, crime_robbery, crime_assault);
	-- nil: nothing true to call out, so nothing is said.
	local function report(kind: string, car: string?, person: string?, crime: string?)
		if crime == nil or person == nil then
			return
		end
		-- The game has a switch for its reports; on before each one (it may be off when you are not wanted).
		call("AUDIO::_SET_IS_POLICE_REPORTING_ENABLED", "b->", true)
		-- The game's own scripts send a crime report first and the vehicle or person after it; the
		-- vehicle alone was accepted but never spoken (live). Crime names its scripts use:
		-- crime_theft_vehicle, crime_robbery.
		local crime_ok, crime_queued = call("AUDIO::_QUEUE_LAW_REPORT_CRIME", "u32,h->b", vise.joaat(crime), person)
		local ok, queued = false, nil
		if kind == "vehicle" and car ~= nil and person ~= nil then
			ok, queued = call("AUDIO::_QUEUE_LAW_REPORT_SUSPECT_VEHICLE", "h,h->b", car, person)
		elseif kind == "street" and car ~= nil and person ~= nil then
			ok, queued = call("AUDIO::_QUEUE_LAW_REPORT_VEHICLE_ON_STREET", "h,h,u32->b", car, person, 0)
		elseif kind == "person" and person ~= nil then
			ok, queued = call("AUDIO::_QUEUE_LAW_REPORT_PED", "h,b->b", person, true)
		end
		log(string.format("radio: the game's dispatcher (%s, %s): crime %s, then %s", kind, crime,
			if crime_ok then "queued " .. tostring(crime_queued) else "call failed", if ok then "queued " .. tostring(queued) else "the call failed"))
	end

	-- The city's radio traffic, for lib/viduty/world.luau. Lines of its own
	-- (lib/viduty/radio/<voice>/ch_*.opus and w_*.opus, their lengths in
	-- lib/viduty/world_lines.luau), from this shift's dispatcher and from other
	-- units, each in one of the other voices for the shift.
	--   police.chatter {parts = {{who, clips}}}: units and Dispatch about things
	--     elsewhere; who = "dispatch" or a unit's sign. It starts only when the
	--     radio is quiet and goes a clip at a time, giving way to anything else:
	--     a line to you never waits behind more than one clip of it.
	--   police.world_line {clips, say?}: the dispatcher to you (as police.radio).
	-- A clip "car_of:<car as hex>" names that car (radio_cars), as a stop does.
	local world_ok, World = pcall(function()
		return require("viduty/world_lines")
	end)
	if not world_ok or type(World) ~= "table" then
		World = {}
	end
	local function world_ms(v: string, clip: string): number?
		local own = (World :: any)[v]
		local ms = if type(own) == "table" then own[clip] else nil
		if ms == nil and type(Lengths[v]) == "table" then
			ms = Lengths[v][clip]
		end
		return ms
	end
	local world_wordings: { [string]: number } = (World :: any).variants or {}
	local world_last: { [string]: number } = {}
	local function world_vary(clip: string): string
		local n = world_wordings[clip]
		if n == nil or n < 2 then
			return vary(clip)
		end
		varied += 1
		local k = (ticks + now_s + varied) % n + 1
		if k == world_last[clip] then
			k = k % n + 1
		end
		world_last[clip] = k
		return if k == 1 then clip else clip .. "_" .. k
	end
	-- A unit's voice this shift: any but the dispatcher's, by its call sign.
	local function unit_voice(sign: string): string
		local others = {}
		for _, v in voices do
			if v ~= voice then
				table.insert(others, v)
			end
		end
		if #others == 0 then
			return voice
		end
		local h = #voice
		for i = 1, #sign do
			h = (h * 31 + string.byte(sign, i)) % 1000
		end
		return others[h % #others + 1]
	end
	local function hex_handle(s: string): string
		return (string.gsub(s, "%x%x", function(h)
			return string.char(tonumber(h, 16) :: number)
		end))
	end
	local function items_for(v: string, clips: { string }, said: { string }, who: string?): { Item }
		local out: { Item } = { { clip = "open", ms = (Lengths.shared.open or 0) + GAP_MS, who = who or "dispatch", words = said } }
		for _, clip in clips do
			local name: string?
			if string.sub(clip, 1, 7) == "car_of:" then
				name = (car_of(hex_handle(string.sub(clip, 8))))
			else
				name = world_vary(clip)
			end
			local ms = if name ~= nil then world_ms(v, name) else nil
			if name ~= nil and ms ~= nil then
				table.insert(out, { clip = name, voice = v, ms = ms + GAP_MS })
				table.insert(said, name)
			end
		end
		table.insert(out, { clip = "close", ms = (Lengths.shared.close or 0) + 250 })
		return out
	end
	local chat: { Item }? = nil
	local function chat_next()
		local c = chat
		if c == nil then
			return
		end
		if playing or #queue > 0 then
			chat = nil
			log("radio: chatter gave way")
			return
		end
		local item = table.remove(c, 1)
		if item == nil then
			chat = nil
			return
		end
		table.insert(queue, item)
		next_item()
		if not pcall(vise.timer.after, item.ms + 20, chat_next) then
			chat = nil
		end
	end
	local local_on: (string, (any) -> ()) -> () = vise.events.on_local or vise.events.on
	-- Only the living world (a part of the mod) sends it: no VISE subscription.
	local_on("police.chatter", function(p: any)
		if not can_play or type(p) ~= "table" or type(p.parts) ~= "table" then
			return
		end
		if chat ~= nil or playing or #queue > 0 then
			log("radio: chatter skipped: the radio is in use")
			return
		end
		local items: { Item } = {}
		local said = {}
		for _, part in p.parts do
			if type(part) == "table" and type(part.clips) == "table" then
				local v = if part.who == "dispatch" then voice else unit_voice(tostring(part.who))
				local words = {}
				for _, it in items_for(v, part.clips, words, tostring(part.who)) do
					table.insert(items, it)
				end
				table.insert(items, { ms = 450 }) -- between two speakers
				table.insert(said, v .. ": " .. table.concat(words, " "))
			end
		end
		chat = items
		log("radio: chatter: " .. table.concat(said, " / "))
		chat_next()
	end)
	-- Only the living world (a part of the mod) sends it: no VISE subscription.
	local_on("police.world_line", function(p: any)
		if type(p) ~= "table" or type(p.clips) ~= "table" then
			return
		end
		if type(p.say) == "string" then
			say(p.say)
		end
		if not can_play or #queue > QUEUE_MAX then
			return
		end
		if type(p.say) == "string" then
			table.insert(queue, { ms = AFTER_YOU_MS })
		end
		local said = {}
		for _, it in items_for(voice, p.clips, said) do
			table.insert(queue, it)
		end
		log("radio: dispatcher (" .. voice .. "): " .. table.concat(said, " "))
		if not playing then
			next_item()
		end
	end)

	return { say = say, chase = chase, after_you = AFTER_YOU_MS, dispatch = dispatch, stop = stop, plate = plate,
		pursuit = pursuit, describe = describe, report = report, tick = function()
		ticks += 1
		if #due > 0 then
			local run = due
			due = {}
			for _, fn in run do
				fn()
			end
		end
	end }
end

return Radio
