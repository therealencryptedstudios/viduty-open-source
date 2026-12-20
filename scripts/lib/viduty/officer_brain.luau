--!strict
-- viDuty backup officers' brain (2026-12-16, user: units "aren't arresting the suspect";
-- "they can take someone you're aiming at assuming you're not doing anything. But
-- everything they do must be logical").
--
-- Plain logic, no game calls: Brain.plan(scene) gives each officer on foot one job, a
-- target and the reason, from what they could know. backup.luau builds the scene each poll
-- and carries the jobs out with its own (live) tasks.
--
-- The jobs, the most urgent first:
--   engage      someone shooting or fighting (one on each, guns first, then a second each)
--   hold        someone with a gun who isn't shooting, or a fighter who stopped: a gun on
--               them from HOLD_M, off your line of fire (x, y = the spot), two each
--   chase       a runner: the nearest runs them down (taser, tackle)
--   cut_off     a runner: the second heads for where they'll be in CUT_AHEAD_S (x, y)
--   with_you    while someone with a gun is held, one spare officer stays with you
--   cover       a suspect you're dealing with, or one left too briefly to take over, or
--               someone only told to stop: one officer stands by them
--   cuff        someone who gave up or is on the ground, left HANDS_OFF_S by you: ordered
--               down and cuffed (never alone on someone who may be armed, unless they're
--               the only officer there)
--   cover_cuff  the gun on them while the other cuffs
--   guard       someone in cuffs not yet taken in
--   victim      once nobody's loose: one checks on the call's victim
--   with_you / by_car   nothing else: into a shootout that's on, else the first unit's
--               officers and each later unit's first stay by you, the rest by their car
--   busy        cuffing or giving first aid already (backup's takedowns)
local Brain = {}

Brain.HANDS_OFF_S = 4 -- you've left them this long: officers may take them
Brain.HOLD_M = 7.5 -- how far off an armed suspect officers hold
Brain.HOLD_ANGLE = 50 -- degrees off the line between you and the suspect
Brain.CUT_AHEAD_S = 3 -- a runner's speed times this: where the cut-off goes

export type Suspect = {
	id: string,
	x: number,
	y: number,
	vx: number,
	vy: number,
	-- "armed_threat" | "fighting" | "armed" | "calm" (stopped fighting) | "fleeing" | "surrendered"
	-- | "grounded" | "stopped" | "cuffed"
	state: string,
	may_be_armed: boolean,
	yours: boolean, -- you're dealing with them now
	free_s: number, -- seconds since you last were
	claimed: boolean?, -- you've dealt with them this call: officers wait for your word (user 2026-12-16)
	handed: boolean?, -- you told the officers to take over (tap D-pad down / the radio)
}
export type Officer = {
	id: string,
	x: number,
	y: number,
	gun: boolean,
	lead: boolean, -- of the first unit on scene
	first: boolean, -- their unit's first officer
	busy: boolean,
	busy_on: string?,
	tactical: boolean?, -- a tactical team's: spare, they cover whoever's being dealt with
	job: string?, -- last poll's job and target
	target: string?,
}
export type Scene = {
	now: number,
	you: { x: number, y: number, gun: boolean },
	suspects: { Suspect },
	officers: { Officer },
	victim: { id: string, x: number, y: number, checked: boolean }?,
}
export type Job = { job: string, target: string?, x: number?, y: number?, why: string }

local function dist(ax: number, ay: number, bx: number, by: number): number
	return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

-- The spot officer number `n` (1, 2) holds an armed suspect from: HOLD_M off them, on your
-- side but HOLD_ANGLE off the line from them to you, the two on both sides.
function Brain.hold_spot(s: Suspect, you: { x: number, y: number }, n: number, ox: number, oy: number): (number, number)
	local a: number
	if dist(s.x, s.y, you.x, you.y) >= 1 then
		a = math.atan2(you.y - s.y, you.x - s.x)
	else
		a = math.atan2(oy - s.y, ox - s.x) -- you're on top of them: from where the officer is
	end
	local side = if n % 2 == 1 then 1 else -1
	a += side * math.rad(Brain.HOLD_ANGLE)
	return s.x + math.cos(a) * Brain.HOLD_M, s.y + math.sin(a) * Brain.HOLD_M
end

function Brain.plan(scene: Scene): { [string]: Job }
	local plan: { [string]: Job } = {}
	local free: { Officer } = {}
	local busy_on: { [string]: boolean } = {}
	for _, o in scene.officers do
		if o.busy then
			plan[o.id] = { job = "busy", target = o.busy_on, why = "already at work (cuffing or first aid)" }
			if o.busy_on ~= nil then
				busy_on[o.busy_on] = true
			end
		else
			table.insert(free, o)
		end
	end
	local alone = #scene.officers == 1

	-- Gives `job` on `who` (at x, y) to an officer: the one already on it, else the nearest
	-- free one. Nil when nobody's free.
	local function take(job: string, who: string?, x: number, y: number, why: string, spot: ((Officer, number) -> (number, number))?, n: number?): Officer?
		local pick: Officer? = nil
		local pick_i = 0
		for i, o in free do
			if o.job == job and o.target == who then
				pick, pick_i = o, i
				break
			end
		end
		if pick == nil then
			local best = math.huge
			for i, o in free do
				local d = dist(o.x, o.y, x, y)
				if d < best then
					pick, pick_i, best = o, i, d
				end
			end
		end
		if pick == nil then
			return nil
		end
		local o = pick :: Officer
		table.remove(free, pick_i)
		local j: Job = { job = job, target = who, why = why }
		if spot ~= nil then
			j.x, j.y = spot(o, n or 1)
		end
		plan[o.id] = j
		return o
	end
	local by_state: { [string]: { Suspect } } = {}
	for _, s in scene.suspects do
		local list = by_state[s.state] or {}
		by_state[s.state] = list
		table.insert(list, s)
	end
	local function each(state: string): { Suspect }
		return by_state[state] or {}
	end

	-- 1. Engage: one on each (the guns first), then a second on each.
	local fights: { Suspect } = table.clone(each("armed_threat"))
	for _, s in each("fighting") do
		table.insert(fights, s)
	end
	for _ = 1, 2 do
		for _, s in fights do
			take("engage", s.id, s.x, s.y, if s.state == "armed_threat" then "they're shooting" else "they're fighting")
		end
	end
	-- 2. Hold: a gun in hand but not shooting, or a fighter who's stopped: two each, both
	-- sides, off your line of fire.
	for _, state in { "armed", "calm" } do
		for _, s in each(state) do
			local why = if state == "armed" then "they have a gun in hand: held at gunpoint, off your line of fire"
				else "stopped fighting: held at gunpoint, off your line of fire"
			for n = 1, 2 do
				local spot = function(o: Officer, k: number): (number, number)
					return Brain.hold_spot(s, scene.you, k, o.x, o.y)
				end
				if take("hold", s.id, s.x, s.y, why, spot, n) == nil then
					break
				end
			end
		end
	end
	-- 3. Runners: one chases, one cuts them off.
	for _, s in each("fleeing") do
		if take("chase", s.id, s.x, s.y, "they're running: after them") == nil then
			break
		end
		local cx, cy = s.x + s.vx * Brain.CUT_AHEAD_S, s.y + s.vy * Brain.CUT_AHEAD_S
		take("cut_off", s.id, cx, cy, "they're running: heading them off", function(): (number, number)
			return cx, cy
		end)
	end
	-- 4. A spare stays with you while someone with a gun is held (in a shootout the spares
	-- join the fight instead: step 9).
	if #each("armed") + #each("calm") > 0 then
		take("with_you", nil, scene.you.x, scene.you.y, "someone armed is still up: staying with you")
	end
	-- 5. Those who gave up or are on the ground: yours, too soon, or cuffed by officers.
	for _, state in { "grounded", "surrendered" } do
		for _, s in each(state) do
			local what = if state == "grounded" then "on the ground" else "gave up"
			if not s.handed and (s.yours or s.claimed) then
				-- Yours: they never take over on their own; you hand them over (user 2026-12-16).
				take("cover", s.id, s.x, s.y, what .. ": yours, covering till you hand them over")
			elseif not s.handed and s.free_s < Brain.HANDS_OFF_S then
				take("cover", s.id, s.x, s.y, string.format("%s %.0f s: waiting a moment for you", what, s.free_s))
			else
				local left = if s.handed then what .. ", you handed them over" else string.format("%s, nobody on them for %.0f s", what, s.free_s)
				local cuffer = busy_on[s.id] == true
				local pair = s.may_be_armed and not alone
				-- Free officers who could do it (any already on it count).
				if not cuffer and pair and #free < 2 then
					take("cover", s.id, s.x, s.y, left .. ": may be armed, waiting for a second officer to cuff")
				else
					if not cuffer then
						take("cuff", s.id, s.x, s.y, left .. if s.may_be_armed and alone then ": cuffing them alone (nobody else here)" else ": cuffing them")
					end
					if s.may_be_armed and not alone then
						take("cover_cuff", s.id, s.x, s.y, left .. ": may be armed, covering the cuffing")
					end
				end
			end
		end
	end
	-- 6. Only told to stop: one stands by.
	for _, s in each("stopped") do
		take("cover", s.id, s.x, s.y, "told to stop: standing by")
	end
	-- 7. In cuffs: one guards each.
	for _, s in each("cuffed") do
		take("guard", s.id, s.x, s.y, "in cuffs: staying with them till they're taken in")
	end
	-- 8. The victim, once nobody's loose.
	local v = scene.victim
	if v ~= nil and not v.checked and #scene.suspects == #each("cuffed") then
		take("victim", v.id, v.x, v.y, "the suspects are dealt with: checking on the victim")
	end
	-- 9. The rest: into a shootout that's on (the nearest shooter); a tactical team's on
	-- whoever's being dealt with; else by you or by their car.
	local shooters = each("armed_threat")
	local held: { Suspect } = {}
	for _, s in scene.suspects do
		if s.state == "stopped" or s.state == "surrendered" or s.state == "grounded" or s.state == "armed" or s.state == "calm" then
			table.insert(held, s)
		end
	end
	for _, o in free do
		local mark: Suspect? = nil
		if o.tactical and #shooters == 0 then
			local nearest = math.huge
			for _, s in held do
				local d = dist(o.x, o.y, s.x, s.y)
				if d < nearest then
					mark, nearest = s, d
				end
			end
		end
		local near: Suspect? = nil
		local best = math.huge
		for _, s in shooters do
			local d = dist(o.x, o.y, s.x, s.y)
			if d < best then
				near, best = s, d
			end
		end
		if near ~= nil then
			plan[o.id] = { job = "engage", target = near.id, why = "a shootout is on and nothing else needs them: into the fight" }
		elseif mark ~= nil then
			plan[o.id] = { job = "cover", target = mark.id, why = "tactical team, nothing else to do: covering them" }
		elseif o.lead or o.first then
			plan[o.id] = { job = "with_you", why = "nothing to deal with: staying with you" }
		else
			plan[o.id] = { job = "by_car", why = "nothing to deal with: watching their car" }
		end
	end
	return plan
end

return Brain
