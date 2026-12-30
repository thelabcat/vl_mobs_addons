-- Live VoxeLibre checks. The scenario name is read from vl_test/scenario.txt.

local world = core.get_worldpath()
local dir = world .. "/vl_test"
local PLAYER = "tester"
local ZOMBIE = "mobs_mc:zombie"

core.mkdir(dir)

local function read_file(path)
	local f = io.open(path, "r")
	if not f then return nil end
	local s = f:read("*a")
	f:close()
	return s
end

local function write_file(path, text)
	local f = io.open(path, "w")
	if f then
		f:write(text)
		f:close()
	end
end

local function append_result(line)
	local prev = read_file(dir .. "/results.txt") or ""
	write_file(dir .. "/results.txt", prev .. line .. "\n")
	core.log("action", "[vl_test] " .. line)
end

local function scenario_name()
	local text = read_file(dir .. "/scenario.txt") or "wall\n"
	local nl = text:find("\n", 1, true)
	if nl then
		return text:sub(1, nl - 1)
	end
	return text
end

local scenario = scenario_name()
local built = false
local spawned = false
local finished = false
local join_time = nil
local mob_obj = nil
local saw_sprint = false
local saw_winded = false
local saw_attack = false
local went_around = false
local max_x = -99
local last_yaw = nil
local reversals = 0
local stuck_time = 0
local last_pos = nil
local max_speed = 0
local min_chase_speed = 99

local function set_stone(x, y, z)
	core.set_node({x = x, y = y, z = z}, {name = "mcl_core:stone"})
end

local function set_air(x, y, z)
	core.set_node({x = x, y = y, z = z}, {name = "air"})
end

local function fill_floor()
	local x, z, y
	for x = -12, 20 do
		for z = -8, 8 do
			set_stone(x, 0, z)
			for y = 1, 8 do
				set_air(x, y, z)
			end
		end
	end
end

local function build_wall()
	local z, y
	for z = -3, 3 do
		for y = 1, 3 do
			set_stone(4, y, z)
		end
	end
end

local function build_stairs()
	local i, y, z
	for i = 1, 4 do
		for y = 1, i do
			for z = -1, 1 do
				set_stone(4 + i, y, z)
			end
		end
	end
	for z = -1, 1 do
		set_stone(9, 4, z)
		set_stone(10, 4, z)
	end
end

local function build_slime_hole()
	local z, y
	for z = -4, 4 do
		for y = 1, 3 do
			if z ~= 0 then
				set_stone(4, y, z)
			end
		end
	end
end

local function build_glass_wall()
	local z, y
	for z = -8, 8 do
		for y = 1, 3 do
			core.set_node({x = 4, y = y, z = z}, {name = "mcl_core:glass"})
		end
	end
end

local function build_sill()
	local z
	for z = -8, 8 do
		set_stone(4, 1, z)
		core.set_node({x = 4, y = 2, z = z}, {name = "mcl_core:glass"})
		core.set_node({x = 4, y = 3, z = z}, {name = "mcl_core:glass"})
	end
end

local function build_far_stairs()
	local x, y, z, i
	for x = -2, 2 do
		for z = -2, 2 do
			for y = 1, 4 do
				set_stone(x, y, z)
			end
		end
	end
	for i = 1, 4 do
		x = -2 - i
		for y = 1, 4 - i do
			for z = -1, 1 do
				set_stone(x, y, z)
			end
		end
	end
end

local function door_dir()
	if scenario == "door_dir0" then return 0 end
	if scenario == "door_dir2" then return 2 end
	if scenario == "door_dir3" then return 3 end
	return 1
end

local function place_door(name)
	local dirn = door_dir()
	core.set_node({x = 4, y = 1, z = 0}, {name = name .. "_b_1", param2 = dirn})
	core.set_node({x = 4, y = 2, z = 0}, {name = name .. "_t_1", param2 = dirn})
end

local function build_door_room()
	local z, y
	for z = -4, 4 do
		for y = 1, 3 do
			if not (z == 0 and (y == 1 or y == 2)) then
				set_stone(4, y, z)
			end
		end
	end
	for z = -4, 4 do
		for y = 1, 3 do
			set_stone(-2, y, z)
			set_stone(10, y, z)
		end
	end
	local x
	for x = -2, 10 do
		for y = 1, 3 do
			set_stone(x, y, -4)
			set_stone(x, y, 4)
		end
	end
end

local function is_door_case()
	return scenario == "door_iron" or scenario == "door_disabled"
		or scenario == "door_dir0" or scenario == "door_dir1"
		or scenario == "door_dir2" or scenario == "door_dir3"
end

local function build_terrain_open()
	local x, z, y
	for x = -2, 14 do
		for z = -4, 4 do
			core.set_node({x = x, y = 0, z = z}, {name = "mcl_core:dirt_with_grass"})
			if ((x + z) % 2) == 0 then
				core.set_node({x = x, y = 1, z = z}, {name = "mcl_flowers:tallgrass"})
			elseif ((x + z) % 3) == 0 then
				core.set_node({x = x, y = 1, z = z}, {name = "mcl_flowers:dandelion"})
			end
		end
	end
	-- One-block rises and a snow patch, plus a leaf canopy the search can climb.
	for z = -1, 1 do
		core.set_node({x = 5, y = 1, z = z}, {name = "mcl_core:dirt_with_grass"})
		core.set_node({x = 6, y = 1, z = z}, {name = "mcl_core:dirt_with_grass"})
		core.set_node({x = 6, y = 2, z = z}, {name = "mcl_core:dirt_with_grass"})
	end
	for z = -2, 2 do
		core.set_node({x = 8, y = 1, z = z}, {name = "mcl_core:snow"})
	end
	core.set_node({x = 3, y = 1, z = 3}, {name = "mcl_core:tree"})
	core.set_node({x = 3, y = 2, z = 3}, {name = "mcl_core:tree"})
	core.set_node({x = 3, y = 3, z = 3}, {name = "mcl_core:tree"})
	for x = 2, 4 do
		for z = 2, 4 do
			core.set_node({x = x, y = 4, z = z}, {name = "mcl_core:leaves"})
		end
	end
end

local function build_terrain_ledge()
	build_terrain_open()
	local i, y, z
	for i = 1, 3 do
		for y = 1, i do
			for z = -1, 1 do
				core.set_node({x = 9 + i, y = y, z = z}, {name = "mcl_core:stone"})
			end
		end
	end
	for z = -1, 1 do
		core.set_node({x = 13, y = 3, z = z}, {name = "mcl_core:stone"})
	end
end

local function build_map()
	if built then return end
	built = true
	core.load_area({x = -16, y = -2, z = -12}, {x = 24, y = 12, z = 12})
	fill_floor()
	if scenario == "wall" or scenario == "stock_wall" or scenario == "together" or scenario == "follow" then
		build_wall()
	elseif scenario == "stairs" or scenario == "stock_stairs" then
		build_stairs()
	elseif scenario == "slime_stairs" then
		build_stairs()
		local z, y, x
		for z = -8, 8 do
			if z < -1 or z > 1 then
				for x = 5, 10 do
					for y = 1, 4 do
						set_stone(x, y, z)
					end
				end
			end
		end
	elseif scenario == "far_stairs" or scenario == "stock_far_stairs" then
		build_far_stairs()
	elseif scenario == "slime_hole" then
		build_slime_hole()
	elseif scenario == "sight_glass" or scenario == "stock_sight" then
		build_glass_wall()
	elseif scenario == "sight_sill" then
		build_sill()
	elseif scenario == "terrain_open" or scenario == "terrain_day" or scenario == "stock_terrain_open" then
		build_terrain_open()
	elseif scenario == "terrain_ledge" or scenario == "stock_terrain_ledge" then
		build_terrain_ledge()
	elseif is_door_case() then
		build_door_room()
		if scenario == "door_iron" then
			place_door("mcl_doors:iron_door")
		else
			place_door("mcl_doors:wooden_door")
		end
	end
end

local function player_hold_pos()
	if scenario == "stairs" or scenario == "stock_stairs" or scenario == "slime_stairs" then
		return {x = 10, y = 5.1, z = 0}
	end
	if scenario == "sight_sill" then
		return {x = 6, y = 1.1, z = 0}
	end
	if scenario == "terrain_ledge" or scenario == "stock_terrain_ledge" then
		return {x = 13, y = 4.1, z = 0}
	end
	if scenario == "terrain_open" or scenario == "terrain_day" or scenario == "stock_terrain_open" then
		return {x = 12, y = 1.1, z = 0}
	end
	if scenario == "far_stairs" or scenario == "stock_far_stairs" then
		return {x = 0, y = 5.1, z = 0}
	end
	if is_door_case() then
		return {x = 8, y = 1.1, z = 0}
	end
	if scenario == "stamina" then
		-- Keep the chase going so stamina can drain to winded.
		local mob = mob_obj and mob_obj:get_pos()
		if mob then
			return {x = mob.x + 10, y = 1.1, z = 0}
		end
		return {x = 12, y = 1.1, z = 0}
	end
	return {x = 8, y = 1.1, z = 0}
end

local function spawn_pos()
	if scenario == "far_stairs" then
		return {x = 5.5, y = 1.1, z = 0}
	end
	if scenario == "stairs" or scenario == "stock_stairs" or scenario == "slime_stairs" then
		return {x = 2, y = 1.1, z = 0}
	end
	if scenario == "sight_sill" then
		return {x = 2.2, y = 1.1, z = 0}
	end
	if scenario == "terrain_open" or scenario == "terrain_day" or scenario == "terrain_ledge"
	or scenario == "stock_terrain_open" or scenario == "stock_terrain_ledge" then
		return {x = 0, y = 1.1, z = 0}
	end
	return {x = 0, y = 1.1, z = 0}
end

local function force_attack(obj, player)
	local ent = obj and obj:get_luaentity()
	if ent and ent.do_attack then
		ent:do_attack(player)
	end
end

local function horiz(a, b)
	local dx = a.x - b.x
	local dz = a.z - b.z
	return math.sqrt(dx * dx + dz * dz)
end

local function finish(ok, msg)
	if finished then return end
	finished = true
	if ok then
		append_result("PASS " .. scenario .. " " .. msg)
	else
		append_result("FAIL " .. scenario .. " " .. msg)
	end
	write_file(dir .. "/done.txt", ok and "ok\n" or "fail\n")
end

local function cmd(name, param)
	local def = core.registered_chatcommands[name]
	if not def then return false, "missing " .. name end
	return def.func(PLAYER, param)
end

core.register_on_joinplayer(function(player)
	core.set_timeofday(0)
	build_map()
	player:set_pos(player_hold_pos())
	join_time = 0
end)

core.register_globalstep(function(dtime)
	if join_time == nil or finished then return end
	join_time = join_time + dtime
	if scenario == "terrain_day" then
		core.set_timeofday(0.5)
	else
		core.set_timeofday(0)
	end
	local player = core.get_player_by_name(PLAYER)
	if not player then return end
	if scenario ~= "sight_glass" and scenario ~= "sight_sill" and scenario ~= "stock_sight" then
		player:set_hp(20)
	end
	local hold = player_hold_pos()
	player:set_pos(hold)

	if scenario == "health" or scenario == "health_reload" then
		if join_time < 1.5 then return end
		if scenario == "health_reload" then
			local found
			for _, other in ipairs(core.get_objects_inside_radius({x = 0, y = 1, z = 0}, 20)) do
				local e = other:get_luaentity()
				if e and e.name == ZOMBIE and e.vl_mobs_health_custom then
					found = e
				end
			end
			if not found then
				finish(false, "custom mob missing after reload")
				return
			end
			local before = found.health
			found.health = found.health - 5
			if found.health < before - 5 or found.health <= 20 then
				finish(false, "reload health clamped to " .. tostring(found.health))
				return
			end
			finish(true, "reload health=" .. tostring(found.health) .. " max=" .. tostring(found.initial_properties and found.initial_properties.hp_max))
			return
		end
		local ok, msg = cmd("vl_mobs_health", ZOMBIE .. " 40")
		if not ok then
			finish(false, "override failed: " .. tostring(msg))
			return
		end
		local obj = core.add_entity({x = 1, y = 1.1, z = 2}, ZOMBIE)
		local ent = obj and obj:get_luaentity()
		local props = obj and obj:get_properties()
		if not ent or not props or props.hp_max ~= 40 or ent.health ~= 40 then
			finish(false, "override spawn hp_max=" .. tostring(props and props.hp_max)
				.. " health=" .. tostring(ent and ent.health))
			return
		end
		ent.health = ent.health - 5
		if ent.health ~= 35 then
			finish(false, "damage clamped health to " .. tostring(ent.health))
			return
		end
		if not ent.initial_properties or ent.initial_properties.hp_max ~= 40 then
			finish(false, "instance max was not kept")
			return
		end
		local stock = core.registered_entities[ZOMBIE].initial_properties.hp_max
		if stock ~= 20 then
			finish(false, "species def mutated to " .. tostring(stock))
			return
		end
		ent.vl_mobs_health_custom = true
		ok, msg = cmd("vl_mobs_health_spawn", ZOMBIE .. " 55")
		if not ok then
			finish(false, "spawn command failed: " .. tostring(msg))
			return
		end
		local found = false
		for _, other in ipairs(core.get_objects_inside_radius(player:get_pos(), 6)) do
			local e = other:get_luaentity()
			if e and e.name == ZOMBIE and e.health == 55 then
				found = true
				e.vl_mobs_health_custom = true
			end
		end
		if not found then
			finish(false, "custom spawn health not found")
			return
		end
		ok, msg = cmd("vl_mobs_health", ZOMBIE .. " reset")
		if not ok then
			finish(false, "reset failed: " .. tostring(msg))
			return
		end
		local fresh = core.add_entity({x = 2, y = 1.1, z = 2}, ZOMBIE)
		local fe = fresh and fresh:get_luaentity()
		if not fe or fe.health ~= 20 then
			finish(false, "reset spawn health=" .. tostring(fe and fe.health))
			return
		end
		finish(true, "health commands applied")
		return
	end

	if scenario == "follow" then
		if not spawned and join_time > 1.2 then
			spawned = true
			build_map()
			player:set_wielded_item("mcl_farming:wheat_item")
			mob_obj = core.add_entity({x = 0, y = 1.1, z = 0}, "mobs_mc:cow")
		end
		if not mob_obj then return end
		local cow = mob_obj:get_luaentity()
		local cpos = mob_obj:get_pos()
		if not cow or not cpos then
			finish(false, "cow disappeared")
			return
		end
		if cow.following and horiz(cpos, hold) < 3.2 and cpos.x > 4.5 then
			finish(true, string.format("followed x=%.2f", cpos.x))
			return
		end
		if join_time > 24 then
			finish(false, string.format("follow ended x=%.2f following=%s", cpos.x, tostring(cow.following ~= nil)))
		end
		return
	end

	if scenario == "smoke" then
		if not spawned and join_time > 1.2 then
			spawned = true
			build_map()
			local names = {
				"mobs_mc:skeleton", "mobs_mc:stalker", "mobs_mc:spider", "mobs_mc:rover",
				"mobs_mc:wolf", "mobs_mc:villager", "mobs_mc:iron_golem", "mobs_mc:cow"
			}
			for i = 1, #names do
				local obj = core.add_entity({x = 0, y = 1.1, z = (i - 4) * 1.2}, names[i])
				force_attack(obj, player)
			end
			player:set_wielded_item("mcl_farming:wheat_item")
		end
		if join_time > 8 then
			finish(true, "smoke mobs stepped")
		end
		return
	end

	if not spawned and join_time > 1.2 then
		spawned = true
		build_map()
		local mob_name = ZOMBIE
		if scenario == "slime_hole" or scenario == "slime_stairs" then
			mob_name = "mobs_mc:slime_small"
		end
		mob_obj = core.add_entity(spawn_pos(), mob_name)
		if scenario ~= "sight_glass" and scenario ~= "sight_sill" and scenario ~= "stock_sight" then
			force_attack(mob_obj, player)
		end
		if not mob_obj then
			finish(false, "could not spawn " .. mob_name)
		end
	end

	if not spawned or not mob_obj then return end
	local ent = mob_obj:get_luaentity()
	local pos = mob_obj:get_pos()
	if not ent or not pos then
		finish(false, "mob disappeared")
		return
	end
	if ent.state ~= "attack" and scenario ~= "sight_glass" and scenario ~= "sight_sill"
	and scenario ~= "stock_sight" then
		force_attack(mob_obj, player)
	end

	local vel = mob_obj:get_velocity() or {x = 0, z = 0}
	local speed = math.sqrt(vel.x * vel.x + vel.z * vel.z)
	if ent.stamina_state == "sprint" then saw_sprint = true end
	if ent.stamina_state == "winded" then saw_winded = true end
	if speed > max_speed then max_speed = speed end
	if ent.stamina_state == "winded" and speed > 0.2 and speed < min_chase_speed then
		min_chase_speed = speed
	end

	local reached = horiz(pos, hold) <= 2.6 and math.abs(pos.y - hold.y) <= 1.8
	local crossed = pos.x >= 5.2
	local door = core.get_node({x = 4, y = 1, z = 0}).name
	local door_open = door:sub(-3) == "b_2" or door:sub(-3) == "b_4"

	if scenario == "stamina" then
		if join_time > 14 then
			if saw_sprint and saw_winded and max_speed > 2.2 and min_chase_speed < max_speed - 0.4 then
				finish(true, string.format("sprint max=%.2f winded=%.2f", max_speed, min_chase_speed))
			elseif saw_sprint and saw_winded then
				finish(false, string.format("speed did not drop max=%.2f winded=%.2f", max_speed, min_chase_speed))
			else
				finish(false, "sprint=" .. tostring(saw_sprint) .. " winded=" .. tostring(saw_winded)
					.. " state=" .. tostring(ent.stamina_state))
			end
		end
		return
	end

	if scenario == "door_iron" or scenario == "door_disabled" then
		if join_time > 12 then
			if not reached and not door_open and pos.x < 4.2 then
				finish(true, "stopped door=" .. door .. " x=" .. string.format("%.2f", pos.x))
			else
				finish(false, "passed door=" .. door .. " x=" .. string.format("%.2f", pos.x))
			end
		end
		return
	end

	if scenario == "sight_glass" or scenario == "sight_sill" or scenario == "stock_sight" then
		if ent.state == "attack" then saw_attack = true end
		local hp = player:get_hp()
		if scenario == "stock_sight" then
			if join_time > 8 then
				if not saw_attack then
					finish(true, "stock did not notice through glass")
				else
					finish(false, "stock noticed through glass")
				end
			end
			return
		end
		if hp < 20 then
			finish(false, "punched through barrier hp=" .. tostring(hp)
				.. " x=" .. string.format("%.2f", pos.x))
			return
		end
		if scenario == "sight_sill" then
			if saw_attack and join_time > 8 then
				finish(true, string.format("saw through sill, no punch x=%.2f", pos.x))
			elseif join_time > 12 then
				finish(false, "sill attack=" .. tostring(saw_attack)
					.. " state=" .. tostring(ent.state))
			end
			return
		end
		if saw_attack and ent.state ~= "attack" and join_time > 16 then
			finish(true, string.format("noticed then gave up t=%.1f", join_time))
			return
		end
		if join_time > 24 then
			finish(false, "glass attack=" .. tostring(saw_attack)
				.. " state=" .. tostring(ent.state)
				.. " x=" .. string.format("%.2f", pos.x))
		end
		return
	end

	if scenario == "terrain_open" or scenario == "terrain_day" or scenario == "terrain_ledge"
	or scenario == "stock_terrain_open" or scenario == "stock_terrain_ledge" then
		local yaw = mob_obj:get_yaw() or 0
		if last_yaw then
			local dy = (yaw - last_yaw + math.pi) % (2 * math.pi) - math.pi
			if math.abs(dy) > 2.0 then reversals = reversals + 1 end
		end
		last_yaw = yaw
		if last_pos then
			local moved = math.abs(pos.x - last_pos.x) + math.abs(pos.z - last_pos.z)
			if moved / math.max(dtime, 0.001) < 0.35 then
				stuck_time = stuck_time + dtime
			end
		end
		last_pos = {x = pos.x, z = pos.z}
		local ledge = scenario == "terrain_ledge" or scenario == "stock_terrain_ledge"
		local ok = horiz(pos, hold) <= 2.6 and (not ledge or pos.y >= hold.y - 1.0)
		if ok then
			finish(true, string.format("reached t=%.1f stuck=%.1f rev=%d y=%.2f",
				join_time, stuck_time, reversals, pos.y))
			return
		end
		if join_time > 22 then
			finish(false, string.format("ended x=%.2f y=%.2f stuck=%.1f rev=%d path=%s hp=%s",
				pos.x, pos.y, stuck_time, reversals, tostring(ent.pathfinding_state), tostring(ent.health)))
		end
		return
	end

	if scenario == "slime_hole" then
		if math.abs(pos.z) > 4.5 then went_around = true end
		if pos.x > max_x then max_x = pos.x end
		if pos.x > 3.6 and pos.x < 4.6 and math.abs(pos.z) < 1.1 then
			finish(false, string.format("squeezed hole x=%.2f z=%.2f", pos.x, pos.z))
			return
		end
		if went_around and max_x >= 5.2 then
			finish(true, string.format("around hole t=%.1f x=%.2f z=%.2f", join_time, pos.x, pos.z))
			return
		end
		if join_time > 28 then
			finish(false, string.format("ended x=%.2f y=%.2f z=%.2f around=%s path=%s state=%s",
				pos.x, pos.y, pos.z, tostring(went_around), tostring(ent.pathfinding_state), tostring(ent.state)))
		end
		return
	end

	if scenario == "slime_stairs" then
		if pos.y >= 4.2 then
			finish(true, string.format("climbed t=%.1f x=%.2f y=%.2f", join_time, pos.x, pos.y))
			return
		end
		if join_time > 28 then
			finish(false, string.format("ended x=%.2f y=%.2f z=%.2f path=%s state=%s",
				pos.x, pos.y, pos.z, tostring(ent.pathfinding_state), tostring(ent.state)))
		end
		return
	end

	if scenario == "stock_wall" or scenario == "stock_stairs" or scenario == "stock_far_stairs" then
		if reached then
			finish(true, string.format("reached t=%.1f", join_time))
		elseif join_time > 24 then
			finish(false, string.format("ended x=%.2f y=%.2f", pos.x, pos.y))
		end
		return
	end

	if reached or (scenario == "wall" or scenario == "together"
	or scenario == "door_dir0" or scenario == "door_dir1"
	or scenario == "door_dir2" or scenario == "door_dir3") and crossed and reached then
		finish(true, string.format("reached t=%.1f x=%.2f y=%.2f", join_time, pos.x, pos.y))
		return
	end

	local limit = 24
	if scenario == "follow" or scenario == "smoke" then limit = 16 end
	if join_time > limit then
		finish(false, string.format("ended x=%.2f y=%.2f z=%.2f path=%s state=%s",
			pos.x, pos.y, pos.z, tostring(ent.pathfinding_state), tostring(ent.state)))
	end
end)
