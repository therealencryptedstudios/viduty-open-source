-- viDuty: the police agencies of Leonida and the areas they cover
-- (require("viduty/agencies")). Kept by the duty kit: lib/viduty/agency.luau
-- dresses you in the agency's uniform and brings its car; the radio's units
-- come from it too (lib/viduty/backup.luau).
--
--   Agencies.at(x, y, z) -> Agency  whose area a point is in. The game keeps
--       a map of police jurisdictions: LAW::_GET_JURISDICTION_AT_COORDS gives
--       the id of the area a point is in (0: none), and AREAS says which
--       agency that is. An id AREAS doesn't know, or no answer: the agency
--       whose CENTRE is nearest. Answers are kept per CELL_M square.
--   Agencies.get(key) -> Agency?
--   Agencies.of_area(id) -> Agency?  a game area's agency, with its car
--   Agencies.area(x, y, z) -> number?  the game's area id (nil: no answer)
--   Agencies.init(call)  the native call to use (else vise.native.call)
--
-- Agency: key, name ("Vice City Police Department"), short ("Vice City
-- Police": on cards and in lines), kind ("city", "county", "state"), code
-- (the two letters in the game's model names), men / women (the officers'
-- models: the game's own street officers of the agency), officers (men,
-- then women), car = {model, preset?, name} (its patrol car: a model and the
-- game preset that gives it the agency's livery and lights), cars (all of
-- its cars, car first).
-- Names: the game's own text (its impound lots and stations: "Patio de
-- apreensoes da Policia de Vice Beach", "Escritorio do Delegado do Distrito
-- Kelly", "Policia Rodoviaria de Leonida").
-- Models: s_m_x_<code>_policeambient_00 / s_f_x_..., keys by mm3_64
-- (tools\night\kit\hashes.py).

local Agencies = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
export type Car = { model: string, preset: number?, name: string, look: { number }? } -- look: Util.fit_look's
export type Agency = {
	key: string,
	name: string,
	short: string,
	kind: string,
	code: string,
	men: { string },
	women: { string },
	desk_men: { string }?, -- put over the men's clothes (towns with no street officers)
	desk_women: { string }?,
	base_men: { string }?, -- under the desk officer's clothes, first that covers yours (towns with no street officers)
	base_women: { string }?,
	officers: { string },
	car: Car,
	cars: { Car },
	centre: { number },
}

-- vise-validate: model-hash (every 16-digit key below is a model)
-- Under the desk officer's clothes in Key Lento and Ambrosia (no street
-- officers there): a street officer whose clothes cover all of yours and have
-- no vest (live 12-11: the boat base left its vest and cap on). The first that
-- comes is kept (read-backs after going off and on duty never match, run
-- 122020); the next only when one doesn't come, the town's boat officer last.
-- Hamlet's covers Jason (run 095810, 114934); the others are untried.
local BASE_MEN = { "0xEAF0F93068C22048", "0x0BAF7D0D002F6FFE", "0x2E713F3A837DDE71", "0x22E42094ED6623D4" } -- ha, vb, ca street; kl boat
local BASE_WOMEN_KL = { "0x2B13D818F3E5E50D", "0x104FC936332E200B", "0xED75019EC9F6E151", "0x771F3F79D38015C0" }
local BASE_MEN_AB = { "0xEAF0F93068C22048", "0x0BAF7D0D002F6FFE", "0x2E713F3A837DDE71", "0xB6CC503E51E60839" } -- ab boat last
local BASE_WOMEN_AB = { "0x2B13D818F3E5E50D", "0x104FC936332E200B", "0xED75019EC9F6E151", "0x5EAA8DB4E0D4C9EB" }
local STANIER = "0xBF0A70C52349C98F" -- stanierg2, Vapid Stanier G2
local LOWLINE = "0xE72C86983FEF4C16" -- lowline, Vapid Lowline
local MONTAGNE = "0xAB8A9425D879B1C4" -- montagne, an SUV
local BUFFALO = "0x006FB8715D528CAE" -- buffalo6, Bravado Buffalo
local BISON = "0x090032E09079F6FE" -- bison1800, Bravado Bison 1800, a pickup
local LANDSTALKER = "0x0969E976D376E60B" -- landstalker2, Dundreary Landstalker XL
-- The cars the game itself sends in each area (2026-12-18 census): a police preset of
-- the model (law check true live for each), then the look of a car the game sent.
-- Kelly County's Bison 900 has no police preset (no lights): it keeps its Stanier;
-- Vice-Dale's areas sent none in the census: it keeps its Montagne.
local Looks = require("viduty/agency_looks")
local BUFFALO_PRESET, BISON_PRESET, LANDSTALKER_PRESET = 0x84F29776, 0x272B583F, 0x82D4A58C

-- A car that gets a look takes its model's CIVILIAN preset instead (2026-12-18, cars always
-- black): a police preset puts the car on the model's police mod kit, which takes no paint,
-- so the look's paint never went on and the car kept the kit's black. On the civilian kit
-- every item of the game's car goes on, lightbar included, and the lights work (seen live
-- for each area's look). The game's law check is then false: computer.luau and reader.luau
-- count your patrol car anyway (patrol_hex), as they did for Key Lento's white car.
local CIVILIAN_PRESET: { [string]: number } = {
	[BUFFALO] = 0xF47867E5,
	[STANIER] = 0x228A1F1A,
	[LOWLINE] = 0x06540D01,
	[MONTAGNE] = 0x6FCF6F64,
	[BISON] = 0x11597203,
	[LANDSTALKER] = 0x0E744229,
}

local function car(model: string, preset: number?, name: string, look: { number }?): Car
	if look ~= nil then
		preset = CIVILIAN_PRESET[model] or preset
	end
	return { model = model, preset = preset, name = name, look = look }
end

-- Key Lento's white car: the game's own white Montagne at the Key Lento station
-- isn't a preset (none of the police presets is white), it's mod items. Read
-- by sitting in it with tools/car_look_probe.luau (2026-12-11): slot hash, mod
-- item hash, ... for all 154 slots it had filled, CHASSIS first. Put on ours
-- by Util.fit_look after the preset, in every slot it fills.
local KL_LOOK = {
	0xD418625E, 0x07A3F7C0, 0x02C719AD, 0x1A0723F2, 0x03BC4FB4, 0x31CA7EF5, 0x05271C29, 0x3FEE5791,
	0x07A2ACF0, 0xE3CE7611, 0x07BE9004, 0xD68406E6, 0x07FD5385, 0x86DC1A2A, 0x0C11AE5A, 0xB0CE883C,
	0x0D18AAB9, 0xFA62E35F, 0x0DE015EA, 0xDF75618D, 0x10D5FCF9, 0x708876EB, 0x1324C9DA, 0xEAB2BA57,
	0x142F3ECC, 0x5131CA5F, 0x1466F110, 0x951D9C0C, 0x17937B6A, 0xC2864E17, 0x18EC47FB, 0x3A5E7F0C,
	0x1E07A7C7, 0xF80F7138, 0x1FD596CB, 0x6FDFBF3F, 0x20DF7F59, 0x670F8D4C, 0x216993EA, 0x7CE5ED10,
	0x228A800E, 0x18B078D1, 0x24CA341C, 0x3BB5C845, 0x25A87527, 0x415E8319, 0x287B46B3, 0xF8273C61,
	0x2964C66A, 0x7E6C0562, 0x2A8F6816, 0x0EAC3BE5, 0x2AA9244F, 0x683F9392, 0x2B81A780, 0x05F50F71,
	0x2D2757FB, 0x8C8BC67F, 0x2FBB0D9A, 0xB2BFA7A8, 0x312AAB15, 0xDE6C6DB6, 0x3140AEBB, 0x172CC303,
	0x32A87BF6, 0x0D8A2752, 0x33AA7C14, 0x02D41A6B, 0x341C88CA, 0xC90F0651, 0x34396D26, 0xBC61F4C6,
	0x357978A1, 0x13DFA405, 0x35C7E31D, 0xC59A03AB, 0x36CEDDE9, 0xD10FED8F, 0x3932473B, 0x02BEEEEE,
	0x39D5E253, 0x9BEE0758, 0x3B15E7E2, 0xB7EC0DD7, 0x3C1EC8FF, 0xCF38E03F, 0x3D40B0E3, 0x7062DED2,
	0x3DAFD9EE, 0x105DBED7, 0x3E6B7CF0, 0xD2F9D6BD, 0x3FF7D4B1, 0x156E2DA0, 0x40665BB5, 0x5AA7D621,
	0x40C38113, 0x83F17461, 0x40F88895, 0xF1CF0D89, 0x41504F3F, 0x19E54102, 0x41842DC9, 0x9CCD770E,
	0x41B9EDE0, 0x67D53B08, 0x41D16C7E, 0x68BC3B8F, 0x4B9516FD, 0x5DBE22D4, 0x4FD7AD01, 0x1771567A,
	0x52A6543A, 0x2A5CA4F2, 0x53A49CE6, 0xB8A8476E, 0x5421DE2E, 0xCBA0E700, 0x562E47CD, 0x9F3E274A,
	0x568C4DC1, 0xE07E9B46, 0x578961CD, 0x6EA87D37, 0x578DE5E6, 0xFB968D63, 0x59682587, 0xF95B2EB3,
	0x59F17AF5, 0xF3DD47EF, 0x5A3D8325, 0xF124D5AA, 0x5C667635, 0x6E48E7FB, 0x5D7B0C1C, 0x6CD224D5,
	0x5DEA4CAC, 0xBBDE1E93, 0x5FBD8E4D, 0x9F2E474B, 0x610A5726, 0x39C92275, 0x624C7A83, 0xD2A86560,
	0x632B6F33, 0x80A306CF, 0x635872AA, 0x6F5E90CB, 0x673756C7, 0xDC4AC3FF, 0x6B020859, 0x674D1AA8,
	0x6BB95519, 0xE98F6CA0, 0x6DE8311A, 0x547568B0, 0x6E24E5B7, 0x4FD248B1, 0x6F642B5A, 0xB5B05FD4,
	0x7057084C, 0xEB30AAFB, 0x72C8FC3A, 0x4F1B49CC, 0x737522EC, 0x1C06D296, 0x73CEB82F, 0xFDDE2F44,
	0x75139CD6, 0x3D6B5B2B, 0x75939B79, 0xF3228B66, 0x76694229, 0x46564C08, 0x76EA25FC, 0xBCF151CD,
	0x77246EEA, 0xD238666F, 0x77EB1976, 0xA47C7007, 0x7CBF2DCE, 0x42F9FBFD, 0x7EB78BC5, 0x97452B3F,
	0x7F520968, 0xC3A8A3FB, 0x805D8F10, 0xFEC0D8CA, 0x814A6407, 0x615DD057, 0x815F9AAD, 0x24D289D8,
	0x838441F1, 0x9AEAD1E9, 0x85BCBEED, 0xF20D3E14, 0x85BE39BE, 0x56544852, 0x88084838, 0x2A99048E,
	0x892F1B11, 0x89F1A5A2, 0x89FF4ACF, 0x5497BF7D, 0x8A28644C, 0xBAE6A806, 0x8A2D1486, 0x2798DA69,
	0x8AC08784, 0x9D6D6B4C, 0x8BE1DC83, 0xB652A0BB, 0x8C570222, 0x3A402C7E, 0x8DE64860, 0xA86B1720,
	0x8ECA95B0, 0x876F6D18, 0x96853611, 0x5EFDCEED, 0x96E85435, 0x785D7AF9, 0x9E63D3EB, 0x5B57D780,
	0x9F20AA3F, 0x09AD1256, 0x9FF02482, 0x866734BD, 0xA008B82C, 0x19F49B7B, 0xA00E9BB6, 0xFFE8F2C5,
	0xA0E3AB7F, 0xA8864ED1, 0xA239AC32, 0x56DFECD0, 0xA352D2D2, 0x232BE68A, 0xA3F3538A, 0x454727A6,
	0xA4148D12, 0x81C0C69B, 0xA4A1D57E, 0x4B253772, 0xA6C3459D, 0xC7962957, 0xAACA74E4, 0xD114C808,
	0xAACE9DA3, 0x89F88AB3, 0xAB14FFE1, 0x4BE56A14, 0xACE68306, 0xBE2AB100, 0xAD04B881, 0x8F6C99F0,
	0xB3749B39, 0x9DBF0777, 0xB4E0AA5F, 0x80DEA2CE, 0xC22B0BD3, 0xFB76CEB1, 0xC98DBEA6, 0x9B0D2C20,
	0xCDAC6FC5, 0x0180C1FB, 0xCE34FE6B, 0x78A686BB, 0xCEC314C1, 0xE07DBDEE, 0xD0A80A29, 0x70BA620A,
	0xD24D2E65, 0x66579EB2, 0xD489479D, 0xFC702453, 0xD628C6AD, 0x009A9996, 0xDA607094, 0xC387ADFC,
	0xDB0D6047, 0x79BD3C46, 0xDD9E4400, 0xF33FD98E, 0xDDF53267, 0xFDC9D78A, 0xDE13880B, 0xA2F413D8,
	0xE2F7859B, 0xFB34BC59, 0xE68E11F7, 0x0D4B6F95, 0xE74062BD, 0xD8F61C7F, 0xF225A922, 0xEF330996,
	0xF50312CD, 0x5ECF4C3F, 0xF8451DD4, 0x4B52FC69, 0xF9391309, 0x9F2C2BE3, 0xFAD87EE4, 0x99F16C5D,
	0xFD903EB7, 0x74151025, 0xFDB508CB, 0x07446F7B,
}

local LIST: { Agency } = {
	{
		key = "vcpd", code = "vc", kind = "city",
		name = "Vice City Police Department", short = "Vice City Police",
		-- No street officer of its own in the game's files: its bike officers.
		men = { "0xB16CFC6294DBBBDC" }, women = { "0xDFF477347FAC5072" },
		car = car(BUFFALO, BUFFALO_PRESET, "Buffalo", Looks.vc_1),
		cars = { car(BUFFALO, BUFFALO_PRESET, "Buffalo", Looks.vc_1), car(MONTAGNE, 0x38332F67, "Montagne", Looks.vc_2) }, officers = {},
		centre = { -672, -386 },
	},
	{
		key = "vbpd", code = "vb", kind = "city",
		name = "Vice Beach Police Department", short = "Vice Beach Police",
		men = { "0x0BAF7D0D002F6FFE" }, women = { "0x104FC936332E200B" },
		car = car(BUFFALO, BUFFALO_PRESET, "Buffalo", Looks.vb_1),
		cars = { car(BUFFALO, BUFFALO_PRESET, "Buffalo", Looks.vb_1), car(BUFFALO, BUFFALO_PRESET, "Buffalo (2)", Looks.vb_2) }, officers = {},
		centre = { 1314, 1184 },
	},
	{
		key = "vdpd", code = "vd", kind = "city",
		name = "Vice-Dale Police Department", short = "Vice-Dale Police",
		men = { "0x72C8F87830F72363" }, women = { "0x83D0A21E7FFBCD25" },
		car = car(MONTAGNE, 0x38332F67, "Montagne"), cars = {}, officers = {},
		centre = { -2661, -1763 },
	},
	{
		key = "hapd", code = "ha", kind = "city",
		name = "Hamlet Police Department", short = "Hamlet Police",
		men = { "0xEAF0F93068C22048" }, women = { "0x2B13D818F3E5E50D" },
		car = car(STANIER, 0x2CA274DE, "Stanier", Looks.ha_1), cars = {}, officers = {},
		centre = { -2761, -3272 },
	},
	{
		key = "capd", code = "ca", kind = "city",
		name = "Capri Police Department", short = "Capri Police",
		men = { "0x2E713F3A837DDE71" }, women = { "0xED75019EC9F6E151" },
		car = car(BUFFALO, BUFFALO_PRESET, "Buffalo", Looks.ca_1),
		cars = { car(BUFFALO, BUFFALO_PRESET, "Buffalo", Looks.ca_1), car(BUFFALO, BUFFALO_PRESET, "Buffalo (2)", Looks.ca_2) }, officers = {},
		centre = { -6982, 262 },
	},
	{
		key = "klpd", code = "kl", kind = "city",
		name = "Key Lento Police Department", short = "Key Lento Police",
		men = { "0x22E42094ED6623D4" }, women = { "0x771F3F79D38015C0" }, -- boat officers (no street model)
		desk_men = { "0x48FA43A3052A9F80" }, desk_women = { "0x36CB5213A45139F9" }, -- desk officers, over the base
		base_men = BASE_MEN, base_women = BASE_WOMEN_KL,
		-- Preset 6FCF6F64 (a plain police Montagne) under the white look. The
		-- game doesn't count it as police; the presets it does count (black
		-- 38332F67 ...) won't take the white paint, before or under it (live
		-- 2026-12-11). The lightbar takes it through lightbar.emergency_vehicle.
		car = car(MONTAGNE, 0x6FCF6F64, "Montagne", KL_LOOK),
		cars = { car(MONTAGNE, 0x6FCF6F64, "Montagne", KL_LOOK), car(LOWLINE, 0xA8CE1EF9, "Lowline", Looks.kl_2) }, officers = {},
		centre = { -2601, -6309 },
	},
	{
		key = "abpd", code = "ab", kind = "city",
		name = "Ambrosia Police Department", short = "Ambrosia Police",
		men = { "0xB6CC503E51E60839" }, women = { "0x5EAA8DB4E0D4C9EB" }, -- boat officers (no street model)
		desk_men = { "0xFB38739E1536B27F" }, desk_women = { "0xE0D227A44387B3E9" }, -- desk officers, over the base
		base_men = BASE_MEN_AB, base_women = BASE_WOMEN_AB,
		car = car(LOWLINE, 0xA8CE1EF9, "Lowline", Looks.ab_1),
		cars = { car(LOWLINE, 0xA8CE1EF9, "Lowline", Looks.ab_1), car(LOWLINE, 0xA8CE1EF9, "Lowline (2)", Looks.ab_2) }, officers = {},
		centre = { -2827, 3875 },
	},
	{
		key = "pgpd", code = "pg", kind = "city",
		name = "Port Gellhorn Police Department", short = "Port Gellhorn Police",
		men = { "0x9A48388B0AD1E29F" }, women = { "0x420981563ABB7F00" },
		car = car(STANIER, 0x2CA274DE, "Stanier", Looks.pg_1),
		cars = { car(STANIER, 0x2CA274DE, "Stanier", Looks.pg_1), car(BISON, BISON_PRESET, "Bison", Looks.pg_2) }, officers = {},
		centre = { -6492, 3933 },
	},
	{
		key = "kcso", code = "kc", kind = "county",
		name = "Kelly County Sheriff's Office", short = "Kelly County Sheriff",
		men = { "0x5F3CE8B799B5FDBD" }, women = { "0x3B070EE77EACCE7E" },
		car = car(STANIER, 0x7F8AE636, "Stanier"), cars = {}, officers = {},
		centre = { -5306, -3856 },
	},
	{
		key = "lcso", code = "lc", kind = "county",
		name = "Leonard County Sheriff's Office", short = "Leonard County Sheriff",
		men = { "0x95B5EA049863CC93" }, women = { "0xC3710A826B814AD4" },
		car = car(BISON, BISON_PRESET, "Bison", Looks.lc_1), cars = {}, officers = {},
		centre = { -5999, 3079 },
	},
	{
		key = "lxso", code = "lx", kind = "county",
		name = "Lummox County Sheriff's Office", short = "Lummox County Sheriff",
		men = { "0x59D92C7037B22B6B" }, women = { "0x04A809E3AC04CBC5" },
		car = car(LANDSTALKER, LANDSTALKER_PRESET, "Landstalker", Looks.lx_1), cars = {}, officers = {},
		centre = { -1348, 4285 },
	},
	{
		key = "mcso", code = "mc", kind = "county",
		name = "Mariana County Sheriff's Office", short = "Mariana County Sheriff",
		men = { "0xFCD7E3A6DE7A1CA3" }, women = { "0xD76B8C486AFE330F" },
		car = car(BISON, BISON_PRESET, "Bison", Looks.mc_1), cars = {}, officers = {},
		centre = { -4335, 6947 },
	},
	{
		key = "lhp", code = "hp", kind = "state",
		name = "Leonida Highway Patrol", short = "Highway Patrol",
		men = { "0x98DE1B2A94C0E721" }, women = { "0x3FE601453841B7C1" },
		-- No area of its own on the game's map (set it with kit_agency): a
		-- Stanier with the plain "PATROL" look.
		car = car(STANIER, 0xD75192A7, "Stanier"), cars = {}, officers = {},
		centre = { -2529, 7934 },
	},
}

-- The game's police areas (LAW::_GET_JURISDICTION_AT_COORDS ids, mapped by
-- tools\night\kit\kit_probe.luau on 2026-12-11): whose area it is (car:
-- an area's own patrol car, if it ever needs one; none do now).
-- The patrol cars: the game picks an agency's cars by tags (VehicleModelSets
-- items ask for the police tag 79FBB0C5 plus the agency's own; the area's
-- display hash is NOT a livery: a plain grey car, live 06:3x). The presets
-- are the game's police liveries (VEHICLE::_APPLY_VEHICLE_PRESET_BY_HASH),
-- each seen live with lights and the law check (runs 20261211-083343 and
-- -091132, the AFK driver's night_kit_liveries) and read off the car:
-- 2CA274DE "City of Hamlet Police" (white Stanier), 38332F67 "Vice-Dale
-- Police" (Montagne), 9C9F68DE "Leonard County Sheriff" (Montagne),
-- 8BDE041C "Lummox County Sheriff" (Stanier), 7F8AE636 a sheriff's Stanier
-- (its county not read), D75192A7 and A8CE1EF9 black with a blue "Police"
-- stripe, no town on them (Stanier, Lowline). An agency with no livery of its
-- own gets the plain "Police" one, on a model its sets use.
-- Sure: Vice City (the city), Vice Beach, Hamlet (its station), Key Lento
-- (its sign). From the map's shape and the cars: Vice-Dale (around the city
-- and the airport), Ambrosia (inland, boats), Port Gellhorn and Capri (west
-- coast). Which county is which of the four sheriff's areas is a guess.
type Area = { key: string, car: Car? }
local AREAS: { [number]: Area } = {
	[0x53D45990] = { key = "vcpd" }, -- Vice City
	[0xDB11C23A] = { key = "vbpd" }, -- Vice Beach
	[0x47BB00B2] = { key = "vbpd" }, -- Vice Beach, north
	[0x9AAAA694] = { key = "vbpd" }, -- the island south of Vice Beach
	[0xDAD12E19] = { key = "vdpd" }, -- around Vice City
	[0xDA5E32BB] = { key = "vdpd" }, -- the airport side
	[0x57F0D646] = { key = "hapd" }, -- Hamlet
	[0x8DFE5035] = { key = "hapd" }, -- east of Hamlet
	[0x439D2706] = { key = "klpd" }, -- Key Lento
	[0x73D3DF94] = { key = "abpd" }, -- Ambrosia
	[0x93F4EB89] = { key = "pgpd" }, -- Port Gellhorn
	[0x14B57221] = { key = "capd" }, -- Capri
	[0x0812EE80] = { key = "kcso" }, -- the south-west
	[0x821D7253] = { key = "kcso" }, -- a town in it
	[0x95A35AF4] = { key = "kcso" }, -- its far south-west
	[0x78A5CFCD] = { key = "lcso" }, -- the west
	[0x593A247C] = { key = "lcso" },
	[0x4D3B385A] = { key = "lcso" },
	[0x4F04612E] = { key = "lcso" },
	[0x3241908D] = { key = "lxso" }, -- north of Vice City
	[0x85B035DD] = { key = "lxso" }, -- a town in it
	[0x1D77E76C] = { key = "lxso" }, -- a town on its coast
	[0x6ECDB4D4] = { key = "mcso" }, -- the north
	[0xC327C530] = { key = "mcso" },
	[0xFF5B0FFF] = { key = "mcso" },
}

local BY_KEY: { [string]: Agency } = {}
for _, a in LIST do
	if #a.cars == 0 then
		a.cars = { a.car }
	end
	for _, m in a.men do
		table.insert(a.officers, m)
	end
	for _, m in a.women do
		table.insert(a.officers, m)
	end
	for _, m in a.desk_men or {} do
		table.insert(a.officers, m)
	end
	for _, m in a.desk_women or {} do
		table.insert(a.officers, m)
	end
	BY_KEY[a.key] = a
end
local FALLBACK = BY_KEY.vcpd

local CELL_M = 100 -- answers are kept per square this size
local KEEP = 512 -- squares kept at most (then the list starts again)
local cache: { [string]: Agency } = {}
local kept = 0
local caller: Call? = nil

Agencies.LIST = LIST
Agencies.AREAS = AREAS
-- Every agency's street officers (not desk staff): the police who patrol an
-- area, whoever's it is.
local PATROL_MEN: { string } = {}
local PATROL_WOMEN: { string } = {}
for _, a in LIST do
	if a.key ~= "klpd" and a.key ~= "abpd" then -- those two: desk staff only
		for _, m in a.men do
			table.insert(PATROL_MEN, m)
		end
		for _, m in a.women do
			table.insert(PATROL_WOMEN, m)
		end
	end
end
Agencies.PATROL_MEN = PATROL_MEN
Agencies.PATROL_WOMEN = PATROL_WOMEN

function Agencies.init(call: Call)
	caller = call
end

local function native(name: string, sig: string, ...: any): (boolean, any)
	if caller ~= nil then
		local ok, r = (caller :: Call)(name, sig, ...)
		return ok, r
	end
	if vise == nil or vise.native == nil then
		return false, nil
	end
	local ok, r = pcall(vise.native.call, name, sig, ...)
	return ok, r
end

function Agencies.get(key: string): Agency?
	return BY_KEY[key]
end

function Agencies.area(x: number, y: number, z: number): number?
	local ok, id = native("LAW::_GET_JURISDICTION_AT_COORDS", "v3->u32", x, y, z)
	return if ok and type(id) == "number" then id else nil
end

local function nearest(x: number, y: number): Agency
	local best, best_d = FALLBACK, math.huge
	for _, a in LIST do
		local d = (a.centre[1] - x) ^ 2 + (a.centre[2] - y) ^ 2
		if d < best_d then
			best, best_d = a, d
		end
	end
	return best
end

-- An area's agency, with the area's own car (kept: one copy per area).
local per_area: { [number]: Agency } = {}
local function in_area(id: number): Agency?
	local done = per_area[id]
	if done ~= nil then
		return done
	end
	local area = AREAS[id]
	local a = if area ~= nil then BY_KEY[area.key] else nil
	if area == nil or a == nil then
		return nil
	end
	if area.car == nil then
		return a -- the agency's own car
	end
	local copy = table.clone(a)
	copy.car = area.car :: Car
	local own = area.car :: Car
	local cars = { own }
	for _, c in a.cars do
		if c.model ~= own.model or c.preset ~= own.preset then
			table.insert(cars, c)
		end
	end
	copy.cars = cars
	per_area[id] = copy
	return copy
end

-- The agency of one of the game's areas, with that area's own car (nil: an
-- area AREAS doesn't know).
function Agencies.of_area(id: number): Agency?
	return in_area(id)
end

-- Also says how it was found: "area" (the game's map), "near" (the nearest
-- centre: an area AREAS doesn't know), "none" (no answer from the game).
function Agencies.find(x: number, y: number, z: number): (Agency, string, number?)
	local id = Agencies.area(x, y, z)
	if id == nil then
		return nearest(x, y), "none", nil
	end
	local hit = in_area(id)
	if hit ~= nil then
		return hit, "area", id
	end
	return nearest(x, y), "near", id
end

function Agencies.at(x: number, y: number, z: number): Agency
	local cell = math.floor(x / CELL_M) .. "," .. math.floor(y / CELL_M)
	local hit = cache[cell]
	if hit ~= nil then
		return hit
	end
	local a = Agencies.find(x, y, z)
	if kept >= KEEP then
		table.clear(cache)
		kept = 0
	end
	cache[cell] = a
	kept += 1
	return a
end

return Agencies
