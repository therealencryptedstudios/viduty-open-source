--!strict
-- viDuty: cheap timing of the mod's own work, for the cost lines viduty.luau logs
-- (2026-12-19, frame-time work: which module costs the most a frame, and which one
-- makes a single frame spike). The parts are one script, so this table is shared.
--   Prof.now()                     the clock (ms); 0 with no clock
--   Prof.span(key, t0)             a piece of work that started at t0 = Prof.now()
--   Prof.call(key, f, ...)         runs f(...) and times it as a piece of work
--   Prof.piece(key, ms)            a piece of work timed elsewhere
--   Prof.begin() / Prof.finish(key, t0)   a whole run: a tick, a timer, an event, or one
--                                  pass of a tick that waits (vise.wait never returns to
--                                  viduty.luau's guard, so such a loop times its passes)
--   Prof.note(what, ms)            something slow inside the current run (a game call)
--   Prof.state[name] = value       what is going on (duty, call, units), for the cost line
-- With no clock (the fake game's part tests: viduty.luau calls Prof.setup) it all
-- does nothing but run the work. Measuring costs two clock reads a piece.
local Prof = {}

export type Stat = { ms: number, n: number, max: number }

local clock: (() -> number)? = nil
local log: ((string) -> ())? = nil

Prof.runs = {} :: { [string]: Stat } -- whole runs: these add up to the parts' time
Prof.pieces = {} :: { [string]: Stat } -- the pieces of work inside runs
Prof.state = {} :: { [string]: any }
-- A run this slow is logged (at most one line every SLOW_GAP_MS), naming the pieces
-- and game calls inside it that took NOTE_MS or more.
Prof.SLOW_MS = 12
Prof.NOTE_MS = 2
local SLOW_GAP_MS = 3000
local NOTES_MAX = 6

local notes: { string } = {}
local note_n = 0
local slow_told_at, slow_skipped = -math.huge, 0

function Prof.setup(now_ms: (() -> number)?, logger: ((string) -> ())?)
	clock = now_ms
	log = logger
end

function Prof.on(): boolean
	return clock ~= nil
end

function Prof.now(): number
	local c = clock
	return if c ~= nil then c() else 0
end

local function add(stats: { [string]: Stat }, key: string, dt: number)
	local s = stats[key]
	if s == nil then
		s = { ms = 0, n = 0, max = 0 }
		stats[key] = s
	end
	s.ms += dt
	s.n += 1
	if dt > s.max then
		s.max = dt
	end
end

function Prof.note(what: string, dt: number)
	if dt >= Prof.NOTE_MS and note_n < NOTES_MAX then
		note_n += 1
		notes[note_n] = string.format("%s %.1f", what, dt)
	end
end

function Prof.span(key: string, t0: number): number
	local c = clock
	if c == nil then
		return 0
	end
	local dt = c() - t0
	add(Prof.pieces, key, dt)
	if dt >= Prof.NOTE_MS and note_n < NOTES_MAX then
		note_n += 1
		notes[note_n] = string.format("%s %.1f", key, dt)
	end
	return dt
end

-- A piece of work timed elsewhere (dt ms).
function Prof.piece(key: string, dt: number)
	if clock == nil then
		return
	end
	add(Prof.pieces, key, dt)
	if dt >= Prof.NOTE_MS and note_n < NOTES_MAX then
		note_n += 1
		notes[note_n] = string.format("%s %.1f", key, dt)
	end
end

local function finish_call(key: string, t0: number, ...: any): ...any
	Prof.span(key, t0)
	return ...
end

function Prof.call(key: string, f: (...any) -> ...any, ...: any): ...any
	local c = clock
	if c == nil then
		return f(...)
	end
	return finish_call(key, c(), f(...))
end

-- The start of a whole run: this run's notes start empty.
function Prof.begin(): number
	note_n = 0
	local c = clock
	return if c ~= nil then c() else 0
end

-- The end of a whole run; returns its time.
function Prof.finish(key: string, t0: number): number
	local c = clock
	if c == nil then
		return 0
	end
	local t1 = c()
	local dt = t1 - t0
	add(Prof.runs, key, dt)
	if dt >= Prof.SLOW_MS then
		if t1 - slow_told_at >= SLOW_GAP_MS then
			local inside = ""
			if note_n > 0 then
				inside = "; inside: " .. table.concat(notes, ", ", 1, note_n)
			end
			local more = if slow_skipped > 0 then string.format(" (+%d slow since)", slow_skipped) else ""
			if log ~= nil then
				log(string.sub(string.format("viduty: slow: %s took %.1f ms%s%s", key, dt, more, inside), 1, 250))
			end
			slow_told_at, slow_skipped = t1, 0
		else
			slow_skipped += 1
		end
	end
	note_n = 0
	return dt
end

-- The busiest keys of a table, as "key 0.12/f (most 3.4)", sorted by `by`
-- ("ms": time a frame, "max": the longest single run). Prof.clear empties it after.
function Prof.top(stats: { [string]: Stat }, frames: number, count: number, by: string): { string }
	local list = {}
	for key, s in stats do
		if s.n > 0 then
			table.insert(list, { key = key, ms = s.ms, max = s.max })
		end
	end
	if by == "max" then
		table.sort(list, function(a, b) return a.max > b.max end)
	else
		table.sort(list, function(a, b) return a.ms > b.ms end)
	end
	local out = {}
	local per = math.max(frames, 1)
	for i = 1, math.min(count, #list) do
		local e = list[i]
		table.insert(out, string.format("%s %.2f (%.1f)", e.key, e.ms / per, e.max))
	end
	return out
end

function Prof.sum(stats: { [string]: Stat }): number
	local sum = 0
	for _, s in stats do
		sum += s.ms
	end
	return sum
end

function Prof.clear(stats: { [string]: Stat })
	for _, s in stats do
		s.ms, s.n, s.max = 0, 0, 0
	end
end

return Prof
