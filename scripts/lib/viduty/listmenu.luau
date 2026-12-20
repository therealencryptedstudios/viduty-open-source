-- viDuty: one of our own lists on the game's list menu (require("viduty/listmenu");
-- ListMenu.new(ctx)), as lib/viduty/talk.luau drives it for the talk list:
-- the radio menu (lib/viduty/backup.luau) is built on this.
--
-- Rows: { key, words, off?, ... }: `off` rows are greyed; A on one still
-- comes back from tick() (the caller says why it can't be used). Words must
-- come from a fixed set: VISE keeps every distinct text it was given.

local Util = require("viduty/util")
local ListMenu = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
export type Row = { key: string, words: string, off: boolean?, [string]: any }

local MAX_ROWS = 12
-- Labels the game has: talk.luau's eight (found by tools\list_probe.luau and
-- the runtime text dump), and four more from VISE's own list_menu_helpers.
local LABEL_NAMES = { "INTERACT_TALK", "INTERACT_SIT", "INTERACT_READ", "INTERACT_DEFUSE", "INTERACT_HELP",
	"INTERACT_DRINK", "INTERACT_SEARCH", "INTERACT_INSPECT", "INTERACT_THREATEN", "INTERACT_INTIMIDATE",
	"INTERACT_LOOT", "INTERACT_ROB" }
local PLAYER_CONTROL = 0
local FIRST_REPEAT_MS = 320
local REPEAT_MS = 115

function ListMenu.new(ctx: { call: Call, log: (string) -> (), vise: any, by: string })
	local call, log, vise = ctx.call, ctx.log, ctx.vise
	local UP = vise.joaat("INPUT_GAME_MENU_UP")
	local DOWN = vise.joaat("INPUT_GAME_MENU_DOWN")
	local ACCEPT = vise.joaat("INPUT_GAME_MENU_ACCEPT")
	local CANCEL = vise.joaat("INPUT_GAME_MENU_CANCEL")
	local CONTROLS = { UP, DOWN, ACCEPT, CANCEL }
	-- The keyboard keys for each control, read through VISE too: a VISE that
	-- counts presses between ticks reports a tap that started and ended
	-- between two of them, which the game control (read once a tick) misses.
	local KEYS: { [number]: string } = { [UP] = "UP", [DOWN] = "DOWN", [ACCEPT] = "ENTER", [CANCEL] = "BACKSPACE" }
	local PAD: { [number]: string } = { [UP] = "DPAD_UP", [DOWN] = "DPAD_DOWN", [ACCEPT] = "A", [CANCEL] = "B" }
	local PAD_ALIASES: { [number]: { number } } = {
		[UP] = { 0x0DC15ADD, 0x6319DB71 }, [DOWN] = { 0xB1DA5574, 0x05CA7C52 },
		[ACCEPT] = { 0x37933367, 0xC7B5340A }, [CANCEL] = { 0x22A3B800, 0x156F7119 },
	}
	local labels: { number } = {}
	for i, name in LABEL_NAMES do
		labels[i] = vise.joaat(name)
	end

	local rows: { Row } = {}
	local is_open = false
	local highlight = 0 -- 0-based, as the game counts
	local labels_set = false
	local was_down: { [number]: boolean } = {}
	local repeat_at: { [number]: number } = {}
	local ticks = 0
	local m = {}

	local function scan(action: number): (boolean, boolean)
		local input = vise.input
		local connected = input and input.pad_connected and input.pad_connected() == true
		local down, tap = false, false
		if connected then
			down = input.pad_is_down(PAD[action]) == true
			tap = input.pad_just_pressed(PAD[action]) == true
		else
			local ok, active = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, action)
			down = ok and active == true
			local read, pressed = call("PAD::IS_CONTROL_JUST_PRESSED", "i32,u32->b", PLAYER_CONTROL, action)
			tap = read and pressed == true
			if not down then
				for _, alias in PAD_ALIASES[action] do
					local held, value = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", PLAYER_CONTROL, alias)
					if held and value == true then
						down = true
						break
					end
				end
			end
		end
		if input then
			down = down or input.is_down(KEYS[action]) == true
			tap = tap or input.just_pressed(KEYS[action]) == true
		end
		return down, tap
	end

	local function move(from: number, direction: number): number
		for offset = 1, #rows do
			local index = (from + offset * direction) % #rows
			if rows[index + 1].off ~= true then return index end
		end
		return from
	end

	local function show_highlight()
		call("HUD::_SET_ENTITY_LIST_MENU_HIGHLIGHT", "i32->", highlight)
	end

	local function words_buffer(text: string): buffer
		local b = buffer.create(#text + 1) -- zero-filled: ends with the NUL
		buffer.writestring(b, 0, text)
		return b
	end

	local function give_labels_back()
		if labels_set then
			for _, label in labels do
				call("VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
			end
			labels_set = false
		end
	end

	-- After a load: words and a list an earlier load of this file left behind.
	function m.reset()
		labels_set = true
		give_labels_back()
	end

	function m.is_open(): boolean
		return is_open
	end

	-- The highlighted row, counted from 1.
	function m.row(): number
		return highlight + 1
	end

	function m.close(why: string)
		if is_open then
			call("HUD::_CLOSE_LIST_MENU", "->")
			is_open = false
			log("list closed (" .. why .. ")")
			vise.events.emit("police.list", { open = false, by = ctx.by })
		end
		give_labels_back()
	end

	-- Shows `new_rows` with row `first` (from 1) highlighted. false: the game
	-- couldn't make it (nothing is left on screen).
	function m.open(new_rows: { Row }, first: number?): boolean
		if is_open then
			m.close("opening again")
		end
		if #new_rows == 0 or #new_rows > MAX_ROWS then
			log(string.format("a list of %d rows can't be shown", #new_rows))
			return false
		end
		labels_set = true
		call("TASK::_TASK_CLEAR_LIST_MENU_ITEMS", "->")
		local made = 0
		for i, row in new_rows do
			local ok_set, set = call("VISE::_SET_TEXT_LABEL", "u32,buf->b", labels[i], words_buffer(row.words))
			local ok_t, text = call("HUD::_CREATE_LOCALIZED_TEXT", "i32,u32,u64->u64", 0, labels[i], 0)
			if ok_set and set and ok_t and text ~= nil and text ~= "0x0000000000000000"
				and call("HUD::_INSERT_LIST_MENU_ITEM", "u64,b,b,b,i32->", text, true, row.off ~= true, true, -1) then
				made += 1
			end
		end
		if made < #new_rows then
			log(string.format("only %d of %d rows could be made; no list", made, #new_rows))
			call("TASK::_TASK_CLEAR_LIST_MENU_ITEMS", "->")
			give_labels_back()
			return false
		end
		rows = new_rows
		highlight = math.clamp((first or 1) - 1, 0, #rows - 1)
		if rows[highlight + 1].off == true then highlight = move(highlight, 1) end
		if not call("HUD::_OPEN_LIST_MENU_AT_COORDS", "v3,f32,i32->", 0.0, 0.0, 0.0, 0.0, 0) then
			give_labels_back()
			return false
		end
		is_open = true
		show_highlight()
		for _, action in CONTROLS do
			local down, tap = scan(action)
			was_down[action] = down or tap
			repeat_at[action] = nil
		end
		vise.events.emit("police.list", { open = true, by = ctx.by })
		local greyed = 0
		for _, row in new_rows do
			if row.off then
				greyed += 1
			end
		end
		log(string.format("list open: %d rows (%d greyed), %s highlighted", #new_rows, greyed, new_rows[highlight + 1].words))
		return true
	end

	-- Every tick while it may be open. Returns "pick" and the row A was
	-- pressed on (a greyed one too), "cancel" for B, else nil. The caller
	-- closes the list (or leaves it up).
	function m.tick(): (string?, Row?)
		if not is_open then
			return nil, nil
		end
		if vise.input and vise.input.external_menu_open and vise.input.external_menu_open() then
			return "cancel", nil
		end
		Util.hold_back(call, Util.LIST_BLOCK)
		ticks += 1
		local stats = if vise.stats then vise.stats() else nil
		local now = if stats and type(stats.uptime_ms) == "number" then stats.uptime_ms else ticks * 33
		local pressed: { [number]: boolean } = {}
		for _, action in CONTROLS do
			local down, tap = scan(action)
			local edge = (down or tap) and not was_down[action]
			was_down[action] = down or tap
			pressed[action] = edge
			if action == UP or action == DOWN then
				if not down then
					repeat_at[action] = nil
				elseif edge then
					repeat_at[action] = now + FIRST_REPEAT_MS
				elseif repeat_at[action] and now >= repeat_at[action] then
					pressed[action] = true
					repeat_at[action] = now + REPEAT_MS
				end
			end
		end
		if pressed[UP] then
			highlight = move(highlight, -1)
		elseif pressed[DOWN] then
			highlight = move(highlight, 1)
		end
		show_highlight()
		if pressed[ACCEPT] then
			return "pick", rows[highlight + 1]
		elseif pressed[CANCEL] then
			return "cancel", nil
		end
		return nil, nil
	end

	return m
end

return ListMenu
