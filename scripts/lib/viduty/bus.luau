-- viDuty: events inside the mod (require("viduty/bus"); Bus.new(vise.events,
-- log)). The parts share one VISE script, and a script may hold at most 64
-- event subscriptions, while the parts listen about 70 times. So the parts'
-- listeners live here, and VISE's bus gets one subscription per event name
-- (the bridge), which brings in events from other scripts (the AFK driver).
-- An emit reaches the mod's listeners first, then goes out on VISE's bus for
-- other scripts; the bridge skips that name while it goes out, so nobody in
-- the mod hears it twice. Each part gets bus:part(name): { on, emit }, the
-- vise.events calls the parts make.
-- While the parts load (bus:loading(part) before each, bus:loaded() after
-- the last), an event reaches the sender's own listeners at once and the
-- other parts' after every part has loaded, as VISE does for a script that
-- is still loading: that way a part loaded later hears it too.
local Bus = {}
Bus.__index = Bus

local MAX_DEPTH = 8 -- as VISE's max_event_emit_depth
local MAX_HELD = 32 -- as VISE's max_init_queued_events

type Listener = { fn: (any) -> (), part: string }

function Bus.new(real: any, log: (string) -> ())
	local self = setmetatable({}, Bus)
	self.real = real
	self.log = log
	self.listeners = {} :: { [string]: { Listener } }
	self.bridged = {} :: { [string]: boolean }
	self.forwarding = {} :: { [string]: number } -- names going out on VISE's bus right now
	self.depth = 0
	self.loading_part = nil :: string? -- the part loading now; nil once all have
	self.held = {} :: { { name: string, payload: any, from: string } }
	self.held_full = false
	return self
end

function Bus.loading(self: any, part: string)
	self.loading_part = part
end

-- Every part has loaded: the events they sent while loading go to the other
-- parts' listeners.
function Bus.loaded(self: any)
	self.loading_part = nil
	local held = self.held
	self.held = {}
	for _, ev in held do
		self:deliver(ev.name, ev.payload, ev.from)
	end
end

-- Calls the mod's listeners for name; a listener that errors is logged and
-- the rest still run (as with VISE, where each listener is its own call).
-- only: just that part's listeners; skip: every part's but that one's.
function Bus.deliver(self: any, name: string, payload: any, skip: string?, only: string?): number
	local list = self.listeners[name]
	if list == nil then
		return 0
	end
	if self.depth >= MAX_DEPTH then
		self.log(string.format("viduty: bus: %s nested more than %d deep", name, MAX_DEPTH))
		return 0
	end
	self.depth += 1
	local n = 0
	for _, l in table.clone(list) do
		if l.part ~= skip and (only == nil or l.part == only) then
			local ok, err = pcall(l.fn, payload)
			if not ok then
				self.log(string.format("viduty: bus: an %s listener in %s failed: %s", name, l.part, tostring(err)))
			end
			n += 1
		end
	end
	self.depth -= 1
	return n
end

function Bus.emit(self: any, name: string, payload: any, from: string?): number
	local n
	local loading = self.loading_part
	if loading ~= nil then
		n = self:deliver(name, payload, nil, from or loading)
		if #self.held < MAX_HELD then
			table.insert(self.held, { name = name, payload = payload, from = from or loading })
		elseif not self.held_full then
			self.held_full = true
			self.log(string.format("viduty: bus: more than %d events while loading; the rest only reached their own part", MAX_HELD))
		end
	else
		n = self:deliver(name, payload)
	end
	self.forwarding[name] = (self.forwarding[name] or 0) + 1
	local ok, outside = pcall(self.real.emit, name, payload)
	self.forwarding[name] -= 1
	if ok and type(outside) == "number" then
		n += outside - (if self.bridged[name] then 1 else 0)
	elseif not ok then
		self.log(string.format("viduty: bus: %s couldn't go out to other scripts: %s", name, tostring(outside)))
	end
	return n
end

-- If VISE has no subscription left (64 a script), the name stays inside the
-- mod, with one log line, rather than the part failing to load.
function Bus.listen(self: any, part: string, name: string, fn: (any) -> ())
	local list = self.listeners[name]
	if list == nil then
		list = {}
		self.listeners[name] = list
	end
	table.insert(list, { fn = fn, part = part })
	if not self.bridged[name] then
		local ok, err = pcall(self.real.on, name, function(payload: any)
			if (self.forwarding[name] or 0) == 0 then
				self:deliver(name, payload)
			end
		end)
		if ok then
			self.bridged[name] = true
		elseif not self.bridge_full then
			self.bridge_full = true
			self.log(string.format("viduty: bus: %s and later names are heard only inside the mod (%s)", name, tostring(err)))
		end
	end
end

-- A listener that takes none of VISE's 64 subscriptions: for events the
-- mod's own parts send. It hears an event from another script only when
-- some part listens to that name with on (which bridges it).
function Bus.listen_local(self: any, part: string, name: string, fn: (any) -> ())
	local list = self.listeners[name]
	if list == nil then
		list = {}
		self.listeners[name] = list
	end
	table.insert(list, { fn = fn, part = part })
end

-- How many of VISE's event subscriptions the bridge holds (64 at most a script).
function Bus.bridges(self: any): number
	local n = 0
	for _ in self.bridged do
		n += 1
	end
	return n
end

-- The events table one part sees as vise.events.
function Bus.part(self: any, part: string)
	return {
		on = function(name: string, fn: (any) -> ())
			self:listen(part, name, fn)
		end,
		-- on, for events only the mod's parts send (no VISE subscription; see listen_local)
		on_local = function(name: string, fn: (any) -> ())
			self:listen_local(part, name, fn)
		end,
		emit = function(name: string, payload: any): number
			return self:emit(name, payload, part)
		end,
	}
end

return Bus
