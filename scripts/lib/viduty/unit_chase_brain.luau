--!strict
-- viDuty: the backup units' brain in a car chase (user 2026-12-17: "they feel really stupid").
-- Pure logic, no game calls: units.luau reads the chase once a poll, Brain.plan answers each
-- unit's job and why, and units.luau drives it. tools/viduty_unit_chase_brain_check.luau
-- drives it offline.
--
-- Before: every unit followed the fleeing car 9 m back, nose to tail, and piled up behind
-- it. Now each unit has its own job:
--   primary    on the car, PRIMARY_GAP_M back (you're primary when you're close behind it)
--   convoy     behind you while you lead (units.luau's convoy_tick)
--   secondary  further back, ready to take over (SECONDARY_GAP_M, more for each one after)
--   parallel   a road beside its route, a way ahead: there when it turns off
--   cutoff     a unit already ahead of it: onto its road ahead, to block it
--   pit        the primary taps its rear corner to spin it (straight road, not too fast)
--   box        it's slow: units.luau's box_tick puts each near unit at a spot round it
--   unstick    stopped against something while the chase goes on: back out
-- A job is kept at least HOLD_S, unless it must change (stuck, slow, a PIT over).

local Brain = {}

Brain.LEAD_M = 35.0 -- (45 until 2026-12-18: units waited behind you too long) you this close behind the fleeing car: you lead
Brain.SLOW_V = 9.0 -- it slower than this: units near it box it in
Brain.BOX_M = 70.0
Brain.HOLD_S = 4.0
Brain.PRIMARY_GAP_M = 12.0 -- (18, 40, 15 until 2026-12-18, user: units "a bit too far behind")
Brain.SECONDARY_GAP_M = 25.0
Brain.SECONDARY_STEP_M = 12.0
Brain.SWAP_M = 30.0 -- another unit this much nearer it than the primary takes over
Brain.AHEAD_M = 40.0 -- a unit this far ahead of it along its way is ahead
Brain.AHEAD_SIDE_M = 90.0 -- ... and no further than this to its side
Brain.CUTOFF_MAX_M = 320.0
Brain.PARALLELS = false -- parallel roads off (live 2026-12-18 those units ended 300-700 m away, stalled)
Brain.PARALLEL_AFTER_S = 6.0 -- the chase this old: units take the parallel roads
Brain.PARALLEL_AHEAD_M = 180.0
Brain.PARALLEL_SIDE_M = 70.0
Brain.STUCK_S = 1.5 -- stopped this long, it moving and this unit away from it: stuck
Brain.STUCK_RUNNER_V = 6.0
Brain.STUCK_NEAR_M = 12.0
-- The PIT: only when it's worth the risk and can work.
Brain.PIT_AFTER_S = 25.0 -- the chase this old
Brain.PIT_MIN_V, Brain.PIT_MAX_V = 8.0, 24.0
Brain.PIT_TURN = 12.0 -- degrees a second: more and the road isn't straight
Brain.PIT_NEAR_M = 30.0
Brain.PIT_AGAIN_S = 20.0 -- since the last try
Brain.PIT_PEOPLE_M = 25.0 -- nobody on foot this near it
-- The radio's tools, asked for by the units (user's settings permitting).
Brain.SPIKES_AFTER_S = 45.0
Brain.ROADBLOCK_AFTER_S = 90.0

export type Runner = { x: number, y: number, v: number, fx: number, fy: number, turn: number, people: number }
export type You = { x: number, y: number, driving: boolean }
export type UnitView = {
	name: string,
	x: number,
	y: number,
	v: number,
	job: string?, -- its job last time
	job_s: number, -- how long it has had it
	rest_s: number, -- how long it has been stopped
	pit_s: number?, -- in a PIT: how long
}
export type Scene = {
	runner: Runner,
	you: You,
	units: { UnitView },
	chase_s: number,
	pit: boolean, -- the PIT allowed (settings)
	since_pit_s: number, -- since the last PIT try
	tools: boolean, -- units may ask for spikes and a roadblock
	spikes_asked: boolean,
	roadblock_asked: boolean,
}
export type Job = { job: string, why: string, x: number?, y: number?, gap: number?, side: number? }
export type Plan = { jobs: { [string]: Job }, ask: string?, leader: string }

local function dist(ax: number, ay: number, bx: number, by: number): number
	local dx, dy = ax - bx, ay - by
	return math.sqrt(dx * dx + dy * dy)
end

-- Where a point is from the runner: along its way (+ ahead) and to its right (+).
local function frame(r: Runner, x: number, y: number): (number, number)
	local dx, dy = x - r.x, y - r.y
	return dx * r.fx + dy * r.fy, dx * r.fy - dy * r.fx
end

-- A point along its way and to its right.
local function at(r: Runner, along: number, right: number): (number, number)
	return r.x + r.fx * along + r.fy * right, r.y + r.fy * along - r.fx * right
end

local function keeps(u: UnitView, job: string): boolean
	return u.job == job and u.job_s < Brain.HOLD_S
end

function Brain.plan(s: Scene): Plan
	local r = s.runner
	local jobs: { [string]: Job } = {}
	local plan: Plan = { jobs = jobs, ask = nil, leader = "" }
	local you_lead = s.you.driving and dist(s.you.x, s.you.y, r.x, r.y) <= Brain.LEAD_M
	if you_lead then
		plan.leader = "you"
	end
	local slow = r.v < Brain.SLOW_V
	-- Who's where, nearest first.
	local seen: { { u: UnitView, d: number, along: number, right: number } } = {}
	for _, u in s.units do
		local along, right = frame(r, u.x, u.y)
		table.insert(seen, { u = u, d = dist(u.x, u.y, r.x, r.y), along = along, right = right })
	end
	table.sort(seen, function(a, b)
		return a.d < b.d
	end)
	local free = {}
	for _, e in seen do
		local u, d = e.u, e.d
		-- A PIT runs its course (units.luau ends it: PIT_S, or it spun).
		if u.job == "pit" and u.pit_s ~= nil and not slow then
			jobs[u.name] = { job = "pit", why = "PIT under way", side = if e.right >= 0 then 1 else -1 }
		elseif slow and d <= Brain.BOX_M then
			jobs[u.name] = { job = "box", why = string.format("it's slow (%.0f m/s): boxing it in", r.v) }
		elseif u.rest_s >= Brain.STUCK_S and r.v >= Brain.STUCK_RUNNER_V and d > Brain.STUCK_NEAR_M then
			jobs[u.name] = { job = "unstick", why = string.format("stopped %.1f s with the chase going on", u.rest_s) }
		else
			table.insert(free, e)
		end
	end
	-- The primary: you when you lead, else the unit nearest behind it (kept unless another is
	-- well nearer: no swapping places every second).
	local primary: any = nil
	if not you_lead then
		local held: any = nil
		for _, e in free do
			if e.u.job == "primary" or e.u.job == "pit" then
				held = e
			end
		end
		for _, e in free do
			if e.along < Brain.AHEAD_M then
				primary = e
				break
			end
		end
		if held ~= nil and (primary == nil or held.d - primary.d < Brain.SWAP_M) then
			primary = held
		end
		if primary ~= nil then
			plan.leader = primary.u.name
			local u = primary.u
			local pit_ok = s.pit and not slow and s.chase_s >= Brain.PIT_AFTER_S and s.since_pit_s >= Brain.PIT_AGAIN_S
				and r.v >= Brain.PIT_MIN_V and r.v <= Brain.PIT_MAX_V and math.abs(r.turn) <= Brain.PIT_TURN
				and primary.d <= Brain.PIT_NEAR_M and primary.along < 0 and r.people == 0
			if pit_ok then
				jobs[u.name] = { job = "pit", why = string.format("a straight road at %.0f m/s, %.0f m behind it: PIT", r.v, primary.d),
					side = if primary.right >= 0 then 1 else -1 }
			else
				jobs[u.name] = { job = "primary", why = string.format("nearest behind it (%.0f m)", primary.d), gap = Brain.PRIMARY_GAP_M }
			end
		end
	end
	-- The rest: one ahead of it cuts it off; then behind you / secondary; then the parallels.
	local cutoff = false
	local behind = 0
	local sides, first_side = 0, 1
	for _, e in free do
		if e == primary then
			continue
		end
		local u = e.u
		local ahead = e.along >= Brain.AHEAD_M and math.abs(e.right) <= Brain.AHEAD_SIDE_M and e.d <= Brain.CUTOFF_MAX_M
		if ahead and not cutoff then
			cutoff = true
			local along = math.clamp(e.along * 0.6, 60, 200)
			local x, y = at(r, along, 0)
			jobs[u.name] = { job = "cutoff", why = string.format("%.0f m ahead of it: blocking its road", e.along), x = x, y = y }
			continue
		end
		-- Behind it: the first one or two back up the leader; later ones take parallels
		-- (once the chase has gone on a little), one each side.
		local want_parallel = Brain.PARALLELS and s.chase_s >= Brain.PARALLEL_AFTER_S and sides < 2 and behind >= 1
		if want_parallel and not keeps(u, if you_lead and behind == 0 then "convoy" else "secondary") then
			-- The side it's already on, else the side no one has.
			local side = if sides == 0 then (if e.right >= 0 then 1 else -1) else -first_side
			sides += 1
			local x, y = at(r, Brain.PARALLEL_AHEAD_M, side * Brain.PARALLEL_SIDE_M)
			jobs[u.name] = { job = "parallel", why = string.format("a road %s of its route, %.0f m ahead", if side > 0 then "right" else "left",
				Brain.PARALLEL_AHEAD_M), x = x, y = y, side = side }
			if sides == 1 then
				first_side = side
			end
			continue
		end
		if you_lead and behind == 0 then
			jobs[u.name] = { job = "convoy", why = "you lead: behind you" }
		else
			local gap = Brain.SECONDARY_GAP_M + Brain.SECONDARY_STEP_M * (if you_lead then behind - 1 else behind)
			jobs[u.name] = { job = "secondary", why = string.format("backing up %s, %.0f m back", if you_lead then "you" else plan.leader, gap), gap = gap }
		end
		behind += 1
	end
	-- A long chase: the units ask for the radio's tools (one each, in order).
	if s.tools and not slow then
		if not s.spikes_asked and s.chase_s >= Brain.SPIKES_AFTER_S then
			plan.ask = "spikes"
		elseif s.spikes_asked and not s.roadblock_asked and s.chase_s >= Brain.ROADBLOCK_AFTER_S then
			plan.ask = "roadblock"
		end
	end
	return plan
end

-- The point a PIT drives at: just beside its rear corner, on the unit's side.
function Brain.pit_point(r: Runner, side: number): (number, number)
	return at(r, -1.6, side * 1.5)
end

-- A parallel or cut-off point again (the runner has moved on).
function Brain.point(r: Runner, job: Job): (number?, number?)
	if job.job == "parallel" then
		return at(r, Brain.PARALLEL_AHEAD_M, (job.side or 1) * Brain.PARALLEL_SIDE_M)
	end
	return job.x, job.y
end

return Brain
