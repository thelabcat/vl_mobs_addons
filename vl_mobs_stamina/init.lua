-- VoxeLibre Mobs Stamina: lets mcl_mobs monsters sprint while chasing, using a stamina pool.
-- Stock mcl_mobs is not modified.

local settings = core.settings

local function setting(name, default)
	return tonumber(settings:get("vl_mobs_stamina_" .. name)) or default
end

local sprint_multiplier = setting("sprint_multiplier", 1.6)
local winded_multiplier = setting("winded_multiplier", 0.6)
local drain_rate = setting("drain_rate", 12.0)
local regen_rate = setting("regen_rate", 7.0)
local recover_threshold = setting("recover_threshold", 50.0)
local sprint_threshold = setting("sprint_threshold", 25.0)
local min_state_time = setting("min_state_time", 1.5)
local variation = setting("variation", 0.1)

local MAX_STAMINA = 100

local function vary()
	return 1 + (math.random() * 2 - 1) * variation
end

-- Give each monster its own slightly different numbers, once.
local function setup_monster(self)

	if self.stamina_traits then return end

	self.stamina_traits = {
		sprint = sprint_multiplier * vary(),
		winded = math.min(winded_multiplier * vary(), 0.95),
		drain = drain_rate * vary(),
		regen = regen_rate * vary()
	}

	self.stamina = self.stamina or MAX_STAMINA
	self.stamina_state = self.stamina_state or "normal"
	self.stamina_state_time = 0
end

local function set_state(self, state)

	if self.stamina_state ~= state then
		self.stamina_state = state
		self.stamina_state_time = 0
	end
end

-- Horizontal distance from the mob to its target, or nil.
local function target_distance(self)

	if not self.attack or not self.attack.get_pos then return nil end

	local target_pos = self.attack:get_pos()
	local pos = self.object:get_pos()

	if not target_pos or not pos then return nil end

	local dx = target_pos.x - pos.x
	local dz = target_pos.z - pos.z

	return math.sqrt(dx * dx + dz * dz)
end

-- A chasing monster wants to sprint to close the gap when the target is at a
-- moderate distance, or when the target is further away than a moment ago.
local function wants_to_sprint(self, dist)

	if not dist then return false end

	local reach = self.reach or 3
	local view = self.view_range or 10
	local moderate = dist > reach + 1.5 and dist < view
	local getting_away = self.stamina_last_dist ~= nil
			and dist > self.stamina_last_dist + 0.05
			and dist > reach + 1

	self.stamina_last_dist = dist

	return moderate or getting_away
end

-- Update stamina and sprint state for one monster step.
local function update_stamina(self, dtime)

	setup_monster(self)

	local traits = self.stamina_traits
	-- Only chase behaviour toward a player uses stamina sprinting.
	local chasing = self.state == "attack" and self.attack ~= nil
			and self.attack.is_player ~= nil and self.attack:is_player()
	local dist = chasing and target_distance(self) or nil

	self.stamina_state_time = (self.stamina_state_time or 0) + dtime

	if not chasing then
		-- Not chasing: never sprint, recover, and drop the winded slowdown once rested.
		if self.stamina_state == "sprint" then set_state(self, "normal") end

		if self.stamina_state == "winded" and self.stamina >= recover_threshold then
			set_state(self, "normal")
		end

		self.stamina = math.min(MAX_STAMINA, self.stamina + traits.regen * dtime)
		self.stamina_last_dist = nil
		return
	end

	if self.stamina_state == "sprint" then

		self.stamina = math.max(0, self.stamina - traits.drain * dtime)

		if self.stamina <= 0 then
			set_state(self, "winded")
		elseif dist and dist <= (self.reach or 3) then
			-- Caught up with the target, no need to keep sprinting.
			set_state(self, "normal")
		end

		self.stamina_last_dist = dist

	elseif self.stamina_state == "winded" then

		self.stamina = math.min(MAX_STAMINA, self.stamina + traits.regen * dtime)
		self.stamina_last_dist = dist

		if self.stamina >= recover_threshold then
			set_state(self, "normal")
		end

	else -- normal

		self.stamina = math.min(MAX_STAMINA, self.stamina + traits.regen * dtime)

		if self.stamina >= sprint_threshold
		and self.stamina_state_time >= min_state_time
		and wants_to_sprint(self, dist) then
			set_state(self, "sprint")
		end
	end
end

-- Speed multiplier for the monster's current stamina state.
local function speed_multiplier(self)

	if self.state ~= "attack" or not self.stamina_traits then return 1 end

	-- Only a chase toward a player changes speed.
	if not (self.attack and self.attack.is_player and self.attack:is_player()) then
		return 1
	end

	if self.stamina_state == "sprint" then
		return self.stamina_traits.sprint
	elseif self.stamina_state == "winded" then
		return self.stamina_traits.winded
	end

	return 1
end

-- Put the monster's own run speed back, so a changed speed is never saved.
local function restore_base_speed(self)

	if self.stamina_base_run then
		self.run_velocity = self.stamina_base_run
	end
end

local function wrap_monster(def)

	local original_on_step = def.on_step
	local original_on_activate = def.on_activate
	local original_get_staticdata = def.get_staticdata

	def.on_activate = function(self, staticdata, dtime)

		local result = original_on_activate(self, staticdata, dtime)

		-- If a save ever caught a changed speed, undo it from the stored base.
		restore_base_speed(self)

		return result
	end

	def.get_staticdata = function(self)

		local changed = self.run_velocity

		restore_base_speed(self)

		local data = original_get_staticdata(self)

		self.run_velocity = changed

		return data
	end

	def.on_step = function(self, dtime, moveresult)

		if self.type ~= "monster" or not self.run_velocity then
			return original_on_step(self, dtime, moveresult)
		end

		-- Remember the base run speed once. It is saved with the mob.
		self.stamina_base_run = self.stamina_base_run or self.run_velocity
		restore_base_speed(self)

		update_stamina(self, dtime)

		-- Let mcl_mobs move the mob using the adjusted run speed for this step,
		-- then put the base speed back straight away.
		self.run_velocity = self.stamina_base_run * speed_multiplier(self)

		local result = original_on_step(self, dtime, moveresult)

		restore_base_speed(self)

		return result
	end
end

core.register_on_mods_loaded(function()

	local count = 0

	for name, def in pairs(core.registered_entities) do

		local api = rawget(_G, "mcl_mobs")
		if api and api.registered_mobs and api.registered_mobs[name] and def.set_velocity then
			wrap_monster(def)
			count = count + 1
		end
	end

	core.log("action", "[vl_mobs_stamina] watching " .. count .. " mob types")
end)
