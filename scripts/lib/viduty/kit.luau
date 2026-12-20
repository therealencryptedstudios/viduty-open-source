-- viDuty: the duty kit, part 1: the uniform (require("viduty/kit");
-- Kit.new(ctx)). Driven by lib/viduty/agency.luau: start(agency) on duty,
-- stop(why) off duty, loaded(on, agency) once a load knows the duty state,
-- poll(me) every poll (half a second). Emits police.uniform {on, agency,
-- checked}: on = the uniform went on (true) or came off (false); checked =
-- the look was read back and matches.
--
-- Where the uniform comes from: an officer of your agency, of your sex (the
-- agency's own street officer models, lib/viduty/agencies.luau). One within
-- LOOK_M lends their clothes; with none near, one is asked for out of sight
-- (VISE::_CREATE_PED, TAILOR_BACK_M behind you) and lends them as soon as they
-- appear; then they are put SEND_AWAY_M away, out of the game's people range
-- (a script can't delete a person it didn't make through a game script), and
-- any still about at off duty too. Only your agency's own models lend: never
-- another agency's officer (or a tailor left from another shift). Only the clothes are copied
-- (MISC::_COPY_PED_BASE_OUTFIT_TO_COLLECTION): a full copy puts their head
-- on you (live 2026-12-09).
--
-- Dressing: VISE::_LOAD_OUTFIT_COLLECTION loads a collection's look,
-- MISC::_GET_APPEARANCE_OF_OUTFIT_COLLECTION gives the look request (12
-- bytes, carried as "h"), MISC::_HAS_OUTFIT_REQUEST_LOADED says when it has
-- streamed in, and INVENTORY::_APPLY_INVENTORY_ITEM_TO_PED puts it on: in the
-- stored-outfit mode (true), which changes only the clothes, for the
-- uniform; in the plain mode for your own clothes, which are a full copy.
--
-- The check (why the uniform didn't always go on: it depended on an officer
-- being near, the "spare" outfit it used then was a desk uniform, a game
-- restart on duty left your own clothes on while the kit thought the uniform
-- was on, and nothing read it back): after dressing, your clothes are
-- copied and loaded, and that look is compared with the uniform's and with
-- the look you had before. The uniform's look: put on. Your old look: it
-- didn't take: a fresh copy from an officer is put on (the game won't load a
-- collection twice), up to DRESS_TRIES, then "No uniform". Only the clothes
-- part of a look is compared (its first 4 bytes differ for every copy).
-- Neither: your clothes changed, but not into the officer's: only part of it
-- went on, a layer of yours is left (live 10:0x: your own top with Key
-- Lento's trousers). That officer model's clothes don't cover yours: it is
-- noted (kept between sessions) and another officer's uniform is tried, up
-- to PARTIAL_TRIES; then it is left as it is. Your look
-- before is read even after a restart (read only, never kept as your
-- clothes): an apply that answered true but left the tank top on (07:52)
-- reads as unchanged. On duty the look is checked again every
-- CHECK_EVERY polls: changed clothes (a restart, a cutscene, a wardrobe) get
-- the uniform back. The uniform's look is kept in storage, so a script reload
-- on duty finds it still on and a game restart puts it on again.
--
-- Off duty: back into the clothes you had on before (a full copy taken just
-- before the uniform, put on as your whole look, so every uniform piece goes).
-- The copy's handle is kept in storage (kit_own): a script reload on duty
-- finds it again (live 12:2x: without it, off duty left the base's vest on);
-- a game restart forgets it. With no copy (a restart), your character's
-- active outfit is put on instead (stored-outfit mode: uniform pieces where
-- it has none stay until a load).
-- Natives: the outfit ones are traced clean (2026-12-09-duty-kit-re.md
-- section 2) and used live since 2026-12-09; VISE::_CREATE_PED and the people
-- search are used live by lib/viduty/units.luau. Never
-- _SET_HANDLE_OF_PERSCHAR_OUTFIT (it crashed the game on the active outfit),
-- SET_PED_AS_NO_LONGER_NEEDED or DELETE_PED (they look up a script thread).


local UniformFit = require("viduty/uniform_fit")
local Kit = {}

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)
export type Ctx = { call: Call, log: (string) -> (), status: (string) -> (), vise: any, owner: string?, layer_desk: boolean? }

local LOADER = "VISE::_LOAD_OUTFIT_COLLECTION"
local CREATE_PED = "VISE::_CREATE_PED"
local NO_OUTFIT = 0xFFFF -- _GET_HANDLE_OF_PERSCHAR_OUTFIT: none
local LOOK_M = 120.0 -- an officer of your agency this close lends their uniform
local PEOPLE = 1 -- _GET_ENTITIES_NEAR_POINT type
local TAILOR_BACK_M = 14.0 -- an officer is asked for this far behind you
local TAILOR_FIND_M = 10.0 -- and looked for this close to that spot
local TAILOR_POLLS = 24 -- polls (12 s) for them to appear
local SEND_AWAY_M = 600.0 -- a tailor is put this far away once copied (out of the game's people range)
local LOAD_POLLS = 20 -- polls (10 s) an outfit may take to load
local DRESS_TRIES = 3 -- dressings in a row whose check says your clothes didn't change
local SETTLE_POLLS = 4 -- polls (2 s) after putting it on before your look is read (it shows a moment later)
local OWN_READS = 2 -- reads that still find your own clothes before the uniform goes on again
local SOURCE_TRIES = 3 -- officers asked for in a row
local CHECK_EVERY = 40 -- polls (20 s) between checks on duty
local REDRESS_MAX = 6 -- uniforms put back on in one shift (then left as you are)
local PARTIAL_TRIES = 1 -- your agency's uniforms tried again after one went on only in part
local EMPTY_LO = string.rep("\0", 8) -- the game's default (empty) look starts with 8 zero bytes

local function hex(s: string): string
	return (string.gsub(s, ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

-- An older caller (lib/viduty/traffic.luau ran the kit until 2026-12-11) gets
-- a kit that does nothing: lib/viduty/agency.luau runs it now.
local function idle()
	return {
		duty = function(_now: boolean) end,
		poll = function() end,
		tick = function(_me: string) end,
		dressed = function(): boolean
			return false
		end,
	}
end

function Kit.new(ctx: Ctx)
	if ctx.owner ~= "agency" then
		return idle()
	end
	local call, log, status, vise = ctx.call, ctx.log, ctx.status, ctx.vise
	local storage = vise.storage
	-- Agencies with only desk and boat officers (Key Lento, Ambrosia): a base
	-- officer's clothes go on first, to cover your own top (a street officer
	-- with no vest: agencies' base_men/base_women, the first that comes is
	-- kept; the boat officer last; live 12-11 the boat base left its vest and
	-- cap), then the desk officer's over them (setting
	-- kit_layer_desk_over_boat; off = the boat officer's alone).
	local LAYER_DESK = ctx.layer_desk ~= false

	-- phase: "off", "source" (finding an officer), "dress" (loading, then
	-- putting on), "check" (reading back), "on", "undress" (off duty: your
	-- clothes going back on), "failed" (nothing more to try this shift).
	local phase = "off"
	local agency: any = nil
	local polls = 0 -- in this phase
	local since_check = 0
	local own: number? = nil -- your clothes before the uniform (a full copy)
	local own_look: string? = nil -- the look you had before the uniform
	local before_look: string? = nil -- what you wore just before this dressing (read even after a restart)
	local uniform: number? = nil -- the uniform's collection
	local fitted: number? = nil
	local fit_evidence: any = nil
	local fit_ped: string? = nil
	local fit_attempted = false
	local uniform_look: string? = nil
	local dress_tries, source_tries, redressed = 0, 0, 0
	local source_why = ""
	local uniform_model: string? = nil -- the model of the officer whose clothes the uniform is
	local partial = 0 -- uniforms this shift that went on only in part
	local layer_step: string? = nil -- "top": the desk officer's clothes are being put over the base officer's
	local layer_top: number? = nil -- the desk officer's collection
	local base_look: string? = nil -- your look with the boat officer's clothes on
	local top_reads = 0
	local base_tried: { [string]: boolean } = {} -- base officers tried this shift
	local base_reads = 0 -- read-backs of a base that didn't match (one more is taken)
	-- Officer models whose clothes don't cover yours (live 10:0x: Key Lento's
	-- left your own top on), kept between sessions: never asked for again.
	local misfit: { [string]: boolean } = {}
	do
		local kept = storage.get("kit_misfit")
		if type(kept) == "string" then
			for m in string.gmatch(kept, "[^,]+") do
				misfit[m] = true
			end
		end
	end
	local tailor: { x: number, y: number, z: number, model: string, before: { [string]: boolean } }? = nil
	local job: { coll: number, req: string?, stored: boolean, polls: number, what: string }? = nil
	local check: { coll: number, polls: number, why: string }? = nil
	local no_loader = false
	local wearing = false -- the uniform was put on this shift (the game said yes)
	local settle = 0 -- polls to wait before your look is read
	local own_reads = 0 -- reads in a row since dressing that found your own clothes
	local character: number? = nil -- who you were when the uniform was picked (Jason, Lucia)
	local k = {}

	local function character_now(): number?
		local ok, c = call("PLAYER::_GET_PLAYER_CHARACTER_HASH", "i32->u32", 0)
		return if ok and type(c) == "number" and c ~= 0 then c else nil
	end

	local function position(entity: string): (number?, number?, number?)
		local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
		if ok then
			return x, y, z
		end
		return nil, nil, nil
	end

	local function people_near(x: number, y: number, z: number, r: number): { string }
		local list: { string } = {}
		local ok_set, set = call("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
		if not ok_set then
			return list
		end
		if call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, r, set, PEOPLE) then
			local ok_n, n = call("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
			for i = 0, (if ok_n then n else 0) - 1 do
				local ok_item, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
				if ok_item then
					local ok_e, e = call("MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
					if ok_e and vise.native.handle_valid(e) then
						table.insert(list, e)
					end
				end
			end
		end
		call("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
		return list
	end

	local function model_of(entity: string): string?
		local ok, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entity)
		return if ok and type(m) == "string" then m else nil
	end

	local function release(coll: number?)
		if coll ~= nil then
			call("MISC::_RELEASE_OUTFIT_COLLECTION", "i32->", coll)
		end
	end

	-- A new collection holding what a ped wears (`clothes_only`: without the
	-- head and body), or nil.
	local function copy_of(ped: string, clothes_only: boolean): number?
		local ok_c, coll = call("MISC::_REQUEST_OUTFIT_COLLECTION", "->i32")
		if not ok_c or type(coll) ~= "number" then
			return nil
		end
		local _, copied = call(if clothes_only then "MISC::_COPY_PED_BASE_OUTFIT_TO_COLLECTION" else "MISC::_COPY_PED_OUTFIT_TO_COLLECTION",
			"h,i32->b", ped, coll)
		if copied ~= true then
			release(coll)
			return nil
		end
		return coll
	end

	-- Starts loading a collection's look; false when the game (or this VISE) won't.
	local function load(coll: number): boolean
		local ok, taken = call(LOADER, "i32->b", coll)
		if not ok then
			no_loader = true
		end
		return taken == true
	end

	-- The look request of a loaded collection, or nil (not loaded yet).
	local function look_of(coll: number): string?
		local ok, req = call("MISC::_GET_APPEARANCE_OF_OUTFIT_COLLECTION", "i32->h", coll)
		if not ok or type(req) ~= "string" or #req < 12 or string.sub(req, 1, 8) == EMPTY_LO then
			return nil
		end
		return req
	end

	-- What a look is made of: a look's first 4 bytes differ for every copy of
	-- the same clothes, the rest is the clothes (live 2026-12-11, 3 copies).
	local function clothes(look: string): string
		return string.sub(look, 5, 12)
	end

	local function me_now(): string?
		local ok, me = call("PLAYER::PLAYER_PED_ID", "->h")
		return if ok and vise.native.handle_valid(me) then me else nil
	end

	local function male(ped: string): boolean
		local _, m = call("PED::IS_PED_MALE", "h->b", ped)
		return m ~= false
	end

	local function set_phase(p: string)
		phase, polls = p, 0
	end

	local function fail(why: string)
		log("uniform: none, " .. why)
		status("No uniform: " .. why .. ".")
		set_phase("failed")
	end

	-- Your look now: a copy of your clothes is loaded; check_tick reads it.
	local function start_check(why: string): boolean
		local me = me_now()
		if me == nil then
			return false
		end
		local coll = copy_of(me, true)
		if coll == nil or not load(coll) then
			release(coll)
			log("uniform check (" .. why .. "): your clothes could not be read")
			return false
		end
		check = { coll = coll, polls = 0, why = why }
		return true
	end

	-- Dressing: a collection whose look is put on you once it has loaded.
	local function dress(coll: number, stored: boolean, what: string): boolean
		if not load(coll) then
			log(string.format("dress (%s): collection %d not loaded (%s)", what, coll,
				if no_loader then "this VISE has no " .. LOADER else "the game refused it"))
			return false
		end
		job = { coll = coll, req = nil, stored = stored, polls = 0, what = what }
		return true
	end

	-- Ends a shift's uniform and its copies.
	local function clear_fit()
		release(fitted)
		fitted, fit_evidence, fit_ped = nil, nil, nil
	end

	local function drop_uniform()
		clear_fit()
		release(uniform)
		release(layer_top)
		uniform, uniform_look, layer_top, layer_step, base_look = nil, nil, nil, nil, nil
	end

	-- The desk officers whose clothes go over the base officer's, for you.
	local function desk_models(me: string): { string }
		if agency == nil or not LAYER_DESK then
			return {}
		end
		local l = if male(me) then agency.desk_men else agency.desk_women
		return if type(l) == "table" then l else {}
	end

	-- The base under the desk officer's clothes: the ones not tried this
	-- shift, in order (whether one covers you depends on what you wear, so
	-- nothing is kept between sessions). nil: no layering for you.
	local function base_models(me: string): { string }?
		if layer_step ~= nil or #desk_models(me) == 0 then
			return nil
		end
		local l = if male(me) then agency.base_men else agency.base_women
		if type(l) ~= "table" then
			return nil
		end
		local out = {}
		for _, m in l do
			if not base_tried[m] then
				table.insert(out, m)
			end
		end
		return out
	end

	-- The models that fit you, from a list.
	local function fitting(models: { string }): { string }
		local out = {}
		for _, m in models do
			if not misfit[m] then
				table.insert(out, m)
			end
		end
		return out
	end

	-- Your agency's own officer models, the ones that fit you first; never
	-- another agency's (live 10:3x: Key Lento got Hamlet's uniform from a
	-- street officer and from a Hamlet tailor left standing).
	local function officer_models(me: string): { string }
		if agency == nil then
			return {}
		end
		if layer_step == "top" then
			return desk_models(me)
		end
		local base = base_models(me)
		if base ~= nil then
			return base
		end
		local all = if male(me) then agency.men else agency.women
		local own = fitting(all)
		return if #own > 0 then own else all
	end

	-- An officer of these models within LOOK_M, nearest first.
	local function officer_near(me: string, models: { string }): (string?, number)
		local x, y, z = position(me)
		if x == nil or y == nil or z == nil or #models == 0 then
			return nil, 0
		end
		local best, best_d = nil, math.huge
		for _, person in people_near(x, y, z, LOOK_M) do
			local m = model_of(person)
			if person ~= me and m ~= nil and table.find(models, m) ~= nil then
				local px, py, pz = position(person)
				if px ~= nil and py ~= nil and pz ~= nil then
					local d = math.sqrt((px - x) ^ 2 + (py - y) ^ 2 + (pz - z) ^ 2)
					if d < best_d then
						best, best_d = person, d
					end
				end
			end
		end
		return best, best_d
	end

	local now_on: (checked: boolean) -> ()

	-- Officers asked for (tailors) that appeared: sent away once their clothes
	-- are copied. A script can't delete a person (DELETE_PED / DELETE_ENTITY
	-- look up a game script thread: a freeze), so they are put far out of
	-- range, where the game's own clean-up takes them.
	local made: { string } = {}
	local function send_away(person: string)
		if not vise.native.handle_valid(person) then
			return
		end
		local x, y, z = position(person)
		local me = me_now()
		local mx, my = nil, nil
		if me ~= nil then
			mx, my = position(me)
		end
		if x == nil or y == nil or z == nil then
			return
		end
		local dx, dy = 1.0, 0.0
		if mx ~= nil and my ~= nil then
			local d = math.sqrt((x - mx) ^ 2 + (y - (my :: number)) ^ 2)
			if d > 0.5 then
				dx, dy = (x - mx) / d, (y - (my :: number)) / d
			end
		end
		call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", person, x + dx * SEND_AWAY_M, y + dy * SEND_AWAY_M, z, false, false, false, 0.0)
	end
	local function send_all_away(why: string)
		local n = 0
		for _, p in made do
			if vise.native.handle_valid(p) then
				send_away(p)
				n += 1
			end
		end
		table.clear(made)
		if n > 0 then
			log(string.format("uniform: %d officer(s) asked for sent away (%s)", n, why))
		end
	end

	-- The uniform from this officer: copied, then put on.
	local function take_from(cop: string, how: string)
		fit_attempted = false
		clear_fit()
		local coll = copy_of(cop, true)
		if coll == nil then
			log("uniform: the officer's clothes could not be copied (" .. how .. ")")
			return
		end
		if layer_step == "top" then
			-- The desk officer's clothes, over the base officer's.
			release(layer_top)
			layer_top = coll
			source_why = how
			log(string.format("uniform layers: the desk officer's clothes (model %s) go over the base officer's", tostring(model_of(cop))))
			if dress(coll, true, "uniform top layer, " .. how) then
				set_phase("dress")
			else
				-- Not loaded: the boat officer's clothes stay.
				release(layer_top)
				layer_top, layer_step = nil, nil
				log("uniform layers: the desk officer's clothes didn't load: the base officer's alone")
				uniform_look = base_look
				now_on(true)
			end
			return
		end
		drop_uniform()
		uniform = coll
		uniform_model = model_of(cop)
		local me_b = me_now()
		if uniform_model ~= nil and me_b ~= nil and base_models(me_b) ~= nil then
			base_tried[uniform_model :: string] = true
			log(string.format("uniform layers: base officer's clothes (model %s) first", tostring(uniform_model)))
		end
		source_why = how
		if dress(coll, true, "uniform, " .. how) then
			set_phase("dress")
		else
			drop_uniform()
			fail(if no_loader then "this VISE can't load outfits" else "the game didn't load the uniform")
		end
	end

	-- An officer asked for out of sight: their spot and the people there now.
	local function ask_tailor(me: string)
		local x, y, z = position(me)
		local ok_f, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", me)
		local models = officer_models(me)
		if x == nil or y == nil or z == nil or not ok_f or type(fx) ~= "number" or type(fy) ~= "number" or #models == 0 then
			return
		end
		local model = if base_models(me) ~= nil then models[1] else models[math.random(#models)]
		local tx, ty, tz = x - fx * TAILOR_BACK_M, y - fy * TAILOR_BACK_M, z + 0.5
		local before: { [string]: boolean } = {}
		for _, p in people_near(tx, ty, tz, TAILOR_FIND_M) do
			before[p] = true
		end
		local ok, r = call(CREATE_PED, "u64,v3,f32->i32", model, tx, ty, tz, 0)
		if not ok then
			fail("this VISE has no " .. CREATE_PED)
			return
		end
		log(string.format("uniform: asked for a %s officer (%s) behind you: %s", agency.short, model, tostring(r)))
		tailor = { x = tx, y = ty, z = tz, model = model, before = before }
		source_tries += 1
	end

	local function source_tick(me: string)
		polls += 1
		if tailor == nil and #officer_models(me) == 0 then
			if layer_step == "top" then
				layer_step = nil
				log("uniform layers: no desk officer for you: the base officer's clothes alone")
				uniform_look = base_look
				now_on(true)
				return
			end
			fail("no officer's uniform fits you")
			return
		end
		if tailor == nil then
			local cop, d = officer_near(me, officer_models(me))
			if cop ~= nil then
				log(string.format("uniform: a %s officer %.0f m away lends theirs", agency.short, d))
				take_from(cop, "an officer nearby")
				return
			end
			if source_tries >= SOURCE_TRIES then
				if layer_step == "top" then
					layer_step = nil
					log("uniform layers: no desk officer came: the base officer's clothes alone")
					uniform_look = base_look
					now_on(true)
					return
				end
				fail(string.format("no %s officer came", agency.short))
				return
			end
			ask_tailor(me)
			return
		end
		local t = tailor :: any
		for _, p in people_near(t.x, t.y, t.z, TAILOR_FIND_M) do
			if not t.before[p] and model_of(p) == t.model then
				tailor = nil
				log(string.format("uniform: the officer is there after %d poll(s)", polls))
				table.insert(made, p)
				take_from(p, "an officer asked for")
				send_all_away("their clothes copied")
				return
			end
		end
		if polls >= TAILOR_POLLS then
			log("uniform: the officer asked for did not appear")
			local me_t = me_now()
			if me_t ~= nil and base_models(me_t) ~= nil then
				-- A base officer who never came: the next base.
				base_tried[t.model] = true
			end
			tailor = nil
			polls = 0
		end
	end

	local function try_fit(me: string): boolean
		local donor = if layer_step == "top" then layer_top else uniform
		if donor == nil or fit_attempted then return false end
		fit_attempted = true
		local coll, evidence = UniformFit.build(call, donor, me, layer_step == "top")
		if coll == nil then
			log("uniform fit: could not compose a complete uniform for this appearance")
			return false
		end
		fitted, fit_evidence, fit_ped = coll, evidence, me
		if not dress(coll, false, "uniform fitted to your appearance") then
			clear_fit()
			return false
		end
		log("uniform fit: loading your appearance with the officer's clothing")
		set_phase("dress")
		return true
	end

	local function dress_tick(me: string)
		local d = job
		if d == nil then
			return
		end
		if d.coll == fitted and fit_ped ~= me then
			job = nil
			clear_fit()
			fail("the character changed before the uniform loaded")
			return
		end
		d.polls += 1
		if d.req == nil then
			d.req = look_of(d.coll)
			if d.req == nil then
				if d.polls >= LOAD_POLLS then
					job = nil
					log(string.format("dress (%s): collection %d never gave a look to load", d.what, d.coll))
					if phase == "dress" then
						fail("the uniform never loaded")
					else
						set_phase("off")
					end
				end
				return
			end
		end
		local _, loaded = call("MISC::_HAS_OUTFIT_REQUEST_LOADED", "h->b", d.req)
		if loaded ~= true then
			if d.polls >= LOAD_POLLS then
				job = nil
				log(string.format("dress (%s): never loaded", d.what))
				if phase == "dress" then
					fail("the uniform never loaded")
				else
					set_phase("off")
				end
			end
			return
		end
		local _, applied = call("INVENTORY::_APPLY_INVENTORY_ITEM_TO_PED", "h,h,b->b", me, d.req, d.stored)
		if d.stored and applied ~= true and phase == "undress" then
			_, applied = call("INVENTORY::_APPLY_INVENTORY_ITEM_TO_PED", "h,h,b->b", me, d.req, false)
			log(string.format("dress (%s): stored-outfit apply refused, plain apply %s", d.what, tostring(applied)))
		end
		job = nil
		log(string.format("dress (%s): look %s loaded after %d poll(s), applied %s%s", d.what, hex(string.sub(d.req :: string, 1, 8)),
			d.polls, tostring(applied), if d.stored then " (clothes only)" else ""))
		if phase == "dress" then
			if applied ~= true and d.coll == fitted then
				clear_fit()
			elseif applied ~= true and try_fit(me) then
				return
			end
			if applied ~= true and layer_step == "top" then
				layer_step = nil
				log("uniform layers: the game wouldn't put the desk officer's clothes on: the base officer's alone")
				uniform_look = base_look
				now_on(true)
				return
			end
			if applied ~= true then
				fail("the game wouldn't put the uniform on")
				return
			end
			wearing = true
			if layer_step == "top" then
				top_reads = 0
				settle = SETTLE_POLLS
				set_phase("check")
				return
			end
			uniform_look = d.req
			wearing = true
			dress_tries += 1
			own_reads = 0
			base_reads = 0
			settle = SETTLE_POLLS
			set_phase("check")
		elseif phase == "undress" then
			release(own)
			own, own_look = nil, nil
			storage.remove("kit_own")
			storage.remove("kit_own_game")
			set_phase("off")
		end
	end

	-- The uniform is on: tell everyone.
	function now_on(checked: boolean)
		local first = phase ~= "on"
		set_phase("on")
		since_check = 0
		if uniform_look ~= nil then
			storage.set("kit_look", hex(clothes(uniform_look :: string)))
		end
		storage.set("kit_on", true)
		storage.set("kit_agency", agency.key)
		if first then
			status(string.format("%s uniform on.", agency.short))
			vise.events.emit("police.uniform", { on = true, agency = agency.key, checked = checked })
		end
	end

	local function check_tick()
		local c = check
		if c == nil then
			if fit_evidence ~= nil then
				clear_fit()
				fail("the fitted uniform could not be verified")
				return
			end
			-- Nothing to read your look with: the apply answer stands.
			log("uniform check: your look can't be read; the uniform is taken as on")
			now_on(false)
			return
		end
		c.polls += 1
		local look = look_of(c.coll)
		if look == nil then
			if c.polls >= LOAD_POLLS then
				release(c.coll)
				check = nil
				log("uniform check (" .. c.why .. "): your look never loaded; taken as on")
				if phase == "check" then
					if fit_evidence ~= nil then
						clear_fit()
						fail("the fitted uniform could not be verified")
					else
						now_on(false)
					end
				end
			end
			return
		end
		release(c.coll)
		check = nil
		local same_uniform = uniform_look ~= nil and clothes(look) == clothes(uniform_look :: string)
		local same_before = before_look ~= nil and clothes(look) == clothes(before_look :: string)
		local me_l = me_now()
		if phase == "check" and fit_evidence ~= nil then
			if me_l == fit_ped and me_l ~= nil and UniformFit.matches(call, me_l, fit_evidence) then
				log("uniform fit: verified the uniform pieces and the character's appearance")
				uniform_look = look
				clear_fit()
				if layer_step == "top" then
					layer_step = nil
					now_on(true)
					return
				end
				same_uniform = true
			elseif own_reads < OWN_READS then
				own_reads += 1
				settle = SETTLE_POLLS
				return
			else
				log("uniform fit: the fitted uniform did not read back")
				clear_fit()
				if layer_step == "top" then
					layer_step = nil
					uniform_look = base_look
					now_on(false)
					return
				end
				same_uniform = false
			end
		end
		if phase == "check" and layer_step == "top" then
			local same_base = base_look ~= nil and clothes(look) == clothes(base_look :: string)
			if same_base and top_reads < OWN_READS then
				-- It may not show yet: read again in a moment.
				top_reads += 1
				settle = SETTLE_POLLS
				return
			end
			if me_l ~= nil and try_fit(me_l) then return end
			layer_step = nil
			log(string.format("uniform layers: you now %s (base officer's layer %s, your own before %s): %s",
				hex(clothes(look)), hex(clothes(base_look or EMPTY_LO)), hex(clothes(before_look or EMPTY_LO)),
				if same_base then "the desk officer's clothes changed nothing" else "the desk officer's clothes are over it"))
			uniform_look = look
			now_on(true)
			return
		end
		if phase == "check" then
			if not same_uniform and me_l ~= nil and try_fit(me_l) then return end
			if same_uniform and LAYER_DESK and layer_step == nil and layer_top == nil and me_l ~= nil and #desk_models(me_l) > 0 then
				-- The base officer's clothes are on: the desk officer's go over them.
				log(string.format("uniform check: the base officer's clothes (model %s) read back whole (%s; try %d): the desk officer's go over them", tostring(uniform_model), hex(clothes(look)), dress_tries))
				base_look = look
				layer_step = "top"
				source_tries = 0
				set_phase("source")
			elseif same_uniform then
				log(string.format("uniform check: on (your clothes are the uniform's, %s; try %d)", hex(clothes(look)), dress_tries))
				now_on(true)
			elseif same_before and own_reads < OWN_READS then
				-- It may not show yet: read again in a moment.
				own_reads += 1
				settle = SETTLE_POLLS
			elseif same_before and dress_tries < DRESS_TRIES then
				log(string.format("uniform check: still your own clothes after try %d: a fresh copy from an officer", dress_tries))
				drop_uniform()
				source_tries = 0
				set_phase("source")
			elseif same_before then
				fail(string.format("still your own clothes after %d tries", dress_tries))
			elseif before_look == nil then
				log(string.format("uniform check: your clothes %s aren't the officer's (%s) and your look before wasn't read: the apply answer is trusted",
					hex(clothes(look)), hex(clothes(uniform_look or EMPTY_LO))))
				uniform_look = look
				now_on(false)
			elseif me_l ~= nil and base_models(me_l) ~= nil and base_reads < 1 then
				-- A base that doesn't read back as theirs: read once more.
				base_reads += 1
				settle = SETTLE_POLLS
			elseif me_l ~= nil and base_models(me_l) ~= nil then
				-- Still not theirs: kept anyway, the desk officer's go over it.
				-- Right after going off and on duty every base read like this,
				-- even ones that read whole at load (run 122020); another base
				-- over it only adds its clothes (the boat's vest came back).
				log(string.format("uniform layers: base model %s doesn't read back as theirs (your clothes %s, theirs %s): kept, the desk officer's go over it",
					tostring(uniform_model), hex(clothes(look)), hex(clothes(uniform_look or EMPTY_LO))))
				base_look = look
				layer_step = "top"
				source_tries = 0
				set_phase("source")
			elseif partial < PARTIAL_TRIES then
				-- Changed, but not into the officer's clothes: a layer of yours
				-- is left (live 10:0x: your own top under Key Lento's). That
				-- model's clothes don't cover yours: another officer's.
				partial += 1
				local m = uniform_model
				if m ~= nil and not misfit[m] then
					misfit[m] = true
					local list = {}
					for k in misfit do
						table.insert(list, k)
					end
					storage.set("kit_misfit", table.concat(list, ","))
				end
				log(string.format("uniform check: only part of the uniform went on (your clothes %s, the officer's %s; model %s doesn't cover yours): your agency's uniform again",
					hex(clothes(look)), hex(clothes(uniform_look or EMPTY_LO)), tostring(m)))
				drop_uniform()
				source_tries = 0
				set_phase("source")
			else
				log(string.format("uniform check: still only part of the uniform after %d officers (your clothes %s, the officer's %s)",
					partial + 1, hex(clothes(look)), hex(clothes(uniform_look or EMPTY_LO))))
				fail("this outfit could not be fitted to your character")
			end
		elseif phase == "on" then
			if same_uniform then
				return
			end
			-- Changed clothes: a restart, a cutscene or a wardrobe.
			if redressed >= REDRESS_MAX then
				return
			end
			redressed += 1
			fit_attempted = false
			log(string.format("uniform check (%s): your clothes changed (%s), the uniform goes back on (%d)",
				c.why, hex(clothes(look)), redressed))
			own_look = look
			before_look = look
			dress_tries = 0
			if layer_top == nil and uniform ~= nil and dress(uniform :: number, true, "uniform, back on") then
				status("Your uniform goes back on.")
				set_phase("dress")
			else
				-- The uniform's collection is gone (a reload) or in two layers:
				-- made again, from the first base.
				drop_uniform()
				table.clear(base_tried)
				source_tries = 0
				set_phase("source")
			end
		end
	end

	-- Your clothes before the uniform: a full copy (for off duty) and their look.
	local function keep_own(me: string)
		if own == nil then
			own = copy_of(me, false)
			if own ~= nil then
				-- Kept for a script reload on duty (the game keeps the copy; a
				-- restart doesn't, and its handle is then forgotten), with this
				-- game's mark: the first 8 bytes of your handle, the same for
				-- every entity in one game, different in the next (logs 12-11).
				storage.set("kit_own", own)
				storage.set("kit_own_game", hex(string.sub(me, 1, 8)))
			end
		end
		own_look = nil
		local coll = copy_of(me, true)
		if coll ~= nil and load(coll) then
			-- Read on the next polls with the check's reader.
			check = { coll = coll, polls = 0, why = "before" }
		else
			release(coll)
		end
	end

	-- Off duty: back into your own clothes.
	local function take_off(why: string)
		local was_on = wearing or storage.get("kit_on") ~= nil
		storage.remove("kit_on")
		storage.remove("kit_look")
		wearing = false
		local t = tailor :: any
		if t ~= nil then
			-- One asked for that hasn't been copied yet: away too, if there.
			for _, p in people_near(t.x, t.y, t.z, TAILOR_FIND_M) do
				if not t.before[p] and model_of(p) == t.model then
					table.insert(made, p)
				end
			end
		end
		job, tailor = nil, nil
		send_all_away(why)
		if check ~= nil then
			release((check :: any).coll)
			check = nil
		end
		drop_uniform()
		if not was_on then
			-- No uniform went on: nothing to take off.
			release(own)
			own, own_look = nil, nil
			storage.remove("kit_own")
			storage.remove("kit_own_game")
			set_phase("off")
			return
		end
		-- Your character's active outfit: what you wore, when the copy is gone
		-- (a restart). It changes only the clothes it holds: uniform pieces
		-- in other places stay (the vest, live 12:2x).
		local function active_outfit(): number?
			local ok_c, char = call("PLAYER::_GET_PLAYER_CHARACTER_HASH", "i32->u32", 0)
			if ok_c and type(char) == "number" and char ~= 0 then
				local _, active = call("PERSCHAR::_GET_ACTIVE_PERSCHAR_OUTFIT_HASH", "u32,b->u32", char, false)
				if type(active) == "number" then
					local _, handle = call("PERSCHAR::_GET_HANDLE_OF_PERSCHAR_OUTFIT", "u32,u32->i32", char, active)
					if type(handle) == "number" and handle ~= NO_OUTFIT then
						return handle
					end
				end
			end
			return nil
		end
		local copy = own
		own = nil -- released once it's back on (a collection the character holds never is)
		storage.remove("kit_own")
		storage.remove("kit_own_game")
		local going = false
		if copy ~= nil then
			log(string.format("uniform off (%s): back into your clothes", why))
			-- Not loaded (the game no longer holds it): left alone, never released.
			if dress(copy :: number, false, "your clothes") then
				own = copy
				going = true
			end
		end
		if not going then
			local back = active_outfit()
			log(string.format("uniform off (%s): back into your outfit", why))
			going = back ~= nil and dress(back :: number, true, "your outfit")
		end
		set_phase(if going then "undress" else "off")
		if was_on then
			vise.events.emit("police.uniform", { on = false, agency = if agency ~= nil then agency.key else nil })
		end
	end

	-- On duty with this agency: the uniform goes on (again, for a new agency).
	-- `keep_clothes` false: what you wear now isn't kept as your own clothes
	-- (after a load it may be the uniform; off duty puts your character's
	-- outfit back instead).
	function k.start(a: any, keep_clothes: boolean?)
		if a == nil then
			return
		end
		if agency ~= nil and a.key == agency.key and (phase == "on" or phase == "source" or phase == "dress" or phase == "check") then
			return
		end
		local changed = agency ~= nil and agency.key ~= a.key and phase == "on"
		agency = a
		dress_tries, source_tries, redressed = 0, 0, 0
		partial = 0
		before_look = nil
		table.clear(base_tried)
		release(layer_top)
		layer_top, layer_step, base_look = nil, nil, nil
		if changed then
			drop_uniform()
		end
		local me = me_now()
		if me ~= nil and own == nil and keep_clothes ~= false then
			keep_own(me)
		elseif me ~= nil and check == nil then
			-- What you wear now, read only: after a restart it may be the uniform.
			local coll = copy_of(me, true)
			if coll ~= nil and load(coll) then
				check = { coll = coll, polls = 0, why = "before", read_only = true }
			else
				release(coll)
			end
		end
		character = character_now()
		log(string.format("uniform: %s, for %s", if changed then "a new agency" else "going on", a.name))
		set_phase("source")
	end

	function k.stop(why: string)
		if phase == "off" and storage.get("kit_on") == nil then
			return
		end
		take_off(why)
	end

	-- After a load: on duty, the uniform is checked (a reload leaves it on, a
	-- restart doesn't); off duty with a uniform still noted, it comes off.
	function k.loaded(on: boolean, a: any)
		local noted = storage.get("kit_on") ~= nil
		if not on then
			if noted then
				take_off("loaded off duty")
			end
			return
		end
		agency = a
		local kept = storage.get("kit_look")
		if noted and type(kept) == "string" and storage.get("kit_agency") == a.key then
			-- Read back now: the same look is still on after a reload.
			local me = me_now()
			wearing = true
			if me ~= nil and start_check("after a load") then
				uniform_look = nil
				set_phase("on")
				since_check = 0
				;(check :: any).kept = kept
				return
			end
		end
		if noted then
			wearing = true
			k.start(a, false)
		else
			k.start(a)
		end
	end

	function k.poll(me: string?)
		local m = me or me_now()
		if m == nil then
			return
		end
		if job ~= nil then
			dress_tick(m :: string)
			return
		end
		if phase == "check" and check == nil and settle > 0 then
			settle -= 1
			if settle == 0 and not start_check("dressed") then check_tick() end
			return
		end
		if check ~= nil then
			local c = check :: any
			if c.why == "before" then
				-- Your look before the uniform.
				c.polls += 1
				local look = look_of(c.coll)
				if look ~= nil or c.polls >= LOAD_POLLS then
					if not c.read_only then
						own_look = look
					end
					before_look = look
					release(c.coll)
					check = nil
				end
				return
			end
			if c.kept ~= nil then
				-- After a load: the look against the one kept in storage.
				c.polls += 1
				local look = look_of(c.coll)
				if look == nil and c.polls < LOAD_POLLS then
					return
				end
				release(c.coll)
				check = nil
				if look ~= nil and hex(clothes(look)) == c.kept then
					uniform_look = look
					log("uniform: still on after a reload (clothes " .. hex(clothes(look)) .. ")")
					local kept_own = storage.get("kit_own")
					local me_k = me_now()
					if own == nil and type(kept_own) == "number" and me_k ~= nil
						and storage.get("kit_own_game") == hex(string.sub(me_k, 1, 8)) then
						-- The same game: the copy of your clothes is still there
						-- (live 12:2x: without it off duty left the uniform's vest on).
						own = kept_own
						log(string.format("uniform: your clothes' copy from before the reload kept (collection %d)", kept_own))
					end
					now_on(true)
				else
					log("uniform: not on after a load (a restart, or the look changed): dressing again")
					storage.remove("kit_own") -- another game's handle: never used
					storage.remove("kit_own_game")
					phase = "off"
					wearing = true -- what you wear may be the uniform: off duty puts your outfit back
					k.start(agency, false)
				end
				return
			end
			check_tick()
			return
		end
		if phase == "source" then
			source_tick(m :: string)
		elseif phase == "check" then
			check_tick()
		elseif phase == "on" then
			since_check += 1
			if since_check >= CHECK_EVERY then
				since_check = 0
				local now = character_now()
				if character ~= nil and now ~= nil and now ~= character then
					-- A switch to the other character: they wear their own clothes
					-- now; a uniform of their own goes on.
					log(string.format("uniform: you switched character (%08X to %08X): a uniform for them", character :: number, now :: number))
					release(own)
					own, own_look = nil, nil
					storage.remove("kit_own")
					storage.remove("kit_own_game")
					drop_uniform()
					wearing = false
					phase = "off"
					k.start(agency)
				else
					start_check("on duty")
				end
			end
		end
	end

	function k.phase(): string
		return phase
	end

	function k.dressed(): boolean
		return phase == "on"
	end

	return k
end

return Kit
