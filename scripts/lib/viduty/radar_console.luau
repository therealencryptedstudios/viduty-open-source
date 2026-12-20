-- Patrol-car radar controls. Practice sources only feed the dashboard.
local UIKit = require("viduty/uikit")
local Console = {}

local SOURCE_NAMES = { "Game", "Manual", "Demo" }
local CHARACTER_SET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -.,/"
local MAX_HISTORY = 100
local MAX_FLAGS = 100
local PAGE_SIZE = 7
local STORAGE_KEY = "radar_console"
local MODES = { game = "Game", manual = "Manual", demo = "Demo" }
local DEFAULT_MANUAL = { target = 19, fast = 23, patrol = 15, front = "", frontModel = "", rear = "", rearModel = "" }

local function plate_key(value)
	return (string.upper(value):gsub("[ %-]", ""))
end

local function text(value, max)
	return string.sub((tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")), 1, max)
end

function Console.new(vise, settings, api)
	local stored = vise.storage.get(STORAGE_KEY)
	if type(stored) ~= "table" then stored = {} end
	local lists = {
		Game = if type(stored.flags) == "table" then stored.flags else {},
		Practice = if type(stored.practice_flags) == "table" then stored.practice_flags else {
			["9GRT118"] = { plate = "9GRT 118", reason = "Stolen" },
			["7AJA391"] = { plate = "7AJA 391", reason = "Expired tags" },
		},
	}
	local histories = { Game = {}, Practice = {} }
	local controls = {
		source = MODES[stored.source] or "Game",
		front = stored.front ~= false, same = stored.same == true, powered = stored.powered ~= false,
		reader = settings.reader_on ~= false and stored.reader ~= false,
		metric = if type(stored.metric) == "boolean" then stored.metric else settings.traffic_radar_metric == true,
		audio = stored.audio ~= false,
		brightness = math.clamp(tonumber(stored.brightness) or 100, 30, 100),
		size = math.round(math.clamp(tonumber(stored.size) or 100, 75, 135)),
		manual = if type(stored.manual) == "table" then table.clone(stored.manual) else table.clone(DEFAULT_MANUAL),
		locked = nil, sample = nil, cameraHolds = {},
	}
	local UI, editor, keyboard_page, root
	local screens = {}
	local chord_was = false -- L3 + R3 were both down last look

	local function bank()
		return if controls.source == "Game" then "Game" else "Practice"
	end

	local function message(value)
		vise.events.emit("police.line", { text = value })
	end

	local function save(live, practice)
		local ok, committed = pcall(vise.storage.set, STORAGE_KEY, {
			flags = live or lists.Game, practice_flags = practice or lists.Practice,
			reader = controls.reader, metric = controls.metric, audio = controls.audio, brightness = controls.brightness,
			size = controls.size,
			source = string.lower(controls.source), manual = controls.manual,
			front = controls.front, same = controls.same, powered = controls.powered,
		})
		if not ok or not committed then
			message("Radar settings could not be saved.")
			return false
		end
		return true
	end

	function controls.flag(plate)
		return lists[bank()][plate_key(plate)]
	end

	function controls.record(payload, time)
		local history = histories[bank()]
		table.insert(history, 1, {
			plate = payload.plate, model = payload.model or "Vehicle",
			camera = if payload.cam == "rear" then "Rear" else "Front", reason = payload.hit,
			time = time,
		})
		if #history > MAX_HISTORY then table.remove(history) end
	end

	function controls.listed()
		local count = 0
		for _ in lists[bank()] do count += 1 end
		return count
	end

	local function edit_flag(old, entry)
		local active = bank()
		local copy = table.clone(lists[active])
		local key = if entry then plate_key(entry.plate) else ""
		if entry then
			if key == "" or entry.plate:find("[^a-zA-Z0-9 %-]") then
				message("Enter a plate using letters, numbers, spaces or hyphens.")
				return false
			end
			if key ~= old and copy[key] then
				message("That plate is already on this hotlist.")
				return false
			end
			if old == nil and controls.listed() >= MAX_FLAGS then
				message("The radar hotlist is full.")
				return false
			end
		end
		if old then copy[old] = nil end
		if entry then copy[key] = entry end
		if not save(if active == "Game" then copy else nil, if active == "Practice" then copy else nil) then
			return false
		end
		lists[active] = copy
		if active == "Game" then api.rescan() else api.refresh_practice() end
		return true
	end

	local function focus(title, rows, opts)
		local screen = UI.menu(title, rows, opts)
		table.insert(screens, screen)
		UI.focus(screen)
		return screen
	end

	local function confirm(title, body, answer)
		table.insert(screens, UI.confirm(title, body, answer))
	end

	local function active_top()
		for i = #screens, 1, -1 do
			if UI.is_open(screens[i]) then return screens[i] end
			table.remove(screens, i)
		end
		return nil
	end

	function controls.close()
		if UI == nil then return end
		for i = #screens, 1, -1 do UI.unfocus(screens[i]) end
		table.clear(screens)
		root, keyboard_page, editor = nil, nil, nil
	end

	local function edit_text(title, value, limit, accept)
		local current = value
		local chars = string.split(CHARACTER_SET, "")
		local screen
		local function rows()
			return {
				UI.info("Text", current == "" and "(blank)" or current),
				UI.choice("Character", chars, 1, nil, { id = "character" }),
				UI.action("Add character", function()
					if #current < limit then current ..= screen:value("character") or "A" end
					screen:set_rows(rows())
				end),
				UI.action("Backspace", function()
					current = string.sub(current, 1, -2)
					screen:set_rows(rows())
				end),
				UI.action("Clear text", function() current = ""; screen:set_rows(rows()) end),
				UI.action("Use text", function() accept(current); UI.unfocus(screen) end),
			}
		end
		screen = focus(title, rows(), { footer = "Type on keyboard or select characters with the controller." })
		keyboard_page = screen
		editor = function(input)
			local changed = false
			for i = 1, 36 do
				local char = string.sub(CHARACTER_SET, i, i)
				if #current < limit and input.just_pressed(char) then
					current ..= char
					changed = true
				end
			end
			for _, pair in { {"SPACE", " "}, {0xBD, "-"}, {0xBE, "."}, {0xBC, ","}, {0xBF, "/"} } do
				if #current < limit and input.just_pressed(pair[1]) then current ..= pair[2]; changed = true end
			end
			if input.just_pressed("DELETE") then current = string.sub(current, 1, -2); changed = true end
			if changed then screen:set_rows(rows()) end
		end
	end

	local function flag_editor(entry, old, on_saved)
		local original = entry or {}
		local plate, reason = original.plate or "", original.reason or ""
		local screen
		local function camera_fill(channel)
			local p = controls.cameraHolds[channel] or api.camera(channel)
			if p then plate = p.plate; screen:set_rows(screen.make_rows()) end
		end
		local function rows()
			return {
				UI.action("Registration", function()
					edit_text("Registration", plate, 12, function(v) plate = v; screen:set_rows(rows()) end)
				end, { badge = plate }),
				UI.action("Reason", function()
					edit_text("Reason", reason, 22, function(v) reason = v; screen:set_rows(rows()) end)
				end, { badge = reason }),
				UI.action("Copy front plate", function() camera_fill("front") end),
				UI.action("Copy rear plate", function() camera_fill("rear") end),
				UI.action("Reset fields", function() plate, reason = original.plate or "", original.reason or ""; screen:set_rows(rows()) end),
				UI.action("Save flag", function()
					local why = text(reason, 22)
					if edit_flag(old, { plate = text(plate, 12), reason = if why == "" then "Flagged" else why }) then
						UI.unfocus(screen)
						if on_saved then on_saved() end
					end
				end),
				UI.action("Cancel", function() UI.unfocus(screen) end),
			}
		end
		screen = focus(if old then "Edit hotlist flag" else "Add hotlist flag", rows())
		screen.make_rows = rows
	end

	local open_history, open_hotlist
	local function read_detail(records, index)
		local screen
		local function rows()
			local r = records[index]
			local flag = controls.flag(r.plate)
			return {
				UI.info(r.plate, r.model),
				UI.info(r.camera .. " camera", r.time .. " / " .. (r.reason or "Clear")),
				UI.info("Current hotlist", if flag then flag.reason else "No match"),
				UI.action("Previous read", function() index -= 1; screen:set_rows(rows()) end, { disabled = index <= 1 }),
				UI.action("Next read", function() index += 1; screen:set_rows(rows()) end, { disabled = index >= #records }),
				UI.action(if flag then "Edit flag" else "Flag plate", function()
					flag_editor(flag or {plate = r.plate}, if flag then plate_key(r.plate) else nil, function() screen:set_rows(rows()) end)
				end),
			}
		end
		screen = focus("Plate read", rows())
	end

	open_history = function(hits_only)
		local screen, page = nil, 1
		local function rows()
			local records = {}
			for _, r in histories[bank()] do
				if not hits_only or r.reason then table.insert(records, r) end
			end
			local pages = math.max(1, math.ceil(#records / PAGE_SIZE))
			page = math.clamp(page, 1, pages)
			local start = (page - 1) * PAGE_SIZE + 1
			local r = { UI.info(if hits_only then "Hits only" else "Latest 100 reads", string.format("Page %d / %d", page, pages)) }
			if #records == 0 then table.insert(r, UI.info("No matching reads")) end
			for i = start, math.min(start + PAGE_SIZE - 1, #records) do
				local read = records[i]
				table.insert(r, UI.action(read.camera .. "  " .. read.plate, function() read_detail(records, i) end,
					{ badge = read.reason or "Clear" }))
			end
			table.insert(r, UI.action("Previous page", function() page -= 1; screen:set_rows(rows()) end, { disabled = page <= 1 }))
			table.insert(r, UI.action("Next page", function() page += 1; screen:set_rows(rows()) end, { disabled = page >= pages }))
			table.insert(r, UI.action(if hits_only then "All reads" else "Hits only", function()
				hits_only = not hits_only; page = 1; screen:set_rows(rows())
			end))
			table.insert(r, UI.action("Clear history and tallies", function()
				confirm("Clear radar history?", "All reads and hits in this history will be cleared.", function(ok)
					if ok and UI.is_open(screen) then
						table.clear(histories[bank()])
						api.clear_history()
						screen:set_rows(rows())
					end
				end)
			end, { disabled = #histories[bank()] == 0 }))
			return r
		end
		screen = focus("Plate history", rows())
	end

	open_hotlist = function()
		local screen, page = nil, 1
		local function rows()
			local entries = {}
			for key in lists[bank()] do table.insert(entries, key) end
			table.sort(entries)
			local pages = math.max(1, math.ceil(#entries / PAGE_SIZE))
			page = math.clamp(page, 1, pages)
			local start = (page - 1) * PAGE_SIZE + 1
			local function refresh() screen:set_rows(rows()) end
			local r = { UI.info(bank() .. " hotlist", string.format("%d listed / Page %d of %d", #entries, page, pages)) }
			for i = start, math.min(start + PAGE_SIZE - 1, #entries) do
				local key = entries[i]
				local flag = lists[bank()][key]
				table.insert(r, UI.action(flag.plate, function()
					local flag_page
					flag_page = focus(flag.plate, {
						UI.info("Reason", flag.reason),
						UI.action("Edit flag", function()
							flag_editor(flag, key, function() UI.unfocus(flag_page); refresh() end)
						end),
						UI.action("Remove flag", function()
							confirm("Remove " .. flag.plate .. "?", "This clears its custom alert.", function(ok)
								if ok and UI.is_open(flag_page) and edit_flag(key, nil) then
									UI.unfocus(flag_page); refresh()
								end
							end)
						end),
					})
				end, { badge = flag.reason }))
			end
			table.insert(r, UI.action("Add plate", function() flag_editor(nil, nil, refresh) end))
			table.insert(r, UI.action("Previous page", function() page -= 1; refresh() end, { disabled = page <= 1 }))
			table.insert(r, UI.action("Next page", function() page += 1; refresh() end, { disabled = page >= pages }))
			table.insert(r, UI.action("Read history", function() open_history(false) end))
			return r
		end
		screen = focus("Plate hotlist", rows())
	end

	local function shortcuts()
		focus("Radar shortcuts", {
			UI.info("Open or close controls", "F9 / L3 + R3"),
			UI.info("Antenna / Direction / Lock", "A / D / L or Space"),
			UI.info("Hold front / rear camera", "F / G"),
			UI.info("Plate reader / History / Hotlist", "R / H / B"),
			UI.info("Setup / Audio / Units / Power", "S / M / U / P"),
			UI.info("Controller navigation", "D-pad, A to select, B to go back"),
		})
	end

	local function setup()
		local draft = table.clone(controls)
		draft.manual = table.clone(controls.manual)
		local parent
		local function apply()
			local manual = draft.manual
			if draft.source == "Manual" and manual.fast < manual.target then
				message("Fast speed must equal or exceed target speed.")
				return false
			end
			if draft.source == "Manual" and (manual.front:find("[^A-Z0-9 %-]") or manual.rear:find("[^A-Z0-9 %-]")) then
				message("Manual plates accept letters, numbers, spaces and hyphens.")
				return false
			end
			local changed_source = controls.source ~= draft.source
			for _, k in { "source", "manual", "metric", "reader", "audio", "brightness", "size" } do controls[k] = draft[k] end
			if changed_source then controls.locked = nil end
			if changed_source or controls.source == "Manual" or not controls.reader then
				table.clear(controls.cameraHolds)
				api.clear_cameras()
			end
			save()
			api.refresh_practice()
			return true
		end
		local function manual_page()
			draft.source = "Manual"
			parent:set_value("source", "Manual")
			local screen
			local function rows()
				local factor = if draft.metric then 3.6 else 2.236936292
				local out = {}
				for _, item in {{"target", "Target"}, {"fast", "Fast"}, {"patrol", "Patrol"}} do
					table.insert(out, UI.slider(item[2] .. (if draft.metric then " KM/H" else " MPH"),
						{ min = 0, max = if draft.metric then 320 else 200, step = 1, value = math.round(draft.manual[item[1]] * factor) },
						function(value) draft.manual[item[1]] = value / factor end))
				end
				for _, item in { {"front", "Front plate"}, {"frontModel", "Front vehicle"}, {"rear", "Rear plate"}, {"rearModel", "Rear vehicle"} } do
					table.insert(out, UI.action(item[2], function()
						edit_text(item[2], draft.manual[item[1]], if item[1]:find("Model") then 26 else 12, function(v)
							draft.manual[item[1]] = v; screen:set_rows(rows())
						end)
					end, { badge = draft.manual[item[1]] }))
				end
				table.insert(out, UI.action("Switch units", function()
					draft.metric = not draft.metric
					parent:set_value("units", if draft.metric then "KM/H" else "MPH")
					screen:set_rows(rows())
				end))
				table.insert(out, UI.action("Reset manual data", function() draft.manual = table.clone(controls.manual); screen:set_rows(rows()) end))
				table.insert(out, UI.action("Apply", function()
					if apply() then UI.unfocus(screen); UI.unfocus(parent) end
				end))
				return out
			end
			screen = focus("Manual radar data", rows())
		end
		parent = focus("Radar setup", {
			UI.choice("Data source", SOURCE_NAMES, table.find(SOURCE_NAMES, draft.source), function(value) draft.source = value end, { id = "source" }),
			UI.choice("Speed units", {"MPH", "KM/H"}, if draft.metric then 2 else 1, function(value) draft.metric = value == "KM/H" end, { id = "units" }),
			UI.toggle("Plate reader", draft.reader, function(value) draft.reader = value end, { disabled = settings.reader_on == false }),
			UI.slider("Brightness", { min = 30, max = 100, step = 5, value = draft.brightness, format = "%d%%" },
				function(value) draft.brightness = value end),
			UI.slider("Radar size", { min = 75, max = 135, step = 5, value = draft.size, format = "%d%%" },
				function(value) draft.size = value end),
			UI.toggle("Audio", draft.audio, function(value) draft.audio = value end),
			UI.action("Edit manual data", manual_page),
			UI.action("Shortcuts", shortcuts),
			UI.action("Apply", function() if apply() then UI.unfocus(parent) end end),
			UI.action("Cancel", function() UI.unfocus(parent) end),
		})
	end

	local function command(name)
		if name == "power" then
			controls.powered = not controls.powered
			controls.locked = nil
			table.clear(controls.cameraHolds)
			api.clear_cameras()
		elseif name == "antenna" then
			controls.front = not controls.front
			controls.sample = nil
		elseif name == "direction" then
			controls.same = not controls.same
			controls.sample = nil
		elseif name == "lock" then
			if controls.locked ~= nil then
				controls.locked = nil
			elseif controls.sample ~= nil then
				controls.locked = controls.sample.speed
				if controls.audio then vise.events.emit("police.radio", { tone = "reader_hit" }) end
			else
				message("No target speed to lock.")
			end
		elseif name == "audio" then
			controls.audio = not controls.audio; save()
		elseif name == "units" then
			controls.metric = not controls.metric; save()
		elseif name == "reader" and settings.reader_on ~= false then
			controls.reader = not controls.reader
			api.clear_cameras()
			table.clear(controls.cameraHolds)
			save()
		elseif name == "front" or name == "rear" then
			if controls.cameraHolds[name] then
				controls.cameraHolds[name] = nil
			else
				controls.cameraHolds[name] = api.camera(name)
				if not controls.cameraHolds[name] then message("No " .. name .. " plate to hold.") end
			end
		elseif name == "history" then open_history(false); return
		elseif name == "hits" then open_history(true); return
		elseif name == "hotlist" then open_hotlist(); return
		elseif name == "setup" then setup(); return
		end
		if name == "power" or name == "antenna" or name == "direction" then save() end
		api.update(name)
	end

	local function open_root()
		local screen
		local function rows()
			local function control(label, name, badge, disabled)
				return UI.action(label, function() command(name); screen:set_rows(rows()) end, { badge = badge, disabled = disabled })
			end
			local powered = controls.powered
			local radar_off = not powered or settings.traffic_radar == false
			return {
				control("Power", "power", if powered then "On" else "Off"),
				control("Antenna", "antenna", if controls.front then "Front" else "Rear", radar_off),
				control("Direction", "direction", if controls.same then "Same" else "Opposite", radar_off),
				control(if controls.locked then "Unlock speed" else "Lock speed", "lock", nil, radar_off),
				control("Audio", "audio", if controls.audio then "On" else "Muted"),
				control("Hold front camera", "front", if controls.cameraHolds.front then "Held" else "", not powered or not controls.reader),
				control("Hold rear camera", "rear", if controls.cameraHolds.rear then "Held" else "", not powered or not controls.reader),
				control("Plate reader", "reader", if controls.reader then "On" else "Off", settings.reader_on == false),
				control("Read history", "history"),
				control("Hits only", "hits"),
				control("Hotlist", "hotlist", tostring(controls.listed())),
				control("Setup", "setup", controls.source),
			}
		end
		screen = focus("ViDuty Radar", rows(), { footer = "F9 / L3 + R3 to close" })
		screen.refresh = function() screen:set_rows(rows()) end
		root = screen
	end

	local KEYS = { {"A","antenna"}, {"D","direction"}, {"L","lock"}, {"SPACE","lock"}, {"F","front"}, {"G","rear"},
		{"R","reader"}, {"H","history"}, {"B","hotlist"}, {"S","setup"}, {"M","audio"}, {"U","units"}, {"P","power"} }

	function controls.input(ready, can_open)
		local input = vise.input
		if input == nil then return end
		local top = if UI then active_top() else nil
		if not ready or (input.external_menu_open and input.external_menu_open()) then
			if top then controls.close() end
			return
		end
		-- L3 + R3: VISE's own pad read (XInput) or, when that sees nothing (a DualSense), the game's
		local chord = input.pad_is_down("LS") and input.pad_is_down("RS")
		if not chord and api.sticks ~= nil then chord = api.sticks() end
		local toggle = input.just_pressed("F9") or (chord and not chord_was)
		chord_was = chord
		if toggle then
			if top then controls.close(); return end
			if not can_open() then return end
			UI = UIKit.load(vise.log)
			if UI and not UI.busy() then open_root() end
			return
		end
		if top == nil then return end
		if not can_open() then controls.close(); return end
		api.block_controls()
		if top == keyboard_page and editor then
			editor(input)
		elseif top == root then
			for _, pair in KEYS do
				local key, name = pair[1], pair[2]
				if input.just_pressed(key) then
					local radar_key = name == "antenna" or name == "direction" or name == "lock"
					local camera_key = name == "front" or name == "rear"
					if (not radar_key or controls.powered and settings.traffic_radar ~= false)
						and (not camera_key or controls.powered and controls.reader) then
						command(name); root.refresh()
					end
					break
				end
			end
		end
	end

	return controls
end

return Console
