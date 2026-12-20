-- viDuty: roadblocks (require("viduty/roadblock"); Roadblock.new(ctx)), run by
-- backup.luau. In a car chase the radio's "Roadblock ahead" row sends two units
-- to a spot on the runner's road some seconds ahead of them (the spike strip's
-- plan: spikes.luau s.plan). Their cars are put there across the road, nose to
-- nose (r.place), lights on, and the officers get out behind them. What the
-- runner does is watched here, every backup poll:
--   * on seeing it (NEAR_M from the block, still short of it) they may give up
--     (GIVE_UP_CHANCE): police.roadblock {person, how = "give_up"}, and traffic.luau
--     has them brake and pull over (its give_up);
--   * slowing to a crawl close to it (STOP_M, under STOP_V for STOP_POLLS): they're
--     stuck at it: police.roadblock {person, how = "stopped"} (traffic.luau: caught);
--   * past it (PASSED_M beyond, along the road): they got round or through it;
--   * never there (WAIT_S, or TURNED_M further away than when it went up): they
--     took another road.
-- After any of these the block is over; backup.luau clears its units (sooner when
-- the runner got away from it, later when they were stopped at it).
--
-- r.set(plan, driver, car)  the block goes up for this runner (the plan from spikes.plan)
-- r.place(plan, i)          where car i (1, 2) goes: { x, y, z, heading, exact = true }
-- r.poll()                  every backup poll (half a second)
-- r.state()                 "none", "up", "gave_up", "stopped", "through", "missed"
-- r.busy()                  up (watching for the runner)
-- r.held()                  the runner was stopped at it, or gave up there
-- r.clear(why)              the chase ended, off duty
-- Out: police.roadblock {person, how}, police.map.set / police.map.clear {owner = "roadblock"}.

local Roadblock = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

export type Plan = { x: number, y: number, z: number, h: number, fx: number, fy: number, d: number }

local NEAR_M = 80 -- the runner sees the block from here: the give-up roll (once)
local GIVE_UP_CHANCE = 0.4
local STOP_M = 25 -- this close and slow: stuck at the block
local STOP_V = 3.0
local STOP_POLLS = 4
local PASSED_M = 20 -- this far past the block, along the road: round or through it
local TURNED_M = 150 -- this much further away than when it went up: another road
local WAIT_S = 40 -- the runner never comes: the block is over (60 held traffic up too long, user 2026-12-15)
local LANE_M = 2.6 -- each car's middle this far from the road's middle, across it
local POLL_S = 0.5
local MAP_ID = "roadblock"

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Roadblock.new(ctx: {
	call: Call,
	log: (string) -> (),
	vise: any,
	line: (string) -> (),
	valid: (string?) -> boolean,
	position: (string) -> (number?, number?, number?),
	emit: (string, any) -> (),
	to_hex: (string) -> string,
	rand: (() -> number)?,
})
	local call, log, line, valid, position = ctx.call, ctx.log, ctx.line, ctx.valid, ctx.position
	local rand = ctx.rand or math.random
	local r = {}

	local state = "none"
	local plan: Plan? = nil
	local driver: string? = nil
	local car: string? = nil
	local t = 0
	local start_d = 0
	local nearest = math.huge
	local rolled = false
	local slow = 0

	-- Car i of the block: its middle LANE_M either side of the road's middle, across the road,
	-- the two noses meeting in the middle (car 1 on the runner's right faces left, car 2 right).
	-- Headings are radians; the road's right is (cos h, sin h).
	function r.place(p: Plan, i: number): { x: number, y: number, z: number, heading: number, exact: boolean }
		local side = if i == 1 then 1 else -1
		local rx, ry = math.cos(p.h), math.sin(p.h)
		return {
			x = p.x + rx * LANE_M * side,
			y = p.y + ry * LANE_M * side,
			z = p.z,
			heading = p.h + (if i == 1 then math.pi / 2 else -math.pi / 2),
			exact = true,
		}
	end

	local function over(how: string, text: string?)
		state = how
		ctx.emit("police.map.clear", { owner = MAP_ID })
		if text ~= nil then
			line(text)
		end
		log(string.format("roadblock: %s after %.0f s (nearest %.0f m)", how, t, nearest))
	end

	function r.set(p: Plan, who: string, runner_car: string)
		plan, driver, car = p, who, runner_car
		state, t, rolled, slow, nearest = "up", 0, false, 0, math.huge
		start_d = p.d
		ctx.emit("police.map.set", { id = MAP_ID, kind = "point", x = p.x, y = p.y, z = p.z, name = "Roadblock",
			owner = MAP_ID, seconds = WAIT_S + 15 })
		log(string.format("roadblock: up at %.1f, %.1f, %.1f (heading %.2f), %.0f m ahead of the runner", p.x, p.y, p.z, p.h, p.d))
	end

	function r.state(): string
		return state
	end

	function r.busy(): boolean
		return state == "up"
	end

	function r.held(): boolean
		return state == "gave_up" or state == "stopped"
	end

	-- (A runner stopped at it, or who gave up there, stays "held": its units stay a while.)
	function r.clear(why: string)
		if state == "up" then
			over("none", nil)
			log("roadblock: lifted: " .. why)
		end
		plan, driver, car = nil, nil, nil
	end

	function r.poll()
		if state ~= "up" then
			return
		end
		local p = plan
		local who, c = driver, car
		if p == nil or who == nil or c == nil then
			state = "none"
			return
		end
		t += POLL_S
		if not valid(c) then
			over("missed", nil)
			return
		end
		local x, y = position(c)
		if x == nil or y == nil then
			return
		end
		local dx, dy = x - p.x, y - p.y
		local d = math.sqrt(dx * dx + dy * dy)
		-- Along the road: below 0 the runner is still short of the block (the plan's forward is their way).
		local along = dx * p.fx + dy * p.fy
		nearest = math.min(nearest, d)
		local ok_v, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", c)
		local speed = if ok_v and finite(v) then v else 99
		if along > PASSED_M and nearest < NEAR_M then
			over("through", "They're past the roadblock! Stay on them.")
			return
		end
		if along < 0 and d <= NEAR_M and not rolled then
			rolled = true
			if rand() < GIVE_UP_CHANCE then
				over("gave_up", nil)
				ctx.emit("police.roadblock", { person = ctx.to_hex(who), how = "give_up" })
				return
			end
			log(string.format("roadblock: the runner sees it (%.0f m, %.1f m/s) and keeps going", d, speed))
		end
		if d <= STOP_M and speed < STOP_V then
			slow += 1
			if slow >= STOP_POLLS then
				over("stopped", nil)
				ctx.emit("police.roadblock", { person = ctx.to_hex(who), how = "stopped" })
				return
			end
		else
			slow = 0
		end
		if t >= WAIT_S or d > start_d + TURNED_M then
			over("missed", "They turned off before the roadblock.")
		end
	end

	return r
end

return Roadblock
