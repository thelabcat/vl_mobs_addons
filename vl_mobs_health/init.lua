-- VoxeLibre Mobs Health: per-world species health overrides and custom-health spawns.
-- Stock mcl_mobs is not modified.

local storage = core.get_mod_storage()
local overrides = {}

local function is_mcl_species(name)
	local api = rawget(_G, "mcl_mobs")
	local def = core.registered_entities[name]
	return api and api.registered_mobs and api.registered_mobs[name] ~= nil
		and def and def.initial_properties and def.initial_properties.hp_max
end

local function copy_props(props)
	local out = {}
	for key, value in pairs(props) do
		out[key] = value
	end
	return out
end

local function set_instance_hp_max(self, max_hp)
	if not self or not self.initial_properties then return end
	local def = self.name and core.registered_entities[self.name]
	if def and self.initial_properties == def.initial_properties then
		self.initial_properties = copy_props(self.initial_properties)
	end
	self.initial_properties.hp_max = max_hp
	if self.initial_properties.hp_min and self.initial_properties.hp_min > max_hp then
		self.initial_properties.hp_min = max_hp
	end
end

local function apply_mcl_health(self, max_hp, fill)
	if not self or not self.object or not self.object:get_pos() then
		return false
	end
	self.object:set_properties({hp_max = max_hp})
	self.prop = self.object:get_properties()
	self.hp_max = max_hp
	set_instance_hp_max(self, max_hp)
	if fill then
		self.health = max_hp
	elseif self.health and self.health > max_hp then
		self.health = max_hp
	end
	if self.update_tag then
		self:update_tag()
	end
	return true
end


local USAGE = "Usage: /vl_mobs_health | /vl_mobs_health list | /vl_mobs_health <species> <health> | /vl_mobs_health <species> reset"
local SPAWN_USAGE = "Usage: /vl_mobs_health_spawn <species> <health>"

local function load_overrides()

	local raw = storage:get_string("overrides")

	if raw == "" then
		overrides = {}
		return
	end

	local data = core.deserialize(raw)

	if type(data) == "table" then
		overrides = data
	else
		overrides = {}
	end
end

local function save_overrides()
	storage:set_string("overrides", core.serialize(overrides))
end

local function split_words(text)

	local words = {}
	local i = 1
	local n = #text

	while i <= n do

		while i <= n and text:sub(i, i) == " " do
			i = i + 1
		end

		if i > n then break end

		local j = i

		while j <= n and text:sub(j, j) ~= " " do
			j = j + 1
		end

		words[#words + 1] = text:sub(i, j - 1)
		i = j
	end

	return words
end

local function parse_health(text)

	if not text or text == "" then return nil end

	local value = tonumber(text)

	if not value then return nil end
	if value ~= math.floor(value) then return nil end
	if value < 1 then return nil end

	return value
end

local function is_supported_species(name)
	return is_mcl_species(name)
end

local function stock_hp_max(name)

	local def = core.registered_entities[name]

	if not is_supported_species(name) then return nil end

	return def.initial_properties.hp_max
end

local function species_error(name)

	if not name or name == "" then
		return "Missing species name."
	end

	if not is_supported_species(name) then
		return "Unknown mob species: " .. name
	end

	return nil
end

local function refresh_prop(self)

	if self.object then
		self.prop = self.object:get_properties()
	end
end

-- Keep a custom maximum on the luaentity so the next save writes hp_max.
local function remember_max(self, stock)

	if not self.object then return end

	refresh_prop(self)

	local current = self.prop and self.prop.hp_max

	if not current then return end

	if self.vl_mobs_health_keep or (stock and current ~= stock) then
		self.hp_max = current
		self.vl_mobs_health_keep = true
	end
end

local function apply_max_health(self, max_hp, fill)

	if not self or not self.object or not self.object:get_pos() then return false end

	if not apply_mcl_health(self, max_hp, fill) then
		return false
	end

	self.vl_mobs_health_keep = true
	refresh_prop(self)

	return true
end

local function on_mob_activate(self, dtime, stock)

	if not self.object or not self.object:get_pos() then return end

	refresh_prop(self)

	-- Fresh spawn: apply the species override for this world.
	if dtime == 0 then

		local override = overrides[self.name]

		if override then
			apply_max_health(self, override, true)
		end

		return
	end

	-- Reload: restore a custom maximum onto the object and, for mcl_mobs,
	-- onto this mob's own health limits so damage cannot clamp it to stock.
	remember_max(self, stock)

	if self.vl_mobs_health_keep and self.prop and self.prop.hp_max then
		apply_mcl_health(self, self.prop.hp_max, false)
	end

	if self.prop and self.health and self.health > self.prop.hp_max then
		self.health = self.prop.hp_max
	end

	if self.update_tag then
		self:update_tag()
	end
end

local function wrap_mob(def)

	local original_on_activate = def.on_activate
	local original_get_staticdata = def.get_staticdata
	local stock = def.initial_properties.hp_max

	def.on_activate = function(self, staticdata, dtime)

		local result = original_on_activate(self, staticdata, dtime)

		on_mob_activate(self, dtime, stock)

		return result
	end

	def.get_staticdata = function(self)

		remember_max(self, stock)

		return original_get_staticdata(self)
	end
end

local function format_overrides()

	local names = {}

	for name in pairs(overrides) do
		names[#names + 1] = name
	end

	table.sort(names)

	if #names == 0 then
		return "No species health overrides in this world."
	end

	local lines = {"Species health overrides for this world:"}

	for i = 1, #names do
		local name = names[i]
		lines[#lines + 1] = name .. " = " .. tostring(overrides[name])
	end

	return table.concat(lines, "\n")
end

local function command_mobs_health(name, param)

	local words = split_words(param or "")

	if #words == 0 or (#words == 1 and words[1] == "list") then
		return true, USAGE .. "\n" .. format_overrides()
	end

	if #words ~= 2 then
		return false, USAGE
	end

	local species = words[1]
	local action = words[2]
	local err = species_error(species)

	if err then return false, err end

	if action == "reset" then

		if overrides[species] == nil then
			return true, species .. " already uses its default health."
		end

		overrides[species] = nil
		save_overrides()

		return true, "Reset " .. species .. " to default health "
			.. tostring(stock_hp_max(species)) .. ". Already spawned mobs keep their current health."
	end

	local health = parse_health(action)

	if not health then
		return false, "Health must be a whole number of at least 1. " .. USAGE
	end

	overrides[species] = health
	save_overrides()

	return true, "Set " .. species .. " health to " .. health
		.. " for this world. Newly spawned mobs get this health. Already spawned mobs keep their current health."
end

local function spawn_pos_near(player)

	local pos = player:get_pos()

	if not pos then return nil end

	local dir = player:get_look_dir() or {x = 0, y = 0, z = 1}

	return {
		x = pos.x + dir.x * 2,
		y = pos.y + 0.5,
		z = pos.z + dir.z * 2
	}
end

local function command_vl_mobs_health_spawn(name, param)

	local words = split_words(param or "")

	if #words ~= 2 then
		return false, SPAWN_USAGE
	end

	local species = words[1]
	local err = species_error(species)

	if err then return false, err end

	local health = parse_health(words[2])

	if not health then
		return false, "Health must be a whole number of at least 1. " .. SPAWN_USAGE
	end

	local player = core.get_player_by_name(name)

	if not player then
		return false, "Player not found."
	end

	local pos = spawn_pos_near(player)

	if not pos then
		return false, "Could not read player position."
	end

	local obj = core.add_entity(pos, species)
	local ent = obj and obj:get_luaentity()

	if not ent then
		return false, "Could not spawn " .. species .. "."
	end

	-- Species overrides run on activate; the custom value is applied after that.
	if not apply_max_health(ent, health, true) then
		return false, "Could not set health on the spawned mob."
	end

	ent.vl_mobs_health_custom = true

	local p = obj:get_pos() or pos

	return true, "Spawned " .. species .. " with health " .. health
		.. " at " .. core.pos_to_string(p) .. "."
end

load_overrides()

core.register_chatcommand("vl_mobs_health", {
	params = "<species> <health|reset> | list",
	description = "Set, list, or reset mob species health for this world.",
	privs = {server = true},
	func = command_mobs_health
})

core.register_chatcommand("vl_mobs_health_spawn", {
	params = "<species> <health>",
	description = "Spawn one mob near you with the given health.",
	privs = {server = true},
	func = command_vl_mobs_health_spawn
})

core.register_on_mods_loaded(function()

	local count = 0

	for name, def in pairs(core.registered_entities) do

		if is_supported_species(name) then
			wrap_mob(def)
			count = count + 1
		end
	end

	core.log("action", "[vl_mobs_health] watching " .. count .. " mob types")
end)
