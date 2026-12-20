-- viDuty: high-risk stops (require("viduty/highrisk"); HighRisk.new(ctx)), for
-- traffic.luau. A stolen car, or a driver who ran from you and gave up, is
-- stopped from a distance: you stay back by your car and give commands over
-- the loudspeaker, one a press: engine off, keys out of the window, step out,
-- hands up, walk to you, down on your knees. Then you walk up and cuff them
-- (police_duty holds them kneeling: police.out_of_car with kneel).
--
-- Each command is heard (your police voice, ctx.say) and really done, and
-- what the game then says is read back into the log:
--   engine   the engine goes off and stays off (GET_IS_VEHICLE_ENGINE_RUNNING)
--   keys     the driver's window comes down, their hands go up in the seat
--   out      the halt hold ends, they get out, their door stands open
--            (GET_VEHICLE_DOOR_ANGLE_RATIO)
--   hands    hands up, standing
--   walk     they walk to within WALK_STOP_M of you, then turn away
--   kneel    police_duty's kneeling hands-up; the stop ends
-- Some drivers don't move at first (give the command again), some floor it
-- when told to get out (traffic's chase), some run or fight once out (the
-- resist module, through police_duty: police.resist_now).
--
-- Walking up early (on foot within WALKUP_M of them, and nearer than where
-- you got out, before they've been told to walk to you) is a risk, rolled
-- once a stop: they may drive off, or come
-- at you, or only watch you. While the stop runs, their talk list holds the
-- next command and "Deal with them as a normal stop" (police.rows, through
-- ctx.rows), not the ordinary rows.
--
-- The press: T or a tap of D-pad down (traffic reads T every tick, gets D-pad down taps from
-- backup.luau, and keeps the press until the next poll: hr.press). The bottom-right line names the next command. The game's own world prompt at your car
-- (kind 0x86466347) is off (PROMPT): it sat on the interact / enter-vehicle button and needed many
-- presses (the user's hand test, 2026-12-11).
-- Natives: VEHICLE::SET_VEHICLE_ENGINE_ON "h,b,b,b->" (live 2026-12-11),
-- TASK::TASK_LEAVE_ANY_VEHICLE (live), TASK::_TASK_INTIMIDATED_2 (police_duty's
-- hands up, live), TASK::TASK_GO_TO_ENTITY "h,h,i32,f32,f32->" (traced). New
-- on 2026-12-11, each traced (tools\re\calltrace.ps1, depth 4: the native
-- lock only): VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING "h->b",
-- VEHICLE::ROLL_DOWN_WINDOW "h,i32->", TASK::TASK_HANDS_UP "h,i32,h,i32,i32->",
-- VEHICLE::SET_VEHICLE_DOOR_OPEN "h,i32,b,b->",
-- VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO "h,i32->f32",
-- TASK::TASK_TURN_PED_TO_FACE_COORD "h,v3,i32->". A log line goes out before
-- each native's first call in a session ("first call of ..."): a hang then
-- shows which one it was.
local HighRisk = {}

local PROMPT_KIND = 0x86466347
local NO_ENTITY = string.rep("\0", 16)
local HANDS_UP = 2 -- _TASK_INTIMIDATED_2 reaction: standing, hands up (police_duty's ORDER_TYPES)
local WALK_STOP_M, WALK_SPEED = 4.0, 1.0 -- TASK_GO_TO_ENTITY: this near you, walking
local NEAR_M = 6.5 -- walked this near: kneel next
local WALK_POLLS = 40 -- 20 s to walk to you; then kneel wherever they are
local OUT_POLLS = 14 -- getting out: the leave task again after this long
-- Out of the car they stand where they are until the next command (TASK::TASK_STAND_STILL
-- "h,i32->", police_duty's): live 2026-12-15 a driver out with no task got back in before
-- the hands command.
local OUT_HOLD_MS = 60000
local REFUSALS = 2 -- a refusing driver stays put this many times
local REMAKE_POLLS = 10 -- a prompt the game dropped is made again
local PROMPT = false -- the game's world prompt as a second way to press (on the game's interact button)
local Settings: any = require("viduty/settings")
local TRAFFIC_KEY: string = if type(Settings.traffic_key) == "string" and Settings.traffic_key ~= "" then string.upper(Settings.traffic_key) else "T"
local KEY = "{tap D-pad down|" .. TRAFFIC_KEY .. "}" -- the loudspeaker key, as hud.luau writes key names
local WALKUP_M = 6.0 -- on foot this near them before the walk command: a risk
local WALKUP_STEP_M = 2.0 -- and at least this much nearer than where you got out
local DRIVER_DOOR, DRIVER_WINDOW = 0, 0
local SEAT_HANDS = true -- false: no hands-up task on a seated driver (TASK_HANDS_UP)
local SEAT_HANDS_MS = 60000 -- hands up in the seat, until told to get out
local TURN_MS = 1500
local CHANCES = { -- how a driver takes it: stolen car / gave up after a chase
	fresh = { bolt = 0.08, flee = 0.08, fight = 0.04, refuse = 0.15 },
	caught = { bolt = 0.0, flee = 0.05, fight = 0.0, refuse = 0.10 },
}
-- You walk up early: what they do, by how they'd have taken the commands
-- (in the car: drive off, come at you; out of it: run, come at you).
local WALKUP = {
	comply = { go = 0.15, fight = 0.10 },
	other = { go = 0.35, fight = 0.25 },
}

-- The commands, in order: the prompt's words, the talk row's, what you say,
-- and your voice's line (radio.luau LINES).
local STEPS = {
	{ key = "engine", words = "Loudspeaker: engine off", row = "Command: engine off", say = "Driver! Turn off the engine, now!", voice = "hr_engine" },
	{ key = "keys", words = "Loudspeaker: keys out", row = "Command: keys out", say = "Window down! Drop the keys out and show me your hands!", voice = "hr_keys" },
	{ key = "out", words = "Loudspeaker: step out", row = "Command: step out", say = "Driver! Open the door from the outside and step out slowly!", voice = "hr_out" },
	{ key = "hands", words = "Loudspeaker: hands up", row = "Command: hands up", say = "Hands up where I can see them!", voice = "hr_hands" },
	{ key = "walk", words = "Loudspeaker: walk to me", row = "Command: walk to me", say = "Walk towards my voice, slowly! Keep your hands where I can see them!", voice = "hr_walk" },
	{ key = "kneel", words = "Loudspeaker: kneel", row = "Command: kneel", say = "Stop! Turn around and get down on your knees!", voice = "hr_kneel" },
}
HighRisk.STEPS = STEPS
local WALK_STEP = 5 -- from this command on they come to you: no walk-up risk

local function signed(h: number): number
	return if h >= 0x80000000 then h - 0x100000000 else h
end

local function words_buffer(text: string): buffer
	local b = buffer.create(#text + 1) -- zero-filled: NUL-ended
	buffer.writestring(b, 0, text)
	return b
end

local HIT_DROP = 0.15 -- of their health lost since it began: hit

type Run = {
	car: string,
	driver: string,
	lead: string?, -- your car: the prompt sits there
	how: string, -- comply, refuse, bolt, flee, fight
	rand: (n: number?) -> number, -- this stop's own random numbers (Roadside.stream)
	step: number, -- the next command's index in STEPS
	refused: number,
	waiting: string?, -- out (getting out), walk (walking to you)
	polls: number, -- since the wait began
	prompt: number?,
	hinted: number?, -- the step whose hint is on the line
	done: boolean, -- the prompt's completed flag last poll
	px: number, py: number, pz: number, -- where the prompt is
	remake: number,
	walked: boolean, -- the walk-up risk has been rolled
	foot_at: number?, -- how far from them you were when first on foot
	keys_look: number, -- polls until the driver is read back after the keys command
	engine_look: number, -- polls until the engine is read back; 0: not waiting
	door_look: number, -- the same for the driver's door
	by: string?, -- the officer giving the commands (backup.luau takes a stop over), else you
	by_name: string?, -- their unit's call sign
	hp0: number?, -- the driver's health when it began (shot after that: it's over)
}

-- ctx: call, log, status(text), position(entity), seated(person),
-- distance(a, b), vise, storage (traffic's part storage), stream(key) (Roadside.stream:
-- random numbers that leave math.random's sequence alone),
-- release_car() (end the halt hold), bolt(line) (they drive off: traffic's chase; the line says how),
-- finish(why) (the stop is over: traffic's end_stop), kneel(driver), resist(driver, how),
-- say(line, by) (your voice; by: that officer's), rows(driver, rows or nil) (their talk list's rows),
-- on_foot(me) (you're not in a vehicle), call_off() (an ordinary stop from
-- here on), engine_off() (traffic starts it again before they drive anywhere),
-- cover(on, driver, car) (backup on scene covers: police.high_risk), card(title, short, body).
function HighRisk.new(ctx: any)
	local log, vise = ctx.log, ctx.vise
	local last_text = "" -- the last line shown, for the next command's hint after it
	local function status(text: string)
		last_text = text
		ctx.status(text)
	end
	local run: Run? = nil
	local words: { [string]: buffer } = {}
	for _, step in STEPS do
		words[step.key] = words_buffer(step.words)
	end
	-- A line before a native's first call in this session: a hang then shows which.
	local called: { [string]: boolean } = {}
	local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
		if not called[name] then
			called[name] = true
			log("high-risk: first call of " .. name)
		end
		return ctx.call(name, sig, ...)
	end

	local function remove_prompt(r: Run)
		local id = r.prompt
		r.prompt = nil
		if id ~= nil then
			call("PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", id)
			ctx.storage.remove("hr_prompt")
		end
	end

	-- Their talk list while the stop runs: the next command, or back to a normal stop.
	local function give_rows(r: Run)
		local step = STEPS[r.step]
		local rows = {}
		if step ~= nil and r.waiting == nil then
			table.insert(rows, { key = "hr_next", words = step.row })
		end
		table.insert(rows, { key = "hr_off", words = "Deal with them as a normal stop" })
		ctx.rows(r.driver, rows)
	end

	local function make_prompt(r: Run)
		remove_prompt(r)
		give_rows(r)
		local step = STEPS[r.step]
		if step == nil or r.waiting ~= nil then
			return
		end
		if not PROMPT then
			-- The next command on the line, once per command (no prompt to make again).
			r.remake = math.huge
			if r.hinted ~= r.step then
				r.hinted = r.step
				ctx.status((if last_text ~= "" then last_text .. " " else "") .. "Next: " .. KEY .. " " .. step.words .. ".")
			end
			return
		end
		local ok, id = call("PLAYER::_REGISTER_STANDALONE_INTERACTION", "i32,v3,h,v3,b,b,i32,b->i32",
			signed(PROMPT_KIND), r.px, r.py, r.pz, NO_ENTITY, 0, 0, 0, false, false, 0, false)
		if not ok or type(id) ~= "number" or id == 0 then
			r.remake = REMAKE_POLLS
			log("high-risk: the game made no loudspeaker prompt: " .. tostring(id))
			return
		end
		call("VISE::_SET_INTERACTION_PROMPT_TEXT", "i32,buf->", id, words[step.key])
		if not call("PLAYER::_GRANT_INTERACTION", "i32->", id) then
			call("PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", id)
			r.remake = REMAKE_POLLS
			return
		end
		r.prompt = id
		r.done = false
		ctx.storage.set("hr_prompt", id)
	end

	local hr = {}

	-- AFK runs and tests: the next stop's driver takes it this way.
	local forced: string? = nil
	local forced_walkup: string? = nil
	vise.events.on("afk.highrisk", function(p: any)
		if type(p) == "table" then
			forced = if type(p.how) == "string" then p.how else forced
			forced_walkup = if type(p.walkup) == "string" then p.walkup else forced_walkup -- go, fight, watch
		end
	end)

	-- A reload leaves no prompt behind (natives work from the first tick on).
	function hr.clean()
		local id = ctx.storage.get("hr_prompt")
		if type(id) == "number" then
			ctx.call("PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", id)
			ctx.storage.remove("hr_prompt")
		end
	end

	function hr.active(driver: string?): boolean
		local r = run
		return r ~= nil and (driver == nil or r.driver == driver)
	end

	-- The stop is high-risk from now on. why: the line saying so; short: the
	-- card's. caught: they gave up after a chase. bolt: a driver who drives
	-- off when it comes to it (traffic's walk-up bolter).
	function hr.start(car: string, driver: string, lead: string?, me: string, why: string, short: string, caught: boolean, bolt: boolean)
		local c = if caught then CHANCES.caught else CHANCES.fresh
		local rand = ctx.stream(driver .. car .. "high-risk")
		local roll = rand()
		local how = if forced ~= nil then forced
			elseif bolt then "bolt"
			elseif roll < c.bolt then "bolt"
			elseif roll < c.bolt + c.flee then "flee"
			elseif roll < c.bolt + c.flee + c.fight then "fight"
			elseif roll < c.bolt + c.flee + c.fight + c.refuse then "refuse" else "comply"
		local at = if lead ~= nil and vise.native.handle_valid(lead) and (ctx.distance(lead, car) or 99) < 40 then lead else me
		local px, py, pz = ctx.position(at)
		forced = nil
		local r: Run = { car = car, driver = driver, lead = lead, how = how, rand = rand, step = 1, refused = 0, waiting = nil, polls = 0,
			prompt = nil, done = false, px = px or 0, py = py or 0, pz = pz or 0, remake = 0, hinted = nil, walked = false, foot_at = nil, keys_look = 0,
			engine_look = 0, door_look = 0 }
		run = r
		last_text = ""
		make_prompt(r)
		ctx.cover(true, driver, car)
		ctx.say("hr_start")
		ctx.card("High-risk stop", short, why .. " Stay back by your car and give the loudspeaker commands one by one with " .. KEY .. ".")
		log(string.format("high-risk stop (%s): driver will %s; prompt %s at %s, %.0f m from them", why, how, tostring(r.prompt),
			if at == me then "you" else "your car", ctx.distance(at, car) or -1))
	end

	-- Ends it without a word (the stop ended some other way).
	function hr.stop(why: string)
		local r = run
		if r ~= nil then
			run = nil
			remove_prompt(r)
			ctx.rows(r.driver, nil)
			ctx.cover(false, r.driver, r.car)
			log("high-risk stop over: " .. why)
		end
	end

	local function finish(r: Run, why: string)
		hr.stop(why)
		ctx.finish("high-risk: " .. why)
	end

	-- They run or come at you: police_duty's resist takes them, the stop ends.
	local function resists(r: Run, how: string, why: string)
		local driver = r.driver
		hr.stop(why)
		ctx.resist(driver, how)
		ctx.finish("high-risk: the driver resisted (" .. how .. ")")
	end

	-- The next command (a press of the prompt, T, a tap of D-pad down or the talk row).
	local function command(r: Run, me: string)
		local step = STEPS[r.step]
		if step == nil then
			return
		end
		local you = if r.by ~= nil then "the officer" else "you"
		if r.waiting ~= nil then
			-- Every press gets an answer.
			status(if r.waiting == "out" then "Wait: they're getting out." else "Wait: they're walking to " .. you .. ".")
			return
		end
		local said = (if r.by ~= nil then (r.by_name or "Officer") else "You") .. ": \"" .. step.say .. "\""
		-- Back in the car since the step-out command (it was unlocked, or they
		-- never got clear): that command again, not a walk task on a driver
		-- (live 2026-12-11 04:0x: one drove off 90 m on "walk towards me").
		if (step.key == "hands" or step.key == "walk" or step.key == "kneel") and ctx.seated(r.driver) then
			for i, st in STEPS do
				if st.key == "out" then
					r.step = i
				end
			end
			log("high-risk: the driver is back in the car at the " .. step.key .. " command: the step-out command again")
			status("They're back in the car! Give the step-out command again.")
			make_prompt(r)
			return
		end
		log("high-risk: " .. step.key .. " (" .. r.how .. ")")
		ctx.say(step.voice, r.by)
		if step.key == "engine" then
			if r.how == "bolt" and r.rand() < 0.5 then
				hr.stop("they drove off at the engine command")
				ctx.bolt(said .. " The engine roars. They're going!")
				return
			end
			-- Off at once, and not started again by the driver's own driving.
			call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", r.car, false, true, true)
			ctx.engine_off()
			r.engine_look = 2
			status(said .. " The engine goes quiet.")
		elseif step.key == "keys" then
			call("VEHICLE::ROLL_DOWN_WINDOW", "h,i32->", r.car, DRIVER_WINDOW)
			if SEAT_HANDS then
				call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", r.driver, SEAT_HANDS_MS, me, -1, 0)
			end
			r.keys_look = 2
			status(said .. " The window comes down, the keys drop onto the road, and their hands come up.")
		elseif step.key == "out" then
			if r.how == "bolt" then
				hr.stop("they drove off at the step-out command")
				ctx.bolt(said .. " They floor it!")
				return
			end
			if r.how == "refuse" and r.refused < REFUSALS then
				r.refused += 1
				ctx.say("hr_again", r.by)
				status(said .. " Nobody moves. Give the command again.")
				r.hinted = nil -- the key again on the line
				make_prompt(r) -- a new prompt: a fresh press, however the game keeps the old one's flag
				return
			end
			ctx.release_car()
			call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", r.driver, 0, 0)
			r.waiting, r.polls = "out", 0
			status(said .. " The door opens.")
		elseif step.key == "hands" then
			if r.how == "flee" or r.how == "fight" then
				status(said .. if r.how == "flee" then " They run for it!" else " They come at you!")
				resists(r, r.how, "they " .. (if r.how == "flee" then "ran" else "fought") .. " once out")
				return
			end
			call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", r.driver, me, HANDS_UP, false, false, false, false, false)
			status(said .. " Their hands go up.")
		elseif step.key == "walk" then
			call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", r.driver, me, -1, WALK_STOP_M, WALK_SPEED)
			r.waiting, r.polls = "walk", 0
			status(said .. " They start towards " .. you .. ".")
		elseif step.key == "kneel" then
			status(said .. " Now walk up and cuff them: Interact, then Arrest.")
			ctx.kneel(r.driver)
			finish(r, "on their knees")
			return
		end
		r.step += 1
		make_prompt(r)
	end

	-- T / a tap of D-pad down, through traffic.
	local pressed = false
	function hr.press()
		pressed = true
		if run ~= nil then
			run.by = nil -- you: the commands are yours again
		end
	end

	-- A row of their talk list (police.traffic_pick): true when it was ours.
	-- by: an officer giving the command (backup.luau), with their unit's call sign; nil: you.
	function hr.pick(button: string, by: string?, by_name: string?): boolean
		local r = run
		if r == nil or (button ~= "hr_next" and button ~= "hr_off") then
			return false
		end
		if button == "hr_next" then
			pressed = true
			r.by, r.by_name = by, by_name
		else
			hr.stop("you dealt with them as a normal stop")
			ctx.call_off()
		end
		return true
	end

	-- You're on foot near them before they've been told to come to you.
	local function walked_up(r: Run, d: number)
		r.walked = true
		local seated = ctx.seated(r.driver)
		local odds = if r.how == "comply" then WALKUP.comply else WALKUP.other
		local roll = r.rand()
		local what = if roll < odds.go then "go" elseif roll < odds.go + odds.fight then "fight" else "watch"
		if forced_walkup ~= nil then
			what = forced_walkup
			forced_walkup = nil
		end
		log(string.format("high-risk: you walked up (%.1f m, they're %s, step %d): they %s", d, if seated then "in the car" else "out of it", r.step,
			if what == "go" then (if seated then "drive off" else "run") elseif what == "fight" then "come at you" else "only watch you"))
		if what == "go" and seated then
			hr.stop("you walked up: they drove off")
			ctx.bolt("You walked up on a high-risk stop: they floor it!")
		elseif what == "go" then
			status("You walked up on a high-risk stop: they run for it!")
			resists(r, "flee", "you walked up: they ran")
		elseif what == "fight" then
			ctx.say("hr_weapon")
			status(if seated then "You walked up on a high-risk stop: the door flies open and they come at you!"
				else "You walked up on a high-risk stop: they come at you!")
			resists(r, "fight", "you walked up: they fought")
		else
			status("You're in the open, and they're watching you. Get back to your car, or Interact on them to give the next command here.")
		end
	end

	-- Every poll while it runs.
	function hr.poll(me: string)
		local r = run
		if r == nil then
			return
		end
		if not vise.native.handle_valid(r.driver) or not vise.native.handle_valid(r.car) then
			hr.stop("the driver or car is gone")
			return
		end
		-- Shot or badly hurt once it began (live 2026-12-15: you shot a driver with a gun and the
		-- commands went on, a 20 s walk back and the kneel, before an officer went to them).
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", r.driver)
		local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", r.driver)
		if ok_h and ok_m and type(h) == "number" and type(m) == "number" and m > 0 then
			if r.hp0 == nil then
				r.hp0 = h
			elseif h <= 0 or h < r.hp0 - m * HIT_DROP then
				log(string.format("high-risk: the driver is hit (health %d%%, %d%% when it began)", math.floor(h / m * 100),
					math.floor((r.hp0 or h) / m * 100)))
				finish(r, "the driver is hit")
				return
			end
		end
		-- What the game says after a command.
		if r.engine_look > 0 then
			r.engine_look -= 1
			if r.engine_look == 0 then
				local ok, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", r.car)
				log("high-risk: read back: engine running " .. (if ok then tostring(running) else "?"))
			end
		end
		if r.keys_look > 0 then
			r.keys_look -= 1
			if r.keys_look == 0 then
				log("high-risk: read back: after the keys command the driver is seated " .. tostring(ctx.seated(r.driver)))
			end
		end
		if r.door_look > 0 then
			r.door_look -= 1
			if r.door_look == 0 then
				local ok, ratio = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", r.car, DRIVER_DOOR)
				log(string.format("high-risk: read back: driver's door open %s, driver seated %s",
					if ok and type(ratio) == "number" then string.format("%.2f", ratio) else "?", tostring(ctx.seated(r.driver))))
			end
		end
		if not r.walked and r.step <= WALK_STEP and ctx.on_foot(me) then
			-- Nearer than where you got out, too: parked close isn't walking up.
			local d = ctx.distance(me, r.driver)
			if d ~= nil and r.foot_at == nil then
				r.foot_at = d
			end
			if d ~= nil and d < math.min(WALKUP_M, (r.foot_at or d) - WALKUP_STEP_M) then
				walked_up(r, d)
				if run ~= r then
					return
				end
			end
		end
		-- The prompt's press: its completed flag going true.
		local press = pressed
		pressed = false
		if r.prompt ~= nil then
			local ok, completed = call("PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED", "i32->b", r.prompt)
			local now = ok and completed == true
			if now and not r.done then
				press = true
				r.by = nil
			end
			r.done = now
		elseif r.waiting == nil and STEPS[r.step] ~= nil then
			r.remake -= 1
			if r.remake <= 0 then
				make_prompt(r)
			end
		end
		if r.waiting == "out" then
			r.polls += 1
			if not ctx.seated(r.driver) then
				r.waiting = nil
				-- Their door stands open behind them, and nobody gets back in (locked).
				call("VEHICLE::SET_VEHICLE_DOOR_OPEN", "h,i32,b,b->", r.car, DRIVER_DOOR, false, false)
				if ctx.lock ~= nil then
					ctx.lock(r.car, true, "high-risk: they're out")
				end
				call("TASK::TASK_STAND_STILL", "h,i32->", r.driver, OUT_HOLD_MS)
				r.door_look = 2
				log(string.format("high-risk: out of the car after %.1f s", r.polls * 0.5))
				status(if PROMPT then "They're out. Next: hands up." else "They're out.")
				make_prompt(r) -- (the next command's hint goes after the line)
			elseif r.polls % OUT_POLLS == 0 then
				call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", r.driver, 0, 0)
			end
			return
		end
		-- The commands' voice: an officer giving them (backup.luau), else you.
		local cmd_me = me
		if r.by ~= nil and vise.native.handle_valid(r.by) then
			cmd_me = r.by
		end
		if r.waiting == "walk" then
			r.polls += 1
			local d = ctx.distance(r.driver, cmd_me) or 0
			if d <= NEAR_M or r.polls >= WALK_POLLS then
				r.waiting = nil
				-- They turn away from you: a point on from them, on your line to them.
				local mx, my = ctx.position(cmd_me)
				local dx, dy, dz = ctx.position(r.driver)
				if mx ~= nil and my ~= nil and dx ~= nil and dy ~= nil and dz ~= nil then
					call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", r.driver, dx + (dx - mx) * 3, dy + (dy - my) * 3, dz, TURN_MS)
				end
				local you = if cmd_me ~= me then "the officer" else "you"
				log(string.format("high-risk: walked to %.1f m from %s in %.1f s", d, you, r.polls * 0.5))
				status(if PROMPT then "Close enough: they turn away from " .. you .. ". Next: down on their knees."
					else "Close enough: they turn away from " .. you .. ".")
				make_prompt(r)
			end
			return
		end
		if press then
			command(r, cmd_me)
		end
	end

	return hr
end

return HighRisk
