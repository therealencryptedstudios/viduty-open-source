local function raid(title: string, notice: string, count: number, armed: number, runners: number, cargo: string, records: string, crisis: any?)
	local hostages = if crisis then crisis.hostages else 0
	local cast, place, roster, labels = { "caller" }, {}, {}, { caller = "Informant" }
	for i = 1, count - 1 do
		local role = "raid_" .. i
		local ring = math.floor((i - 1) / 16)
		local order = ((i - 1) * 2) % (count - 1) + 1
		local disposition = if order <= armed then "armed" elseif order <= armed + runners then "flee"
			elseif order <= armed + runners + hostages then "hostage"
			elseif order % 4 == 0 then "civilian" else "surrender"
		cast[i + 1] = role
		roster[role] = disposition
		place[role] = { 12 + ring * 9, ((i - 1) % 16) * 22.5 + ring * 11.25 }
		labels[role] = if disposition == "hostage" then "Hostage" elseif disposition == "civilian" then "Bystander" else "Raid suspect"
	end
	return {
		title = title, name = title, anchor = "caller", say = notice, cast = cast, place = place, raid = roster, labels = labels,
		crisis = crisis,
		hint = if crisis then "It goes loud in 20 seconds. Talk to the informant to buy time, and call SWAT on the Dispatch panel."
			else "It goes loud in a few seconds: the armed ones shoot, some run, the rest give up. Call SWAT on the Dispatch panel.",
		lines = {
			caller = {
				what = if crisis then crisis.brief
					else "The shipment and its paperwork are still here. Once we move in, expect some people to run and others to fight.",
			},
		},
		required_clues = { "raid_cargo", "raid_records" },
		items = {
			{ prompt = if crisis then crisis.first_prompt else "Log the seized cargo",
				title = if crisis then crisis.first_title else "Seized cargo", at = 9, needs = "raid_started",
				lead = if crisis then crisis.first_lead else "Dispatch marked the location of the cargo.", text = cargo, clue = "raid_cargo" },
			{ prompt = if crisis then crisis.second_prompt else "Collect the shipment records",
				title = if crisis then crisis.second_title else "Shipment records", at = 23, needs = "raid_cargo",
				lead = if crisis then crisis.second_lead else "The cargo tags point to a second evidence location.", text = records, clue = "raid_records" },
		},
		clues = { raid_started = "Raid commenced", raid_cargo = cargo, raid_records = records },
	}
end

local function crisis(hostages: number, releases: number, brief: string, bank: boolean)
	return {
		hostages = hostages, releases = releases, brief = brief,
		first_prompt = if bank then "Secure the marked cash bags" else "Secure the incident evidence",
		first_title = if bank then "Recovered cash" else "Incident evidence",
		first_lead = if bank then "Dispatch has marked the recovered cash." else "Dispatch marked the first evidence location.",
		second_prompt = if bank then "Collect the bank's incident record" else "Collect the witness record",
		second_title = if bank then "Bank incident record" else "Witness record",
		second_lead = if bank then "A staff member marked where to find the incident record." else "A witness marked the second evidence location.",
	}
end

local sites = require("viduty/incident_sites")

local function heist(site: any, notice: string, cargo: string, records: string, releases: number, brief: string)
	local scene = raid(site.name, notice, 1, 0, 0, cargo, records, crisis(0, releases, brief, true))
	scene.site = site
	scene.labels.caller = "Briefing contact"
	scene.items[1].needs = "safe_breach"
	scene.items[1].marked_bills = true
	scene.clues.safe_breach = "Cash safe breach reported"
	scene.hint = nil
	scene.labels.caller = "Fleeca negotiator"
	for i, slot in site.cast do
		local role = "raid_" .. i
		local disposition = slot[4]
		scene.cast[i + 1] = role
		scene.raid[role] = if disposition == "security" then "hostage" else disposition
		scene.labels[role] = if disposition == "security" then "Disarmed security guard"
			elseif disposition == "hostage" then "Hostage"
			elseif disposition == "civilian" then "Bank witness"
			elseif disposition == "armed" then "Armed robber" else "Robber"
	end
	return scene
end

-- manual = true: Dispatch never sends it by itself (these stand on a random pavement until
-- they have real places); it starts from the Dispatch panel's scenario list only.
return {
	drug_raid = {
		title = "Drug raid", code = 3, emergency = true, weight = 1, manual = true,
		variants = {
			distribution = raid("Drug raid · Street crew", "Drug raid. A dealing crew is working the street, some of them armed. An informant is waiting close by to point them out. Arrest the crew and seize the drugs.",
				14, 4, 3, "Seized packaged narcotics marked for distribution.", "Shipment sheets tie the cargo to several pickups."),
			stash = raid("Drug raid · Stash", "Drug raid. A crew is moving its stash, a few of them armed. An informant is waiting close by. Arrest the crew and seize the stash.",
				10, 3, 2, "Seized packages from the stash.", "Recorded the stash inventory and bag labels."),
		},
	},
	firearms_raid = {
		title = "Illegal firearms raid", code = 3, emergency = true, weight = 1, manual = true,
		variants = {
			shipment = raid("Gun raid · Shipment", "Gun raid. A crew is unloading a shipment of illegal guns and will use them. An informant is waiting close by. Arrest the crew and seize the crates.",
				14, 5, 3, "Seized crates containing illegal firearms.", "Logged the shipment paperwork and serial numbers."),
			depot = raid("Gun raid · Sellers", "Gun raid. A few people are selling illegal guns on the street. An informant is waiting close by. Arrest them and seize the guns.",
				10, 3, 2, "Seized illegal firearms held at the depot.", "Collected the records linking the recovered firearms to the depot."),
		},
	},
	contraband_raid = {
		title = "Stolen cargo raid", code = 3, emergency = true, weight = 1, manual = true,
		variants = {
			fenced_goods = raid("Stolen cargo raid", "Stolen cargo raid. A crew is selling a hijacked truckload on the street; most will run. An informant is waiting close by. Arrest who you can and log the cargo.",
				12, 2, 4, "Recovered stolen electronics and unopened cargo.", "The cargo labels match the stolen shipment report."),
		},
	},
	bank_heist = {
		title = "Bank heist", code = 3, emergency = true, weight = 1,
		variants = {
			lockdown = heist(sites.downtown, "Armed robbery in progress at Fleeca Bank in Downtown.",
				"Recovered the marked cash bags.", "Collected the bank's incident record.", 3,
				"Armed robbers are holding customers and a guard. Open negotiations here, then ask for a release. Use the marked entrance when you are ready to go in."),
			payday = heist(sites.ocean_beach, "Fleeca Bank in Ocean Beach South reports armed robbers and several hostages.",
				"Recovered cash bags tagged to the robbery.", "Logged the incident record and confirmed the bag tags.", 2,
				"Some robbers are staying with the hostages. Others are already looking for a way out."),
		},
	},
	hostage_crisis = {
		title = "Hostage situation", code = 3, emergency = true, weight = 1, manual = true,
		variants = {
			workplace = raid("Hostage situation · Workplace", "Hostage situation. Armed people are holding staff outside their workplace. Someone who got out is waiting close by. Get the hostages out and take the hostage-takers.",
				12, 3, 1, "Secured evidence connected to the hostage incident.", "Took custody of the witness record.",
				crisis(5, 2, "The staff are still there. Someone on the scene is willing to discuss a release.", false)),
			public_event = raid("Hostage situation · Public event", "Hostage situation. Armed people have taken hostages in a crowd at an event. Someone who got out is waiting close by. Get the hostages out and take the hostage-takers.",
				16, 4, 2, "Secured the incident evidence gathered at the scene.", "Collected the witness record from the event staff.",
				crisis(7, 3, "We've accounted for some of the crowd. The rest are waiting for help, and we have a line open.", false)),
		},
	},
	armed_standoff = {
		title = "Armed standoff", code = 3, emergency = true, weight = 1, manual = true,
		variants = {
			barricade = raid("Armed standoff", "Armed standoff. An armed group won't let a few bystanders leave. Someone who got out is waiting close by. Get the bystanders out and take the group.",
				12, 4, 1, "Recorded property recovered at the scene.", "Collected the statements of the people who got out.",
				crisis(4, 2, "There are bystanders caught with the group. They may let a few people leave if we speak first.", false)),
		},
	},

}
