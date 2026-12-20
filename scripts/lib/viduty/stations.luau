-- viDuty: every police station in Leonida (require("viduty/stations")). You go
-- on duty at one: its locker room (lib/viduty/locker.luau, the "Locker room"
-- prompt by map.luau) starts your shift with the station's agency. People
-- you arrest are booked at any of them (lib/viduty/booking.luau), and they
-- are on the map while you're on duty (lib/viduty/map.luau).
--
-- Where they come from: the game's own place list (runtime hash dump
-- shyncf-source/gta6-runtime-hashes, data/locations): the three stations it
-- names ("Delegacia de ...") and the Highway Patrol post have a place point;
-- every station also has the police impound lot the game lists for it
-- ("Patio de apreensoes da Policia de ..."), and for the rest that lot is the
-- only listed point. Port Gellhorn uses the surveyed station entrance. Kelly,
-- Lummox and Mariana counties have no station or lot in the list.
--
-- Station: key, name (short, on screen), title ("Vice City police station"),
-- agency (lib/viduty/agencies.luau key), x, y, z (where the locker room
-- prompt is and you book people), location (the place label: the game's
-- location id station_access.luau unlocks, the three seen live; nil for the
-- rest), lot (the impound lot).

local Stations = {}

export type Station = {
	key: string,
	name: string,
	title: string,
	agency: string,
	x: number,
	y: number,
	z: number,
	location: number?,
	lot: { number },
}

local LIST: { Station } = {
	{ key = "vc", name = "Vice City", title = "Vice City police station", agency = "vcpd",
		x = -1276.3, y = -1414.8, z = 4.0, location = 0xAEDA53CF, lot = { -1253.7, -1382.9, 3.0 } },
	{ key = "vd", name = "Vice-Dale", title = "Vice-Dale police station", agency = "vdpd",
		x = -793.5, y = 804.2, z = 5.6, location = 0xFEFDA97B, lot = { -743.0, 719.2, 6.2 } },
	{ key = "ha", name = "Hamlet", title = "Hamlet police station", agency = "hapd",
		x = -2644.8, y = -3518.2, z = 11.0, location = 0x045D4402, lot = { -2678.0, -3583.6, 8.0 } },
	{ key = "hp", name = "Highway Patrol", title = "Leonida Highway Patrol post", agency = "lhp",
		x = -2529.1, y = 7934.0, z = 25.1, lot = { -2546.4, 7919.4, 26.1 } },
	{ key = "vbs", name = "Vice Beach", title = "Vice Beach police station", agency = "vbpd",
		x = 1464.0, y = 381.6, z = 2.8, lot = { 1464.0, 381.6, 2.8 } },
	{ key = "vbn", name = "Vice Beach North", title = "Vice Beach police station (north)", agency = "vbpd",
		x = 1417.5, y = 2569.4, z = 2.6, lot = { 1417.5, 2569.4, 2.6 } },
	{ key = "ab", name = "Ambrosia", title = "Ambrosia police station", agency = "abpd",
		x = -2888.3, y = 4299.7, z = 24.3, lot = { -2888.3, 4299.7, 24.3 } },
	{ key = "ca", name = "Capri", title = "Capri police station", agency = "capd",
		x = -7095.4, y = 248.7, z = 7.4, lot = { -7095.4, 248.7, 7.4 } },
	{ key = "kl", name = "Key Lento", title = "Key Lento police station", agency = "klpd",
		x = -2779.9, y = -6201.7, z = 3.4, lot = { -2779.9, -6201.7, 3.4 } },
	{ key = "pg", name = "Port Gellhorn", title = "Port Gellhorn police station", agency = "pgpd",
		x = -6246.783, y = 3121.418, z = 6.242, lot = { -6246.4, 3168.4, 6.7 } },
	{ key = "lc", name = "Leonard County", title = "Leonard County Sheriff's Office", agency = "lcso",
		x = 146.1, y = 4096.9, z = 4.8, lot = { 146.1, 4096.9, 4.8 } },
}
Stations.LIST = LIST

local BY_NAME: { [string]: Station } = {}
for _, s in LIST do
	BY_NAME[s.name] = s
	BY_NAME[s.key] = s
end

-- A station by its name or key.
function Stations.get(name: string): Station?
	return BY_NAME[name]
end

-- The station nearest a point, and how far it is (metres, on the ground).
function Stations.nearest(x: number, y: number): (Station, number)
	local best, near = LIST[1], math.huge
	for _, s in LIST do
		local d = math.sqrt((x - s.x) ^ 2 + (y - s.y) ^ 2)
		if d < near then
			best, near = s, d
		end
	end
	return best, near
end

return Stations
