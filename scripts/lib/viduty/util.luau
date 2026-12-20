-- viDuty: small helpers the viDuty scripts share (require("viduty/util")).
-- Handles travel between scripts as hex (vise.events can't carry the raw bytes
-- safely), and sets of handles are kept in a script's storage the same way.
local Util = {}

-- Is the car's siren SOUND on? Asking the game (VEHICLE::IS_VEHICLE_SIREN_AUDIO_ON)
-- stalls its next frame by ~30 ms (2026-12-17: 72 of 74 frames that asked ended long,
-- the yellow lines on the fps graph). So: never asked while the lights are off (no
-- sound without them), and at most once every SIREN_ASK_MS a car; the answer is kept.
local SIREN_ASK_MS = 3000
local siren_heard: { [string]: { at: number, on: boolean } } = {}
local siren_kept = 0
function Util.siren_heard(call, car: string, lit: boolean): boolean
	if not lit then
		siren_heard[car] = nil
		return false
	end
	local now = if vise ~= nil and vise.perf ~= nil and vise.perf.now_ms ~= nil then vise.perf.now_ms() else 0
	local kept = siren_heard[car]
	if kept ~= nil and now - kept.at < SIREN_ASK_MS then
		return kept.on
	end
	local ok, on = call("VEHICLE::IS_VEHICLE_SIREN_AUDIO_ON", "h->b", car)
	local heard = ok ~= false and on == true
	if kept == nil then
		siren_kept += 1
		if siren_kept > 64 then -- old cars: start over now and then
			table.clear(siren_heard)
			siren_kept = 1
		end
	end
	siren_heard[car] = { at = now, on = heard }
	return heard
end

function Util.can_speak(call, ped)
	local checked, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
	if not checked or dead ~= false then return false end
	local _, fatal = call("PED::IS_PED_FATALLY_INJURED", "h->b", ped)
	return fatal ~= true
end

function Util.to_hex(s: string): string
	return (string.gsub(s, ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

function Util.from_hex(s: string): string
	return (string.gsub(s, "%x%x", function(h)
		return string.char(tonumber(h, 16) :: number)
	end))
end

-- The game's own jobs on the buttons our lists use, switched off every tick
-- while one is up (Util.hold_back), so a press picks a row and nothing else:
-- D-pad up (INPUT_PHONE and two the probe found), D-pad down (radiopanel.luau's
-- set: SELECT_RADAR_MODE, REVEAL_HUD, HUD_SPECIAL, CHARACTER_WHEEL,
-- MULTIPLAYER_INFO, two more), A (SPRINT, JUMP), B (RELOAD, MELEE_ATTACK, COVER,
-- DIVE). Every hash is in the game's action table (joaat of the name, the exe's
-- table at .rdata 0x06191240), the same path as the police computer's.
Util.LIST_BLOCK = {
	0x4CF871D0, 0x360F061B, 0x468911EE,
	0x0F39B3D4, 0xCF8A4ECA, 0x580C4473, 0x972F8D1E, 0xE8342FF2, 0x548B5C3F, 0x293BF09C,
	0x8FFC75D6, 0xD9D0E1C0,
	0xE30CD707, 0xB2F377E8, 0xDE794E3E, 0x06052D11,
}

-- D-pad down as the game reads it for scripts (a DualSense too), never switched off:
-- GAME_MENU_DOWN (D-pad only: the stick has its own GAME_MENU_STICK_* actions; live
-- 2026-12-11), SCRIPT_PAD_DOWN, FRONTEND_DOWN, the car's (0x84543902, live in a car).
Util.DPAD_DOWN_READS = { 0x4403F97F, 0xB1DA5574, 0x05CA7C52, 0x84543902 }

-- Taps of one button (D-pad down: a tap does what fits, two taps open a list; a
-- hold is the game's own menu, never ours). Feed it every tick: is the button down
-- now, and the clock in ms. It answers "tap" once a tap had no second within
-- gap_ms, "double" for two taps in a row, nil otherwise. A press held tap_ms or
-- longer is a hold: not counted, and a tap waiting for its second goes out first.
export type Tapper = {
	feed: (down: boolean, now: number) -> string?,
	reset: () -> (),
	holding: () -> boolean,
}
function Util.tapper(tap_ms: number?, gap_ms: number?): Tapper
	local TAP: number = tap_ms or 450
	local GAP: number = gap_ms or 350
	local down_at: number? = nil -- this press began (ms)
	local held = false -- this press is a hold
	local first_at: number? = nil -- a tap let go then, waiting for a second
	local t = {}
	function t.feed(down: boolean, now: number): string?
		if down then
			if down_at == nil then
				down_at = now
				if first_at ~= nil and now - first_at > GAP then
					first_at = nil
					return "tap" -- too late for a second: this press starts afresh
				end
			end
			local since = down_at :: number
			if not held and now - since >= TAP then
				held = true
				if first_at ~= nil then
					first_at = nil
					return "tap" -- the first one stands; this press is a hold
				end
			end
			return nil
		end
		if down_at ~= nil then
			local was_hold = held
			down_at, held = nil, false
			if not was_hold then
				if first_at ~= nil then
					first_at = nil
					return "double"
				end
				first_at = now
			end
			return nil
		end
		if first_at ~= nil and now - (first_at :: number) > GAP then
			first_at = nil
			return "tap"
		end
		return nil
	end
	function t.reset()
		down_at, held, first_at = nil, false, nil
	end
	function t.holding(): boolean
		return held
	end
	return t :: Tapper
end

-- PAD::DISABLE_CONTROL_ACTION "i32,u32,b->" (player control 0) on each, for this
-- tick (live every tick in lightbar.luau and the police computer).
function Util.hold_back(call: (string, string, ...any) -> ...any, list: { number })
	for _, h in list do
		call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, false)
	end
end

-- A set of handles in a script's storage (vise.storage), as comma-separated hex.
function Util.load_handles(storage: any, key: string, into: { [string]: boolean })
	local saved = storage.get(key)
	if type(saved) == "string" then
		for hex in string.gmatch(saved, "%x+") do
			if #hex == 32 then
				into[Util.from_hex(hex)] = true
			end
		end
	end
end

function Util.save_handles(storage: any, key: string, from: { [string]: boolean })
	local list = {}
	for handle in from do
		table.insert(list, Util.to_hex(handle))
	end
	if #list == 0 then
		storage.remove(key)
	else
		storage.set(key, table.concat(list, ","))
	end
end

-- Runs fn every `ms` (1: every VISE tick) as a chain of one-shot timers, the
-- next one set before fn runs. VISE gives a callback 20000 steps; one that
-- runs out fails as it returns even when a pcall caught the error, and VISE
-- cancels a repeating timer that fails: with vise.timer.every one long frame
-- stopped viDuty's screens for good (2026-12-11). Here that run is lost and
-- the next one goes ahead. `told(n, err)` hears of the nth failed run (the
-- first three, then every 100th) on the run after it, with fresh steps.
-- False when there's no timer to run on.
-- `name` (optional): what viduty.luau's cost lines call these runs, when the timer
-- can name them (a part's timer: "<part> <name>" instead of "<part> after").
-- `ms` may be a function, asked before each wait (2026-12-19: a loop that ticks every
-- frame only while there is something to watch, slower while there is nothing).
function Util.every(timer: any, ms: number | () -> number, fn: () -> (), told: ((number, string) -> ())?, name: string?): boolean
	if timer == nil or timer.after == nil then
		return false
	end
	if name ~= nil and type(timer.named) == "function" then
		local ok_n, t = pcall(timer.named, name)
		if ok_n and type(t) == "table" and t.after ~= nil then
			timer = t
		end
	end
	local failed: any = nil
	local fails = 0
	local function wait_ms(): number
		if type(ms) == "function" then
			local ok, v = pcall(ms)
			return if ok and type(v) == "number" then v else 1
		end
		return ms :: number
	end
	local function run()
		pcall(timer.after, wait_ms(), run)
		if failed ~= nil then
			local e = failed
			failed = nil
			fails += 1
			if told ~= nil and (fails <= 3 or fails % 100 == 0) then
				pcall(told, fails, tostring(e))
			end
		end
		local ok, err = pcall(fn)
		if not ok then
			failed = err -- an assignment: no step taken, so it's kept even with the steps spent
		end
	end
	return (pcall(timer.after, wait_ms(), run))
end

-- A look read off one of the game's own cars (tools/car_look_probe.luau):
-- { slot hash, mod item hash, slot hash, mod item hash, ... }. fit_look puts
-- it on one of ours, n native calls a step: adds every item, reads them back,
-- adds what didn't take once more, reads those again. step returns nil while
-- working, then the line to log. VEHICLE::_ADD_MOD_ITEM_TO_VEHICLE doesn't
-- check that the car has a mod part (traced 2026-12-11; the read does), so
-- nothing is added unless the car's first paint reads back first.
local READ_ITEM, ADD_ITEM = "VEHICLE::_GET_CURRENT_MOD_ITEM_IN_SLOT_ON_VEHICLE", "VEHICLE::_ADD_MOD_ITEM_TO_VEHICLE"
local PAINT1_SLOT = 0xFDB508CB
export type LookJob = { step: (n: number) -> string? }
function Util.fit_look(call: (string, string, ...any) -> ...any, car: string, look: { number }): (LookJob?, string?)
	local ok, paint = call(READ_ITEM, "h,u32->u32", car, PAINT1_SLOT)
	if not ok or type(paint) ~= "number" or paint == 0 or paint == 0xFFFFFFFF then
		return nil, "its first paint didn't read back (" .. tostring(paint) .. "): the look is left off"
	end
	local total = #look // 2
	local phase, i = "add", 1
	local todo: { number } = {} -- pair numbers
	for k = 1, total do
		todo[k] = k
	end
	local missed: { number } = {}
	local readded = 0
	local function has(k: number): boolean
		local ok_r, got = call(READ_ITEM, "h,u32->u32", car, look[k * 2 - 1])
		return ok_r and got == look[k * 2]
	end
	local job: LookJob = {
		step = function(n: number): string?
			local last = math.min(#todo, i + n - 1)
			for j = i, last do
				local k = todo[j]
				if phase == "add" or phase == "readd" then
					call(ADD_ITEM, "h,u32,b->", car, look[k * 2], false)
				elseif not has(k) then
					table.insert(missed, k)
				end
			end
			i = last + 1
			if i <= #todo then
				return nil
			end
			i = 1
			if phase == "add" or phase == "readd" then
				phase = if phase == "add" then "check" else "recheck"
				return nil
			end
			if phase == "check" and #missed > 0 then
				todo, missed, readded, phase = missed, {}, #missed, "readd"
				return nil
			end
			phase = "done"
			todo = {}
			return string.format("%d of %d items on (%d added twice)", total - #missed, total, readded)
		end,
	}
	return job, nil
end

function Util.plate_for(car: string): string
	local h = 7
	for i = 1, #car do
		h = (h * 31 + string.byte(car, i)) % 2147483647
	end
	local letters = "ABCDEFGHJKLMNPRSTUVWXYZ"
	local function letter(n: number): string
		local k = n % #letters + 1
		return string.sub(letters, k, k)
	end
	return string.format("%d%s%s%s %03d", h % 9 + 1, letter(h // 9), letter(h // 207), letter(h // 4761), (h // 109503) % 1000)
end

return Util
