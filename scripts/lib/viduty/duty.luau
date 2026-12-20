-- Police mod: go on duty at a police station's locker room (lib/viduty/locker.luau;
-- F8 and the duty list off duty set a waypoint to the nearest station), off duty
-- there or anywhere with F8 / the radio menu.
--
-- On duty:
--   - your "wanted level disabled" flag is set
--     (LAW::_SET_WANTED_ACTION_IGNORED_FOR_PED); the game turns it off again
--     within a quarter of a second, so it is put back every tick. The most
--     stars you can get is 0 and any wanted level left is cleared (a backstop);
--   - the police ignore you. You stay in your own relationship group: in the
--     police's ("COP") you couldn't shoot their friends, everyone else, either;
--   - the police within 60 m stay calm: twice a second the people near you
--     are listed (ENTITY::_GET_ENTITIES_NEAR_POINT into an itemset) and each
--     officer (PED::_IS_PED_A_COP) has their reactions to events blocked and
--     can't be hurt by your group, so you can't shoot them (kept on purpose);
--     one already running away is stopped. Out of range or off duty they
--     react and can be hurt again.
--   - everyone else treats you as an officer, not as an armed civilian
--     (lib/viduty/presence.luau): what you do isn't witnessed or reported,
--     nobody gets agitated by you, and a weapon in your hand is ignored until
--     you fire or a suspect turns violent. Setting duty_cop_presence.
--   - Order: lock on to a person (not an officer) and press the game's Taunt
--     (INPUT_INTERACT_LOCKON_NEG): they put their hands up like robbery
--     victims (TASK::_TASK_INTIMIDATED_2, you as the threat, their reactions
--     to events blocked) until you're 20 m away or go off duty.
--     (TASK::TASK_HANDS_UP ran but showed nothing.) Twice a second the task
--     (TASK::GET_SCRIPT_TASK_STATUS, task 106) is checked and given again if
--     something replaced it, a few times at most; its state is logged as it
--     changes (TASK::_IS_INTIMIDATED_TASK_IN_STATE). The person is the game's
--     interaction target (PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY). That
--     read is empty on about half the presses (live): then the wider read
--     (third flag: free aim and focus; nobody dead or in a vehicle), else
--     the nearest person on foot in front of you (faced_person). If the
--     button doesn't read, their insult answering your taunt
--     (PED::_GET_IS_PED_INSULTING_PED) does. Needs `buf` arguments.
--     The lock-on prompt says "Order" for "Taunt" on duty
--     (VISE::_SET_TEXT_LABEL on INTERACT_INSULT and INTERACT_TAUNT); without
--     that native it says Taunt and Order still works.
--   - The talk menu: locked on to someone you stopped, the lock-on menu
--     offers Frisk (triangle), Ask for ID (cross) and Let them go (square):
--     our options in an interaction group made on the person (see
--     TALK_ROWS). A press is PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED
--     going true, or INPUT_INTERACT_LOCKON_POS / _NEG if the game's reworded
--     rows show instead. The ID (made-up name, date of birth, warrant check)
--     and the frisk's find are picked once per person and show in the hint
--     box. Let them go: they walk off (TASK::TASK_WANDER_STANDARD); their
--     answer to your taunt doesn't stop them again for 10 s.
-- Off duty: all of that is undone, and anyone ordered to stop is let go.
--
-- Itemsets need VISE's script-context check (vise.log: "script ticks wait
-- for a game script with a resource container"); without it
-- ITEMSETS::CREATE_ITEMSET crashed the game.
--
-- Which entity type of _GET_ENTITIES_NEAR_POINT lists people is found once
-- (a census written to vise.log) and kept in storage.
--
-- On/off duty is kept in scripts\.data\police_duty.json, so it survives
-- reloads and game restarts.
--
-- Going on or off duty shows the game's hint box (lib\viduty_hud.luau).
-- Shared code: lib\viduty_*.luau (require); install copies scripts\lib too.
--
-- Story missions that give you a wanted level on purpose may not work on duty:
-- go off duty for them. With the setting duty_station_only off, F8 and the duty
-- list put you on duty anywhere, as before the locker rooms.

return function(vise: any)
local Hud = require("viduty/hud")
local Controls = require("viduty/controls")
local People = require("viduty/people")
local Util = require("viduty/util")
local Prof = require("viduty/prof")
local Pace = require("viduty/pace")
local Resist = require("viduty/resist")
local ListMenu = require("viduty/listmenu")
local Agency = require("viduty/agency")
local Display = require("viduty/display")
local Settings = require("viduty/settings")
local StationAccess = require("viduty/station_access")
local Stations = require("viduty/stations")
local Locker = require("viduty/locker")
local Presence = require("viduty/presence")

local KEY = "F8"
-- On duty only at a station's locker room (its prompts need duty_at_stations).
local STATION_ONLY = Settings.duty_station_only ~= false and Settings.duty_at_stations ~= false
local AT_STATION_M = 45 -- this near a station: you're told to use its locker room, no waypoint
local MENU_KEY = if type(Settings.radio_key) == "string" then Settings.radio_key else "F5"
local PLAYER_CONTROL = 0 -- PAD control index for the player's controls
local ACCEPT_TOKEN = Hud.ACCEPT_TOKEN -- the game draws this as the hint box's button
local CHECK_MS = 250
local CALM_EVERY = 2 -- checks, so twice a second
local CENSUS_EVERY = 20 -- checks, so every 5 seconds while the people type is unknown
local CALM_RADIUS = 60.0
local DEFAULT_MAX_WANTED = 6
-- Relationship groups are joaat hashes of their names, as in GTA 5: the
-- player's group read back as joaat("PLAYER") in game 1.0.2.1, and the exe
-- checks for joaat("COP") by name.
local PLAYER_GROUP = vise.joaat("PLAYER")
local COP_GROUP = vise.joaat("COP")
-- Order (see the top): the game's Taunt while locked on to a person.
local ORDER_ACTION = vise.joaat("INPUT_INTERACT_LOCKON_NEG") -- 0x26A18F47
local ORDER_RELEASE_M = 20.0 -- an ordered person is let go when you're this far away
local ORDER_REACH_M = 8.0 -- Order with no lock-on target read: how far in front of you
-- Some people run or fight instead of stopping (lib\viduty_resist); this scales
-- the chances (0: everyone stops, as in the golden fake runs).
local RESIST_ODDS = 1.0
-- _TASK_INTIMIDATED_2's script task number (ScriptTaskTypes 0x6A, set in
-- its worker 0x044E3D10) and the GET_SCRIPT_TASK_STATUS values that mean
-- it's on. Its int argument picks the reaction: a key into the game's table
-- of 12 reaction definitions (-1 "invalid", 0 to 10; read live).
local INTIMIDATED_TASK = 106
-- The reactions that stand with hands up, tried live: 2, 3 (plain standing)
-- and 6 are good; 4 looks like 2; 0 sits on the ground; 1 kneels; 5 and 7
-- get down on the ground as if surrendering (for a later "get down"
-- order); 8 to 10 not judged. Each order picks one at random so people
-- don't all react the same.
local ORDER_TYPES = { 2, 3, 6 }
-- Gunpoint (devboard "Gunpoint commands", 2026-12-15): Order with a gun drawn (WEAPON::IS_PED_ARMED
-- "h,i32->b", flags 4 = a gun in hand; a holstered one isn't) and you shout your recorded line;
-- most who'd stop get on the ground, the rest freeze with their hands up; runners and fighters
-- still run or fight (resist.luau's odds).
local GUNPOINT_GROUND = 0.7
local ARMED_GUN, ARMED_ANY = 4, 7
local INTIMIDATED_STATES = 16 -- states looked for when logging which one they're in
local TASK_WAITING = 0
local TASK_PERFORMING = 1
local ORDER_TRIES = 6 -- how often a replaced hands-up task is given again
-- The prompt's words while on duty. A text label is the joaat hash of its
-- name; the lock-on prompt's Taunt shows INTERACT_INSULT (seen live).
local ORDER_LABELS = { vise.joaat("INTERACT_INSULT"), vise.joaat("INTERACT_TAUNT") }
local ORDER_WORD = "Order"
local WORDS_EVERY = 16 -- checks between setting the words again while on duty (4 s)
-- The talk menu (see the top). Frisk: the game's group recipe, as logged.
local FRISK = {
    group = 0x40D33625,
    group_flags = { 0x82F0455F, 0x1F243D4A },
    contexts = { 0x48E487D2, 0x43491B04 },
    option = 0x63364687,
    label = 0x1845CA86,
    option_flags = { 0x60AEF3C0, 0xBF4E2F6A, 0x6FB9289D },
    order = 5,
}
-- Ask for ID and Let them go as our own options in that group too: the game
-- greys its own Greet and Taunt rows on a person with their hands up. Kinds
-- from the game's table of interaction kinds (709 kinds, 0x150 bytes each,
-- button at +0x08): 0xDCD2ACDB on INPUT_INTERACT_LOCKON_POS (cross),
-- 0x9E585770 on _NEG (square); Frisk's kind is on INPUT_INTERACT_LOCKON_Y.
-- Presses are also read from the buttons, in case the game's rows show.
local TALK_ROWS = {
    { key = "id", kind = 0xDCD2ACDB },
    { key = "let_go", kind = 0x9E585770 },
}
local ROWS_LOG_AFTER = 4 -- checks (1 s) after the rows are made before their state is logged
local GREET_LABEL = vise.joaat("INTERACT_GREET") -- 0x914B67CF
local ID_ACTION = vise.joaat("INPUT_INTERACT_LOCKON_POS") -- 0xF63A17F9
local TALK_WORDS = { frisk = "Frisk", id = "Ask for ID", let_go = "Let them go" }
local LET_GO_QUIET = 40 -- checks (10 s) in which a let-go person's insult doesn't stop them again
-- For a while after Let them go the game doesn't report that person as your
-- lock-on target; Order with no target read then means them, if still close.
local REORDER_CHECKS = 120 -- 30 s
local REORDER_M = 15
local last_let_go: string? = nil
local last_let_go_at = 0
-- Cross held to close the hint box reaches Greet once the game turns its
-- actions back on (seen live): Ask for ID ignores cross until it has been
-- let go, at least this many checks after the box closed.
local GREET_SETTLE = 2

local on_duty: boolean = vise.storage.get("on_duty") == true
Controls.load(vise.storage)
vise.storage.remove("test_police_ignore") -- left by the F7 test version
-- Left by the version that made your group and the police companions (the
-- game already had them so; it didn't stop you shooting police).
vise.storage.remove("police_friends")
vise.storage.remove("feeling_to_police")
vise.storage.remove("feeling_from_police")
local applied_to: string? = nil -- the player ped the duty flags were first set on
local clean = true -- no wanted level or score at the last check
local clears = 0
local warned: { [string]: boolean } = {}
-- Whether the prompt says Order: nil until the first tick sets or clears it.
local words_shown: boolean? = nil
local words_missing = false -- this VISE can't change text labels
-- What the lock-on prompts were last set to: "off" (the game's words),
-- "order" (Taunt says Order) or "talk" (Greet says Ask for ID, Taunt says
-- Let them go).
local words_mode = "off"
local started = false -- the first tick has run
-- The talk menu, by person handle: the Frisk group and option on each
-- stopped person, whether the option read completed at the last tick, when
-- (in checks) someone was let go, and each person's ID and frisk find.
local frisk_group: { [string]: number } = {}
local frisk_option: { [string]: number } = {}
local frisk_done: { [string]: boolean } = {}
local let_go_at: { [string]: number } = {}
local talk_seen: { [string]: string } = {}
-- Our Ask for ID / Let them go options (TALK_ROWS) by person and key, when
-- they were made (in checks), whether their state was logged, and each
-- option's completed flag at the last tick (by option id).
local talk_rows: { [string]: { [string]: number } } = {}
local rows_made_at: { [string]: number } = {}
local rows_logged: { [string]: boolean } = {}
local row_done: { [number]: boolean } = {}
local greet_settle_until: number? = nil -- see GREET_SETTLE; nil: cross counts
local talk_list_open = false -- police_talk's list is up: its presses aren't ours
-- Frisk groups the previous load of this file left; removed on the first tick.
local left_frisks = vise.storage.get("frisk_groups")

-- Which entity type of ENTITY::_GET_ENTITIES_NEAR_POINT (1 to 3) lists
-- people; found by the census.
local stored_type = vise.storage.get("ped_type")
local ped_type: number? = if type(stored_type) == "number" then stored_type else nil

-- Officers whose reactions this mod blocked, by handle. Kept in storage (as
-- hex) so a reload still gives them back.
local calmed: { [string]: boolean } = {}
-- People ordered to stop, by handle; kept in storage the same way.
local ordered: { [string]: boolean } = {}
-- Stopped people another script has taken over (police.hold, e.g. cuffed):
-- their tasks are that script's, so no hands-up again and no letting go when
-- you walk off.
local held: { [string]: boolean } = {}
-- Per ordered person: hands-up tasks given again, and the last status and
-- state seen.
local order_tries: { [string]: number } = {}
local order_status: { [string]: number } = {}
local order_state: { [string]: number } = {}
local order_type: { [string]: number } = {}
-- Ordered people walking to where they're to wait (police.wait_at): no
-- hands-up again until they're there.
local order_walk: { [string]: { at: string, x: number, y: number, z: number, polls: number, there: boolean, stood: number } } = {}
local WAIT_WALK_POLLS = 40 -- 20 s to get there; then hands up wherever they are
-- Once there they stand still (TASK::TASK_STAND_STILL "h,i32->", handler
-- traced 2026-12-11: native lock only; cells: handle, int at +0x10), given
-- again every WAIT_STAND_POLLS: with no task of ours, a driver goes back to
-- their car or wanders off (live 2026-12-11 04:0x: walked 95 m away).
local WAIT_STAND_MS, WAIT_STAND_POLLS = 12000, 16
local WAIT_DRIFT_M = 4.0 -- this much farther than sent from it: walked there again
local WAIT_THERE_M = 1.5 -- this near the spot: there
-- The walk to the spot: TASK::TASK_WANDER_IN_AREA "h,v3,f32,f32,f32,b->" with
-- a small area (as the scenes' people, live 2026-12-10); once there they turn
-- to face what they wait by (TASK_TURN_PED_TO_FACE_COORD, live in the scenes)
-- and stand still WAIT_TURN_POLLS later.
local WAIT_AREA_M, WAIT_TURN_MS, WAIT_TURN_POLLS = 0.6, 1500, 3
-- Drivers ordered out of their car (police.out_of_car): one found back in a
-- car is told out again, every ORDER_OUT_POLLS; the count of polls seated.
local out_drivers: { [string]: boolean } = {}
local order_seated: { [string]: number } = {}
local ORDER_OUT_POLLS = 8
-- The person locked on to at the last tick, and whether they were already
-- insulting you then (that alone doesn't count as your taunt).
local last_lock: string? = nil
local was_insulting = false
-- The game's lock-on target drops between lock-ons (and can be gone by the
-- time Taunt reads pressed), so the last person locked on to still counts
-- for RECENT_CHECKS checks of CHECK_MS.
local RECENT_CHECKS = 12 -- 3 s
local recent_person: string? = nil
local recent_check = 0
local NO_TARGET = "the game reports no lock-on target"
local checks = 0 -- CHECK_MS checks done, counted by the loop at the bottom
local calm_summary = ""
local calmed_total = 0
local stopped_total = 0


local function log(message: string)
    vise.log("police_duty: " .. message)
end

if buffer == nil then
    log("this VISE has no buf arguments: no on-screen duty notice (vise.log only)")
end

-- Calls a game command; a failure is logged once per command.
local function call(name: string, sig: string, ...: any): (boolean, any)
    local ok, result = pcall(vise.native.call, name, sig, ...)
    if not ok then
        if not warned[name] then
            warned[name] = true
            log(name .. " failed: " .. tostring(result))
        end
        return false, nil
    end
    return true, result
end

local hud = Hud.new(call, log, vise)
local station_access = StationAccess.new(function(name, sig, ...)
	return pcall(vise.native.call, name, sig, ...)
end, log, vise)
-- viDuty's own screens (settings.luau: ui_style); "classic" leaves it all to hud.
Display.start(vise, log)

-- The duty kit (lib/viduty/agency.luau): your agency's uniform, patrol car and
-- greeting; its keys in storage under "agency." (duty.agency.*). Run from the
-- loop below (a script has 8 tick handlers and the parts use them all).
local agency = Agency.new(setmetatable({
    storage = {
        get = function(k: string): any return vise.storage.get("agency." .. k) end,
        set = function(k: string, v: any) return vise.storage.set("agency." .. k, v) end,
        remove = function(k: string) return vise.storage.remove("agency." .. k) end,
    },
}, { __index = vise }))
local AGENCY_EVERY = math.max(1, math.floor(Agency.POLL_MS / CHECK_MS + 0.5)) -- checks between its polls

-- Going on and off duty on a controller (tools/night/controls.md): off duty,
-- double-tap D-pad down (as the Dispatch panel on duty; a hold is the game's own
-- menu, user 2026-12-11) and a short list asks "Go on duty" / "Not now". On duty, the radio menu's last row
-- "Go off duty" (lib/viduty/backup.luau) asks police.duty_set {on = false}.
-- Any part may ask police.duty_set {on}: answered like F8 in the next tick.
-- D-pad down is read through VISE's XInput pad and the game's own actions for
-- that button (a DualSense too), as backup.luau reads it.
local DUTY_PAD = "DPAD_DOWN"
local duty_menu = ListMenu.new({ call = call, log = log, vise = vise, by = "duty" })
local duty_taps = Util.tapper() -- D-pad down off duty: two taps open the duty list
local duty_ticks = 0
local want_duty: boolean? = nil -- police.duty_set, for the next tick
local want_by: string? = nil -- its by, for the log
local function duty_rows()
	return {
		if STATION_ONLY then { key = "route", words = "Go to a police station" } else { key = "on", words = "Go on duty" },
		{ key = "controls", words = "Controls: " .. Controls.label() },
		{ key = "no", words = "Not now" },
	}
end
local status_text, show_hint, notify, notice_tick = hud.line, hud.show_hint, hud.notify, hud.notice_tick
local c_text = Hud.c_text
local people = People.new(call, log)
require("viduty/hub").people = people -- conversations peek at what an ID or frisk would show (convo.luau)
local talk_text = people.text
local last_document: { person: string, name: string, birth: string, registered_name: string, registered_birth: string,
    doc: string, fake: boolean, foreign: boolean, charged: boolean? }? = nil
local to_hex, from_hex = Util.to_hex, Util.from_hex
local function load_handles(key: string, into: { [string]: boolean })
    Util.load_handles(vise.storage, key, into)
end
local function save_handles(key: string, from: { [string]: boolean })
    Util.save_handles(vise.storage, key, from)
end

-- Tells other scripts (the arrest script, AFK test runs) what happened to a
-- person: vise.events "police.<what>" with the person as a hex handle.
local function tell(what: string, person: string)
    vise.events.emit("police." .. what, { person = to_hex(person) })
end

-- police_interact keeps the game's Rob off while you're on duty.
local function tell_duty()
    Prof.state.duty = on_duty -- (viduty.luau's cost lines)
    vise.events.emit("police.duty", { on = on_duty, ped_type = ped_type })
end

-- Whether police_talk (the talk list) is loaded: it answers "police.talk_here".
local function talk_list(): boolean
    return vise.events.emit("police.talk_here", {}) > 0
end

load_handles("calmed", calmed)
load_handles("ordered", ordered)

local function save_calmed()
    save_handles("calmed", calmed)
end

local function player_ped(): string?
    local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if ok and vise.native.handle_valid(ped) then
        return ped
    end
    return nil
end

local function wanted_disabled(ped: string): boolean?
    local ok, disabled = call("PLAYER::_IS_WANTED_LEVEL_DISABLED", "h->b", ped)
    if ok then
        return disabled
    end
    return nil
end

-- Sets (or clears) the duty flags on one ped.
local function set_flags(ped: string, on: boolean)
    call("LAW::_SET_WANTED_ACTION_IGNORED_FOR_PED", "h,b->", ped, on)
    call("PLAYER::SET_POLICE_IGNORE_PLAYER", "h,b->", ped, on)
end

local function group_of(ped: string): number?
    local ok, group = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped)
    if ok then
        return group
    end
    return nil
end

-- Gives the player their own group back, if they are still in the police's
-- (an earlier version of this mod put them there on duty).
local function leave_police(ped: string)
    local saved = vise.storage.get("saved_group")
    local back = if type(saved) == "number" then saved else PLAYER_GROUP
    if group_of(ped) == COP_GROUP then
        call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, back)
    end
    vise.storage.remove("saved_group")
end

local function player_coords(ped: string): (number?, number?, number?)
    local ok, x, y, z = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not ok then
        if not warned["ENTITY::GET_ENTITY_COORDS"] then
            warned["ENTITY::GET_ENTITY_COORDS"] = true
            log("ENTITY::GET_ENTITY_COORDS failed: " .. tostring(x))
        end
        return nil, nil, nil
    end
    return x, y, z
end

local resist = Resist.new({ call = call, log = log, status = status_text, position = player_coords,
    people = people, vise = vise, odds = RESIST_ODDS })

-- People treat you as an officer on duty (see the top).
local presence = Presence.new({
    call = call,
    log = log,
    storage = vise.storage,
    emit = vise.events.emit,
    enabled = Settings.duty_cop_presence ~= false,
})
-- A suspect fights or draws: people react to that as they always do.
-- Someone a backup officer has on the stop you left (backup.luau's police.officer_holds):
-- kept ordered while you're away, for the officers to cuff, not let go.
local officer_holds: { [string]: boolean } = {}
local on_local = vise.events.on_local or vise.events.on
on_local("police.officer_holds", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        officer_holds[from_hex(p.person)] = if p.on == true then true else nil
    end
end)

vise.events.on("police.resist", function(p: any)
    if type(p) == "table" and (p.how == "fight" or p.how == "armed") then
        presence.heat(Presence.HOT_FIGHT_CHECKS, "a suspect is fighting")
    end
end)

-- The people among the entities of one type within CALM_RADIUS of a point,
-- and how many entities that type listed. The itemset is the game's own list
-- type; it is created and destroyed within this call, so in the same game
-- script (VISE's check makes sure that script can own one).
local function people_near(x: number, y: number, z: number, entity_type: number): ({ string }, number)
    local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
    if not ok_set then
        return {}, 0
    end
    local people: { string } = {}
    local items = 0
    local ok_list, err = pcall(function()
        if not call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, CALM_RADIUS, set, entity_type) then
            return
        end
        local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
        if not ok_n then
            return
        end
        items = n
        for i = 0, n - 1 do
            local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
            if ok_item then
                -- An empty handle when the item is not a person.
                local ok_ped, person = call("MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
                if ok_ped and vise.native.handle_valid(person) then
                    table.insert(people, person)
                end
            end
        end
    end)
    if not ok_list then
        log("listing the people near you failed: " .. tostring(err))
    end
    call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
    return people, items
end

local partner_ped: string? = nil
local function is_cop(person: string): boolean
    if person == partner_ped then return true end
    local ok, cop = call("PED::_IS_PED_A_COP", "h->b", person)
    return ok and cop == true
end

local function is_fleeing(person: string): boolean
    local ok, fleeing = call("PED::IS_PED_FLEEING", "h->b", person)
    return ok and fleeing == true
end

-- Order. The handle buffer the game writes the lock-on target into.
local target_buffer = if buffer ~= nil then buffer.create(32) else nil

-- The person (not an officer) you're locked on to, or nil and why not.
-- wide: the game's wider read (free aim and focus too; callees traced).
local function locked_on_person(ped: string, wide: boolean?): (string?, string)
    if target_buffer == nil then
        return nil, "this VISE has no buf arguments"
    end
    local ok_id, player = call("PLAYER::PLAYER_ID", "->i32")
    if not ok_id then
        return nil, "no player id"
    end
    buffer.fill(target_buffer, 0, 0)
    local ok, got = call("PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY", "i32,buf,b,b->b", player, target_buffer, wide == true, false)
    if not ok then
        return nil, "the lock-on target read failed"
    end
    if got ~= true then
        return nil, NO_TARGET
    end
    local person = buffer.readstring(target_buffer, 0, 16)
    if person == ped then
        return nil, "the lock-on target is you"
    end
    if not vise.native.handle_valid(person) then
        return nil, "the lock-on target handle isn't valid"
    end
    local ok_ped, is_ped = call("ENTITY::IS_ENTITY_A_PED", "h->b", person)
    if not ok_ped or is_ped ~= true then
        return nil, "the lock-on target isn't a person"
    end
    local ok_human, human = call("PED::IS_PED_HUMAN", "h->b", person)
    if not ok_human or human ~= true then
        return nil, "the lock-on target is an animal"
    end
    if is_cop(person) then
        return nil, "the lock-on target is an officer"
    end
    return person, ""
end

local function is_insulting(person: string, ped: string): boolean
    local ok, yes = call("PED::_GET_IS_PED_INSULTING_PED", "h,h->b", person, ped)
    return ok and yes == true
end

local function hands_up(ped: string, person: string)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", person, true)
    local kind = order_type[person] or ORDER_TYPES[1]
    local ok, given = call("TASK::_TASK_INTIMIDATED_2", "h,h,i32,b,b,b,b,b->b", person, ped, kind,
        false, false, false, false, false)
    if ok and given ~= true then
        log("the game didn't give the ordered person the hands-up task")
    end
end

-- Text buffers for the game, made once per text.
local text_buffers: { [string]: buffer } = {}
local function text_buffer(text: string): buffer
    local b = text_buffers[text]
    if b == nil then
        b = c_text(text)
        text_buffers[text] = b
    end
    return b
end

local function save_frisks()
    local list = {}
    for _, id in frisk_group do
        table.insert(list, tostring(id))
    end
    if #list == 0 then
        vise.storage.remove("frisk_groups")
    else
        vise.storage.set("frisk_groups", table.concat(list, ","))
    end
end

-- Puts Frisk in the lock-on menu on a stopped person.
local function make_frisk(person: string)
    if buffer == nil then
        return
    end
    local ok, group = call("PLAYER::_REGISTER_INTERACTION_GROUP", "u32,v3,h,v3,b,b,i32,b,b->i32",
        FRISK.group, 0, 0, 0, person, 0, 0, 0, true, false, 0, false, false)
    if not ok or type(group) ~= "number" or group == 0 then
        if not warned.frisk then
            warned.frisk = true
            log("the game didn't make the Frisk option (" .. tostring(group) .. ")")
        end
        return
    end
    for _, flag in FRISK.group_flags do
        call("PLAYER::_ADD_INTERACTION_GROUP_FLAG", "i32,u32->", group, flag)
    end
    for _, context in FRISK.contexts do
        call("PLAYER::_ADD_INTERACTION_CONTEXT", "i32,u32->", group, context)
    end
    local ok_option, option = call("PLAYER::_ADD_INTERACTION_OPTION", "i32,u32->i32", group, FRISK.option)
    if not ok_option or type(option) ~= "number" or option == 0 then
        call("PLAYER::_UNREGISTER_INTERACTION_GROUP", "i32->", group)
        if not warned.frisk then
            warned.frisk = true
            log("the game didn't add the Frisk option (" .. tostring(option) .. ")")
        end
        return
    end
    call("PLAYER::_SET_PLAYER_ACTION_PROMPT_LABEL", "i32,u32->", option, FRISK.label)
    for _, flag in FRISK.option_flags do
        call("PLAYER::_ADD_INTERACTION_OPTION_FLAG", "i32,u32->", option, flag)
    end
    call("PLAYER::_SET_PLAYER_ACTION_PROMPT_ORDER", "i32,i32->", option, FRISK.order)
    call("VISE::_SET_INTERACTION_PROMPT_TEXT", "i32,buf->", option, text_buffer(if talk_list() then "Talk" else TALK_WORDS.frisk))
    call("PLAYER::_GRANT_INTERACTION", "i32->", option)
    -- Ask for ID and Let them go, the same way (see TALK_ROWS).
    local rows: { [string]: number } = {}
    for _, row in TALK_ROWS do
        local ok_row, id = call("PLAYER::_ADD_INTERACTION_OPTION", "i32,u32->i32", group, row.kind)
        if ok_row and type(id) == "number" and id ~= 0 and id ~= option then
            for _, flag in FRISK.option_flags do
                call("PLAYER::_ADD_INTERACTION_OPTION_FLAG", "i32,u32->", id, flag)
            end
            call("PLAYER::_SET_PLAYER_ACTION_PROMPT_ORDER", "i32,i32->", id, FRISK.order)
            call("VISE::_SET_INTERACTION_PROMPT_TEXT", "i32,buf->", id, text_buffer(TALK_WORDS[row.key]))
            call("PLAYER::_GRANT_INTERACTION", "i32->", id)
            rows[row.key] = id
        elseif not warned["row " .. row.key] then
            warned["row " .. row.key] = true
            log(string.format("the game didn't add our %s option (%s); the game's own row says it instead",
                TALK_WORDS[row.key], tostring(id)))
        end
    end
    call("PLAYER::_GRANT_INTERACTION_GROUP", "i32->", group)
    frisk_group[person] = group
    frisk_option[person] = option
    frisk_done[person] = nil
    talk_rows[person] = rows
    rows_made_at[person] = checks
    rows_logged[person] = nil
    save_frisks()
end

local function forget_rows(person: string)
    local rows = talk_rows[person]
    if rows ~= nil then
        for _, id in rows do
            row_done[id] = nil
        end
    end
    talk_rows[person] = nil
    rows_made_at[person] = nil
    rows_logged[person] = nil
end

local function drop_frisk(person: string)
    local group = frisk_group[person]
    if group == nil then
        return
    end
    call("PLAYER::_UNREGISTER_INTERACTION_GROUP", "i32->", group)
    frisk_group[person] = nil
    frisk_option[person] = nil
    frisk_done[person] = nil
    forget_rows(person)
    save_frisks()
end

-- Makes Frisk again on a stopped person if they have none or the game
-- dropped it (this also gives it back after a reload).
local function keep_frisk(person: string)
    local group = frisk_group[person]
    if group ~= nil then
        local ok, valid = call("PLAYER::_IS_INTERACTION_GROUP_VALID", "i32->b", group)
        if not ok or valid == true then
            return
        end
        log("the game dropped a Frisk option; making it again")
        frisk_group[person] = nil
        frisk_option[person] = nil
        forget_rows(person)
    end
    make_frisk(person)
end


-- A notice went up where the hint box would have: it needs no closing, so
-- the next tick tells whoever waits for the box to close (police_talk's
-- list) to go on.
local read_now = false

-- Shows a talk result: a notice, else the hint box, else the status text.
local function talk_result(title: string, text: string)
    if hud.notice("answer", title, text) then
        read_now = true
    elseif not show_hint(title, text .. " Press " .. ACCEPT_TOKEN .. " to close this.") then
        status_text(text)
    end
end

-- Whether someone was let go too recently for their insult to stop them again.
local function let_go_lately(person: string): boolean
    local at = let_go_at[person]
    if at == nil then
        return false
    end
    if checks - at > LET_GO_QUIET then
        let_go_at[person] = nil
        return false
    end
    return true
end

local function order_person(ped: string, person: string, why: string, ground: boolean?)
    local types = if ground then Resist.GROUND_TYPES else ORDER_TYPES
    local kind = types[math.random(#types)]
    order_type[person] = kind
    hands_up(ped, person)
    order_tries[person] = 0
    order_status[person] = nil
    order_state[person] = nil
    ordered[person] = true
    save_handles("ordered", ordered)
    make_frisk(person)
    log(string.format("ordered a person to stop, %s (by %s; reaction type %d)", if ground then "on the ground" else "hands up", why, kind))
    -- ground: down for the cuffs (backup's officers cuff them if you don't)
    vise.events.emit("police.order", { person = to_hex(person), ground = ground == true })
end

local drivers: { [string]: boolean } = {} -- pulled over (police_traffic): held because they're seated, not cuffed
-- keep_tasks: a driver in their seat; clearing their tasks could take them
-- out of the car, and police_traffic gives them the drive-off task.
local function release_person(person: string, keep_tasks: boolean?)
    held[person] = nil
    if not keep_tasks then
        call("TASK::CLEAR_PED_TASKS", "h,b->", person, false)
    end
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", person, false)
    drop_frisk(person)
    order_tries[person] = nil
    order_status[person] = nil
    order_state[person] = nil
    order_type[person] = nil
    order_walk[person] = nil
    out_drivers[person] = nil
    order_seated[person] = nil
end

-- The state an ordered person's hands-up task is in, or -1 if none matched.
local function intimidated_state(person: string): number
    for state = 0, INTIMIDATED_STATES - 1 do
        local ok, yes = call("TASK::_IS_INTIMIDATED_TASK_IN_STATE", "h,i32->b", person, state)
        if not ok then
            return -1
        end
        if yes == true then
            return state
        end
    end
    return -1
end

-- Gives an ordered person their hands-up task again if something (the
-- taunt's own reaction) replaced it. Logs each status change it sees.
local function keep_hands_up(ped: string, person: string)
    local ok, status = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32,b->i32", person, INTIMIDATED_TASK, false)
    if not ok or type(status) ~= "number" then
        return
    end
    local state = intimidated_state(person)
    if status ~= order_status[person] or state ~= order_state[person] then
        order_status[person] = status
        order_state[person] = state
        log(string.format("ordered person: hands-up task status %d, state %d, insulting you: %s", status, state,
            tostring(is_insulting(person, ped))))
    end
    if status == TASK_WAITING or status == TASK_PERFORMING then
        return
    end
    local tries = order_tries[person] or 0
    if tries >= ORDER_TRIES then
        return
    end
    order_tries[person] = tries + 1
    call("TASK::CLEAR_PED_TASKS", "h,b->", person, false)
    hands_up(ped, person)
    log(string.format("ordered person's hands-up task was replaced; gave it again (%d of %d)", tries + 1, ORDER_TRIES))
end

local function release_all_ordered()
    local count = 0
    for person in ordered do
        release_person(person)
        tell("let_go", person)
        count += 1
    end
    table.clear(ordered)
    save_handles("ordered", ordered)
    if count > 0 then
        log(string.format("let %d ordered %s go", count, if count == 1 then "person" else "people"))
    end
end

-- A text-label native; when it fails (an older VISE), logs once and gives up
-- on the words for good.
local function label_call(name: string, sig: string, ...: any): (boolean, any)
    local ok, result = pcall(vise.native.call, name, sig, ...)
    if not ok then
        words_missing = true
        log('the prompt keeps saying Taunt: ' .. name .. " failed: " .. tostring(result))
    end
    return ok, result
end

-- Sets the lock-on prompts' words for `mode` (see words_mode). Setting the
-- same words again costs nothing, so on duty this also runs every few
-- seconds (`again`), in case the game dropped its text since.
local function set_words(mode: string, again: boolean?)
    if words_missing or buffer == nil then
        return
    end
    if mode == words_mode and words_shown ~= nil and not again then
        return
    end
    if mode == "off" then
        for _, label in ORDER_LABELS do
            if not label_call("VISE::_CLEAR_TEXT_LABEL", "u32->b", label) then
                return
            end
        end
        if not label_call("VISE::_CLEAR_TEXT_LABEL", "u32->b", GREET_LABEL) then
            return
        end
        if words_shown then
            log('the lock-on prompt says "Taunt" again')
        end
        words_shown = false
    else
        local word = if mode == "talk" then TALK_WORDS.let_go else ORDER_WORD
        local shown = false
        for i, label in ORDER_LABELS do
            local ok, set = label_call("VISE::_SET_TEXT_LABEL", "u32,buf->b", label, text_buffer(word))
            if not ok then
                return
            end
            if i == 1 then
                shown = set == true
            end
        end
        local ok_greet = if mode == "talk"
            then label_call("VISE::_SET_TEXT_LABEL", "u32,buf->b", GREET_LABEL, text_buffer(TALK_WORDS.id))
            else label_call("VISE::_CLEAR_TEXT_LABEL", "u32->b", GREET_LABEL)
        if not ok_greet then
            return
        end
        if shown ~= words_shown or mode ~= words_mode then
            log(if shown then 'the lock-on prompt says "' .. word .. '"' else "the game has no Taunt text loaded yet")
        end
        words_shown = shown
    end
    words_mode = mode
end

-- Let them go: they're released and walk off. A pulled-over driver still in
-- their seat (Let them drive off) gets no walk-off task, which took them out
-- of the car (live 2026-12-09): police_traffic hears police.let_go and has
-- them drive off.
local function let_go(person: string)
    local driver = drivers[person] == true
    drivers[person] = nil
    release_person(person, driver)
    ordered[person] = nil
    save_handles("ordered", ordered)
    if not driver then
        call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", person, 10.0, 0)
    end
    let_go_at[person] = checks
    last_let_go = person
    last_let_go_at = checks
    log(if driver then "let a pulled-over driver go; they drive off" else "let a person go (Let them go); they walk off")
    tell("let_go", person)
end

-- A Frisk press on any stopped person's option: its completed flag going true.
local function watch_frisks()
    for person, option in frisk_option do
        local ok, completed = call("PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED", "i32->b", option)
        local now = ok and completed == true
        if now and not frisk_done[person] then
            if talk_list() then
                log("Talk pressed: the talk list opens")
                tell("talk", person)
            else
                log("Frisk pressed")
                tell("frisk", person)
                talk_result("Frisk", talk_text(person, "frisk"))
            end
        end
        frisk_done[person] = now
    end
    -- Our Ask for ID / Let them go options: the press itself is read from
    -- the button; this only logs that the menu showed ours.
    for _, rows in talk_rows do
        for key, id in rows do
            local ok, completed = call("PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED", "i32->b", id)
            local now = ok and completed == true
            if now and not row_done[id] then
                log("our " .. TALK_WORDS[key] .. " option was pressed (the menu showed ours)")
            end
            row_done[id] = now
        end
    end
end

-- Once per stopped person, a second after their options are made and while
-- you're locked on to them: whether the game counts our options (and Frisk,
-- which shows white) as disabled or ready.
local function log_rows(person: string)
    local rows = talk_rows[person]
    local made = rows_made_at[person]
    if rows == nil or made == nil or rows_logged[person] or checks - made < ROWS_LOG_AFTER then
        return
    end
    rows_logged[person] = true
    local function state(id: number): string
        local ok_d, disabled = call("PLAYER::_IS_INTERACTION_DISABLED", "i32->b", id)
        local ok_r, ready = call("PLAYER::_IS_INTERACTION_READY", "i32,b->b", id, false)
        return string.format("disabled=%s ready=%s", if ok_d then tostring(disabled) else "?", if ok_r then tostring(ready) else "?")
    end
    local parts = {}
    local frisk = frisk_option[person]
    if frisk ~= nil then
        table.insert(parts, "Frisk " .. state(frisk))
    end
    for _, row in TALK_ROWS do
        local id = rows[row.key]
        table.insert(parts, TALK_WORDS[row.key] .. " " .. (if id ~= nil then state(id) else "not made"))
    end
    log("talk options on the person you're locked on to: " .. table.concat(parts, "; "))
end

-- A choice made elsewhere: "police.pick" from police_talk's list, or
-- "afk.press" from an AFK test run (tools\afk\afk_driver.luau). A button
-- ("order", "id", "frisk", "let_go") on a person (hex handle), handled by the
-- next watch_orders as if pressed while locked on to them.
local afk_press: { button: string, person: string }? = nil
for _, event in { "afk.press", "police.pick" } do
    vise.events.on(event, function(p: any)
        if type(p) == "table" and type(p.button) == "string" and type(p.person) == "string" then
            afk_press = { button = p.button, person = from_hex(p.person) }
        end
    end)
end

-- police_interact and police_talk ask when they load who is stopped or held
-- (cuffed) and whether you're on duty.
vise.events.on("police.ask_stopped", function(_p: any)
    tell_duty()
    for person in ordered do
        tell(if held[person] and not drivers[person] then "hold" else "stopped", person)
    end
end)

vise.events.on("police.list", function(p: any)
    if type(p) == "table" and p.by == "duty" then
        return -- the duty list (off duty), not the talk list
    end
    talk_list_open = type(p) == "table" and p.open == true
    if not talk_list_open then
        greet_settle_until = checks + GREET_SETTLE -- the A that picked a row
    end
end)

-- police_dispatch: a call's notice (shown when the hint box and the talk list
-- are free), the suspect's ID and frisk, and the shift report. `what` is the
-- Hud.STYLE key the sender gave as `kind` (an answer when it gave none).
local dispatch_notices: { { title: string, body: string, what: string, short: string? } } = {}
local shift_report: string? = nil
vise.events.on("police.notify", function(p: any)
    if type(p) == "table" and type(p.title) == "string" and type(p.body) == "string" then
        if Display.swallow(p) then
            return -- viDuty's own screen shows it (the call, a plate check, an answer while talking)
        end
        table.insert(dispatch_notices, {
            title = p.title,
            body = p.body,
            what = if type(p.kind) == "string" then p.kind else "answer",
            short = if type(p.short) == "string" then p.short else nil, -- what a card holds of it
        })
    end
end)
-- A line from another part: what's going on, what to press.
vise.events.on("police.line", function(p: any)
    if type(p) == "table" and type(p.text) == "string" and p.text ~= "" then
        hud.line(p.text, p.live == true, nil, if type(p.what) == "string" then p.what else nil)
    end
end)
vise.events.on("police.profile", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        people.preset(from_hex(p.person), p.warrant, p.find, p.charge)
    end
end)
-- police_arrest's booking asks what was found on someone (answered at once).
-- police_talk asks before it opens its list: with a hint box up, one A both
-- closed the box and chose a row (live, 2026-12-09).
on_local("police.hint_ask", function(_p: any)
    vise.events.emit("police.hint_state", { up = hud.showing() })
end)
-- police.hint_clear {by}: another part takes the whole screen (the police
-- computer, which shows the call and the shift too): the hint box goes, as if
-- read. Sent from that part's timer (natives allowed); in-mod only.
local on_hint_clear = vise.events.on_local or vise.events.on
on_hint_clear("police.hint_clear", function(p: any)
    if hud.showing() then
        hud.clear_hint()
        vise.events.emit("police.hint_closed", {})
        log("hint box closed for " .. tostring(type(p) == "table" and p.by or "another part"))
    end
end)
vise.events.on("police.charges_ask", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        local who = from_hex(p.person)
        local charges, days = people.charges(who)
        vise.events.emit("police.charges", { person = p.person, name = people.name(who), charges = charges, days = days })
    end
end)
vise.events.on("police.shift_report", function(p: any)
    if type(p) == "table" and type(p.text) == "string" then
        shift_report = p.text
    end
end)

-- police_traffic: a pulled-over driver is stopped, and held while seated (no
-- hands-up in a car); out of the car they're stopped as usual; left behind,
-- they're let go. Its answers need their ID and name, and it adds charges.
vise.events.on("police.pulled_over", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        local who = from_hex(p.person)
        ordered[who] = true
        held[who] = true
        drivers[who] = true
        save_handles("ordered", ordered)
        tell("order", who)
        log("a pulled-over driver is stopped (held while seated)")
    end
end)
vise.events.on("police.out_of_car", function(p: any)
    local ped = player_ped()
    if type(p) == "table" and type(p.person) == "string" and ped ~= nil then
        local who = from_hex(p.person)
        drivers[who] = nil
        if ordered[who] then
            held[who] = nil
            -- kneel: a high-risk stop's driver, told down on their knees (reaction 1 kneels).
            -- A driver always gets reaction 2 (plain hands up). Live 2026-12-11 one
            -- got back in their car a while after this, the task still reading
            -- as on; which of 2, 3 and 6 they had isn't known, so it's one now.
            order_type[who] = if p.kneel == true then 1 else 2
            order_walk[who] = nil
            out_drivers[who] = true
            order_seated[who] = nil
            hands_up(ped, who)
            make_frisk(who)
            log(if p.kneel == true then "the driver is out of the car: on their knees" else "the driver is out of the car: hands up")
        end
    end
end)
-- police_traffic: an ordered-out driver goes and waits at a spot (x, y, z:
-- the back of their car, while you search it), facing the entity `at`, and
-- stands there (no hands up: being left without a task of ours is what sent
-- drivers back to their car or off down the street). Not for someone
-- kneeling (a high-risk stop's driver).
-- Someone busy with something of another part's (sobriety tests, police.busy):
-- no stand-still and no sending back to their spot until then (uptime ms).
local busy_until: { [string]: number } = {}
local function now_ms(): number
    return if vise.stats then vise.stats().uptime_ms else os.clock() * 1000
end
on_local("police.busy", function(p: any)
    if type(p) == "table" and type(p.person) == "string" and type(p.ms) == "number" then
        busy_until[from_hex(p.person)] = now_ms() + p.ms
    end
end)
local function walk_to_spot(who: string, w: any)
    call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", who, w.x, w.y, w.z, WAIT_AREA_M, 0.3, 10.0, false)
end
vise.events.on("police.wait_at", function(p: any)
    if type(p) == "table" and type(p.person) == "string" and type(p.at) == "string"
        and type(p.x) == "number" and type(p.y) == "number" and type(p.z) == "number" then
        local who, at = from_hex(p.person), from_hex(p.at)
        if ordered[who] and not held[who] and order_type[who] ~= 1 and vise.native.handle_valid(who) and vise.native.handle_valid(at) then
            local w = { at = at, x = p.x, y = p.y, z = p.z, polls = 0, there = false, stood = 0 }
            order_walk[who] = w
            order_seated[who] = nil
            walk_to_spot(who, w)
            log(string.format("an ordered person is sent to wait at a spot (%.1f, %.1f) (police.wait_at)", w.x, w.y))
        end
    end
end)
-- police_traffic: a high-risk stop's driver who runs or fights once out of
-- their car resists as if ordered (resist.luau's chase or fight).
vise.events.on("police.resist_now", function(p: any)
    local ped = player_ped()
    if type(p) == "table" and type(p.person) == "string" and ped ~= nil and (p.how == "flee" or p.how == "fight" or p.how == "armed") then
        local who = from_hex(p.person)
        drivers[who] = nil
        if ordered[who] then
            release_person(who)
            ordered[who] = nil
            save_handles("ordered", ordered)
            tell("released", who)
        end
        resist.force(ped, who, p.how, if p.set == "gun" then "gun" else nil)
    end
end)
vise.events.on("police.drop", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        local who = from_hex(p.person)
        drivers[who] = nil
        if ordered[who] and officer_holds[who] and p.taken ~= true then
            -- Backup officers have them (backup.luau's police.officer_holds): you driving off
            -- doesn't let them go; hold_orders does once the officers are done.
            log("a stopped driver stays held: your backup has them")
        elseif ordered[who] then
            release_person(who)
            ordered[who] = nil
            save_handles("ordered", ordered)
            if p.taken == true then
                -- A transport unit has them (backup.luau): nobody sends them back to their car.
                log("a stopped driver is off our hands (a transport unit took them)")
            else
                log("let a stopped driver go (you left them behind)")
                tell("released", who)
            end
        end
    end
end)
vise.events.on("police.id_ask", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        local who = from_hex(p.person)
        if vise.native.handle_valid(who) then
            vise.events.emit("police.id", { person = p.person, text = talk_text(who, "id"), name = people.name(who) })
        end
    end
end)
on_local("police.partner", function(p: any)
    partner_ped = if type(p) == "table" and type(p.person) == "string" and #p.person == 32 then from_hex(p.person) else nil
    if partner_ped ~= nil and calmed[partner_ped] then
        calmed[partner_ped] = nil
        save_calmed()
    end
end)
-- The plate reader (reader.luau): a car's owner is wanted, so the driver's ID shows that warrant.
on_local("police.warrant_set", function(p: any)
    if type(p) == "table" and type(p.person) == "string" and type(p.warrant) == "string" then
        people.preset(from_hex(p.person), p.warrant, nil, nil)
    end
end)
on_local("police.verify_last_document", function()
    if not on_duty then return end
    local card = last_document
    if card == nil then
        vise.events.emit("police.line", { text = "Ask for an ID before running a document check." })
        return
    end
    if card.fake then
        -- (user 2026-12-15, after Florinida FR) No such document: a charge, and their real name to ask for.
        if not card.charged and vise.native.handle_valid(card.person) then
            card.charged = true
            people.add_charge(card.person, "fake ID")
            people.fake_found(card.person)
        end
        log("Verify last ID: the card is fake (" .. card.doc .. ")")
        talk_result("Fake ID", "No " .. card.doc .. " was ever issued to " .. card.name .. ", born " .. card.birth
            .. ". The card is fake. Charge: fake ID. Ask them for their real name.")
        return
    end
    local matches = card.name == card.registered_name and card.birth == card.registered_birth
    local result = if matches and card.foreign then "Verified: " .. card.name .. ". The issuing country's records match the "
            .. string.lower(card.doc) .. "; no Leonida record."
        elseif matches then "Verified: " .. card.name .. ". The registry matches the card."
        else "ID mismatch. The card for " .. card.name .. " does not match the issuing record."
    if matches and vise.native.handle_valid(card.person) then
        -- A match shows the record itself, warrants included, as Ask for ID used to.
        local record = talk_text(card.person, "id")
        talk_result("ID verified", result .. " " .. record)
        vise.events.emit("police.id", { person = to_hex(card.person), text = record, name = card.registered_name })
    else
        vise.events.emit("police.line", { text = result })
    end
end)
-- They gave their real name after a fake ID (convo.luau): their record, warrants and all.
on_local("police.real_name", function(p: any)
    if type(p) == "table" and type(p.person) == "string" then
        local who = from_hex(p.person)
        if vise.native.handle_valid(who) then
            local record = talk_text(who, "id")
            talk_result("Real name", record)
            vise.events.emit("police.id", { person = p.person, text = record, name = people.name(who) })
        end
    end
end)
vise.events.on("police.charge", function(p: any)
    if type(p) == "table" and type(p.person) == "string" and type(p.what) == "string" then
        people.add_charge(from_hex(p.person), p.what)
    end
end)

for _, event in { "police.hold", "police.unhold" } do
    vise.events.on(event, function(p: any)
        if type(p) == "table" and type(p.person) == "string" then
            local who = from_hex(p.person)
            if event == "police.unhold" then
                held[who] = nil
            elseif ordered[who] then
                held[who] = true
                log("a stopped person was handed over to another script")
            end
        end
    end)
end

-- The person you just let go, if Order may mean them (see REORDER_CHECKS).
local function just_let_go(ped: string): string?
    local person = last_let_go
    if person == nil or checks - last_let_go_at > REORDER_CHECKS or ordered[person]
        or not vise.native.handle_valid(person) then
        return nil
    end
    local ok_dead, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", person)
    if not ok_dead or dead == true then
        return nil
    end
    local px, py, pz = player_coords(ped)
    local x, y, z = player_coords(person)
    if px == nil or x == nil then
        return nil
    end
    local d = math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2)
    if d > REORDER_M then
        return nil
    end
    return person
end

-- Order with no lock-on target read: the nearest person on foot within 60
-- degrees of where you face. Headings are radians; forward is (-sin, cos).
local function faced_person(ped: string): string?
    local x, y, z = player_coords(ped)
    local ok, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
    if x == nil or y == nil or z == nil or not ok or ped_type == nil then
        return nil
    end
    local best, reach = nil, ORDER_REACH_M
    for _, person in people_near(x, y, z, ped_type) do
        local px, py, pz = player_coords(person)
        if px ~= nil and py ~= nil and pz ~= nil and not ordered[person] and math.abs(pz - z) < 2 then
            local dx, dy = px - x, py - y
            local d = math.sqrt(dx * dx + dy * dy)
            if d > 0.2 and d < reach and (dy * math.cos(h) - dx * math.sin(h)) / d > 0.5 and not is_cop(person) then
                local _, human = call("PED::IS_PED_HUMAN", "h->b", person)
                local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", person)
                local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", person, false, true, false)
                if human == true and dead == false and riding == false then
                    best, reach = person, d
                end
            end
        end
    end
    return best
end

-- Every tick on duty: a Taunt at the person you're locked on to orders them;
-- on someone already stopped, the talk menu.
local function watch_orders(ped: string)
    local person, why_not = locked_on_person(ped)
    if person ~= nil then
        recent_person = person
        recent_check = checks
    elseif why_not ~= NO_TARGET then
        recent_person = nil -- locked on to someone or something else
    elseif recent_person ~= nil and checks - recent_check <= RECENT_CHECKS and vise.native.handle_valid(recent_person) then
        person = recent_person
    end
    if person ~= last_lock then
        last_lock = person
        was_insulting = person ~= nil and is_insulting(person, ped)
    end
    local ok_press, pressed = call("PAD::IS_CONTROL_JUST_PRESSED", "i32,u32->b", PLAYER_CONTROL, ORDER_ACTION)
    local taunt = ok_press and pressed == true
    local ok_id, asked = call("PAD::IS_CONTROL_JUST_PRESSED", "i32,u32->b", PLAYER_CONTROL, ID_ACTION)
    local greet = ok_id and asked == true
    if greet_settle_until ~= nil then
        local ok_down, down = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, ID_ACTION)
        if checks >= greet_settle_until and ok_down and down ~= true then
            greet_settle_until = nil
        elseif greet then
            log("ignored cross: it closed the hint box or the talk list")
            greet = false
        end
    end
    if talk_list_open then
        taunt = false
        greet = false
    end
    if taunt and person == nil and why_not == NO_TARGET then
        person = locked_on_person(ped, true)
        if person ~= nil then
            local x, y = player_coords(ped)
            local px, py = player_coords(person)
            local far = if x and y and px and py then math.sqrt((px - x) ^ 2 + (py - y) ^ 2) else 99
            local _, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", person)
            local _, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", person, false, true, false)
            log(string.format("Order: no lock-on target read; the wider read gives someone %.0f m away%s", far,
                if dead ~= false then ", dead" elseif riding ~= false then ", in a vehicle" else ""))
            if far > 30 or dead ~= false or riding ~= false then
                person = nil -- not who you mean
            end
        end
        local back = if person == nil then just_let_go(ped) else nil
        if back ~= nil then
            person = back
            log("Order: the game reports no lock-on target; it means the person you just let go")
        elseif person == nil then
            person = faced_person(ped)
            if person ~= nil then
                log("Order: no lock-on target read; it means the person in front of you")
            end
        end
    end
    -- An AFK test run's stand-in press (see afk_press), on its own person.
    local fake = afk_press
    afk_press = nil
    if fake ~= nil and vise.native.handle_valid(fake.person) then
        person = fake.person
        taunt = fake.button == "order" or fake.button == "let_go"
        greet = fake.button == "id"
        log("press from another script: " .. fake.button)
        if fake.button == "order" and ordered[person] then
            taunt = false -- already stopped: Order on them would let them go
            tell("talk", person)
        end
        if fake.button == "frisk" and ordered[person] then
            log("Frisk pressed")
            tell("frisk", person)
            talk_result("Frisk", talk_text(person, "frisk"))
        end
        if fake.button == "where" and ordered[person] then
            log("Ask where they're going pressed")
            tell("where", person)
            talk_result("Where to?", talk_text(person, "where"))
        end
    end
    -- Before the presses act: Let them go removes the person's options.
    watch_frisks()
    if person ~= nil and ordered[person] then
        log_rows(person)
        if taunt then
            let_go(person)
        elseif greet then
            log("Ask for ID pressed")
            local name, birth, registered_name, registered_birth, doc, fake, foreign = people.document(person)
            last_document = {
                person = person, name = name, birth = birth,
                registered_name = registered_name, registered_birth = registered_birth,
                doc = doc, fake = fake, foreign = foreign,
            }
            talk_result("Presented ID", name .. ", born " .. birth .. ". " .. doc .. ". Use Verify last ID on the dispatch menu.")
        end
    elseif person == nil then
        if taunt then
            log("Taunt pressed, nobody ordered: " .. why_not)
        end
        if greet then
            log("Greet pressed, nobody locked on")
        end
    else
        if greet then
            log("Greet pressed on someone not stopped")
        end
        local insulting = is_insulting(person, ped)
        local why: string? = nil
        if taunt then
            why = "the Taunt button"
        elseif insulting and not was_insulting and not let_go_lately(person) then
            why = "their answer to your taunt"
        end
        was_insulting = insulting
        if why ~= nil then
            local ok_gun, gun = call("WEAPON::IS_PED_ARMED", "h,i32->b", ped, ARMED_GUN)
            local gunpoint = ok_gun and gun == true
            if gunpoint then
                local _, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", person, ARMED_ANY)
                vise.events.emit("police.speak", { person = to_hex(person), what = "gunpoint", armed = armed == true })
            end
            local how = resist.on_order(ped, person)
            if how ~= "resisting" then
                local ground = how == "ground" or (gunpoint and math.random() < GUNPOINT_GROUND)
                order_person(ped, person, if gunpoint then why .. " at gunpoint" else why, ground)
            end
        end
    end
    set_words(if person ~= nil and ordered[person] then "talk" else "order")
end

-- Lets ordered people go once you're ORDER_RELEASE_M away, and keeps the rest
-- with their hands up. Twice a second on duty.
local function hold_orders(ped: string)
    if next(ordered) == nil then
        return
    end
    local x, y, z = player_coords(ped)
    if x == nil or y == nil or z == nil then
        return
    end
    local changed = false
    for person in ordered do
        local ok, px, py, pz = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", person, true)
        local far = not ok or (px - x) ^ 2 + (py - y) ^ 2 + (pz - z) ^ 2 > ORDER_RELEASE_M ^ 2
        if held[person] then
            keep_frisk(person)
        elseif far and officer_holds[person] then
            -- (an officer has them: kept, the officers cuff them)
        elseif far then
            release_person(person)
            ordered[person] = nil
            changed = true
            log("let an ordered person go (you walked away)")
            tell("released", person)
        elseif out_drivers[person] and select(2, call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", person, false, true, false)) == true then
            -- Back in their car: out again, and no hands-up task until they are.
            local n = (order_seated[person] or 0) + 1
            order_seated[person] = n
            order_walk[person] = nil
            if n % ORDER_OUT_POLLS == 1 then
                call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", person, 0, 0)
                log(string.format("an ordered-out driver is back in a car (hands-up task status %s): told out again (try %d)",
                    tostring(order_status[person]), n // ORDER_OUT_POLLS + 1))
            end
        elseif order_seated[person] ~= nil then
            log(string.format("the ordered-out driver is out of the car again after %.1f s: hands up", order_seated[person] * 0.5))
            order_seated[person] = nil
            order_tries[person] = 0
            order_status[person] = nil
            hands_up(ped, person)
        elseif busy_until[person] ~= nil and now_ms() < busy_until[person] then
            -- Busy (sobriety tests): no hands-up, stand-still or sending back meanwhile.
        elseif order_walk[person] ~= nil then
            busy_until[person] = nil
            -- On their way to where they're to wait, or standing there (the
            -- walking task holds them by it). Not there in time: hands up where they are.
            local w = order_walk[person]
            local d = math.sqrt((px - w.x) ^ 2 + (py - w.y) ^ 2) -- on the ground: the spot's height is the car's
            if w.there and d > WAIT_DRIFT_M then
                -- Drifted off: walked back there.
                w.there, w.polls = false, 0
                walk_to_spot(person, w)
                log(string.format("the ordered person drifted %.1f m from where they wait: sent back", d))
            elseif w.there then
                w.stood += 1
                if w.stood == WAIT_TURN_POLLS or (w.stood > WAIT_TURN_POLLS and (w.stood - WAIT_TURN_POLLS) % WAIT_STAND_POLLS == 0) then
                    call("TASK::TASK_STAND_STILL", "h,i32->", person, WAIT_STAND_MS)
                end
            end
            if not w.there then
                w.polls += 1
                if d <= WAIT_THERE_M then
                    w.there, w.stood = true, 0
                    local ok_at, ax, ay, az = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", w.at, true)
                    if ok_at and type(ax) == "number" then
                        call("TASK::TASK_TURN_PED_TO_FACE_COORD", "h,v3,i32->", person, ax, ay, az, WAIT_TURN_MS)
                    else
                        w.stood = WAIT_TURN_POLLS - 1 -- nothing to face: stand still at the next poll
                    end
                    log(string.format("the ordered person waits where they were sent: %.1f m from the spot after %.1f s (turning to face it, then standing still)",
                        d, w.polls * 0.5))
                elseif w.polls >= WAIT_WALK_POLLS then
                    order_walk[person] = nil
                    order_tries[person] = 0
                    order_status[person] = nil
                    hands_up(ped, person)
                    log(string.format("the ordered person didn't get where they were sent (%.1f m from it after %.1f s): hands up where they are",
                        d, w.polls * 0.5))
                end
            end
            keep_frisk(person)
        else
            busy_until[person] = nil
            keep_hands_up(ped, person)
            keep_frisk(person)
        end
    end
    if changed then
        save_handles("ordered", ordered)
    end
end

-- Who is around the player, to vise.log. While the people type is unknown it
-- tries all three entity types and keeps the one that lists the most people
-- (on a tie, the one with fewer other things).
local function census(ped: string)
    local x, y, z = player_coords(ped)
    if x == nil or y == nil or z == nil then
        return
    end
    local types = if ped_type ~= nil then { ped_type } else { 1, 2, 3 }
    local best_type, best_people, best_items = nil, 0, 0
    for _, t in types do
        local people, items = people_near(x, y, z, t)
        local cops, fleeing = 0, 0
        for _, person in people do
            if person ~= ped and is_cop(person) then
                cops += 1
                if is_fleeing(person) then
                    fleeing += 1
                end
            end
        end
        log(string.format(
            "within %d m (entity type %d): %d things, %d people, %d police, %d of them running away",
            CALM_RADIUS, t, items, #people, cops, fleeing
        ))
        if #people > best_people or (#people == best_people and #people > 0 and items < best_items) then
            best_type, best_people, best_items = t, #people, items
        end
    end
    if ped_type == nil and best_type ~= nil then
        ped_type = best_type
        vise.storage.set("ped_type", best_type)
        log(string.format("entity type %d lists people: the police near you are kept calm from now on", best_type))
    end
end

local function release_police(cop: string)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", cop, false)
    -- "Can be damaged" clears the officer's setting whatever the group.
    call("ENTITY::SET_ENTITY_CAN_BE_DAMAGED_BY_RELATIONSHIP_GROUP", "h,b,u32->", cop, true, PLAYER_GROUP)
end

-- Gives every calmed officer their reactions back.
local function release_all_police()
    for cop in calmed do
        release_police(cop)
    end
    table.clear(calmed)
    save_calmed()
end

-- Keeps the police near the player calm. Runs every CALM_EVERY checks on duty.
local function calm_police(ped: string)
    if ped_type == nil then
        return
    end
    local x, y, z = player_coords(ped)
    if x == nil or y == nil or z == nil then
        return
    end
    local present: { [string]: boolean } = {}
    local count, fleeing = 0, 0
    local changed = false
    local group = group_of(ped)
    local people = people_near(x, y, z, ped_type)
    for _, person in people do
        if person ~= ped and person ~= partner_ped and is_cop(person) then
            present[person] = true
            count += 1
            -- Your group can't hurt them. Set every pass: an officer holds
            -- one such group, and yours can change.
            if group ~= nil then
                call("ENTITY::SET_ENTITY_CAN_BE_DAMAGED_BY_RELATIONSHIP_GROUP", "h,b,u32->", person, false, group)
            end
            if not calmed[person] then
                call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", person, true)
                calmed[person] = true
                calmed_total += 1
                changed = true
            end
            if is_fleeing(person) then
                fleeing += 1
                call("TASK::CLEAR_PED_TASKS", "h,b->", person, false)
                stopped_total += 1
            end
        end
    end
    -- Police who are no longer near react normally again.
    for cop in calmed do
        if not present[cop] then
            release_police(cop)
            calmed[cop] = nil
            changed = true
        end
    end
    if changed then
        save_calmed()
    end
    -- Temporary, while we test: one line whenever the picture changes.
    local summary = string.format("police within %d m: %d, running away: %d", CALM_RADIUS, count, fleeing)
    if summary ~= calm_summary then
        calm_summary = summary
        log(summary .. (if fleeing > 0 then " (stopped them)" else ""))
    end
end

-- Runs every tick while on duty.
local function keep_flags(ped: string)
    -- A new player ped (after dying, or a character switch) needs everything.
    if applied_to ~= ped then
        local why = if applied_to == nil then "first time" else "new player character"
        set_flags(ped, true)
        log("duty flags set on the player (" .. why .. "); wanted level disabled = " .. tostring(wanted_disabled(ped)))
        leave_police(ped)
        applied_to = ped
        return
    end

    -- The game keeps turning the wanted flag off: put it back.
    if wanted_disabled(ped) == false then
        call("LAW::_SET_WANTED_ACTION_IGNORED_FOR_PED", "h,b->", ped, true)
    end
end

local temperament_character: number? = nil
local temperament_before_duty: number? = nil

local function protect_temperament(on: boolean)
    local current: number? = nil
    if on then
        local ok, hash = call("PLAYER::_GET_PLAYER_CHARACTER_HASH", "i32->i32", 0)
        if not ok or type(hash) ~= "number" or hash == 0 then return end
        current = bit32.band(hash, 0xFFFFFFFF)
        local checked, active = call("PLAYER::_IS_IN_USE_STORY_CHARACTER", "u32->b", current)
        if not checked or active ~= true then return end
    end
    if temperament_character ~= nil and temperament_character ~= current then
        if temperament_before_duty ~= nil then
            call("PLAYER::_SET_STORY_CHARACTER_TEMPERAMENT_VALUE", "u32,f32->", temperament_character, temperament_before_duty)
        end
        if not call("PLAYER::_SET_STORY_CHARACTER_TEMPERAMENT_SUPPRESSED", "u32,b->", temperament_character, false) then return end
        temperament_character, temperament_before_duty = nil, nil
    end
    if current == nil then return end
    local got, value = call("PLAYER::_GET_STORY_CHARACTER_TEMPERAMENT_VALUE", "u32->f32", current)
    if not got or type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then return end
    if not call("PLAYER::_SET_STORY_CHARACTER_TEMPERAMENT_SUPPRESSED", "u32,b->", current, true) then return end
    if temperament_character ~= current then
        temperament_character, temperament_before_duty = current, value
        log("holding the current story temperament while on duty")
    elseif temperament_before_duty ~= nil and math.abs(value - temperament_before_duty) > 0.0001 then
        call("PLAYER::_SET_STORY_CHARACTER_TEMPERAMENT_VALUE", "u32,f32->", current, temperament_before_duty)
    end
end

if vise.on_unload then
    vise.on_unload(function(reason)
        if reason ~= "shutdown" and vise.native.available() then
            protect_temperament(false)
            presence.stop(if on_duty then player_ped() else nil)
        end
    end)
end

-- The backstop. Runs every CHECK_MS while on duty.
local function enforce(ped: string)

    -- The game raises the cap itself when it hands out stars: put it back.
    local ok_max, max = call("PLAYER::GET_MAX_WANTED_LEVEL", "->i32")
    if ok_max and max ~= 0 then
        call("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", 0)
    end

    local ok_level, level = call("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
    local ok_score, score = call("LAW::GET_WANTED_SCORE", "h->i32", ped)
    if (ok_level and level > 0) or (ok_score and score > 0) then
        call("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", ped)
        clears += 1
        if clean then
            -- One line per incident, not per check.
            log(string.format(
                "wanted level %d, score %d got through; cleared (%d clears so far)",
                if ok_level then level else -1,
                if ok_score then score else -1,
                clears
            ))
        end
        clean = false
    else
        clean = true
    end
end

-- The device in use, for key names (nil: not known). hud.using_pad comes
-- with the UI track's hud; without it, both names are shown.
local function pad_in_use(): boolean?
    local f = (hud :: any).using_pad
    return if type(f) == "function" then f() else nil
end

-- Off duty at load: a save made on duty can keep the game's wanted cap at 0
-- (enforce() sets it each check; an off-duty load never runs go_off_duty()),
-- so the player could never get stars again. Once per load, first check with
-- a player: a cap of 0 off duty goes back to the saved cap or the default.
local cap_checked = false
local function restore_cap_off_duty()
    cap_checked = true
    local ok, max = call("PLAYER::GET_MAX_WANTED_LEVEL", "->i32")
    if not ok or max ~= 0 then return end
    local saved = vise.storage.get("saved_max_wanted")
    local to = if type(saved) == "number" and saved > 0 then saved else DEFAULT_MAX_WANTED
    call("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", to)
    vise.storage.remove("saved_max_wanted")
    log(string.format("off duty with the game's wanted cap at 0 (left from a save on duty): put back to %d", to))
end

local function go_on_duty()
    -- Remember the game's own cap once, so going off duty can restore it.
    if vise.storage.get("saved_max_wanted") == nil then
        local ok, max = call("PLAYER::GET_MAX_WANTED_LEVEL", "->i32")
        vise.storage.set("saved_max_wanted", if ok then max else DEFAULT_MAX_WANTED)
    end
    on_duty = true
    protect_temperament(true)
    applied_to = nil
    clean = true
    clears = 0
    calm_summary = ""
    calmed_total = 0
    stopped_total = 0
    vise.storage.set("on_duty", true)
    tell_duty()
    log("ON DUTY (no wanted level; the police ignore you, stay calm near you and can't be hurt by you)")
    local how_off = Hud.keys("To go off duty: {double-tap D-pad down and choose More, then Go off duty|press F8}.", pad_in_use())
    if not hud.notice("duty", "On duty", "The police treat you as one of their own. " .. how_off) then
        notify(
            "On duty",
            "The police treat you as one of their own: you can't get a wanted level and officers near you stay calm. "
                .. how_off
                .. " Press "
                .. ACCEPT_TOKEN
                .. " to close this."
        )
    end
    local ped = player_ped()
    if ped ~= nil then
        keep_flags(ped)
    end
    set_words("order")
    if ped ~= nil then
        enforce(ped)
        calm_police(ped)
    end
end

local function go_off_duty()
    local ped = player_ped()
    presence.stop(ped)
    if ped ~= nil then
        set_flags(ped, false)
        leave_police(ped)
    end
    shift_report = nil
    vise.events.emit("police.shift_end", {}) -- police_dispatch answers with the report
    release_all_police()
    release_all_ordered()
    resist.clear()
    set_words("off")
    local saved = vise.storage.get("saved_max_wanted")
    call("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", if type(saved) == "number" then saved else DEFAULT_MAX_WANTED)
    vise.storage.remove("saved_max_wanted")
    on_duty = false
    protect_temperament(false)
    last_document = nil
    applied_to = nil
    vise.storage.set("on_duty", false)
    tell_duty()
    log(string.format(
        "OFF DUTY (wanted level and police back to normal; %d clears, %d officers calmed, %d stopped running while on duty; %s)",
        clears, calmed_total, stopped_total, presence.summary()
    ))
    -- With a shift report the words are long: Hud.STYLE.report says where they go.
    -- viDuty's own screens show the report themselves (display.luau).
    local report = if shift_report ~= nil and not Display.shows_shift() then shift_report else nil
    local words = (if report ~= nil then report .. " " else "")
        .. "Wanted levels and the police are back to normal. "
        .. Hud.keys("{Double-tap D-pad down|Press " .. MENU_KEY .. "} for the duty menu and controls.", pad_in_use())
    if not hud.notice(if report ~= nil then "report" else "duty", "Off duty", words) then
        notify("Off duty", words .. " Press " .. ACCEPT_TOKEN .. " to close this.")
    end
end

if not vise.native.available() then
    log("natives are not available, the mod does nothing")
    return
end

log("loaded, " .. (if on_duty then "ON duty" else "off duty") .. "; " .. (if STATION_ONLY
    then "on duty at a station's locker room, off duty there or with " .. KEY else "press " .. KEY .. " to switch"))

-- The locker room (lib/viduty/locker.luau): opened by a station's "Locker room"
-- prompt (map.luau sends police.locker {station}), ticked below.
-- (Its call gives every result back: duty's own call keeps only the first.)
local function call_all(name: string, sig: string, ...: any): (boolean, any, any, any)
    return pcall(vise.native.call, name, sig, ...)
end
local locker = Locker.new({
    call = call_all, log = log, vise = vise,
    stored_weapons = function() return vise.storage.get("agency.locker_stowed") end,
})
if vise.on_unload then
    vise.on_unload(function(reason)
        if reason ~= "shutdown" then locker.close("script reloaded") end
    end)
end
local locker_want: string? = nil -- police.locker: the station to open it at, next tick
on_local("police.locker", function(p: any)
    if type(p) == "table" and type(p.station) == "string" then
        locker_want = p.station
    end
end)

-- Off duty with F8 or the duty list: the nearest station, and a waypoint to it.
local function route_to_station(by: string)
    local me = player_ped()
    local ok, x, y = false, nil, nil
    if me ~= nil then
        ok, x, y = call_all("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
    end
    if not ok or type(x) ~= "number" or type(y) ~= "number" then
        status_text("Go to a police station to go on duty.")
        return
    end
    local s, d = Stations.nearest(x, y)
    log(string.format("%s off duty: the nearest station is %s, %.0f m", by, s.title, d))
    if d <= AT_STATION_M then
        status_text("You're at " .. s.title .. ": use the Locker room to start your shift.")
        return
    end
    -- A waypoint only when there's none (as booking.luau does): yours stays.
    local read, active = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
    local set = read and active == false and call("HUD::_SET_NEW_WAYPOINT_AT_COORD", "f32,f32,f32,i32->", s.x, s.y, s.z, 0)
    local far = if d >= 1000 then string.format("%.1f km", d / 1000) else string.format("%d m", math.floor(d / 10 + 0.5) * 10)
    status_text(string.format("Shifts start at a police station's locker room. %s is nearest (%s)%s.",
        s.title, far, if set then ": waypoint set" else ""))
end

-- F8, the list, or police.duty_set: on or off duty.
local function switch_duty(on: boolean, by: string)
    if on == on_duty then
        return
    end
    log("duty switched by " .. by)
    -- Until the people type is known, find it now so the police are
    -- kept calm straight away.
    local ped = player_ped()
    if ped ~= nil and ped_type == nil then
        census(ped)
    end
    if on_duty then
        go_off_duty()
    else
        go_on_duty()
    end
end

vise.events.on("police.duty_set", function(p: any)
    if type(p) == "table" and type(p.on) == "boolean" then
        want_duty = p.on
        want_by = if type(p.by) == "string" then p.by else nil -- who asked: "station", "radio menu", ...
    end
end)

-- Off duty: D-pad down held opens the duty list; the list's presses.
local function duty_pad_tick()
    if duty_menu.is_open() then
        if on_duty then
            duty_menu.close("on duty")
            return
        end
        local what, row = duty_menu.tick()
        if what == "pick" and row ~= nil then
            duty_menu.close(row.words)
            log("duty list: " .. row.words)
            if row.key == "on" then
                switch_duty(true, "the duty list")
            elseif row.key == "route" then
                route_to_station("the duty list")
            elseif row.key == "controls" then
                Controls.cycle()
                duty_menu.open(duty_rows(), 2)
            end
        elseif what == "cancel" then
            duty_menu.close("cancel")
        end
        return
    end
    if on_duty then
        duty_taps.reset()
        return
    end
    local down = false
    local ok_p, pad = pcall(vise.input.pad_is_down, DUTY_PAD)
    if ok_p and pad == true then
        down = true
    end
    if not down then
        for _, hash in Util.DPAD_DOWN_READS do
            local ok, d = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, hash)
            if ok and d == true then
                down = true
                break
            end
        end
    end
    local ok_t, st = pcall(function() return vise.stats() end)
    local now = if ok_t and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms else duty_ticks * 33
    local key = vise.input and vise.input.just_pressed(MENU_KEY)
    if duty_taps.feed(down, now) ~= "double" and key ~= true then
        return
    end
    if talk_list_open or hud.showing() then
        log("duty list: not now (another list or a hint box is up)")
        return
    end
    if duty_menu.open(duty_rows(), 1) then
        log("duty list: open")
    end
end

-- Every tick: the keys, so a quick press is never missed, and the flag.
vise.on_tick(function(dt)
    if not started then
        -- The first tick: the prompts' words to match the duty state (this
        -- also takes back words an earlier load of this file left), and
        -- Frisk options an earlier load left removed (stopped people get
        -- theirs back from hold_orders).
        started = true
        set_words(if on_duty then "order" else "off")
        tell_duty()
        if type(left_frisks) == "string" then
            local count = 0
            for id in string.gmatch(left_frisks, "%-?%d+") do
                call("PLAYER::_UNREGISTER_INTERACTION_GROUP", "i32->", tonumber(id))
                count += 1
            end
            log(string.format("removed %d Frisk option(s) an earlier load left", count))
            save_frisks()
        end
        left_frisks = nil
    end
    if hud.showing() then
        local by = hud.accept()
        if by ~= nil then
            vise.events.emit("police.hint_closed", {})
            if by == "the accept control" then
                greet_settle_until = checks + GREET_SETTLE
            end
        end
    end
    if read_now then
        read_now = false
        vise.events.emit("police.hint_closed", {})
    end
    if #dispatch_notices > 0 and not hud.showing() and not talk_list_open then
        local n = table.remove(dispatch_notices, 1)
        if hud.notice(n.what, n.title, n.body, n.short) then
            read_now = true
        else
            notify(n.title, n.body .. " Press " .. ACCEPT_TOKEN .. " to close this.")
        end
    end
    duty_ticks += 1
    if vise.input.just_pressed(KEY) then
        if STATION_ONLY and not on_duty then
            route_to_station(KEY)
        else
            switch_duty(not on_duty, KEY)
        end
    elseif want_duty ~= nil then
        local want = want_duty :: boolean
        want_duty = nil
        switch_duty(want, if want_by ~= nil then "police.duty_set (" .. want_by .. ")" else "police.duty_set")
    end
    if locker_want ~= nil then
        local name = locker_want :: string
        locker_want = nil
        if duty_menu.is_open() then
            duty_menu.close("the locker room")
        end
        locker.open(name, on_duty)
    end
    local ped = if on_duty or locker.is_open() then player_ped() else nil
    local t0 = Prof.now()
    locker.tick(on_duty, ped, dt)
    Prof.span("duty locker", t0)
    t0 = Prof.now()
    if not locker.is_open() then
        duty_pad_tick()
    end
    if on_duty and ped ~= nil then
        keep_flags(ped)
        presence.frame(ped)
        watch_orders(ped)
    end
    Prof.span("duty keys and orders", t0)
end)

-- The backstop four times a second, the police twice a second, and the
-- notice's timer.
vise.on_tick(function()
    while true do
        vise.wait(CHECK_MS)
        -- The police near you are listed every CALM_EVERY passes: at its turn, a frame of
        -- its own (pace.luau).
        local paced = on_duty and (checks + 1) % CALM_EVERY == 0
        if paced then
            while not Pace.turn("duty calm") do
                vise.wait(0)
            end
        end
        local pass_t0 = Prof.begin()
        checks += 1
        if checks % AGENCY_EVERY == 0 then
            Prof.call("duty agency", agency.poll)
        end
        notice_tick(CHECK_MS)
        hud.line_tick(CHECK_MS)
        if on_duty and (words_shown == false or checks % WORDS_EVERY == 0) then
            set_words(if words_mode == "talk" then "talk" else "order", true)
        end
        local ped = player_ped()
        protect_temperament(on_duty)
        if ped ~= nil then
            if not cap_checked then
                if on_duty then
                    -- On duty at load: go_on_duty() never ran, so the game's own cap
                    -- was never kept for going off duty; keep it before enforce() sets 0.
                    cap_checked = true
                    if vise.storage.get("saved_max_wanted") == nil then
                        local ok, max = call("PLAYER::GET_MAX_WANTED_LEVEL", "->i32")
                        if ok and max > 0 then vise.storage.set("saved_max_wanted", max) end
                    end
                else
                    restore_cap_off_duty()
                end
            end
            if checks % CALM_EVERY == 0 then Prof.call("duty station access", station_access, ped, on_duty) end
            if on_duty then
                enforce(ped)
                Prof.call("duty presence", presence.check, ped)
                if checks % CALM_EVERY == 0 then
                    Prof.call("duty calm police", calm_police, ped)
                    local t_hold = Prof.now()
                    hold_orders(ped)
                    for _, person in resist.tick(ped) do
                        order_person(ped, person, "giving up", true)
                    end
                    Prof.span("duty holds and resist", t_hold)
                end
                if ped_type == nil and checks % CENSUS_EVERY == 0 then
                    Prof.call("duty census", census, ped)
                    if ped_type ~= nil then tell_duty() end
                end
            else
                -- Went off duty while there was no player (loading), or a
                -- reload left officers calmed (or an earlier version left
                -- you in the police's group): finish now.
                presence.idle()
                if vise.storage.get("saved_group") ~= nil then
                    leave_police(ped)
                end
                if next(calmed) ~= nil then
                    release_all_police()
                end
                if next(ordered) ~= nil then
                    release_all_ordered()
                end
            end
        end
        Prof.finish("duty backstop", pass_t0)
        if paced then
            Pace.done()
        end
    end
end)
end
