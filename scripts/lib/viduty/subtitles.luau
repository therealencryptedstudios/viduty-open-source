--!strict
-- viDuty: subtitles (require("viduty/subtitles")). Everything said out loud in
-- a conversation (yours and theirs) shows at the bottom middle with who says
-- it, one line at a time, each for as long as it takes to read (or to hear).
-- A line with a voice file plays it from who says it (vise.audio.play_at at
-- their head, heard from the camera, following them while it plays; the line
-- stays up until its recording ends, a few seconds more at most). A VISE
-- without play_at, or with no sound device, plays it flat (vise.audio.play:
-- one sound at a time). A missing file and the line is a subtitle only;
-- recordings go in lib/viduty/voice/jason/, lucia/ and npcs/<voice>/, named as
-- the sheet "viDuty voice lines" says.
--
-- Where it's drawn: in viDuty's own looks (display.luau running), the screens
-- draw Subtitles.current() themselves (the talk screen under its list, or on
-- its own over the HUD, the bottom lines waiting meanwhile). In the classic
-- look nothing of viDuty's is on screen, so this module draws its line with
-- the UI kit's HUD itself, in the light bar's style.
--
-- Subtitles.start(vise, log, custom) once (talk.luau, while loading): custom()
-- says whether display.luau draws the screens. Its clock is a timer that runs
-- every tick (Util.every: a frame that runs out of steps is lost, not the timer).

local UIKit = require("viduty/uikit")
local Look = require("viduty/look")
local Screens = require("viduty/screens")
local Util = require("viduty/util")
local Prof = require("viduty/prof")

local Subtitles = {}

local DIR = "lib/viduty/voice/"
local GAP_S = 0.18 -- between two lines
local MIN_SHOWN_S = 0.35 -- a skip can't take a line away sooner
local MISSING_TOLD = 6 -- log lines about missing recordings, then a count
-- A voice from a person: full within 1.5 m, gone from 30 m.
local VOICE = { near = 1.5, far = 30, volume = 0.9 }
-- Someone else's voice: full within 4 m (you stand 2-3 m off, the camera behind you) and
-- louder (VISE takes 0 to 4): they were too quiet next to yours (2026-12-13).
local VOICE_THEM = { near = 4, far = 35, volume = 2 }
local MOUTH = 0.6 -- metres above a person's position
local OVERRUN_S = 4 -- a line waits this much longer at most for its recording

export type Line = {
	who: string, -- the name shown: "Jason", "Marcus Reyes", "Driver", "ID"
	text: string,
	kind: string, -- "me" (you), "them" (who you talk to), "info" (a result: an ID, a frisk)
	file: string?, -- the voice file (without lib/viduty/voice/)
	from: string?, -- who says it (a person's handle); nil on a line of yours: you
	id: string?, -- the line's id in the sheet (for the log)
	secs: number?, -- how long it stays; nil: from its length
}
type Item = { line: Line, secs: number, done: (() -> ())?, batch: number }

local vise_: any = nil
local log: (string) -> () = function(_s: string) end
local custom: () -> boolean = function(): boolean return false end
local queue: { Item } = {}
local cur: Item? = nil
local cur_age, gap = 0.0, 0.0
local batches = 0
local due: { () -> () } = {} -- callbacks to run at the next step
local missing: { [string]: boolean } = {}
local missing_told = 0
local voice: number? = nil -- the recording playing from someone now
local voice_from: string? = nil -- whose mouth it follows
local told_ears = false
local last_s: number? = nil
local now_s = 0.0
-- The classic look: our own HUD draw (nil until a line needs it).
local classic: any = nil -- {L, hud}
local classic_failed = false

-- How long a line stays: about 15 letters a second, never a blink.
function Subtitles.seconds(text: string, kind: string): number
	if kind == "info" then
		return math.clamp(2.4 + 0.05 * #text, 3.5, 9)
	end
	return math.clamp(1.2 + 0.062 * #text, 1.8, 7.5)
end

local function native(name: string, sig: string, ...: any): (boolean, any, any, any)
	local ok, a, b, c = pcall(vise_.native.call, name, sig, ...)
	return ok, a, b, c
end

-- Where someone's mouth is.
local function mouth(ped: string): (number?, number?, number?)
	local ok, x, y, z = native("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, false)
	if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
		return x, y, z + MOUTH
	end
	return nil, nil, nil
end

-- The ears go where the camera is, facing its way (radians, as the game gives them).
local function ears(): boolean
	local ok, x, y, z = native("CAMERA::GET_FINAL_RENDERED_CAM_COORD", "->v3")
	local ok_r, _, _, h = native("CAMERA::GET_FINAL_RENDERED_CAM_ROT", "i32->v3", 2)
	if not (ok and ok_r and type(x) == "number" and type(y) == "number" and type(z) == "number" and type(h) == "number") then
		return false
	end
	if not pcall(vise_.audio.listener, x, y, z, h) then
		return false
	end
	if not told_ears then
		told_ears = true
		local ok_p, me = native("PLAYER::PLAYER_PED_ID", "->h")
		local ok_h, mine = false, nil
		if ok_p then
			ok_h, mine = native("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
		end
		log(string.format("subtitle: voices heard from the camera at %.1f, %.1f, %.1f facing %.2f rad (you face %s)",
			x, y, z, h, if ok_h and type(mine) == "number" then string.format("%.2f rad", mine) else "?"))
	end
	return true
end

local function stop_voice()
	local id = voice
	voice = nil
	voice_from = nil
	if id ~= nil and vise_ ~= nil and type(vise_.audio) == "table" and type(vise_.audio.stop) == "function" then
		pcall(vise_.audio.stop, id)
	end
end

-- A line's recording from who says it, else flat: " (voiced)", " (voiced, flat)" or nil.
local function play(l: Line, file: string): string?
	local a = vise_.audio
	stop_voice()
	if type(a.play_at) == "function" and type(a.listener) == "function" then
		local from = l.from
		if from == nil and l.kind == "me" then
			local ok, me = native("PLAYER::PLAYER_PED_ID", "->h")
			from = if ok then me else nil
		end
		if from ~= nil then
			local x, y, z = mouth(from)
			if x ~= nil and ears() then
				local t_clip = Prof.now()
				local ok, id = pcall(a.play_at, DIR .. file, x, y, z, if l.kind == "me" then VOICE else VOICE_THEM)
				Prof.span("voice clip start", t_clip)
				if ok and type(id) == "number" then
					voice, voice_from = id, from
					return " (voiced)"
				end
			end
		end
	end
	local t_clip = Prof.now()
	local ok, played = pcall(a.play, DIR .. file)
	Prof.span("voice clip start", t_clip)
	return if ok and played == true then " (voiced, flat)" else nil
end

-- The recording follows its speaker, heard from wherever the camera is now.
local function follow()
	local id, from = voice, voice_from
	if id == nil or from == nil then
		return
	end
	local ok, on = pcall(vise_.audio.playing, id)
	if not ok or on ~= true then
		voice, voice_from = nil, nil
		return
	end
	ears()
	local x, y, z = mouth(from)
	if x ~= nil then
		pcall(vise_.audio.move, id, x, y, z)
	end
end

local function begin(item: Item)
	cur = item
	cur_age = 0
	local l = item.line
	local voiced = ""
	if l.file == nil then
		stop_voice()
	end
	if l.file ~= nil and vise_ ~= nil and type(vise_.audio) == "table" and not missing[l.file] then
		local how = play(l, l.file)
		if how ~= nil then
			voiced = how
		else
			missing[l.file] = true
			missing_told += 1
			if missing_told <= MISSING_TOLD then
				log("subtitle: no recording yet for " .. l.file .. ": subtitle only")
			elseif missing_told % 25 == 0 then
				log(string.format("subtitle: %d lines without a recording so far", missing_told))
			end
		end
	end
	log(string.format("subtitle: [%s] %s%s%s", l.who, l.text, if l.id ~= nil then " {" .. l.id .. "}" else "", voiced))
end

local function finish()
	local item = cur
	cur = nil
	gap = GAP_S
	if item ~= nil and item.done ~= nil then
		table.insert(due, item.done)
	end
end

-- Lines to say, one after another; `done` runs once the last has gone (in a
-- timer callback: natives are fine). Returns the batch's number.
function Subtitles.say(lines: { Line }, done: (() -> ())?): number
	batches += 1
	local n = batches
	for i, l in lines do
		table.insert(queue, {
			line = l, secs = l.secs or Subtitles.seconds(l.text, l.kind),
			done = if i == #lines then done else nil, batch = n,
		})
	end
	if #lines == 0 and done ~= nil then
		table.insert(due, done)
	end
	return n
end

-- A result to read (an ID, a frisk's find): after whatever is being said.
-- A recording from someone with no subtitle (a call's person, whose words show in
-- their own box): true when it plays. `who` is for the log.
function Subtitles.voice(file: string, from: string, who: string): boolean
	if vise_ == nil or type(vise_.audio) ~= "table" or missing[file] then
		return false
	end
	local how = play({ who = who, text = "", kind = "them", file = file, from = from }, file)
	if how == nil then
		missing[file] = true
		log("subtitle: no recording for " .. file)
		return false
	end
	log(string.format("subtitle: [%s] %s%s", who, file, how))
	return true
end

function Subtitles.info(title: string, text: string)
	Subtitles.say({ { who = title, text = text, kind = "info" } }, nil)
end

-- The line up now, for the screens: {who, line, kind, a} (a: how far it has
-- faded in), or nil.
function Subtitles.current(): any
	local item = cur
	if item == nil then
		return nil
	end
	local a = math.clamp(cur_age / 0.15, 0, 1) * math.clamp((item.secs - cur_age) / 0.25, 0, 1)
	return { who = item.line.who, line = item.line.text, kind = item.line.kind, a = math.max(a, 0.05) }
end

-- Something is being said, or waits to be.
function Subtitles.busy(): boolean
	return cur ~= nil or #queue > 0
end

-- The line up now goes (A on the talk screen while they speak).
function Subtitles.skip()
	if cur ~= nil and cur_age >= MIN_SHOWN_S then
		stop_voice()
		finish()
		gap = 0.05
	end
end

-- The rest of the current batch goes (B): its `done` still runs.
function Subtitles.skip_batch()
	local item = cur
	if item == nil then
		return
	end
	local n = item.batch
	local last_done = item.done
	stop_voice()
	cur = nil
	local i = 1
	while i <= #queue do
		local q = queue[i]
		if q.batch == n then
			last_done = q.done or last_done
			table.remove(queue, i)
		else
			i += 1
		end
	end
	gap = 0.05
	if last_done ~= nil then
		table.insert(due, last_done)
	end
end

-- Everything goes, nothing runs (off duty, the person ran).
function Subtitles.cut()
	stop_voice()
	cur = nil
	table.clear(queue)
end

-- The classic look: the line drawn on the kit's HUD by this module.
local function draw_classic()
	local c = classic
	local m = Subtitles.current()
	if c == nil or m == nil then
		return
	end
	Screens.subtitle(c.L, m)
end

local function classic_up(): boolean
	if classic ~= nil then
		return true
	end
	if classic_failed then
		return false
	end
	local kit, why = UIKit.load(log)
	if kit == nil then
		classic_failed = true
		log("subtitle: no UI kit (" .. tostring(why) .. "): subtitles go in the log only")
		return false
	end
	local L = Look.new(kit, "lightbar")
	local ok, h = pcall(kit.hud, draw_classic)
	if not ok then
		classic_failed = true
		log("subtitle: the kit's HUD didn't take the subtitles: " .. tostring(h))
		return false
	end
	classic = { L = L, hud = h }
	log("subtitle: drawn by the kit (classic look)")
	return true
end

local function step()
	-- Nothing up, queued, waiting or playing (most of the time): nothing to do, and the
	-- clock starts again with the next line (2026-12-19: no vise.stats table every frame).
	if cur == nil and gap <= 0 and #queue == 0 and #due == 0 and voice == nil then
		last_s = nil
		return
	end
	local ok_s, st = pcall(vise_.stats)
	local t = if ok_s and type(st) == "table" and type(st.uptime_ms) == "number" then st.uptime_ms / 1000 else now_s + 1 / 30
	local dt = if last_s ~= nil then math.clamp(t - (last_s :: number), 0, 0.25) else 1 / 30
	last_s = t
	now_s = t
	follow()
	local item = cur
	if item ~= nil then
		cur_age += dt
		-- Up for its time, and until its recording has been heard (a little longer at most).
		if cur_age >= item.secs and (voice == nil or cur_age >= item.secs + OVERRUN_S) then
			finish()
		end
	elseif gap > 0 then
		gap -= dt
	elseif #queue > 0 then
		begin(table.remove(queue, 1) :: Item)
	end
	if #due > 0 then
		local run = due
		due = {}
		for _, f in run do
			local ok, err = pcall(f)
			if not ok then
				log("subtitle: after a line: " .. tostring(err))
			end
		end
	end
	if cur ~= nil and not custom() and classic_up() then
		if classic ~= nil then
			classic.L.t += dt
		end
		local ok_k, why = UIKit.tick(dt)
		if not ok_k then
			log("subtitle: the kit's tick failed: " .. tostring(why))
		end
	end
end

function Subtitles.start(v: any, logger: (string) -> (), is_custom: () -> boolean)
	if vise_ ~= nil then
		return
	end
	vise_ = v
	log = logger
	custom = is_custom
	local ok = Util.every(v.timer, 1, step, function(n: number, e: string)
		log(string.format("subtitle: a step failed (%d so far): %s", n, e))
	end, "subtitles")
	if not ok then
		log("subtitle: no timer: subtitles can't run")
	end
end

return Subtitles
