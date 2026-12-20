-- Data for the shared scene engine (lib/viduty/scene.luau; the fields are
-- described at the top of calls.luau): burglary, bank alarm, missing person.
--
-- Built so the work is done on your feet, not from the talk list:
--   tell     (a role's line) what they say by themselves as you reach them; it
--            counts as their "what happened" (the clue <role>_what, or tell_clue)
--   search   role -> { nearest, farthest, run =, fight =, radius =, found_m = }:
--            that person is out of sight near the scene and unmarked. Once
--            someone has told you (or at once when nobody can), a search area
--            shows on the map; within found_m you've found them: a suspect
--            runs, fights or gives up (hands up), anyone else says their `tell`.
--            With a `place` for the role they're put there instead.
--   does = "follow" (an extra row; to = a role): they walk with you until they
--            reach that person: the call is cleared (that role's `reunited` line).
local SERIOUS = { arrested = "good", cited = "poor", warned = "poor", let_go = "poor", escaped = "poor", dead = "poor", cleared = "poor" }

return {
	burglary = {
		title = "Burglary",
		code = 2,
		weight = 2,
		fines = { { "Trespassing", 300 } },
		variants = {
			-- The resident came home to someone at the door: still there, the two of them shouting.
			caught = {
				weight = 3,
				code = 3,
				title = "Burglary in progress",
				anchor = "caller",
				say = "Break-in in progress. A resident came home to someone forcing the door and is keeping them there. The resident: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Resident", suspect = "Burglar" },
				place = { suspect = { 4, 20 } },
				acts = { caller = "argue suspect", suspect = "argue caller" },
				arrive = { caller = "come" },
				hint = "Stop the burglar: detain {suspect_him} before {suspect_he} bolts, then search {suspect_him}.",
				guilty = true,
				danger = true,
				right = SERIOUS,
				find = "a pry bar and a watch that isn't {suspect_his}",
				find_charge = "burglary",
				find_clue = "A pry bar and a watch that isn't {suspect_his}, on {suspect_him}",
				odds = { arrive_run = 0.5, arrive_fight = 0.15 },
				items = { { prompt = "Look: the forced door", title = "Forced door",
					text = "Fresh pry marks on the frame, and the lock is bent out.", clue = "door" } },
				lines = {
					caller = {
						tell = { "That's {suspect_him}! {Suspect_he} was forcing my door when I got home!",
							"{Suspect_he} had a bar in my door frame! Don't let {suspect_him} walk off!" },
						what = "I came home and {suspect_he} was working a bar into my door. I shouted, and {suspect_he} told me to back off.",
						bye = { "Thank you. I'm getting that lock changed today.", "Thanks, officer." },
					},
					suspect = {
						story = { "Wrong house. I thought it was my buddy's place.", "The door was like that already. I was just looking." },
						warned = "Yeah. I'm gone.",
					},
				},
				clues = {
					caller_what = "The resident caught {suspect_him} forcing the door",
					door = "Fresh pry marks on the door",
					frisk = "A pry bar and a watch that isn't {suspect_his}, on {suspect_him}",
				},
			},
			-- Gone when you get there, hiding close by. The resident points the way; you search.
			hiding = {
				weight = 3,
				title = "Burglary: suspect nearby",
				anchor = "caller",
				say = "A resident disturbed a burglar, who ran off on foot and may still be close. The resident: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Resident", suspect = "Burglar" },
				search = { suspect = { 30, 70, run = 0.5, fight = 0.12 } },
				acts = { caller = "wander", suspect = "hide" },
				arrive = { caller = "come" },
				hint = "Find the burglar: on foot and close. Then search {suspect_him}.",
				guilty = true,
				danger = true,
				right = SERIOUS,
				find = "a pry bar and jewellery in a pillowcase",
				find_charge = "burglary",
				find_clue = "A pry bar and jewellery in a pillowcase, on {suspect_him}",
				items = { { prompt = "Look: the forced window", title = "Forced window",
					text = "The window was levered open from outside. Drawers pulled out inside.", clue = "window" } },
				lines = {
					caller = {
						tell = { "{Suspect_he} went out the back when I came in! {Way} of here, on foot. {Suspect}, with a pillowcase!",
							"I walked in on {suspect_him}! {Suspect_he} ran {way}. {Suspect}, carrying my things in a pillowcase!" },
						what = "I came home, the window was open and {suspect_he} was in my bedroom. {Suspect_he} pushed past me and ran.",
						who = "{Suspect}. Had a pillowcase full of my things.",
						bye = { "Thank you. Thank you so much.", "Thanks, officer." },
					},
					suspect = {
						story = { "I found this bag. I was going to hand it in.", "I'm just out for a walk. This is my stuff." },
					},
				},
				clues = {
					caller_what = "The resident walked in on the burglar, who ran {way}",
					caller_who = "The resident described the burglar",
					window = "A window levered open from outside",
					frisk = "A pry bar and jewellery in a pillowcase, on {suspect_him}",
				},
			},
			-- Not a burglary: a locksmith the owner sent. Quick to clear if you check before you grab.
			authorized = {
				weight = 1,
				title = "Burglary report",
				anchor = "caller",
				say = "A neighbour reports someone working on the lock of a house whose owner is away. The neighbour: {anchor}.",
				cast = { "caller", "suspect" },
				labels = { caller = "Neighbour", suspect = "Person at the door" },
				place = { suspect = { 8, 30 } },
				acts = { caller = "watch suspect", suspect = "stand" },
				arrive = { caller = "come" },
				hint = "Find out who the person at the door is before you put hands on anyone.",
				guilty = false,
				lines = {
					caller = {
						tell = "Over there, at the door. The owner's away, and {suspect_he}'s been at that lock for ten minutes.",
						what = "The owner flew out yesterday. Then I see {suspect_him} kneeling at the lock with tools.",
					},
					suspect = {
						story = "I'm a locksmith. The owner locked herself out before she left and booked me to fix it. The work order's right here.",
						extra = { { key = "job_order", row = "Check the work order", title = "Work order",
							text = "Today's date, this address, the owner's name and phone number. It checks out.", clue = "order" } },
						warned = "No problem. Thanks for checking.",
					},
				},
				clues = {
					caller_what = "The neighbour saw someone working on the lock",
					order = "A work order for today, at this address, in the owner's name",
				},
			},
		},
	},
	bank_alarm = {
		title = "Bank alarm",
		code = 3,
		emergency = true,
		weight = 1,
		variants = {
			-- A note over the counter, cash in a bag, out the door on foot: find them.
			note = {
				weight = 3,
				title = "Bank robbery: note passed",
				anchor = "caller",
				say = "Bank hold-up alarm. A robber passed the teller a note and walked out with cash, on foot. The teller is outside: {anchor}.",
				cast = { "caller", "suspect", "witness?" },
				labels = { caller = "Teller", suspect = "Robber", witness = "Customer" },
				search = { suspect = { 35, 75, run = 0.65, fight = 0.1, radius = 50 } },
				acts = { caller = "wander", suspect = "hide", witness = "wander" },
				arrive = { caller = "come" },
				hint = "Find the robber: on foot, close, carrying the bank's cash.",
				guilty = true,
				danger = true,
				right = SERIOUS,
				find = "banded cash in a bank bag and a second note",
				find_charge = "bank robbery",
				find_clue = "Banded cash in a bank bag and a second note, on {suspect_him}",
				items = { { prompt = "Look: the demand note", title = "Demand note",
					text = "Block capitals on notebook paper: cash in the bag, no alarm, I have a gun.", clue = "note" } },
				lines = {
					caller = {
						tell = { "{Suspect_he} just walked out with the cash! Went {way}, on foot! {Suspect}!",
							"{Suspect_he} gave me a note and I filled the bag. {Suspect_he} left {way}, walking. {Suspect}!" },
						what = "{Suspect_he} slid a note across. It said {suspect_he} had a gun. I filled the bag and pressed the alarm.",
						who = "{Suspect}. Kept one hand in a pocket the whole time.",
					},
					witness = {
						what = "I was behind {suspect_him} in the line. A note, a bag, and {suspect_he} walked out. Didn't even run.",
						who = "{Suspect}. Calm as anything.",
					},
					suspect = {
						story = { "I made a withdrawal. That's my money.", "You've got the wrong person. I was just walking." },
					},
				},
				clues = {
					caller_what = "The teller saw the robber leave on foot, heading {way}",
					caller_who = "The teller described the robber",
					witness_what = "A customer watched the note being passed",
					note = "The demand note, dropped outside",
					frisk = "Banded cash in a bank bag and a second note, on {suspect_him}",
				},
			},
			-- Nothing happened: an alarm test nobody told Dispatch about. Check, then clear it.
			false_alarm = {
				weight = 1,
				anchor = "caller",
				say = "A bank's hold-up alarm is sounding and nobody inside has called. An employee is out front: {anchor}.",
				cast = { "caller" },
				labels = { caller = "Bank employee" },
				acts = { caller = "wander" },
				arrive = { caller = "come" },
				hint = "Make sure it's a false alarm before you clear it.",
				no_suspect = true,
				resolve_rows = { "clear_alarm" },
				required_clues = { "alarm_test" },
				items = { { prompt = "Read the alarm panel", title = "Alarm panel", needs = "caller_what",
					lead = "The employee pointed you to the alarm panel by the door.",
					text = "The panel's log shows a scheduled test, started four minutes ago.", clue = "alarm_test" } },
				lines = {
					caller = {
						tell = "It's a test! The alarm company's testing the panel and nobody told you. Everyone's fine. Look at the panel.",
						what = "The alarm company booked a test for today. Head office forgot to tell Dispatch.",
						extra = { { key = "clear_alarm", row = "Tell them it's cleared", needs = "alarm_test",
							text = "Thank you. I'll make sure they call it in next time.", resolves = "cleared" } },
					},
				},
				clues = {
					caller_what = "The employee says it's a scheduled alarm test",
					alarm_test = "The panel's log shows a scheduled test",
				},
			},
		},
	},
	missing_person = {
		title = "Missing person",
		code = 2,
		weight = 2,
		variants = {
			-- Wandered off, confused: find them in the area and walk them back.
			lost = {
				weight = 2,
				anchor = "caller",
				say = "A caller lost sight of a family member who gets confused and wanders. They can't be far. The caller: {anchor}.",
				cast = { "caller", "victim" },
				labels = { caller = "Relative", victim = "Missing person" },
				search = { victim = { 35, 75, radius = 50 } },
				acts = { caller = "wander", victim = "hide" },
				arrive = { caller = "come" },
				hint = "Find the missing person and walk them back to their family.",
				no_suspect = true,
				must = { walk_back = "The missing person was left where you found them." },
				lines = {
					caller = {
						tell = { "{Victim_he} was right beside me, and then {victim_he} wasn't. {Victim_he} gets confused. I think {victim_he} went {way}. {Victim}.",
							"I only looked away for a minute! {Victim_he} doesn't know this part of town. {Way}, maybe. {Victim}." },
						what = "{Victim_he} isn't well. {Victim_he} forgets where {victim_he} is and just starts walking.",
						reunited = { "There you are! Don't do that to me. Thank you, officer.", "Oh, thank God. Thank you. Come on, let's get you home." },
					},
					victim = {
						tell = { "I was looking for the bus stop. I don't know this street. Is someone looking for me?",
							"I don't... I'm not sure where I am. Do you know where my family is?" },
						tell_mood = "scared",
						extra = { { key = "walk_back", row = "Walk them back to their family", text = "Alright. I'll stay with you.",
							does = "follow", to = "caller" } },
					},
				},
				clues = {
					caller_what = "The relative said they get confused and wander",
					victim_what = "Found nearby: confused, not hurt",
					reunited = "Walked back to the family",
				},
			},
			-- Fell behind on a walk: on the ground back the way they came. Find them, get them help.
			collapsed = {
				weight = 1,
				anchor = "caller",
				say = "A caller's walking partner felt dizzy, fell behind and never caught up. The caller: {anchor}.",
				cast = { "caller", "victim" },
				labels = { caller = "Walking partner", victim = "Missing person" },
				place = { victim = { 18, 150 } },
				search = { victim = { radius = 30, found_m = 8 } },
				acts = { caller = "wander", victim = "lie" },
				arrive = { caller = "come" },
				hint = "Find the missing person: they may need an ambulance.",
				no_suspect = true,
				resolve_rows = { "s_ems" },
				lines = {
					caller = {
						tell = "{Victim_he} said {victim_he} felt dizzy and told me to go on ahead. That was twenty minutes ago. Back {way}, the way we came.",
						what = "We walk every day. {Victim_he} has never just stopped like that.",
					},
					victim = {
						tell = "I went down. My head... I can't get up.",
						tell_mood = "hurt",
						tell_clue = "victim_hurt",
					},
				},
				clues = {
					caller_what = "The walking partner said they felt dizzy",
					victim_hurt = "Found on the ground: a fall, can't stand",
				},
			},
		},
	},
}
