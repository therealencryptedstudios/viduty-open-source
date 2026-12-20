--!strict
-- viDuty: one heavier periodic job a frame (2026-12-19 frame-time work). The parts' timers
-- were all started at load, so the world's, the map's, the profile's, the plate reader's
-- and the traffic poll came due on the same frame every half second (VISE's repeating
-- timers keep their phase for good), and the frames after them ran long more often than
-- the rest (live 2026-12-18, viduty.luau's "most often after" line). Now a job asks for
-- its turn first; told no, it runs at the next tick instead, asking again. A job told no
-- WAITS_MAX times in a row goes anyway, so nothing starves.
--   Pace.turn(key) -> boolean    ask; true: go now (then call Pace.done())
--   Pace.done()                  the job is over: the frame stays taken a moment after
--   Pace.run(timer, key, fn)     fn now at its turn, else at the next tick (a one-shot
--                                timer.after) asking again; for a timer's callback
--   (a tick that waits asks in a loop: while not Pace.turn(key) do vise.wait(0) end)
-- viduty.luau marks a frame taken after any run of TAKEN_MS or more, paced or not.
-- The clock is Prof's (viduty.luau sets it up). With no clock (the fake game's part
-- tests) every job goes at once, as before.
local Prof = require("viduty/prof")

local Pace = {}

-- A frame is taken from a job's start until SAME_FRAME_MS after it ends (VISE runs a
-- script's timers and ticks back to back in a frame, and ticks at most every 4.2 ms).
local SAME_FRAME_MS = 3
Pace.TAKEN_MS = 2
Pace.WAITS_MAX = 3
local busy_until = -math.huge
local waits: { [string]: number } = {}
Pace.waited = 0 -- runs that waited a tick, for the cost lines

function Pace.turn(key: string): boolean
	if not Prof.on() then
		return true
	end
	local now = Prof.now()
	local w = waits[key] or 0
	if now >= busy_until or w >= Pace.WAITS_MAX then
		waits[key] = 0
		busy_until = now + SAME_FRAME_MS
		return true
	end
	waits[key] = w + 1
	Pace.waited += 1
	return false
end

function Pace.done()
	if Prof.on() then
		busy_until = Prof.now() + SAME_FRAME_MS
	end
end

function Pace.run(timer: any, key: string, fn: () -> ())
	local function go()
		if not Pace.turn(key) and timer ~= nil and timer.after ~= nil and pcall(timer.after, 1, go) then
			return -- the next tick
		end
		local ok, err = pcall(fn)
		Pace.done()
		if not ok then
			error(err, 0)
		end
	end
	go()
end

return Pace
