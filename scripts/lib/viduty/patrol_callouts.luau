return {
	noise_complaint = {
		title = "Noise complaint", code = 2, weight = 2,
		variants = {
			house_party = {
				anchor = "caller", cast = { "caller", "host" }, no_suspect = true, feature = "noise",
				labels = { caller = "Neighbour", host = "Party host" },
				say = "A neighbour reports loud music from a gathering. Meet them outside.",
				hint = "Hear the complaint, speak to the host, then stay near the scene before clearing the complaint.",
				lines = {
					caller = { what = "I asked them once already. It went quiet for a minute, then started again." },
					host = { what = "I didn't realise you could hear it from across the street.",
						extra = { { key = "noise_reduce", row = "Ask them to turn off the music", text = "All right. I'll switch it off.",
							needs = "caller_what", does = "noise_reduce" } },
					},
				},
				clues = { caller_what = "Neighbour reported repeated noise.", quiet = "The host agreed to keep the music off." },
				required_clues = { "caller_what", "quiet" },
			},
		},
	},
	missing_pet = {
		title = "Missing dog", code = 2, weight = 2,
		variants = {
			loose = {
				anchor = "caller", cast = { "caller" }, no_suspect = true, feature = "pet",
				labels = { caller = "Dog owner" },
				say = "A dog got loose near a residential street. The owner is waiting outside.",
				hint = "Get a description, search the marked area on foot, and lead the dog back.",
				lines = { caller = { what = "It's a Labrador. He bolted when the gate opened. He tends to hide when he's scared." } },
				clues = { caller_what = "The owner described the missing Labrador.", reunited = "Returned the dog to its owner." },
				required_clues = { "reunited" },
			},
		},
	},
	street_race = {
		title = "Street racing", code = 3, emergency = true, weight = 1,
		variants = {
			two_cars = {
				anchor = "caller", cast = { "caller" }, no_suspect = true, feature = "race",
				labels = { caller = "Witness" },
				say = "A witness reported two cars driving at racing speeds. Meet them clear of the road.",
				hint = "Speak to the witness. Follow the marked cars, stop the drivers, and account for both.",
				lines = { caller = { what = "Those two cars have been using this stretch as a starting line." } },
				clues = { caller_what = "Witness identified the two race cars.", race_cleared = "Both drivers accounted for." },
				required_clues = { "race_cleared" },
			},
		},
	},
	fugitive_search = {
		title = "Fugitive search", code = 3, emergency = true, weight = 1,
		fines = { { "Escape from custody", 500 } },
		variants = {
			last_seen = {
				anchor = "caller", cast = { "caller", "suspect" }, guilty = true, feature = "fugitive",
				warrant_var = "charge", vars = { charge = "escape from custody" }, odds = { id_run = 0.55 },
				say = "A witness saw a wanted fugitive leave the road. Meet the witness before searching.",
				hint = "Get the last direction of travel, search on foot, and confirm the warrant.",
				lines = {
					caller = { what = "I saw them cut through the open area beside the road. They were trying to stay out of sight." },
					suspect = { story = "I'm just walking home. You must have the wrong person." },
				},
				clues = { caller_what = "Witness confirmed the direction of travel.", warrant = "Confirmed the escape warrant." },
				required_clues = { "caller_what", "warrant" },
			},
			sighting = {
				title = "Fugitive BOLO sighting", anchor = "caller", cast = { "caller", "suspect" }, guilty = true, feature = "fugitive",
				warrant_var = "charge", vars = { charge = "escape from custody" }, odds = { id_run = 0.35 },
				say = "A caller spotted the fugitive from the earlier search. Confirm the sighting.",
				hint = "Speak to the new witness and check the suspect's warrant.",
				lines = {
					caller = { what = "The person matched the lookout. I last saw them here, just off the road." },
					suspect = { story = "You've got nothing on me." },
				},
				clues = { caller_what = "Follow-up witness confirmed the BOLO sighting.", warrant = "Confirmed the escape warrant." },
				required_clues = { "caller_what", "warrant" },
			},
		},
	},
}
