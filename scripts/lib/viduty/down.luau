--!strict
-- Officer down (backup.luau polls it every tick while you're on duty).
--
-- Shot or beaten on duty, you go down instead of dying. When your health falls to
-- DOWN_SHARE of your maximum you're held there (ENTITY::SET_ENTITY_INVINCIBLE, live on
-- the player in the AFK probes; ENTITY::SET_ENTITY_HEALTH, live): you collapse with the
-- game's own downed clip (gameplay@ai_getup ... to_downed@semiconscious@gut, OpenRAGE) and
-- lie on your back hurt (the game's lying scenario, onback@exhausted, looped). "Officer
-- down" goes out: a patrol unit and an ambulance come code three. The medics heal you
-- (backup.luau's ems care sets your health to full), or an officer on scene kneels and
-- gives first aid (backup.luau's takedown first aid, 20 s) and you get up at AID_SHARE:
-- the game's own get-up from semiconscious. Nobody able to come, you patch yourself up after HOLD_MAX_MS.
-- Hold Backspace or B (Circle) GIVE_UP_MS to give up: the game's normal death.
--
-- Scripts only: one big hit between two ticks can still take you from above the line
-- to dead; DOWN_SHARE is set high enough that ordinary shots land on it first.

local Clips = require("viduty/clips")

local Down = {}

local EMPTY_HANDLE = string.rep("\0", 16)

local DOWN_SHARE = 0.30 -- you go down at this share of your maximum health
local RISE_SHARE = 0.85 -- back over this share (the medics): you get up
local SELF_SHARE = 0.35 -- patched up yourself: this share
local AID_SHARE = 0.55 -- an officer's first aid: this share
local HOLD_MAX_MS = 150000 -- nobody came: you patch yourself up after this (the medics can take 2 min to walk in)
local GIVE_UP_MS = 2000 -- held this long: you give up
local FALL_MS = 3000 -- the collapse clip (gut_to_back_05 is 3.13 s), then the lying loop
local RISE_MS = 9000 -- the get-up clip (idle_turn_fwd_45 is 9.5 s), then you're up
local AGAIN_MAX = 12 -- the lying loop given again at most this often (it stopped)
local CHECK_MS = 500
local LOOPED = 0x20 -- clips.luau's player flag: looped
local ONCE = 0

export type Ctx = {
	call: (string, string, ...any) -> (boolean, any, any, any),
	log: (string) -> (),
	vise: any,
	line: (string) -> (),
	notify: (title: string, body: string, short: string?) -> (),
	radio: (say: string) -> (),
	request: (me: string, kind: string, code3: boolean, person: string?) -> boolean,
	first_aid: (me: string) -> (), -- an officer on scene comes to you for first aid
	aided: () -> boolean, -- that first aid is over (once)
	clear_aid: (me: string) -> (), -- you're up: no first aid any more
}

function Down.new(ctx: Ctx)
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local clips = Clips.new(call, log, true)
	local CLIP = {
		fall = { dict = vise.joaat("gameplay@ai_getup@male_generic@enter@to_downed@semiconscious@gut@idle"), clip = vise.joaat("gut_to_back_05") },
		lie = { dict = vise.joaat("ambient@scenarios@lying@ground@onback@exhausted@male_a@average@base"), clip = vise.joaat("base") },
		rise = { dict = vise.joaat("gameplay@ai_getup@male_generic@exit@from_semiconscious@gut@back@idle"), clip = vise.joaat("idle_turn_fwd_45") },
	}

	local d: any = nil -- the down state: { step, since, hold, again, held_ms, quiet }
	local last_check = 0
	local loaded = false

	local function health(me: string): (number?, number?)
		local ok_h, h = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", me)
		local ok_m, m = call("PED::GET_PED_MAX_HEALTH", "h->i32", me)
		if not ok_h or not ok_m or type(h) ~= "number" or type(m) ~= "number" or m <= 0 then
			return nil, nil
		end
		return h, m
	end

	local function set_health(me: string, h: number)
		call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", me, math.floor(h), EMPTY_HANDLE, false, false)
	end

	local function dead(me: string): boolean
		local _, yes = call("ENTITY::IS_ENTITY_DEAD", "h->b", me)
		return yes == true
	end

	local function in_vehicle(me: string): boolean
		local _, yes = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", me, false)
		return yes == true
	end

	-- The three clip sets, asked for early so the collapse plays the moment you go down.
	local function preload()
		local all = true
		for _, c in CLIP do
			if clips.ready(c.dict, true) ~= "ready" then
				all = false
			end
		end
		loaded = all
	end

	local function stop_all(me: string)
		for _, c in CLIP do
			if clips.playing(me, c.dict, c.clip) then
				clips.stop(me, c.dict, c.clip)
			end
		end
	end

	local function go_down(me: string, now: number, h: number, m: number)
		d = { step = "fall", since = now, hold = 0, again = 0, held_ms = 0 }
		call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", me, true)
		set_health(me, m * DOWN_SHARE)
		local car = in_vehicle(me)
		if not car and clips.ready(CLIP.fall.dict, true) == "ready" then
			clips.play(me, CLIP.fall.dict, CLIP.fall.clip, ONCE)
		end
		log(string.format("officer down: you're down (health %d of %d%s); held at %d%%", h, m,
			if car then ", in a vehicle" else "", math.floor(DOWN_SHARE * 100)))
		ctx.notify("Officer down", "You're hit and down. Help is coming: a unit and an ambulance, code three. Hold Backspace or B to give up.",
			"You're down. Help is coming.")
		ctx.radio("backup") -- your own "need backup" line (radio.luau LINES)
		local unit = ctx.request(me, "patrol", true, nil)
		local ems = ctx.request(me, "ems", true, me)
		d.help = unit or ems
		log(string.format("officer down: patrol unit %s, ambulance %s", if unit then "coming" else "none free", if ems then "coming" else "none free"))
	end

	local function get_up(me: string, now: number, why: string)
		call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", me, false)
		ctx.clear_aid(me)
		stop_all(me)
		if not in_vehicle(me) and clips.ready(CLIP.rise.dict, true) == "ready" then
			clips.play(me, CLIP.rise.dict, CLIP.rise.clip, ONCE)
			d = { step = "rise", since = now }
		else
			d = nil
		end
		log("officer down: you get up (" .. why .. ")")
	end

	local function give_up(me: string)
		log("officer down: you gave up")
		stop_all(me)
		call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", me, false)
		d = nil
		ctx.clear_aid(me)
		set_health(me, 0)
	end

	local function giving_up(): boolean
		local key = vise.input ~= nil and vise.input.is_down ~= nil and vise.input.is_down("BACKSPACE")
		local pad = vise.input ~= nil and vise.input.pad_is_down ~= nil and vise.input.pad_is_down("B")
		return key == true or pad == true
	end

	local api = {}

	function api.active(): boolean
		return d ~= nil and d.step ~= "rise"
	end

	-- Every tick while on duty. `now` in ms.
	function api.tick(me: string, now: number, dt: number)
		if dead(me) then
			if d ~= nil then
				log("officer down: you died anyway")
				call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", me, false)
				d = nil
			end
			return
		end
		if d == nil then
			if not loaded and now - last_check >= CHECK_MS then
				last_check = now
				preload()
			end
			local h, m = health(me)
			if h ~= nil and m ~= nil and h > 0 and h <= m * DOWN_SHARE then
				go_down(me, now, h, m)
			end
			return
		end
		if d.step == "rise" then
			if now - d.since >= RISE_MS then
				stop_all(me)
				d = nil
				log("officer down: you're back on your feet")
			end
			return
		end
		-- Down: give up held, the medics healed you, or nobody came.
		if giving_up() then
			d.held_ms += dt
			if d.held_ms >= GIVE_UP_MS then
				give_up(me)
				return
			end
		else
			d.held_ms = 0
		end
		local h, m = health(me)
		if h ~= nil and m ~= nil then
			if h >= m * RISE_SHARE then
				ctx.line("The medics got you back on your feet.")
				get_up(me, now, "the medics healed you")
				return
			elseif h < m * DOWN_SHARE then
				set_health(me, m * DOWN_SHARE)
			end
			if now - d.since >= HOLD_MAX_MS then
				set_health(me, m * SELF_SHARE)
				ctx.line("Nobody reached you. You patch yourself up and get to your feet.")
				get_up(me, now, "nobody came; patched up yourself")
				return
			end
		end
		if ctx.aided() then
			if h ~= nil and m ~= nil and h < m * AID_SHARE then
				set_health(me, m * AID_SHARE)
			end
			ctx.line("An officer patched you up. Back on your feet.")
			get_up(me, now, "an officer's first aid")
			return
		end
		if now - d.since < FALL_MS or in_vehicle(me) then
			return
		end
		if d.step ~= "lie" then
			ctx.first_aid(me) -- once you're on the ground
		end
		d.step = "lie"
		if now - (d.checked or 0) < CHECK_MS then
			return
		end
		d.checked = now
		if not clips.playing(me, CLIP.lie.dict, CLIP.lie.clip) and d.again < AGAIN_MAX then
			if clips.ready(CLIP.lie.dict, true) == "ready" then
				d.again += 1
				clips.play(me, CLIP.lie.dict, CLIP.lie.clip, LOOPED)
				if d.again == 1 then
					log("officer down: lying hurt on your back")
				end
			end
		end
	end

	-- Off duty or the script going away: never leave you invincible.
	function api.reset(me: string?)
		if d ~= nil and me ~= nil then
			call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", me, false)
			stop_all(me)
			log("officer down: cleared (off duty)")
		end
		d = nil
	end

	return api
end

return Down
