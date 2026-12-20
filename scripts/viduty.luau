-- viDuty, a police mod for GTA VI on VISE. This is the one script VISE
-- loads: it loads the mod's parts from lib\viduty\ (duty, arrest, talk,
-- interact, dispatch, traffic ...), each with its own vise:
--   events  the mod's bus (lib\viduty\bus.luau): the parts hear each other
--           directly, and other scripts still hear them and can answer;
--   storage keys saved under the part's name ("duty.on_duty"), so the parts
--           share this script's save file without clashing;
-- the rest is VISE's own vise. A part that fails while loading is logged and
-- the others still load. Logged once loaded: the parts and the memory used
-- (a VISE script gets 8 MiB), and once a minute while it is over 6 MiB.
-- VISE only reloads a script when its own file changes: install.ps1 writes
-- a stamp of the parts below, so a changed part reloads the mod.
-- build: dev

local Bus = require("viduty/bus")
local Prof = require("viduty/prof")
local Pace = require("viduty/pace")

local PARTS = { "duty", "arrest", "talk", "interact", "dispatch", "traffic", "records", "computer", "map", "world", "reader", "profile" }
-- Literal module names, so tools can check the paths; each is required inside
-- its part's pcall, so a part that doesn't compile stops only that part.
local MODULES: { [string]: () -> any } = {
	duty = function() return require("viduty/duty") end,
	arrest = function() return require("viduty/arrest") end,
	talk = function() return require("viduty/talk") end,
	interact = function() return require("viduty/interact") end,
	dispatch = function() return require("viduty/dispatch") end,
	traffic = function() return require("viduty/traffic") end,
	records = function() return require("viduty/records") end,
	computer = function() return require("viduty/computer") end,
	map = function() return require("viduty/map") end,
	world = function() return require("viduty/world") end,
	reader = function() return require("viduty/reader") end,
	profile = function() return require("viduty/profile") end,
}
local MEMORY_WARN_KIB = 6 * 1024
local MEMORY_CHECK_MS = 60000

local function log(m: string)
	vise.log(m)
end

local bus = Bus.new(vise.events, log)

-- A part's storage: its keys get the part's name in front.
local function prefixed(part: string)
	local storage = vise.storage
	local prefix = part .. "."
	return {
		get = function(key: string): any
			return storage.get(prefix .. key)
		end,
		set = function(key: string, value: any)
			return storage.set(prefix .. key, value)
		end,
		remove = function(key: string)
			return storage.remove(prefix .. key)
		end,
	}
end

local function memory_kib(): number
	return math.floor(gcinfo())
end

-- A part's tick or timer that fails is logged and runs again next time (2026-12-16: a
-- memory spike over the budget at a Code 4 made VISE stop four handlers for good, the
-- backup menu's among them). One that takes SPIKE_KIB or more in one go is logged too:
-- that names what made the spike.
local SPIKE_KIB = 512
-- 2026-12-17 (user: "enabling viDuty significantly drops my fps"): every part's ticks and
-- timers are timed (vise.perf.now_ms), and cost lines are logged every COST_REPORT_MS while
-- on duty (every COST_IDLE_MS off duty): the frame rate, viDuty's whole time per frame
-- (VISE's own numbers), the runs and the pieces inside them that cost the most, and the
-- slowest single runs. 2026-12-19: the timing lives in lib\viduty\prof.luau, so a part can
-- time the pieces of its own tick (Prof.span) and the passes of a tick that waits; a run
-- of SLOW_MS (Prof.SLOW_MS) or more is logged naming the pieces and game calls inside it.
local now_ms: (() -> number)? = if vise.perf ~= nil and vise.perf.now_ms ~= nil then vise.perf.now_ms else nil
Prof.setup(now_ms, log)
-- The game's frames, as the parts' ticks see them: a tick that starts more than
-- FRAME_GAP_MS after the last tick ended starts a new frame. Long frames (LONG_MS or
-- more) are counted for the cost line: the frame graph's spikes, whatever made them.
local FRAME_GAP_MS, LONG_MS = 4, 50
local frame_start, last_tick_end = -math.huge, -math.huge
local long_frames, longest_frame, frames_seen = 0, 0, 0
-- Which jobs and game calls ran in the frame before each long frame (2026-12-17: the
-- launcher's hitches come every 8 frames with viDuty on, like a 250 ms timer). A key
-- whose frames end long far more often than the rest is what sets the game's stall off.
local ran_now: { [string]: boolean } = {}
local runs_in: { [string]: number } = {}
local long_after: { [string]: number } = {}
local function blame_line(): (string, { string })
	local base = long_frames / math.max(frames_seen, 1)
	local list = {}
	for key, n in runs_in do
		local l = long_after[key] or 0
		if n >= 10 and l >= 3 then
			table.insert(list, { key = key, n = n, l = l, lift = (l / n) / math.max(base, 0.001) })
		end
	end
	table.sort(list, function(a, b) return a.lift > b.lift end)
	local out = {}
	for i = 1, math.min(6, #list) do
		local e = list[i]
		table.insert(out, string.format("%s x%.1f (%d of %d)", e.key, e.lift, e.l, e.n))
	end
	table.clear(runs_in)
	table.clear(long_after)
	return string.format("viduty: long frames %.1f%%; most often after: ", 100 * base), out
end
local TELL_FRAME_MS, frame_told_at = 60, -math.huge -- (40 ms: one a second, the game's own spread)
local function guarded(part: string, what: string, f: (...any) -> ...any): (...any) -> ()
	local fails, told, spikes = 0, 0, 0
	local key = part .. " " .. what
	local is_tick = what == "tick"
	return function(...)
		local before = gcinfo()
		local t0 = Prof.begin()
		if is_tick and now_ms ~= nil and t0 - last_tick_end > FRAME_GAP_MS then
			local len = t0 - frame_start
			if frame_start > -math.huge and len < 2000 then
				frames_seen += 1
				if len >= LONG_MS then
					long_frames += 1
				end
				for k in ran_now do
					runs_in[k] = (runs_in[k] or 0) + 1
					if len >= LONG_MS then
						long_after[k] = (long_after[k] or 0) + 1
					end
				end
				-- Each long frame in the log, where it happened among the parts' own lines
				-- (2026-12-17: finding what sets off the game's hitches with viDuty on).
				if len >= TELL_FRAME_MS and t0 - frame_told_at >= 1000 then
					frame_told_at = t0
					log(string.format("viduty: long frame: %.0f ms", len))
				end
				if len > longest_frame then
					longest_frame = len
				end
			end
			frame_start = t0
			table.clear(ran_now)
		end
		if not is_tick then
			ran_now[key] = true
		end
		local ok, err = pcall(f, ...)
		local dt = Prof.finish(key, t0)
		if dt >= Pace.TAKEN_MS then
			Pace.done() -- a heavy run: the paced jobs leave this frame alone (lib\viduty\pace.luau)
		end
		if is_tick and now_ms ~= nil then
			last_tick_end = t0 + dt
		end
		if not ok then
			fails += 1
			if told < 5 or fails % 200 == 0 then
				told += 1
				log(string.format("viduty: %s's %s failed (%d so far; it keeps running): %s", part, what, fails, tostring(err)))
			end
		end
		local grew = gcinfo() - before
		if grew >= SPIKE_KIB and spikes < 20 then
			spikes += 1
			log(string.format("viduty: memory: %s's %s took %d KiB in one go (%d KiB now)", part, what, math.floor(grew), math.floor(gcinfo())))
		end
	end
end
-- Every game call (vise.native.call) the parts make, counted and timed by name, so the
-- cost line can name the busiest (2026-12-17: viDuty's script time is ~1 ms a frame but
-- the game runs ~4 fps slower and hitches more with it: the cost may be in the calls).
-- A call of Prof.NOTE_MS or more is named in its run's slow line (2026-12-19).
local native_stats: { [string]: { n: number, ms: number, max: number } } = {}
local native_total = 0
local counted_native: any = nil
if vise.native ~= nil and vise.native.call ~= nil and now_ms ~= nil then
	local real_call = vise.native.call
	local clock = now_ms :: () -> number
	local note_ms = Prof.NOTE_MS
	local function finish(name: any, t0: number, ...: any): ...any
		local dt = clock() - t0
		local key = if type(name) == "string" then name else tostring(name)
		local st = native_stats[key]
		if st == nil then
			st = { n = 0, ms = 0, max = 0 }
			native_stats[key] = st
		end
		st.n += 1
		st.ms += dt
		if dt > st.max then
			st.max = dt
			if dt >= note_ms then
				Prof.note(key, dt)
			end
		elseif dt >= note_ms then
			Prof.note(key, dt)
		end
		ran_now[key] = true
		native_total += 1
		return ...
	end
	counted_native = setmetatable({
		call = function(name: any, sig: any, ...: any): ...any
			return finish(name, clock(), real_call(name, sig, ...))
		end,
	}, { __index = vise.native })
end
-- The most called game calls and the slowest single calls, as lists for pack().
local function top_natives(frames: number): ({ string }, { string }, number)
	local list = {}
	for key, st in native_stats do
		table.insert(list, { key = key, n = st.n, ms = st.ms, max = st.max })
	end
	local per = math.max(frames, 1)
	table.sort(list, function(a, b) return a.n > b.n end)
	local by_n = {}
	for i = 1, math.min(6, #list) do
		local e = list[i]
		table.insert(by_n, string.format("%s %.1f", e.key, e.n / per))
	end
	table.sort(list, function(a, b) return a.max > b.max end)
	local by_max = {}
	for i = 1, math.min(5, #list) do
		local e = list[i]
		table.insert(by_max, string.format("%s %.1f (%.2f/f)", e.key, e.max, e.ms / per))
	end
	local total = native_total / per
	table.clear(native_stats)
	native_total = 0
	return by_n, by_max, total
end
local function part_timer(part: string): any
	if vise.timer == nil then
		return nil
	end
	-- One guard for each function given to after (2026-12-19: Util.every hands the same
	-- function over every tick, and a new guard each time was garbage every frame).
	local function after_with(label: string)
		local wrapped: { [any]: any } = setmetatable({}, { __mode = "kv" }) :: any
		return function(ms: number, f: () -> ())
			local g = wrapped[f]
			if g == nil then
				g = guarded(part, label, f)
				wrapped[f] = g
			end
			return vise.timer.after(ms, g)
		end
	end
	return setmetatable({
		every = function(ms: number, f: () -> ())
			return vise.timer.every(ms, guarded(part, "timer", f))
		end,
		-- (2026-12-17: after was not timed; the dash's radar and plate reader frames
		-- run every frame through it, by Util.every)
		after = after_with("after"),
		-- A timer whose runs are timed under their own name (Util.every's name).
		named = function(label: string)
			return setmetatable({
				after = after_with(label),
			}, { __index = vise.timer })
		end,
	}, { __index = vise.timer })
end

local loaded: { string } = {}
for _, name in PARTS do
	bus:loading(name)
	local part_vise = setmetatable({
		events = bus:part(name),
		storage = prefixed(name),
		on_tick = function(f: (...any) -> ())
			return vise.on_tick(guarded(name, "tick", f))
		end,
		timer = part_timer(name),
		native = counted_native or vise.native,
	}, { __index = vise })
	local ok, err = pcall(function()
		MODULES[name]()(part_vise)
	end)
	if ok then
		table.insert(loaded, name)
	else
		log(string.format("viduty: %s didn't load: %s", name, tostring(err)))
	end
end
bus:loaded()
-- Events from other scripts and VISE reach the parts outside their ticks and timers:
-- timed too, one key an event name ("event police.unit").
do
	local runners: { [string]: (() -> ()) -> () } = {}
	bus.outside = function(name: string, run: () -> ())
		local r = runners[name]
		if r == nil then
			r = guarded("event", name, function(go: () -> ())
				go()
			end)
			runners[name] = r
		end
		r(run)
	end
end

-- The cost lines. Frames: the most runs of any part's tick (VISE ticks every handler once
-- a frame; a script may only have a few handlers, so no extra one of our own: that was
-- refused live 2026-12-17, "Luau tick handler limit exceeded", and the reload with it).
-- Each line stays under VISE's 256 characters (2026-12-19: the old single line was cut
-- off, top list and all). Off duty only every COST_IDLE_MS (nothing much runs then).
local COST_REPORT_MS = 20000
local COST_IDLE_MS = 60000
-- What is going on, from Prof.state (the parts set it): "on duty, call, 2 units".
local function state_words(): string
	local st = Prof.state
	local words = { if st.duty == true then "on duty" else "off duty" }
	if st.call ~= nil and st.call ~= false then
		table.insert(words, "call " .. tostring(st.call))
	end
	if type(st.units) == "number" and st.units > 0 then
		table.insert(words, string.format("%d unit(s)", st.units))
	end
	if st.stop == true then
		table.insert(words, "stop")
	end
	if st.pursuit == true then
		table.insert(words, "pursuit")
	end
	return table.concat(words, ", ")
end
local LINE_MAX = 250 -- (VISE cuts a log line at 256 characters)
local function cut(line: string): string
	return if #line > LINE_MAX then string.sub(line, 1, LINE_MAX - 3) .. "..." else line
end
-- A list as whole lines: as many items a line as fit, the rest on "(more)" lines, so
-- nothing is cut off (2026-12-19 live: the pieces and game-call lines were cut mid-text).
local function pack(out: { string }, head: string, items: { string })
	local more = (string.gsub(head, ": $", " (more): "))
	local line, n = head, 0
	for _, item in items do
		local sep = if n == 0 then "" else ", "
		if n > 0 and #line + #sep + #item > LINE_MAX then
			table.insert(out, line)
			line, n, sep = more, 0, ""
		end
		line ..= sep .. item
		n += 1
	end
	table.insert(out, cut(line))
end
-- Lines logged a few at a time, a tick apart: VISE keeps at most 16 lines a script
-- tick, and the other parts log in the same tick too.
local LINES_A_TICK = 5
local function log_spread(lines: { string })
	local at = 1
	local function some()
		for _ = 1, LINES_A_TICK do
			if at > #lines then
				return
			end
			log(lines[at])
			at += 1
		end
		if at <= #lines and not pcall(vise.timer.after, 1, some) then
			for i = at, #lines do
				log(lines[i])
			end
		end
	end
	some()
end
if now_ms ~= nil and vise.timer ~= nil then
	local since = now_ms()
	vise.timer.every(COST_REPORT_MS, function()
		local t = now_ms()
		if Prof.state.duty ~= true and t - since < COST_IDLE_MS - 1000 then
			return -- off duty: one report a minute
		end
		local frames = 0
		for key, c in Prof.runs do
			if string.sub(key, -5) == " tick" and c.n > frames then
				frames = c.n
			end
		end
		local secs = math.max((t - since) / 1000, 0.001)
		local fps = frames / secs
		local per = math.max(frames, 1)
		local sum = Prof.sum(Prof.runs)
		local runs = Prof.top(Prof.runs, frames, 7, "ms")
		local peaks = Prof.top(Prof.runs, frames, 6, "max")
		local pieces = Prof.top(Prof.pieces, frames, 7, "ms")
		local piece_peaks = Prof.top(Prof.pieces, frames, 6, "max")
		Prof.clear(Prof.runs)
		Prof.clear(Prof.pieces)
		local whole = ""
		if vise.perf.stats ~= nil then
			local ok_s, snap = pcall(vise.perf.stats)
			if ok_s and type(snap) == "table" and type(snap.scripts) == "table" then
				local all = 0
				for _, sc in snap.scripts do
					all += sc.avg_ms or 0
					if type(sc.name) == "string" and string.find(sc.name, "viduty", 1, true) ~= nil then
						whole = string.format("; VISE: viduty %.2f ms a tick (most %.1f), all scripts %.2f", sc.avg_ms or 0, sc.max_ms or 0, all)
					end
				end
				pcall(vise.perf.reset)
			end
		end
		local blame_head, blame = blame_line()
		local lines = {}
		table.insert(lines, cut(string.format("viduty: cost: %s; %.1f fps; parts %.2f ms a frame (%.0f%%)%s; frames %d, %d of %d ms+, longest %.0f; %d waited a tick",
			state_words(), fps, sum / per, 100 * (sum / per) / (1000 / math.max(fps, 1)), whole,
			frames_seen, long_frames, LONG_MS, longest_frame, Pace.waited)))
		Pace.waited = 0
		frames_seen, long_frames, longest_frame = 0, 0, 0
		-- "key ms-a-frame (longest single run)"
		pack(lines, "viduty: cost runs: ", runs)
		pack(lines, "viduty: cost peaks: ", peaks)
		if #pieces > 0 then
			pack(lines, "viduty: cost pieces: ", pieces)
			pack(lines, "viduty: cost piece peaks: ", piece_peaks)
		end
		if native_total > 0 then
			local by_n, by_max, total = top_natives(frames)
			pack(lines, string.format("viduty: game calls: %.0f a frame; most: ", total), by_n)
			pack(lines, "viduty: slowest game calls (ms): ", by_max)
		end
		pack(lines, blame_head, if #blame > 0 then blame else { "nothing stands out" })
		log_spread(lines)
		since = t
	end)
end

local kib = memory_kib()
log(string.format("viduty: loaded %d of %d parts (%s); memory %d KiB%s", #loaded, #PARTS,
	table.concat(loaded, ", "), kib,
	if kib > MEMORY_WARN_KIB then "; that is over 6 MiB of the 8 MiB a script gets" else ""))
bus:log_subscriptions()

-- Memory, read every second: the heap just after the collector freed a lot is
-- close to what is really kept. Logged once a minute for the first half hour
-- of a run (the lowest after a collection and the highest), and whenever the
-- highest goes over 7 MiB.
if vise.timer ~= nil then
	local last, low, high, told, secs = memory_kib(), math.huge, 0, 0, 0
	vise.timer.every(1000, function()
		local now = memory_kib()
		if now < last - 128 and now < low then
			low = now
		end
		high = math.max(high, now)
		last = now
		secs += 1
		if secs >= MEMORY_CHECK_MS / 1000 then
			if told < 30 or high > 7 * 1024 then
				told += 1
				log(string.format("viduty: memory %s KiB kept (lowest after a collection), %d KiB at most, the last minute",
					if low < math.huge then tostring(low) else "?", high))
			end
			secs, low, high = 0, math.huge, 0
		end
	end)
end
