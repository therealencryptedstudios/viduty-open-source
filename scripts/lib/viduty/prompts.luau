-- viDuty: the game's own world prompts at a place (require("viduty/prompts");
-- Prompts.new(call, storage, key)): "Search: boot" by a car's boot, and the
-- like. A prompt shows on any pad the game reads when you stand near it; a
-- press is its completed flag going true. The ids are kept in the part's
-- storage under `key`, so a reload can take down what it left (clean).
-- Natives as police_interact and highrisk.luau (all live):
-- PLAYER::_REGISTER_STANDALONE_INTERACTION, VISE::_SET_INTERACTION_PROMPT_TEXT,
-- PLAYER::_GRANT_INTERACTION, PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED,
-- PLAYER::_UNREGISTER_STANDALONE_INTERACTION.
local Prompts = {}

local KIND = 0x86466347 - 0x100000000 -- the prompt's kind, as a signed number
local NO_ENTITY = string.rep("\0", 16)

type Call = (name: string, sig: string, ...any) -> (boolean, any, any, any)

function Prompts.new(call: Call, storage: any, key: string)
	local p = {}
	local done: { [number]: boolean } = {} -- id -> its completed flag at the last look

	local function save()
		local ids = {}
		for id in done do
			table.insert(ids, tostring(id))
		end
		if #ids == 0 then
			storage.remove(key)
		else
			storage.set(key, table.concat(ids, ","))
		end
	end

	-- A prompt with these words at a place; nil when the game makes none.
	function p.make(x: number, y: number, z: number, words: string): number?
		local ok, id = call("PLAYER::_REGISTER_STANDALONE_INTERACTION", "i32,v3,h,v3,b,b,i32,b->i32",
			KIND, x, y, z, NO_ENTITY, 0, 0, 0, false, false, 0, false)
		if not ok or type(id) ~= "number" or id == 0 then
			return nil
		end
		local text = buffer.create(#words + 1) -- zero-filled: NUL-ended
		buffer.writestring(text, 0, words)
		call("VISE::_SET_INTERACTION_PROMPT_TEXT", "i32,buf->", id, text)
		if not call("PLAYER::_GRANT_INTERACTION", "i32->", id) then
			call("PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", id)
			return nil
		end
		done[id] = false
		save()
		return id
	end

	-- True once for each press.
	function p.pressed(id: number): boolean
		if done[id] == nil then
			return false
		end
		local ok, completed = call("PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED", "i32->b", id)
		local now = ok and completed == true
		local press = now and not done[id]
		done[id] = now
		return press
	end

	function p.remove(id: number?)
		if id ~= nil and done[id] ~= nil then
			done[id] = nil
			call("PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", id)
			save()
		end
	end

	-- What an earlier load left (natives work from the first tick on).
	function p.clean()
		local kept = storage.get(key)
		if type(kept) == "string" then
			for id in string.gmatch(kept, "%-?%d+") do
				call("PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", tonumber(id))
			end
		end
		storage.remove(key)
	end

	return p
end

return Prompts
