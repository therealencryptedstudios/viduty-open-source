-- viDuty: a traffic stop beyond the licence and plate (require("viduty/roadside");
-- Roadside.new(ctx)), for traffic.luau: who the driver is (their mood, what
-- they say, how they drove), a breath test, searching the car, and a driver
-- let go on foot walking back to their car. It keeps what it learned about
-- each driver after the stop itself ends (they got out).
--
-- The breath test takes its time: you hold the breathalyser out, they blow
-- (how tells you something), it beeps, and the reading comes up as a card
-- against the limit. Some drunk drivers say no the first time.
--
-- The search is done by you, round the car: the driver's door (front
-- seats), the passenger door (glovebox), a rear door (back seats) and the
-- back (boot), one after another. Stand at the door for a second (or press
-- the "Search: ..." prompt there) and it opens, the search of that part takes
-- SEARCH_POLLS, each find shows as it's found, and the driver reacts (a word,
-- or they run). Meanwhile the driver waits at the back of their car (ctx.wait), their
-- engine off; one who gets back in is told out again (police_duty).
-- Live 2026-12-11 02:3x the first build's prompt at the driver's door got no
-- press (the driver stood on it with their own Interact prompt) and the
-- driver got back in the car: hence standing there, and the wait. With consent, or
-- without it when you have cause: a failed breath test, a car reported
-- stolen (the plate run said so), alcohol you noticed, charges already on
-- them (a frisk find, a warrant, a suspended licence, car theft), or a run
-- from you. Finds become charges (police.charge, through ctx.charge), so the
-- booking sheet carries them as it does a frisk's.
--
-- Natives: TASK::TASK_ENTER_VEHICLE "h,h,i32,i32,f32,i32->" (as police_arrest,
-- live), TASK::TASK_VEHICLE_DRIVE_WANDER through ctx.drive_on, the world
-- prompts (prompts.luau, live). New on 2026-12-11, traced (calltrace depth 4:
-- the native lock only) and their cells read from the handlers:
-- VEHICLE::SET_VEHICLE_DOOR_OPEN "h,i32,b,b->" (door, loose, at once),
-- VEHICLE::SET_VEHICLE_DOOR_SHUT "h,i32,b->", VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO
-- "h,i32->f32" (read back into the log). Doors as in GTA V: 0 driver's,
-- 1 passenger's, 2 rear left, 5 boot. PLAYER_ANIMS (off until seen in an AFK
-- run): TASK::TASK_START_SCENARIO_IN_PLACE_HASH "h,u32,i32,b,u32,f32,b->" on
-- you while you search or hold the breathalyser out.
local Prompts = require("viduty/prompts")

local Roadside = {}

Roadside.LIMIT = 0.08 -- the legal limit (blood alcohol, g/100 ml)
local DRUNK_ONE_IN = 7 -- over the limit
local CHECKPOINT_DRUNK_ONE_IN = 4 -- over the limit, at a DUI checkpoint (checkpoint.luau)
local DRINK_ONE_IN = 6 -- of the rest: had a drink, under it
local HIDING_ONE_IN = 10 -- a car with nothing else against it that hides something
local CONSENT_CLEAN, CONSENT_HIDING = 0.8, 0.25 -- they say yes to a search
local BACK_M = 40.0 -- let go this near their car: they walk back and drive off
local BACK_POLLS = 40 -- polls to get in; then they're left be
local ENTER_WARP_MS, ENTER_SPEED, DRIVER_SEAT = 20000, 1.0, -1
local KEEP = 12 -- drivers remembered
local TEST_REFUSE_ONE_IN = 3 -- of the drunk: say no to the breath test once
local BLOW_POLLS, BEEP_POLLS = 4, 5 -- the breath test: 2 s until they blow, 2.5 s more until it beeps
-- Field sobriety tests (devboard, 2026-12-15), on foot: follow the light, walk
-- and turn, one-leg stand. Clues go with their blood alcohol, and the drunk
-- visibly fail: they veer off the line and back. Someone over the limit walks
-- the game's own drunk walk once out of the car (PED::_SET_PED_DRUNKNESS
-- "h,b,f32->": handler traced 2026-12-15, a missing person returns early; the
-- game's scripts call it 110 times).
local FST_EYES_POLLS, FST_WALK_POLLS, FST_LEG_POLLS = 8, 20, 12 -- 4 s, 10 s, 6 s
local FST_LINE_M, FST_VEER_M = 3.0, 0.9
local FST_BUSY_MS = 22000 -- police_duty leaves them be this long (no stand-still, no sending back)
local DRUNK_WALK = true
local SEARCH_POLLS = 6 -- each part of the car takes 3 s
local SEARCH_FAR_M = 35.0 -- this far from the car and the search is broken off
local RUN_ON_FIND = 0.2 -- something serious comes out of the car: they run
local DOOR_LOOK = 2 -- polls after a door is opened: its angle goes in the log
local AT_SPOT_M, AT_SPOT_POLLS = 1.8, 2 -- standing this near a part's spot for a second starts its search
local WAIT_LOG_POLLS, WAIT_LOGS = 6, 6 -- a part waiting for you: a log line every 3 s, this many
local FIRST_POLLS = 4 -- already at the first door when the search begins: this much longer (the driver gets clear)
local PLAYER_ANIMS = false -- you kneel / lean in while you search (a scenario on you): not seen live yet
local ANIM_SEARCH, ANIM_BOOT = "stand_browse_lowshelf", "kneel_browse_box"

type Find = { text: string, charge: string?, spot: string? }
local CONTRABAND: { Find } = {
	{ text = "a loaded pistol under the driver's seat", charge = "unlawful possession of a firearm", spot = "front" },
	{ text = "a bag of cocaine in the glovebox", charge = "possession of cocaine", spot = "glovebox" },
	{ text = "a bag of weed in the centre console", charge = "possession of cannabis", spot = "glovebox" },
	{ text = "a slim jim and a set of lock picks in the boot", charge = "possession of burglary tools", spot = "boot" },
}
local STOLEN_GOODS: Find = { text = "bags of designer clothes on the back seat, shop tags still on", charge = "possession of stolen property", spot = "back" }
local OPEN_BOTTLE: Find = { text = "an open bottle of vodka under the seat", charge = "open container", spot = "front" }
local OPEN_CAN: Find = { text = "an open can of beer in the cup holder", charge = "open container", spot = "front" }
local DRUNK_SIGNS = { "You smell alcohol on their breath and their speech is slurred.",
	"Their eyes are red and glassy, and you smell alcohol.", "They fumble with their licence and you smell alcohol." }
local DRINK_SIGNS = { "You smell a little alcohol on their breath." }

-- The parts of a car, in the order you search them: the prompt's words,
-- the door that opens, where the prompt is from the car's middle (metres
-- forward and to the right), and what a clean one holds.
local SPOTS = {
	{ key = "front", name = "front seats", words = "Search: front seats", door = 0, f = 0.3, r = -1.5, where = "the driver's door",
		doing = "You lean in and go through the front seats and the door pockets...",
		clean = { "Fast-food wrappers and a phone charger.", "Loose change and a parking ticket.", "Sunglasses and an old coffee cup." } },
	{ key = "glovebox", name = "glovebox", words = "Search: glovebox", door = 1, f = 0.3, r = 1.5, where = "the passenger door",
		doing = "You open the glovebox and the centre console...",
		clean = { "The owner's manual and some old receipts.", "Napkins, a tyre gauge and the insurance papers.", "A torch and a pack of gum." } },
	{ key = "back", name = "back seats", words = "Search: back seats", door = 2, f = -0.9, r = -1.5, where = "the rear door",
		doing = "You check the back seats and feel under them...",
		clean = { "A child seat and a bag of shopping.", "A gym bag with clothes in it.", "A jacket and an umbrella." } },
	{ key = "boot", name = "boot", words = "Search: boot", door = 5, f = -2.9, r = 0.0, where = "the back of the car",
		doing = "You open the boot and go through it...",
		clean = { "A spare wheel, a jack and a toolbox.", "A hi-vis jacket and jump leads.", "Shopping bags and a folding chair." } },
}
Roadside.SPOTS = SPOTS

-- What they say when something comes out of their car.
local REACTIONS = { "\"That's not mine!\"", "\"I've never seen that before.\"", "\"I'm holding it for a friend.\"",
	"They say nothing and look at the ground.", "\"I want a lawyer.\"" }
-- How they are with you (their mood), and what they say when you first walk up.
local GREETINGS = {
	calm = { "\"Evening, officer. Was I going too fast?\"", "\"Is something wrong, officer?\"", "\"Licence and registration? One second.\"" },
	annoyed = { "\"What now? I'm late for work.\"", "\"Seriously? I wasn't doing anything.\"", "\"Can we make this quick?\"" },
	nervous = { "They grip the wheel and don't look at you. \"Is there a problem?\"",
		"\"Officer. Hi. Everything OK?\" Their hands are shaking.", "They keep glancing at the glovebox. \"What did I do?\"" },
	hostile = { "They stare straight ahead. \"I haven't done anything.\"", "\"Am I being detained?\"",
		"\"I'm not answering any questions.\"" },
	drink = { "\"Evening, officer.\" You catch a faint smell of beer.", "\"Something wrong?\" There's a trace of alcohol in the air." },
	drunk = { "\"Offisher! What sheems to be the problem?\" Their words run together.",
		"They squint up at you. \"I only had the two.\" The car smells of drink.",
		"\"Wasn't shpeeding, was I?\" They can't quite find your face." },
}
-- What you saw of their driving before they stopped.
local DROVE = {
	drunk = { "The car was drifting across its lane before it stopped.", "They braked late and stopped crooked." },
	nervous = { "They took a while to pull over.", "The driver kept checking the mirror as they slowed." },
}

export type Rec = {
	car: string,
	plate: string,
	bac: number, -- blood alcohol
	mood: string, -- calm, annoyed, nervous, hostile, drink, drunk
	greeting: string,
	greeted: boolean,
	drove: string?, -- what you saw of their driving (nil: nothing)
	signs: string?, -- what you notice when you talk to them (nil: nothing)
	seen: boolean, -- you noticed alcohol (cause)
	failed: boolean, -- over the limit on the breath test (cause)
	refuses_test: boolean, -- says no to the breath test the first time
	test: { stage: number, polls: number, seated: boolean }?, -- a breath test under way
	tested: boolean,
	fst: { step: number, polls: number, x: number, y: number, z: number, dx: number, dy: number,
		clues: { number }, said: { string } }?, -- sobriety tests under way
	fst_result: string?, -- the tests' result, once done
	fst_short: string?,
	fst_failed: boolean?, -- failed them (cause)
	dui_charged: boolean?, -- the DUI charge is on (breath test or sobriety tests)
	drunk_walk: boolean?, -- the game's drunk walk is on for them
	stumbled: boolean,
	finds: { Find },
	consent: boolean, -- yes to a search when asked
	asked: boolean,
	pending: string?, -- searching once they're out of the car: how (with consent, the cause)
	how: string?, -- a search begun: how
	spot: number, -- the next part of the car to search (index in SPOTS)
	found: { Find }, -- found so far
	clean: { string }, -- what each part holds when nothing's hidden there
	searched: string?, -- the result, once searched
	engine_off: boolean, -- the search turned their engine off: on again before they drive
	known_stolen: boolean, -- the plate run said stolen (cause)
	evaded: boolean, -- they ran from you (cause)
	arrested: boolean, -- cuffed since: they don't run
	run_forced: boolean?, -- tests and AFK runs: whether a serious find makes them run
	rand: (n: number?) -> number,
	back: number?, -- let go: polls since they set off back to the car
	order: number,
	-- From a conversation (convo.luau): the car is stolen (they know), they owned
	-- up to what's in it (cause), and the ask and answer were said out loud.
	stolen: boolean?,
	admitted: boolean?,
	spoken: boolean?,
	k9_alert: boolean?, -- the K9 unit's dog sat at the car (cause; k9.luau)
}

type Call = (name: string, sig: string, ...any) -> (boolean, any)

-- Its own random numbers, one stream a stop, from the handles and the stop's
-- number: the shared math.random sequence stays as it was (other parts'
-- fake tests replay it from a seed). Park-Miller from a joaat of the key.
type Rand = (n: number?) -> number
local function stream(key: string): Rand
	local h = 0
	for i = 1, #key do
		h = (h + string.byte(key, i)) % 4294967296
		h = (h + bit32.lshift(h, 10)) % 4294967296
		h = bit32.bxor(h, bit32.rshift(h, 6))
	end
	h = (h + bit32.lshift(h, 3)) % 4294967296
	h = bit32.bxor(h, bit32.rshift(h, 11))
	h = (h + bit32.lshift(h, 15)) % 4294967296
	local state = h % 2147483646 + 1
	return function(n: number?): number
		state = state * 48271 % 2147483647
		local u = (state - 1) / 2147483646
		return if n ~= nil then math.floor(u * n) + 1 else u
	end
end

Roadside.stream = stream -- for highrisk.luau

local function pick<T>(rand: Rand, list: { T }): T
	return list[rand(#list)]
end

-- "a, b and c"
local function and_list(items: { string }): string
	if #items <= 1 then
		return items[1] or ""
	end
	return table.concat(items, ", ", 1, #items - 1) .. " and " .. items[#items]
end

-- Which part of the car a find is in (one given without: by its words).
local function spot_of(find: Find): string
	if find.spot ~= nil then
		return find.spot
	end
	local t = find.text
	return if string.find(t, "glovebox", 1, true) or string.find(t, "console", 1, true) then "glovebox"
		elseif string.find(t, "boot", 1, true) then "boot"
		elseif string.find(t, "back seat", 1, true) then "back" else "front"
end

type Search = {
	driver: string,
	rec: Rec,
	sx: number?, sy: number?, -- where the part waiting for you is searched from
	at_spot: number, -- polls you've stood there
	waited: number, -- polls this part has waited for you
	back_in: boolean, -- the driver was seen back in their car
	sent: boolean, -- the driver was sent to wait at the back of their car
	prompt: number?,
	busy: number, -- polls left of the part being searched; 0: waiting for a press
	remake: number, -- polls until a prompt the game didn't make is tried again
	doors: { number }, -- opened, to shut at the end
	look: { door: number, polls: number }?, -- a door's angle to read back
}

-- ctx: wait(driver, car) -> bool (the driver goes and waits at the back of their car),
-- call, log, notify(title, body, short?) (short: as a card), status(text),
-- charge(person, what), charges(person) -> "a; b" (police_duty's answer),
-- seated(person) -> bool, near(a, b) -> metres or nil, position(entity),
-- forward(entity), me() -> your ped or nil, say(line) (your voice),
-- hold(driver) (their talk list doesn't come back by itself),
-- resist(driver, how), storage, drive_on(driver, car, plate) (traffic: drive
-- off and not be stopped again at once), vise.
function Roadside.new(ctx: any)
	local log = ctx.log
	-- A line before a native's first call in this session: a hang then shows which.
	local called: { [string]: boolean } = {}
	local call: Call = function(name: string, sig: string, ...: any): (boolean, any)
		if not called[name] then
			called[name] = true
			log("roadside: first call of " .. name)
		end
		return ctx.call(name, sig, ...)
	end
	local recs: { [string]: Rec } = {}
	local made = 0
	local forced: { [string]: any }? = nil -- afk.roadside / tests: the next stop's rolls
	local prompts = Prompts.new(ctx.call, ctx.storage, "search_prompts")
	local searching: Search? = nil

	ctx.vise.events.on("afk.roadside", function(p: any)
		if type(p) == "table" then
			forced = p
		end
	end)

	local r = {}
	local start_fst: (driver: string, rec: Rec) -> ()
	local fst_step: (driver: string, rec: Rec) -> ()

	-- A new stop: who's driving and what's in the car, rolled once.
	function r.began(driver: string, car: string, plate: string, stolen: boolean, run_why: string?, checkpoint: boolean?)
		made += 1
		local rand = stream(driver .. car .. tostring(made))
		local roll = rand()
		local drunk = 1 / (if checkpoint then CHECKPOINT_DRUNK_ONE_IN else DRUNK_ONE_IN)
		local bac = if roll < drunk then 0.09 + rand() * 0.13
			elseif roll < drunk + 1 / DRINK_ONE_IN then 0.02 + rand() * 0.05 else 0.0
		local f = forced
		forced = nil
		if f ~= nil and type(f.bac) == "number" then
			bac = f.bac
		end
		bac = math.floor(bac * 100 + 0.5) / 100
		local finds: { Find } = {}
		if stolen and rand(2) == 1 then
			table.insert(finds, STOLEN_GOODS)
		end
		if bac >= Roadside.LIMIT and rand(3) <= 2 then
			table.insert(finds, OPEN_BOTTLE)
		elseif bac > 0 and rand(3) == 1 then
			table.insert(finds, OPEN_CAN)
		end
		if rand(if stolen or run_why ~= nil then 2 else HIDING_ONE_IN) == 1 then
			table.insert(finds, pick(rand, CONTRABAND))
		end
		if f ~= nil and type(f.finds) == "table" then
			finds = f.finds
		end
		local hiding = false
		for _, find in finds do
			hiding = hiding or find.charge ~= nil
		end
		local consent = rand() < (if hiding then CONSENT_HIDING else CONSENT_CLEAN)
		if f ~= nil and type(f.consent) == "boolean" then
			consent = f.consent
		end
		local signs = if bac >= Roadside.LIMIT then pick(rand, DRUNK_SIGNS) elseif bac > 0 and rand(2) == 1 then pick(rand, DRINK_SIGNS) else nil
		-- From here on the rolls are new ones (2026-12-11): the ones above stay as they were.
		local more = stream(car .. driver .. "more" .. tostring(made))
		local mood = if bac >= Roadside.LIMIT then "drunk"
			elseif stolen or run_why ~= nil then "hostile"
			elseif hiding then "nervous"
			elseif bac > 0 and signs ~= nil then "drink"
			elseif more(10) <= 3 then "annoyed" else "calm"
		local refuses = bac >= Roadside.LIMIT and more(TEST_REFUSE_ONE_IN) == 1
		if f ~= nil and type(f.refuses_test) == "boolean" then
			refuses = f.refuses_test
		end
		local clean = {}
		for i, spot in SPOTS do
			clean[i] = pick(more, spot.clean)
		end
		local drove = DROVE[mood]
		recs[driver] = {
			car = car,
			plate = plate,
			bac = bac,
			mood = mood,
			greeting = pick(more, GREETINGS[mood]),
			greeted = false,
			drove = if drove ~= nil then pick(more, drove) else nil,
			signs = signs,
			seen = false,
			failed = false,
			refuses_test = refuses,
			test = nil,
			tested = false,
			stumbled = false,
			finds = finds,
			consent = consent,
			asked = false,
			searched = nil,
			engine_off = false,
			pending = nil,
			how = nil,
			spot = 1,
			found = {},
			clean = clean,
			known_stolen = false,
			evaded = false,
			arrested = false,
			run_forced = if f ~= nil and type(f.run_on_find) == "boolean" then f.run_on_find else nil,
			rand = more,
			back = nil,
			order = made,
			stolen = stolen,
		}
		log(string.format("stop rolls: blood alcohol %.2f%s; %d thing(s) in the car; %s to a search; mood %s%s", bac,
			if signs ~= nil then ", shows it" else "", #finds, if consent then "yes" else "no", mood,
			if refuses then ", says no to the breath test once" else ""))
		-- Only the last few drivers are kept.
		for who, rec in recs do
			if rec.order <= made - KEEP then
				recs[who] = nil
			end
		end
	end

	function r.record(driver: string): Rec?
		return recs[driver]
	end

	-- The K9 unit (k9.luau): the part of the car where the dog smells drugs (a spot: glovebox,
	-- back, boot, front), nil for none; and its alert, which is cause to search.
	function r.k9_scent(driver: string): string?
		local rec = recs[driver]
		if rec == nil then
			return nil
		end
		for _, find in rec.finds do
			if find.charge == "possession of cocaine" or find.charge == "possession of cannabis" then
				return spot_of(find)
			end
		end
		return nil
	end

	function r.k9_alert(driver: string)
		local rec = recs[driver]
		if rec ~= nil then
			rec.k9_alert = true
		end
	end

	-- What the stop taught you: "stolen" (the plate run), "evaded" (they ran),
	-- "arrested" (cuffed: they don't run from a find).
	function r.learned(driver: string, what: string)
		local rec = recs[driver]
		if rec ~= nil then
			if what == "stolen" then
				rec.known_stolen = true
			elseif what == "evaded" then
				rec.evaded = true
			elseif what == "arrested" then
				rec.arrested = true
			end
		end
	end

	-- What you saw of their driving, for the line when they've stopped; nil: nothing.
	function r.drove(driver: string): string?
		local rec = recs[driver]
		if rec == nil or rec.drove == nil then
			return nil
		end
		if rec.mood == "drunk" then
			rec.seen = true -- cause, as the smell is
		end
		return rec.drove
	end

	-- You walk up and talk to them the first time: what they say. nil: said already.
	function r.greet(driver: string): string?
		local rec = recs[driver]
		if rec == nil or rec.greeted then
			return nil
		end
		rec.greeted = true
		if rec.mood == "drunk" or rec.mood == "drink" then
			rec.seen = true
		end
		log(string.format("the driver greets you (%s): %s", rec.mood, rec.greeting))
		return rec.greeting
	end

	-- What you notice talking to them (the licence check), once; nil: nothing.
	function r.signs(driver: string): string?
		local rec = recs[driver]
		if rec == nil or rec.signs == nil then
			return nil
		end
		rec.seen = true
		return rec.signs
	end

	-- Cause to search without consent, as words; nil: none.
	local function cause(driver: string, rec: Rec): string?
		if rec.failed then
			return "they failed a breath test"
		elseif rec.fst_failed then
			return "they failed the sobriety tests"
		elseif rec.known_stolen then
			return "the car is reported stolen"
		elseif rec.k9_alert then
			return "the K9 indicated on the car"
		elseif rec.seen then
			return "you smelled alcohol"
		elseif rec.admitted then
			return "they told you there's something in the car"
		end
		local charges = ctx.charges(driver)
		if charges ~= "" then
			return "they face a charge: " .. (string.match(charges, "^[^;]+") or charges)
		elseif rec.evaded then
			return "they ran from you"
		end
		return nil
	end

	-- You, searching or holding the breathalyser out (PLAYER_ANIMS).
	local function anim(name: string?)
		if not PLAYER_ANIMS then
			return
		end
		local me = ctx.me()
		if me == nil then
			return
		end
		if name == nil then
			call("TASK::CLEAR_PED_TASKS", "h,b->", me, false)
		else
			log("first-call line: a scenario on you (" .. name .. ")")
			call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", me, ctx.vise.joaat(name), 0, true, 0, 0.0, false)
		end
	end

	-- Where a part's prompt goes: beside the car, at about door-handle height.
	local function spot_place(car: string, spot: any): (number?, number?, number?)
		local x, y, z = ctx.position(car)
		local fx, fy = ctx.forward(car)
		if x == nil or y == nil or z == nil or fx == nil or fy == nil then
			return nil, nil, nil
		end
		return x + fx * spot.f + fy * spot.r, y + fy * spot.f - fx * spot.r, z + 0.2
	end

	-- The part's place and its prompt. again: the same part, the game made no prompt last time.
	local function next_prompt(s: Search, again: boolean?)
		prompts.remove(s.prompt)
		s.prompt = nil
		local spot = SPOTS[s.rec.spot]
		if spot == nil then
			return
		end
		local x, y, z = spot_place(s.rec.car, spot)
		s.sx, s.sy = x, y
		if not again then
			s.at_spot, s.waited = 0, 0
		end
		if x ~= nil and y ~= nil and z ~= nil then
			s.prompt = prompts.make(x, y, z, spot.words)
		end
		if s.prompt == nil then
			s.remake = 10
			if not again then
				log("car search: the game made no prompt for the " .. spot.name .. " (standing there still starts it)")
			end
		end
	end

	local function shut_doors(s: Search)
		if ctx.vise.native.handle_valid(s.rec.car) then
			for _, door in s.doors do
				call("VEHICLE::SET_VEHICLE_DOOR_SHUT", "h,i32,b->", s.rec.car, door, false)
			end
		end
		s.doors = {}
	end

	-- The search ends: finished (every part done) or broken off.
	local function end_search(s: Search, why: string?)
		searching = nil
		prompts.remove(s.prompt)
		anim(nil)
		shut_doors(s)
		local rec = s.rec
		if why ~= nil then
			log(string.format("car search broken off (%s) after %d of %d parts", why, rec.spot - 1, #SPOTS))
			return
		end
		local found, charges = {}, {}
		for _, find in rec.found do
			table.insert(found, find.text)
			if find.charge ~= nil and table.find(charges, find.charge) == nil then
				table.insert(charges, find.charge)
			end
		end
		local body = if #found == 0 then "Nothing illegal in the car."
			else "Found " .. and_list(found) .. "." .. (if #charges > 0
				then string.format(" Charge%s: %s.", if #charges > 1 then "s" else "", table.concat(charges, "; ")) else "")
		rec.searched = body
		local waiting = if s.sent and ctx.vise.native.handle_valid(s.driver) and not rec.arrested and not ctx.seated(s.driver)
			then " They're waiting at the back of their car." else ""
		ctx.notify("Car search", "Search done. " .. body .. waiting, if #found == 0 then "Nothing found" else string.format("%d found", #found))
		log(string.format("car searched (%s): %s", rec.how or "?", body))
	end

	-- A part of the car has been gone through: what was in it.
	local function reveal(s: Search)
		local rec = s.rec
		local index = rec.spot
		local spot = SPOTS[index]
		rec.spot += 1
		anim(nil)
		local here = {}
		for _, find in rec.finds do
			if spot_of(find) == spot.key then
				table.insert(here, find)
			end
		end
		local following = SPOTS[rec.spot]
		local on = if following ~= nil then " Next: the " .. following.name .. ", at " .. following.where .. "." else ""
		if #here == 0 then
			ctx.status(string.format("The %s: %s Nothing illegal.%s", spot.name, rec.clean[index], on))
			log(string.format("car search: %s clean (%d of %d)", spot.name, index, #SPOTS))
		else
			local texts, serious = {}, false
			for _, find in here do
				table.insert(texts, find.text)
				table.insert(rec.found, find)
				if find.charge ~= nil then
					ctx.charge(s.driver, find.charge)
					serious = serious or find.charge ~= "open container"
				end
			end
			-- (No spoken line: the player's voice has only shouted lines; "found" was refused every time live.)
			local driver_here = ctx.vise.native.handle_valid(s.driver) and not ctx.seated(s.driver)
				and (ctx.near(s.driver, rec.car) or 99) < 30
			-- Cuffed, they can only talk.
			local runs = serious and driver_here and not rec.arrested
				and (if rec.run_forced ~= nil then rec.run_forced else rec.rand() < RUN_ON_FIND)
			local said = if runs then " They bolt!" elseif driver_here then " They: " .. pick(rec.rand, REACTIONS) else ""
			ctx.notify("Car search", string.format("The %s: found %s.%s%s", spot.name, and_list(texts), said, if runs then "" else on), "Found: " .. spot.name)
			log(string.format("car search: %s: found %s (%d of %d)%s", spot.name, and_list(texts), index, #SPOTS, if runs then "; the driver runs" else ""))
			if runs then
				rec.back = -1
				ctx.resist(s.driver, "flee")
			end
		end
		if rec.spot > #SPOTS then
			end_search(s, nil)
		else
			next_prompt(s)
		end
	end

	-- The driver goes and waits at the back of their car, kerb side (police_duty
	-- walks them there and holds them): out of the way of the doors. False: not sent.
	local function send_to_wait(s: Search): boolean
		if not ctx.vise.native.handle_valid(s.driver) or s.rec.arrested or ctx.seated(s.driver) then
			return false
		end
		return ctx.wait(s.driver, s.rec.car) == true
	end

	-- The search begins (or goes on where it was broken off): the first part
	-- waits for you at its door (stand there, or press its prompt).
	local function begin_search(driver: string, rec: Rec, how: string, lead: string)
		rec.pending = nil
		rec.how = how
		local s: Search = { driver = driver, rec = rec, sx = nil, sy = nil, at_spot = 0, waited = 0, back_in = false, sent = false,
			prompt = nil, busy = 0, remake = 0, doors = {}, look = nil }
		searching = s
		ctx.hold(driver)
		-- Their engine goes off, and stays off: nobody drives away mid-search.
		if not rec.engine_off then
			rec.engine_off = true
			call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", rec.car, false, true, true)
		end
		local sent = send_to_wait(s)
		s.sent = sent
		next_prompt(s)
		s.at_spot = -FIRST_POLLS
		local spot = SPOTS[rec.spot]
		local wait = if sent then "They go and wait at the back of their car" else "They wait by the kerb"
		local they = if not ctx.vise.native.handle_valid(driver) or rec.arrested then ""
			elseif string.sub(how, 1, 7) == "without" and not rec.spoken then string.format(" %s: \"You can't do this. I know my rights!\"", wait)
			elseif rec.mood == "nervous" or rec.mood == "hostile" then string.format(" %s, watching every move you make.", wait)
			else string.format(" %s.", wait)
		ctx.status(string.format("%sSearch it yourself: stand at %s for the %s.%s", lead, spot.where, spot.name, they))
		log(string.format("car search begun (%s): %s first, prompt %s, the driver %s", how, spot.name, tostring(s.prompt),
			if sent then "sent to wait at the back of their car" else "stays where they are"))
	end

	-- Someone over the limit walks the game's drunk walk (DRUNK_WALK), once out of the car.
	local function drunk_walk(driver: string, rec: Rec)
		if not DRUNK_WALK or rec.drunk_walk or rec.bac < Roadside.LIMIT then
			return
		end
		rec.drunk_walk = true
		local level = math.clamp(0.45 + (rec.bac - Roadside.LIMIT) * 4.0, 0.45, 1.0)
		log(string.format("first-call line: the game's drunk walk on them (level %.2f)", level))
		call("PED::_SET_PED_DRUNKNESS", "h,b,f32->", driver, true, level)
	end

	-- Sobriety tests: the clues each test shows, from their blood alcohol.
	local function fst_clues(rec: Rec): { number }
		local rand, bac = rec.rand, rec.bac
		if bac >= Roadside.LIMIT then
			local eyes = math.min(6, 4 + (if bac >= 0.12 then 2 elseif rand() < 0.5 then 1 else 0))
			local walk = math.min(8, 2 + math.floor(bac * 20) + (if rand() < 0.5 then 1 else 0))
			local leg = math.min(4, 2 + (if bac >= 0.15 then 2 elseif rand() < 0.5 then 1 else 0))
			return { eyes, walk, leg }
		elseif bac > 0 then
			return { if rand() < 0.4 then 2 else 0, if rand() < 0.3 then 1 else 0, if rand() < 0.3 then 1 else 0 }
		end
		return { 0, if rand() < 0.15 then 1 else 0, 0 }
	end

	local FST_SAID = {
		eyes = function(n: number): string
			if n == 0 then
				return "Their eyes follow the light smoothly, side to side."
			elseif n < 4 then
				return string.format("Their eyes follow it, with a slight jerk at the far side (%d of 6 clues).", n)
			end
			return string.format("Their eyes jerk well before the light reaches the side and can't follow it smoothly (%d of 6 clues).", n)
		end,
		walk = function(n: number): string
			if n == 0 then
				return "Nine steps heel to toe along the line, a neat turn, nine back."
			elseif n == 1 then
				return "Nine steps out and back, one of them off the line (1 of 8 clues)."
			elseif n < 5 then
				return string.format("They start too soon, step off the line and raise their arms for balance (%d of 8 clues).", n)
			end
			return string.format("They can't hold the start position, miss heel to toe, step off the line and stumble on the turn (%d of 8 clues).", n)
		end,
		leg = function(n: number): string
			if n == 0 then
				return "They hold one foot up and count to thirty without a wobble."
			elseif n == 1 then
				return "They sway a little but keep the foot up (1 of 4 clues)."
			elseif n < 4 then
				return string.format("They sway, hop and put the foot down (%d of 4 clues).", n)
			end
			return "They put the foot down at once and nearly fall over (4 of 4 clues)."
		end,
	}

	local function face_me(driver: string)
		local me = ctx.me()
		local mx, my, mz -- (an if-expression keeps only the first of position's three)
		if me ~= nil then
			mx, my, mz = ctx.position(me)
		end
		if mx ~= nil and my ~= nil and mz ~= nil then
			call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", driver, mx, my, mz, 1500)
		end
	end

	local function walk_to(driver: string, x: number, y: number, z: number)
		call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", driver, x, y, z, 0.4, 0.3, 10.0, false)
	end

	start_fst = function(driver: string, rec: Rec)
		local x, y, z = ctx.position(driver)
		if x == nil or y == nil or z == nil then
			ctx.notify("Sobriety tests", "Not now: they need to stand still for it.")
			return
		end
		-- The line: along their car, towards its back (the kerb side they wait on);
		-- with no car, across in front of you.
		local dx, dy = nil, nil
		if ctx.vise.native.handle_valid(rec.car) then
			local fx, fy = ctx.forward(rec.car)
			if fx ~= nil and fy ~= nil then
				dx, dy = -fx, -fy
			end
		end
		if dx == nil then
			local me = ctx.me()
			local mx, my
			if me ~= nil then
				mx, my = ctx.position(me)
			end
			if mx ~= nil and my ~= nil then
				local ax, ay = x - mx, y - my
				local l = math.sqrt(ax * ax + ay * ay)
				if l > 0.1 then
					dx, dy = -ay / l, ax / l
				end
			end
		end
		rec.fst = { step = 1, polls = 0, x = x, y = y, z = z, dx = dx or 1.0, dy = dy or 0.0, clues = fst_clues(rec), said = {} }
		ctx.busy(driver, FST_BUSY_MS)
		drunk_walk(driver, rec)
		face_me(driver)
		anim("stand_inspect")
		ctx.status("You hold up a pen light. \"Follow the light with your eyes. Keep your head still.\"")
		log(string.format("sobriety tests: begun (blood alcohol %.2f; clues %d/6, %d/8, %d/4)", rec.bac,
			rec.fst.clues[1], rec.fst.clues[2], rec.fst.clues[3]))
	end

	-- The tests, a step every poll: the light, the walk, the stand, the result.
	fst_step = function(driver: string, rec: Rec)
		local f = rec.fst :: any
		f.polls += 1
		local c = f.clues
		if f.step == 1 then
			if f.polls == 3 then
				call("TASK::TASK_STAND_STILL", "h,i32->", driver, 4000)
			end
			if f.polls >= FST_EYES_POLLS then
				anim(nil)
				table.insert(f.said, FST_SAID.eyes(c[1]))
				f.step, f.polls = 2, 0
				ctx.status(FST_SAID.eyes(c[1]) .. " \"Now nine steps heel to toe along this line, turn, and nine back.\"")
				call("PED::SET_PED_MAX_MOVE_BLEND_RATIO", "h,f32->", driver, 1.0)
				-- The way along the line: off it and back on for each clue band.
				local ex, ey = f.x + f.dx * FST_LINE_M, f.y + f.dy * FST_LINE_M
				local px, py = -f.dy, f.dx
				if c[2] >= 2 then
					f.points = {
						{ at = 1, x = f.x + f.dx * FST_LINE_M * 0.5 + px * FST_VEER_M, y = f.y + f.dy * FST_LINE_M * 0.5 + py * FST_VEER_M },
						{ at = 7, x = ex, y = ey },
						{ at = 12, x = f.x + f.dx * FST_LINE_M * 0.4 - px * (if c[2] >= 5 then FST_VEER_M else 0.3),
							y = f.y + f.dy * FST_LINE_M * 0.4 - py * (if c[2] >= 5 then FST_VEER_M else 0.3) },
						{ at = 16, x = f.x, y = f.y },
					}
				else
					f.points = { { at = 1, x = ex, y = ey }, { at = 10, x = f.x, y = f.y } }
				end
			end
		elseif f.step == 2 then
			for _, pt in f.points do
				if pt.at == f.polls then
					walk_to(driver, pt.x, pt.y, f.z)
				end
			end
			if f.polls >= FST_WALK_POLLS then
				call("PED::SET_PED_MAX_MOVE_BLEND_RATIO", "h,f32->", driver, 3.0)
				face_me(driver)
				table.insert(f.said, FST_SAID.walk(c[2]))
				f.step, f.polls = 3, 0
				ctx.status(FST_SAID.walk(c[2]) .. " \"Raise one foot and count out loud until I say stop.\"")
			end
		elseif f.step == 3 then
			if f.polls == 3 then
				call("TASK::TASK_STAND_STILL", "h,i32->", driver, 6000)
			elseif f.polls == 5 then
				ctx.status(if c[3] >= 2 then "\"One thousand one... one thousand... two...\" They wobble, arms out."
					else "\"One thousand one, one thousand two, one thousand three...\"")
			end
			if f.polls >= FST_LEG_POLLS then
				table.insert(f.said, FST_SAID.leg(c[3]))
				rec.fst = nil
				local impaired = c[1] >= 4 and (c[2] >= 2 or c[3] >= 2)
				local tail
				if impaired then
					rec.seen = true
					rec.fst_failed = true
					if not rec.dui_charged then
						rec.dui_charged = true
						ctx.charge(driver, "driving under the influence")
					end
					tail = "Result: impaired. Charge: driving under the influence. Arrest them; a breath test gives the reading."
				elseif c[1] > 0 or c[2] > 0 or c[3] > 0 then
					tail = "Result: not impaired. A clue or two, not enough to arrest them on."
				else
					tail = "Result: not impaired."
				end
				rec.fst_short = string.format("%s: eyes %d/6, walk %d/8, leg %d/4", if impaired then "Failed" else "Passed", c[1], c[2], c[3])
				rec.fst_result = table.concat(f.said, " ") .. " " .. tail
				ctx.notify("Sobriety tests", rec.fst_result, rec.fst_short)
				log("sobriety tests: " .. rec.fst_short)
			end
		end
	end

	-- Breath test or Search the car from the talk list. seated: still in the
	-- driver's seat of a stop. Returns "out" when they should get out first
	-- (the search begins once they're out: r.out).
	function r.pick(button: string, driver: string, seated: boolean): string?
		local rec = recs[driver]
		if button == "breath" then
			if rec == nil then
				ctx.notify("Breath test", "No reading: they weren't driving.")
				return nil
			end
			if rec.test ~= nil then
				return nil -- under way
			end
			if rec.tested then
				ctx.notify("Breath test", string.format("Already tested: %.2f, %s the limit (%.2f).", rec.bac,
					if rec.bac >= Roadside.LIMIT then "over" else "under", Roadside.LIMIT),
					string.format("%.2f: %s the limit", rec.bac, if rec.bac >= Roadside.LIMIT then "over" else "under"))
				return nil
			end
			if rec.refuses_test then
				rec.refuses_test = false
				rec.seen = true
				ctx.notify("Breath test", "\"Blow into this for me.\" \"I'm not blowing into anything.\" Refusing won't help them: choose Breath test again to insist.")
				log("breath test: refused the first time")
				return nil
			end
			rec.test = { stage = 1, polls = 0, seated = seated }
			-- (No spoken line: "calm" was refused every time live, as was "search" below.)
			anim("stand_inspect")
			ctx.status("You hold out the breathalyser. \"Blow into the tube until it beeps.\"")
			log("breath test: begun")
			return nil
		end
		if button == "sober" then
			if rec == nil then
				ctx.notify("Sobriety tests", "They weren't driving: there's nothing to test them for.")
				return nil
			end
			if rec.fst ~= nil then
				return nil -- under way
			end
			if rec.fst_result ~= nil then
				ctx.notify("Sobriety tests", "Already done. " .. rec.fst_result, rec.fst_short)
				return nil
			end
			if seated or ctx.seated(driver) then
				ctx.notify("Sobriety tests", "They do these on foot: order them out of the car first.")
				return nil
			end
			start_fst(driver, rec)
			return nil
		end
		if button ~= "search" then
			return nil
		end
		if rec == nil or not ctx.vise.native.handle_valid(rec.car) then
			ctx.notify("Car search", "There's no car of theirs here to search.")
			return nil
		end
		if rec.searched ~= nil then
			ctx.notify("Car search", "Already searched. " .. rec.searched)
			return nil
		end
		local now = searching
		if now ~= nil and now.rec == rec then
			local spot = SPOTS[rec.spot]
			ctx.status(string.format("The search is under way. Next: the %s, at %s.", spot.name, spot.where))
			ctx.hold(driver)
			return nil
		elseif now ~= nil then
			ctx.notify("Car search", "Finish the search of the other car first.")
			return nil
		end
		if rec.pending ~= nil then
			return nil
		end
		if rec.how ~= nil then
			-- Broken off before: on with it.
			begin_search(driver, rec, rec.how, "")
			return nil
		end
		-- (Said out loud already in a conversation: rec.spoken.)
		local ask = if rec.spoken then "" else "\"Mind if I search your car?\" "
		local how: string
		if not rec.asked then
			rec.asked = true
			if rec.consent then
				how = "with consent"
				if not rec.spoken then
					ask ..= "\"Go ahead.\""
				end
			else
				local why = cause(driver, rec)
				ctx.notify("Car search", ask .. "\"No. I don't consent to searches.\" " .. (if why ~= nil
					then "You have cause (" .. why .. "): choose Search the car again to search it anyway."
					else "Without consent you need cause: something found on them, a stolen car, or signs of drink."))
				log("car search: refused, " .. (why or "no cause"))
				return nil
			end
		else
			local why = cause(driver, rec)
			if why == nil then
				ctx.notify("Car search", "They refused, and you have no cause to search the car without consent.")
				log("car search: refused again, no cause")
				return nil
			end
			how = "without consent: " .. why
			ask = "Searching without consent: " .. why .. "."
		end
		if seated then
			rec.pending = how
			ctx.status(if rec.spoken then "Out of the car for the search." else ask .. " \"Step out of the car for me.\"")
			log("car search (" .. how .. "): out of the car first")
			return "out"
		end
		begin_search(driver, rec, how, ask .. " ")
		return nil
	end

	-- The driver is out of the car (ordered out): a search waiting for that
	-- begins now; someone over the limit stumbles.
	function r.out(driver: string)
		local rec = recs[driver]
		if rec == nil then
			return
		end
		local lead = ""
		if rec.bac >= Roadside.LIMIT and not rec.stumbled then
			rec.stumbled = true
			rec.seen = true
			lead = "They stumble getting out of the car. "
		end
		drunk_walk(driver, rec)
		if rec.pending ~= nil and searching == nil then
			begin_search(driver, rec, rec.pending :: string, lead)
		elseif lead ~= "" then
			ctx.status(lead)
		end
	end

	-- They ran or fought (a high-risk stop): no walking back to the car later.
	function r.stay_away(driver: string)
		local rec = recs[driver]
		if rec ~= nil then
			rec.back = -1
		end
	end

	-- Let go on foot near their car: they walk back to it and drive off.
	function r.let_go(driver: string)
		local rec = recs[driver]
		local s = searching
		if s ~= nil and s.driver == driver then
			end_search(s, "they were let go")
		end
		-- (arrested: never back to their car; live 2026-12-15 a booked driver was walked back to it)
		if rec == nil or rec.back ~= nil or rec.arrested or not ctx.vise.native.handle_valid(driver)
			or not ctx.vise.native.handle_valid(rec.car) or ctx.seated(driver) then
			return
		end
		local d = ctx.near(driver, rec.car)
		if d == nil or d > BACK_M then
			return
		end
		if ctx.lock ~= nil then
			ctx.lock(rec.car, false, "let go: back to their car")
		end
		if call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", driver, rec.car, ENTER_WARP_MS, DRIVER_SEAT, ENTER_SPEED, 0) then
			rec.back = 0
			log(string.format("let go %.0f m from their car: walking back to it", d))
		end
	end

	-- Off duty, or a reload: nothing of a search stays up.
	function r.off()
		local s = searching
		if s ~= nil then
			end_search(s, "off duty")
		end
	end
	function r.clean()
		prompts.clean()
	end

	-- The breath test, a step every few polls: they blow, it beeps, the reading.
	local function test_step(driver: string, rec: Rec)
		local t = rec.test
		if t == nil then
			return
		end
		t.polls += 1
		if t.stage == 1 and t.polls >= BLOW_POLLS then
			t.stage, t.polls = 2, 0
			if rec.bac >= Roadside.LIMIT then
				rec.seen = true
				ctx.status("They fumble the tube, then blow in short puffs. You smell alcohol.")
			elseif rec.bac > 0 then
				ctx.status("They take a breath and blow.")
			else
				ctx.status("They blow steadily into the tube.")
			end
		elseif t.stage == 2 and t.polls >= BEEP_POLLS then
			rec.test = nil
			rec.tested = true
			anim(nil)
			local reading = string.format("%.2f", rec.bac)
			local body, short
			if rec.bac >= Roadside.LIMIT then
				if not rec.failed then
					rec.failed = true
					if not rec.dui_charged then
						rec.dui_charged = true
						ctx.charge(driver, "driving under the influence")
					end
				end
				short = reading .. ": OVER the limit"
				body = string.format("The breathalyser beeps. Reading: %s. Over the limit (%.2f). Charge: driving under the influence. %s", reading,
					Roadside.LIMIT, if t.seated and ctx.seated(driver) then "Order them out of the car and arrest them." else "Arrest them.")
			elseif rec.bac > 0 then
				rec.seen = true
				short = reading .. ": under the limit"
				body = string.format("The breathalyser beeps. Reading: %s. Under the limit (%.2f).", reading, Roadside.LIMIT)
			else
				short = "0.00: no alcohol"
				body = "The breathalyser beeps. Reading: 0.00. No alcohol."
			end
			ctx.notify("Breath test", body, short)
			log("breath test: " .. reading)
		end
	end

	-- The search, every poll: a press at the car, the part being searched.
	local function search_step(s: Search)
		local rec = s.rec
		if not ctx.vise.native.handle_valid(rec.car) then
			end_search(s, "the car is gone")
			return
		end
		local me = ctx.me()
		local d = if me ~= nil then ctx.near(me, rec.car) else nil
		if d == nil or d > SEARCH_FAR_M then
			ctx.status("You left the car: the search is broken off. Search the car again to go on with it.")
			end_search(s, "you left the car")
			return
		end
		local look = s.look
		if look ~= nil then
			look.polls -= 1
			if look.polls <= 0 then
				s.look = nil
				local ok, ratio = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", rec.car, look.door)
				log(string.format("car search: read back: door %d open %s", look.door,
					if ok and type(ratio) == "number" then string.format("%.2f", ratio) else "?"))
			end
		end
		-- The driver: police_duty tells one who gets back in out again; once
		-- out they're sent to wait at the back of their car again.
		local here = ctx.vise.native.handle_valid(s.driver) and not rec.arrested
		if here and ctx.seated(s.driver) then
			if not s.back_in then
				s.back_in = true
				ctx.status("They've got back in their car. You: \"Out of the car, now!\"")
				log("car search: the driver is back in their car")
			end
		elseif s.back_in then
			s.back_in = false
			local sent = send_to_wait(s)
			s.sent = s.sent or sent
			log("car search: the driver is out again" .. (if sent then ", sent to wait at the back of their car" else ""))
		end
		if s.busy > 0 then
			s.busy -= 1
			if s.busy == 0 then
				reveal(s)
			end
			return
		end
		if s.prompt == nil then
			s.remake -= 1
			if s.remake <= 0 then
				next_prompt(s, true)
			end
		end
		-- The part starts when you stand at its door for a second, or press its prompt.
		local spot = SPOTS[rec.spot]
		local mx, my = ctx.position(me)
		local away = if mx ~= nil and my ~= nil and s.sx ~= nil and s.sy ~= nil then math.sqrt((mx - s.sx) ^ 2 + (my - s.sy) ^ 2) else nil
		s.at_spot = if away ~= nil and away <= AT_SPOT_M then s.at_spot + 1 else 0
		local pressed = s.prompt ~= nil and prompts.pressed(s.prompt)
		if pressed or s.at_spot >= AT_SPOT_POLLS then
			prompts.remove(s.prompt)
			s.prompt = nil
			call("VEHICLE::SET_VEHICLE_DOOR_OPEN", "h,i32,b,b->", rec.car, spot.door, false, false)
			table.insert(s.doors, spot.door)
			s.look = { door = spot.door, polls = DOOR_LOOK }
			s.busy = SEARCH_POLLS
			anim(if spot.key == "boot" then ANIM_BOOT else ANIM_SEARCH)
			ctx.status(spot.doing)
			log(string.format("car search: %s (door %d) started by %s; you're %s m from its spot, %.1f m from the car's middle", spot.name, spot.door,
				if pressed then "the prompt" else "standing there", if away ~= nil then string.format("%.1f", away) else "?", d))
			return
		end
		-- Still waiting for you: where you and the driver are, now and then.
		s.waited += 1
		if s.waited % WAIT_LOG_POLLS == 0 and s.waited <= WAIT_LOG_POLLS * WAIT_LOGS then
			local ok_e, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", rec.car)
			log(string.format("car search: the %s waits for you: you're %s m from its spot (%.1f m from the car's middle), prompt %s, engine running %s, the driver %s",
				spot.name, if away ~= nil then string.format("%.1f", away) else "?", d, tostring(s.prompt), if ok_e then tostring(running) else "?",
				if not ctx.vise.native.handle_valid(s.driver) then "is gone"
				else string.format("%.1f m from their car, seated %s", ctx.near(s.driver, rec.car) or -1, tostring(ctx.seated(s.driver)))))
		end
	end

	-- Every poll: breath tests, sobriety tests and the search under way, and
	-- drivers on their way back to the car.
	function r.poll()
		for driver, rec in recs do
			if rec.test ~= nil then
				if ctx.vise.native.handle_valid(driver) then
					test_step(driver, rec)
				else
					rec.test = nil
				end
			end
			if rec.fst ~= nil then
				if ctx.vise.native.handle_valid(driver) and not ctx.seated(driver) then
					fst_step(driver, rec)
				else
					rec.fst = nil
					call("PED::SET_PED_MAX_MOVE_BLEND_RATIO", "h,f32->", driver, 3.0)
					log("sobriety tests: broken off")
				end
			end
		end
		local s = searching
		if s ~= nil then
			search_step(s)
		end
		for driver, rec in recs do
			local back = rec.back
			if back == nil or back < 0 then
				continue
			end
			if not ctx.vise.native.handle_valid(driver) or not ctx.vise.native.handle_valid(rec.car) then
				rec.back = -1
			elseif ctx.seated(driver) then
				rec.back = -1
				if rec.engine_off then
					rec.engine_off = false
					call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", rec.car, true, true, false)
				end
				ctx.drive_on(driver, rec.car, rec.plate)
				log(string.format("back in their car after %.1f s: driving off", back * 0.5))
			elseif back >= BACK_POLLS then
				rec.back = -1
				log("didn't get back in their car; left be")
			else
				rec.back = back + 1
			end
		end
	end

	return r
end

return Roadside
