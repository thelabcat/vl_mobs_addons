-- VoxeLibre Mobs Sight: lets mcl_mobs mobs see through glass, panes, bars,
-- and fences. Attacks still need a physically clear line. Stock mcl_mobs
-- is not modified.

local settings = core.settings

local enabled = settings:get_bool("vl_mobs_sight_enable") ~= false
local patience = tonumber(settings:get("vl_mobs_sight_patience")) or 15

local function split_names(text)
	local names = {}
	if not text or text == "" then return names end
	local parts = text:split(",")
	local i, name
	for i = 1, #parts do
		name = parts[i]:trim()
		if name ~= "" then names[name] = true end
	end
	return names
end

local extra_nodes = split_names(settings:get("vl_mobs_sight_extra_nodes"))
local opaque_nodes = split_names(settings:get("vl_mobs_sight_opaque_nodes"))
local see_cache = {}
local seethru = {air = true}

local original_target_visible
local original_line_of_sight
local original_do_states
local original_monster_attack
local custom_target_visible = {}
local custom_line_of_sight = {}
local custom_do_states = {}
local custom_monster_attack = {}

-- Transient chase state stays off the luaentity so get_staticdata cannot save it.
local sight_state = setmetatable({}, {__mode = "k"})

local function state_of(self)
	local st = sight_state[self]
	if st then return st end
	st = {}
	sight_state[self] = st
	return st
end

local function group_on(def, group)
	return def.groups and (def.groups[group] or 0) > 0
end

-- Stairs, slabs, trapdoors, ice, tinted glass, and ordinary doors stay opaque.
local function always_opaque(def)
	return group_on(def, "stair") or group_on(def, "slab")
		or group_on(def, "trapdoor") or group_on(def, "ice")
end

local function compute_see_through(name)
	if opaque_nodes[name] then return false end
	if extra_nodes[name] then return true end
	local def = core.registered_nodes[name]
	if not def then return false end
	if always_opaque(def) then return false end
	if group_on(def, "glass") or group_on(def, "pane") then return true end
	if group_on(def, "fence") or group_on(def, "fence_gate") then return true end
	return false
end

local function is_see_through(name)
	local cached = see_cache[name]
	if cached ~= nil then return cached end
	local result = compute_see_through(name)
	see_cache[name] = result
	if result then seethru[name] = true end
	return result
end

local function rebuild_seethru()
	seethru = {air = true}
	see_cache = {}
	local name
	for name in pairs(core.registered_nodes) do
		if is_see_through(name) then
			seethru[name] = true
		end
	end
end

local function api()
	return rawget(_G, "mcl_mobs")
end

-- Visual sight uses the stock collision-aware check, with see-through nodes ignored.
local function visual_line_of_sight(pos1, pos2)
	local mobs = api()
	if not mobs or not mobs.check_line_of_sight then return false end
	return mobs.check_line_of_sight(pos1, pos2, seethru) == true
end

-- Stock physical check: only air is see-through.
local function physical_line_of_sight(pos1, pos2)
	local mobs = api()
	if not mobs or not mobs.check_line_of_sight then return false end
	return mobs.check_line_of_sight(pos1, pos2) == true
end

local function visual_target_visible(origin, target)
	local mobs = api()
	if not mobs or not mobs.target_visible then return false end
	return mobs.target_visible(origin, target, true, seethru) == true
end

local function dist_sq(a, b)
	local dx = a.x - b.x
	local dy = a.y - b.y
	local dz = a.z - b.z
	return dx * dx + dy * dy + dz * dz
end

local function is_mcl_def(name, def)
	local mobs = api()
	return mobs and mobs.registered_mobs and name and def
		and mobs.registered_mobs[name] ~= nil
end

-- Stock melee ray from combat.lua: target at +0.5 to mob at +0.5.
local function is_melee_los_call(self, pos1, pos2)
	if self.state ~= "attack" or not self.attack or not pos1 or not pos2 then
		return false
	end
	local s = self.object:get_pos()
	local p = self.attack.get_pos and self.attack:get_pos()
	if not s or not p then return false end
	return dist_sq(pos1, p) < dist_sq(pos1, s) and dist_sq(pos2, s) < dist_sq(pos2, p)
end

local function melee_points(self)
	if not self.attack or not self.attack.get_pos then return nil end
	local p = self.attack:get_pos()
	local s = self.object:get_pos()
	if not p or not s then return nil end
	return {x = p.x, y = p.y + 0.5, z = p.z}, {x = s.x, y = s.y + 0.5, z = s.z}
end

local function chase_points(self)
	if not self.attack or not self.attack.get_pos then return nil end
	local p = self.attack:get_pos()
	local s = self.object:get_pos()
	if not p or not s then return nil end
	local eye = self.head_eye_height or 1
	return {x = s.x, y = s.y + eye, z = s.z}, {x = p.x, y = p.y + 0.5, z = p.z}
end

local function horiz_dist(self)
	if not self.attack or not self.attack.get_pos then return 999 end
	local p = self.attack:get_pos()
	local s = self.object:get_pos()
	if not p or not s then return 999 end
	local dx = p.x - s.x
	local dy = p.y - s.y
	local dz = p.z - s.z
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function skip_blocked_custom(self, ignored, pos)
	return false
end

local function restore_attack_gates(self, gates)
	if not gates then return end
	if self.custom_attack == skip_blocked_custom then
		self.custom_attack = gates.custom_attack
	end
	if gates.reach_gated and self.reach == -1 then
		self.reach = gates.reach
	end
end

-- Gate melee custom attacks and explosion fuses. Shooting already uses a
-- physical engine raycast, so ranged shots stay native.
local function apply_attack_gates(self)
	if self.state ~= "attack" or not self.attack then return nil end

	local dist = horiz_dist(self)
	local reach = self.reach or 3
	local near_melee = dist <= reach + 0.6
	local explode = self.attack_type == "explode"
	if not near_melee and not explode then return nil end

	local gates = {
		custom_attack = self.custom_attack,
		reach = self.reach
	}
	local gated = false

	if near_melee and self.custom_attack then
		local p2, s2 = melee_points(self)
		if p2 and not physical_line_of_sight(p2, s2)
				and visual_line_of_sight(p2, s2) then
			self.custom_attack = skip_blocked_custom
			gated = true
		end
	end

	if explode and dist <= reach + 0.6 then
		local from, to = chase_points(self)
		if from and not physical_line_of_sight(from, to) then
			self.reach = -1
			gates.reach_gated = true
			gated = true
			if self.fuse and self.allow_fuse_reset ~= false and self.fuse_reset then
				self:fuse_reset()
			end
		end
	end

	if not gated then return nil end
	return gates
end

local function clear_blocked(self)
	local st = sight_state[self]
	if st then st.blocked_since = nil end
end

local function stop_chase(self)
	self.attack = nil
	if self.stand then
		self:stand()
	else
		self.state = "stand"
	end
end

local function give_up_if_blocked(self)
	if self.state ~= "attack" or not self.attack then
		clear_blocked(self)
		return
	end

	local st = state_of(self)
	local now = core.get_us_time() / 1000000
	if st.next_check and now < st.next_check then return end
	st.next_check = now + 0.4

	local from, to = chase_points(self)
	if not from then
		clear_blocked(self)
		return
	end
	local p2, s2 = melee_points(self)
	local chase_blocked = not physical_line_of_sight(from, to)
	local melee_blocked = p2 and not physical_line_of_sight(p2, s2)
	if (not chase_blocked and not melee_blocked) or not visual_line_of_sight(from, to) then
		clear_blocked(self)
		return
	end
	-- Pathfinding is walking around the barrier; keep tracking.
	if self.pathfinding_state == "path" then
		clear_blocked(self)
		return
	end
	st.blocked_since = st.blocked_since or now
	if now - st.blocked_since > patience then
		st.ignore = self.attack
		clear_blocked(self)
		stop_chase(self)
	end
end

local function still_ignoring(self)
	local st = sight_state[self]
	if not st then return false end
	local target = st.ignore
	if not target or not target.get_pos or not target:get_pos() then
		st.ignore = nil
		return false
	end
	local s = self.object:get_pos()
	local p = target:get_pos()
	if not s or not p then
		st.ignore = nil
		return false
	end
	local view = self.view_range or 10
	if dist_sq(s, p) > view * view then
		st.ignore = nil
		return false
	end
	local eye = self.head_eye_height or 1
	local from = {x = s.x, y = s.y + eye, z = s.z}
	local to = {x = p.x, y = p.y + 0.5, z = p.z}
	if not visual_line_of_sight(from, to) then
		st.ignore = nil
		return false
	end
	local p2, s2 = melee_points(self)
	if physical_line_of_sight(from, to) and (not p2 or physical_line_of_sight(p2, s2)) then
		st.ignore = nil
		return false
	end
	return true
end

local function hooked_target_visible(self, origin, target, ...)
	if not enabled then
		return original_target_visible(self, origin, target, ...)
	end
	origin = origin or self.object
	target = target or self.attack
	if not origin or not target then return false end
	return visual_target_visible(origin, target)
end

local function hooked_line_of_sight(self, pos1, pos2, ...)
	if not enabled then
		return original_line_of_sight(self, pos1, pos2, ...)
	end
	if is_melee_los_call(self, pos1, pos2) then
		return physical_line_of_sight(pos1, pos2)
	end
	return visual_line_of_sight(pos1, pos2)
end

local function hooked_monster_attack(self, ...)
	if enabled and still_ignoring(self) then return end
	return original_monster_attack(self, ...)
end

local function hooked_do_states(self, dtime, ...)
	if not enabled then
		return original_do_states(self, dtime, ...)
	end
	local gates = apply_attack_gates(self)
	local result = original_do_states(self, dtime, ...)
	restore_attack_gates(self, gates)
	give_up_if_blocked(self)
	return result
end

local function wrapped_custom_target_visible(self, origin, target, ...)
	local orig = custom_target_visible[self.name]
	return orig(self, origin, target, ...)
end

local function wrapped_custom_line_of_sight(self, pos1, pos2, ...)
	local orig = custom_line_of_sight[self.name]
	if not enabled then
		return orig(self, pos1, pos2, ...)
	end
	if is_melee_los_call(self, pos1, pos2) then
		return physical_line_of_sight(pos1, pos2)
	end
	return orig(self, pos1, pos2, ...)
end

local function wrapped_custom_monster_attack(self, ...)
	if enabled and still_ignoring(self) then return end
	return custom_monster_attack[self.name](self, ...)
end

local function wrapped_custom_do_states(self, dtime, ...)
	if not enabled then
		return custom_do_states[self.name](self, dtime, ...)
	end
	local gates = apply_attack_gates(self)
	local result = custom_do_states[self.name](self, dtime, ...)
	restore_attack_gates(self, gates)
	give_up_if_blocked(self)
	return result
end

local function hook_class()
	local mobs = api()
	local class = mobs and mobs.mob_class
	if not class or class.vl_sight_hooked then return end
	class.vl_sight_hooked = true
	original_target_visible = class.target_visible
	original_line_of_sight = class.line_of_sight
	original_do_states = class.do_states
	original_monster_attack = class.monster_attack
	class.target_visible = hooked_target_visible
	class.line_of_sight = hooked_line_of_sight
	class.do_states = hooked_do_states
	class.monster_attack = hooked_monster_attack
end

local function wrap_overrides(name, def)
	if rawget(def, "target_visible") and def.target_visible ~= original_target_visible
			and def.target_visible ~= hooked_target_visible then
		custom_target_visible[name] = def.target_visible
		def.target_visible = wrapped_custom_target_visible
	end
	if rawget(def, "line_of_sight") and def.line_of_sight ~= original_line_of_sight
			and def.line_of_sight ~= hooked_line_of_sight then
		custom_line_of_sight[name] = def.line_of_sight
		def.line_of_sight = wrapped_custom_line_of_sight
	end
	if rawget(def, "do_states") and def.do_states ~= original_do_states
			and def.do_states ~= hooked_do_states then
		custom_do_states[name] = def.do_states
		def.do_states = wrapped_custom_do_states
	end
	if rawget(def, "monster_attack") and def.monster_attack ~= original_monster_attack
			and def.monster_attack ~= hooked_monster_attack then
		custom_monster_attack[name] = def.monster_attack
		def.monster_attack = wrapped_custom_monster_attack
	end
end

core.register_on_mods_loaded(function()
	rebuild_seethru()
	hook_class()

	local count = 0
	for name, def in pairs(core.registered_entities) do
		if is_mcl_def(name, def) then
			wrap_overrides(name, def)
			count = count + 1
		end
	end

	core.log("action", "[vl_mobs_sight] watching " .. count .. " mob types")
end)
