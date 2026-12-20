-- viDuty: Leonida's own calls (devboard card mxp6geo2o1x, 2026-12-16). Short, odd Dispatch
-- calls only this state would have, built on the call scene engine (scene.luau): data here,
-- the moving parts in scene.luau's special_tick under the variant's `feature`.
--
--   gator   a real alligator (crr_alligator_american_m_00, the game's own creature) where it
--           shouldn't be. Keep people back, throw a tarp over it (a prompt by the gator: it
--           calms, but it may snap at you), call FWC from the caller's list; the trapper
--           takes it after FWC_S. Shooting it is a poor call; letting it hurt someone too.
--   wildlife  the same moving parts with another of the game's creatures (the variant's
--           creature table: model, name, map label, bite odds; scene.luau's GATOR is the
--           default): a Burmese python in a garage, an influencer's python, a Nile monitor,
--           a pet caiman in a canal, a Florida panther in a back yard, a runaway cow on the
--           road, an escaped chimp at a gas station. All seven made live 2026-12-16 on a fresh
--           game (after ~60 test calls in one session the game made nobody at all, people too).

-- One wildlife variant: the caller, what they say, the creature.
local function wild(name: string, label: string, say: string, hint: string, what: { string }, fwc_text: string,
	back_row: string, back_text: string, creature: { [string]: any }): { [string]: any }
	return {
		name = name,
		weight = creature.weight, -- 0: never picked by Dispatch (a creature not seen made live)
		anchor = "caller", cast = { "caller" }, no_suspect = true, feature = "gator", creature = creature,
		labels = { caller = label },
		say = say, hint = hint,
		lines = {
			caller = {
				what = what,
				extra = {
					{ key = "fwc", row = "Call FWC for a trapper", text = fwc_text, does = "fwc" },
					{ key = "back", row = back_row, text = back_text, clue = "kept_back" },
				},
			},
		},
		clues = { caller_what = "The caller reported the " .. creature.name .. ".", kept_back = "Kept people back from the " .. creature.name .. ".",
			tarped = "Got the " .. creature.name .. " covered and calm.", trapped = "FWC trapped and took the " .. creature.name .. "." },
		required_clues = { "kept_back" },
		right = { cleared = "good", escaped = "fair", dead = "poor" },
	}
end

return {
	gator = {
		title = "Alligator complaint", code = 2, weight = 2,
		variants = {
			pool = {
				name = "Gator in a pool",
				anchor = "caller", cast = { "caller" }, no_suspect = true, feature = "gator",
				labels = { caller = "Homeowner" },
				say = "Caller says there's an alligator in their backyard pool. Again. Meet them out front.",
				hint = "Find the gator, keep everyone back, and call FWC (the Florida wildlife officers) from the homeowner's list.",
				lines = {
					caller = {
						what = { "It's in the pool! Eight feet if it's an inch. My kids swim in there!",
							"Third one this year. It just slid in like it pays rent here." },
						extra = {
							{ key = "fwc", row = "Call FWC for a trapper", text = "Thank God. Can they bring a bigger net this time?", does = "fwc" },
							{ key = "back", row = "Tell everyone to stay back", text = "Okay, okay. Nobody's going near it. Kids, inside!", clue = "kept_back" },
						},
					},
				},
				clues = { caller_what = "The homeowner reported a gator in the pool.", kept_back = "Kept people back from the gator.",
					tarped = "Calmed the gator with a tarp.", trapped = "FWC trapped and took the gator." },
				required_clues = { "kept_back" },
				right = { cleared = "good", escaped = "fair", dead = "poor" },
			},
			road = {
				name = "Gator on the road",
				anchor = "caller", cast = { "caller" }, no_suspect = true, feature = "gator",
				labels = { caller = "Driver" },
				say = "An alligator is sunning itself in the road and traffic won't go round it. The caller stopped nearby.",
				hint = "Find the gator, keep people out of its way, and call FWC from the driver's list.",
				lines = {
					caller = {
						what = { "It's just lying there! I nearly ran it over. People are getting out to film it!",
							"Big one. It hissed at the guy in the pickup. He's still filming." },
						extra = {
							{ key = "fwc", row = "Call FWC for a trapper", text = "Please. I'm late for work and I'm not driving past that.", does = "fwc" },
							{ key = "back", row = "Tell people to stay in their cars", text = "Got it. Hey! Back in your car, man!", clue = "kept_back" },
						},
					},
				},
				clues = { caller_what = "A driver reported a gator in the road.", kept_back = "Kept people away from the gator.",
					tarped = "Calmed the gator with a tarp.", trapped = "FWC trapped and took the gator." },
				required_clues = { "kept_back" },
				right = { cleared = "good", escaped = "fair", dead = "poor" },
			},
			store = {
				name = "Gator at the store",
				anchor = "caller", cast = { "caller" }, no_suspect = true, feature = "gator",
				labels = { caller = "Store clerk" },
				say = "A store clerk reports an alligator in the parking lot, near the carts. Customers are trapped in their cars.",
				hint = "Find the gator, keep the customers back, and call FWC from the clerk's list.",
				lines = {
					caller = {
						what = { "It came out of the retention pond. It's by the carts now. Nobody can get to their car.",
							"I've worked here six years. This is the fourth. Corporate says it's 'a local matter'." },
						extra = {
							{ key = "fwc", row = "Call FWC for a trapper", text = "Thank you. I'll keep the doors shut till they get here.", does = "fwc" },
							{ key = "back", row = "Keep the customers inside", text = "Doors are locked. Nobody's coming out.", clue = "kept_back" },
						},
					},
				},
				clues = { caller_what = "The clerk reported a gator in the parking lot.", kept_back = "Kept the customers back.",
					tarped = "Calmed the gator with a tarp.", trapped = "FWC trapped and took the gator." },
				required_clues = { "kept_back" },
				right = { cleared = "good", escaped = "fair", dead = "poor" },
			},
		},
	},
	wildlife = {
		title = "Wildlife complaint", code = 2, weight = 2,
		variants = {
			python = wild("Python in a garage", "Homeowner",
				"Caller found a large snake coiled behind the water heater in their garage. They think it's a python.",
				"Find the snake, keep the family out of the garage, and call FWC from the homeowner's list.",
				{ "It's longer than my car. It looked right at me.", "I went for the Christmas lights and it was just... there. Coiled. Breathing." },
				"Please. Tell them it's big. Like, really big.", "Keep the family out of the garage", "Everybody out front. Nobody touches the garage door.",
				{ model = "crr_snake_pythonburmese_m_00", name = "python", label = "Burmese python", snap = 0.2, tarp = 0.2, bite = 0.12,
					tarp_row = "Drop a trash can over the python", taken = "FWC bagged the python for the removal program." }),
			influencer = wild("Influencer's python", "Influencer",
				"A content creator reports their pet python got loose during a shoot. Bystanders are panicking.",
				"Find the snake, keep the crowd back, and call FWC from the influencer's list.",
				{ "Her name is Princess and she has more followers than you! She just wanted some sun!",
					"We were doing a collab and she slid off my shoulders. Please don't hurt her, she's literally my brand." },
				"Fine, but can they not get my face in the report?", "Tell the crowd to stop filming and back up",
				"Guys! Back up! And stop filming her, that's my content!",
				{ model = "crr_snake_pythoninfluencer_m_00", name = "python", label = "Python", snap = 0.15, tarp = 0.15, bite = 0.1,
					tarp_row = "Drop a trash can over the python", taken = "FWC has the python. The owner gets a citation for the permit." }),
			monitor = wild("Monitor lizard", "Neighbour",
				"Caller reports a huge lizard eating cat food on their patio. Neighbours say it's been seen for weeks.",
				"Find the lizard, keep people and pets back, and call FWC from the neighbour's list.",
				{ "It's like a dinosaur. It ate the cat's food and then looked at the cat.",
					"Five feet, easy. Forked tongue. Mrs. Diaz says it took her koi." },
				"Thank you. I'm keeping the cat inside until it's gone.", "Get people and pets inside", "Okay, cats in, kids in. Doors shut.",
				{ model = "crr_monitor_nile_m_00", name = "monitor lizard", label = "Nile monitor", snap = 0.25, tarp = 0.25, bite = 0.12,
					tarp_row = "Throw a tarp over the lizard", taken = "FWC caught the monitor lizard. It won't be back." }),
			caiman = wild("Caiman in a canal", "Caller",
				"A small crocodilian is sunning on the bank of a canal near the houses. The caller says it isn't a gator.",
				"Find it, keep people back from the bank, and call FWC from the caller's list.",
				{ "It's not a gator, the snout's wrong. Somebody's pet, I bet. Got too big for the tank.",
					"Kids were throwing bread at it. It snapped at one of them." },
				"Good. Somebody dumped it, I'm telling you.", "Keep people off the bank", "Alright, everybody up off the bank. Now.",
				{ model = "crr_caiman_spectacled_m_00", name = "caiman", label = "Caiman", snap = 0.3, tarp = 0.3, bite = 0.15,
					tarp_row = "Throw a tarp over the caiman", taken = "FWC has the caiman. It's going to a sanctuary." }),
			panther = wild("Panther in a back yard", "Homeowner",
				"A homeowner reports a big cat in their back yard, crouched by the fence. Possibly a Florida panther.",
				"Find the cat, keep everyone indoors, and call FWC from the homeowner's list. Don't get close.",
				{ "It's a panther. A real one. It's just watching the house.", "It took a chicken. A whole chicken. Then sat down like it owned the place." },
				"Hurry, please. It keeps looking at the door.", "Tell the neighbours to stay inside", "Calling everyone on the street now. Nobody goes out.",
				{ model = "crm_panther_florida_m_00", name = "panther", label = "Florida panther", snap = 0.45, tarp = 0.5, bite = 0.3,
					tarp_row = "Throw a tarp over the panther", taken = "FWC darted the panther. It goes back to the preserve." }),
			cow = wild("Cow on the road", "Driver",
				"A cow is wandering down the middle of the road. Traffic is stopping and somebody's trying to lasso it.",
				"Find the cow, keep the drivers back, and call FWC (they'll send the livestock officer) from the driver's list.",
				{ "A cow. In the road. I've lived here thirty years and that's a first.",
					"Guy in a cowboy hat is trying to rope it with a phone charger." },
				"Thanks. I'm not moving till it's gone.", "Tell the drivers to stay in their cars", "Okay! Everybody back in the car, it kicks!",
				{ model = "crm_cattle_runaway_f_00", name = "cow", label = "Loose cow", snap = 0.15, tarp = 0.1, bite = 0.15,
					tarp_row = "Calm the cow down", taken = "The livestock officer walked the cow onto a trailer." }),
			chimp = wild("Chimp at a gas station", "Clerk",
				"A gas station clerk reports a chimpanzee on the pumps. It got loose from a private owner nearby.",
				"Find the chimp, keep customers away from it, and call FWC from the clerk's list.",
				{ "It's on pump four. It took a guy's sunglasses and a bag of chips. It's wearing a little vest.",
					"Its owner lives two streets over. Everybody knows. Nobody says anything." },
				"Please. It keeps pulling the nozzles out.", "Keep the customers back", "Everybody inside! Leave your cars!",
				{ model = "crm_chimpanzee_western_m_00", name = "chimp", label = "Chimpanzee", snap = 0.3, tarp = 0.3, bite = 0.2,
					tarp_row = "Throw a tarp over the chimp", taken = "FWC darted the chimp. The owner is getting a visit." }),
		},
	},
}
