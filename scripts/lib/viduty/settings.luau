-- viDuty's settings, all in one place (require("viduty/settings")). Change a
-- value here and VISE reloads the mod when the file changes. Values are true
-- or false, numbers, or "text" in quotes; the defaults below play as viDuty
-- always has.
--
-- Read by dispatch.luau (when calls come) and hud.luau (how long notices
-- stay). A setting marked @placeholder is listed for what's coming: nothing
-- reads it yet, so changing it does nothing.
--
-- For tools that show these settings: the first comment line above a setting
-- is its name, the rest its help. Lines starting with @ are hints: @section
-- starts a group, @label names the setting, @range and @step bound a number,
-- @placeholder marks one nothing reads yet. @ask is a setup question; each
-- @answer under it sets the settings named after "|" at once.
local SETTINGS = {
	-- @section Police scenarios
	-- @label Expanded police scenarios
	police_scenarios = true,
	-- @label Urgent calls run on a clock
	-- Shots fired, robberies, fights and domestics get worse if you take too long:
	-- Dispatch hurries you, then the victim is hurt or the suspect walks off, and the
	-- call's rating drops a step.
	call_clock = true,
	-- @label Robberies at more stores
	-- Store robbery calls at every store where the call has been tested in the
	-- game (24/7s, gas stations, a liquor store). Off: only the 24/7 in Key Lento.
	robbery_more_stores = true,

	-- @section Backup and pursuit tactics
	-- @label Traffic unit
	backup_traffic_unit = true,
	-- @label Unmarked unit
	backup_unmarked_unit = true,
	-- @label Direct a unit ahead of a pursuit
	backup_intercept = true,

	-- @section Investigations
	-- @label Burglary reports
	call_burglary = true,
	-- @label Bank alarm calls
	call_bank_alarm = true,
	call_drug_raid = true,
	call_firearms_raid = true,
	call_contraband_raid = true,
	call_bank_heist = true,
	-- @label Bank dye pack distance
	-- Distance from the marked cash pickup before a dye pack triggers.
	-- @range 10 200
	bank_dye_pack_distance_m = 35,
	call_hostage_crisis = true,
	call_armed_standoff = true,
	first_call_kind_override = "",
	first_call_variant_override = "",
	-- @label Missing-person calls
	call_missing_person = true,

	-- @label Medical assists
	call_medical_assist = true,
	-- @label Roadside breakdowns
	call_roadside_breakdown = true,
	-- @label Fuel drive-offs
	call_fuel_driveoff = true,
	-- @label Store alarms
	call_store_alarm = true,
	-- @label Wallet thefts
	call_wallet_theft = true,
	-- @label Parcel thefts
	call_parcel_theft = true,
	-- @label Marina damage
	call_marina_damage = true,
	-- @label Found property
	call_found_property = true,

	-- @label Noise complaints
	call_noise_complaint = true,
	-- @label Missing dogs
	call_missing_pet = true,
	-- @label Street racing
	call_street_race = true,
	-- @label Fugitive searches
	call_fugitive_search = true,

	-- @section Dispatch calls
	-- @ask How busy should your shifts be?
	-- @answer Quiet: first call in 3 to 5 minutes, then one every 8 to 12. | first_call_min_s=180 first_call_max_s=300 next_call_min_s=480 next_call_max_s=720
	-- @answer Steady: first call in 2 to 3 minutes, then one every 5 to 8. | first_call_min_s=120 first_call_max_s=180 next_call_min_s=300 next_call_max_s=480
	-- @answer Busy: first call within a minute, then one every 2 to 4. | first_call_min_s=30 first_call_max_s=60 next_call_min_s=120 next_call_max_s=240

	-- @label First call, soonest
	-- How long after you go on duty the first call can come.
	-- @range 10 1800
	-- @step 10
	first_call_min_s = 120, -- seconds

	-- @label First call, latest
	-- The first call comes at a random time between the soonest and this.
	-- @range 10 1800
	-- @step 10
	first_call_max_s = 180, -- seconds

	-- @label Next call, soonest
	-- How long after a call ends the next one can come.
	-- @range 10 3600
	-- @step 10
	next_call_min_s = 300, -- seconds

	-- @label Next call, latest
	-- The next call comes at a random time between the soonest and this.
	-- @range 10 3600
	-- @step 10
	next_call_max_s = 480, -- seconds

	-- @label Time to answer a call
	-- Dispatch offers each call first: accept it (radio menu, or the answer
	-- key) or decline it. No answer in this long: another unit takes it.
	-- @range 10 120
	-- @step 5
	call_offer_s = 30, -- seconds

	-- @label After a declined call, soonest
	-- How long after you decline a call (or let it go to another unit) the
	-- next one can come.
	-- @range 10 3600
	-- @step 10
	call_declined_min_s = 240, -- seconds

	-- @label After a declined call, latest
	-- The next call comes at a random time between the soonest and this.
	-- @range 10 3600
	-- @step 10
	call_declined_max_s = 420, -- seconds

	-- @label Answer key
	-- The keyboard key for an offered call: press to accept, hold to decline.
	-- (On a controller: D-pad right to accept; double-tap D-pad down and pick Decline.)
	call_answer_key = "F11",

	-- @label Search radius
	-- How far from you Dispatch looks for a suspect.
	-- @range 60 300
	-- @step 10
	-- @placeholder: nothing reads this yet
	call_search_m = 150, -- metres

	-- @label Calls
	-- Dispatch sends calls while you're on duty: a scene to sort out at each.
	-- Off: no calls (stops and traffic stops as usual).
	calls_on = true,

	-- @label Call texts on the phone
	-- Each call's details also arrive as a text from Dispatch on your phone.
	-- They borrow the messages of one side job's contact (PP's plane deliveries)
	-- and are kept in your save. Off: no texts.
	phone_texts = true,

	-- @label Crimes you see
	-- A crime you see on patrol and step in on (a mugging, a bag snatch, a
	-- fight) becomes a full scene: talk to everyone, choices, Code 4.
	-- Off: you deal with the suspect only.
	calls_crimes_seen = true,

	-- @label Emergencies
	-- Of the calls, the share that are emergencies (a robbery, shots fired, an
	-- officer who needs help): 0 none, 1 only those.
	-- @range 0 1
	-- @step 0.05
	call_emergency_share = 0.2,

	-- @label Call distance, nearest
	-- How near you a call can be (a scene is set when you come within about
	-- 110 m of it, out of your sight).
	-- @range 45 250
	-- @step 5
	call_min_m = 100, -- metres

	-- @label Call distance, farthest
	-- How far from you a call can be.
	-- @range 60 300
	-- @step 10
	call_max_m = 260, -- metres

	-- @section Look
	-- @ask How should viDuty look on screen?
	-- @answer Light bar: a thin light bar at the top, words on the world, gold for what matters. | ui_style="lightbar"
	-- @picture look-lightbar
	-- @answer Panels: dark panels with coloured chips and the game's pink. | ui_style="panels"
	-- @picture look-panels
	-- @answer Bodycam: the screen as your body camera shows it, with a REC stamp, focus brackets and captions. | ui_style="bodycam"
	-- @picture look-bodycam
	-- @answer Classic: only the game's own cards, tip box and lists. | ui_style="classic"
	-- @picture look-classic

	-- @label Look
	-- How viDuty's screens look: "lightbar" (the light bar on top, words on the
	-- world), "panels" (dark panels and chips), "bodycam" (a body camera's
	-- view: a REC stamp, focus brackets, captions) or "classic" (the game's own
	-- cards, tip box and lists, no screens of viDuty's own).
	-- @options lightbar | panels | bodycam | classic
	ui_style = "lightbar",

	-- @label Radio lines on screen
	-- What Dispatch and the units say, written on the left as they say it.
	ui_radio_log = true,

	-- @section Notices
	-- @ask How long should messages stay on screen?
	-- @answer Short: for quick readers. | notice_big_s=4 notice_card_s=5 notice_tip_s=7
	-- @answer Normal: the usual timing. | notice_big_s=6 notice_card_s=8 notice_tip_s=10
	-- @answer Long: time to read every word. | notice_big_s=9 notice_card_s=12 notice_tip_s=15

	-- @label Headlines stay
	-- How long going on or off duty and a booking sheet stay on screen.
	-- @range 2 30
	notice_big_s = 6, -- seconds

	-- @label Call cards stay
	-- How long a Dispatch call's card stays on screen.
	-- @range 2 30
	notice_card_s = 8, -- seconds

	-- @label Answers stay
	-- How long an answer (ID, frisk, licence, plate check) stays in the tip box.
	-- @range 2 30
	notice_tip_s = 10, -- seconds

	-- @section Keys
	-- @label On or off duty
	-- The key that puts you on or off duty.
	-- @placeholder: nothing reads this yet
	duty_key = "F8",

	-- @label Traffic stop key
	-- With your lights on: pull over the car ahead. During the stop: stop it now,
	-- have it follow you to a better spot, or give the next loudspeaker command.
	-- Turning your lights off lets the car go. (On a controller: tap D-pad down.)
	traffic_key = "T",

	-- @section Patrol radar
	-- @label Show patrol radar
	-- Show the target's speed in the pull-over prompt and its speed at the start of the stop in the plate check.
	traffic_radar = true,

	-- @label Show radar in kilometres per hour
	-- Off displays miles per hour.
	traffic_radar_metric = false,

	-- @label Radar and plate reader on screen
	-- On duty in a police car: the radar unit (the target's and the fastest car's speed
	-- ahead and behind, yours, the road's limit) and the plate reader's front and rear
	-- cameras, at the bottom right. Off: the reader's last read stays on the duty display.
	dash_units = true,
	-- @label Radar and plate reader size
	-- @range 0.6 1.4
	-- @step 0.1
	dash_scale = 1.0,

	-- @section Pursuits
	-- @label Fast getaway driving
	-- A car that runs from you drives like a getaway: fast, round traffic and
	-- through red lights. Off: it flees like any other driver.
	pursuit_fast_driving = true,

	-- @label Getaway speed
	-- How fast a runner aims to drive, in metres a second (30 is about 67 mph);
	-- each one is a little faster or slower.
	-- @range 20 60
	-- @step 1
	pursuit_speed = 30, -- m/s

	-- @label Search when you lose them
	-- Lose a runner and a search area shows on your map: find the car in it
	-- and the chase is back on. Off: a runner you lose has got away.
	pursuit_search = true,

	-- @label Search time
	-- How long the search lasts before they've got away.
	-- @range 30 600
	-- @step 10
	pursuit_search_s = 120, -- seconds

	-- @label Backup joins pursuits
	-- A chase asks for a patrol unit, lights and siren, to join it.
	pursuit_backup = true,

	-- @label Dispatcher calls the direction
	-- The dispatcher says which way the runner is heading, and the street now
	-- and then.
	pursuit_calls = true,

	-- @label Radio: backup, transport, ambulance
	-- The key for the radio: backup, a transport unit for someone cuffed, or an
	-- ambulance for someone hurt (on a controller: double-tap D-pad down).
	radio_key = "F5",

	-- @label Partner officer
	-- Offer a ride-along officer in Dispatch > More. You start each shift solo.
	partner_enabled = true,

	-- @label Partner: radio updates
	partner_radio = true,

	-- @label Partner: distance behind you on foot (metres)
	-- @range 1 5
	partner_follow_m = 2,

	-- @label Partner: recall distance when left behind (metres)
	-- @range 40 200
	partner_recall_m = 70,

	-- @label Partner: minimum time between radio updates (seconds)
	-- @range 5 60
	partner_radio_gap_s = 15,

	-- @label Backup: chase the car in a pursuit
	-- In a car chase every backup unit goes for the fleeing car itself, lights
	-- and siren on, and its officers get out where the car stops; off, they
	-- follow your car.
	backup_chase = true,

	-- @label Backup: the game's own chase driving
	-- Near the fleeing car, units use the game's own pursuit driving; off (or
	-- when the game drops it), they follow the fleeing car as they follow yours.
	backup_chase_task = true,

	-- @label Pursuits: units think for themselves
	-- In a car chase each backup unit takes its own job: one stays on the car,
	-- one backs it up, others take parallel roads or cut it off ahead, and a
	-- unit that's stuck backs out. Off: every unit follows the fleeing car.
	pursuit_unit_brain = true,

	-- @label Pursuits: units try a PIT
	-- On a straight road at moderate speed, late in a chase, the unit right
	-- behind the fleeing car tries to spin it out by tapping its rear corner.
	pursuit_unit_pit = true,

	-- @label Pursuits: units ask for spikes and a roadblock
	-- In a long car chase the units ask for a spike strip (after 45 s), then a
	-- roadblock (after 90 s), as if you had asked on the radio.
	pursuit_unit_tools = true,

	-- @label Backup: officers who fight well
	-- Officers who join a fight get the game's best combat ability and a fair
	-- aim; off, they fight as the game made them.
	backup_combat_tune = true,

	-- @label Backup: units come when you're shot at
	-- Someone shooting near you while no backup is with you or on its way: a
	-- patrol unit is sent Code 3 on its own (at most every 5 minutes); off, only
	-- when you ask.
	backup_auto_shots = true,

	-- @label Backup: arm the officers
	-- Officers are given the game's own police weapons (patrol: pistol; an SUV's
	-- passenger: a shotgun too; tactical: carbines; the log says what they got);
	-- off, they come as the game made them.
	backup_arm = true,

	-- @label Backup: a patrol unit takes your prisoner
	-- Asking for a transport while a patrol unit is with you: that unit puts
	-- your prisoner in its own car and takes them in (no wagon is sent).
	backup_take_prisoner = true,

	-- @label Backup: officers cuff who you leave
	-- Someone on the ground (gave up, caught, or downed in a fight) whom you
	-- leave for a while: an officer cuffs them and their unit takes them in.
	backup_takedown = true,

	-- @label Backup: officers give first aid
	-- Anyone the officers shoot (suspect or bystander): an officer kneels by
	-- them, gives first aid and calls an ambulance; suspects are cuffed first.
	backup_first_aid = true,

	-- @label Hold back traffic where a chase stopped
	-- Cars coming up to the car a chase stopped, and to the units round it,
	-- are halted short of it instead of queuing into you and pushing through.
	scene_traffic = true,

	-- @label Held traffic pulls over to the side
	-- Once held, those cars ease to the kerb so units, ambulances and tow
	-- trucks get past.
	scene_traffic_aside = true,

	-- @label Handcuffs you can see
	-- Anyone cuffed wears the game's handcuff model on their wrists (only the
	-- look: the cuffing is the game's either way).
	visible_cuffs = true,

	-- @label Cuffing with the game's police arrest
	-- Cuffing is the game's own police arrest, the one its cops use: the game lines
	-- you both up and puts the cuffs on. Off (or if the game won't run it for you):
	-- the short cuffing clip from before.
	arrest_game_anims = true,

	-- @label Escort holds them by the arm
	-- Escort keeps them right at your left side, walking with their own cuffed walk at your
	-- pace (run and sprint when you do). Off: they follow you on their own and can trail behind.
	escort_hold = true,

	-- @label Your hand on their arm while you escort
	-- While you lead someone on foot, your upper body holds their arm with the game's own arrest
	-- hold; your legs walk as ever. Never with a weapon in your hand or in a vehicle.
	escort_grip = true,
	-- Shot or beaten on duty you go down hurt instead of dying: a unit and an ambulance
	-- come code three; hold Backspace or B to give up.
	-- @label Officer down instead of dying on duty
	officer_down = true,

	-- @label Police Profile (how corrupt you are)
	-- On duty the game's Criminal Profile shows your Police Profile: bribes, pocketed
	-- finds and force the person didn't call for make it worse, clean work makes it
	-- better, and people treat you by it. Off: no profile, people as before.
	police_profile = true,

	-- @label Backup: spike strips in a car chase
	-- In a car chase the radio offers a spike strip: a unit lays one across the
	-- road ahead of the runner, its tyres burst when it drives over, and the
	-- officer pulls the strip after.
	backup_spikes = true,

	-- @label Spike strip: pieces
	-- The game's strip comes in short pieces; this many lie end to end across
	-- the road.
	-- @range 1 9
	spikes_pieces = 5,

	-- @label Spike strip: piece spacing (m)
	-- How far apart the pieces lie (about one piece's length).
	-- @range 0.3 4
	-- @step 0.1
	spikes_piece_m = 1.1,

	-- @label Spike strip: turn (degrees)
	-- Added to the road's heading for each piece; at 90 they lie across the road.
	-- @range 0 180
	spikes_turn = 90,

	-- @section Map
	-- @label Map blips
	-- viDuty's blips on the minimap and the pause map: calls, suspects, backup
	-- units, your patrol car and the police stations.
	map_blips = true,

	-- @label Police stations on the map
	-- The stations you book people at, on the map while you're on duty.
	map_stations = true,

	-- @label GPS routes
	-- A GPS route to a call or a station when one comes up.
	map_routes = true,
	-- @label Calls on the map
	-- A circle where a Dispatch call's suspect was; once you're close, a red
	-- blip on them instead.
	map_calls = true,
	-- @label Locker rooms at police stations
	-- A "Locker room" prompt at every police station: start and end your shift
	-- there, and pick your uniform, patrol car and gear.
	duty_at_stations = true,
	-- @label Go on duty only at a police station
	-- On: shifts start in a station's locker room (F8 sets a waypoint to the
	-- nearest one). Off: F8 puts you on duty anywhere, as before.
	duty_station_only = true,
	-- @label People treat you as an officer
	-- On duty, people don't panic or turn on you for having a weapon out or
	-- for standing near them, and what you do isn't reported as a crime.
	-- Gunfire and fights still make them react. Off: they treat you as they
	-- treat Jason or Lucia.
	duty_cop_presence = true,
	-- @label Call circle size
	-- How big the circle round a call is.
	-- @range 20 200
	-- @step 10
	map_call_radius_m = 60, -- metres

	-- @section People
	-- @label Running and fighting
	-- How often people run or fight instead of stopping: 1 is normal, 0 means
	-- everyone stops, 2 doubles the chances.
	-- @range 0 2
	-- @step 0.1
	-- @placeholder: nothing reads this yet
	resist_odds = 1.0,

	-- @section Duty kit
	-- @label Uniform
	-- Going on duty puts you in your agency's uniform; off duty, your own
	-- clothes go back on.
	kit_uniform = true,

	-- @label Patrol car
	-- Going on duty on foot brings your agency's patrol car to the nearest road.
	kit_car = true,

	-- @label Dispatch greeting
	-- Dispatch greets you by your agency's name when you go on duty.
	kit_greeting = true,

	-- @label Layered uniform (Key Lento, Ambrosia)
	-- Those two towns have only desk and boat officers: on, a street
	-- officer's clothes go on first (to cover your own) and the desk officer's
	-- shirt over them; off, the boat officer's uniform alone.
	kit_layer_desk_over_boat = true,

	-- @label Agency
	-- Whose uniform and car you get: "auto" for the agency whose area you
	-- stand in, or one agency always: "vcpd" (Vice City), "vbpd" (Vice Beach),
	-- "vdpd" (Vice-Dale), "hapd" (Hamlet), "capd" (Capri), "klpd" (Key Lento),
	-- "abpd" (Ambrosia), "pgpd" (Port Gellhorn), "kcso" (Kelly County),
	-- "lcso" (Leonard County), "lxso" (Lummox County), "mcso" (Mariana County),
	-- "lhp" (Highway Patrol).
	kit_agency = "auto",

	-- @section Plate reader
	-- @label Plate reader in your patrol car
	-- Reads the plates of the cars around your police car by itself and beeps on a hit:
	-- a stolen car, a wanted or suspended owner, no insurance, an expired registration.
	reader_on = true,
	-- @label Plate reader: one read in this many is a hit
	-- @range 4 400
	reader_hit_one_in = 45,
	-- @label Plate reader: seconds between hits, at least
	-- @range 0 600
	reader_quiet_s = 75,
	-- @label Plate reader: range in metres
	-- @range 10 40
	reader_range_m = 24,

	-- @section Police computer
	-- @label Police computer
	-- The computer in your patrol car: the call, people and plates you checked,
	-- recent stops, tickets and arrests, BOLOs and your shift.
	computer_on = true,

	-- @label Police computer key
	-- Opens and closes the computer while you're in your patrol car or next to
	-- it (on a controller: the radio menu's "Police computer").
	computer_key = "F7",

	-- @label Police computer reach
	-- How close to your patrol car you need to be to use it on foot.
	-- @range 2 15
	-- @step 1
	computer_near_m = 6, -- metres

	-- @label Police computer locks your controls
	-- While it's open you can't shoot, aim, drive, walk or use the phone: only
	-- the computer's buttons and pause work.
	computer_lock_controls = true,

	-- @label Records
	-- Keeps a record of everyone you check, the plates you run, your stops,
	-- tickets, arrests, BOLOs and shifts, saved between sessions.
	records_on = true,

	-- @label Records: people kept
	-- The most people on record; the ones not seen for longest go first.
	-- @range 10 80
	-- @step 5
	records_people_max = 40,

	-- @label Records: vehicles kept
	-- @range 10 80
	-- @step 5
	records_vehicles_max = 40,

	-- @label Records: log lines kept
	-- @range 20 120
	-- @step 10
	records_log_max = 60,

	-- @label Records: BOLOs kept
	-- @range 4 24
	-- @step 1
	records_bolo_max = 12,

	-- @label Records: most of the save they may take
	-- viDuty's parts share one save of 64 KiB; past this, the people and
	-- vehicles not seen for longest are let go first.
	-- @range 8 40
	-- @step 4
	records_storage_kib = 28,

	-- @label Records: seconds between routine saves
	-- Tickets, arrests, bookings and going off duty save right away.
	-- @range 15 300
	-- @step 15
	records_save_s = 60,

	-- @section Living world
	-- @ask How alive should the city be?
	-- @answer Calm: a crime now and then, little radio traffic. | world_crime_min_s=300 world_crime_max_s=600 world_unit_min_s=300 world_unit_max_s=600 world_chatter_min_s=90 world_chatter_max_s=240
	-- @answer Lively: the usual. | world_crime_min_s=150 world_crime_max_s=330 world_unit_min_s=150 world_unit_max_s=360 world_chatter_min_s=45 world_chatter_max_s=120
	-- @answer Busy: something going on most of the time. | world_crime_min_s=75 world_crime_max_s=180 world_unit_min_s=90 world_unit_max_s=200 world_chatter_min_s=25 world_chatter_max_s=70

	-- @label Living world
	-- Crimes happen around you on patrol, other units drive to their own calls and
	-- the radio carries the city's traffic. Off: a quiet city.
	world_on = true,

	-- @label Crimes you witness
	-- A mugging, a fight, a purse snatch or a reckless driver, ahead of you. Drive
	-- past and it plays out; step in (lights, stop, get out, Order) and it's yours.
	world_crimes_on = true,

	-- @label Crimes, soonest
	-- @range 30 1800
	-- @step 10
	world_crime_min_s = 150, -- seconds

	-- @label Crimes, latest
	-- @range 30 3600
	-- @step 10
	world_crime_max_s = 330, -- seconds

	-- @label Crimes, nearest
	-- A crime starts at least this far from you.
	-- @range 10 60
	world_crime_near_m = 25, -- metres

	-- @label Crimes, farthest
	-- @range 30 120
	world_crime_far_m = 75, -- metres

	-- @label Reckless drivers, nearest
	-- A car on the road is picked to drive recklessly at least this far from you.
	-- @range 20 80
	world_reckless_near_m = 35, -- metres

	-- @label Reckless drivers, farthest
	-- @range 40 130
	world_reckless_far_m = 120, -- metres

	-- @label Reckless drivers: cars of the mod's own
	-- A reckless driver is a car and driver the mod makes up the road (like the cars
	-- around you), not one taken from the street.
	world_reckless_made = false,

	-- @label Hit and run: how often a reckless driver hits a parked car
	-- @range 0 1
	-- Now and then a reckless driver swerves into a parked car well away from you and
	-- drives on: a hit and run (0 = only by accident).
	world_hit_run_chance = 0.3,

	-- @label Crimes apart
	-- The next crime is at least this far from the last one.
	-- @range 0 500
	-- @step 10
	world_crime_apart_m = 150, -- metres

	-- @label Stepping in: lights
	-- Your lights or siren on this close to a crime makes it yours.
	-- @range 10 100
	world_step_in_lights_m = 45, -- metres

	-- @label Stepping in: on foot
	-- @range 5 40
	world_step_in_foot_m = 15, -- metres

	-- @label Stepping in: stopping
	-- Your car stopped this close to a crime makes it yours.
	-- @range 5 40
	world_step_in_stop_m = 20, -- metres
	world_step_in_after_s = 4, -- seconds: standing or stopped close counts as stepping in only after a crime's first moments (or once you close in)

	-- @label Suspects who run
	-- The share of suspects who run when you step in (0 to 1).
	-- @range 0 1
	-- @step 0.05
	world_run_odds = 0.4,

	-- @label Suspects who fight
	-- The share who fight you instead, when you're on foot (0 to 1).
	-- @range 0 1
	-- @step 0.05
	world_fight_odds = 0.12,

	-- @label Other units
	-- Police cars on their own calls, lights on, sometimes passing you.
	world_units_on = true,

	-- @label Other units, soonest
	-- @range 30 1800
	-- @step 10
	world_unit_min_s = 150, -- seconds

	-- @label Other units, latest
	-- @range 30 3600
	-- @step 10
	world_unit_max_s = 360, -- seconds

	-- @label Radio chatter
	-- Units and Dispatch talking about things elsewhere. It never talks over a line to you.
	world_chatter_on = true,

	-- @label Other units' replies
	-- Other units answering Dispatch in their own voices. Off: you hear Dispatch only.
	world_chatter_units = false,

	-- @label Chatter, soonest
	-- @range 10 1800
	-- @step 5
	world_chatter_min_s = 45, -- seconds

	-- @label Chatter, latest
	-- @range 10 3600
	-- @step 5
	world_chatter_max_s = 120, -- seconds

	-- @label While you're busy
	-- On a call, a stop or a chase, crimes, units and chatter come this many times less often.
	-- @range 1 10
	-- @step 0.5
	world_busy_factor = 3.0,
}

return SETTINGS
