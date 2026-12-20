-- viDuty call kit: the thinking of a remade call's people. Plain logic, no game calls, so
-- every rule is a test case (tools/viduty_callkit_check.luau).
--   Brain.fair_time   how long a proper response takes from a distance: the call's clock
--   Brain.stage       what you find, from how late you are
--   Brain.notice      what someone could really see or hear -> unaware / uneasy / alerted
--   Brain.decide      what an offender does about it (kept until things really change)
--   Brain.driver      a waiting getaway driver
--   Brain.standoff    one holding a hostage: hold, walk out with them, let go, or fight
local Brain = {}

-- The clock.
Brain.ROUTE = 1.3 -- roads against a straight line
Brain.SPEED = 22.0 -- m/s: a brisk response
Brain.SLACK_S = 20.0
Brain.MIN_S = 45.0
-- How late you are (seconds past the fair time) when the scene is put in place.
Brain.LEAVING_S = 0.0 -- from here: they have the cash and head for the door
Brain.FLEEING_S = 12.0 -- from here: they're out, running or getting into a car
Brain.GONE_S = 40.0 -- from here: only the getaway is left, nearby
Brain.DRIVER_HOLD_S = 25.0 -- a waiting driver waits this long with police at the car before leaving the crew

-- Noticing.
Brain.SIREN_FAR_M = 180.0 -- a siren this near makes them uneasy
Brain.SIREN_NEAR_M = 70.0 -- and this near they know police are coming
Brain.LIGHTS_M = 60.0 -- a police car with its lights on, in view
Brain.CAR_M = 35.0 -- a marked car without lights, in view
Brain.FOOT_M = 25.0 -- you on foot in uniform, in view
Brain.SHOTS_M = 120.0
-- Inside a building (seen live 2026-12-16: robbers at the counter saw lights through the
-- shop glass at 59 m, every time, before you could see a thing): what comes through the
-- windows reaches less far, and with their back to you less still.
Brain.LIGHTS_IN_M = 22.0 -- lights flashing at the windows
Brain.CAR_IN_M = 12.0 -- a marked car pulling up outside the glass
Brain.FOOT_IN_M = 15.0 -- an officer at the door or inside
Brain.LIGHTS_BEHIND_M = 9.0 -- facing away: only the flashes on the walls, close
Brain.CLOSE_M = 4.0 -- footsteps, a door: noticed whatever the way they face
Brain.UNAWARE, Brain.UNEASY, Brain.ALERTED = 0, 1, 2

-- How far a seen cue reaches: kind "lights", "car" or "foot".
function Brain.reach(kind: string, indoors: boolean?, behind: boolean?): number
	if not indoors then
		return if kind == "lights" then Brain.LIGHTS_M elseif kind == "car" then Brain.CAR_M else Brain.FOOT_M
	elseif behind then
		return if kind == "lights" then Brain.LIGHTS_BEHIND_M elseif kind == "car" then 0 else Brain.CLOSE_M
	end
	return if kind == "lights" then Brain.LIGHTS_IN_M elseif kind == "car" then Brain.CAR_IN_M else Brain.FOOT_IN_M
end

function Brain.fair_time(distance_m: number): number
	return math.max(Brain.MIN_S, distance_m * Brain.ROUTE / Brain.SPEED + Brain.SLACK_S)
end

-- late: seconds since the call was yours minus the fair time (negative = in time).
function Brain.stage(late: number): string
	if late < Brain.LEAVING_S then
		return "robbing"
	elseif late < Brain.FLEEING_S then
		return "leaving"
	elseif late < Brain.GONE_S then
		return "fleeing"
	end
	return "gone"
end

export type Cues = {
	siren_m: number?, -- a siren that's on: how far (heard through walls)
	lights_m: number?, -- a police car with its lights on, IN VIEW: how far
	car_m: number?, -- a marked car, lights off, in view
	foot_m: number?, -- an officer on foot, in view
	aimed: boolean?, -- an officer's gun is on them, in view
	ordered: boolean?, -- an officer shouted an order at them
	shots_m: number?, -- shots: how far
	warned: boolean?, -- a partner or the driver warned them
	indoors: boolean?, -- they're inside a building
	behind: boolean?, -- inside, with their back to you
}

-- The level these cues give, whether police were actually SEEN, and the cue that did it.
function Brain.notice(c: Cues): (number, boolean, string)
	if c.aimed then
		return Brain.ALERTED, true, "a gun on them"
	elseif c.ordered then
		return Brain.ALERTED, true, "an order shouted at them"
	elseif c.foot_m ~= nil and c.foot_m <= Brain.reach("foot", c.indoors, c.behind) then
		return Brain.ALERTED, true, "an officer in view"
	elseif c.lights_m ~= nil and c.lights_m <= Brain.reach("lights", c.indoors, c.behind) then
		return Brain.ALERTED, true, "police lights in view"
	elseif c.car_m ~= nil and c.car_m <= Brain.reach("car", c.indoors, c.behind) then
		return Brain.ALERTED, true, "a police car in view"
	elseif c.shots_m ~= nil and c.shots_m <= Brain.SHOTS_M then
		return Brain.ALERTED, false, "shots"
	elseif c.warned then
		return Brain.ALERTED, false, "a warning"
	elseif c.siren_m ~= nil and c.siren_m <= Brain.SIREN_NEAR_M then
		return Brain.ALERTED, false, "a siren close by"
	elseif c.siren_m ~= nil and c.siren_m <= Brain.SIREN_FAR_M then
		return Brain.UNEASY, false, "a siren"
	end
	return Brain.UNAWARE, false, ""
end

export type View = {
	aware: number, -- Brain.UNAWARE / UNEASY / ALERTED
	seen: number, -- officers they have seen (0 = only heard)
	has_cash: boolean,
	cash_left: number, -- seconds until the register is empty
	armed: string?, -- "gun", "knife" or nil
	nerve: number, -- 0..1
	greed: number, -- 0..1
	cornered: boolean, -- inside, and an officer is in there or in the way out (seen, or a warning said so)
	hostage_ok: boolean?, -- someone within reach they could grab as a shield
	in_store: boolean?, -- inside, mid-job: the register isn't empty yet
	police_m: number, -- the nearest officer they know of
	gun_on_me: boolean, -- an officer's gun is out and on them
	ordered: boolean, -- an officer shouted at them just now
	car: boolean, -- a car to go for that they can reach before an officer
	partner: string, -- "none", "ok", "down" (caught, gave up, shot)
	shots: boolean, -- police have fired
	now: string?, -- what they're doing
	held: number, -- for how long (s)
}

local function go(v: View): string
	return if v.car then "run_car" else "run_foot"
end

-- What the situation alone says, with no memory.
local function fresh(v: View): (string, string)
	local nerve = v.nerve - (if v.partner == "down" then 0.2 else 0) - (if v.shots then 0.1 else 0)
	if v.aware <= Brain.UNAWARE then
		return if v.has_cash then "leave" else "carry_on", "nobody has noticed"
	elseif v.aware == Brain.UNEASY then
		if v.has_cash then
			return go(v), "uneasy: out now"
		end
		return "grab_go", "uneasy: hurry the clerk"
	end
	-- A shield: a gun (or a knife and real nerve) and someone within reach.
	local shield = v.hostage_ok == true and (v.armed == "gun" or (v.armed == "knife" and nerve >= 0.6))
	if v.seen <= 0 and not v.cornered then
		-- They know police are coming and can't see any yet.
		if not v.has_cash and v.greed >= 0.6 and v.cash_left <= 8 and nerve >= 0.35 then
			return "grab_go", "greedy: the cash first"
		end
		-- (Seen live 2026-12-17: a robber inside who bolts at the first warning is no
		-- robbery to walk in on. Mid-job inside they finish it, fast; the police arriving
		-- at the door is what corners them.)
		if v.in_store and not v.has_cash and nerve >= 0.2 then
			return "grab_go", "police coming: hurry the clerk"
		end
		return go(v), "police coming: go now"
	end
	if v.seen >= 3 then
		if v.cornered and shield and nerve >= 0.45 then
			return "hostage", "cornered and outnumbered: grabs a shield"
		elseif v.cornered and v.armed == "gun" and nerve >= 0.75 then
			return "fight", "cornered and reckless"
		elseif not v.cornered and nerve >= 0.4 and not (v.ordered and v.police_m <= 8) then
			return go(v), "outnumbered, a way out: runs for it"
		end
		return "give_up", "outnumbered"
	end
	-- Trapped inside with someone to grab: a hostage, unless the nerve has already gone
	-- with a gun on them.
	if v.cornered and shield and nerve >= 0.3 then
		if (v.gun_on_me or v.ordered) and nerve < 0.35 then
			return "give_up", "cornered at gunpoint"
		end
		return "hostage", "cornered: grabs a shield"
	end
	if v.cornered then
		if v.gun_on_me or v.ordered then
			if v.armed == "gun" and nerve >= 0.45 then
				return "fight", "cornered with a gun, and the nerve"
			elseif v.armed == "knife" and nerve >= 0.85 and v.police_m <= 5 then
				return "fight", "cornered, a knife, an officer in reach"
			end
			return "give_up", "cornered at gunpoint"
		end
		if v.armed == "gun" and nerve >= 0.35 then
			return "fight", "cornered with a gun"
		elseif v.armed == "knife" and nerve >= 0.7 then
			return "fight", "cornered with a knife, and the nerve"
		end
		return "give_up", "cornered"
	end
	-- The way out is clear. A gun waved at them from a few metres doesn't stop a runner
	-- (seen live 2026-12-16: they gave up the moment you stepped out with it drawn): an
	-- order shouted at them close up does, or a gun right on them for the faint-hearted.
	if v.police_m <= 8 and v.ordered then
		if nerve < 0.5 then
			return "give_up", "ordered down, an officer on top of them"
		elseif v.armed == "gun" and nerve >= 0.8 then
			return "fight", "ordered down, and the nerve to fight"
		end
	elseif v.police_m <= 4 and v.gun_on_me then
		if nerve < 0.25 then
			return "give_up", "froze with a gun on them"
		elseif v.armed == "gun" and nerve >= 0.8 then
			return "fight", "a gun on them, and the nerve to fight"
		end
	end
	if v.in_store and not v.has_cash and nerve >= 0.2 then
		return "grab_go", "police outside: hurry the clerk"
	end
	return go(v), "police here, a way out"
end

-- What they do now. A choice is kept until the situation really changes. (A hostage is
-- Brain.standoff's to end, not this.)
function Brain.decide(v: View): (string, string)
	local want, why = fresh(v)
	local now = v.now
	if now == nil or now == want then
		return want, why
	elseif now == "hostage" then
		return "hostage", "holding the hostage"
	elseif now == "give_up" then
		return "give_up", "gave up"
	elseif now == "fight" then
		if want == "give_up" and v.held >= 3 then
			return want, why
		elseif (want == "run_car" or want == "run_foot") and v.held >= 8 and v.police_m > 25 then
			return want, "broke contact"
		end
		return "fight", "still fighting"
	elseif now == "run_car" or now == "run_foot" then
		if want == "give_up" then
			return want, why
		elseif want == "fight" and v.cornered then
			return want, why
		elseif now == "run_car" and not v.car then
			return "run_foot", "the car's lost"
		end
		return now, "still running"
	end
	-- carry_on, leave, grab_go: anything more urgent takes over.
	return want, why
end

-- A hostage standoff.
Brain.RUSH_M = 2.5 -- an officer this close: rushed
Brain.BACK_M = 10.0 -- officers at least this far and no gun on them: backed off
Brain.BACKED_S = 4.0 -- backed off this long: out with the hostage
Brain.CLOSE_IN_M = 5.0 -- walking out and an officer closes in with a gun on them: stop again
Brain.PRESSURE_S, Brain.PRESSURE_NERVE_S = 14.0, 24.0 -- a gun on them this long (plus nerve x this): no way out
Brain.WAIT_S, Brain.WAIT_NERVE_S = 45.0, 30.0 -- nobody backs off: out anyway after this long

export type StandoffView = {
	police_m: number, -- the nearest officer
	gun_on_me: boolean,
	ordered: boolean, -- told to let go just now
	aimed_for: number, -- a gun on them for this long (s)
	backed_for: number, -- officers backed off for this long (s)
	held: number, -- holding for this long (s)
	nerve: number,
	seen: number, -- officers in view
	shots: boolean, -- police have fired
	partner: string, -- "none", "ok", "down"
	walking: boolean, -- already walking out with them
}

-- "hold" (shield up, shouting), "walk_out" (out to the getaway with the hostage), "release"
-- (lets go and gives up) or "fight" (lets go and shoots it out).
function Brain.standoff(v: StandoffView): (string, string)
	if v.shots then
		if v.nerve >= 0.7 then
			return "fight", "police fired: shoots back"
		end
		return "release", "police fired: lets go"
	end
	if v.police_m <= Brain.RUSH_M then
		if v.nerve >= 0.6 then
			return "fight", "rushed: shoves the hostage away and fights"
		end
		return "release", "rushed: lets go"
	end
	if v.partner == "down" and v.nerve < 0.4 then
		return "release", "the partner's caught: gives up"
	end
	local pressure = v.aimed_for + (if v.ordered then 4 else 0)
	if pressure >= Brain.PRESSURE_S + Brain.PRESSURE_NERVE_S * v.nerve then
		return "release", "a gun on them, no way out: lets go"
	end
	if v.seen >= 3 and v.held >= 20 and v.nerve < 0.6 then
		return "release", "surrounded: lets go"
	end
	if v.walking then
		if v.police_m < Brain.CLOSE_IN_M and v.gun_on_me then
			return "hold", "an officer closed in: stops"
		end
		return "walk_out", "walking out with the hostage"
	end
	if v.backed_for >= Brain.BACKED_S then
		return "walk_out", "police backed off: out with the hostage"
	end
	if v.held >= Brain.WAIT_S + Brain.WAIT_NERVE_S * v.nerve and v.police_m >= 6 then
		return "walk_out", "can't wait any longer: out with the hostage"
	end
	return "hold", "shield up, shouting at police"
end

export type DriverView = {
	aware: number,
	police_m: number, -- the nearest officer to the car
	free: number, -- crew still loose and not in the car
	aboard: number, -- crew in the car
	warned: boolean, -- the crew has had the warning
	near_s: number?, -- how long an officer has been within 15 m of the car
}

-- A waiting getaway driver: "wait", "warn" (horn, shout) or "leave".
function Brain.driver(v: DriverView): (string, string)
	if v.free == 0 then
		return "leave", if v.aboard > 0 then "everyone's in" else "nobody's coming"
	elseif v.aware >= Brain.ALERTED and v.police_m <= 15 and (v.near_s or 0) >= Brain.DRIVER_HOLD_S then
		-- (Live 2026-12-17: the driver left the moment you pulled up, before the robbers were
		-- even out, so they had no car to run to. They hold their nerve a while for the crew.)
		return "leave", "police at the car too long"
	elseif v.aware >= Brain.ALERTED and not v.warned then
		return "warn", "police: warn the others"
	end
	return "wait", "waiting"
end

return Brain
