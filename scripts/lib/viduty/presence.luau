-- viDuty: on duty, people treat you as an officer, not as an armed civilian.
--
-- What the game does to Jason or Lucia: anyone who sees a weapon in their hand
-- gets a "shocking event" (people panic, guards turn on them), what they do is
-- witnessed and reported as crimes, and people get agitated when they stand
-- close or bump into them. So, on duty:
--   - what you do isn't seen, witnessed or reported as a crime
--     (LAW::_SET_ALL_PEDS_IGNORE_PED_CRIMES, _SUPPRESS_WITNESSES_FOR_PED,
--     _SUPPRESS_WITNESS_REPORTS_FOR_PED: three bits on the law record that
--     also holds the wanted-level flag). Put back twice a second: the game
--     clears that wanted flag by itself, so it may clear these too.
--   - nobody gets agitated by you (EVENT::SUPPRESS_AGITATION_EVENTS_NEXT_FRAME
--     every tick: one byte the game clears each frame).
--   - with a weapon in your hand and nothing violent going on, the game's
--     shocking events are off (EVENT::_DISABLE_SHOCKING_EVENTS: one byte that
--     stays as set). They're the whole game's, not yours alone, so they're
--     off only then: the moment you fire, or a suspect turns violent, they're
--     back on for a while, and people run from gunfire as ever.
-- storage remembers that we hold that byte, so off duty, an unload and the
-- next load all give it back.
--
-- Game side (1.0.2.1), handlers read 2026-12-13: each native writes one bit
-- or one byte and nothing else. Not seen in the game yet when this was written.

local Presence = {}

Presence.UNARMED = 0x5595784F -- joaat("WEAPON_UNARMED"), as in resist.luau
-- In checks (the duty part runs one every 250 ms).
Presence.HOT_SHOT_CHECKS = 80 -- 20 s after your own shot
Presence.HOT_FIGHT_CHECKS = 120 -- 30 s after a suspect turns violent
local LAW_EVERY = 2 -- the law bits are put back every this many checks
local LAW_BITS = {
	"LAW::_SET_ALL_PEDS_IGNORE_PED_CRIMES",
	"LAW::_SUPPRESS_WITNESSES_FOR_PED",
	"LAW::_SUPPRESS_WITNESS_REPORTS_FOR_PED",
}

export type Deps = {
	call: (name: string, sig: string, ...any) -> (boolean, any),
	log: (message: string) -> (),
	storage: { get: (key: string) -> any, set: (key: string, value: any) -> () },
	enabled: boolean?,
}

function Presence.new(deps: Deps)
	local call, log, storage = deps.call, deps.log, deps.storage
	local enabled = deps.enabled ~= false
	local flagged: string? = nil -- the ped that has the law bits
	local quiet = false -- shocking events are off, by us
	local no_switch = false -- the game or VISE doesn't take the switch
	local armed = false
	local hot = 0 -- checks left in which people react as usual
	local checks = 0
	local recovered = false
	local stats = { ignored = 0, shots = 0, fights = 0 }

	local function set_quiet(on: boolean, why: string)
		if on == quiet or (on and no_switch) then return end
		if not call("EVENT::_DISABLE_SHOCKING_EVENTS", "b->", on) then
			no_switch = true
			return
		end
		quiet = on
		storage.set("shock_off", on)
		if on then
			stats.ignored += 1
			log("weapon out, nothing going on: people ignore it (shocking events off)")
		else
			log("people react as usual again: " .. why .. " (shocking events on)")
		end
	end

	-- An earlier load (or a script error) may have left shocking events off.
	local function recover()
		if recovered then return end
		recovered = true
		if storage.get("shock_off") == true then
			call("EVENT::_DISABLE_SHOCKING_EVENTS", "b->", false)
			storage.set("shock_off", false)
			log("shocking events given back to the game (an earlier load had left them off)")
		end
	end

	local function law_bits(ped: string, on: boolean)
		for _, name in LAW_BITS do
			call(name, "h,b->", ped, on)
		end
	end

	local self = {}

	-- Every tick on duty.
	function self.frame(ped: string)
		if not enabled then return end
		call("EVENT::SUPPRESS_AGITATION_EVENTS_NEXT_FRAME", "->")
		if armed then
			local ok, shooting = call("PED::IS_PED_SHOOTING", "h->b", ped)
			if ok and shooting == true then
				if hot == 0 then
					stats.shots += 1
					vise.events.emit("police.you_fired", {}) -- (backup.luau: the officers look for anyone you hit)
				end
				hot = math.max(hot, Presence.HOT_SHOT_CHECKS)
				set_quiet(false, "you fired")
			end
		end
	end

	-- Every check (250 ms) on duty.
	function self.check(ped: string)
		recover()
		if not enabled then return end
		if flagged ~= ped or checks % LAW_EVERY == 0 then
			law_bits(ped, true)
			if flagged ~= ped then
				flagged = ped
				log("people treat you as an officer: what you do isn't witnessed or reported, nobody gets agitated by you")
			end
		end
		checks += 1
		local ok, weapon = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped)
		armed = ok and type(weapon) == "number" and weapon ~= 0 and weapon ~= Presence.UNARMED
		if hot > 0 then
			hot -= 1
		end
		if armed and hot == 0 then
			set_quiet(true, "")
		elseif not armed then
			set_quiet(false, "weapon away")
		end
	end

	-- Every check off duty: only the leftover of an earlier load.
	function self.idle()
		recover()
	end

	-- Something violent started (a suspect fights or draws): people react as
	-- usual for this many checks.
	function self.heat(for_checks: number, why: string)
		if not enabled then return end
		if hot == 0 then stats.fights += 1 end
		hot = math.max(hot, for_checks)
		set_quiet(false, why)
	end

	-- Off duty or unload: everything back as the game had it.
	function self.stop(ped: string?)
		recover()
		set_quiet(false, "off duty")
		if flagged ~= nil then
			if ped ~= nil then law_bits(ped, false) end
			flagged = nil
		end
		armed = false
		hot = 0
	end

	-- Whether people are ignoring your weapon right now.
	function self.calm(): boolean
		return quiet
	end

	function self.summary(): string
		return string.format("people ignored your weapon %d time(s), reacted to %d shooting(s) of yours and %d fight(s)",
			stats.ignored, stats.shots, stats.fights)
	end

	return self
end

return Presence
