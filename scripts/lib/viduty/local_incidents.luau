local Calls = {}

Calls.medical_assist = {
	title = "Medical assist", code = 3, weight = 2, emergency = true,
	variants = {
		collapse = {
			title = "Person collapsed", anchor = "patient", cast = { "patient", "caller" }, no_suspect = true, service = "ems",
			labels = { patient = "Patient", caller = "Caller" },
			place = { caller = { 3, 75 } },
			acts = { patient = "sit_hurt", caller = "watch patient" },
			say = "A caller is with someone who collapsed. Take the ambulance request from the scene.",
			hint = "Check the patient's condition, request EMS, and wait for a confirmed handoff.",
			lines = {
				patient = { hurt = "I got light-headed. I can't get back on my feet." },
				caller = { what = "They sat down suddenly. I stayed here with them and called you." },
			},
		},
	},
}

Calls.roadside_breakdown = {
	title = "Disabled vehicle", code = 2, weight = 2,
	variants = {
		stranded = {
			anchor = "caller", cast = { "caller" }, at_car = true, tyre = 0, no_suspect = true, service = "tow",
			by_car = { caller = true }, labels = { caller = "Stranded motorist" },
			say = "A stranded driver reports a flat tyre and asks for help getting the vehicle off the road.",
			hint = "Speak to the driver, check the tyre, and arrange recovery.",
			lines = { caller = {
				what = "I heard a pop and pulled over as soon as I could. There isn't a spare in the boot.",
				extra = { { key = "s_request_recovery", row = "Request recovery for this vehicle", needs = "tyre",
					text = "Thanks. I'll stay here until they get it loaded.", does = "tow" } },
			} },
			items = { { prompt = "Inspect the front tyre", title = "Roadside inspection", text = "The front tyre is flat and the sidewall is torn.", clue = "tyre", at_car = true } },
			clues = { tyre = "Roadside inspection confirmed a damaged tyre." }, required_clues = { "tyre" },
		},
	},
}

Calls.fuel_driveoff = {
	title = "Fuel drive-off", code = 2,
	variants = {
		receipt = {
			anchor = "caller", cast = { "caller" }, no_suspect = true, car = true,
			say = "A fuel clerk reports a drive-off. They have part of the plate and a transaction slip.",
			hint = "Interview the caller, inspect the slip, then send the partial plate to dispatch.",
			lines = { caller = {
				what = "Pump four had an open sale when the driver pulled away. I'm sure about the first few plate characters.",
				extra = { { key = "s_bolo", row = "Send the partial plate to dispatch", needs = "receipt", text = "I can send you the rest if the camera catches it.", does = "bolo" } },
			} },
			items = { { prompt = "Read fuel transaction slip", title = "Fuel transaction", text = "The unpaid transaction and the caller's partial plate are on the same slip.", clue = "receipt", needs = "caller_what" } },
			clues = { caller_what = "The clerk described an unpaid transaction.", receipt = "Fuel transaction slip and partial plate entered into evidence." },
			required_clues = { "receipt" }, resolve_rows = { "s_bolo" },
		},
	},
}

Calls.store_alarm = {
	title = "Retail hold-up", code = 3, emergency = true,
	fines = { { "Robbery", 1000 } },
	variants = {
		register = {
			anchor = "caller", cast = { "caller", "suspect", "witness" }, guilty = true,
			place = { suspect = { 12, 65 }, witness = { 4, 235 } },
			acts = { suspect = "watch caller", witness = "cower suspect" },
			odds = { arrive_run = 0.35, confront_run = 0.45 },
			labels = { caller = "Store employee", witness = "Customer" },
			say = "A store employee pressed the silent alarm. A customer is outside and one suspect is still close.",
			hint = "Identify the suspect using the witness and recover the till cash.",
			lines = {
				caller = { what = "They demanded the register and then walked out like they were just shopping." },
				witness = { what = "I saw them fold the cash into a paper sleeve before they left." },
				suspect = { story = "I was only waiting to get picked up." },
			},
			find = "till cash in a register sleeve", find_charge = "robbery",
			clues = { caller_what = "The employee reported a demand for the register.", witness_what = "A witness described the cash sleeve.",
				frisk = "Recovered cash in a register sleeve." },
			required_clues = { "witness_what", "frisk" }, proof = { "frisk" },
		},
	},
}

Calls.wallet_theft = {
	title = "Wallet theft", code = 2,
	variants = {
		terminal = {
			anchor = "victim", cast = { "victim", "suspect" }, guilty = true,
			place = { suspect = { 11, 95 } }, acts = { suspect = "walk_away" },
			say = "A caller had their wallet taken outside the convenience store.",
			hint = "Speak to the caller. Look for the wallet and compare the identification.",
			lines = { victim = { what = "They bumped my shoulder. When I reached for my wallet it was gone.", who = "I can point them out. They haven't gone far." },
				suspect = { story = "It was already on the ground when I got there." } },
			find = "a wallet containing the caller's identification", find_charge = "theft",
			clues = { victim_what = "The owner reported a distraction theft.", frisk = "Identification matched the caller." },
			required_clues = { "frisk" }, proof = { "frisk" },
		},
	},
}

Calls.parcel_theft = {
	title = "Residential parcel theft", code = 2,
	variants = {
		label = {
			anchor = "caller", cast = { "caller", "witness", "suspect" }, guilty = true,
			place = { witness = { 4, 200 }, suspect = { 15, 75 } },
			say = "A resident reports a parcel missing immediately after delivery. A neighbour saw who took it.",
			hint = "Compare the delivery label with the parcel and speak to the neighbour.",
			lines = { caller = { what = "The delivery notification arrived about a minute before it disappeared." },
				witness = { what = "They peeled off the shipping label before carrying the box away." },
				suspect = { story = "I picked up a delivery for myself." } },
			items = { { prompt = "Pick up discarded label", title = "Shipping label", text = "The torn label bears the resident's delivery address.", clue = "label", needs = "witness_what" } },
			find = "the opened parcel with its label torn off", find_charge = "theft",
			clues = { witness_what = "Neighbour saw the label discarded.", label = "Delivery address on the recovered label matched the report.", frisk = "Located the opened parcel." },
			required_clues = { "label", "frisk" }, proof = { "label", "frisk" },
		},
	},
}

Calls.marina_damage = {
	title = "Property damage report", code = 2,
	variants = {
		mooring = {
			title = "Mooring damage", anchor = "caller", cast = { "caller" }, no_suspect = true,
			say = "A boat owner reports damaged mooring equipment. The other party has left.",
			hint = "Interview the owner, document the damage, then file the report.",
			lines = { caller = { what = "The mounting plate was bent when I came back. Someone stopped here after we tied up.",
				extra = { { key = "s_damage_report", row = "File the damage report", text = "I'll leave everything where it is for the photographs.", needs = "damage" } },
			} },
			items = { { prompt = "Document the damaged fitting", title = "Damage survey", text = "Fresh scuffs and bent hardware. There is no information confirming who caused it.", clue = "damage", needs = "caller_what" } },
			clues = { damage = "Documented fresh damage without identifying a suspect." },
			required_clues = { "damage" }, resolve_rows = { "s_damage_report" },
		},
		parked_collision = {
			title = "Parked-car sideswipe", anchor = "caller", cast = { "caller" }, no_suspect = true,
			at_car = true, car = true, by_car = { caller = true },
			say = "A witness saw a vehicle sideswipe a parked car while leaving a loading area.",
			hint = "Check the parked car, interview the witness and circulate the plate fragment.",
			lines = { caller = { what = "The other driver clipped it and left. I wrote down the start of their plate.",
				extra = { { key = "s_bolo", row = "Circulate the witness's plate fragment", text = "That's all I could see.", needs = "paint", does = "bolo" } },
			} },
			items = { { prompt = "Inspect the marked car", title = "Collision marks", text = "A fresh scrape crosses the rear quarter panel.", clue = "paint", at_car = true } },
			clues = { paint = "Confirmed recent impact on the parked car." }, required_clues = { "paint" }, resolve_rows = { "s_bolo" },
		},
	},
}

Calls.found_property = {
	title = "Found property", code = 2,
	variants = {
		cooler = {
			title = "Found medical cooler", anchor = "caller", cast = { "caller" }, no_suspect = true,
			say = "A worker found a labelled medical cooler after a delivery crew left. They are holding it for police.",
			hint = "Verify the label against the caller's story and record the return.",
			lines = { caller = { what = "It was beside their trolley when they left. I moved it under cover and kept the lid closed.",
				extra = { { key = "s_property_return", row = "Log custody and arrange return", text = "I'll have the courier meet your unit here.", needs = "owner" } },
			} },
			items = { { prompt = "Check the shipping tag", title = "Property identification", text = "The tag has a service contact and an identifiable consignment number.", clue = "owner", needs = "caller_what" } },
			clues = { owner = "Recorded the cooler's consignment and return contact." }, required_clues = { "owner" },
			resolve_rows = { "s_property_return" },
		},
		keys = {
			title = "Missing house keys", anchor = "caller", cast = { "caller", "witness" }, no_suspect = true,
			place = { witness = { 6, 130 } },
			say = "A resident reported a missing key ring. A neighbour may have found it.",
			hint = "Check both accounts before returning the keys.",
			lines = {
				caller = { what = "There's a split blue tag on the ring. I noticed it missing when I went to lock up.",
					extra = { { key = "s_property_return", row = "Match the tag and return the keys", text = "That is the ring. Thank you.", needs = "witness_what" } } },
				witness = { what = "I found a key ring beside the drain. It has a blue tag with a crack through it." },
			},
			clues = { caller_what = "The owner described the key ring.", witness_what = "A neighbour confirmed the distinctive tag." },
			required_clues = { "caller_what", "witness_what" }, resolve_rows = { "s_property_return" },
		},
	},
}

return Calls
