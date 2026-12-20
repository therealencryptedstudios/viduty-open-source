-- viDuty: who a stopped person is (require("viduty/people"); People.new(call,
-- log)): sex, age group and affluence read from the game, and a made-up name,
-- date of birth, warrant check and frisk find picked once per person and kept.
local People = {}

local AGE_YEAR = 2026 -- dates of birth count ages back from this year
-- Who a person is, from the game: PED::IS_PED_MALE, and
-- PED::_DOES_VARIATION_FILTER_MATCH_PED "h,buf->b" with a filter that names one
-- thing at a time (read from the game's code 2026-12-08): +0x08 gender (-1 any),
-- +0x0C category 1-5 = the model's age group (child, young, adult, old,
-- ancient; the game's eAgeGroup), +0x10 index 0-4 = the person's affluence
-- (destitute, poor, average, rich, filthy rich; -1 any), +0x18..+0x30 tag
-- arrays (0 none). It only reads.
local AGE_GROUPS = { "child", "young", "adult", "old", "ancient" }
local AGE_RANGES = { { 13, 17 }, { 18, 29 }, { 30, 54 }, { 55, 74 }, { 75, 89 } }
local AGE_UNKNOWN = { 21, 60 }
local AFFLUENCE = { "destitute", "poor", "average", "rich", "filthy rich" }
-- Cash a frisk can find, by affluence (unknown: the middle row).
local CASH = { { 1, 15 }, { 5, 40 }, { 10, 120 }, { 60, 400 }, { 250, 1500 } }
-- First names by sex, then by generation: under 30, 30-54, 55 and over, so the
-- name fits the person's age.
local FIRST_NAMES = {
	male = {
		{ "Tyler", "Jayden", "Brandon", "Austin", "Kevin", "Malik", "Diego", "Ethan", "Jordan", "Cody", "Isaiah", "Mateo" },
		{ "Marcus", "Derek", "Carlos", "Jason", "Chris", "Anthony", "Luis", "Dwayne", "Brian", "Victor", "Eric", "Shawn" },
		{ "Harold", "Walter", "Raymond", "Earl", "Frank", "Gerald", "Roberto", "Leon", "Douglas", "Curtis", "Ernesto", "Lloyd" },
	},
	female = {
		{ "Brianna", "Kayla", "Destiny", "Madison", "Jasmine", "Alyssa", "Sofia", "Taylor", "Mia", "Aaliyah", "Hailey", "Gabriela" },
		{ "Monica", "Tanya", "Crystal", "Ashley", "Nicole", "Angela", "Maria", "Tamika", "Jennifer", "Lisa", "Veronica", "Stephanie" },
		{ "Dorothy", "Linda", "Barbara", "Gloria", "Shirley", "Carol", "Rosa", "Betty", "Patricia", "Brenda", "Delores", "Judith" },
	},
}
local LAST_NAMES = { "Reyes", "Walker", "Delgado", "Brooks", "Nguyen", "Carter", "Simmons", "Ortiz", "Hayes",
	"Bennett", "Morales", "Fisher", "Coleman", "Price", "Vasquez", "Turner", "Jackson", "Ramirez", "Miller",
	"Washington", "Kim", "Sullivan", "Castillo", "Harris" }
-- A frisk finds nothing 6 times in 10; otherwise one of these, or cash. A
-- find with a charge is a crime.
local FINDS = {
	{ text = "a pocket knife", charge = "carrying a concealed knife" },
	{ text = "a small bag of weed", charge = "possession of cannabis" },
	{ text = "a pill bottle with someone else's name on it", charge = "possession of prescription drugs" },
	{ text = "a lighter and a pack of cigarettes" },
}
-- Ask for ID also checks for warrants: one person in WANTED_IN is wanted.
local WANTED_IN = 6
local WARRANTS = { "unpaid fines", "failure to appear", "theft", "assault", "burglary" }
-- Foreign visitors (user 2026-12-15: "add foreign id's"): one person in FOREIGN_IN shows a
-- passport from one of these, with a name from its own pool. Verify last ID checks it with
-- the issuing country; there's no Leonida record. (Names plain: no hyphens or inner capitals.)
local FOREIGN_IN = 8
local COUNTRIES = {
	{ adj = "Mexican", male = { "Juan", "Carlos", "Luis", "Miguel", "Jorge", "Alejandro" },
		female = { "Maria", "Guadalupe", "Ana", "Sofia", "Lucia", "Fernanda" }, last = { "Hernandez", "Garcia", "Martinez", "Lopez", "Ramirez", "Flores" } },
	{ adj = "Cuban", male = { "Yoel", "Reinaldo", "Osvaldo", "Yasiel", "Ernesto" },
		female = { "Yanet", "Yudith", "Dayana", "Mariela", "Odalys" }, last = { "Rodriguez", "Perez", "Fernandez", "Diaz", "Alvarez", "Castillo" } },
	{ adj = "Colombian", male = { "Andres", "Santiago", "Camilo", "Julian", "Mauricio" },
		female = { "Valentina", "Catalina", "Daniela", "Paola", "Natalia" }, last = { "Gomez", "Restrepo", "Moreno", "Vargas", "Ospina", "Jaramillo" } },
	{ adj = "Brazilian", male = { "Joao", "Pedro", "Lucas", "Rafael", "Thiago" },
		female = { "Beatriz", "Camila", "Larissa", "Fernanda", "Juliana" }, last = { "Silva", "Santos", "Oliveira", "Souza", "Pereira", "Costa" } },
	{ adj = "Haitian", male = { "Jean", "Pierre", "Emmanuel", "Wesley", "Ricardo" },
		female = { "Marie", "Fabienne", "Nadege", "Rose", "Guerline" }, last = { "Joseph", "Pierre", "Louis", "Charles", "Desir", "Augustin" } },
	{ adj = "Jamaican", male = { "Andre", "Damian", "Ricardo", "Omar", "Kemar" },
		female = { "Shanice", "Tanisha", "Alicia", "Kimone", "Tamara" }, last = { "Campbell", "Brown", "Williams", "Clarke", "Thompson", "Grant" } },
	{ adj = "Canadian", male = { "Liam", "Ethan", "Mathieu", "Owen", "Gabriel" },
		female = { "Chloe", "Emma", "Genevieve", "Olivia", "Maude" }, last = { "Tremblay", "Roy", "Gagnon", "Wilson", "Bouchard", "Pelletier" } },
	{ adj = "British", male = { "Oliver", "Harry", "Jack", "George", "Callum" },
		female = { "Amelia", "Isla", "Poppy", "Charlotte", "Imogen" }, last = { "Smith", "Jones", "Taylor", "Davies", "Evans", "Hughes" } },
	{ adj = "German", male = { "Lukas", "Jonas", "Felix", "Maximilian", "Tobias" },
		female = { "Lena", "Hannah", "Anna", "Leonie", "Katharina" }, last = { "Muller", "Schmidt", "Schneider", "Fischer", "Weber", "Wagner" } },
	{ adj = "Venezuelan", male = { "Jose", "Daniel", "Gustavo", "Eduardo", "Rafael" },
		female = { "Daniela", "Andrea", "Gabriela", "Mariana", "Yelitza" }, last = { "Gonzalez", "Perez", "Sanchez", "Rojas", "Mendoza", "Briceno" } },
}
-- Fake IDs (user 2026-12-15, after Florinida FR): a made-up name and birth date on the card;
-- Verify last ID finds no such document (a charge, and their real name to ask for). One in
-- FAKE_IN carries one; someone wanted one in FAKE_WANTED_IN; someone under 21 one in
-- FAKE_YOUNG_IN, the card saying 21 to 24.
local FAKE_IN, FAKE_WANTED_IN, FAKE_YOUNG_IN = 30, 3, 5
-- Days in a sentence, by charge (warrants by what they're for; a Dispatch
-- call's charges too). Not a legal model: round, game-like numbers.
local DAYS: { [string]: number } = {
	["carrying a concealed knife"] = 30, ["possession of cannabis"] = 5, ["possession of prescription drugs"] = 20,
	["unpaid fines"] = 10, ["fake ID"] = 5, ["failure to appear"] = 30, theft = 60, assault = 120, burglary = 180,
	["car theft"] = 150, robbery = 365, shoplifting = 15, ["public intoxication"] = 2,
	["resisting arrest"] = 30, ["assaulting an officer"] = 180, ["assault with a deadly weapon"] = 365,
	["driving while suspended"] = 10, ["evading police"] = 60,
	-- A traffic stop's car search and breath test (roadside.luau).
	["driving under the influence"] = 10, ["open container"] = 2, ["possession of stolen property"] = 60,
	["unlawful possession of a firearm"] = 180, ["possession of cocaine"] = 90, ["possession of burglary tools"] = 30,
}
local DEFAULT_DAYS = 30
-- Ask where they're going: most give an ordinary answer; someone with
-- something to hide is often evasive (a hint, not proof).
local ORDINARY = { "Just heading home.", "To work. I'm already late.", "Getting something to eat.",
	"Visiting my sister, she lives a couple of streets over.", "Nowhere really, just out for a walk.",
	"To the store, I ran out of milk.", "Meeting a friend at the beach." }
local EVASIVE = { "Why do you care?", "Nowhere. Am I free to go?", "I... don't remember.",
	"Around. Is this going to take long?", "Do I have to answer that?" }

-- Sex, age group (1-5) and affluence (1-5) of a person, read once and kept;
-- nil parts are unknown.
export type Who = { male: boolean?, age: number?, affluence: number? }

type Call = (name: string, sig: string, ...any) -> (boolean, any)

local function pick(list: { string }): string
	return list[math.random(#list)]
end

-- The first of 1..n the filter matches, or nil when none or all do (a
-- filter that ignores the field would match all).
local function first_match(n: number, test: (number) -> boolean): number?
	local found: number? = nil
	local count = 0
	for i = 1, n do
		if test(i) then
			count += 1
			found = found or i
		end
	end
	return if count == 1 then found else nil
end

-- "a woman in her 20s" from what the game says about a person (People.who).
function People.describe(w: Who): string
	local male, age = w.male, w.age
	if male == nil then
		return if age == 1 then "a teenager" elseif age == 5 then "an elderly person" else "someone"
	end
	local noun, their = if male then "a man" else "a woman", if male then "his" else "her"
	if age == 1 then
		return if male then "a teenage boy" else "a teenage girl"
	elseif age == 2 then
		return noun .. " in " .. their .. " 20s"
	elseif age == 3 then
		return noun .. " in " .. their .. " 30s or 40s"
	elseif age == 4 then
		return noun .. " in " .. their .. " 50s or 60s"
	elseif age == 5 then
		return "an elderly " .. (if male then "man" else "woman")
	end
	return noun
end

-- he / him / his / man for a person (they / them / their / person when the
-- game didn't say).
function People.pronouns(w: Who): { he: string, him: string, his: string, man: string }
	if w.male == true then
		return { he = "he", him = "him", his = "his", man = "man" }
	elseif w.male == false then
		return { he = "she", him = "her", his = "her", man = "woman" }
	end
	return { he = "they", him = "them", his = "their", man = "person" }
end

function People.new(call: Call, log: (string) -> ())
	local talk_who: { [string]: Who } = {}
	local talk_seen: { [string]: string } = {}
	-- What an ID, a frisk or the where answer will say, rolled before it's
	-- shown (people.peek: a conversation knows what someone hides): {text,
	-- name?, warrant?, charge?}. Charges and the name count once it's shown.
	local rolled: { [string]: any } = {}
	-- What the officer found out: the name on their ID, and the charges (a
	-- warrant, a find), in the order found.
	local names: { [string]: string } = {}
	local found: { [string]: { string } } = {}
	local function charge(person: string, what: string)
		local list = found[person] or {}
		found[person] = list
		if not table.find(list, what) then
			table.insert(list, what)
		end
	end
	-- Set by a Dispatch call (police.profile): the suspect's warrant, and their
	-- find with its charge.
	local presets: { [string]: { warrant: string?, find: string?, charge: string? } } = {}
	-- Asks the game's variation filter about one thing (see AGE_GROUPS above).
	local who_filter: buffer? = if buffer ~= nil then buffer.create(0x30) else nil

	local function filter_says(person: string, category: number, index: number): boolean
		local f = who_filter
		if f == nil then
			return false
		end
		buffer.fill(f, 0, 0)
		buffer.writei32(f, 0x08, -1)
		buffer.writei32(f, 0x0C, category)
		buffer.writei32(f, 0x10, index)
		local ok, yes = call("PED::_DOES_VARIATION_FILTER_MATCH_PED", "h,buf->b", person, f)
		return ok and yes == true
	end

	local people = {}

	function people.who(person: string): Who
		local w = talk_who[person]
		if w ~= nil then
			return w
		end
		local ok, male = call("PED::IS_PED_MALE", "h->b", person)
		w = {
			male = if ok and type(male) == "boolean" then male else nil,
			age = first_match(5, function(c) return filter_says(person, c, -1) end),
			affluence = first_match(5, function(i) return filter_says(person, 0, i - 1) end),
		}
		talk_who[person] = w
		log(string.format("person read: %s, age group %s, %s", if w.male == nil then "sex unknown" elseif w.male then "man" else "woman",
			if w.age then AGE_GROUPS[w.age] else "unknown", if w.affluence then AFFLUENCE[w.affluence] else "affluence unknown"))
		return w
	end

	-- A Dispatch call's facts about its suspect: their ID shows the warrant,
	-- the frisk finds the goods. Anything picked for them before goes.
	function people.preset(person: string, warrant: string?, find: string?, find_charge: string?)
		presets[person] = { warrant = warrant, find = find, charge = find_charge }
		talk_seen["id" .. person] = nil
		talk_seen["frisk" .. person] = nil
		talk_seen["where" .. person] = nil
		rolled["id" .. person] = nil
		rolled["frisk" .. person] = nil
		rolled["where" .. person] = nil
		found[person] = nil
	end

	-- A charge from what they did (ran, fought): on the booking sheet.
	function people.add_charge(person: string, what: string)
		charge(person, what)
	end

	-- A charge taken back (a find you pocketed: it never reaches the booking sheet).
	function people.drop_charge(person: string, what: string)
		local list = found[person]
		local i = if list ~= nil then table.find(list, what) else nil
		if list ~= nil and i ~= nil then
			table.remove(list, i)
		end
	end

	-- What the frisk finds from now on (a weapon they pulled), with its charge.
	function people.set_find(person: string, find: string, find_charge: string?)
		local p = presets[person] or {}
		presets[person] = p
		p.find = find
		p.charge = find_charge
		talk_seen["frisk" .. person] = nil
		rolled["frisk" .. person] = nil
	end

	-- The name on their ID, once asked for.
	function people.name(person: string): string?
		return names[person]
	end

	-- The charges found so far, joined with "; ", and the days they add up to.
	function people.charges(person: string): (string, number)
		local list = found[person] or {}
		local days = 0
		for _, c in list do
			local what = string.match(c, "^warrant for (.+)$") or c
			days += DAYS[what] or DEFAULT_DAYS
		end
		return table.concat(list, "; "), days
	end

	-- What a person's made-up ID ("id"), frisk find ("frisk") or answer to
	-- where they're going ("where") holds, picked the first time and kept:
	-- {text, name?, warrant?, charge?}. Nothing is shown or charged by this.
	local function roll(person: string, what: string): any
		local key = what .. person
		local r = rolled[key]
		if r ~= nil then
			return r
		end
		local w = people.who(person)
		local preset = presets[person]
		r = {}
		if what == "id" then
			local range = if w.age then AGE_RANGES[w.age] else AGE_UNKNOWN
			local age = math.random(range[1], range[2])
			local male = w.male
			if male == nil then
				male = math.random(2) == 1
			end
			local first_names = FIRST_NAMES[if male then "male" else "female"]
			local generation = if age < 30 then 1 elseif age < 55 then 2 else 3
			local land = if math.random(FOREIGN_IN) == 1 then COUNTRIES[math.random(#COUNTRIES)] else nil
			local firsts: { string } = if land ~= nil then (if male then land.male else land.female) else first_names[generation]
			local lasts: { string } = if land ~= nil then land.last else LAST_NAMES
			local name = pick(firsts) .. " " .. pick(lasts)
			local month, day = math.random(12), math.random(28)
			local warrant = if preset ~= nil and preset.warrant ~= nil then preset.warrant
				elseif math.random(WANTED_IN) == 1 then pick(WARRANTS) else nil
			r.name = name
			r.birth = string.format("%d/%d/%d", month, day, AGE_YEAR - age)
			r.warrant = warrant
			r.charge = if warrant ~= nil then "warrant for " .. warrant else nil
			r.text = string.format("%s, born %d/%d/%d. %s", name, month, day, AGE_YEAR - age,
				if warrant ~= nil then "WANTED: " .. warrant .. "." else "No warrants.")
			r.doc = if land ~= nil then land.adj .. " passport" else "Leonida driver licence"
			r.foreign = land ~= nil
			if math.random(if warrant ~= nil then FAKE_WANTED_IN elseif age < 21 then FAKE_YOUNG_IN else FAKE_IN) == 1 then
				local fake = name
				for _ = 1, 4 do
					if fake ~= name then break end
					fake = pick(firsts) .. " " .. pick(lasts)
				end
				r.fake = true
				r.presented_name = fake
				r.presented_birth = string.format("%d/%d/%d", math.random(12), math.random(28),
					if age < 21 then AGE_YEAR - math.random(21, 24) else AGE_YEAR - age)
			end
		elseif what == "where" then
			local hiding = preset ~= nil or found[person] ~= nil
			r.text = "\"" .. pick(if (hiding and math.random(3) <= 2) or (not hiding and math.random(8) == 1) then EVASIVE else ORDINARY) .. "\""
		elseif preset ~= nil and preset.find ~= nil then
			r.text = "Found " .. preset.find .. "."
			if preset.charge ~= nil then
				r.charge = preset.charge
				r.text ..= " Charge: " .. preset.charge .. "."
			end
		elseif math.random(10) <= 6 then
			r.text = "Nothing on them."
		else
			local cash = CASH[w.affluence or 3]
			local n = math.random(#FINDS + 1)
			local find = if n <= #FINDS then FINDS[n] else nil
			r.text = "Found " .. (if find ~= nil then find.text else string.format("$%d in cash", math.random(cash[1], cash[2]))) .. "."
			if find ~= nil and find.charge ~= nil then
				r.charge = find.charge
				r.text ..= " Charge: " .. find.charge .. "."
			end
		end
		rolled[key] = r
		return r
	end

	-- What their ID, frisk or where answer will say, before it's shown.
	function people.peek(person: string, what: string): any
		return roll(person, what)
	end

	-- A person's made-up ID ("id"), frisk find ("frisk") or answer to where
	-- they're going ("where"), as shown: its name and charges count from now.
	function people.text(person: string, what: string): string
		local key = what .. person
		local text = talk_seen[key]
		if text ~= nil then
			return text
		end
		local r = roll(person, what)
		if r.name ~= nil then
			names[person] = r.name
		end
		if r.charge ~= nil then
			charge(person, r.charge)
		end
		text = r.text
		talk_seen[key] = text
		log(what .. ": " .. text)
		return text
	end

	function people.document(person: string): (string, string, string, string, string, boolean, boolean)
		local record = roll(person, "id")
		if record.presented_birth == nil then
			record.presented_birth = record.birth
			record.presented_name = record.name
		end
		return record.presented_name, record.presented_birth, record.name, record.birth, record.doc or "Leonida driver licence",
			record.fake == true, record.foreign == true
	end

	-- Verify last ID found their card fake: their real name is asked for from now on (convo.luau).
	function people.fake_found(person: string)
		roll(person, "id").fake_found = true
	end

	return people
end

return People
