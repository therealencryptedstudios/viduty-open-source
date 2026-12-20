-- viDuty pursuits: the thinking of a fleeing driver. Plain logic, no game calls, so every
-- rule is a test case (tools/viduty_pursuit_brain_check.luau). pursuit.luau does the driving.
--   Brain.roll    who is driving: careful, fast or wild; nerve; armed; hides; bails; rams
--   Brain.decide  what they do now: run, shake you off, go round police ahead, lie low,
--                 ram their way out, bail on foot or give up (kept until things change)
--   Brain.pace    how fast, and which driving style
--   Brain.shoot   whether a burst of shots starts or stops (the driver one-handed, or
--                 the passengers): only an armed car, only with you close behind or beside
-- Why (user 2026-12-17): runners "hit the brakes for no reason": the game's flee task kept
-- re-planning with you close behind. They now drive to a far escape point that only changes
-- when the brain decides, so speed only changes for a reason.
local Brain = {}

-- Pace (m/s) by style, and driving style keys pursuit.luau turns into drive flags.
Brain.TOP = { careful = 26.0, fast = 32.0, wild = 38.0 }
Brain.LIE_LOW_V = 15.0 -- blending in: a normal driver's pace, at the lights
Brain.RAM_V = 30.0
Brain.EASE_M, Brain.EASE_PART = 140.0, 0.85 -- a big lead: a little off the limit (fewer wrecks)

-- Shaking you off: right behind them this long, they take a hard turn.
Brain.CLOSE_M = 30.0
Brain.SHAKE_AFTER_S = 10.0
Brain.SHAKE_GAP_S = 18.0
Brain.TURN_S = 6.0 -- a shake or a go-round lasts this long, then a new run
-- Police ahead: a unit this near in front of them (within AHEAD_DEG of their way).
Brain.AHEAD_M = 110.0
Brain.AHEAD_DEG = 35.0
Brain.AROUND_GAP_S = 6.0
-- Lying low: this far ahead for this long, a driver who hides slows to blend in; seen
-- this near again, they floor it.
Brain.LOW_M = 120.0
Brain.LOW_AFTER_S = 3.0
Brain.SEEN_M = 70.0
-- Boxed in: slow (under BOXED_V) with you or a unit right on them this long.
Brain.BOXED_V = 4.0
Brain.BOXED_S = 4.0
Brain.RAM_S = 3.0
-- Nerve: what's left of it. Under BREAK with you near, they give up (or bail).
Brain.BREAK = 0.12
Brain.GIVE_UP_NEAR_M = 45.0
Brain.ENGINE_DONE = 0.3 -- the engine this far gone with you near: out and run, or give up
-- Shooting.
Brain.SHOOT_FROM_S = 8.0 -- not in the first seconds
Brain.SHOOT_MIN_M, Brain.SHOOT_MAX_M = 6.0, 40.0
Brain.SHOOT_STOP_M = 50.0
Brain.BURST_S = { 3.0, 5.0 }
Brain.SHOOT_GAP_S = { 9.0, 18.0 }
Brain.MAX_BURSTS = 6

export type Persona = {
	style: string, -- "careful" | "fast" | "wild"
	top: number,
	nerve: number, -- 0.35 .. 1
	armed: boolean, -- the driver has a gun
	shooters: number, -- armed passengers
	hides: boolean, -- would rather lie low than outrun you
	bails: boolean, -- runs on foot when the car is done
	rams: boolean, -- boxed in, rams their way out (once)
	gives_up_at: number?, -- seconds into the chase they've had enough (nil: never by time)
}

-- rand(): 0..1. o: armed (the driver), shooters (armed passengers), wanted (a serious crime).
function Brain.roll(rand: () -> number, o: { armed: boolean?, shooters: number?, wanted: boolean? }?): Persona
	local opts = o or {}
	local r = rand()
	local style = if r < 0.25 then "careful" elseif r < 0.8 then "fast" else "wild"
	local armed = opts.armed == true
	local shooters = opts.shooters or 0
	local nerve = 0.35 + rand() * 0.65
	if opts.wanted or armed or shooters > 0 then
		nerve = math.min(1, nerve + 0.15)
	end
	local p: Persona = {
		style = style,
		top = Brain.TOP[style] * (0.95 + rand() * 0.1),
		nerve = nerve,
		armed = armed,
		shooters = shooters,
		hides = rand() < (if style == "careful" then 0.7 elseif style == "fast" then 0.45 else 0.15),
		bails = rand() < 0.5,
		rams = (armed or style == "wild") and rand() < 0.35,
		gives_up_at = nil,
	}
	if rand() < (if p.nerve < 0.6 then 0.5 else 0.2) then
		p.gives_up_at = 60 + rand() * 100
	end
	return p
end

export type View = {
	t: number, -- seconds into the chase
	d: number, -- m from you
	v: number, -- their speed
	behind: boolean?, -- you're behind them
	unit_ahead_m: number?, -- the nearest police unit in front of them
	units_close: number?, -- units (not you) within 30 m
	slow_near_s: number?, -- seconds slow with you or a unit right on them
	engine: number?, -- 0..1
}

export type Memory = {
	plan: string?,
	since: number?,
	close_since: number?,
	far_since: number?,
	last_shake: number?,
	last_around: number?,
	rammed: boolean?,
	shoot_until: number?,
	next_shot: number?,
	bursts: number?,
}

function Brain.memory(): Memory
	return {}
end

-- Their nerve now: the rolled nerve, worn down by units around them, a hurt car and time.
function Brain.nerve(p: Persona, v: View): number
	local n = p.nerve
	n -= 0.12 * (v.units_close or 0)
	n -= (1 - (v.engine or 1)) * 0.5
	n -= math.min(v.t, 300) / 300 * 0.25
	return n
end

local function set(m: Memory, plan: string, t: number): boolean
	if m.plan == plan then
		return false
	end
	m.plan, m.since = plan, t
	return true
end

-- What they do now: plan, why, and whether it's a new plan (a new way to drive).
function Brain.decide(p: Persona, m: Memory, v: View): (string, string, boolean)
	local t = v.t
	-- How long you've been right behind them, or far back.
	if v.d <= Brain.CLOSE_M then
		m.close_since = m.close_since or t
	else
		m.close_since = nil
	end
	if v.d >= Brain.LOW_M then
		m.far_since = m.far_since or t
	else
		m.far_since = nil
	end
	-- Boxed in.
	if (v.slow_near_s or 0) >= Brain.BOXED_S then
		if p.rams and not m.rammed then
			m.rammed = true
			return "ram", "boxed in: rams their way out", set(m, "ram", t)
		elseif m.plan ~= "ram" or t - (m.since or t) >= Brain.RAM_S then
			if p.bails then
				return "bail", "boxed in: out and running", set(m, "bail", t)
			end
			return "give_up", "boxed in: gives up", set(m, "give_up", t)
		end
	end
	if m.plan == "ram" and t - (m.since or t) < Brain.RAM_S then
		return "ram", "still ramming", false
	end
	-- The car is done.
	if (v.engine or 1) <= Brain.ENGINE_DONE and v.d < 80 then
		if p.bails then
			return "bail", "the car is done: out and running", set(m, "bail", t)
		end
		return "give_up", "the car is done: gives up", set(m, "give_up", t)
	end
	-- Had enough.
	if v.d < Brain.GIVE_UP_NEAR_M then
		if p.gives_up_at ~= nil and t >= p.gives_up_at then
			return "give_up", string.format("had enough after %.0f s", t), set(m, "give_up", t)
		end
		if Brain.nerve(p, v) < Brain.BREAK then
			return "give_up", "lost their nerve", set(m, "give_up", t)
		end
	end
	-- Police ahead: a new way, away from them.
	if v.unit_ahead_m ~= nil and v.unit_ahead_m <= Brain.AHEAD_M and t - (m.last_around or -math.huge) >= Brain.AROUND_GAP_S then
		m.last_around = t
		m.plan, m.since = "around", t
		return "around", string.format("a police car ahead at %.0f m", v.unit_ahead_m), true
	end
	-- A turn still being made.
	if (m.plan == "shake" or m.plan == "around") and t - (m.since or t) < Brain.TURN_S then
		return m.plan :: string, "still turning off", false
	end
	-- Far ahead and unseen a while: blend in. Seen again close: floor it.
	if m.plan == "lie_low" then
		if v.d > Brain.SEEN_M then
			return "lie_low", "still lying low", false
		end
		return "run", "seen again: floors it", set(m, "run", t)
	end
	if p.hides and m.far_since ~= nil and t - m.far_since >= Brain.LOW_AFTER_S then
		return "lie_low", string.format("%.0f m ahead: slows down to blend in", v.d), set(m, "lie_low", t)
	end
	-- Right behind them for a while: a hard turn to shake you off.
	if m.close_since ~= nil and t - m.close_since >= Brain.SHAKE_AFTER_S and t - (m.last_shake or -math.huge) >= Brain.SHAKE_GAP_S then
		m.last_shake = t
		m.close_since = t
		m.plan, m.since = "shake", t
		return "shake", string.format("you've been on them %.0f s: a hard turn", Brain.SHAKE_AFTER_S), true
	end
	if m.plan == "shake" or m.plan == "around" then
		return "run", "turned off: on to a new escape point", set(m, "run", t)
	end
	return "run", "running", set(m, "run", t)
end

-- How fast, and the style ("fast", "wild", "calm" or "ram").
function Brain.pace(p: Persona, plan: string, d: number): (number, string)
	if plan == "lie_low" then
		return Brain.LIE_LOW_V, "calm"
	elseif plan == "ram" then
		return Brain.RAM_V, "ram"
	end
	local v = p.top
	if d > Brain.EASE_M then
		v *= Brain.EASE_PART
	end
	if plan == "shake" or plan == "around" then
		v *= 0.9 -- a hard turn
	end
	return v, if p.style == "wild" then "wild" else "fast"
end

-- Shooting: "start" (a burst begins: who = "driver" or "passengers"), "stop", or nil.
function Brain.shoot(p: Persona, m: Memory, v: View, plan: string, rand: () -> number): (string?, string?)
	if not p.armed and p.shooters <= 0 then
		return nil, nil
	end
	local t = v.t
	if m.shoot_until ~= nil then
		if t >= m.shoot_until or v.d > Brain.SHOOT_STOP_M or plan == "lie_low" or plan == "give_up" or plan == "bail" then
			m.shoot_until = nil
			return "stop", nil
		end
		return nil, nil
	end
	if plan ~= "run" and plan ~= "shake" and plan ~= "around" then
		return nil, nil
	end
	if t < Brain.SHOOT_FROM_S or v.d < Brain.SHOOT_MIN_M or v.d > Brain.SHOOT_MAX_M then
		return nil, nil
	end
	local bursts = m.bursts or 0
	if bursts >= Brain.MAX_BURSTS or t < (m.next_shot or 0) then
		return nil, nil
	end
	-- The driver only shoots back at you behind them; passengers turn round in their seats.
	local who = if p.shooters > 0 then "passengers" elseif v.behind then "driver" else nil
	if who == nil then
		return nil, nil
	end
	m.bursts = bursts + 1
	m.shoot_until = t + Brain.BURST_S[1] + rand() * (Brain.BURST_S[2] - Brain.BURST_S[1])
	local gap = Brain.SHOOT_GAP_S[1] + rand() * (Brain.SHOOT_GAP_S[2] - Brain.SHOOT_GAP_S[1])
	m.next_shot = m.shoot_until + gap / math.max(p.nerve, 0.5)
	return "start", who
end

return Brain
