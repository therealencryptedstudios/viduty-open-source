--!strict
-- viDuty: VISE's UI kit, loaded once for every part that draws with it (the
-- police computer, the radio panel): require("viduty/uikit").load(log) gives the
-- kit, or nil and why. viDuty is one script, so its parts share one copy of
-- the kit, and the kit hooks the game's controls in on its first tick
-- (use_game_controls). The car's reads below are wrapped in at load, so
-- they're there whichever part ticks the kit first.
--
-- The controller in the car. The kit reads the game's menu actions, but in
-- the car the game keeps those off for the D-pad and the bumpers: only A and
-- B reached the computer (live 2026-12-11 09:4x). Every one of the game's 858
-- actions was read while each button was pressed in the car (10:2x): these
-- fire for one button each, steadily, and the kit switches none of them off,
-- so the kit reads them too (PAD::IS_CONTROL_PRESSED on pad 0, the kit's own
-- read in this same place).

local Controls = require("viduty/controls")
local UIKit = {}

UIKit.PAD_MORE = {
	up = { 0x760A9C6F, 0x468911EE },
	down = { 0x84543902, 0x548B5C3F },
	left = { 0x540B2C5C, 0x1C69712E },
	right = { 0xC1989F95, 0x51B5B887 },
	tab_left = { 0x69E6224A, 0x098C0832 },
	tab_right = { 0x31219490, 0xB3F388BC },
} :: { [string]: { number } }
local PAD_RAW: { [string]: string } = {
	up = "raw:DPAD_UP", down = "raw:DPAD_DOWN", left = "raw:DPAD_LEFT", right = "raw:DPAD_RIGHT",
	tab_left = "raw:LB", tab_right = "raw:RB",
}

local UI: any = nil
local failed: string? = nil
local pad_seen: { [string]: boolean } = {}

local function pressed(hash: number): boolean
	local ok, r = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, hash)
	return ok and r == true
end

local function wrap(kit: any, log: (string) -> ())
	local input = kit.input
	if type(input) ~= "table" or type(input.use_game_controls) ~= "function" then
		log("controller in the car: the kit has no control hook; D-pad and bumpers stay the kit's own")
		return
	end
	local base = input.use_game_controls
	input.use_game_controls = function(held: any, block: any)
		local more: { [string]: () -> boolean } = {}
		if type(held) == "table" then
			for k, f in held do
				more[k] = f
			end
		end
		for action, hashes in UIKit.PAD_MORE do
			local own = more[action]
			local function read(): boolean
				if own ~= nil and own() then
					return true
				end
				for _, h in hashes do
					if pressed(h) then
						if not pad_seen[action] then
							pad_seen[action] = true
							log(string.format("controller: %s read from the game's action 0x%08X", action, h))
						end
						return true
					end
				end
				return false
			end
			more[action] = read
			more[PAD_RAW[action]] = read
		end
		return base(more, block)
	end
end

-- The kit's tick, at most once a game tick: the police computer, the radio
-- panel and viDuty's own screens (display.luau) each tick it while they're
-- up, and a second tick in the same game tick would draw everything twice.
-- false and why when the kit isn't there or its tick failed.
local ticked_at: number? = nil
function UIKit.tick(dt: number): (boolean, string?)
	if UI == nil then
		return false, failed or "not loaded"
	end
	local ok_s, st = pcall(vise.stats)
	local now = if ok_s and type(st) == "table" and type(st.ticks) == "number" then st.ticks else nil
	if now ~= nil and now == ticked_at then
		return true, nil
	end
	ticked_at = now
	local ok, err = pcall(UI.tick, dt)
	return ok, if ok then nil else tostring(err)
end

-- The kit, loaded on the first call; nil and why when it can't load.
function UIKit.load(log: (string) -> ()): (any, string?)
	if UI ~= nil then
		return UI, nil
	end
	if failed ~= nil then
		return nil, failed
	end
	local ok, kit = pcall(require, "ui_kit")
	if not ok or type(kit) ~= "table" then
		failed = tostring(kit)
		log("the UI kit didn't load: " .. tostring(failed))
		return nil, failed
	end
	wrap(kit, log)
	local ok_parts, parts = pcall(require, "ui_kit_parts")
	if ok_parts and type(parts) == "table" and type(parts.button_label) == "function" then
		parts.button_label = Controls.button
	end
	UI = kit
	return kit, nil
end

return UIKit
