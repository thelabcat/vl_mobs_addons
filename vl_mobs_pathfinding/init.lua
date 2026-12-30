-- VoxeLibre Mobs Pathfinding: lets mcl_mobs ground mobs walk around walls
-- and climb stairs or ledges while attacking or following. Monsters and NPCs
-- can open unlocked doors; animals walk through doorways that are already
-- physically open. Stock mcl_mobs is not modified.

local settings = core.settings

local function setting_num(name, default)
	return tonumber(settings:get("vl_mobs_pathfinding_" .. name)) or default
end

local enabled = settings:get_bool("vl_mobs_pathfinding_enable") ~= false
local open_doors = settings:get_bool("vl_mobs_pathfinding_open_doors") ~= false
-- Area protection (areas, protector, and similar mods) does not lock an
-- unlocked door. Set false to keep mobs from opening doors in protected areas.
local doors_ignore_protection =
	settings:get_bool("vl_mobs_pathfinding_doors_ignore_protection") ~= false
local search_range = setting_num("search_range", 22)
local max_nodes = setting_num("max_nodes", 1800)
local repath_interval = setting_num("repath_interval", 0.8)
local fail_cooldown = setting_num("fail_cooldown", 2.0)
local stuck_time = setting_num("stuck_time", 0.9)
local max_step = setting_num("max_step", 1.1)
local max_drop = setting_num("max_drop", 2.0)
local searches_per_step = setting_num("searches_per_step", 3)

local floor = math.floor
local abs = math.abs
local sqrt = math.sqrt
local huge = math.huge

local searches_this_step = 0
local step_stamp = 0

local DIRS = {
	{1, 0}, {-1, 0}, {0, 1}, {0, -1}
}

local START_OFFS = {
	{0, 0}, {1, 0}, {-1, 0}, {0, 1}, {0, -1},
	{1, 1}, {1, -1}, {-1, 1}, {-1, -1}
}

-- When true, A* ignores the collision of unlockable upright doors so the
-- search can test whether the mob fits through the doorway itself.
local door_plan = false
-- When true, the current mob may plan through and toggle unlockable doors.
-- Monsters and NPCs can open doors; animals and other types cannot.
local doors_ok = false
local door_toggle_cooldown = 0.9

local grounded_flag = setmetatable({}, {__mode = "k"})
local box_cache = setmetatable({}, {__mode = "k"})

local function is_mcl_mob(name, def)
	local api = rawget(_G, "mcl_mobs")
	if not api or not api.registered_mobs or not name or not def then
		return false
	end
	return api.registered_mobs[name] ~= nil and def.set_velocity ~= nil
end

local function half_box(box)
	return {
		box[1] * 0.5,
		box[2] * 0.5,
		box[3] * 0.5,
		box[4] * 0.5,
		box[5] * 0.5,
		box[6] * 0.5,
	}
end

-- Adult mcl_mobs use base_colbox. Children use half of that box.
-- Cache only the child box so a grown mob does not keep the half size.
local function collisionbox(self)
	if self.base_colbox then
		if not self.child then
			return self.base_colbox
		end
		local cached = box_cache[self]
		if cached then return cached end
		cached = half_box(self.base_colbox)
		box_cache[self] = cached
		return cached
	end
	local def = self.name and core.registered_entities[self.name]
	local box = def and def.initial_properties and def.initial_properties.collisionbox
	if box then
		if not self.child then
			return box
		end
		local cached = box_cache[self]
		if cached then return cached end
		cached = half_box(box)
		box_cache[self] = cached
		return cached
	end
	return {-0.3, 0, -0.3, 0.3, 1.8, 0.3}
end

local function set_grounded(self, grounded)
	if self then
		grounded_flag[self] = grounded and true or false
	end
end

local function grounded(self)
	if grounded_flag[self] or self._grounded then
		return true
	end
	return false
end

local function face_pos(self, target)
	if not self or not target or not self.object then return end
	local pos = self.object:get_pos()
	if not pos then return end
	local dx = target.x - pos.x
	local dz = target.z - pos.z
	if self.turn_in_direction then
		self:turn_in_direction(dx, dz, 0)
	end
	if dx ~= 0 or dz ~= 0 then
		local yaw = core.dir_to_yaw({x = dx, y = 0, z = dz}) - (self.rotate or 0)
		self.object:set_yaw(yaw)
	end
end

local function set_speed(self, speed)
	if self and self.set_velocity then
		self:set_velocity(speed or 0)
	end
end

local function chase_speed_mcl(self)
	local base = self.stamina_base_run or self.run_velocity or 1
	if self.stamina_state == "sprint" and self.stamina_traits then
		return base * self.stamina_traits.sprint
	end
	if self.stamina_state == "winded" and self.stamina_traits then
		return base * self.stamina_traits.winded
	end
	return self.run_velocity or base
end

local function follow_speed_mcl(self)
	return self.follow_velocity or self.walk_velocity or 1
end

local function busy(self)
	if not self then return true end
	if (self.pause_timer or 0) > 0 or self._kb_turn then return true end
	if self.driver then return true end
	if self.order == "sit" or self.state == "sit" then return true end
	if self.object and self.object:get_attach() then return true end
	if self.player_in_active_range and not self:player_in_active_range() then
		return true
	end
	return false
end

local function immobile(self)
	if not self or self.noyaw then return true end
	return (self.walk_velocity or 0) <= 0 and (self.run_velocity or 0) <= 0
end

local function ranged_busy(self, target_pos)
	if not self or not target_pos then return false end
	local kind = self.attack_type
	if kind ~= "shoot" and kind ~= "dogshoot" then return false end
	local pos = self.object and self.object:get_pos()
	if not pos then return false end
	return core.line_of_sight(
		{x = pos.x, y = pos.y + 1.2, z = pos.z},
		{x = target_pos.x, y = target_pos.y + 1.2, z = target_pos.z})
end

local function holding_attack(self, pos, target)
	if not self or self.attack_type ~= "explode" then return false end
	if self.fuse then return true end
	if not pos or not target then return false end
	local dx = target.x - pos.x
	local dz = target.z - pos.z
	local reach = (self.reach or 3) + 1
	return (dx * dx + dz * dz) <= reach * reach
end


local function mob_opens_doors(self)
	return open_doors and (self.type == "monster" or self.type == "npc")
end

local function node_key(x, y, z)
	return x .. "," .. y .. "," .. z
end

local function cell_key(x, z, stand_y)
	return x .. "," .. z .. "," .. floor(stand_y * 2 + 0.5)
end

local function get_cached_node(cache, x, y, z)
	local key = node_key(x, y, z)
	local node = cache[key]
	if node then return node end
	node = core.get_node({x = x, y = y, z = z})
	cache[key] = node
	return node
end

local function node_def(node)
	return core.registered_nodes[node.name]
end

-- Bottom half of a two-node door, or the node itself.
local function door_base(cache, x, y, z)
	local node = get_cached_node(cache, x, y, z)
	-- VoxeLibre doors use a bottom and top node. Plan and toggle from the bottom.
	local below = get_cached_node(cache, x, y - 1, z)
	local def = node_def(node)
	local below_def = node_def(below)
	if def and def.groups and (def.groups.door or 0) > 0
	and below_def and below_def.groups and (below_def.groups.door or 0) > 0 then
		return x, y - 1, z, below
	end
	return x, y, z, node
end

local function is_upright_door(node, def)
	if not node or node.name == "air" or node.name == "ignore" then return false end
	if def and def.groups and (def.groups.trapdoor or 0) > 0 then return false end
	if def and def.groups and (def.groups.door or 0) > 0 then return true end
	return false
end

-- Iron and other redstone-only doors have no hand right-click action.
local function door_hand_openable(def)
	return def and def.on_rightclick ~= nil
end

-- Iron doors and owner-locked doors stay shut. Area protection is
-- not a door lock unless vl_mobs_pathfinding_doors_ignore_protection is false.
local function door_is_locked(x, y, z, node, def)
	if not door_hand_openable(def) then return true end
	local meta = core.get_meta({x = x, y = y, z = z})
	if meta and meta:get_string("doors_owner") ~= "" then
		return true
	end
	if not doors_ignore_protection
			and core.is_protected({x = x, y = y, z = z}, "") then
		return true
	end
	return false
end

local function door_can_open_at(cache, x, y, z)
	if not doors_ok then return false end
	local bx, by, bz, base = door_base(cache, x, y, z)
	local def = node_def(base)
	if not is_upright_door(base, def) then return false end
	if door_is_locked(bx, by, bz, base, def) then return false end
	return true
end

-- Collision boxes for a node, or nil when the node does not collide.
-- Non-colliding decorations such as grass and shrubs return nil.
-- During A* planning, unlockable upright doors are ignored so the search
-- can test whether the mob fits through the doorway itself. Open or closed
-- is decided later from the real collision boxes, not from door state.
local function collision_boxes(cache, ix, iy, iz)
	local key = node_key(ix, iy, iz)
	local bkey = door_plan and ("B1:" .. key) or ("B0:" .. key)
	local cached = cache[bkey]
	if cached ~= nil then
		if cached == false then return false end
		if cached == 0 then return nil end
		return cached
	end

	local node = get_cached_node(cache, ix, iy, iz)
	if node.name == "ignore" then
		cache[bkey] = false
		return false
	end
	if door_plan and door_can_open_at(cache, ix, iy, iz) then
		cache[bkey] = 0
		return nil
	end
	local def = node_def(node)
	if not def or def.walkable == false then
		cache[bkey] = 0
		return nil
	end
	local boxes = core.get_node_boxes("collision_box", {x = ix, y = iy, z = iz}, node)
	if not boxes or #boxes == 0 then
		cache[bkey] = 0
		return nil
	end
	cache[bkey] = boxes
	return boxes
end

-- Highest collision top at world xz, or nil. ignore is true when the map is unloaded.
local function collision_top_at(cache, wx, wy_node, wz)
	local ix = floor(wx + 0.5)
	local iz = floor(wz + 0.5)
	local boxes = collision_boxes(cache, ix, wy_node, iz)
	if boxes == false then return nil, true end
	if not boxes then return nil, false end

	local best = nil
	local i, b, top
	for i = 1, #boxes do
		b = boxes[i]
		if wx >= ix + b[1] - 0.02 and wx <= ix + b[4] + 0.02
		and wz >= iz + b[3] - 0.02 and wz <= iz + b[6] + 0.02 then
			top = wy_node + b[5]
			if not best or top > best then best = top end
		end
	end
	return best, false
end

local function boxes_overlap(ax1, ay1, az1, ax2, ay2, az2, bx1, by1, bz1, bx2, by2, bz2)
	return ax1 < bx2 and ax2 > bx1 and ay1 < by2 and ay2 > by1 and az1 < bz2 and az2 > bz1
end

-- True when the mob AABB at object position (wx, feet stand handled by caller) hits collision.
local function aabb_blocked(cache, minx, miny, minz, maxx, maxy, maxz)
	local x1 = floor(minx + 0.5)
	local y1 = floor(miny + 0.5)
	local z1 = floor(minz + 0.5)
	local x2 = floor(maxx + 0.5)
	local y2 = floor(maxy + 0.5)
	local z2 = floor(maxz + 0.5)
	local x, y, z, boxes, i, b
	for z = z1, z2 do
		for y = y1, y2 do
			for x = x1, x2 do
				boxes = collision_boxes(cache, x, y, z)
				if boxes == false then return true end
				if boxes then
					for i = 1, #boxes do
						b = boxes[i]
						if boxes_overlap(
							minx, miny, minz, maxx, maxy, maxz,
							x + b[1], y + b[2], z + b[3],
							x + b[4], y + b[5], z + b[6]
						) then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

local function mob_metrics(self)
	return collisionbox(self)
end

-- True when collision sits flush on both sides of one horizontal axis.
-- A 1.02-wide slime in a 1-wide hole then fails the fit. The 0.02 shrink
-- in box_fits_at would otherwise treat that slime as 0.98 wide.
local function box_squeezed_at(cache, wx, stand_y, wz, cb)
	local minx = wx + cb[1]
	local maxx = wx + cb[4]
	local minz = wz + cb[3]
	local maxz = wz + cb[6]
	local miny = stand_y + 0.04
	local maxy = stand_y + (cb[5] - cb[2]) - 0.04
	local pad = 0.04
	if aabb_blocked(cache, minx - pad, miny, minz, maxx, maxy, maxz)
	and aabb_blocked(cache, minx, miny, minz, maxx + pad, maxy, maxz) then
		return true
	end
	if aabb_blocked(cache, minx, miny, minz - pad, maxx, maxy, maxz)
	and aabb_blocked(cache, minx, miny, minz, maxx, maxy, maxz + pad) then
		return true
	end
	return false
end

-- True when the mob can stand here but a wall sits flush on one side.
local function box_scrapes_at(cache, wx, stand_y, wz, cb)
	local minx = wx + cb[1]
	local maxx = wx + cb[4]
	local minz = wz + cb[3]
	local maxz = wz + cb[6]
	local miny = stand_y + 0.04
	local maxy = stand_y + (cb[5] - cb[2]) - 0.04
	local pad = 0.04
	if aabb_blocked(cache, minx - pad, miny, minz, maxx, maxy, maxz) then return true end
	if aabb_blocked(cache, minx, miny, minz, maxx + pad, maxy, maxz) then return true end
	if aabb_blocked(cache, minx, miny, minz - pad, maxx, maxy, maxz) then return true end
	if aabb_blocked(cache, minx, miny, minz, maxx, maxy, maxz + pad) then return true end
	return false
end

-- True when a padded box would catch a diagonal wall corner. Side scrapes
-- stay allowed so a wide mob can still stand beside a wall or a step.
local function box_clips_corner_at(cache, wx, stand_y, wz, cb)
	local minx = wx + cb[1] - 0.04
	local maxx = wx + cb[4] + 0.04
	local minz = wz + cb[3] - 0.04
	local maxz = wz + cb[6] + 0.04
	local miny = stand_y + 0.04
	local maxy = stand_y + (cb[5] - cb[2]) - 0.04
	local ix = floor(wx + 0.5)
	local iz = floor(wz + 0.5)
	local y1 = floor(miny + 0.5)
	local y2 = floor(maxy + 0.5)
	local dx, dz, y, boxes, i, b
	for dz = -1, 1, 2 do
		for dx = -1, 1, 2 do
			for y = y1, y2 do
				boxes = collision_boxes(cache, ix + dx, y, iz + dz)
				if boxes == false then return true end
				if boxes then
					for i = 1, #boxes do
						b = boxes[i]
						if boxes_overlap(
							minx, miny, minz, maxx, maxy, maxz,
							ix + dx + b[1], y + b[2], iz + dz + b[3],
							ix + dx + b[4], y + b[5], iz + dz + b[6]
						) then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

-- Place the mob collision box at cell xz with feet on stand_y.
local function box_fits_at(cache, wx, stand_y, wz, cb)
	local minx = wx + cb[1] + 0.02
	local maxx = wx + cb[4] - 0.02
	local minz = wz + cb[3] + 0.02
	local maxz = wz + cb[6] - 0.02
	local miny = stand_y + 0.04
	local maxy = stand_y + (cb[5] - cb[2]) - 0.04
	if aabb_blocked(cache, minx, miny, minz, maxx, maxy, maxz) then
		return false
	end
	-- The 0.02 shrink only lets a box slightly wider than 1 through a 1-wide gap.
	if (cb[4] - cb[1]) > 1.0 or (cb[6] - cb[3]) > 1.0 then
		return not box_squeezed_at(cache, wx, stand_y, wz, cb)
	end
	return true
end

-- Sweep the axis-aligned collision box along the travel direction.
local function box_fits_along(cache, x1, y1, z1, x2, y2, z2, cb)
	local dx = x2 - x1
	local dz = z2 - z1
	local dy = y2 - y1
	local dist = sqrt(dx * dx + dz * dz)
	local steps = math.max(2, floor(dist / 0.25) + 1)
	local i, f, x, y, z
	for i = 0, steps do
		f = i / steps
		x = x1 + dx * f
		y = y1 + dy * f
		z = z1 + dz * f
		if not box_fits_at(cache, x, y, z, cb) then
			return false
		end
	end
	return true
end

-- Check a move, including a climb or drop. The sweep uses the higher stand
-- height so a step up is not treated as a wall.
local function box_fits_move(cache, x1, y1, z1, x2, y2, z2, cb)
	if not box_fits_at(cache, x1, y1, z1, cb) then return false end
	if not box_fits_at(cache, x2, y2, z2, cb) then return false end
	local sweep_y = math.max(y1, y2)
	return box_fits_along(cache, x1, sweep_y, z1, x2, sweep_y, z2, cb)
end

-- Passage hook: door blockage is decided by real collision boxes in
-- box_fits_move. A locked door that is physically open stays walkable.
local function passage_allows(self, from_cell, to_cell, cache)
	return true
end

-- Find a stand surface in this column near hint_y.
local function find_stand(cache, ix, iz, hint_y, step_up, drop, cb)
	local y
	local best_y = nil
	local best_dist = huge
	local top, ignore
	local y_min = floor(hint_y - drop - 1.5)
	local y_max = floor(hint_y + step_up + 1.5)

	for y = y_max, y_min, -1 do
		top, ignore = collision_top_at(cache, ix, y, iz)
		if ignore then return nil end
		if top and top >= hint_y - drop - 0.05 and top <= hint_y + step_up + 0.05 then
			if box_fits_at(cache, ix, top, iz, cb) then
				local dist = abs(top - hint_y)
				if dist < best_dist then
					best_dist = dist
					best_y = top
				end
			end
		end
	end
	return best_y
end

local function node_looks_like_door(node, def)
	if not node or node.name == "air" or node.name == "ignore" then return false end
	if def and def.groups and (def.groups.door or 0) > 0 then return true end
	return false
end

local function column_has_openable_door(cache, x, z, hint_y)
	if not doors_ok then return false end
	local y0 = floor(hint_y + 0.5)
	local y, node, def
	for y = y0 - 1, y0 + 2 do
		node = get_cached_node(cache, x, y, z)
		def = node_def(node)
		if node_looks_like_door(node, def) and door_can_open_at(cache, x, y, z) then
			return true
		end
	end
	return false
end

local function segment_has_openable_door(cache, x1, y1, z1, x2, y2, z2)
	if not doors_ok then return false end
	local dx = x2 - x1
	local dz = z2 - z1
	local dist = sqrt(dx * dx + dz * dz)
	local steps = math.max(2, floor(dist / 0.5) + 1)
	local i, f, x, z, hint
	hint = math.max(y1, y2)
	for i = 0, steps do
		f = i / steps
		x = floor(x1 + dx * f + 0.5)
		z = floor(z1 + dz * f + 0.5)
		if column_has_openable_door(cache, x, z, hint) then
			return true
		end
	end
	return false
end

-- Stand height for a neighbour. Prefer a real-collision stand, then retry
-- while ignoring unlockable doors so a closed door does not hide the floor.
local function neighbor_stand(cache, nx, nz, hint_y, climb, drop, cb)
	door_plan = false
	local nstand = find_stand(cache, nx, nz, hint_y, climb, drop, cb)
	if nstand or not doors_ok then
		return nstand
	end
	if not column_has_openable_door(cache, nx, nz, hint_y) then
		return nil
	end
	door_plan = true
	nstand = find_stand(cache, nx, nz, hint_y, climb, drop, cb)
	door_plan = false
	return nstand
end

-- True when the move fits. used_door is true when the doorway only fits
-- after ignoring an unlockable door that is physically blocking this move.
local function move_fits_with_doors(cache, x1, y1, z1, x2, y2, z2, cb)
	door_plan = false
	if box_fits_move(cache, x1, y1, z1, x2, y2, z2, cb) then
		return true, false
	end
	if not doors_ok then
		return false, false
	end
	if not segment_has_openable_door(cache, x1, y1, z1, x2, y2, z2) then
		return false, false
	end
	door_plan = true
	local fits = box_fits_move(cache, x1, y1, z1, x2, y2, z2, cb)
	door_plan = false
	return fits, fits
end

local function feet_y(self, pos)
	local cb = mob_metrics(self)
	return pos.y + cb[2]
end

local function horiz_dist(a, b)
	local dx = a.x - b.x
	local dz = a.z - b.z
	return sqrt(dx * dx + dz * dz)
end

-- True when a straight walk on similar ground can reach the target.
local function walk_is_clear(self, pos, target)
	door_plan = false
	local fy = feet_y(self, pos)
	local ty = target.y
	if abs(ty - fy) > 0.7 then return false end

	local dist = horiz_dist(pos, target)
	if dist < 0.4 then return true end

	local cache = {}
	local cb = mob_metrics(self)
	if not box_fits_along(cache, pos.x, fy, pos.z, target.x, fy, target.z, cb) then
		return false
	end
	local steps = math.max(2, floor(dist / 0.4))
	local i, f, x, z, stand
	for i = 1, steps do
		f = i / steps
		x = pos.x + (target.x - pos.x) * f
		z = pos.z + (target.z - pos.z) * f
		stand = find_stand(cache, floor(x + 0.5), floor(z + 0.5), fy, max_step, max_drop, cb)
		if not stand or abs(stand - fy) > 0.7 then
			return false
		end
	end
	return true
end

local function heap_push(heap, node)
	heap[#heap + 1] = node
	local i = #heap
	local parent, tmp
	while i > 1 do
		parent = floor(i / 2)
		if heap[parent].f <= heap[i].f then break end
		tmp = heap[parent]
		heap[parent] = heap[i]
		heap[i] = tmp
		i = parent
	end
end

local function heap_pop(heap)
	local top = heap[1]
	local last = heap[#heap]
	heap[#heap] = nil
	if #heap == 0 then return top end
	heap[1] = last
	local i = 1
	local left, right, smallest, tmp
	while true do
		left = i * 2
		right = left + 1
		smallest = i
		if left <= #heap and heap[left].f < heap[smallest].f then smallest = left end
		if right <= #heap and heap[right].f < heap[smallest].f then smallest = right end
		if smallest == i then break end
		tmp = heap[i]
		heap[i] = heap[smallest]
		heap[smallest] = tmp
		i = smallest
	end
	return top
end

local function reconstruct(came, key)
	local path = {}
	while key do
		table.insert(path, 1, came[key].pos)
		key = came[key].prev
	end
	return path
end

-- Pick a start cell the mob can actually stand in. Rounding can snap a mob
-- pressed against a wall or jamb into the solid neighbour.
local function resolve_start_cell(cache, start_pos, start_feet, cb)
	local sx = floor(start_pos.x + 0.5)
	local sz = floor(start_pos.z + 0.5)
	local stand = find_stand(cache, sx, sz, start_feet, 0.6, 1.2, cb)
	if stand and box_fits_at(cache, sx, stand, sz, cb) then
		return sx, sz, stand
	end

	local best_x, best_z, best_stand, best_dist
	local i, ox, oz, nx, nz, nstand, dx, dz, dist
	local ax = floor(start_pos.x)
	local az = floor(start_pos.z)
	for i = 1, #START_OFFS do
		ox = START_OFFS[i][1]
		oz = START_OFFS[i][2]
		nx = sx + ox
		nz = sz + oz
		nstand = find_stand(cache, nx, nz, start_feet, 0.6, 1.2, cb)
		if nstand and box_fits_at(cache, nx, nstand, nz, cb) then
			dx = nx - start_pos.x
			dz = nz - start_pos.z
			dist = dx * dx + dz * dz
			if not best_dist or dist < best_dist then
				best_dist = dist
				best_x, best_z, best_stand = nx, nz, nstand
			end
		end
		if ax ~= sx or az ~= sz then
			nx = ax + ox
			nz = az + oz
			nstand = find_stand(cache, nx, nz, start_feet, 0.6, 1.2, cb)
			if nstand and box_fits_at(cache, nx, nstand, nz, cb) then
				dx = nx - start_pos.x
				dz = nz - start_pos.z
				dist = dx * dx + dz * dz
				if not best_dist or dist < best_dist then
					best_dist = dist
					best_x, best_z, best_stand = nx, nz, nstand
				end
			end
		end
	end
	if best_stand then
		return best_x, best_z, best_stand
	end
	if not stand then
		stand = start_feet
	end
	return sx, sz, stand
end

-- A* over standable cells. Returns a list of {x, y, z, stand_y} or nil.
local function find_path(self, start_pos, target_pos)
	local cache = {}
	local cb = mob_metrics(self)
	local start_feet = feet_y(self, start_pos)
	doors_ok = mob_opens_doors(self)
	door_plan = false
	local sx, sz, start_stand = resolve_start_cell(cache, start_pos, start_feet, cb)

	local goal_x = target_pos.x
	local goal_z = target_pos.z
	local goal_feet = target_pos.y

	local open = {}
	local came = {}
	local gscore = {}
	local closed = {}
	local start_key = cell_key(sx, sz, start_stand)
	local start_node = {
		x = sx, z = sz, stand_y = start_stand,
		g = 0,
		f = abs(sx - goal_x) + abs(sz - goal_z) + abs(start_stand - goal_feet),
		key = start_key
	}
	heap_push(open, start_node)
	gscore[start_key] = 0
	came[start_key] = {pos = {x = sx, y = start_stand, z = sz, stand_y = start_stand}, prev = nil}

	local visited = 0
	local best_key = start_key
	local best_score = start_node.f
	local current, i, dir, nx, nz, nstand, nkey, tentative, h, step_cost
	local drop = self.fear_height and self.fear_height > 0 and math.min(max_drop, self.fear_height) or max_drop
	local climb = max_step
	if self.jump_height and self.jump_height <= 0 then climb = 0.6 end

	while #open > 0 and visited < max_nodes do
		current = heap_pop(open)
		if not closed[current.key] then
			closed[current.key] = true
			visited = visited + 1

			local goal_dx = current.x - goal_x
			local goal_dz = current.z - goal_z
			local goal_dy = current.stand_y - goal_feet
			local goal_dist = sqrt(goal_dx * goal_dx + goal_dz * goal_dz)
			if goal_dist <= 1.4 and abs(goal_dy) <= 1.0 then
				return reconstruct(came, current.key)
			end

			if current.f < best_score then
				best_score = current.f
				best_key = current.key
			end

			if abs(current.x - sx) <= search_range and abs(current.z - sz) <= search_range then
				for i = 1, #DIRS do
					dir = DIRS[i]
					nx = current.x + dir[1]
					nz = current.z + dir[2]
					nstand = neighbor_stand(cache, nx, nz, current.stand_y, climb, drop, cb)
					local fits, used_door = false, false
					if nstand
					and passage_allows(self, current, {x = nx, z = nz, stand_y = nstand}, cache) then
						fits, used_door = move_fits_with_doors(
							cache, current.x, current.stand_y, current.z, nx, nstand, nz, cb)
					end
					if fits then
						nkey = cell_key(nx, nz, nstand)
						if not closed[nkey] then
							step_cost = 1 + abs(nstand - current.stand_y) * 0.35
							if used_door then
								step_cost = step_cost + 1.6
							end
							-- Extra clearance cost is for mobs wider than one block.
							-- Narrower mobs already fit doorways and 1-wide gaps.
							if (cb[4] - cb[1]) > 1.0 or (cb[6] - cb[3]) > 1.0 then
								if box_scrapes_at(cache, nx, nstand, nz, cb) then
									step_cost = step_cost + 1.2
								end
								if box_clips_corner_at(cache, nx, nstand, nz, cb) then
									step_cost = step_cost + 2.4
								end
							end
							tentative = current.g + step_cost
							if not gscore[nkey] or tentative < gscore[nkey] then
								gscore[nkey] = tentative
								h = abs(nx - goal_x) + abs(nz - goal_z) + abs(nstand - goal_feet)
								came[nkey] = {
									pos = {x = nx, y = nstand, z = nz, stand_y = nstand},
									prev = current.key
								}
								heap_push(open, {
									x = nx, z = nz, stand_y = nstand,
									g = tentative, f = tentative + h, key = nkey
								})
							end
						end
					end
				end
			end
		end
	end

	-- No complete path. Do not walk a partial path toward an unreachable player.
	return nil
end

local function advance_path(self, pos)
	local path = self.pf_path
	if not path then return end
	local feet = feet_y(self, pos)
	local cb = mob_metrics(self)
	local half = math.max(cb[4] or 0.3, cb[6] or 0.3, -(cb[1] or -0.3), -(cb[3] or -0.3))
	-- A mob wider than one block cannot always stand on the cell centre.
	local reach_wp = half > 0.5 and 0.55 or 0.45
	while self.pf_index <= #path do
		local wp = path[self.pf_index]
		local next_wp = path[self.pf_index + 1]
		local near = horiz_dist(pos, wp) < reach_wp
			and (abs(feet - wp.stand_y) < 0.7 or feet > wp.stand_y + 0.35)
		-- Skip a waypoint the mob has already gone past. Keep a climb
		-- waypoint until the feet are at least at that step.
		local passed = next_wp
			and horiz_dist(pos, wp) < 1.6
			and feet + 0.15 >= (wp.stand_y or feet)
			and horiz_dist(pos, next_wp) + 0.05 < horiz_dist(pos, wp)
		if near or passed then
			self.pf_index = self.pf_index + 1
		else
			break
		end
	end
end

local function refresh_door_cache(cache, bx, by, bz)
	cache[node_key(bx, by, bz)] = core.get_node({x = bx, y = by, z = bz})
	cache[node_key(bx, by + 1, bz)] = core.get_node({x = bx, y = by + 1, z = bz})
	cache["B0:" .. node_key(bx, by, bz)] = nil
	cache["B1:" .. node_key(bx, by, bz)] = nil
	cache["B0:" .. node_key(bx, by + 1, bz)] = nil
	cache["B1:" .. node_key(bx, by + 1, bz)] = nil
end

-- Toggle an unlockable door. Never use door:open(), which trusts the doors
-- API state and can slam a physically open rotated door shut.
local function toggle_door_at(cache, x, y, z)
	if not door_can_open_at(cache, x, y, z) then
		return false
	end
	local bx, by, bz, base = door_base(cache, x, y, z)
	local pos = {x = bx, y = by, z = bz}
	local def = node_def(base)
	local toggled = false
	if def and def.on_rightclick then
		-- A nil clicker must not crash doors that expect a player.
		local ok = pcall(def.on_rightclick, pos, base, nil)
		toggled = ok and true or false
	end
	refresh_door_cache(cache, bx, by, bz)
	return toggled
end

-- First unlockable upright door whose real collision overlaps this AABB.
local function overlapping_openable_door(cache, minx, miny, minz, maxx, maxy, maxz)
	local x1 = floor(minx + 0.5)
	local y1 = floor(miny + 0.5)
	local z1 = floor(minz + 0.5)
	local x2 = floor(maxx + 0.5)
	local y2 = floor(maxy + 0.5)
	local z2 = floor(maxz + 0.5)
	local x, y, z, boxes, i, b, bx, by, bz
	for z = z1, z2 do
		for y = y1, y2 do
			for x = x1, x2 do
				if door_can_open_at(cache, x, y, z) then
					boxes = collision_boxes(cache, x, y, z)
					if boxes and boxes ~= false then
						for i = 1, #boxes do
							b = boxes[i]
							if boxes_overlap(
								minx, miny, minz, maxx, maxy, maxz,
								x + b[1], y + b[2], z + b[3],
								x + b[4], y + b[5], z + b[6]
							) then
								bx, by, bz = door_base(cache, x, y, z)
								return bx, by, bz
							end
						end
					end
				end
			end
		end
	end
	return nil
end

-- Sweep the mob box along a travel segment and return a blocking unlockable door.
local function blocking_door_along(cache, x1, y1, z1, x2, y2, z2, cb)
	door_plan = false
	local dx = x2 - x1
	local dz = z2 - z1
	local dy = y2 - y1
	local dist = sqrt(dx * dx + dz * dz)
	local steps = math.max(2, floor(dist / 0.25) + 1)
	local i, f, x, y, z, minx, maxx, minz, maxz, miny, maxy
	local bx, by, bz
	for i = 0, steps do
		f = i / steps
		x = x1 + dx * f
		y = y1 + dy * f
		z = z1 + dz * f
		minx = x + cb[1]
		maxx = x + cb[4]
		minz = z + cb[3]
		maxz = z + cb[6]
		miny = y + 0.04
		maxy = y + (cb[5] - cb[2]) - 0.04
		bx, by, bz = overlapping_openable_door(cache, minx, miny, minz, maxx, maxy, maxz)
		if bx then
			return bx, by, bz
		end
	end
	return nil
end

local function door_on_cooldown(self, door_key, now)
	local until_t = self.pf_door_cooldown and self.pf_door_cooldown[door_key]
	return until_t and now < until_t
end

local function mark_door_cooldown(self, door_key, now)
	if not self.pf_door_cooldown then
		self.pf_door_cooldown = {}
	end
	self.pf_door_cooldown[door_key] = now + door_toggle_cooldown
end

local function try_toggle_blocking_door(self, cache, x1, y1, z1, x2, y2, z2, cb)
	local bx, by, bz = blocking_door_along(cache, x1, y1, z1, x2, y2, z2, cb)
	if not bx then
		return false
	end
	local door_key = node_key(bx, by, bz)
	local now = core.get_us_time() / 1000000
	if door_on_cooldown(self, door_key, now) then
		return false
	end
	if not toggle_door_at(cache, bx, by, bz) then
		return false
	end
	mark_door_cooldown(self, door_key, now)
	return true
end

-- Toggle an unlockable door only when its real collision blocks the walk.
-- A physically open doorway is left alone, including a rotated _a door.
local function open_doors_ahead(self, pos, wp, next_wp)
	if not doors_ok or not wp then return end
	local cache = {}
	local cb = mob_metrics(self)
	local feet = feet_y(self, pos)
	local stand = wp.stand_y or feet
	try_toggle_blocking_door(self, cache, pos.x, feet, pos.z, wp.x, stand, wp.z, cb)
	if next_wp and horiz_dist(pos, wp) < 1.2 then
		local next_stand = next_wp.stand_y or stand
		try_toggle_blocking_door(
			self, cache, wp.x, stand, wp.z, next_wp.x, next_stand, next_wp.z, cb)
	end
end

local function steer_along_path(self, pos)
	local path = self.pf_path
	if not path or self.pf_index > #path then
		self.pf_path = nil
		self.pathfinding_state = ""
		return false
	end

	advance_path(self, pos)
	if self.pf_index > #path then
		self.pf_path = nil
		self.pathfinding_state = ""
		return false
	end

	local wp = path[self.pf_index]
	open_doors_ahead(self, pos, wp, path[self.pf_index + 1])
	-- Face the current step immediately so the mob API cannot keep walking at the player.
	face_pos(self, {x = wp.x, y = pos.y, z = wp.z})
	if self.pf_mode == "follow" then
		set_speed(self, follow_speed_mcl(self))
		if self.set_animation then self:set_animation("walk") end
	else
		set_speed(self, chase_speed_mcl(self))
		if self.set_animation then self:set_animation("run") end
	end

	local feet = feet_y(self, pos)
	if wp.stand_y > feet + 0.45 and grounded(self)
	and horiz_dist(pos, wp) < 1.4 then
		self:do_jump()
	end

	self.pathfinding_state = "path"
	return true
end

local function wants_path(self, pos, target)
	if abs(target.y - feet_y(self, pos)) > 0.7 then
		return true
	end
	if not walk_is_clear(self, pos, target) then
		return true
	end
	if (self.pf_stuck or 0) >= stuck_time then
		return true
	end
	return false
end

local function update_stuck(self, pos, dtime)
	local last = self.pf_last
	if last then
		local moved = abs(pos.x - last.x) + abs(pos.y - last.y) + abs(pos.z - last.z)
		if moved / math.max(dtime, 0.001) < 0.45 then
			self.pf_stuck = (self.pf_stuck or 0) + dtime
		else
			self.pf_stuck = 0
		end
	end
	self.pf_last = {x = pos.x, y = pos.y, z = pos.z}
end

local function maybe_search(self, pos, target)
	local now = core.get_us_time() / 1000000
	if self.pf_next_search and now < self.pf_next_search then
		return
	end
	if searches_this_step >= searches_per_step then
		return
	end

	searches_this_step = searches_this_step + 1
	local path = find_path(self, pos, target)
	if path and #path > 0 then
		self.pf_path = path
		self.pf_index = 1
		self.pf_fail = 0
		self.pf_next_search = now + repath_interval
		self.pf_target = {x = target.x, y = target.y, z = target.z}
		advance_path(self, pos)
		self.pathfinding_state = "path"
	else
		self.pf_fail = (self.pf_fail or 0) + 1
		self.pf_next_search = now + fail_cooldown
		-- Keep a climb already in progress if the new search fails, unless stuck.
		if not self.pf_path or (self.pf_stuck or 0) >= stuck_time then
			if (self.pf_stuck or 0) >= stuck_time then
				self.pf_path = nil
			end
			self.pathfinding_state = "nopath"
		end
	end
end

local function object_alive(obj)
	if not obj or not obj.get_pos then return false end
	if not obj:get_pos() then return false end
	if obj.is_player and obj:is_player() then return true end
	if obj.get_hp then
		local hp = obj:get_hp()
		if hp and hp <= 0 then return false end
	end
	if obj.get_luaentity then
		local ent = obj:get_luaentity()
		if not ent then return false end
		if ent.health and ent.health <= 0 then return false end
		if ent.state == "die" then return false end
	end
	return true
end

local function attack_target_pos(self)
	if not object_alive(self.attack) then return nil end
	return self.attack:get_pos()
end

-- Following may be a player ObjectRef, a mob ObjectRef, or a
-- mob table with .object.
local function follow_target_pos(self)
	local following = self.following
	if not following then return nil end
	if following.get_pos then
		if not object_alive(following) then return nil end
		return following:get_pos()
	end
	if following.object then
		if not object_alive(following.object) then return nil end
		return following.object:get_pos()
	end
	return nil
end

local function dist3(a, b)
	local dx = a.x - b.x
	local dy = a.y - b.y
	local dz = a.z - b.z
	return sqrt(dx * dx + dy * dy + dz * dz)
end

local function clear_path_state(self)
	self.pf_path = nil
	self.pf_index = nil
	self.pf_target = nil
	self.pf_stuck = 0
	self.pf_last = nil
	self.pathfinding_state = ""
	self.pf_mode = nil
end

local function pathfind_step(self, dtime)
	if not enabled then return end
	if self.fly or self.swims then return end
	if busy(self) or immobile(self) then return end
	if self.order == "stand" or self.state == "die" then
		if self.pf_path or (self.pathfinding_state and self.pathfinding_state ~= "") then
			clear_path_state(self)
		end
		return
	end

	doors_ok = mob_opens_doors(self)

	local pos = self.object:get_pos()
	if not pos then return end

	local target = nil
	local mode = nil
	if self.state == "attack" and self.attack then
		target = attack_target_pos(self)
		mode = "attack"
	elseif self.following and self.state ~= "runaway" then
		target = follow_target_pos(self)
		mode = "follow"
	end

	if not target then
		if self.pf_path or (self.pathfinding_state and self.pathfinding_state ~= "") then
			clear_path_state(self)
		end
		return
	end

	if holding_attack(self, pos, target) or ranged_busy(self, target) then
		if self.pf_path or (self.pathfinding_state and self.pathfinding_state ~= "") then
			clear_path_state(self)
		end
		return
	end

	self.pf_mode = mode

	-- mcl_mobs stops a follower inside 3 nodes.
	if mode == "follow" then
		if dist3(pos, target) < 3 then
			clear_path_state(self)
			set_speed(self, 0)
			if self.set_animation then self:set_animation("stand") end
			return
		end
	end

	update_stuck(self, pos, dtime)

	local clear = walk_is_clear(self, pos, target)
	-- A stuck mob still searches even if the straight-line check looks clear.
	-- Blind chase can otherwise keep walking into a wall corner beside an opening.
	if clear and abs(target.y - feet_y(self, pos)) <= 0.7
	and (self.pf_stuck or 0) < stuck_time then
		self.pf_path = nil
		self.pathfinding_state = ""
		return
	end

	if self.pf_path then
		local dest = self.pf_target
		local target_moved = dest and (horiz_dist(dest, target) > 2.2 or abs(dest.y - target.y) > 1.2)
		if grounded(self) and (target_moved or (self.pf_stuck or 0) >= stuck_time) then
			self.pf_next_search = 0
			maybe_search(self, pos, target)
		end
		if steer_along_path(self, pos) then
			return
		end
	end

	if wants_path(self, pos, target) and self.touching_ground ~= false then
		maybe_search(self, pos, target)
		if self.pf_path and steer_along_path(self, pos) then
			return
		end
		-- Unreachable: do not keep pushing or spinning against the obstacle.
		if self.pathfinding_state == "nopath" then
			local close = horiz_dist(pos, target) < 3.5
			if close and target.y > feet_y(self, pos) + 1.5 then
				set_speed(self, 0)
				if self.set_animation then self:set_animation("stand") end
			end
		end
	end
end

-- Skip flags live off the luaentity so they are not written into staticdata.
local custom_skip = setmetatable({}, {__mode = "k"})

local function pf_do_custom(self, dtime, ...)
	local orig = core.registered_entities[self.name]._pf_orig_do_custom
	local custom = orig(self, dtime, ...)
	if custom == false then
		custom_skip[self] = true
	else
		custom_skip[self] = nil
	end
	return custom
end

local function pf_on_step(self, dtime, moveresult, ...)
	custom_skip[self] = nil
	if moveresult then
		set_grounded(self, moveresult.touching_ground)
	end
	local orig = core.registered_entities[self.name]._pf_orig_on_step
	local result = orig(self, dtime, moveresult, ...)
	-- do_custom returning false skips the rest of mcl_mobs AI. Leave
	-- that step alone so a ridden or scripted mob is not steered.
	if custom_skip[self] then
		custom_skip[self] = nil
		if self.pf_path or (self.pathfinding_state and self.pathfinding_state ~= "") then
			clear_path_state(self)
		end
	else
		pathfind_step(self, dtime)
	end
	return result
end

local function wrap_mob(def)
	def._pf_orig_on_step = def.on_step
	def.on_step = pf_on_step
	if def.do_custom then
		def._pf_orig_do_custom = def.do_custom
		def.do_custom = pf_do_custom
	end
end

core.register_globalstep(function()
	local stamp = core.get_us_time()
	if stamp ~= step_stamp then
		step_stamp = stamp
		searches_this_step = 0
	end
end)

core.register_on_mods_loaded(function()
	local count = 0
	for name, def in pairs(core.registered_entities) do
		if is_mcl_mob(name, def) then
			wrap_mob(def)
			count = count + 1
		end
	end
	core.log("action", "[vl_mobs_pathfinding] watching " .. count .. " mob types")
end)
