-- viDuty: the Dispatch calls (require("viduty/calls")), as data for the
-- scene engine (lib/viduty/scene.luau). Each kind has variants; a call
-- picks one by weight.
--
-- A variant:
--   anchor   the role of the person the call is placed on (a person on foot
--            100-260 m from you); say: the card's text ({anchor} describes them)
--   cast     roles, in order ("witness?" = only if someone is around);
--            labels: what each is called on screen
--   place    {metres, degrees} from the anchor for the pair at the heart of it
--   acts     what each does before you come ("argue suspect", "cower suspect",
--            "sit_hurt suspect", "lie", "drunk", "walk_away", "fight victim",
--            "watch suspect", "stand", "wander"); arrive: what they do when you
--            come ("come" = to you; "run"/"attack" = the suspect resists)
--   hint     the On scene tip
--   guilty   false: the suspect did nothing (the right call is to let them go)
--   lies     the suspect's story is a lie: Confront them shows once a proof is found
--   proof    the clue keys that let you confront them
--   find     what the frisk finds (find_charge: the charge with it)
--   warrant  a list: one is on their ID
--   lines    per role: what, who, hurt, story, confess, deny, warned, bye,
--            back; extra = own rows {key, row, text, clue?, does?}; a list
--            is one picked per call. {suspect}, {Suspect_he}, {victim_his},
--            {item}, {way}... are filled in from the scene.
--   clues    key -> what goes in the summary when found (<role>_what,
--            <role>_who, <role>_hurt, frisk, warrant, way, confessed, items')
--   items    things on the ground: a world prompt, its text and its clue
--            needs = the clue that reveals the prompt and map marker
--            suspect_runs = the suspect flees when the evidence is found
--   required_clues are checked when the call is graded
--   odds     arrive_run, arrive_fight, confess, confront_run, id_run
--   back     chance a let-go suspect comes back for the victim
--   right    outcome -> good/fair/poor (else RIGHT_GUILTY / RIGHT_INNOCENT)
--   car      the call is about a car: {car} / {car_a} ("a Karin Asterope GZ") is one
--            seen near the place (else a common one), {plate3} part of a plate;
--            an extra row with does = "bolo" puts a lookout out for it on the radio
--            (bolo_end / bolo_plain: its last clip / the clip without a car; bolo_line: the line)
--   at_car   a crash: the nearest empty parked car within 35 m of the place is the
--            call's car; crash = true: hazards on, engine smoking; tyre = a burst
--            tyre; door = an open door; alarm = true: its alarm goes off; no such
--            car, no call (Dispatch picks again). by_car: roles that stand by it.
--            Items with at_car = true lie by the car.
--   extra rows: title = a result shown under that title (a breath test), not a
--            quote; resolves = an outcome when picked (resolve_words: the line);
--            does = "ems": an ambulance for them
--   must     row key -> a note: a row that should have been picked (one step
--            off the rating, the note in the summary when it wasn't)
--   extra rows: needs = a clue key that must be found first
--   no_suspect + resolve_rows: a scene with nobody to arrest, over when one of
--            those rows is picked.
local Calls = {}

Calls.LABELS = { suspect = "Suspect", victim = "Victim", witness = "Witness", caller = "Caller", bystander = "Bystander" }

Calls.RIGHT_GUILTY = { arrested = "good", cited = "good", warned = "fair", let_go = "poor", escaped = "poor", dead = "poor",
	cleared = "poor" }
Calls.RIGHT_INNOCENT = { arrested = "poor", cited = "poor", warned = "good", let_go = "good", escaped = "fair", dead = "poor",
	cleared = "good" }
-- A call with nobody to arrest: looking after people is the job.
Calls.RIGHT_CARE = { cleared = "good", let_go = "good", warned = "good", escaped = "fair", arrested = "poor", cited = "poor", dead = "poor" }
Calls.OUTCOME_WORDS = { arrested = "was arrested", cited = "was given a ticket", warned = "was warned and let go",
	let_go = "was let go", escaped = "got away", dead = "died at the scene", cleared = "was looked after" }
Calls.RATING_WORDS = { good = "Good work.", fair = "It'll do.", poor = "That could have gone better." }

local SERIOUS = { arrested = "good", cited = "poor", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" }
local MINOR = { arrested = "fair", cited = "good", warned = "good", let_go = "fair", escaped = "fair", dead = "poor", cleared = "fair" }

Calls.KINDS = {
	shoplifter = {
		title = "Shoplifter",
		code = 2,
		weight = 3,
		fines = { { "Shoplifting", 250 }, { "Disorderly conduct", 150 } },
		variants = {
			-- The clerk caught them at the door and won't let go of the argument.
			held = {
				weight = 3,
				anchor = "caller",
				say = "A store clerk is holding a shoplifter outside the store. The clerk: {anchor}.",
				cast = { "caller", "suspect", "witness?" },
				labels = { caller = "Clerk", witness = "Shopper" },
				place = { suspect = { 1.7, 0 } },
				acts = { caller = "argue suspect", suspect = "argue caller", witness = "watch suspect" },
				arrive = { caller = "come" },
				hint = "The clerk is holding the suspect at the door. Hear the clerk out, then deal with the suspect.",
				guilty = true,
				lies = true,
				proof = { "frisk", "witness_what" },
				find = "a watch with the shop's tag still on",
				find_charge = "shoplifting",
				find_clue = "A watch with the shop's tag, in {suspect_his} jacket",
				odds = { arrive_run = 0.12, confess = 0.55, confront_run = 0.5 },
				lines = {
					caller = {
						what = { "{Suspect_he} put a watch in {suspect_his} jacket and walked right past the till. I stopped {suspect_him} at the door.",
							"I watched {suspect_him} on the camera. A watch, into the jacket, out the door. I caught up with {suspect_him} here." },
						who = "That's {suspect_him} right there. {Suspect}, the one I'm holding.",
						extra = { { key = "s_charges", row = "Ask if the store wants charges",
							text = { "Yes. We prosecute every shoplifter. Store policy.", "I just want the watch back. And {suspect_him} banned." } } },
					},
					suspect = {
						story = { "I didn't take anything! This is harassment.", "I was going to pay! I forgot it was in my pocket." },
						confess = "Okay, okay. I took the watch. I'm sorry, alright?",
						deny = { "I don't know what you're on about. Check the cameras!", "Get off me! I'm not saying anything." },
						warned = "Yeah, yeah. I'm going.",
					},
					witness = {
						what = "I saw {suspect_him} by the counter. {Suspect_he} slipped something into {suspect_his} jacket.",
						who = "{Suspect}. The one the clerk's holding.",
					},
				},
				clues = {
					caller_what = "The clerk saw {suspect_him} pocket a watch",
					witness_what = "A shopper saw {suspect_him} hide something",
					frisk = "A watch with the shop's tag, in {suspect_his} jacket",
					confessed = "{Suspect_he} admitted taking the watch",
				},
			},
			-- They walked off: a description from the clerk, then find them.
			walked = {
				weight = 2,
				anchor = "caller",
				say = "A shoplifter walked out of a store with goods. The clerk waits outside: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Clerk" },
				acts = { caller = "stand", suspect = "walk_away" },
				arrive = { caller = "come" },
				hint = "The shoplifter walked off. Get a description from the clerk, then find them.",
				guilty = true,
				lies = true,
				proof = { "frisk", "caller_who" },
				find = "two phone chargers still in the box",
				find_charge = "shoplifting",
				find_clue = "Two phone chargers, still boxed, on {suspect_him}",
				odds = { confess = 0.5, confront_run = 0.6 },
				lines = {
					caller = {
						what = "{Suspect_he} grabbed two phone chargers off the shelf and walked straight out. Didn't even run.",
						who = { "{Suspect}. Went {way}, a minute or two ago.", "It was {suspect}. Off {way}, walking." },
						who_row = "Ask for a description",
					},
					suspect = {
						story = { "Chargers? What chargers? I'm just walking.", "I haven't been in any store. I was at the bus stop." },
						confess = "Fine. They're in my bag. Happy now?",
						deny = "You can't prove anything.",
						warned = "Whatever. I'm going.",
					},
				},
				clues = {
					caller_what = "The clerk saw {suspect_him} take two chargers",
					caller_who = "The clerk described {suspect}, heading {way}",
					frisk = "Two phone chargers, still boxed, on {suspect_him}",
					confessed = "{Suspect_he} admitted taking the chargers",
				},
			},
			-- The clerk has the wrong person: they have a receipt.
			receipt = {
				weight = 1,
				anchor = "caller",
				say = "A store clerk is holding a suspected shoplifter outside the store. The clerk: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Clerk" },
				place = { suspect = { 1.7, 0 } },
				acts = { caller = "argue suspect", suspect = "argue caller" },
				arrive = { caller = "come" },
				hint = "The clerk is holding someone. Hear both sides.",
				guilty = false,
				find = "a watch and the receipt for it, paid this morning",
				find_clue = "A receipt for the watch, paid this morning",
				lines = {
					caller = {
						what = "{Suspect_he}'s wearing one of our watches and won't show me a receipt. I'm not letting {suspect_him} go.",
						who = "{Suspect}. Right here.",
					},
					suspect = {
						story = { "I bought it this morning! The receipt's in my pocket, but {caller_he} won't even look.",
							"I paid for this! Search me if you want, the receipt's on me." },
						warned = "Thank you. Finally someone listens.",
					},
				},
				clues = {
					caller_what = "The clerk says {suspect_he} has an unpaid watch",
					suspect_story = "{Suspect_he} says {suspect_he} has a receipt",
					frisk = "A receipt for the watch, paid this morning",
				},
			},
		},
	},

	disturbance = {
		title = "Disturbance",
		code = 2,
		weight = 3,
		fines = { { "Disorderly conduct", 150 }, { "Disturbing the peace", 200 } },
		variants = {
			-- Shouting at a stranger; the witness saw who started it.
			shouting = {
				weight = 3,
				anchor = "suspect",
				say = "{Anchor} is shouting at a passer-by in the street.",
				cast = { "suspect", "victim", "witness?" },
				labels = { victim = "Passer-by" },
				place = { victim = { 1.8, 0 } },
				acts = { suspect = "argue victim", victim = "plead suspect", witness = "watch suspect" },
				arrive = { witness = "come" },
				hint = "Someone is shouting at a passer-by. Separate them and find out who started it.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "victim_what" },
				right = MINOR,
				back = 0.35,
				odds = { arrive_fight = 0.05, confess = 0.6, confront_run = 0.2 },
				lines = {
					victim = {
						what = { "I don't even know {suspect_him}! {Suspect_he} started screaming that I bumped into {suspect_him}.",
							"I was just walking past and {suspect_he} went off at me. I didn't do anything." },
						who = "{Suspect}. {Suspect_he}'s been at it for ten minutes.",
						back = "{Suspect_he}'s back! Keep {suspect_him} away from me!",
					},
					witness = {
						what = "{Suspect_he} came out of nowhere yelling at that poor {victim_man}. Nobody touched {suspect_him}.",
						who = "{Suspect}. The loud one.",
					},
					suspect = {
						story = { "{Victim_he} shoved me! Look at {victim_him}, acting all innocent.", "This is none of your business, officer." },
						confess = "Alright. I lost my temper. I'm sorry.",
						deny = "Whatever. I'm done talking to you.",
						warned = "Fine. I'm leaving.",
					},
				},
				clues = {
					victim_what = "The passer-by says {suspect} started it",
					witness_what = "A witness says nobody touched {suspect_him}",
					confessed = "{Suspect_he} admitted losing {suspect_his} temper",
				},
			},
			-- Drunk and spoiling for a fight.
			drunk_aggro = {
				weight = 2,
				anchor = "suspect",
				say = "{Anchor} is drunk and threatening people outside a bar.",
				cast = { "suspect", "victim", "witness?" },
				labels = { victim = "Bar worker" },
				place = { victim = { 2.0, 0 } },
				acts = { suspect = "argue victim", victim = "watch suspect", witness = "watch suspect" },
				arrive = { victim = "come" },
				hint = "A drunk is threatening people. Calm it down before it turns into a fight.",
				guilty = true,
				lies = true,
				proof = { "victim_what", "frisk" },
				find = "an open bottle of rum",
				find_charge = "public intoxication",
				find_clue = "An open bottle of rum in {suspect_his} jacket",
				odds = { arrive_fight = 0.2, confess = 0.4, confront_run = 0.3 },
				back = 0.3,
				lines = {
					victim = {
						what = "We threw {suspect_him} out for starting on people. Now {suspect_he}'s out here threatening everyone who walks past.",
						who = "{Suspect}. Can't miss {suspect_him}, {suspect_he}'s the loud one.",
						back = "{Suspect_he}'s back again! Officer!",
					},
					witness = {
						what = "{Suspect_he} swung at a guy a minute ago. Missed, thank God.",
					},
					suspect = {
						story = { "I'm not drunk. I had two beers. Leave me alone.", "They threw me out for nothing! I want my money back!" },
						confess = "Okay, maybe I had a few. I'll go home.",
						deny = "You want a piece too?",
						warned = "Yeah, yeah. Going home.",
						extra = { { key = "s_drinks", row = "Ask how much they've had", text = { "Two. Maybe nine. Who's counting?", "I'm fine! I'm totally fine." }, clue = "drinks" } },
					},
				},
				clues = {
					victim_what = "The bar threw {suspect_him} out for starting on people",
					witness_what = "A witness saw {suspect_him} swing at someone",
					frisk = "An open bottle of rum in {suspect_his} jacket",
					drinks = "{Suspect_he} is clearly drunk",
				},
			},
			-- It's turning into a fight as you get there.
			boiling_over = {
				weight = 1,
				anchor = "suspect",
				say = "Two people are arguing in the street and it's getting physical.",
				cast = { "suspect", "victim", "witness?" },
				labels = { victim = "Other party" },
				place = { victim = { 1.6, 0 } },
				acts = { suspect = "argue victim", victim = "argue suspect", witness = "watch suspect" },
				arrive = { suspect = "fight victim", witness = "come" },
				hint = "They're fighting! Break it up: Order the one throwing punches.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "victim_what" },
				odds = { confess = 0.5 },
				lines = {
					victim = {
						what = "{Suspect_he} hit me! Out of nowhere! You saw it!",
						who = "{Suspect}, the one who swung at me.",
						hurt = "My jaw... I'll live.",
					},
					witness = {
						what = "They were arguing about a parking space, then {suspect} threw the first punch.",
					},
					suspect = {
						story = "{Victim_he} got in my face. I defended myself.",
						confess = "Yeah, I hit {victim_him}. {Victim_he} had it coming.",
						deny = "Self-defence. Ask anyone.",
					},
				},
				clues = {
					victim_what = "The other party says {suspect} hit first",
					witness_what = "A witness saw {suspect} throw the first punch",
					confessed = "{Suspect_he} admitted hitting {victim_him}",
				},
			},
		},
	},

	drunk = {
		title = "Drunk in public",
		code = 2,
		weight = 2,
		fines = { { "Public intoxication", 100 }, { "Disorderly conduct", 150 } },
		variants = {
			staggering = {
				weight = 2,
				anchor = "suspect",
				say = "{Anchor} is drunk and bothering people.",
				cast = { "suspect", "caller?" },
				labels = { suspect = "Drunk", caller = "Caller" },
				acts = { suspect = "drunk", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "A drunk is bothering people. Talk to them and decide: home, a ticket or a cell.",
				guilty = true,
				find = "a half-empty bottle of vodka",
				find_charge = "public intoxication",
				find_clue = "A half-empty bottle of vodka",
				right = { arrested = "good", cited = "good", warned = "good", let_go = "fair", escaped = "fair", dead = "poor", cleared = "fair" },
				lines = {
					caller = {
						what = "{Suspect_he}'s been stumbling about asking everyone for money. Nearly fell into the road twice.",
						who = "{Suspect}. Can barely stand.",
					},
					suspect = {
						story = { "Officer! My friend! Hey, have you seen my car keys?", "I'm just walking home, offisher. Walking home." },
						warned = "Okay okay okay. Home. Going home.",
						extra = { { key = "s_drinks", row = "Ask how much they've had", text = { "Just... two. Or seven.", "A couple. Of bottles. Hah!" }, clue = "drinks" } },
					},
				},
				clues = {
					caller_what = "{Suspect_he} nearly fell into the road",
					drinks = "{Suspect_he} is very drunk",
					frisk = "A half-empty bottle of vodka",
				},
			},
			-- Out cold on the ground: wake them or get them an ambulance.
			passed_out = {
				weight = 2,
				anchor = "victim",
				no_suspect = true,
				resolve_rows = { "s_ems", "s_wake_ok" },
				say = "A person is lying on the ground, not moving. Possibly drunk: {anchor}.",
				cast = { "victim", "caller?" },
				labels = { victim = "Person on the ground", caller = "Caller" },
				acts = { victim = "lie", caller = "watch victim" },
				arrive = { caller = "come" },
				hint = "Someone is out cold. Check on them: wake them, or call an ambulance.",
				lines = {
					caller = {
						what = "{Victim_he}'s been lying there twenty minutes. I could smell the booze from here, but {victim_he} won't wake up.",
					},
					victim = {
						what = "Mmh... wha...",
						hurt = { "My head... I hit my head when I fell.", "I'm... I'm fine. Just sleeping." },
						extra = { { key = "s_wake_ok", row = "Help them up", text = { "Whoa. Okay. I'm up. I'm going home, I promise.", "Thanks... I'll get a taxi." }, does = "wake", mood = "thanks" } },
					},
				},
				clues = {
					caller_what = "{Victim_he} had been lying there twenty minutes",
					victim_hurt = "{Victim_he} hit {victim_his} head falling",
				},
			},
			-- A belligerent drunk.
			belligerent = {
				weight = 1,
				anchor = "suspect",
				say = "{Anchor} is drunk and shouting at traffic.",
				cast = { "suspect", "caller?" },
				labels = { suspect = "Drunk", caller = "Caller" },
				acts = { suspect = "drunk", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "A drunk shouting at traffic. Careful, this one wants a fight.",
				guilty = true,
				find = "two open cans of beer",
				find_charge = "public intoxication",
				find_clue = "Two open cans of beer",
				odds = { arrive_fight = 0.3 },
				lines = {
					caller = { what = "{Suspect_he} kicked a car that stopped at the lights. Now {suspect_he}'s screaming at everyone." },
					suspect = {
						story = { "What're YOU looking at?", "Cops! Always the cops!" },
						warned = "Pfft. Fine.",
					},
				},
				clues = {
					caller_what = "{Suspect_he} kicked a car at the lights",
					frisk = "Two open cans of beer",
				},
			},
		},
	},

	wanted = {
		title = "Wanted person",
		code = 2,
		weight = 2,
		fines = { { "Disorderly conduct", 150 } },
		variants = {
			sighting = {
				weight = 3,
				anchor = "suspect",
				say = "A caller recognised {anchor}, wanted for {charge}, near you.",
				vars = { charge = { "burglary", "assault", "car theft", "robbery", "failure to appear" } },
				warrant_var = "charge",
				cast = { "suspect", "caller" },
				labels = { caller = "Caller" },
				acts = { suspect = "wander", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "The caller is waiting for you. Check the suspect's ID before you do anything else.",
				guilty = true,
				lies = true,
				proof = { "warrant" },
				odds = { id_run = 0.3, confess = 0.3, confront_run = 0.5 },
				right = SERIOUS,
				lines = {
					caller = {
						what = "I saw {suspect_his} face on the news. Wanted for {charge}. I'm sure it's {suspect_him}.",
						who = "{Suspect}. {Suspect_he}'s still hanging around over there.",
					},
					suspect = {
						story = { "Wanted? Me? You've got the wrong person.", "I'm just waiting for a friend. What's this about?" },
						confess = "...Alright. Yeah. It's me.",
						deny = "That's not me! That's someone else!",
					},
				},
				clues = {
					caller_what = "The caller recognised {suspect_him} from the news",
					warrant = "A warrant for {charge} on {suspect_his} ID",
					confessed = "{Suspect_he} admitted who {suspect_he} is",
				},
			},
			-- The caller got it wrong.
			mistaken = {
				weight = 1,
				anchor = "suspect",
				say = "A caller says {anchor} is wanted for robbery and is near you.",
				cast = { "suspect", "caller" },
				labels = { caller = "Caller" },
				acts = { suspect = "wander", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "The caller is waiting for you. Check the ID before anything else.",
				guilty = false,
				lines = {
					caller = {
						what = "That's the robber from the news, I'd swear on it. Same face, same build.",
						who = "{Suspect}. Arrest {suspect_him}!",
					},
					suspect = {
						story = { "Robbery? I've never been in trouble in my life.", "I get that a lot. I just have one of those faces." },
						warned = "No problem, officer. Have a good day.",
					},
				},
				clues = {
					caller_what = "The caller is sure it's the robber from the news",
					suspect_story = "{Suspect_he} says {suspect_he}'s never been in trouble",
				},
			},
		},
	},

	shots = {
		title = "Shots fired",
		code = 3,
		-- The response clock (scene.luau, CLOCK_*): too slow and what you find is worse.
		clock = { cost = { "hurt", "gone" }, warn = "More callers about the shots. Step it up." },
		weight = 1,
		fines = { { "Discharging a firearm", 500 } },
		emergency = true,
		variants = {
			-- The shooter walked off; the victim is hurt.
			fled = {
				weight = 2,
				anchor = "victim",
				say = "Shots fired. One person is hurt. The shooter left on foot.",
				cast = { "victim", "suspect", "witness" },
				labels = { suspect = "Shooter" },
				acts = { victim = "sit_hurt", suspect = "walk_away", witness = "watch victim" },
				arrive = { witness = "come" },
				hint = "Someone has been shot. Check on the victim, get a description, find the shooter.",
				guilty = true,
				lies = true,
				proof = { "frisk", "witness_who", "victim_who" },
				find = "a pistol with a warm barrel",
				find_charge = "assault with a deadly weapon",
				find_clue = "A pistol with a warm barrel",
				right = SERIOUS,
				odds = { confess = 0.3, confront_run = 0.6 },
				items = { { prompt = "Look: shell casings", title = "Shell casings", text = "Three spent 9 mm casings on the pavement.", clue = "casings" } },
				lines = {
					victim = {
						what = "{Suspect_he} just started shooting! Over nothing! I think I'm hit... my leg.",
						who = "{Suspect}. {Suspect_he} walked off like nothing happened.",
						hurt = "My leg... it's bleeding a lot. Please, an ambulance.",
					},
					witness = {
						what = "Bang bang bang. I hit the ground. When I looked up {suspect_he} was walking off.",
						who = "{Suspect}. Went {way}, not even running.",
					},
					suspect = {
						story = { "Shots? I heard fireworks, that's all.", "I was nowhere near here." },
						confess = "{Victim_he} had it coming. {Victim_he} knows what {victim_he} did.",
						deny = "You've got nothing on me.",
					},
				},
				clues = {
					victim_what = "The victim was shot in the leg",
					victim_who = "The victim described {suspect}",
					witness_who = "A witness saw {suspect} walk off {way}",
					casings = "Three 9 mm casings at the scene",
					frisk = "A pistol with a warm barrel",
					confessed = "{Suspect_he} admitted the shooting",
				},
			},
			-- The shooter is still there and turns on you.
			still_there = {
				weight = 1,
				anchor = "suspect",
				say = "{Anchor} fired shots in the street and is still there.",
				cast = { "suspect", "victim?" },
				labels = { suspect = "Shooter" },
				place = { victim = { 3.0, 0 } },
				acts = { suspect = "argue victim", victim = "cower suspect" },
				arrive = { victim = "come" },
				draws = true,
				hint = "The shooter is still there! Take cover, call backup.",
				guilty = true,
				find = "a pistol with a warm barrel",
				find_charge = "discharging a firearm",
				find_clue = "A pistol with a warm barrel",
				right = SERIOUS,
				odds = { arrive_fight = 0.6, arrive_run = 0.2 },
				items = { { prompt = "Look: shell casings", title = "Shell casings", text = "Spent casings on the road. Several shots.", clue = "casings" } },
				lines = {
					victim = {
						what = "{Suspect_he} was waving a gun around and firing in the air! I thought I was dead!",
						who = "{Suspect}! The one with the gun!",
					},
					suspect = {
						story = "I was just letting off steam.",
					},
				},
				clues = {
					victim_what = "{Suspect_he} was firing into the air",
					casings = "Spent casings in the road",
					frisk = "A pistol with a warm barrel",
				},
			},
			-- Fireworks, not shots.
			fireworks = {
				weight = 1,
				anchor = "suspect",
				say = "Reports of shots fired near you. Several bangs heard.",
				cast = { "suspect", "caller?" },
				labels = { caller = "Caller" },
				acts = { suspect = "wander", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "Bangs reported. Find out what they were.",
				guilty = true,
				find = "a bag of fireworks and a lighter",
				find_charge = "illegal fireworks",
				find_clue = "A bag of fireworks and a lighter",
				right = MINOR,
				items = { { prompt = "Look: burnt paper", title = "Burnt paper", text = "Burnt-out firework tubes. Not shell casings.", clue = "fireworks" } },
				lines = {
					caller = { what = "Bang, bang, bang! Right there. It was {suspect_him}, I saw sparks.", who = "{Suspect}." },
					suspect = {
						story = { "It was just fireworks! It's a celebration!", "Bangs? Oh. Yeah. That was me. Fireworks." },
						warned = "Okay, okay, no more fireworks.",
					},
				},
				clues = {
					caller_what = "The caller saw sparks",
					fireworks = "Burnt firework tubes, not casings",
					frisk = "A bag of fireworks",
				},
			},
		},
	},

	officer = {
		title = "Officer needs help",
		code = 3,
		clock = { cost = {}, warn = "The officers are still fighting the suspect. They need you there now." },
		weight = 1,
		emergency = true,
		fines = { { "Disorderly conduct", 150 } },
		variants = {
			fight = {
				weight = 1,
				anchor = "suspect",
				say = "Two officers are fighting {anchor} and need a hand.",
				cast = { "suspect" },
				acts = { suspect = "stand" },
				arrive = { suspect = "attack" },
				officers = true,
				hint = "Officers are fighting the suspect. Help them get {suspect_him} down.",
				guilty = true,
				right = SERIOUS,
				lines = {
					suspect = { story = "Get your hands off me!" },
				},
				clues = {},
			},
		},
	},

	robbery = {
		title = "Robbery in progress",
		code = 3,
		clock = { cost = { "hurt", "gone" }, warn = "The caller is still on the line about the robbery. Step it up." },
		weight = 2,
		emergency = true,
		fines = { { "Theft", 500 } },
		variants = {
			-- Hands up in front of the robber as you arrive.
			in_progress = {
				weight = 3,
				anchor = "victim",
				say = "Robbery in progress. A person is being robbed in the street right now.",
				vars = { item = { "phone", "wallet", "handbag", "watch" } },
				cast = { "victim", "suspect", "witness?" },
				labels = { suspect = "Robber" },
				place = { suspect = { 1.5, 0 } },
				acts = { victim = "cower suspect", suspect = "argue victim", witness = "watch suspect" },
				arrive = { victim = "come" },
				hint = "A robbery right in front of you! Stop the robber.",
				guilty = true,
				lies = true,
				proof = { "frisk", "victim_who", "witness_what" },
				find = "a {item} that isn't {suspect_his}",
				find_charge = "robbery",
				find_clue = "The victim's {item}, on {suspect_him}",
				right = SERIOUS,
				odds = { arrive_run = 0.55, arrive_fight = 0.1, confess = 0.35, confront_run = 0.5 },
				lines = {
					victim = {
						what = "{Suspect_he} came up behind me and demanded my {item}. Said {suspect_he} had a knife!",
						who = "{Suspect}! {Suspect_he} took my {item}!",
						hurt = "No... no, I'm okay. Just shaking.",
					},
					witness = {
						what = "{Suspect_he} cornered that {victim_man} and grabbed {victim_his} {item}. I called you straight away.",
						who = "{Suspect}.",
					},
					suspect = {
						story = { "I didn't rob nobody. We were just talking.", "{Victim_he} owes me money. I was getting what's mine." },
						confess = "Alright! Here, take it. Take the {item}.",
						deny = "I'm not going back inside!",
					},
				},
				clues = {
					victim_what = "The victim was robbed of {victim_his} {item}",
					victim_who = "The victim named {suspect} as the robber",
					witness_what = "A witness saw the robbery",
					frisk = "The victim's {item}, on {suspect_him}",
					confessed = "{Suspect_he} gave the {item} back",
				},
			},
			-- It just happened: the robber is walking off, the victim is hurt.
			just_happened = {
				weight = 2,
				anchor = "victim",
				say = "A person was just robbed and hurt. The robber left on foot.",
				vars = { item = { "phone", "wallet", "bag" } },
				cast = { "victim", "suspect", "witness?" },
				labels = { suspect = "Robber" },
				acts = { victim = "sit_hurt", suspect = "walk_away", witness = "watch victim" },
				arrive = { witness = "come" },
				hint = "The victim is hurt and the robber is getting away. Check on the victim, get a description.",
				guilty = true,
				lies = true,
				proof = { "frisk", "victim_who", "witness_who", "trail" },
				required_clues = { "victim_hurt", "trail" },
				items = { { prompt = "Check the robber's route", title = "Robbery trail",
					needs = "victim_who", at = 14, lead = "The victim marked where the robber went.",
					text = "The victim's belongings were scattered along this path.", clue = "trail" } },
				find = "a {item} that isn't {suspect_his}",
				find_charge = "robbery",
				find_clue = "The victim's {item}, on {suspect_him}",
				right = SERIOUS,
				odds = { confess = 0.3, confront_run = 0.6 },
				lines = {
					victim = {
						what = "{Suspect_he} punched me and took my {item}. Just like that.",
						who = "{Suspect}. Went {way}.",
						hurt = "{Suspect_he} hit me in the face. I'm dizzy.",
					},
					witness = {
						what = "I saw the whole thing. One punch, grabbed the {item}, walked off.",
						who = "{Suspect}. Off {way}, walking fast.",
					},
					suspect = {
						story = "I was nowhere near here. Got the wrong guy.",
						confess = "Fine. It's in my pocket.",
						deny = "Prove it!",
					},
				},
				clues = {
					victim_what = "The victim was punched and robbed of {victim_his} {item}",
					victim_hurt = "The victim reported dizziness after being punched",
					victim_who = "The victim described {suspect}",
					witness_who = "A witness saw {suspect} leave {way}",
					trail = "Belongings were found along the route the victim described",
					frisk = "The victim's {item}, on {suspect_him}",
					confessed = "{Suspect_he} admitted the robbery",
				},
			},
		},
	},

	domestic = {
		title = "Domestic disturbance",
		code = 2,
		clock = { cost = { "escalate", "gone" }, warn = "The neighbour says it's getting louder. Step it up." },
		weight = 2,
		fines = { { "Disorderly conduct", 150 }, { "Disturbing the peace", 200 } },
		variants = {
			-- A neighbour called; the victim says it's fine but the bruise says otherwise (2026-12-16).
			covered_up = {
				weight = 2,
				anchor = "witness",
				opposite = true,
				say = "A neighbour heard a fight next door and now it's gone quiet. The neighbour: {anchor}.",
				cast = { "witness", "victim", "suspect" },
				labels = { witness = "Neighbour" },
				place = { victim = { 6.0, 30 }, suspect = { 7.5, 40 } },
				acts = { witness = "stand", victim = "stand", suspect = "watch victim" },
				arrive = { witness = "come" },
				hint = "The victim may not tell you the truth with their partner listening. Hear the neighbour, then look closer.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "victim_hurt" },
				right = SERIOUS,
				back = 0.4,
				odds = { confess = 0.3, confront_run = 0.25 },
				lines = {
					witness = {
						what = { "Shouting, then a thud against the wall, then nothing. I've heard it before. I didn't want to call, but...",
							"I heard {suspect} screaming and something smash. Then it went quiet. That scared me more." },
						who = "{Suspect}. The one watching us now.",
					},
					victim = {
						what = { "Nothing happened. We had words, that's all. Really.", "It's fine. The neighbours are nosy." },
						who = "Nobody did anything.",
						hurt = "It's... I walked into a door. Fine. {Suspect_he} grabbed my arm. Please don't tell {suspect_him} I said.",
					},
					suspect = {
						story = { "We were watching TV. Somebody's wasting your time.", "We had a disagreement. It's over. You can go." },
						confess = "I grabbed {victim_him}. I lost it. I didn't mean to hurt {victim_him}.",
						deny = "You've got nothing. {Victim_he} told you it was fine.",
						warned = "Fine. I'll go for a walk.",
					},
				},
				clues = {
					witness_what = "The neighbour heard a thud and then silence",
					victim_hurt = "Fresh bruises on the victim's arm",
					confessed = "{Suspect_he} admitted grabbing {victim_him}",
				},
			},
			-- Someone got hurt; two stories that don't match.
			pushed = {
				weight = 2,
				anchor = "victim",
				opposite = true,
				say = "Neighbours report screaming and a crash. One person may be hurt.",
				cast = { "victim", "suspect", "witness?" },
				labels = { witness = "Neighbour" },
				place = { suspect = { 2.2, 0 } },
				acts = { victim = "sit_hurt suspect", suspect = "argue victim", witness = "watch suspect" },
				arrive = { witness = "come" },
				hint = "Two stories, one person hurt. Talk to everyone before you decide.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "victim_what" },
				right = SERIOUS,
				back = 0.5,
				odds = { confess = 0.35, confront_run = 0.25 },
				lines = {
					victim = {
						what = { "{Suspect_he} pushed me. I hit the door frame. It's not the first time.", "We were arguing and {suspect_he} shoved me. Hard." },
						who = "{Suspect}. My partner.",
						hurt = "My arm. I landed on it. I think it's broken.",
						back = "{Suspect_he}'s back! Please, don't let {suspect_him} near me!",
					},
					witness = {
						what = "I heard screaming and a crash, then I saw {suspect_him} standing over {victim_him}.",
						who = "{Suspect}. Always shouting, that one.",
					},
					suspect = {
						story = { "{Victim_he} tripped. I didn't touch {victim_him}.", "{Victim_he}'s being dramatic. {Victim_he} fell, that's all." },
						confess = "I... I pushed {victim_him}. I didn't mean for {victim_him} to fall.",
						deny = "I'm not saying another word.",
						warned = "Fine. I'll go to my brother's.",
					},
				},
				clues = {
					victim_what = "The victim says {suspect} pushed {victim_him}",
					victim_hurt = "The victim's arm may be broken",
					witness_what = "A neighbour saw {suspect} standing over the victim",
					confessed = "{Suspect_he} admitted pushing {victim_him}",
				},
			},
			-- Shouting only: nobody hurt.
			verbal = {
				weight = 2,
				anchor = "suspect",
				opposite = true,
				say = "A couple is shouting at each other in the street.",
				cast = { "suspect", "victim", "witness?" },
				labels = { suspect = "Partner", victim = "Partner", witness = "Neighbour" },
				place = { victim = { 1.8, 0 } },
				acts = { suspect = "argue victim", victim = "argue suspect", witness = "watch suspect" },
				hint = "A couple is arguing. Calm them down and make sure nobody is in danger.",
				guilty = true,
				right = MINOR,
				back = 0.25,
				lines = {
					victim = {
						what = "{Suspect_he} spent our rent money! Again!",
						who = "{Suspect}. Who else?",
						back = "Oh great, {suspect_he}'s back.",
					},
					witness = { what = "They do this every weekend. Never gets physical, just loud." },
					suspect = {
						story = "It's a private matter, officer. We're just talking. Loudly.",
						warned = "Okay. I'll take a walk and cool off.",
					},
				},
				clues = {
					victim_what = "An argument about money",
					witness_what = "A neighbour says it never gets physical",
				},
			},
		},
	},

	fight = {
		title = "Street fight",
		code = 2,
		clock = { cost = { "hurt", "gone" }, warn = "More callers: the fight is getting worse. Step it up." },
		weight = 2,
		fines = { { "Disorderly conduct", 150 }, { "Affray", 300 } },
		variants = {
			-- Thrown out of a bar and still swinging; the bouncer saw it all (2026-12-16).
			bar = {
				weight = 2,
				anchor = "suspect",
				say = "A fight outside a bar. Staff threw two people out and they're still at it.",
				cast = { "suspect", "victim", "witness?", "bystander?" },
				labels = { victim = "Other fighter", witness = "Bouncer", bystander = "Drinker" },
				place = { victim = { 1.6, 0 } },
				acts = { suspect = "fight victim", victim = "fight suspect", witness = "watch suspect", bystander = "watch victim" },
				arrive = { witness = "come" },
				after_fight = "face",
				hint = "A bar fight. Stop it, hear the bouncer, then find out who started it.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "bystander_what" },
				right = { arrested = "good", cited = "good", warned = "fair", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				odds = { arrive_fight = 0.1, confess = 0.35, confront_run = 0.3 },
				lines = {
					victim = {
						what = { "{Suspect_he} threw a bottle at me over the pool table! I just shoved {suspect_him} off.",
							"I was sitting at the bar minding my own business and {suspect_he} came at me." },
						who = "{Suspect}. Drunk as anything.",
						hurt = "Cut my hand on the glass. I'll live.",
					},
					witness = {
						what = { "{Suspect} started it inside. Swung at the other one, so we threw them both out. Then {suspect_he} went again.",
							"I've had {suspect_him} on the door before. {Suspect_he} threw the first punch, I saw it." },
						who = "{Suspect}. I'll be barring {suspect_him}.",
					},
					bystander = {
						what = "Something about a spilled drink. {Suspect} swung first, then it all went off.",
					},
					suspect = {
						story = { "The bouncer's got it in for me. Ask anyone in there!", "{Victim_he} took my seat. Then {victim_he} pushed me." },
						confess = "Alright, I swung first. I'd had a few. I'm sorry.",
						deny = "I want a lawyer.",
						warned = "Fine. I'm going home.",
					},
				},
				clues = {
					victim_what = "The other fighter says {suspect} started it",
					witness_what = "The bouncer saw {suspect} throw the first punch",
					bystander_what = "A drinker saw {suspect} swing first",
					confessed = "{Suspect_he} admitted swinging first",
				},
			},
			-- Two people fighting when you get there.
			brawl = {
				weight = 3,
				anchor = "suspect",
				say = "Two people are fighting in the street.",
				cast = { "suspect", "victim", "witness?", "bystander?" },
				labels = { victim = "Other fighter" },
				place = { victim = { 1.5, 0 } },
				acts = { suspect = "fight victim", victim = "fight suspect", witness = "watch suspect", bystander = "watch victim" },
				arrive = { witness = "come" },
				after_fight = "face",
				hint = "A fight! Order them to stop, then find out who started it.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "bystander_what" },
				right = { arrested = "good", cited = "good", warned = "fair", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				odds = { confess = 0.4, confront_run = 0.3 },
				lines = {
					victim = {
						what = "{Suspect_he} jumped me! I was defending myself!",
						who = "{Suspect}. {Suspect_he} started it.",
						hurt = "I'm alright. Bloody nose, that's all.",
					},
					witness = {
						what = "{Suspect} threw the first punch. The other one was just trying to get away.",
						who = "{Suspect}, the one who started it.",
					},
					bystander = {
						what = "It started over a spilled drink, I think. {Suspect} swung first.",
					},
					suspect = {
						story = { "{Victim_he} started it! Ask anyone!", "{Victim_he} looked at me funny. Then {victim_he} swung at me." },
						confess = "Okay. I swung first. But {victim_he} was asking for it.",
						deny = "I'm the victim here!",
					},
				},
				clues = {
					victim_what = "The other fighter says {suspect} started it",
					witness_what = "A witness saw {suspect} throw the first punch",
					bystander_what = "A bystander saw {suspect} swing first",
					confessed = "{Suspect_he} admitted swinging first",
				},
			},
			-- One-sided: the victim is down, the attacker is still on them.
			beating = {
				weight = 1,
				anchor = "suspect",
				say = "Someone is being beaten up in the street.",
				cast = { "suspect", "victim", "witness?" },
				labels = { suspect = "Attacker" },
				place = { victim = { 1.5, 0 } },
				acts = { suspect = "fight victim", victim = "fight suspect", witness = "watch suspect" },
				arrive = { witness = "come" },
				after_fight = "face",
				hint = "Someone is being beaten! Stop the attacker.",
				guilty = true,
				lies = true,
				proof = { "witness_what", "victim_what" },
				right = SERIOUS,
				odds = { arrive_run = 0.4, confess = 0.3, confront_run = 0.5 },
				lines = {
					victim = {
						what = "{Suspect_he} just started hitting me. I don't even know {suspect_him}.",
						who = "{Suspect}.",
						hurt = "My ribs... I can't breathe properly.",
					},
					witness = { what = "{Suspect_he} kept hitting {victim_him} even when {victim_he} was down." },
					suspect = {
						story = "{Victim_he} owed me. Simple as that.",
						confess = "Yeah, I hit {victim_him}. So what?",
						deny = "Never touched {victim_him}.",
					},
				},
				clues = {
					victim_what = "The victim says {suspect} attacked {victim_him} for no reason",
					victim_hurt = "The victim may have broken ribs",
					witness_what = "A witness saw {suspect} keep hitting the victim",
					confessed = "{Suspect_he} admitted the attack",
				},
			},
		},
	},

	suspicious = {
		title = "Suspicious person",
		code = 2,
		weight = 2,
		fines = { { "Loitering", 100 }, { "Trespassing", 250 } },
		variants = {
			-- Looking into parked cars.
			casing_cars = {
				weight = 2,
				anchor = "suspect",
				say = "{Anchor} is looking into parked cars and trying door handles.",
				cast = { "suspect", "caller" },
				labels = { caller = "Resident" },
				acts = { suspect = "wander", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "Someone is trying car doors. Watch them, then talk to them.",
				guilty = true,
				lies = true,
				proof = { "frisk", "caller_what" },
				find = "a slim jim and a screwdriver",
				find_charge = "possession of burglary tools",
				find_clue = "A slim jim and a screwdriver",
				right = { arrested = "good", cited = "fair", warned = "fair", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				odds = { arrive_run = 0.2, confess = 0.4, confront_run = 0.5 },
				lines = {
					caller = {
						what = "{Suspect_he}'s been going car to car, pulling on the handles. My neighbour's car was done last week.",
						who = "{Suspect}.",
					},
					suspect = {
						story = { "I lost my car. I'm looking for it. They all look the same.", "Just walking. Is that a crime now?" },
						confess = "Okay. I was looking for an unlocked one. I didn't take anything.",
						deny = "Those tools are for work.",
						warned = "Okay. I'm going.",
					},
				},
				clues = {
					caller_what = "The resident saw {suspect_him} trying car doors",
					frisk = "A slim jim and a screwdriver",
					confessed = "{Suspect_he} admitted looking for an unlocked car",
				},
			},
			-- Nothing to it.
			innocent = {
				weight = 2,
				anchor = "suspect",
				say = "{Anchor} has been hanging around a house for an hour. The caller is worried.",
				cast = { "suspect", "caller" },
				labels = { caller = "Resident" },
				acts = { suspect = "wander", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "Probably nothing, but check. Talk to the resident and the person.",
				guilty = false,
				find = "house keys, a phone and a bus ticket",
				lines = {
					caller = {
						what = "{Suspect_he}'s been walking up and down for an hour, looking at the houses. I don't like it.",
						who = "{Suspect}.",
					},
					suspect = {
						story = { "I'm waiting for my friend. {Caller_he}'s late. As always.", "I locked myself out. My roommate's on the way with the keys." },
						warned = "No worries. Thanks, officer.",
					},
				},
				clues = {
					caller_what = "The resident is worried by {suspect_him}",
					suspect_story = "{Suspect_he} has a plain reason to be there",
				},
			},
			-- A warrant, and they run.
			wanted = {
				weight = 1,
				anchor = "suspect",
				say = "{Anchor} is acting suspiciously near a closed shop.",
				vars = { charge = { "burglary", "theft" } },
				warrant_var = "charge",
				cast = { "suspect", "caller?" },
				labels = { caller = "Caller" },
				acts = { suspect = "wander", caller = "watch suspect" },
				arrive = { caller = "come" },
				hint = "Someone hanging around a closed shop. Check them out.",
				guilty = true,
				lies = true,
				proof = { "warrant" },
				odds = { arrive_run = 0.15, id_run = 0.45 },
				right = SERIOUS,
				lines = {
					caller = { what = "{Suspect_he} keeps looking in the windows of the shop. It closed an hour ago." },
					suspect = {
						story = "Window shopping. Free country.",
						confess = "Fine. You got me.",
						deny = "That warrant's a mistake!",
					},
				},
				clues = {
					caller_what = "The caller saw {suspect_him} at the shop windows",
					warrant = "A warrant for {charge} on {suspect_his} ID",
				},
			},
		},
	},
	hitrun = {
		title = "Hit and run",
		code = 3,
		weight = 2,
		fines = { { "Leaving the scene of a collision", 500 }, { "Careless driving", 300 } },
		variants = {
			-- The driver didn't stop: someone hurt, the car described, a lookout to put out.
			fled = {
				weight = 3,
				anchor = "caller",
				car = true,
				no_suspect = true,
				resolve_rows = { "s_bolo" },
				must = { s_bolo = "No lookout went out for the car." },
				say = "A pedestrian was hit by a car that didn't stop. The caller is with them: {anchor}.",
				cast = { "caller", "victim", "witness?" },
				labels = { caller = "Caller", victim = "Pedestrian", witness = "Witness" },
				place = { victim = { 2.5, 40 } },
				acts = { caller = "watch victim", victim = "sit_hurt", witness = "watch victim" },
				arrive = { caller = "come" },
				hint = "A driver hit someone and drove off. See to the pedestrian, get the car, put out a lookout.",
				items = { { prompt = "Look: broken glass", title = "Broken glass", text = "Headlight glass and a piece of grille. Off {car_a}, by the look of it.", clue = "glass" } },
				right = { cleared = "good", dead = "poor" },
				lines = {
					caller = {
						what = { "{Car_a} came round the corner way too fast and hit {victim_him}. Never even braked. Then it was gone, heading {way}.",
							"I heard the bang and turned round. {Victim_he} was on the ground and {car_a} was speeding off {way}." },
						who = { "{Car_a}. I didn't get the plate, it was too quick.", "It was {car_a}. The front's got to be smashed in." },
						who_row = "Ask about the car",
						extra = { { key = "s_bolo", row = "Put out a lookout for the car", needs = "caller_who", does = "bolo",
							text = "Thank you. I hope you find them." } },
					},
					victim = {
						what = { "I was crossing... I had the green man. It just came out of nowhere.", "I didn't see it. I heard the engine and then I was on the ground." },
						hurt = { "My leg. I can't put any weight on it.", "My hip... and my arm. I went over the bonnet." },
					},
					witness = {
						what = "{Car_a}, going way over the limit. It clipped {victim_him} and kept going.",
						extra = { { key = "s_plate", row = "Ask if they got the plate", text = "Part of it. It started with {plate3}.", clue = "plate" } },
					},
				},
				clues = {
					caller_what = "The caller saw {victim_him} hit; the car went {way}",
					caller_who = "The car: {car_a}, front end damaged",
					victim_hurt = "{Victim_he} was hurt: leg and hip",
					witness_what = "A witness saw {car_a} speeding",
					plate = "The plate starts {plate3}",
					glass = "Headlight glass from {car_a}",
				},
			},
			-- The driver came back on foot and says it wasn't their fault.
			came_back = {
				weight = 2,
				anchor = "caller",
				car = true,
				say = "A pedestrian was hit by a car. The driver left and has come back. The caller: {anchor}.",
				cast = { "caller", "victim", "suspect", "witness?" },
				labels = { caller = "Caller", victim = "Pedestrian", suspect = "Driver", witness = "Witness" },
				place = { victim = { 2.5, 40 }, suspect = { 4.0, -60 } },
				acts = { caller = "watch suspect", victim = "sit_hurt", suspect = "face victim", witness = "watch suspect" },
				arrive = { caller = "come" },
				hint = "The driver came back. Hear the caller, see to the pedestrian, then the driver.",
				guilty = true,
				lies = true,
				proof = { "caller_what", "witness_what", "frisk" },
				find = "the keys to {car_a}, and a crumpled parking ticket from round the corner",
				find_charge = "leaving the scene of a collision",
				find_clue = "Keys to {car_a} on {suspect_him}",
				odds = { arrive_run = 0.15, confess = 0.6, confront_run = 0.35 },
				right = { arrested = "good", cited = "fair", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				lines = {
					caller = {
						what = { "{Suspect_he} hit {victim_him} with {car_a} and drove off. Five minutes later {suspect_he} walks back like nothing happened.",
							"That's the driver. Hit {victim_him}, drove round the corner, parked, and came back on foot." },
						who = "{Suspect}. Driving {car_a}.",
					},
					victim = {
						what = "{Suspect_he} didn't even slow down. I was halfway across.",
						hurt = { "My knee's swelling up. I can't walk on it.", "My wrist. I put my hand out when I fell." },
					},
					suspect = {
						story = { "{Victim_he} stepped right out in front of me! I didn't have a chance!", "I didn't hit anybody. I was parking. I came to see what the fuss was." },
						confess = "I panicked, okay? I panicked. But I came back. That counts for something.",
						deny = { "I want a lawyer.", "You can't prove I was driving." },
						warned = "Yeah. Okay. Thank you, officer.",
					},
					witness = {
						what = "{Car_a}, way too fast. Then {suspect_he} came walking back like nothing happened.",
						who = "{Suspect}. I watched {suspect_him} park it round the corner.",
					},
				},
				clues = {
					caller_what = "The caller saw {suspect_him} hit {victim_him} and drive off",
					caller_who = "The driver: {suspect}, in {car_a}",
					victim_hurt = "{Victim_he} was hurt",
					witness_what = "A witness saw {suspect_him} park round the corner",
					frisk = "Keys to {car_a} on {suspect_him}",
					confessed = "{Suspect_he} admitted driving off",
				},
			},
		},
	},
	dui = {
		title = "DUI crash",
		code = 2,
		weight = 2,
		fines = { { "Careless driving", 300 }, { "Driving without due care", 200 } },
		variants = {
			-- Drunk at the wheel: the car's in the kerb, the driver won't admit it.
			drunk = {
				weight = 3,
				anchor = "caller",
				at_car = true,
				crash = true,
				tyre = 0,
				say = "A car crashed into the kerb. The driver seems drunk. The caller: {anchor}.",
				cast = { "caller", "suspect", "witness?" },
				labels = { caller = "Caller", suspect = "Driver", witness = "Witness" },
				by_car = { suspect = true },
				acts = { caller = "watch suspect", suspect = "drunk", witness = "watch suspect" },
				arrive = { caller = "come" },
				hint = "The driver is still by the car. Talk to the caller, then test the driver.",
				guilty = true,
				lies = true,
				proof = { "breath", "car", "caller_what" },
				vars = { bac = { "0.12", "0.14", "0.17", "0.21" } },
				find = "the car keys and a half-empty bottle of rum",
				find_charge = "driving under the influence",
				find_clue = "Car keys and a half-empty bottle of rum on {suspect_him}",
				items = { { prompt = "Look: the car", title = "The car", at_car = true,
					text = "Front tyre burst on the kerb, steam from the engine. An open can of beer in the cup holder.", clue = "car" } },
				odds = { arrive_run = 0.08, confess = 0.5, confront_run = 0.25 },
				right = { arrested = "good", cited = "poor", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				lines = {
					caller = {
						what = { "{Suspect_he} was all over the road, then straight into the kerb. Got out and nearly fell over.",
							"I was behind {suspect_him} at the lights. Weaving the whole way, then bang, into the kerb." },
						who = "{Suspect}, the driver. Still by the car.",
						extra = { { key = "s_tow", row = "Call a tow for the wreck", title = "Tow",
							text = "Thank you. That car isn't going anywhere on its own.", does = "tow" } },
					},
					suspect = {
						story = { "A cat ran out! I swerved. Anyone would've.", "I've had one drink. One. The road's slippery." },
						confess = "Alright. I had a few at the bar. I thought I was fine to drive.",
						deny = { "I'm not drunk! I'm just shaken up.", "I want my lawyer." },
						warned = "Thank you, officer. I'll get a cab, I swear.",
						extra = { { key = "s_breath", row = "Give a breath test", title = "Breath test",
							text = "{bac}. Over the limit (0.08).", clue = "breath" } },
					},
					witness = {
						what = "I heard the bang. {Suspect_he} got out and could barely stand.",
						who = "{Suspect}. Reeks of booze.",
					},
				},
				clues = {
					caller_what = "The caller saw {suspect_him} weaving, then crash",
					witness_what = "A witness saw {suspect_him} barely standing",
					breath = "Breath test: {bac}, over the limit",
					car = "An open can of beer in {suspect_his} car",
					frisk = "Car keys and a half-empty bottle of rum",
					confessed = "{Suspect_he} admitted drinking before driving",
				},
				must = { s_breath = "No breath test was given." },
			},
			-- Not drunk: a diabetic with low blood sugar. The ambulance is the right call.
			sugar = {
				weight = 1,
				anchor = "caller",
				at_car = true,
				crash = true,
				tyre = 1,
				say = "A car crashed into the kerb. The caller says the driver is acting drunk: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Caller", suspect = "Driver" },
				by_car = { suspect = true },
				acts = { caller = "watch suspect", suspect = "drunk" },
				arrive = { caller = "come" },
				hint = "The driver is still by the car, confused. Test them before you decide.",
				guilty = false,
				find = "the car keys and an insulin pen",
				find_clue = "An insulin pen in {suspect_his} pocket",
				items = { { prompt = "Look: the car", title = "The car", at_car = true,
					text = "Rear tyre burst on the kerb. No bottles, no smell of drink. A medical alert card on the dashboard.", clue = "car" } },
				right = { arrested = "poor", cited = "fair", warned = "fair", let_go = "fair", escaped = "fair", dead = "poor", cleared = "good" },
				lines = {
					caller = {
						what = "{Suspect_he} drifted across the lane and hit the kerb. Now {suspect_he}'s slurring and shaking.",
						who = "{Suspect}. Drunk, I reckon.",
						extra = { { key = "s_tow", row = "Call a tow for the wreck", title = "Tow",
							text = "Thank you. That car isn't going anywhere on its own.", does = "tow" } },
					},
					suspect = {
						story = { "I... I don't feel right. Everything's... far away.", "Sorry. Sorry. I'm so... tired." },
						warned = "Thank you... I need to sit down.",
						extra = {
							{ key = "s_breath", row = "Give a breath test", title = "Breath test", text = "0.00. No alcohol.", clue = "breath" },
							{ key = "s_feel", row = "Ask if they're feeling alright", text = "I'm diabetic. I skipped lunch... I need sugar.", clue = "diabetic" },
							{ key = "s_ems_driver", row = "Call them an ambulance", needs = "diabetic", does = "ems", resolves = "cleared",
								resolve_words = "The ambulance is on its way. Clear the call when you're done (Code 4).", text = "Thank you. Thank you." },
						},
					},
				},
				clues = {
					caller_what = "The caller saw {suspect_him} drift into the kerb",
					breath = "Breath test: 0.00",
					diabetic = "{Suspect_he} is diabetic and hasn't eaten",
					car = "A medical alert card on the dashboard",
					frisk = "An insulin pen",
				},
				must = { s_breath = "No breath test was given." },
			},
		},
	},
	breakin = {
		title = "Car break-in",
		code = 2,
		weight = 2,
		fines = { { "Attempted vehicle theft", 400 }, { "Criminal damage", 250 } },
		variants = {
			-- Still in the car going through the glovebox: they run when they see you (2026-12-16).
			in_progress = {
				weight = 2,
				anchor = "caller",
				at_car = true,
				door = 0,
				say = "Someone is going through a parked car right now. The caller is watching from across the road: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Caller", suspect = "Suspect" },
				by_car = { suspect = true },
				acts = { caller = "watch suspect", suspect = "stand" },
				arrive = { caller = "come" },
				hint = "They're still at the car. Get to them before they see you.",
				guilty = true,
				lies = true,
				proof = { "frisk", "car", "caller_what" },
				find = "a car stereo and a phone charger that aren't theirs",
				find_charge = "theft from a vehicle",
				find_clue = "A car stereo and a phone charger on {suspect_him}",
				required_clues = { "car" },
				items = { { prompt = "Look: the car", title = "The car", at_car = true,
					text = "The window's smashed and the dash has a hole where the stereo was.", clue = "car" } },
				odds = { arrive_run = 0.55, confess = 0.4, confront_run = 0.45 },
				right = { arrested = "good", cited = "fair", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				lines = {
					caller = {
						what = { "{Suspect_he} smashed the window of {car_a} and climbed half inside. Took something from the dash.",
							"I watched {suspect_him} try three cars before {car_a}. That one was open." },
						who = "{Suspect}. Right there.",
					},
					suspect = {
						story = { "I'm waiting for my friend. This is their car.", "I found the window like this! I was going to call you." },
						confess = "Okay! I took the stereo. I owe some people money.",
						deny = { "Search me then. Oh wait.", "I'm not saying anything." },
						warned = "Alright, alright. I'm going.",
					},
				},
				clues = {
					caller_what = "The caller saw {suspect_him} go into {car_a}",
					car = "{Car_a}'s window smashed and the stereo gone",
					frisk = "A car stereo on {suspect_him}",
					confessed = "{Suspect_he} admitted taking the stereo",
				},
			},
			-- Caught at it: the alarm going, the door forced.
			caught = {
				weight = 3,
				anchor = "caller",
				at_car = true,
				alarm = true,
				door = 0,
				say = "Someone is breaking into a parked car and the alarm is going. The caller: {anchor}.",
				cast = { "caller", "suspect", "witness?" },
				labels = { caller = "Caller", suspect = "Suspect", witness = "Witness" },
				by_car = { suspect = true },
				acts = { caller = "argue suspect", suspect = "argue caller", witness = "watch suspect" },
				arrive = { caller = "come" },
				hint = "The suspect is still at the car. Hear the caller, look at the car, then deal with the suspect.",
				guilty = true,
				lies = true,
				proof = { "frisk", "car", "witness_what", "owner_lie" },
				find = "a flat-head screwdriver and a slim jim",
				find_charge = "attempted vehicle theft",
				find_clue = "A screwdriver and a slim jim on {suspect_him}",
				required_clues = { "car" },
				items = { { prompt = "Look: the car door", title = "The car door", at_car = true, needs = "caller_what",
					lead = "The caller pointed out the forced door. Check the lock.",
					text = "Fresh scratches all round the lock. The door's been forced.", clue = "car" } },
				odds = { arrive_run = 0.25, confess = 0.45, confront_run = 0.4 },
				right = { arrested = "good", cited = "fair", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				lines = {
					caller = {
						what = { "I heard the alarm and looked out. {Suspect_he} had a screwdriver in the lock of {car_a}.",
							"I shouted at {suspect_him} and {suspect_he} just shouted back. {Suspect_he} had the door of {car_a} open." },
						who = "{Suspect}. Still right there by the car.",
					},
					suspect = {
						story = { "It's my mate's car. He lent it me.", "I was just looking at it! The alarm went off by itself." },
						confess = "Alright! I needed a ride home. I wasn't going to keep it.",
						deny = { "You didn't see me do nothing.", "I'm not saying another word." },
						warned = "Yeah, yeah. I'm going.",
						extra = { { key = "s_owner", row = "Ask whose car it is", text = { "My mate's. Dave. Dave... something.", "My cousin's. She said I could borrow it." },
							clue = "owner_lie" } },
					},
					witness = {
						what = "{Suspect_he} was working something in the lock for a good minute before the alarm went.",
						who = "{Suspect}.",
					},
				},
				clues = {
					caller_what = "The caller saw a screwdriver in the lock",
					witness_what = "A witness saw {suspect_him} working the lock",
					car = "The lock of {car_a} was forced",
					owner_lie = "{Suspect_he} couldn't say whose car it is",
					frisk = "A screwdriver and a slim jim",
					confessed = "{Suspect_he} admitted trying to take the car",
				},
			},
			-- The owner, locked out: the keys are on the seat.
			locked_out = {
				weight = 1,
				anchor = "caller",
				at_car = true,
				alarm = true,
				say = "Someone is pulling at the doors of a parked car and the alarm is going. The caller: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Caller", suspect = "Person at the car" },
				by_car = { suspect = true },
				acts = { caller = "watch suspect", suspect = "face caller" },
				arrive = { caller = "come" },
				hint = "Someone at the car. Find out whose car it is before you decide.",
				guilty = false,
				find = "a wallet with a driving licence",
				find_clue = "A driving licence in {suspect_his} name",
				items = { { prompt = "Look: the car", title = "The car", at_car = true,
					text = "The keys are on the driver's seat. No marks on the lock.", clue = "car" } },
				right = { arrested = "poor", cited = "poor", warned = "fair", let_go = "good", escaped = "fair", dead = "poor", cleared = "good" },
				lines = {
					caller = {
						what = "{Suspect_he}'s been pulling at the doors of {car_a} for five minutes. Now the alarm's going off.",
						who = "{Suspect}.",
					},
					suspect = {
						story = { "It's my car! I locked my keys in. Look, they're on the seat.", "Officer, thank God. My keys are in there and the alarm won't stop." },
						warned = "Thanks. I'll call a locksmith.",
						extra = {
							{ key = "s_owner", row = "Ask whose car it is", text = "Mine. The papers are in the glovebox, and my licence is in my wallet.", clue = "owner" },
							{ key = "s_locksmith", row = "Tell them to call a locksmith", needs = "car", resolves = "cleared",
								resolve_words = "Sorted. Clear the call when you're done (Code 4).", text = "Will do. Sorry for the fuss.", mood = "thanks" },
						},
					},
				},
				clues = {
					caller_what = "The caller saw {suspect_him} pulling at the doors",
					car = "The keys are on the seat; the lock isn't forced",
					owner = "{Suspect_he} says it's {suspect_his} car",
					frisk = "A driving licence in {suspect_his} name",
				},
			},
		},
	},
	stolen = {
		title = "Stolen car",
		code = 2,
		weight = 2,
		fines = { { "Taking a vehicle without consent", 500 }, { "Handling stolen goods", 300 } },
		variants = {
			-- Gone: the owner by the empty space. Get the car and the plate, put a lookout out.
			gone = {
				weight = 2,
				anchor = "caller",
				car = true,
				no_suspect = true,
				resolve_rows = { "s_bolo" },
				must = { s_bolo = "No lookout went out for the car." },
				bolo_end = "bolo_stolen",
				bolo_plain = "bolo_stolen_plain",
				bolo_line = "Dispatch: all units, look out for {car_a}, plate {plate}, reported stolen.",
				say = "A car was stolen a few minutes ago. The owner is waiting where it was parked: {anchor}.",
				cast = { "caller", "witness?" },
				labels = { caller = "Owner", witness = "Witness" },
				acts = { caller = "stand", witness = "watch caller" },
				arrive = { caller = "come" },
				hint = "The owner's car is gone. Get the car and its plate, then put a lookout out.",
				items = { { prompt = "Look: broken glass", title = "Broken glass", text = "Side-window glass in the gutter where the car was.", clue = "glass" } },
				lines = {
					caller = {
						what = { "I parked it right here twenty minutes ago. Came back and it's gone.", "I was in the shop five minutes. Five! I came out and my car was gone." },
						who = "{Car_a}. The plate's {plate}.",
						who_row = "Ask about the car",
						extra = { { key = "s_bolo", row = "Put out a lookout for the car", needs = "caller_who", does = "bolo",
							text = "Thank you. Please, I need that car for work." } },
					},
					witness = {
						what = "Two lads smashed the window and drove it off {way}. Took them under a minute.",
						extra = { { key = "s_who_w", row = "Ask what the thieves looked like", text = "Hoodies, both of them. Young. One was limping.", clue = "thieves" } },
					},
				},
				clues = {
					caller_what = "The owner parked here twenty minutes ago",
					caller_who = "The car: {car_a}, plate {plate}",
					witness_what = "A witness saw it driven off {way}",
					thieves = "Two young men in hoodies, one limping",
					glass = "Side-window glass where the car was",
				},
			},
			-- Found: the owner spotted the car down the road with someone at it.
			found = {
				weight = 2,
				anchor = "caller",
				at_car = true,
				door = 0,
				say = "A car owner has found their stolen car, with someone at it. The owner: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Owner", suspect = "Suspect" },
				by_car = { suspect = true },
				acts = { caller = "argue suspect", suspect = "argue caller" },
				arrive = { caller = "come" },
				hint = "The owner and the suspect are at it. Check whose car it is before you decide.",
				guilty = true,
				lies = true,
				proof = { "papers", "car", "frisk" },
				find = "a screwdriver and a set of keys that don't fit the car",
				find_charge = "taking a vehicle without consent",
				find_clue = "A screwdriver and keys that don't fit the car",
				items = { { prompt = "Look: the car", title = "The car", at_car = true,
					text = "The steering column's been cracked open. Wires hanging under the dash.", clue = "car" } },
				odds = { arrive_run = 0.25, confess = 0.45, confront_run = 0.4 },
				right = { arrested = "good", cited = "fair", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" },
				lines = {
					caller = {
						what = { "That's my car! Stolen this morning. I walked round the corner and there it was, with {suspect_him} in it.",
							"Someone took my car last night. I just found it here and {suspect_he} was sitting in the driver's seat." },
						who = "{Suspect}. Get {suspect_him} away from my car.",
						extra = { { key = "s_papers", row = "Ask for proof it's theirs", text = "Here. Registration, in my name. The plate's {plate}, look.", clue = "papers" } },
					},
					suspect = {
						story = { "I bought it this morning. Cash. Off a guy.", "It's my car! This lunatic just started screaming at me." },
						confess = "Fine. It was unlocked... sort of. I needed to get to work.",
						deny = { "I want a lawyer.", "You can't prove nothing." },
						warned = "Whatever. It's a rubbish car anyway.",
						extra = { { key = "s_papers_s", row = "Ask for the car's papers", text = { "Papers? I... the guy didn't give me any.", "They're at home. Somewhere." }, clue = "no_papers" } },
					},
				},
				clues = {
					caller_what = "The owner says it was stolen",
					papers = "The registration is in the owner's name",
					no_papers = "{Suspect_he} has no papers for it",
					car = "The steering column was cracked open",
					frisk = "A screwdriver and keys that don't fit",
					confessed = "{Suspect_he} admitted taking the car",
				},
			},
		},
	},
}

-- The order calls are listed in (for tests and the log).
-- Crimes you see on patrol and step in on (the living world's police.witnessed
-- kinds): the scene each becomes, with the people already there.
Calls.WITNESSED = {
	mugging = { kind = "robbery", variant = "in_progress", text = "You stepped in on a mugging." },
	snatch = { kind = "robbery", variant = "just_happened", text = "You saw a bag snatched." },
	fight = { kind = "fight", variant = "brawl", text = "You stepped in on a fight." },
}

Calls.ORDER = { "shoplifter", "disturbance", "drunk", "wanted", "robbery", "domestic", "fight", "suspicious", "shots", "officer", "hitrun", "dui", "breakin", "stolen" }

local investigations = require("viduty/investigations")
local settings = require("viduty/settings")
for _, key in { "burglary", "bank_alarm", "missing_person" } do
	if settings["call_" .. key] ~= false then
		Calls.KINDS[key] = investigations[key]
		table.insert(Calls.ORDER, key)
	end
end

local local_incidents = require("viduty/local_incidents")
for _, key in { "medical_assist", "roadside_breakdown", "fuel_driveoff", "store_alarm",
	"wallet_theft", "parcel_theft", "marina_damage", "found_property" } do
	if settings["call_" .. key] ~= false then
		Calls.KINDS[key] = local_incidents[key]
		table.insert(Calls.ORDER, key)
	end
end

local patrol_callouts = require("viduty/patrol_callouts")
for _, key in { "noise_complaint", "missing_pet", "street_race", "fugitive_search" } do
	if settings["call_" .. key] ~= false then
		Calls.KINDS[key] = patrol_callouts[key]
		table.insert(Calls.ORDER, key)
	end
end

-- Leonida's own calls (weird_calls.luau): a gator where it shouldn't be, and more to come.
local weird_calls = require("viduty/weird_calls")
for _, key in { "gator", "wildlife" } do
	if settings["call_" .. key] ~= false then
		Calls.KINDS[key] = weird_calls[key]
		table.insert(Calls.ORDER, key)
	end
end

local raids = require("viduty/raids")
for _, key in { "drug_raid", "firearms_raid", "contraband_raid", "bank_heist", "hostage_crisis", "armed_standoff" } do
	if settings.police_scenarios ~= false and settings["call_" .. key] ~= false then
		Calls.KINDS[key] = raids[key]
		table.insert(Calls.ORDER, key)
	end
end

-- The remade calls (callkit.luau; each one's own file is loaded when it starts). `kit` sends
-- Dispatch to the call kit instead of the old engine; the variant is how it's listed, and a
-- test can pass any other variant words through (call_robbery.luau reads them).
Calls.KINDS.store_robbery = {
	title = "Store robbery",
	code = 3,
	weight = 3,
	emergency = true,
	kit = true,
	fines = { { "Armed robbery", 2500 } },
	variants = {
		in_progress = { weight = 1, name = "Robbery in progress" },
	},
}
table.insert(Calls.ORDER, "store_robbery")

-- The calls remake (user 2026-12-16: "the calls are SO shit", a full reset): every call is
-- rebuilt one at a time. Dispatch sends, and the Dispatch panel lists, only the kinds in
-- here; the old ones stay in the code as parts until a remake replaces them.
Calls.ENABLED = { store_robbery = true } :: { [string]: boolean }

-- What each variant is, in a few words: the Dispatch panel's scenario list (variant.name).
local NAMES: { [string]: { [string]: string } } = {
	shoplifter = { held = "Held at the door by the clerk", walked = "Walked off: find them", receipt = "Wrong person: has a receipt" },
	disturbance = { shouting = "Shouting at a stranger", drunk_aggro = "Drunk, looking for a fight", boiling_over = "About to turn into a fight" },
	drunk = { staggering = "Staggering about", passed_out = "Out cold on the ground", belligerent = "Loud and aggressive" },
	wanted = { sighting = "Wanted person spotted", mistaken = "Caller has the wrong person" },
	shots = { fled = "Shooter walked off, victim hurt", still_there = "Shooter still there, turns on you", fireworks = "Fireworks, not shots" },
	officer = { fight = "Officer in a fight" },
	robbery = { in_progress = "Robber still holding up the victim", just_happened = "Robber walking off, victim hurt" },
	domestic = { pushed = "Someone hurt, two stories", verbal = "Shouting only" },
	fight = { brawl = "Two people fighting", beating = "One-sided beating" },
	suspicious = { casing_cars = "Looking into parked cars", innocent = "Nothing to it", wanted = "Has a warrant, runs" },
	hitrun = { fled = "Driver gone, someone hurt", came_back = "Driver came back on foot" },
	dui = { drunk = "Drunk driver, car in the kerb", sugar = "Not drunk: a medical problem" },
	breakin = { caught = "Caught at the car", locked_out = "Owner locked out of their own car" },
	stolen = { gone = "Car gone: put a lookout out", found = "Owner found it, someone's at it" },
	burglary = { caught = "Caught at the door by the resident", hiding = "Burglar hiding nearby: search", authorized = "Not a burglar: a locksmith" },
	bank_alarm = { note = "Note passed: robber on foot nearby", false_alarm = "False alarm: a panel test" },
	missing_person = { lost = "Wandered off: find, walk back", collapsed = "Collapsed nearby: find, get help" },
}
for kind_key, list in NAMES do
	local kind = Calls.KINDS[kind_key]
	for key, name in list do
		if kind ~= nil and kind.variants[key] ~= nil then
			kind.variants[key].name = name
		end
	end
end

Calls.KINDS.bank_bolo = {
	title = "Bank robbery BOLO", code = 2,
	variants = {
		sighting = { title = "Bank robbery BOLO", anchor = "suspect", cast = { "suspect" }, guilty = true,
			say = "A witness spotted a suspect from the Fleeca robbery. Check the last reported position.",
			hint = "Find the wanted robber, check their identity and recover the cash.",
			lines = { suspect = { story = "You must have me confused with someone else." } },
			proof = { "frisk" }, clues = { frisk = "Recovered cash from the wanted robber." },
			find = "banknotes recorded in the Fleeca robbery", find_charge = "bank robbery",
		},
	},
}

-- A kind, then a variant, by weight. `only`: a kind key (AFK runs, tests).
-- Nil when no kind is switched on (Calls.ENABLED). Emergency or not as emergency_share
-- says, else the other sort when none of that sort is on.
function Calls.pick(only: string?, emergency_share: number): (string?, string?)
	local kind_key: string
	if only ~= nil and Calls.KINDS[only] ~= nil then
		kind_key = only
	else
		local want_emergency = math.random() < emergency_share
		local function fits(k: any, key: string): boolean
			return (k.emergency == true) == want_emergency and not k.manual and Calls.ENABLED[key] == true
		end
		local total = 0
		for _, key in Calls.ORDER do
			if fits(Calls.KINDS[key], key) then total += Calls.KINDS[key].weight or 1 end
		end
		if total == 0 then
			want_emergency = not want_emergency
			for _, key in Calls.ORDER do
				if fits(Calls.KINDS[key], key) then total += Calls.KINDS[key].weight or 1 end
			end
		end
		if total == 0 then
			return nil, nil
		end
		local roll = math.random() * total
		kind_key = Calls.ORDER[1]
		for _, key in Calls.ORDER do
			local k = Calls.KINDS[key]
			if fits(k, key) then
				roll -= k.weight or 1
				if roll <= 0 then
					kind_key = key
					break
				end
			end
		end
	end
	local kind = Calls.KINDS[kind_key]
	local keys = {}
	local total = 0
	for key, v in kind.variants do
		if kind_key == "fugitive_search" and key == "sighting" then continue end
		table.insert(keys, key)
		total += v.weight or 1
	end
	table.sort(keys)
	local roll = math.random() * total
	for _, key in keys do
		roll -= kind.variants[key].weight or 1
		if roll <= 0 then
			return kind_key, key
		end
	end
	return kind_key, keys[1]
end

return Calls
