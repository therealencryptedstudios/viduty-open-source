-- Police mod: talking to people. On a person you've stopped (police_duty's
-- Order), Interact (police_interact) or the lock-on "Talk" row opens a
-- conversation (lib/viduty/convo.luau): a short list of what you can say,
-- each said out loud as a subtitle (lib/viduty/subtitles.luau) and answered
-- in character, the next list built from their answer. Its "More" page holds
-- the checks and decisions (ID, frisk, licence, plate, breath test, search,
-- out of the car, ticket, let go, arrest), each said first and then done as
-- before. While a line is said: A / D-pad right skips it, B / D-pad left the
-- rest of the exchange; on the list D-pad right says the pick, D-pad left
-- ends the talk (Enter / Backspace and the arrow keys on a keyboard).
-- Also: police.speak {person, what = "window"} (police_traffic: a driver you
-- walk up to speaks first), police.call_person {person, role, on} (a call's
-- witness, victim or suspect), police.convo_profile {person, ...} (a callout's
-- own topics for someone: convo.luau's Convo.profile; clear = true removes them).
--
-- Before conversations (kept below): the game's own
-- list menu (the fridge-style vertical list) in the middle of the screen:
-- Ask for ID, Frisk, Ask where they're going, Let them go, Arrest, Give a
-- ticket; for someone cuffed the 5th row is Escort and the 6th, Uncuff,
-- takes the cuffs off but keeps
-- them stopped. Give a ticket opens a second list, the offences with their
-- fines: A on one says so on screen and lets the person go, B goes back.
-- D-pad to move, A to choose, B to close. Stopping someone doesn't open it
-- by itself. Design:
-- docs\superpowers\specs\2026-12-08-talk-list-design.md and
-- 2026-12-08-warrants-tickets-design.md; the list's natives:
-- docs\superpowers\specs\2026-12-08-list-ui-re.md (section 9: seen live).
--
-- Works with police_duty through vise.events only (handles as hex strings):
--   in:  police.talk {person}                 open the list on that person
--        police.let_go {person}               they're gone: close for good
--        police.driver {person, on}           a pulled-over driver still seated
--        police.rows {person, rows?}          police_traffic's own rows for someone ({key, words}, up to 8) instead of
--                                             the usual list; no rows: the usual list again. A pick: police.traffic_pick
--        police.rows {person, rows?, by = "scene", fines?}  a Dispatch call's rows for someone in its scene
--                                             (scene.luau): a row with std = true is the usual one (id, frisk,
--                                             ticket, arrest, let_go); any other is a police.scene_pick, and the
--                                             list comes back when its answer is read. fines: {{words, dollars}},
--                                             the offences Give a ticket offers them
--        police.talk_hold {person}            the list doesn't come back by itself on them (a search round the car)
--                                             (police_traffic): the driver's rows
--        police.hold / police.unhold {person} cuffed or not: the 4th row
--                                             reads Escort for someone cuffed
--        police.hint_closed                   a result was read: open again
--        police.hint_state {up}               the answer to police.hint_ask:
--                                             with a hint box up the list waits
--        police.talk_here                     answered, so police_duty knows
--                                             the list is here ("Talk" on the
--                                             lock-on row instead of "Frisk")
--   out: police.ticket {person, offence}      a ticket given (police_dispatch counts it)
--        police.traffic_pick {button, person} licence / plate / out, for police_traffic
--        police.scene_pick {button, person}   a Dispatch call's own row (police_dispatch's scene)
--        police.hint_ask                      before opening: is a hint box up?
--        police.pick {button, person}         id / frisk / let_go, which
--                                             police_duty does as if pressed
--                                             (let_go also after a ticket)
--        police.arrest {person}               for the arrest script
--        police.uncuff {person}               Uncuff on someone cuffed
--        police.escort {person, on = true}    Escort on someone cuffed: hold
--                                             them by the arm (police_arrest)
--        police.ask_stopped                   on load: police_duty answers with
--                                             police.hold for the cuffed
--
-- Rows need a localized text made from a label the game has; our words go on
-- five borrowed labels (VISE::_SET_TEXT_LABEL) only while the list is open.
-- Every native here was traced first (tools\re\calltrace.ps1, depth 4) and
-- ran live in tools\list_probe.luau on 2026-12-08.
--
-- Not pinned to the person: a pinned list puts the highlighted row on the
-- person's position on screen, which was off screen or at the very bottom
-- (rows cut off) in the live test of 2026-12-08. The plain list is always
-- in the middle.

return function(vise: any)
-- viDuty's own screens (settings.luau ui_style): the list is drawn by
-- display.luau and read through VISE's UI kit; "classic": the game's list.
local Display = require("viduty/display")
local Util = require("viduty/util")
local Convo = require("viduty/convo")
local Subtitles = require("viduty/subtitles")
local ROWS = {
    { key = "id", words = "Ask for ID", label = vise.joaat("INTERACT_TALK") },
    { key = "frisk", words = "Frisk", label = vise.joaat("INTERACT_SIT") },
    -- In the game's text table ("Ler"), checked against the runtime text dump.
    { key = "where", words = "Ask where they're going", label = vise.joaat("INTERACT_READ") },
    { key = "let_go", words = "Let them go", label = vise.joaat("INTERACT_DEFUSE") },
    { key = "arrest", words = "Arrest", label = vise.joaat("INTERACT_HELP") },
    -- A label the game has, found by tools\list_probe.luau on 2026-12-08.
    { key = "ticket", words = "Give a ticket", label = vise.joaat("INTERACT_DRINK") },
}
-- The labels the game's list borrows for its rows (a conversation's rows come
-- from convo.luau). Two more the game has (the runtime text dump: Vasculhar,
-- Inspecionar):
local LABELS = { ROWS[1].label, ROWS[2].label, ROWS[3].label, ROWS[4].label, ROWS[5].label, ROWS[6].label,
    vise.joaat("INTERACT_SEARCH"), vise.joaat("INTERACT_INSPECT"),
    -- and four more the game has (VISE's list_menu_helpers pool; listmenu.luau uses them too)
    vise.joaat("INTERACT_THREATEN"), vise.joaat("INTERACT_INTIMIDATE"), vise.joaat("INTERACT_LOOT"), vise.joaat("INTERACT_ROB") }
-- Someone stopped while driving (police.driver on, seated or since got out):
-- their talk has the car's checks (Breath test, Search the car).
local motorists: { [string]: boolean } = {}
-- police_traffic's own rows for someone (a high-risk stop's commands, a
-- search under way): shown instead of the usual list (police.rows).
local custom: { [string]: { any } } = {}
local scene_rows: { [string]: boolean } = {} -- custom[who] came from a Dispatch call's scene
local person_fines: { [string]: { any } } = {} -- a scene's offences for someone (police.rows fines)
local extra_fines: { [string]: { any } } = {} -- a driver's own offences, first on their list (police.fines_add: the plate reader)
-- Give a ticket: the second list, an offence and its fine on each row.
local OFFENCES = { { "Jaywalking", 50 }, { "Littering", 75 }, { "Disorderly conduct", 150 }, { "Trespassing", 250 } }
local TRAFFIC_OFFENCES = { { "Running a red light", 200 }, { "Phone at the wheel", 100 },
    { "Careless driving", 250 } }
local function fine_rows(offences: { { any } }): { any }
    local rows = {}
    for i, o in offences do
        rows[i] = {
            key = "fine",
            words = string.format("%s $%d", o[1], o[2]),
            label = LABELS[i],
            line = string.format("Ticket: %s, $%d", o[1], o[2]), -- what the screen says
            offence = o[1],
            amount = o[2],
        }
    end
    return rows
end
local FINE_ROWS = fine_rows(OFFENCES)
local TRAFFIC_FINE_ROWS = fine_rows(TRAFFIC_OFFENCES)
local speeding_by_driver: { [string]: any } = {}
local function with_speeding(who: string, rows: { any }): { any }
    local evidence = speeding_by_driver[who]
    if evidence == nil or #rows >= #LABELS then return rows end
    local result = table.clone(rows)
    local row = fine_rows({ { "Speeding", evidence.amount } })[1]
    row.label = LABELS[#result + 1]
    row.line ..= " (" .. evidence.evidence .. ")"
    row.evidence = evidence.evidence
    table.insert(result, row)
    return result
end
local drivers: { [string]: boolean } = {} -- seated pulled-over drivers (police.driver)
local PLAYER_CONTROL = 0
local UP = vise.joaat("INPUT_GAME_MENU_UP")
local DOWN = vise.joaat("INPUT_GAME_MENU_DOWN")
local ACCEPT = vise.joaat("INPUT_GAME_MENU_ACCEPT")
local CANCEL = vise.joaat("INPUT_GAME_MENU_CANCEL")
-- D-pad right says the pick, D-pad left ends the talk: the game's menu
-- actions, and the reads traffic.luau uses for D-pad left on foot and in a
-- car (uikit.luau's), each as one control here.
local LEFT = vise.joaat("INPUT_GAME_MENU_LEFT")
local RIGHT = vise.joaat("INPUT_GAME_MENU_RIGHT")
local CONTROLS = { UP, DOWN, ACCEPT, CANCEL, LEFT, RIGHT }
local MORE_READS: { [number]: { number } } = {
    [LEFT] = { 0xAD7FCC5B, 0x1AF81D9E, 0xA65EBAB4, 0x540B2C5C },
    [RIGHT] = { 0xC1989F95, 0x51B5B887 },
}
-- Ticks to wait before opening after a hint box closes (60 ticks a second),
-- so the A that closed it isn't read as a choice.
local REOPEN_WAIT = 20
-- The game moves its own highlight on each d-pad press, and the highlight
-- setter works while the list is open. Setting it on the press as well made
-- every press move two rows (seen live 2026-12-08). So presses are only
-- followed here, and the setter runs once things are quiet: this many ticks
-- after the last press (or after opening, or after an A that keeps the list
-- open). If the game dropped a press, that puts the screen back in step.
-- Short, and counted from when up/down is let go: a press the script missed
-- (it fell between two ticks) still moves the game's highlight, so the screen
-- is put back in step quickly and the row you see is the row A picks. 15 let
-- them drift apart for seconds on a slow tick.
local SYNC_WAIT = 2
-- Ticks between closing one of the two lists and opening the other, so the
-- game has closed the first.
local LIST_GAP = 10

local function log(message: string)
    vise.log("police_talk: " .. message)
end

local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
    local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
    if not ok then
        log(name .. " failed: " .. tostring(a))
        return false, nil, nil, nil
    end
    return true, a, b, c
end

-- The conversations (convo.luau) and what's said in them (subtitles.luau).
Convo.setup({ call = call, log = log, emit = function(name: string, payload: any): number
    return vise.events.emit(name, payload)
end })
Subtitles.start(vise, log, Display.custom)

local function to_hex(s: string): string
    return (string.gsub(s, ".", function(c)
        return string.format("%02x", string.byte(c))
    end))
end

local function from_hex(s: string): string
    return (string.gsub(s, "%x%x", function(h)
        return string.char(tonumber(h, 16) :: number)
    end))
end

local function words_buffer(text: string): buffer
    local b = buffer.create(#text + 1) -- zero-filled: ends with the NUL
    buffer.writestring(b, 0, text)
    return b
end

local person: string? = nil -- whose list it is
local cuffed: { [string]: boolean } = {} -- police.hold minus police.unhold / let_go
local is_open = false
local highlight = 0
local want_open: string? = nil -- open on this person next tick
local reopen_in = -1 -- ticks until opening again after a hint box
local reopen_held = 0 -- ticks the list has waited for a result to be read (HOLD_MAX at most)
local HOLD_MAX = 2400
local labels_set = false
local sync_in = -1 -- ticks until the highlight is set again; -1 = none
local fines = false -- the offence list is the one open, or the one to open next

local shown = ROWS -- the rows of the list that is open
local kit_list = false -- the list that is open is viDuty's own screen (Display), not the game's
local park_next = false -- the next close keeps the person's tag up for their answer
-- Rows whose answer comes back while you stand there: the screen keeps their tag up meanwhile.
local PARK_KEYS: { [string]: boolean } = { id = true, where = true, frisk = true, licence = true, plate = true, breath = true,
    search = true, fine = true }
-- Presses: a control going down since the last tick. IS_CONTROL_JUST_PRESSED
-- is only true on the game frame it went down, and a script tick doesn't
-- come every frame, so it missed taps the list itself saw; A then chose a
-- row other than the one on screen (seen live 2026-12-08 11:20).
local was_down: { [number]: boolean } = {}

local function control_down(action: number): boolean
    local ok, on = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, action)
    if ok and on == true then
        return true
    end
    for _, h in MORE_READS[action] or {} do
        local ok_m, d = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, h)
        if ok_m and d == true then
            return true
        end
    end
    return false
end

-- The keyboard keys for each control, read through VISE too: a VISE that
-- counts presses between ticks reports a tap that started and ended between
-- two of them, which the game control (read once a tick) misses.
local KEYS: { [number]: string } = { [UP] = "UP", [DOWN] = "DOWN", [ACCEPT] = "ENTER", [CANCEL] = "BACKSPACE",
    [LEFT] = "LEFT", [RIGHT] = "RIGHT" }

-- A control's keyboard key: held now, and pressed since the last tick.
local function key(action: number): (boolean, boolean)
    local name = KEYS[action]
    local input = vise.input
    if name == nil or input == nil then
        return false, false
    end
    local ok_d, d = pcall(input.is_down, name)
    local ok_p, p = pcall(input.just_pressed, name)
    return ok_d and d == true, ok_p and p == true
end

-- What's held when the list opens isn't a press.
local function prime()
    for _, action in CONTROLS do
        was_down[action] = control_down(action) or (key(action))
    end
end

local moving = false -- up or down held on the last presses()
local function presses(): { [number]: boolean }
    local now: { [number]: boolean } = {}
    moving = false
    for _, action in CONTROLS do
        -- A key press counts once: the game may see the same key a frame
        -- later, even one let go before this tick, by when it's in was_down.
        local key_d, key_p = key(action)
        local d = control_down(action) or key_d
        now[action] = key_p or (d and not was_down[action])
        was_down[action] = d or key_p
        if d and (action == UP or action == DOWN) then
            moving = true
        end
    end
    return now
end

-- The ticket line: police_duty shows it (the game's tip box, else its status
-- text), as police_arrest's lines.
local function notice(text: string)
    log("on screen: " .. text)
    vise.events.emit("police.line", { text = text })
end

-- A conversation's exchange being said (subtitles.luau): who, the exchange
-- (convo.luau's X), and a row to do once it's said (a ticket's offence).
local speaking: any = nil -- {who, X, after_row}
local speak_done = false
local speak: any = nil -- (who, X, after_row): set below
-- police.list {open}: sent when the talk (its list, or an exchange being said)
-- comes up or goes, once each way.
local list_up = false
local function list_state(on: boolean)
    if on ~= list_up then
        list_up = on
        vise.events.emit("police.list", { open = on })
    end
end
local function convo_ctx(who: string): any
    local scene = if scene_rows[who] and custom[who] ~= nil then custom[who] else nil
    return { driver = drivers[who] == true, motorist = motorists[who] == true, cuffed = cuffed[who] == true, scene = scene }
end
-- The rows of a conversation with the labels the game's list needs.
local function with_labels(rows: { any }): { any }
    local out = {}
    for i, r in rows do
        if i > #LABELS then
            break
        end
        r.label = LABELS[i]
        table.insert(out, r)
    end
    return out
end

-- Where a row is in someone's conversation list now (0-based, for the highlight).
local function row_index(who: string, key: string): number
    for i, r in Convo.rows(who, convo_ctx(who)) do
        if r.key == key then
            return i - 1
        end
    end
    return 0
end

local function give_labels_back()
    if labels_set then
        for _, label in LABELS do
            call("VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
        end
        labels_set = false
    end
end

local function close(why: string, quiet: boolean?)
    if is_open then
        if kit_list then
            Display.talk_close(park_next)
            kit_list = false
        else
            call("HUD::_CLOSE_LIST_MENU", "->")
        end
        is_open = false
        log("list closed (" .. why .. ")")
        if not quiet then
            list_state(false) -- (quiet: the list comes straight back, police.list stays open)
        end
    end
    give_labels_back()
end

local function open(who: string)
    if not vise.native.handle_valid(who) or speaking ~= nil or not Util.can_speak(call, who) then
        return -- (an exchange being said: the list comes after it)
    end
    if is_open and who == person then
        -- Already open on them (Interact before the reopen after a hint box):
        -- closing and opening again only shakes the highlight.
        reopen_in = -1
        return
    end
    if is_open then
        close("opening again")
    end
    if who ~= person then
        highlight = 0
        fines = false
    end
    local own = if cuffed[who] then nil else custom[who]
    if own ~= nil and scene_rows[who] then
        own = nil -- a scene's rows are a conversation (or its Give a ticket: the offence list)
    end
    if own ~= nil then
        fines = false
    end
    local rows: { any }
    local talking = false
    if own ~= nil then
        rows = own
    elseif fines then
        rows = if drivers[who] then with_speeding(who, extra_fines[who] or TRAFFIC_FINE_ROWS)
            else person_fines[who] or extra_fines[who] or FINE_ROWS
    else
        -- A conversation: the first time, a greeting is said before the list.
        local c = convo_ctx(who)
        local X = Convo.open(who, c)
        if X ~= nil and #X.lines > 0 then
            person = who
            speak(who, X, nil)
            return
        end
        rows = with_labels(Convo.rows(who, c))
        talking = true
    end
    -- The game's highlight stops at the last row too.
    highlight = math.min(highlight, #rows - 1)
    local more_page = false
    for _, r in rows do
        more_page = more_page or r.key == "c_talk"
    end
    if Display.custom() then
        local title = if fines then "Give a ticket" elseif own ~= nil and not scene_rows[who] then "Orders"
            elseif more_page then "Checks and decisions"
            elseif cuffed[who] then "In cuffs" elseif drivers[who] then "Talk to the driver" else "Talk to them"
        local fallback = if drivers[who] or motorists[who] then "Driver" else "Person"
        if Display.talk_open(who, rows, highlight + 1, title, fallback) then
            person = who
            shown = rows
            is_open = true
            kit_list = true
            reopen_in = -1
            list_state(true)
            log("list open (viDuty's screen): " .. rows[highlight + 1].words .. " highlighted"
                .. (if talking then string.format(" (%d rows: %s)", #rows, (function()
                    local k = {}
                    for _, r in rows do
                        table.insert(k, r.key)
                    end
                    return table.concat(k, ",")
                end)()) else ""))
            return
        end
    end
    labels_set = true
    call("TASK::_TASK_CLEAR_LIST_MENU_ITEMS", "->")
    local made = 0
    for _, row in rows do
        local result = Display.row_result(who, row.key) -- a check done: its result on the row ("Breath test: 0.04")
        local words = if result ~= nil then row.words .. ": " .. string.lower(result.tag) else row.words
        local ok_set, set = call("VISE::_SET_TEXT_LABEL", "u32,buf->b", row.label, words_buffer(words))
        local ok_t, text = call("HUD::_CREATE_LOCALIZED_TEXT", "i32,u32,u64->u64", 0, row.label, 0)
        if ok_set and set and ok_t and text ~= nil and text ~= "0x0000000000000000"
            and call("HUD::_INSERT_LIST_MENU_ITEM", "u64,b,b,b,i32->", text, true, true, true, -1) then
            made += 1
        end
    end
    if made < #rows then
        log(string.format("only %d of %d rows could be made; no list", made, #rows))
        call("TASK::_TASK_CLEAR_LIST_MENU_ITEMS", "->")
        give_labels_back()
        return
    end
    call("HUD::_SET_ENTITY_LIST_MENU_HIGHLIGHT", "i32->", highlight)
    if call("HUD::_OPEN_LIST_MENU_AT_COORDS", "v3,f32,i32->", 0.0, 0.0, 0.0, 0.0, 0) then
        person = who
        shown = rows
        is_open = true
        reopen_in = -1
        sync_in = 5
        prime()
        -- police_duty ignores lock-on presses while the list is open: A picks here.
        list_state(true)
        log("list open: " .. rows[highlight + 1].words .. " highlighted")
    else
        give_labels_back()
    end
end

-- A row chosen with A.
local function choose_row(row: { key: string, words: string, label: number, line: string?, offence: string? })
    local who = person
    if who == nil or not Util.can_speak(call, who) then
        close("person can no longer speak")
        person, reopen_in = nil, -1
        return
    end
    log(row.words .. " chosen")
    Display.asked(who, row.key)
    if (row :: any).scene then
        -- A Dispatch call's own row: the scene answers in a hint box and the
        -- list comes back once it's read. Detain (Order) has its own answer
        -- (hands up or a run), Interact opens the list on them again; Code 4
        -- ends the call; warned or thanked, they go.
        close(row.words)
        vise.events.emit("police.scene_pick", { button = row.key, person = to_hex(who) })
        if row.key == "s_detain" or row.key == "s_code4" or row.key == "s_warn" or row.key == "s_thank" then
            person = nil
        else
            reopen_in = -2
        end
        return
    end
    if (row :: any).custom then
        -- police_traffic's own row: it does the rest, and the list stays
        -- away until Interact (or police.talk) opens it again.
        close(row.words)
        person = nil
        vise.events.emit("police.traffic_pick", { button = row.key, person = to_hex(who) })
        return
    end
    if row.key == "ticket" then
        close(row.words)
        fines = true -- the offence list, a moment later
        highlight = 0
        reopen_in = LIST_GAP
        return
    end
    if row.key == "fine" then
        -- The ticket: said on screen. Someone on foot is let go as with Let them
        -- go. A pulled-over driver stays in their seat and the stop goes on
        -- until you end it (a ticket made them get out and walk off, live
        -- 2026-12-09): their list comes back on Let them drive off.
        close(row.words)
        fines = false
        notice(row.line or row.words)
        if row.evidence ~= nil then speeding_by_driver[who] = nil end
        vise.events.emit("police.ticket", { person = to_hex(who), offence = row.offence or row.words, amount = row.amount, evidence = row.evidence })
        if drivers[who] then
            highlight = row_index(who, "let_go") -- Let them drive off
            reopen_in = REOPEN_WAIT
            return
        end
        vise.events.emit("police.pick", { button = "let_go", person = to_hex(who) })
        person = nil
        return
    end
    if row.key == "licence" or row.key == "plate" or row.key == "out" or row.key == "search" or row.key == "breath" or row.key == "sober" then
        -- police_traffic answers in a hint box (or gets them out of the car).
        close(row.words)
        vise.events.emit("police.traffic_pick", { button = row.key, person = to_hex(who) })
        if row.key == "out" then
            person = nil -- on foot, Interact opens the usual list
        else
            reopen_in = -2
        end
        return
    end
    if row.key == "arrest" or row.key == "escort" or row.key == "uncuff" then
        local sent = if row.key == "escort" then vise.events.emit("police.escort", { person = to_hex(who), on = true })
            else vise.events.emit("police." .. row.key, { person = to_hex(who) })
        if sent == 0 then
            log("nothing does " .. row.words .. " yet; the list stays open")
            sync_in = 10
        else
            close(row.key)
        end
        return
    end
    close(row.words)
    vise.events.emit("police.pick", { button = row.key, person = to_hex(who) })
    if row.key == "let_go" then
        person = nil
    else
        reopen_in = -2 -- open again once the result's hint box is closed
    end
end

local function choose(row: { key: string, words: string, label: number, line: string?, offence: string? })
    local who = person
    if (row :: any).convo and who ~= nil then
        -- What you say: said, answered, then done (convo.luau decides the lines).
        local X = Convo.pick(who, row.key, convo_ctx(who))
        log(row.words .. " chosen")
        if X.page ~= nil then
            close("the " .. X.page .. " page", true)
            highlight = 0
            reopen_in = LIST_GAP
            return
        end
        Display.asked(who, row.key)
        if #X.lines == 0 and X.act == nil and not X.ends then
            sync_in = 10 -- nothing to say (a line missing from the sheet): the list stays
            return
        end
        speak(who, X, nil)
        return
    end
    if row.key == "fine" and who ~= nil then
        -- Their answer to the ticket first, then the ticket.
        local X = Convo.fined(who)
        if X ~= nil and #X.lines > 0 then
            speak(who, X, row)
            return
        end
    end
    -- On viDuty's own screen a question's answer shows over the person while
    -- the list is away (Display.talk_close).
    park_next = PARK_KEYS[row.key] == true or (row :: any).scene == true
    choose_row(row)
    park_next = false
end

-- An exchange is said: the list goes meanwhile. viDuty's screen keeps their
-- tag up (the subtitles under it) and takes the skip keys; in the classic look
-- the game's list closes and the keys are read here.
speak = function(who: string, X: any, after_row: any)
    if is_open then
        close("they talk")
    end
    speaking = { who = who, X = X, after_row = after_row }
    speak_done = false
    person = who
    if Display.custom() then
        local title = if cuffed[who] then "In cuffs" elseif drivers[who] then "Talk to the driver" else "Talk to them"
        local fallback = if drivers[who] or motorists[who] then "Driver" else "Person"
        if Display.talk_open(who, {}, 1, title, fallback) then
            kit_list = true
            is_open = true
            shown = {}
        end
    else
        prime()
    end
    list_state(true)
    -- An exchange that does something (an action, a ticket, or the talk ending:
    -- they run, fight or are done) does it at once and its lines go on over it
    -- (user 2026-12-12: waiting for the voice lines made every action slow).
    -- Only a question waits for its answer before the list comes back.
    if after_row ~= nil or X.act ~= nil or X.ends then
        Subtitles.say(X.lines, nil)
        speak_done = true
    else
        Subtitles.say(X.lines, function()
            speak_done = true
        end)
    end
end

-- The row an exchange's action is (convo.luau's X.act): done as if picked.
local function act_row(key: string, scene: boolean?): any
    local t = Convo.TOPICS[key]
    return { key = key, words = if t ~= nil then t.row else key, label = LABELS[1], scene = if scene then true else nil }
end

-- The exchange has been said: its action, or the list again (or, when they
-- ran or fought, the talk is over).
local function spoken(sp: any)
    local who, X = sp.who, sp.X
    if X.ends then
        log("the talk ends: " .. (if X.resist == "fight" then "they fight" elseif X.resist == "flee" then "they run" else "they're done talking"))
        close("the talk ended")
        list_state(false)
        person = nil
        reopen_in = -1
        if X.resist ~= nil then
            vise.events.emit("police.resist_now", { person = to_hex(who), how = X.resist })
        end
        return
    end
    highlight = 0 -- what follows from their answer is at the top
    local row = sp.after_row
    if row == nil and X.act ~= nil then
        row = act_row(X.act, X.scene)
    end
    if row ~= nil then
        if not is_open then
            list_state(false) -- the classic look: the action's own screens come next
        end
        park_next = PARK_KEYS[row.key] == true or row.scene == true
        choose_row(row)
        park_next = false
        if not is_open and person == nil then
            list_state(false)
        end
        return
    end
    close("said", true)
    want_open = who
end

local function on_person(p: any): string?
    if type(p) == "table" and type(p.person) == "string" then
        return from_hex(p.person)
    end
    return nil
end

vise.events.on("police.talk_here", function(_p: any) end)
vise.events.on("police.talk", function(p: any)
    want_open = on_person(p)
end)
vise.events.on("police.let_go", function(p: any)
    local who = on_person(p)
    if who ~= nil then
        cuffed[who] = nil
        drivers[who] = nil
        motorists[who] = nil
        custom[who] = nil
        scene_rows[who] = nil
        person_fines[who] = nil
        extra_fines[who] = nil
        speeding_by_driver[who] = nil
    end
    if who ~= nil and who == person then
        want_open = nil
        reopen_in = -1
        person = nil
        speaking = nil
        close("they were let go")
        list_state(false)
    end
end)
-- In-mod only (none of VISE's 64 subscriptions): a driver you walk up to
-- speaks first (police_traffic), a call's people and their roles (scene.luau),
-- and a callout's own topics for someone (Convo.profile).
local on_local = vise.events.on_local or vise.events.on
-- What a driver can be ticketed for besides the usual (the plate reader's hit: no
-- insurance, an expired registration): first on their Give a ticket list.
on_local("police.fines_add", function(p: any)
    if type(p) ~= "table" or type(p.person) ~= "string" or type(p.fines) ~= "table" then
        return
    end
    local list = {}
    for _, f in p.fines do
        if type(f) == "table" and type(f[1]) == "string" and type(f[2]) == "number" then
            table.insert(list, f)
        end
    end
    if #list == 0 then
        extra_fines[from_hex(p.person)] = nil -- (an empty list: the usual rows again)
        return
    end
    for _, f in TRAFFIC_OFFENCES do
        if #list < #LABELS then
            table.insert(list, f)
        end
    end
    extra_fines[from_hex(p.person)] = fine_rows(list)
end)
on_local("police.speak", function(p: any)
    local who = on_person(p)
    if who == nil or not vise.native.handle_valid(who) or not Util.can_speak(call, who) then
        return
    end
    if p.what == "window" then
        local X = Convo.window(who)
        if X ~= nil and #X.lines > 0 then
            Subtitles.say(X.lines, nil)
        end
    elseif p.what == "gunpoint" then
        local X = Convo.gunpoint(who, p.armed == true)
        if X ~= nil and #X.lines > 0 then
            Subtitles.say(X.lines, nil)
        end
    end
end)
-- The classic look: what the checks find is kept for the game's list (the
-- kit looks keep it themselves, display.luau).
on_local("police.notify", function(p: any)
    if person ~= nil and not Display.custom() and type(p) == "table" and type(p.title) == "string" and type(p.body) == "string" then
        Display.note_result(person, p.title, p.body, if type(p.short) == "string" then p.short else nil)
    end
end)
on_local("police.call_person", function(p: any)
    local who = on_person(p)
    if who ~= nil and type(p.role) == "string" then
        Convo.role(who, if p.on == false then nil else p.role)
    end
end)
on_local("police.convo_profile", function(p: any)
    local who = on_person(p)
    if who ~= nil then
        Convo.profile(who, if p.clear == true then nil else p)
    end
end)
vise.events.on("police.driver", function(p: any)
    local who = on_person(p)
    if who ~= nil then
        drivers[who] = if type(p) == "table" and p.on == true then true else nil
        local evidence = if type(p) == "table" then p.speeding else nil
        speeding_by_driver[who] = if drivers[who] and type(evidence) == "table"
            and type(evidence.amount) == "number" and type(evidence.evidence) == "string" then evidence else nil
        if drivers[who] then
            motorists[who] = true
        elseif who == person and not is_open and reopen_in ~= -1 then
            -- Out of the seat (a car search has them step out first): the
            -- driver's list doesn't come back; Interact opens theirs on foot.
            reopen_in = -1
            person = nil
        end
    end
end)
vise.events.on("police.rows", function(p: any)
    local who = on_person(p)
    if who == nil then
        return
    end
    local rows = nil
    if type(p.rows) == "table" and #p.rows > 0 then
        rows = {}
        for i, row in p.rows do
            if i <= #LABELS and type(row) == "table" and type(row.key) == "string" and type(row.words) == "string" then
                if p.by ~= "scene" then
                    table.insert(rows, { key = row.key, words = row.words, label = LABELS[i], custom = true })
                elseif row.std == true then
                    table.insert(rows, { key = row.key, words = row.words, label = LABELS[i] })
                else
                    table.insert(rows, { key = row.key, words = row.words, label = LABELS[i], scene = true })
                end
            end
        end
    end
    custom[who] = rows
    if p.by == "scene" and rows ~= nil then
        scene_rows[who] = true
        person_fines[who] = if type(p.fines) == "table" and #p.fines > 0 then fine_rows(p.fines) else nil
    else
        scene_rows[who] = nil
        person_fines[who] = nil
    end
    if who == person and rows ~= nil and p.by == "scene" then
        -- A scene's rows changed for the one we talk to (a clue found, an
        -- answer given): an open list comes back with the new rows, and an
        -- answer still to be read keeps its reopen.
        if is_open then
            close("their rows changed")
            reopen_in = LIST_GAP
        end
        return
    end
    if who == person then
        -- Their list changed: an open one goes (its rows are old), and it
        -- doesn't come back by itself.
        if is_open then
            close("their rows changed")
        end
        highlight = 0
        reopen_in = -1
        person = nil
    end
end)
vise.events.on("police.talk_hold", function(p: any)
    local who = on_person(p)
    if who ~= nil and who == person and not is_open then
        reopen_in = -1
        person = nil
    end
end)
vise.events.on("police.hold", function(p: any)
    local who = on_person(p)
    if who ~= nil then
        cuffed[who] = true
    end
end)
vise.events.on("police.unhold", function(p: any)
    local who = on_person(p)
    if who ~= nil then
        cuffed[who] = nil
    end
end)
local hint_up = false -- police_duty's answer: a hint box is up
local held_logged = false
on_local("police.hint_state", function(p: any)
    hint_up = type(p) == "table" and p.up == true
end)
-- police.computer_state {open}: the police computer (in-mod: no VISE subscription)
local computer_up = false
local on_computer = vise.events.on_local or vise.events.on
on_computer("police.computer_state", function(p: any)
    computer_up = type(p) == "table" and p.open == true
end)
on_local("police.hint_closed", function(_p: any)
    if reopen_in == -2 and person ~= nil then
        reopen_in = REOPEN_WAIT
    end
end)

-- police.talk_away {why}: the radio (F5) wants the screen: the list closes as with B
-- and stays shut until Interact. Not while they're saying something (it comes after).
on_local("police.talk_away", function(p: any)
    if is_open and speaking == nil then
        close(if type(p) == "table" and type(p.why) == "string" then p.why else "another screen")
        fines = false
        reopen_in = -1
    end
end)

-- B: the list closes; in the offence list, back to the talk list on Give a ticket.
local function step_back()
    local on_more = false
    for _, r in shown do
        on_more = on_more or r.key == "c_talk"
    end
    close("B", on_more and person ~= nil)
    if on_more and person ~= nil then
        Convo.pick(person, "c_talk", convo_ctx(person))
        highlight = 0
        reopen_in = LIST_GAP
        return
    end
    if fines then
        fines = false
        highlight = if person ~= nil then row_index(person, "ticket") else 0
        reopen_in = LIST_GAP
    end
end

local first = true
vise.on_tick(function()
    if first then
        -- Natives aren't available while loading. Words a reload left behind
        -- go back, and so does a list it left open.
        first = false
        labels_set = true
        give_labels_back()
        if vise.storage.get("notice") == true then
            call("HUD::BUSYSPINNER_OFF", "->") -- a status text line an older version of this file left up
            vise.storage.remove("notice")
        end
        log("loaded: Interact on a stopped person opens the talk list")
        vise.events.emit("police.ask_stopped", {}) -- who is cuffed already?
    end
    if is_open and person ~= nil and not Util.can_speak(call, person) then
        close("person can no longer speak")
        person, reopen_in = nil, -1
    end
    if speaking ~= nil then
        -- An exchange being said: the list is away. Skip a line (A, D-pad
        -- right, Enter, Right) or the rest (B, D-pad left, Backspace, Left).
        local sp = speaking
        if not vise.native.handle_valid(sp.who) or not Util.can_speak(call, sp.who) then
            speaking = nil
            Subtitles.cut()
            close("the person is gone")
            list_state(false)
            person = nil
            return
        end
        if speak_done then
            speaking = nil
            speak_done = false
            spoken(sp)
            return
        end
        Util.hold_back(call, Util.LIST_BLOCK)
        if kit_list then
            local what = Display.talk_take()
            if what == "skip" then
                Subtitles.skip()
            elseif what == "skip_all" or what == "back" then
                Subtitles.skip_batch()
            end
        else
            local pressed = presses()
            if pressed[ACCEPT] or pressed[RIGHT] then
                Subtitles.skip()
            elseif pressed[CANCEL] or pressed[LEFT] then
                Subtitles.skip_batch()
            end
        end
        return
    end
    if computer_up and reopen_in > 0 then
        reopen_in += 1 -- the police computer is open: the list opens again once it closes
    end
    -- A check's result being read out (the licence, a breath reading, an ID):
    -- the list waits until it's been said, so it doesn't cover it (live
    -- 2026-12-12: the list was back at once and the reading went unseen).
    if reopen_in > 0 and Display.custom() and Subtitles.busy() and reopen_held < HOLD_MAX then
        reopen_in += 1
        reopen_held += 1
    end
    if reopen_in > 0 then
        reopen_in -= 1
        if reopen_in == 0 then
            if reopen_held > 0 then
                log(string.format("the list waited %d ticks for a result to be read", reopen_held))
            end
            reopen_held = 0
            reopen_in = -1
            if person ~= nil then
                want_open = person
            end
        end
    end
    if reopen_in <= 0 then
        reopen_held = 0
    end
    if want_open ~= nil then
        -- Not over a hint box: its A would also choose a row (live, 2026-12-09).
        hint_up = false
        vise.events.emit("police.hint_ask", {})
        if not hint_up then
            local who = want_open
            want_open = nil
            held_logged = false
            open(who)
            if not is_open and speaking == nil then
                list_state(false) -- it didn't open (they're gone, or no rows could be made)
            end
        elseif not held_logged then
            held_logged = true
            log("the list waits for the hint box to close")
        end
    end
    if not is_open then
        return
    end
    if person == nil or not vise.native.handle_valid(person) then
        person = nil
        close("the person is gone")
        return
    end
    Util.hold_back(call, Util.LIST_BLOCK) -- the game's jobs on D-pad up/down, A and B
    if kit_list then
        -- viDuty's own screen: the kit moved the highlight; a choice or B comes from it.
        local what, idx = Display.talk_take()
        if what == "pick" and idx ~= nil and shown[idx] ~= nil then
            highlight = idx - 1
            choose(shown[idx])
        elseif what == "back" then
            step_back()
        end
        return
    end
    local pressed = presses()
    if pressed[UP] then
        highlight = (highlight - 1) % #shown -- the game's highlight wraps too
        sync_in = SYNC_WAIT
    elseif pressed[DOWN] then
        highlight = (highlight + 1) % #shown
        sync_in = SYNC_WAIT
    end
    if moving then
        sync_in = SYNC_WAIT -- a held d-pad may repeat in the game: in step again once it's let go
    end
    if pressed[ACCEPT] or pressed[RIGHT] then
        choose(shown[highlight + 1])
    elseif pressed[CANCEL] or pressed[LEFT] then
        step_back()
    end
    if is_open and sync_in > 0 then
        sync_in -= 1
        if sync_in == 0 then
            sync_in = -1
            call("HUD::_SET_ENTITY_LIST_MENU_HIGHLIGHT", "i32->", highlight)
        end
    end
end)
end
