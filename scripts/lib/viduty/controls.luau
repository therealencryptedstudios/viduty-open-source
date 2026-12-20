local Controls = {}

local modes = { "auto", "xbox", "playstation", "keyboard" }
local labels = { auto = "Auto", xbox = "Xbox", playstation = "PlayStation", keyboard = "Keyboard / Mouse" }
local mode = "auto"
local storage = nil

function Controls.load(store)
	storage = store
	local saved = store.get("control_mode")
	mode = if type(saved) == "string" and labels[saved] then saved else "auto"
end

function Controls.label()
	return labels[mode]
end

function Controls.cycle()
	mode = modes[(table.find(modes, mode) or 1) % #modes + 1]
	if storage then storage.set("control_mode", mode) end
	return labels[mode]
end

function Controls.pad(detected)
	if mode == "auto" then return detected end
	return mode ~= "keyboard"
end

local ps = { btn_a = "Cross", btn_b = "Circle", btn_x = "Square", btn_y = "Triangle", btn_lb = "L1", btn_rb = "R1",
	btn_lt = "L2", btn_rt = "R2", btn_menu = "Options", btn_view = "Create" }
local pc = { btn_a = "Enter", btn_b = "Backspace", btn_x = "Space", btn_y = "F", btn_lb = "Q", btn_rb = "E" }

function Controls.button(name)
	if mode == "playstation" then return ps[name] end
	if mode == "keyboard" then return pc[name] end
	return nil
end

return Controls
