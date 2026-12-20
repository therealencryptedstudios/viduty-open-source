-- Bodycam: play the game through a police body camera.
--
-- The cameras are made by Nest Safety Systems (Neighbourhood Electronic
-- Snitching Technology): a WREN 2 on your chest, a KESTREL on the dashboard.
--
-- Three parts, each with its own settings below:
--   the view   a camera on your chest instead of behind your back: wide,
--              tilted a little, moving with your steps
--   the look   the lens and the small sensor: fisheye bend, colour fringes,
--              washed-out colour, hard contrast, glare, grain
--   the stamp  black lens corners with a pale blue edge, and the date, time
--              and camera name in the top right corner, with the Nest logo
--
-- F3 switches it on and off (SETTINGS.key). It is off when the game starts.
--
-- How (game version 1.0.2.1):
--   the view is one of the game's script cameras, fixed to the player and
--   turned to where the game's own camera looks each tick. The game is put in
--   its first-person view underneath, so your body faces where you look and
--   your aim matches the picture. The camera rests (you see the game's own
--   view, with the look and the stamp still on) while you get into or out of
--   a vehicle and while the weapon wheel button is held: the game does not
--   open its wheel over a script camera.
--   In a vehicle the picture is a dash camera's: the same script camera,
--   fixed in the middle of the vehicle ahead of and above your seat, facing
--   where the vehicle faces, with its own stamp (a REC light, your speed and
--   the way you are heading). SETTINGS.dash = false gives the game's own view
--   in vehicles instead.
--   The camera is worn: it sits on the chest, moves and leans as a chest bone
--   moves (a step, a lean, a crouch) and faces where the chest faces. With no
--   gun out your body turns quickly to where you look and the camera turns
--   with it; it tips only a little when you look up or down, as a camera on a
--   vest would. With a gun out it follows your aim, so the sights line up,
--   and it rises above your arms so they sit low in the picture.
--   The camera keeps clear of your own body: it steps out of any body part
--   behind it (shoulders, head) and nothing nearer than SETTINGS.near is drawn.
--   While you wear the Nest camera itself (nest_wear.luau pins it to your
--   chest), the picture comes from its lens instead: the script camera is
--   fixed to the worn camera, just in front of the glass, and faces exactly
--   where it faces, so your body's own movement is the camera's
--   (SETTINGS.worn). The worn camera is found by its model near your chest
--   (OBJECT::GET_CLOSEST_OBJECT_OF_TYPE) and used while the game says it is
--   on you (ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY).
--   the look is timecycle values held with VISE::_SET_TIMECYCLE_VAR_OVERRIDE
--   (the values the game's own CCTV and spy-camera lenses use).
--   the stamp is drawn with the game's script sprites from bodycam/atlas.png
--   bodycam/dash.png for the dash camera, and bodycam/nest.png for the Nest
--   logo and the words of the cameras' names (made by art/make_atlas.py,
--   art/make_dash.py and art/make_nest.py; at most 40 sprites a frame).
--
-- Install: bodycam.luau and the folder bodycam (with atlas.png, dash.png and
-- nest.png)
-- go in the game's VISE scripts folder. Needs a VISE with timecycle overrides and
-- vise.gameui pictures (v0.4.0 or newer).
--
-- With No Filter installed too, leave its film_grain and lens_effects at
-- false: set to true they hold the same values this script does.
--
-- Not handled yet: cutscenes and scoped weapons still show the chest camera,
-- and the dash camera looks ahead when you reverse or aim from a vehicle
-- (press the key).
--
-- vise.log lines start with "bodycam: ".

-- Settings: change a value and save the file; VISE reloads the script.
local SETTINGS = {
	-- On when the game starts. false: off until you press the key.
	on = false,

	-- The keyboard key that switches the body camera on and off. "" for none.
	key = "F3",

	-- THE VIEW
	-- "chest": the camera sits on your chest (on foot; the game's own view in
	-- a vehicle). "game": the game's own view everywhere, with only the look
	-- and the stamp on top.
	view = "chest",

	-- true: while you wear the Nest camera (nest_wear.luau puts it on your
	-- chest), the picture comes from its lens: where it sits on you and where
	-- it faces, moving as your chest moves. The settings of the chest camera
	-- below apply when you do not wear it. false: always the chest camera.
	worn = true,

	-- How wide the chest camera sees, top to bottom, in degrees (30 to 130).
	-- The game's own camera is about 50; a body camera is far wider. The
	-- fisheye bend below pulls the edges in, so this is wider than it looks.
	fov = 84,

	-- Where the chest camera sits when you stand, in metres from the middle
	-- of your body: up, and out in front of your chest. Lower `forward` to
	-- sit further back and see more of your arms; if you see inside your own
	-- body, raise it a little.
	height = 0.42,
	forward = 0.16,

	-- How far to the right of the middle of your body the camera sits, in
	-- metres (negative: to the left). A body camera is worn on one side.
	side = 0.08,

	-- How far the picture leans to one side, in degrees: body cameras are
	-- never clipped on level. 0 for level.
	tilt = -2,

	-- How much the camera moves with your steps, breath and turns. 0 for a
	-- steady picture, 1 as shipped, 2 for a lot.
	sway = 1,

	-- true: the game is put in its first-person view while the chest camera
	-- is on (your body turns with the picture), and back when it goes off.
	-- false: the game's own view is left alone underneath.
	first_person = true,

	-- Nothing nearer to the lens than this is drawn, in metres. It hides your
	-- own body where the camera touches it. Raise it if you still see inside
	-- yourself; lower it to see your arms closer (0.05 is the least).
	near = 0.08,

	-- With a gun out, how far the camera rises, in metres, so your arms and
	-- the gun sit low in the picture and you can see where you aim.
	-- Negative: lower than your arms instead.
	aim_up = 0.14,

	-- true: the camera is worn on the chest. With no gun out your body turns
	-- to where you look and the camera turns with it. false: the camera turns
	-- with your look and the body is left alone.
	body = true,

	-- How far the worn camera tips, in degrees, when you look all the way
	-- down or up (the chest bends a little; it cannot look at your feet).
	look_down = 28,
	look_up = 25,

	-- THE DASH CAMERA
	-- true: in a vehicle the picture comes from a camera fixed behind the
	-- windscreen, in the middle of the vehicle, with its own stamp. false: in
	-- a vehicle you see the game's own view.
	dash = true,

	-- Where the dash camera sits, in metres from your seat: ahead of it and
	-- above it (your eyes are about 0.68 above the seat). If you see the
	-- dashboard or things standing on it, raise `dash_up`; if you see the
	-- roof or the mirror, lower it; if the wheel or your hands are in the
	-- way, raise `dash_forward`; if the camera cuts into the windscreen,
	-- lower `dash_forward` (the glass slopes: further back is inside it).
	dash_forward = 0.50,
	dash_up = 0.68,

	-- How far to the right of the middle of the vehicle it sits, in metres
	-- (negative: to the left).
	dash_side = 0,

	-- How wide the dash camera sees, top to bottom, in degrees (30 to 130),
	-- and how far it points down, in degrees, so the bonnet sits at the
	-- bottom of the picture.
	dash_fov = 75,
	dash_down = 3,

	-- THE LOOK (0 switches a value off: it is left to the game)
	-- The fisheye bend of the lens: straight lines curve, more towards the
	-- edges. `fisheye` bends the whole picture, `fisheye_edge` adds more at
	-- the edges (what makes a lens look round). The game's own drone camera
	-- is 0.47 and 0.69, its CCTV lens 0.5 and 0, a door peephole 1 and 1.
	-- Lower both for a softer lens. A negative number bends the other way.
	fisheye = 0.45,
	fisheye_edge = 0.55,

	-- Colour fringes towards the edges of the picture (too many make leaves
	-- look speckled).
	fringe = 0.03,

	-- How much colour is left: 1 is the game's, 0 is black and white.
	colour = 0.6,

	-- Contrast: 1 is the game's.
	contrast = 1.35,

	-- Glare: how far bright lights bloom, with the flat exposure of a small
	-- sensor. The game's own is about 0.15; its CCTV lens is 0.5.
	glare = 0.5,

	-- Grain in the picture. The game has none of its own (0); 0.08 is a
	-- light grain, 0.3 is heavy.
	grain = 0.08,

	-- A thin pale haze over the whole picture (0 to 0.3): the milky blacks of
	-- cheap video.
	haze = 0.07,

	-- THE STAMP
	-- The black lens corners with their pale blue edge.
	corners = true,

	-- The date, time and camera name in the top right corner.
	stamp = true,

	-- Which clock the stamp shows. "real": your computer's date and time.
	-- "game": the game's date and time (its seconds run fast).
	clock = "real",

	-- The body camera's name: the stamp's second line, next to the Nest logo.
	-- Letters, digits and - : + . / #. NEST, WREN and KESTREL are whole words
	-- in bodycam/nest.png, one sprite each; other words cost one a letter.
	label = "NEST WREN 2 X6070511N",

	-- The dash camera's name on its stamp, next to the same logo (a REC light
	-- blinks in the top left corner, with your speed and heading under it).
	dash_label = "NEST KESTREL X81160437",

	-- The speed the dash camera shows: "mph" or "kmh". "none" for no speed.
	speed = "mph",

	-- Dark edges on the dash camera's picture (it has no round lens corners).
	dash_edges = true,

	-- The time zone shown after the game's time (the real clock shows yours).
	game_zone = "-0500",

	-- The size of the stamp: 1 as shipped.
	stamp_size = 1,

	-- false: the stamp and the corners are drawn under the game's HUD, so the
	-- minimap stays clear. true: over it.
	over_hud = false,
}

local LOG = "bodycam: "
local REASSERT_S = 2 -- how often the look is set again (another script's reload may clear it)
local CHECK_S = 1 -- how often the chest camera is fixed to the player again
local PICTURE = "bodycam/atlas.png"
local PICTURE_NAME = "bodycam_atlas"
local DASH_PICTURE = "bodycam/dash.png"
local DASH_PICTURE_NAME = "bodycam_dash"
local NEST_PICTURE = "bodycam/nest.png"
local NEST_PICTURE_NAME = "bodycam_nest"
local PICTURE_TRIES = 12 -- one every five seconds
local SPRITES_MOST = 40 -- a frame: the game's list is shared by every script
local ROT_ORDER = 2

-- Natives by hash where the game's name table may not have the name.
local HASH: { [string]: string } = {
	["GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV"] = "0x9F47B86CD5A28148",
	["GRAPHICS::SET_SCRIPT_GFX_DRAW_ORDER"] = "0xE374C7EB303387C6",
	["GRAPHICS::GET_ACTUAL_SCREEN_RESOLUTION"] = "0xB7AE79EB148BBA50",
	["MISC::GET_FRAME_COUNT"] = "0x030EFF3E882056A7",
	["CAMERA::_SET_VIEW_MODE_FIRST_PERSON"] = "0xF800DCFF50A3EC2B",
	["CAMERA::_IS_IN_FULL_FIRST_PERSON_MODE"] = "0x6BA55EF6A2A154F5",
	["CAMERA::SET_CAM_NEAR_CLIP"] = "0x8D59EC9B56DBFD7D",
	["PAD::IS_CONTROL_PRESSED"] = "0x6A8DA5B50C5DE432",
}
local SPRITE_SIG = "u64,u32,f32,f32,f32,f32,f32,i32,i32,i32,i32,f32,f32,f32,f32->"

-- bodycam/atlas.png, as art/make_atlas.py draws it (pixels).
local ATLAS = {
	size = 1024,
	lens = { 0, 0, 1024, 576 },
	glyph_y = 592,
	cell_w = 48,
	cell_h = 64,
	per_row = 21,
	chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-:+./#",
	badge = { 0, 736, 160, 160 },
	white = { 180, 740, 8, 8 },
}

-- bodycam/dash.png, as art/make_dash.py draws it (pixels). A word is one
-- sprite: its letters are as tall and as far apart as the atlas's.
local DASH_ART = {
	size = 512,
	edges = { 0, 0, 512, 288 },
	rec_on = { 0, 296, 192, 64 },
	rec_off = { 200, 296, 192, 64 },
	mph = { 0, 368, 128, 64 },
	kmh = { 136, 368, 168, 64 },
	NE = { 0, 440, 88, 64 },
	SE = { 96, 440, 88, 64 },
	SW = { 192, 440, 88, 64 },
	NW = { 288, 440, 88, 64 },
}
-- bodycam/nest.png, as art/make_nest.py draws it (pixels): the Nest logo, and
-- words of the cameras' names, each drawn as one sprite where a name has it.
local NEST_ART = {
	size = 512,
	logo = { 0, 0, 192, 192 }, -- the N is 0.7 of it tall
	words = {
		NEST = { 200, 0, 168, 64 },
		WREN = { 200, 72, 168, 64 },
		KESTREL = { 200, 144, 288, 64 },
	} :: { [string]: { number } },
}
local POINTS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" } -- clockwise from north

local function log(m: string)
	vise.log(LOG .. m)
end

local warned: { [string]: boolean } = {}
local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
	local ok, a, b, c = pcall(vise.native.call, HASH[name] or name, sig, ...)
	if not ok then
		if not warned[name] then
			warned[name] = true
			log(name .. " failed: " .. tostring(a))
		end
		return false, nil, nil, nil
	end
	return true, a, b, c
end

-- Settings, checked once: a wrong value falls back to the shipped one.
local function flag(name: string, default: boolean): boolean
	local v = (SETTINGS :: any)[name]
	if type(v) == "boolean" then
		return v
	end
	log("setting " .. name .. " should be true or false: using " .. tostring(default))
	return default
end
local function number(name: string, default: number, low: number, high: number): number
	local v = (SETTINGS :: any)[name]
	if type(v) == "number" and v == v then
		return math.clamp(v, low, high)
	end
	log("setting " .. name .. " should be a number: using " .. tostring(default))
	return default
end
local function word(name: string, default: string, allowed: { string }?): string
	local v = (SETTINGS :: any)[name]
	if type(v) == "string" and (allowed == nil or table.find(allowed, v) ~= nil) then
		return v
	end
	log("setting " .. name .. " is not one of its values: using " .. default)
	return default
end

local S = {
	on = flag("on", false),
	key = word("key", "F3"),
	view = word("view", "chest", { "chest", "game" }),
	worn = flag("worn", true),
	fov = number("fov", 84, 30, 130),
	height = number("height", 0.42, -1, 1.5),
	forward = number("forward", 0.16, -1, 1.5),
	side = number("side", 0.08, -0.5, 0.5),
	near = number("near", 0.08, 0.05, 0.5),
	aim_up = number("aim_up", 0.14, -0.3, 0.5),
	tilt = number("tilt", -2, -45, 45),
	sway = number("sway", 1, 0, 4),
	first_person = flag("first_person", true),
	body = flag("body", true),
	look_down = number("look_down", 28, 0, 80),
	look_up = number("look_up", 25, 0, 80),
	dash = flag("dash", true),
	dash_forward = number("dash_forward", 0.50, -2, 3),
	dash_up = number("dash_up", 0.68, -1, 2),
	dash_side = number("dash_side", 0, -1.5, 1.5),
	dash_fov = number("dash_fov", 75, 30, 130),
	dash_down = number("dash_down", 3, -30, 45),
	fisheye = number("fisheye", 0.45, -1, 1),
	fisheye_edge = number("fisheye_edge", 0.55, -1, 1),
	fringe = number("fringe", 0.03, -1, 1),
	colour = number("colour", 0.6, 0, 2),
	contrast = number("contrast", 1.35, 0.5, 2.5),
	glare = number("glare", 0.5, 0, 4),
	grain = number("grain", 0.08, 0, 4),
	haze = number("haze", 0.07, 0, 0.3),
	corners = flag("corners", true),
	stamp = flag("stamp", true),
	clock = word("clock", "real", { "real", "game" }),
	label = string.upper(word("label", "NEST WREN 2 X6070511N")),
	dash_label = string.upper(word("dash_label", "NEST KESTREL X81160437")),
	speed = word("speed", "mph", { "mph", "kmh", "none" }),
	dash_edges = flag("dash_edges", true),
	game_zone = string.upper(word("game_zone", "-0500")),
	stamp_size = number("stamp_size", 1, 0.5, 2),
	over_hud = flag("over_hud", false),
}

-- The look -------------------------------------------------------------------

type Hold = { name: string, hash: number, value: number }
local wanted: { Hold } = {}
local function want(name: string, value: number)
	table.insert(wanted, { name = name, hash = vise.joaat(name), value = value })
end
if S.fisheye ~= 0 then
	want("lens_dist_coeff", S.fisheye)
end
if S.fisheye_edge ~= 0 then
	want("lens_dist_cube_coeff", S.fisheye_edge)
end
if S.fisheye ~= 0 or S.fisheye_edge ~= 0 then
	want("lens_dist_use_auto_scaling", 1) -- the bent picture still fills the screen
end
if S.fringe ~= 0 then
	want("chrom_aberration_coeff", S.fringe)
	want("chrom_aberration_coeff2", S.fringe * 0.6)
end
if S.colour ~= 1 then
	want("postfx_desaturation", S.colour) -- the game's name; 1 is full colour
end
if S.contrast ~= 1 then
	want("postfx_contrast_amount", S.contrast)
end
if S.glare > 0 then
	want("postfx_intensity_bloom", S.glare)
	-- the flat exposure the game's own CCTV and spy-camera lenses have
	want("postfx_local_exposure_hl_contrast", 0.75)
	want("postfx_local_exposure_sh_contrast", 0.5)
	want("postfx_local_exposure_blur_lum_amount", 0.25)
end
if S.grain > 0 then
	want("postfx_noise", S.grain)
end

local held: { [number]: boolean } = {}
local look_off = false -- this VISE has no timecycle overrides
local look_told = false
local since_look = math.huge

local function look_hold()
	if look_off then
		return
	end
	local got = 0
	for _, v in wanted do
		local ok, set = call("VISE::_SET_TIMECYCLE_VAR_OVERRIDE", "u32,f32->b", v.hash, v.value)
		if not ok then
			look_off = true
			log("this VISE has no timecycle overrides: the look is off")
			return
		end
		if set then
			held[v.hash] = true
			got += 1
		elseif held[v.hash] or not look_told then
			held[v.hash] = nil
			log("look: " .. v.name .. " could not be held")
		end
	end
	if not look_told then
		look_told = true
		log("look: " .. got .. " of " .. #wanted .. " values held")
	end
end

local function look_clear()
	for hash in held do
		pcall(vise.native.call, "VISE::_CLEAR_TIMECYCLE_VAR_OVERRIDE", "u32->b", hash)
	end
	held = {}
	since_look = math.huge
	look_told = false
end

-- The view -------------------------------------------------------------------

local CAM_HASH = vise.joaat("DEFAULT_SCRIPTED_CAMERA")
local cam: number? = nil
local cam_shown = false -- the script camera is the picture now
local cam_failed_for = 0 -- seconds until the next try after a failed one
local since_check = math.huge
local fp_set = false -- this script put the game in first person
local attached_to: string? = nil
local step_phase = 0
local clock_s = 0
local last_yaw: number? = nil
local lean = 0
local dash_on = false -- the picture is the dash camera's (also while it rests for the wheel)
local dip = 0 -- seconds left of the dark dip as the picture changes cameras
local DIP_S = 0.35

local function player(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and type(ped) == "string" and vise.native.handle_valid(ped) then
		return ped
	end
	return nil
end

-- Where the player is: "foot" (alive and on foot: the chest camera's place),
-- "ride" (in a vehicle, or getting into or out of one) or "none" (dead, or
-- not known).
local function whereabouts(ped: string): string
	local ok_d, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
	if not ok_d or dead then
		return "none"
	end
	local ok_v, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, true, false, false)
	if not ok_v then
		return "none"
	end
	return if riding then "ride" else "foot"
end

-- The vehicle the player sits in (not getting in or out), or nil.
local function seated_in(ped: string): string?
	local ok, sitting = call("PED::IS_PED_SITTING_IN_ANY_VEHICLE", "h->b", ped)
	if not ok or sitting ~= true then
		return nil
	end
	local ok_c, car = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
	if ok_c and type(car) == "string" and vise.native.handle_valid(car) then
		return car
	end
	return nil
end

local function first_person(want_it: boolean)
	if not S.first_person then
		return
	end
	if want_it then
		local ok, is = call("CAMERA::_IS_IN_FULL_FIRST_PERSON_MODE", "->b")
		if ok and not is then
			if call("CAMERA::_SET_VIEW_MODE_FIRST_PERSON", "b->", true) then
				if not fp_set then
					log("view: the game is in first person underneath (it was not)")
				end
				fp_set = true
			end
		end
	elseif fp_set then
		fp_set = false
		call("CAMERA::_SET_VIEW_MODE_FIRST_PERSON", "b->", false)
		log("view: the game's view is back as it was")
	end
end

local function wrap(a: number): number
	return (a + math.pi) % (2 * math.pi) - math.pi
end

-- The camera's place is worked out in the body's own frame (x right, y
-- forward, z up, from the middle of the body) and given to the game each
-- frame: SETTINGS.forward and .height when standing, moved as a chest bone
-- moves, and swung round the body's centre line to face where it faces.
local GUN = 4 -- IS_PED_ARMED: a gun
local SIDE_EXTRA = 0.09 -- a body is wider than deep: further out when facing sideways
local BONES_MOST = 400
local PITCH_SHARE = 0.45 -- the share of a look up or down the chest follows
local TWIST_MOST = math.rad(12) -- the chest turns this far past the hips toward the look
local TURN_K = 12 -- standing: the body closes this share of the gap a second
local TURN_MOST = math.rad(540) -- and turns no faster than this
local LEAN_MOST = math.rad(25)
local anchor: number? = nil -- the chest bone's number, once found
local anchor_at = { 0, 0, 0 } -- where that bone is on a standing body
local anchor_now: { number }? = nil -- where it is, smoothed
local root: number? = nil -- a bone low on the centre line: the chest leans from it
local root_at = { 0, 0, 0 }
local root_now: { number }? = nil
local anchor_tries = 0
local placed: { number }? = nil -- the place the game has
local armed = false
local armed_for = 0
local follow = 0 -- 0: the camera faces where the chest faces; 1: where you look
local lift = 0 -- 0 to 1: how far the camera has risen for aiming
local free = false -- the body would not turn: the camera follows the look for now
local free_for = 0
local cam_yaw: number? = nil
local cam_pitch: number? = nil
local turn_set: number? = nil -- the heading given to the body last frame
local turn_asked, turn_kept = 0, 0
local lean_lo, lean_hi, lean_for = math.huge, -math.huge, 0
local said_armed, said_turn, said_free, said_lean = false, false, false, false
local GUARD_BONES = 16 -- body parts the camera keeps clear of
local GUARD_MOST = 0.14 -- and it steps out no further than this
local GUARD_MARKS = { 30, 300 } -- seconds on foot at which what the guard did is logged
local guards: { { number } } = {} -- { bone, radius } of the parts near the lens
local body_of: string? = nil -- whose body the chest bone was found on
local push_now = 0 -- how far the camera is stepped out of the body now
local guard_for, guard_most, guard_marks = 0, 0, 0

local function body_reset()
	anchor, anchor_now, root, root_now, anchor_tries, placed = nil, nil, nil, nil, 0, nil
	armed, armed_for, follow, free, free_for = false, 0, 0, false, 0
	lift = 0
	cam_yaw, cam_pitch, turn_set = nil, nil, nil
	guards, push_now = {}, 0
end

-- A bone's place in the body's own frame, or nil past the last bone.
local function bone_at(ped: string, index: number, px: number, py: number, pz: number, heading: number): (number?, number, number)
	local ok, bx, by, bz = call("ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE", "h,i32->v3", ped, index)
	if not ok or type(bx) ~= "number" or type(by) ~= "number" or type(bz) ~= "number" then
		return nil, 0, 0
	end
	if bx == 0 and by == 0 and bz == 0 then
		return nil, 0, 0
	end
	local dx, dy = bx - px, by - py
	local c, s = math.cos(heading), math.sin(heading)
	return dx * c + dy * s, dy * c - dx * s, bz - pz
end

-- Finds the chest bone of a standing player (the highest bone on the body's
-- centre line at chest height) and a low one to measure its lean from.
local function anchor_find(ped: string, px: number, py: number, pz: number, heading: number)
	anchor_tries += 1
	local best: number? = nil
	local bx, by, bz = 0, 0, 0
	local low: number? = nil
	local lowx, lowy, lowz = 0, 0, 0
	local missing, read = 0, 0
	local line: { string } = {}
	local cands: { { number } } = {}
	for i = 0, BONES_MOST - 1 do
		local lx, ly, lz = bone_at(ped, i, px, py, pz, heading)
		if lx == nil then
			missing += 1
			if missing >= 8 then
				break
			end
		else
			missing = 0
			read += 1
			if lz > 0.1 and lz < 0.9 and math.abs(lx) < 0.45 and math.abs(ly) < 0.4 then
				table.insert(cands, { i, lx, ly, lz })
			end
			if math.abs(lx) < 0.035 and math.abs(ly) < 0.14 and lz > -0.1 and lz < 0.8 then
				if #line < 16 then
					table.insert(line, string.format("%d@%.2f", i, lz))
				end
				if lz > 0.27 and lz < 0.46 and (best == nil or lz > bz) then
					best, bx, by, bz = i, lx, ly, lz
				end
				if lz < 0.12 and (low == nil or lz > lowz) then
					low, lowx, lowy, lowz = i, lx, ly, lz
				end
			end
		end
	end
	if best ~= nil then
		anchor, anchor_now = best, nil
		anchor_at[1], anchor_at[2], anchor_at[3] = bx, by, bz
		root, root_now = low, nil
		root_at[1], root_at[2], root_at[3] = lowx, lowy, lowz
		-- the body parts nearest to where the lens stands
		local near_list: { { number } } = {}
		for _, c in cands do
			if c[1] ~= best then
				local dx, dy, dz = c[2] - S.side, c[3] - S.forward, c[4] - S.height
				local d = math.sqrt(dx * dx + dy * dy + dz * dz)
				local dz2 = c[4] - S.height - S.aim_up -- and to where the lens is when aiming
				d = math.min(d, math.sqrt(dx * dx + dy * dy + dz2 * dz2))
				if d < 0.45 then
					table.insert(near_list, { c[1], if math.abs(c[2]) < 0.1 then 0.11 else 0.08, d })
				end
			end
		end
		table.sort(near_list, function(p, q)
			return p[3] < q[3]
		end)
		guards = {}
		for k = 1, math.min(#near_list, GUARD_BONES) do
			guards[k] = near_list[k]
		end
		log(string.format("view: on chest bone %d of %d (%.2f right, %.2f forward, %.2f up, standing), lean from bone %s; centre line: %s; clip guard on %d bones",
			best, read, bx, by, bz, if low ~= nil then tostring(low) else "none", table.concat(line, " "), #guards))
	elseif anchor_tries == 5 then
		log(string.format("view: no chest bone found (%d bones read; centre line: %s): the camera keeps one place on the body",
			read, table.concat(line, " ")))
	end
end

-- Follows a bone, smoothed a little; gives back its place (nil until read).
local function bone_track(ped: string, index: number?, now: { number }?, px: number, py: number, pz: number, heading: number, dt: number): { number }?
	if index == nil then
		return nil
	end
	local lx, ly, lz = bone_at(ped, index, px, py, pz, heading)
	if lx == nil or math.abs(lx) > 0.6 or math.abs(ly) > 0.8 or math.abs(lz) > 1.2 then
		return now
	end
	if now == nil then
		return { lx, ly, lz }
	end
	local k = math.clamp(dt * 20, 0, 1)
	now[1] += (lx - now[1]) * k
	now[2] += (ly - now[2]) * k
	now[3] += (lz - now[3]) * k
	return now
end

-- How far the camera must step out, along its way of facing, to be outside
-- every body part that is behind it (x, y, z and gap are the camera's place
-- and way of facing on the body). A part in front of the lens is left alone:
-- an arm held out is meant to be seen.
local function guard_push(ped: string, px: number, py: number, pz: number, heading: number, x: number, y: number, z: number, gap: number): number
	local ux, uy = -math.sin(gap), math.cos(gap)
	local most = 0
	for _, g in guards do
		local lx, ly, lz = bone_at(ped, g[1], px, py, pz, heading)
		if lx ~= nil and math.abs(lx) < 0.8 and math.abs(ly) < 0.9 and math.abs(lz) < 1.3 then
			local wx, wy, wz = lx - x, ly - y, lz - z
			local a = wx * ux + wy * uy
			if a <= 0.02 then
				local r = g[2]
				local s2 = wx * wx + wy * wy + wz * wz - a * a
				if s2 < r * r then
					most = math.max(most, a + math.sqrt(r * r - s2))
				end
			end
		end
	end
	return math.min(most, GUARD_MOST)
end

-- How far forward the chest leans from where it is on a standing body.
local function chest_lean(): number
	local a, r = anchor_now, root_now
	if a == nil or r == nil then
		return 0
	end
	local now = math.atan2(a[2] - r[2], a[3] - r[3])
	local stood = math.atan2(anchor_at[2] - root_at[2], anchor_at[3] - root_at[3])
	return math.clamp(now - stood, -LEAN_MOST, LEAN_MOST)
end

-- With no gun out, turns the body to where you look: the game's own turn
-- while walking, and a fast turn of our own while standing. Gives back the
-- body's heading for this frame.
local function body_turn(ped: string, look_yaw: number, heading: number, speed: number, dt: number): number
	if armed or not S.body then
		turn_set = nil
		return heading
	end
	local gap = wrap(look_yaw - heading)
	if math.abs(gap) > math.rad(1) then
		call("PED::SET_PED_DESIRED_HEADING", "h,f32->", ped, wrap(look_yaw))
	end
	if speed >= 0.3 or free then
		turn_set = nil -- walking: the game turns the body as it walks
		return heading
	end
	local was = turn_set
	if was ~= nil then -- quiet live data: does the body stay where it was put
		turn_asked += 1
		if math.abs(wrap(heading - was)) < math.rad(2) then
			turn_kept += 1
		end
		if turn_asked == 90 and not said_turn then
			said_turn = true
			log(string.format("view: standing turns: the body was where it was put in %d of %d frames", turn_kept, turn_asked))
		end
	end
	if math.abs(gap) < math.rad(0.5) then
		turn_set = nil
		return heading
	end
	local most = TURN_MOST * dt
	local step = math.clamp(gap * math.clamp(dt * TURN_K, 0, 1), -most, most)
	local new = wrap(heading + step)
	call("ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, new)
	turn_set = new
	return new
end

-- Gives the game the camera's place on the body, or in a vehicle (only when
-- it moved), and how wide it sees there.
local function cam_place(on: string, x: number, y: number, z: number, again: boolean?, fov: number?)
	if cam == nil then
		return
	end
	local p = placed
	if again or attached_to ~= on or p == nil or math.abs(p[1] - x) + math.abs(p[2] - y) + math.abs(p[3] - z) > 0.001 then
		call("CAMERA::ATTACH_CAM_TO_ENTITY", "i32,h,v3,b->", cam, on, x, y, z, true)
		if p == nil then
			placed = { x, y, z }
		else
			p[1], p[2], p[3] = x, y, z
		end
	end
	if again or attached_to ~= on then
		call("CAMERA::SET_CAM_FOV", "i32,f32->", cam, fov or S.fov)
		attached_to = on
	end
end

local function cam_make(ped: string): boolean
	local ok_c, x, y, z = call("CAMERA::GET_GAMEPLAY_CAM_COORD", "->v3")
	local ok_r, rx, ry, rz = call("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", ROT_ORDER)
	if not ok_c or not ok_r or type(x) ~= "number" or type(rx) ~= "number" then
		return false
	end
	local ok, made = call("CAMERA::CREATE_CAMERA_WITH_PARAMS", "u32,v3,v3,f32,b,i32->i32",
		CAM_HASH, x, y, z, rx, ry, rz, S.fov, true, ROT_ORDER)
	if not ok or type(made) ~= "number" or made == 0 then
		log("view: the game made no camera (" .. tostring(made) .. ")")
		return false
	end
	cam = made
	call("CAMERA::SET_CAM_NEAR_CLIP", "i32,f32->", made, S.near)
	placed = nil
	cam_place(ped, S.side, S.forward, S.height, true)
	call("CAMERA::SET_CAM_ACTIVE", "i32,b->", made, true)
	log("view: camera " .. made .. " made")
	return true
end

-- at_once: no blend, the other view is the picture on the next frame.
local function cam_show(show: boolean, at_once: boolean?, quiet: boolean?)
	if show == cam_shown then
		return
	end
	cam_shown = show
	call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", show, not at_once, if at_once then 0 else 250, true, false, 0)
	if not quiet then
		local which = if dash_on then "dash" else "chest"
		log(if show then "view: " .. which .. " camera on" else "view: " .. which .. " camera resting (the game's own view)")
	end
end

-- The game does not open its weapon wheel over a script camera. While the
-- wheel's button is held the chest camera rests, and the game's own view
-- carries the picture (the look and the stamp stay on).
-- The button is read as the game's own action (whatever pad button or key the
-- game has for it). Until that reading is seen to work while the chest camera
-- is the picture, LB / L1 and TAB count too.
local WHEEL_ACTION = 0xAC4BD4F1
local WHEEL_BACK_S = 0.3 -- the game's view stays this long after the button is let go
local wheel_for = 0
local wheel_rests = 0
local wheel_rested = false
local wheel_action_proven = false
local wheel_read: { [string]: boolean } = {}

local function wheel_held(): boolean
	local how: string? = nil
	local ok, down = call("PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, WHEEL_ACTION)
	if ok and down == true then
		how = "the game's action"
		wheel_action_proven = wheel_action_proven or cam_shown
	elseif not wheel_action_proven then
		local I = (vise :: any).input
		if type(I) == "table" then
			if type(I.pad_is_down) == "function" then
				local ok_p, d = pcall(I.pad_is_down, "LB")
				if ok_p and d == true then
					how = "LB"
				end
			end
			if how == nil and type(I.is_down) == "function" then
				local ok_k, d = pcall(I.is_down, "TAB")
				if ok_k and d == true then
					how = "TAB"
				end
			end
		end
	end
	if how ~= nil and not wheel_read[how .. tostring(cam_shown)] then
		-- quiet live data: which reading works while the chest camera is the picture
		wheel_read[how .. tostring(cam_shown)] = true
		log("view: weapon wheel button read by " .. how .. (if cam_shown then " over the chest camera" else " with the chest camera resting"))
	end
	return how ~= nil
end

-- The dash camera: in a vehicle the script camera is fixed to the vehicle, in
-- its middle, ahead of and above the player's seat, and faces where the
-- vehicle faces (its pitch and roll too, as a camera on the glass would).
local OFFSET = "ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS"
local CHEST_CLEAR = 0.40 -- the camera stays this far ahead of your chest (a rider leaning forward)
local SPEED_S = 0.25 -- how often the stamp's speed and heading are read
local DASH_STAYS_S = 0.3 -- the dash camera stays this long after you stop being seated
local dash_car: string? = nil -- the vehicle the camera is fixed in
local dash_at: { number }? = nil -- the camera's place in the vehicle's own frame
local dash_want = { 0, 0, 0 } -- where it should be (you may change seats, or lean)
local dash_points = false -- the tilt is worked out from the vehicle's points: the game's own reading did not fit
local dash_decided = false
local dash_speed = 0 -- metres a second
local dash_point = 1 -- the way the vehicle heads: 1 north, clockwise to 8
local dash_read = math.huge -- seconds since the speed was read
local dash_clock = 0
local dash_fail_for = 0
local dash_gone = 0 -- seconds not seated while the dash camera is still the picture
local dash_lines, tilt_lines = 0, 0
local said_tilted = false
local car_now = table.create(9, 0) -- the vehicle's frame: where it is, its right, its front

-- Reads the vehicle's own frame from three of its points.
local function car_frame(v: string): boolean
	local ok_o, ox, oy, oz = call(OFFSET, "h,v3->v3", v, 0, 0, 0)
	local ok_r, rx, ry, rz = call(OFFSET, "h,v3->v3", v, 1, 0, 0)
	local ok_f, fx, fy, fz = call(OFFSET, "h,v3->v3", v, 0, 1, 0)
	if not (ok_o and ok_r and ok_f) or type(oz) ~= "number" or type(rz) ~= "number" or type(fz) ~= "number" then
		return false
	end
	rx, ry, rz = rx - ox, ry - oy, rz - oz
	fx, fy, fz = fx - ox, fy - oy, fz - oz
	local rl = math.sqrt(rx * rx + ry * ry + rz * rz)
	local fl = math.sqrt(fx * fx + fy * fy + fz * fz)
	if math.abs(rl - 1) > 0.05 or math.abs(fl - 1) > 0.05 then
		return false -- not an entity with a frame of its own
	end
	local f = car_now
	f[1], f[2], f[3] = ox, oy, oz
	f[4], f[5], f[6] = rx / rl, ry / rl, rz / rl
	f[7], f[8], f[9] = fx / fl, fy / fl, fz / fl
	return true
end

-- A place in the world, in the vehicle's own frame (x right, y ahead, z up).
local function in_car(x: number, y: number, z: number): (number, number, number)
	local f = car_now
	local dx, dy, dz = x - f[1], y - f[2], z - f[3]
	local ux, uy, uz = f[5] * f[9] - f[6] * f[8], f[6] * f[7] - f[4] * f[9], f[4] * f[8] - f[5] * f[7]
	return dx * f[4] + dy * f[5] + dz * f[6], dx * f[7] + dy * f[8] + dz * f[9], dx * ux + dy * uy + dz * uz
end

-- The vehicle's pitch, roll and heading from its frame, as SET_CAM_ROT takes
-- them (the heading turns first, then the pitch, then the roll).
local function frame_tilt(): (number, number, number)
	local f = car_now
	return math.asin(math.clamp(f[9], -1, 1)), math.atan2(-f[6], f[4] * f[8] - f[5] * f[7]), math.atan2(-f[7], f[8])
end

-- The worn camera: while the Nest camera of nest_wear.luau is pinned to your
-- chest, the picture comes from just in front of its lens and faces where it
-- faces. It is found by its model near your chest and used while it is on you.
local WORN_CAM: { models: { string }, lens: { number }, cam: string? } = {
	models = { "nest_wren2", "prop_am_camera_action_01a" },
	lens = { 0, 0.019, 0.060 }, -- in the camera model's own frame: 5 mm in front of the glass
	cam = nil,
}

-- The worn camera on this ped, or nil: looked for once a second while there
-- is none, and the one found checked every frame.
local function nest_find(ped: string, checking: boolean): string?
	local function on(h: string): boolean
		local ok_e, there = call("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
		if not ok_e or there ~= true then
			return false
		end
		local ok_a, yes = call("ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY", "h,h->b", h, ped)
		return ok_a and yes == true
	end
	local w = WORN_CAM.cam
	if w ~= nil then
		if on(w) then
			return w
		end
		WORN_CAM.cam = nil
		log("view: the worn camera is off you: the picture is the chest camera's again")
	end
	if not S.worn or not checking then
		return nil
	end
	local ok_p, px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok_p or type(px) ~= "number" or type(py) ~= "number" or type(pz) ~= "number" then
		return nil
	end
	for _, name in WORN_CAM.models do
		for _, mission in { true, false } do
			local ok, h = call("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", px, py, pz + 0.4, 1.0,
				vise.mm3_64(name), 0, mission)
			if ok and type(h) == "string" and vise.native.handle_valid(h) and on(h) then
				WORN_CAM.cam = h
				log("view: on the worn camera (" .. name .. "): the picture comes from its lens")
				return h
			end
		end
	end
	return nil
end

-- Where the player sits in the vehicle, and from that where the camera goes.
-- Once as the camera goes in, then once a second.
local function dash_measure(ped: string, v: string, first: boolean): boolean
	if not car_frame(v) then
		return false
	end
	local ok_p, px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok_p or type(px) ~= "number" or type(py) ~= "number" or type(pz) ~= "number" then
		return false
	end
	local sx, sy, sz = in_car(px, py, pz)
	if math.abs(sx) > 6 or math.abs(sy) > 40 or math.abs(sz) > 10 then
		return false -- not a seat of this vehicle
	end
	local y = sy + S.dash_forward
	local chest = ""
	if anchor ~= nil then
		local ok_b, bx, by, bz = call("ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE", "h,i32->v3", ped, anchor)
		if ok_b and type(bx) == "number" and type(by) == "number" and type(bz) == "number" and not (bx == 0 and by == 0 and bz == 0) then
			local _, cy, cz = in_car(bx, by, bz)
			if math.abs(cy - sy) < 1 then
				y = math.max(y, cy + CHEST_CLEAR)
				chest = string.format(", your chest %.2f ahead of it and %.2f above", cy - sy, cz - sz)
			end
		end
	end
	dash_want[1], dash_want[2], dash_want[3] = S.dash_side, y, sz + S.dash_up

	-- The game's own reading of the tilt is used if it fits the vehicle's
	-- points (the same angles, in the same order): seen once, then kept.
	local pp, pr, pyaw = frame_tilt()
	local ok_r, gp, gr, gy = call("ENTITY::GET_ENTITY_ROTATION", "h,i32->v3", v, ROT_ORDER)
	local read = ok_r and type(gp) == "number" and type(gr) == "number" and type(gy) == "number"
	local fits = read and math.abs(wrap(gy - pyaw)) < 0.03 and math.abs(gp - pp) < 0.03
	if not dash_decided and math.abs(pp) < 1.2 then
		dash_decided = true
		dash_points = not fits
	end
	-- quiet live data: the two readings, as a camera goes in and once on a slope
	local tilted = math.abs(pp) > math.rad(4) or math.abs(pr) > math.rad(4)
	if (first and tilt_lines < 2) or (tilted and not said_tilted) then
		tilt_lines += 1
		said_tilted = said_tilted or tilted
		log(string.format("view: dash camera: the vehicle's pitch, roll and heading read two ways: the game's %s, from its points %.1f %.1f %.1f degrees%s",
			if read then string.format("%.1f %.1f %.1f", math.deg(gp), math.deg(gr), math.deg(gy)) else "not read",
			math.deg(pp), math.deg(pr), math.deg(pyaw), if dash_points then ": its points are used" else ""))
	end
	if first then
		dash_lines += 1
		if dash_lines <= 8 then -- quiet live data: where seats are, to set the camera's place by
			local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", v)
			local ok_g, gx, gy2, gz = call("CAMERA::GET_GAMEPLAY_CAM_COORD", "->v3")
			local own = ""
			if ok_g and type(gx) == "number" and type(gy2) == "number" and type(gz) == "number" then
				local ex, ey, ez = in_car(gx, gy2, gz)
				own = string.format("; the game's own camera at %.2f, %.2f, %.2f", ex, ey, ez)
			end
			log(string.format("view: dash camera on in vehicle %s: your seat %.2f right, %.2f ahead, %.2f above its middle%s; the camera %.2f right, %.2f ahead, %.2f above%s",
				if ok_m then tostring(model) else "?", sx, sy, sz, chest, dash_want[1], dash_want[2], dash_want[3], own))
		else
			log("view: dash camera on")
		end
	end
	return true
end

-- The picture goes back to the chest camera, or to the game.
local function dash_end()
	if not dash_on then
		return
	end
	dash_on = false
	dash_car, dash_at = nil, nil
	cam_yaw, cam_pitch = nil, nil
	dip = DIP_S
	log("view: dash camera off")
end

-- One frame of the dash camera. false: the camera has no place in this
-- vehicle (the game's own view shows).
local function dash_frame(ped: string, v: string, dt: number, checking: boolean): boolean
	dash_fail_for = math.max(0, dash_fail_for - dt)
	local fresh = false -- the vehicle's frame was read in this frame
	if dash_car ~= v then
		if dash_fail_for > 0 then
			return false
		end
		if not dash_measure(ped, v, true) then
			dash_fail_for = 2
			return false
		end
		dash_car = v
		dash_at = { dash_want[1], dash_want[2], dash_want[3] }
		dash_read = math.huge
		fresh = true
	elseif checking then
		fresh = dash_measure(ped, v, false)
	end
	if not dash_on then
		dash_on = true
		dip = DIP_S
	end
	local at = dash_at :: { number }
	local k = math.clamp(dt * 3, 0, 1)
	for i = 1, 3 do
		at[i] += (dash_want[i] - at[i]) * k
	end
	cam_place(v, at[1], at[2], at[3], checking, S.dash_fov)

	local pitch, roll, yaw = 0, 0, 0
	local got = false
	if not dash_points then
		local ok_r, gp, gr, gy = call("ENTITY::GET_ENTITY_ROTATION", "h,i32->v3", v, ROT_ORDER)
		if ok_r and type(gp) == "number" and type(gr) == "number" and type(gy) == "number" then
			pitch, roll, yaw, got = gp, gr, gy, true
		end
	end
	if not got and (fresh or car_frame(v)) then
		pitch, roll, yaw = frame_tilt()
		got = true
	end
	if got then
		dash_read += dt
		if dash_read >= SPEED_S then
			dash_read = 0
			local ok_s, s = call("ENTITY::GET_ENTITY_SPEED", "h->f32", v)
			if ok_s and type(s) == "number" and s == s then
				dash_speed = math.abs(s)
			end
			-- the heading is counted the other way round from a compass
			dash_point = math.floor(((-math.deg(yaw)) % 360 + 22.5) / 45) % 8 + 1
		end
		pitch -= math.rad(S.dash_down)
		if S.sway > 0 and dt > 0 then
			-- the engine and the road: a small shake, more at speed
			dash_clock += dt
			local shake = (0.2 + 0.8 * math.clamp(dash_speed / 30, 0, 1)) * S.sway
			pitch += math.rad(0.05) * shake * math.sin(dash_clock * 23.2) + math.rad(0.03) * shake * math.sin(dash_clock * 57.1)
			roll += math.rad(0.04) * shake * math.sin(dash_clock * 18.2 + 1)
		end
		pitch = math.clamp(pitch, math.rad(-88), math.rad(88))
		call("CAMERA::SET_CAM_ROT", "i32,v3,i32,b->", cam, pitch, roll, yaw, ROT_ORDER, false)
	end
	cam_show(true, true, true) -- a cut, as between two cameras
	wheel_rested = false
	return true
end

-- Takes the chest camera away and gives the game its view back.
local function view_end()
	if cam ~= nil then
		local c = cam
		cam = nil
		if cam_shown then
			cam_shown = false
			pcall(vise.native.call, "CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, false, 0, true, false, 0)
		end
		local ok, exists = pcall(vise.native.call, "CAMERA::DOES_CAM_EXIST", "i32->b", c)
		if ok and exists then
			pcall(vise.native.call, "CAMERA::SET_CAM_ACTIVE", "i32,b->", c, false)
			pcall(vise.native.call, "CAMERA::DESTROY_CAM", "i32,b->", c, false)
		end
	end
	attached_to = nil
	last_yaw = nil
	WORN_CAM.cam = nil
	since_check = math.huge
	wheel_for = 0
	wheel_rested = false
	dash_on, dash_car, dash_at, dip = false, nil, nil, 0
	body_reset()
	body_of = nil
	first_person(false)
end


-- One frame of the camera: on the chest, or in a vehicle.
local function view_tick(dt: number)
	local ped = player()
	if ped == nil then
		return
	end
	cam_failed_for = math.max(0, cam_failed_for - dt)
	since_check += dt
	if cam ~= nil then
		-- The camera belongs to whichever game script was running when it was
		-- made, and goes when that script ends.
		local ok, exists = call("CAMERA::DOES_CAM_EXIST", "i32->b", cam)
		if ok and not exists then
			log("view: the game dropped the camera: making it again")
			cam = nil
			cam_shown = false
			attached_to = nil
		end
	end
	local where = whereabouts(ped)
	local walking = where == "foot"
	local car = if where == "ride" and S.dash then seated_in(ped) else nil
	if car ~= nil then
		dash_gone = 0
	elseif where == "ride" and dash_on and dash_car ~= nil and dash_gone < DASH_STAYS_S then
		-- not seated for a moment (a seat changed, a door opened): the dash
		-- camera stays a little before the picture goes to the game
		dash_gone += dt
		car = dash_car
	end
	local checking = since_check >= CHECK_S -- once a second
	if checking then
		since_check = 0
		if cam ~= nil and walking then
			first_person(true)
		end
	end
	if not walking and car == nil then
		-- dead, or getting into or out of a vehicle: the game's own view
		if dash_on then
			dash_end()
			cam_show(false, true, true)
		else
			cam_show(false)
		end
		last_yaw, cam_yaw, cam_pitch = nil, nil, nil
		return
	end
	wheel_for = if wheel_held() then WHEEL_BACK_S else math.max(0, wheel_for - dt)
	if wheel_for > 0 then
		if cam_shown then
			wheel_rests += 1
			wheel_rested = true
			cam_show(false, true, wheel_rests > 1)
		end
		last_yaw = nil
		return
	end
	if cam == nil then
		if cam_failed_for > 0 then
			return
		end
		if not cam_make(ped) then
			cam_failed_for = 10
			return
		end
		if walking then
			first_person(true)
		end
	end
	if car ~= nil then
		if not dash_frame(ped, car, dt, checking) then
			dash_end()
			cam_show(false)
		end
		last_yaw = nil
		return
	end
	dash_end()
	if body_of ~= ped then
		if body_of ~= nil then
			body_reset() -- someone else: their own chest bone
		end
		body_of = ped
	end

	local ok, pitch, _, yaw = call("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", ROT_ORDER)
	if not ok or type(pitch) ~= "number" or type(yaw) ~= "number" then
		return
	end
	local look_yaw, look_pitch = yaw, pitch
	local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", ped)
	local v = if ok_s and type(speed) == "number" then math.clamp(speed, 0, 8) else 0
	local ok_a, gun = call("WEAPON::IS_PED_ARMED", "h,i32->b", ped, GUN)
	armed = ok_a and gun == true
	local worn = nest_find(ped, checking)

	-- Which way the camera faces, and where it sits on the body.
	local x, y, z = S.side, S.forward, S.height
	local soft = math.clamp(look_pitch * PITCH_SHARE, -math.rad(S.look_down), math.rad(S.look_up))
	local hard = math.clamp(look_pitch, math.rad(-50), math.rad(70))
	local face_yaw, face_pitch = look_yaw, if S.body then soft else hard
	local ok_p, px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	local ok_h, heading = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
	if ok_p and ok_h and type(px) == "number" and type(py) == "number" and type(pz) == "number" and type(heading) == "number" then
		if checking and anchor == nil and anchor_tries < 5 and v < 0.3 then
			anchor_find(ped, px, py, pz, heading)
		end
		anchor_now = bone_track(ped, anchor, anchor_now, px, py, pz, heading, dt)
		root_now = bone_track(ped, root, root_now, px, py, pz, heading, dt)

		-- The body would not turn (a scene, a ledge): the camera follows the look.
		local far = math.abs(wrap(look_yaw - heading))
		if S.body and not armed and v < 0.3 then
			free_for = if far > math.rad(30) then free_for + dt else 0
			if not free and free_for >= 1 then
				free = true
				if not said_free then
					said_free = true
					log(string.format("view: the body did not turn to the look in %.0f s (%.0f degrees apart, standing): the camera follows the look until it does",
						free_for, math.deg(far)))
				end
			elseif free and far < math.rad(8) then
				free = false
			end
		else
			free, free_for = false, 0
		end

		local body_yaw = body_turn(ped, look_yaw, heading, v, dt)
		local want = if armed or free or not S.body then 1 else 0
		follow += (want - follow) * math.clamp(dt * 5, 0, 1)
		local chest_yaw = body_yaw + math.clamp(wrap(look_yaw - body_yaw), -TWIST_MOST, TWIST_MOST)
		face_yaw = chest_yaw + follow * wrap(look_yaw - chest_yaw)
		local lean = chest_lean()
		face_pitch = soft + follow * (hard - soft) - lean * (1 - follow)
		if lean ~= 0 and not said_lean then -- quiet live data: how far a chest leans
			lean_lo, lean_hi = math.min(lean_lo, lean), math.max(lean_hi, lean)
			lean_for += dt
			if lean_for >= 30 then
				said_lean = true
				log(string.format("view: chest lean seen from %.1f to %.1f degrees in 30 s", math.deg(lean_lo), math.deg(lean_hi)))
			end
		end

		-- quiet live data: how far the game keeps an armed body from the aim
		if armed then
			armed_for += dt
			if not said_armed and armed_for >= 1.5 then
				said_armed = true
				log(string.format("view: a gun is out: the camera follows the aim (the body is %.0f degrees from it)", math.deg(far)))
			end
		else
			armed_for = 0
		end

		-- Smoothed, as a camera on a moving body is; quicker when aiming.
		local k = math.clamp(dt * (20 + 30 * follow), 0, 1)
		local cy, cp = cam_yaw, cam_pitch
		if cy == nil or cp == nil then
			cy, cp = face_yaw, face_pitch
		else
			cy = wrap(cy + wrap(face_yaw - cy) * k)
			cp += (face_pitch - cp) * k
		end
		cam_yaw, cam_pitch = cy, cp
		face_yaw, face_pitch = cy, cp

		local a = anchor_now
		local mx, my, mz = 0, 0, 0
		if a ~= nil then
			mx, my, mz = a[1] - anchor_at[1], a[2] - anchor_at[2], a[3] - anchor_at[3]
		end
		local gap = wrap(cy - body_yaw)
		local out = S.forward + SIDE_EXTRA * math.sin(gap) ^ 2
		lift += ((if armed then 1 else 0) - lift) * math.clamp(dt * 6, 0, 1)
		-- (forward is (-sin, cos) of the way it faces, right is (cos, sin))
		x = mx - math.sin(gap) * out + math.cos(gap) * S.side
		y = my + math.cos(gap) * out + math.sin(gap) * S.side
		z = S.height + S.aim_up * lift + mz

		-- Out of any body part behind the lens: at once, and back smoothly. On a
		-- frame where the body was just turned the bones may still be where
		-- they were, so the last answer stands.
		if #guards > 0 and worn == nil then
			local steady = math.abs(wrap(body_yaw - heading)) < 0.02
			local push = if steady then guard_push(ped, px, py, pz, heading, x, y, z, gap) else push_now
			push_now = if push > push_now then push else push_now + (push - push_now) * math.clamp(dt * 8, 0, 1)
			if push_now > 0.0005 then
				x -= math.sin(gap) * push_now
				y += math.cos(gap) * push_now
			end
			guard_for += dt
			guard_most = math.max(guard_most, push_now)
			if guard_marks < #GUARD_MARKS and guard_for >= GUARD_MARKS[guard_marks + 1] then
				guard_marks += 1 -- quiet live data: how often the camera meets the body
				log(string.format("view: clip guard: the camera stepped out up to %.1f cm in %.0f s on foot (%d bones watched)",
					guard_most * 100, guard_for, #guards))
			end
		end
	end
	if worn ~= nil and car_frame(worn) then
		-- from the worn camera's lens, facing where it faces: the body's own
		-- steps, turns and leans are in the picture, nothing is added
		cam_place(worn, WORN_CAM.lens[1], WORN_CAM.lens[2], WORN_CAM.lens[3], checking)
		local wp, wr, wy = frame_tilt()
		call("CAMERA::SET_CAM_ROT", "i32,v3,i32,b->", cam, math.clamp(wp, math.rad(-88), math.rad(88)), wr, wy, ROT_ORDER, false)
		last_yaw = wy
		cam_show(true, false, wheel_rested and wheel_rests > 1)
		wheel_rested = false
		return
	end
	cam_place(ped, x, y, z, checking)
	pitch, yaw = face_pitch, face_yaw

	-- The body's movement on top.
	local roll = math.rad(S.tilt)
	if S.sway > 0 and dt > 0 then
		local gait = math.clamp(v / 6, 0, 1)
		clock_s += dt
		step_phase += dt * (1.5 + 1.5 * gait) * 2 * math.pi
		local amount = (if v > 0.3 then 0.35 + 0.65 * gait else 0) * S.sway
		-- steps: a nod twice a stride, a roll and a small turn once
		pitch += math.rad(0.55) * amount * math.sin(2 * step_phase)
		roll += math.rad(1.0) * amount * math.sin(step_phase)
		yaw += math.rad(0.40) * amount * math.cos(step_phase)
		-- breath
		pitch += math.rad(0.14) * S.sway * math.sin(clock_s * 2 * math.pi * 0.27)
		-- the picture leans into a turn, and comes back
		if last_yaw ~= nil then
			local rate = math.clamp(wrap(face_yaw - last_yaw) / dt, -4, 4) -- radians a second
			local target = -rate * math.rad(0.9) * S.sway
			lean += (target - lean) * math.clamp(dt * 6, 0, 1)
			roll += lean
		end
	end
	last_yaw = face_yaw
	pitch = math.clamp(pitch, math.rad(-88), math.rad(88))
	call("CAMERA::SET_CAM_ROT", "i32,v3,i32,b->", cam, pitch, roll, yaw, ROT_ORDER, false)
	cam_show(true, false, wheel_rested and wheel_rests > 1)
	wheel_rested = false
end

-- The stamp ------------------------------------------------------------------

local glyph_at: { [number]: number } = {}
for i = 1, #ATLAS.chars do
	glyph_at[string.byte(ATLAS.chars, i)] = i - 1
end

type Picture = { path: string, name: string, hash: number, size: number, key: string?, tries: number, wait: number }
local MAIN: Picture = { path = PICTURE, name = PICTURE_NAME, hash = vise.joaat(PICTURE_NAME), size = ATLAS.size, key = nil, tries = 0, wait = 0 }
local DASH: Picture = { path = DASH_PICTURE, name = DASH_PICTURE_NAME, hash = vise.joaat(DASH_PICTURE_NAME), size = DASH_ART.size,
	key = nil, tries = 0, wait = 0 }
local NEST: Picture = { path = NEST_PICTURE, name = NEST_PICTURE_NAME, hash = vise.joaat(NEST_PICTURE_NAME), size = NEST_ART.size,
	key = nil, tries = 0, wait = 0 }
local sprites_now = 0 -- sprites drawn in this frame
local rec_clock = 0
local last_frame = -1
local aspect = 16 / 9
local since_aspect = math.huge
local stamp_text = ""
local stamp_second = -1
local draw_failed = 0

local function picture_ready(p: Picture, dt: number): boolean
	if p.key ~= nil then
		return true
	end
	p.wait -= dt
	if p.tries >= PICTURE_TRIES or p.wait > 0 then
		return false
	end
	p.tries += 1
	p.wait = 5
	local g = (vise :: any).gameui
	if type(g) ~= "table" or type(g.picture_load) ~= "function" then
		p.tries = PICTURE_TRIES
		log("stamp: this VISE cannot load pictures: no stamp, no lens corners")
		return false
	end
	local ok, key, why = pcall(g.picture_load, p.path, p.name)
	if ok and type(key) == "string" then
		p.key = key
		log("stamp: " .. p.path .. " loaded")
		return true
	end
	if p.tries == 1 or p.tries == PICTURE_TRIES then
		log("stamp: " .. p.path .. " not loaded (" .. tostring(if ok then why else key) .. ")"
			.. (if p.tries == PICTURE_TRIES then ": giving up" else ": trying again"))
	end
	return false
end

-- One sprite: a rectangle of a picture (pixels) at a place on the screen
-- (0..1, x and y the middle).
local function sprite(p: Picture, rect: { number }, x: number, y: number, w: number, h: number, r: number, g: number, b: number, a: number)
	if draw_failed >= 20 or sprites_now >= SPRITES_MOST then
		return
	end
	sprites_now += 1
	local n = p.size
	local ok = call("GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV", SPRITE_SIG, p.key, p.hash, x, y, w, h, 0,
		r, g, b, a, (rect[1] + 0.5) / n, (rect[2] + 0.5) / n, (rect[1] + rect[3] - 0.5) / n, (rect[2] + rect[4] - 0.5) / n)
	if not ok then
		draw_failed += 1
		if draw_failed == 20 then
			log("stamp: the game takes no sprites: no stamp, no lens corners")
		end
	end
end

-- A line of the stamp, its right end at `right` (0..1) and its top at `top`.
local function text(line: string, right: number, top: number, cell_h: number)
	local advance = cell_h * 0.612 / aspect
	local cell_w = cell_h * (ATLAS.cell_w / ATLAS.cell_h) / aspect
	local x = right - advance * #line + advance / 2
	local rect = { 0, 0, ATLAS.cell_w, ATLAS.cell_h }
	for i = 1, #line do
		local at = glyph_at[string.byte(line, i)]
		if at ~= nil then
			rect[1] = (at % ATLAS.per_row) * ATLAS.cell_w
			rect[2] = ATLAS.glyph_y + (at // ATLAS.per_row) * ATLAS.cell_h
			sprite(MAIN, rect, x, top + cell_h / 2, cell_w, cell_h, 255, 255, 255, 255)
		end
		x += advance
	end
end

-- A whole word of a picture (dash.png or nest.png), where text starting at
-- `left` would stand. Gives back where the text after it starts.
local function whole_word(p: Picture, rect: { number }, left: number, top: number, cell_h: number): number
	local px = cell_h / ATLAS.cell_h / aspect -- one pixel of the picture on the screen
	local lead = (ATLAS.cell_w - ATLAS.cell_h * 0.612) / 2 -- a letter's cell is wider than its step
	sprite(p, rect, left + (rect[3] / 2 - lead) * px, top + cell_h / 2, rect[3] * px, cell_h, 255, 255, 255, 255)
	return left + (rect[3] - 2 * lead) * px
end

-- A camera's name, its right end at `right`: with nest.png loaded (`words`),
-- a word it has is one sprite; the rest are drawn a letter at a time.
local function name_line(line: string, right: number, top: number, cell_h: number, words: boolean)
	if not words then
		text(line, right, top, cell_h)
		return
	end
	local advance = cell_h * 0.612 / aspect
	local left = right - advance * #line
	local at = 1
	while true do
		local s, e = string.find(line, "%S+", at)
		if s == nil or e == nil then
			break
		end
		local w = string.sub(line, s, e)
		local rect = NEST_ART.words[w]
		local x = left + advance * (s - 1)
		if rect ~= nil then
			whole_word(NEST, rect, x, top, cell_h)
		else
			text(w, x + advance * #w, top, cell_h)
		end
		at = e + 1
	end
end

-- The Nest logo, its middle at x, y: the N as tall as the trailer's badge
-- disc (`disc`, in screen heights) was.
local function logo(x: number, y: number, disc: number)
	local d = disc / 0.7
	sprite(NEST, NEST_ART.logo, x, y, d / aspect, d, 255, 255, 255, 255)
end

-- "08-04 23:50:45 -0500", from the clock the settings name.
local function stamp_line(): string
	local T = (vise :: any).time
	if S.clock == "real" and type(T) == "table" and type(T.now) == "function" then
		local ok, now = pcall(T.now)
		if ok and type(now) == "number" then
			local second = math.floor(now)
			if second == stamp_second then
				return stamp_text
			end
			local ok_l, here = pcall(T.date, "*t", second)
			local ok_u, utc = pcall(T.date, "!*t", second)
			if ok_l and ok_u and type(here) == "table" and type(utc) == "table" then
				local off = (here.hour * 60 + here.min) - (utc.hour * 60 + utc.min)
				if here.day ~= utc.day then
					-- a day apart: the later date is ahead (a month's end counts too)
					local ahead = (here.month == utc.month and here.day > utc.day)
						or (here.month ~= utc.month and here.day < utc.day)
					if here.year ~= utc.year then
						ahead = here.year > utc.year
					end
					off += if ahead then 1440 else -1440
				end
				local sign = if off < 0 then "-" else "+"
				off = math.abs(off)
				stamp_second = second
				stamp_text = string.format("%02d-%02d %02d:%02d:%02d %s%02d%02d", here.month, here.day,
					here.hour, here.min, here.sec, sign, off // 60, off % 60)
				return stamp_text
			end
		end
	end
	local parts = {}
	for i, name in { "CLOCK::GET_CLOCK_MONTH", "CLOCK::GET_CLOCK_DAY_OF_MONTH", "CLOCK::GET_CLOCK_HOURS",
		"CLOCK::GET_CLOCK_MINUTES", "CLOCK::GET_CLOCK_SECONDS" } do
		local ok, v = call(name, "->i32")
		if not ok or type(v) ~= "number" then
			return ""
		end
		parts[i] = v
	end
	-- the game counts months from 0
	return string.format("%02d-%02d %02d:%02d:%02d %s", parts[1] % 12 + 1, parts[2], parts[3], parts[4], parts[5],
		S.game_zone)
end

-- Draws the lens corners, the haze and the stamp. Called once a game frame:
-- script sprites last one frame.
local function stamp_tick(dt: number)
	sprites_now = 0
	if not picture_ready(MAIN, dt) then
		return
	end
	since_aspect += dt
	if since_aspect >= 5 then
		since_aspect = 0
		local bw, bh = buffer.create(8), buffer.create(8)
		if call("GRAPHICS::GET_ACTUAL_SCREEN_RESOLUTION", "buf,buf->", bw, bh) then
			local w, h = buffer.readi32(bw, 0), buffer.readi32(bh, 0)
			if w >= 320 and h >= 200 and w <= 16384 and h <= 16384 then
				aspect = w / h
			end
		end
	end
	local order = if S.over_hud then 4 else 1 -- 1 is under the game's HUD, 4 the game's default
	if order ~= 4 then
		call("GRAPHICS::SET_SCRIPT_GFX_DRAW_ORDER", "i32->", order)
	end
	if dip > 0 then
		-- the picture dips to black as it changes from one camera to the other
		sprite(MAIN, ATLAS.white, 0.5, 0.5, 1.01, 1.01, 0, 0, 0, math.floor(235 * dip / DIP_S + 0.5))
		dip = math.max(0, dip - dt)
	end
	local dash = dash_on
	local art = dash and (S.dash_edges or S.stamp) and picture_ready(DASH, dt)
	if dash then
		if S.dash_edges and art then
			sprite(DASH, DASH_ART.edges, 0.5, 0.5, 1.004, 1.004, 255, 255, 255, 255)
		end
	elseif S.corners then
		sprite(MAIN, ATLAS.lens, 0.5, 0.5, 1.004, 1.004, 255, 255, 255, 255)
	end
	if S.haze > 0 then
		-- over the corners too: in the footage even the black is milky
		sprite(MAIN, ATLAS.white, 0.5, 0.5, 1.01, 1.01, 190, 235, 250, math.floor(S.haze * 255 + 0.5))
	end
	if S.stamp and dash then
		-- The dash camera's stamp: the time and its name in the top right
		-- corner with the Nest logo, as on the body camera; a REC light in the
		-- top left corner, with the speed and the heading under it.
		local cell_h = 0.0294 * S.stamp_size
		local step = cell_h * 0.612 / aspect
		local edge = 0.094 / aspect
		local top = 0.0546
		local low = top + cell_h * 1.218
		local disc = 0.0836 * S.stamp_size
		local logo_x = 1 - (0.094 + disc / 2) / aspect
		local right = logo_x - (disc / 2 + 0.030 * S.stamp_size) / aspect
		local nest = picture_ready(NEST, dt)
		local line = stamp_line()
		if line ~= "" then
			text(line, right, top, cell_h)
		end
		name_line(S.dash_label, right, low, cell_h, nest)
		if nest then
			logo(logo_x, top + cell_h * 1.14, disc)
		end
		if art then
			rec_clock += dt
			whole_word(DASH, if rec_clock % 1 < 0.5 then DASH_ART.rec_on else DASH_ART.rec_off, edge, top, cell_h)
		end
		local x = edge
		if S.speed ~= "none" then
			local n = math.floor(dash_speed * (if S.speed == "kmh" then 3.6 else 2.236936) + 0.5)
			x += step * 3 -- the number ends here, so the unit stands still
			text(tostring(math.clamp(n, 0, 999)), x, low, cell_h)
			x += step * 0.6
			if art then
				x = whole_word(DASH, if S.speed == "kmh" then DASH_ART.kmh else DASH_ART.mph, x, low, cell_h)
			else
				local unit = if S.speed == "kmh" then "KM/H" else "MPH"
				x += step * #unit
				text(unit, x, low, cell_h)
			end
			x += step * 0.9
		end
		local point = POINTS[dash_point]
		local rect = (DASH_ART :: any)[point]
		if rect ~= nil and art then
			whole_word(DASH, rect, x, low, cell_h)
		else
			text(point, x + step * #point, low, cell_h)
		end
	elseif S.stamp then
		-- Measured on the trailer frame, in screen heights: letters 0.0225
		-- tall and 0.018 apart, lines 0.0358 apart, the badge 0.0836 across
		-- and 0.094 from the right edge, the words 0.03 left of it.
		local cell_h = 0.0294 * S.stamp_size
		local disc = 0.0836 * S.stamp_size
		local badge_x = 1 - (0.094 + disc / 2) / aspect
		local right = badge_x - (disc / 2 + 0.030 * S.stamp_size) / aspect
		local top = 0.0546
		local line = stamp_line()
		if line ~= "" then
			text(line, right, top, cell_h)
		end
		local nest = picture_ready(NEST, dt)
		name_line(S.label, right, top + cell_h * 1.218, cell_h, nest)
		if nest then
			logo(badge_x, top + cell_h * 1.14, disc)
		else
			-- no nest.png: the trailer's yellow badge (its disc is nine tenths of its picture)
			local d = disc / 0.9
			sprite(MAIN, ATLAS.badge, badge_x, top + cell_h * 1.14, d / aspect, d, 255, 255, 255, 255)
		end
	end
	if order ~= 4 then
		call("GRAPHICS::SET_SCRIPT_GFX_DRAW_ORDER", "i32->", 4) -- the order is shared by every script
	end
end

-- On and off -----------------------------------------------------------------

local on = S.on
local started = false
local frame_dt = 0 -- seconds since the last new game frame

-- How fast the game ran while the body camera was on, and while it was off:
-- one vise.log line at each switch (periods of five seconds or more).
local pace = { t0 = 0, frames = 0, ticks = 0, own = 0, own_most = 0 }

local function clock(): number
	local T = (vise :: any).time
	if type(T) == "table" and type(T.clock) == "function" then
		local ok, t = pcall(T.clock)
		if ok and type(t) == "number" then
			return t
		end
	end
	return 0
end

local function pace_line()
	local span = clock() - pace.t0
	if span >= 5 and pace.ticks > 0 then
		log(string.format("pace while %s: %.1f fps, %.1f ticks a second, own work %.3f ms a tick (most %.2f), %.0f s, %d wheel rests so far",
			if on then "on" else "off", pace.frames / span, pace.ticks / span, pace.own / pace.ticks * 1000,
			pace.own_most * 1000, span, wheel_rests))
	end
	pace.t0, pace.frames, pace.ticks, pace.own, pace.own_most = clock(), 0, 0, 0, 0
end

local function switch_off()
	view_end()
	look_clear()
end

vise.on_tick(function(dt: number)
	if not vise.native.available() then
		return
	end
	local began = clock()
	if not started then
		started = true
		pace.t0 = began
		log(string.format("Nest WREN 2 and KESTREL (Neighbourhood Electronic Snitching Technology): %s (view %s, %d look values, stamp %s, key %s)",
			if on then "on" else "off until the key",
			S.view .. (if S.view == "chest" and S.dash then " and dash" else ""), #wanted,
			if S.stamp then S.clock .. " clock" else "off", if S.key == "" then "none" else S.key))
	end
	if S.key ~= "" then
		local ok, pressed = pcall(vise.input.just_pressed, S.key)
		if not ok and not warned.key then
			warned.key = true
			log("setting key: \"" .. S.key .. "\" is not a key VISE knows (" .. tostring(pressed) .. ")")
		end
		if ok and pressed then
			pace_line()
			on = not on
			log(if on then "switched on" else "switched off")
			if not on then
				switch_off()
			end
		end
	end
	-- The camera and the stamp are set once a game frame, however many ticks
	-- the frame has.
	local ok_f, frame = call("MISC::GET_FRAME_COUNT", "->i32")
	local new_frame = not (ok_f and frame == last_frame)
	frame_dt += dt
	pace.ticks += 1
	if new_frame then
		last_frame = if ok_f and type(frame) == "number" then frame else -1
		pace.frames += 1
	end
	if on then
		since_look += dt
		if since_look >= REASSERT_S then
			since_look = 0
			look_hold()
		end
		if new_frame then
			if S.view == "chest" then
				view_tick(frame_dt)
			end
			stamp_tick(frame_dt)
		end
	end
	if new_frame then
		frame_dt = 0
	end
	local took = clock() - began
	pace.own += took
	pace.own_most = math.max(pace.own_most, took)
end)

-- Gives the game its view and its picture back when the file is saved again
-- or removed. On a reload the new version starts its own on its first ticks.
vise.on_unload(function(reason: string)
	if reason == "shutdown" then
		return -- natives are unavailable, and the game is closing anyway
	end
	pace_line()
	switch_off()
	if reason == "removed" then
		local g = (vise :: any).gameui
		if type(g) == "table" and type(g.picture_release) == "function" then
			for _, p in { MAIN, DASH, NEST } do
				if p.key ~= nil then
					pcall(g.picture_release, p.key)
				end
			end
		end
	end
end)
