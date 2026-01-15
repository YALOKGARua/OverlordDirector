if _G.OverlordDirector then
	return
end

if RequiredScript and RequiredScript ~= "lib/entry" then
	return
end

local OD = {}
_G.OverlordDirector = OD

OD._id = "OverlordDirector"
OD._version = "1.0.0"
OD._save_path = (SavePath or "mods/saves/") .. "overlord_director.json"

OD._settings = {
	enabled = true,
	show_hints = true,
	freecam_on_start = false,
	ghost_mode = true,
	spawn_cooldown = 0.12,
	ray_distance = 12000,
	category = "all",
	nav_project = true,
	participate_to_group_ai = true,
	crosshair = true,
	crosshair_size = 6,
	move_speed = 1200,
	turn_speed = 1.6,
	fast_mult = 3,
	slow_mult = 0.35,
	max_pitch = 80,
	control_scope = "all",
	control_enemies = true,
	control_civilians = true
}

OD._state = {
	pool_ready = false,
	pool = {},
	categories = {},
	category = "all",
	idx = 1,
	last_spawn_t = 0,
	last_hint_t = 0,
	cam = nil,
	vp = nil,
	cam_pos = nil,
	cam_rot = nil,
	yaw = nil,
	pitch = nil,
	freecam_on = false,
	ghost_active = false,
	ghost_backup = nil,
	ui = {},
	last_res = nil,
	spawned = {},
	selected_key = nil,
	last_spawn_key = nil
}

local ids_unit = Idstring("unit")

local function alive(u)
	return u and u:alive()
end

function OD:_now()
	local tm = TimerManager and TimerManager:game()
	if tm then
		return tm:time()
	end
	if Application and Application.time then
		return Application:time()
	end
	return os.time()
end

function OD:_log(msg)
	msg = tostring(msg or "")
	if BLT and BLT.Log and LogLevel then
		BLT:Log(LogLevel.INFO, "[OverlordDirector] " .. msg)
	elseif Application and Application.debug then
		Application:debug("[OverlordDirector] " .. msg)
	else
		print("[OverlordDirector] " .. msg)
	end
end

function OD:_safe_call(tag, fn, ...)
	local ok, res = pcall(fn, ...)
	if not ok then
		self:_log(tag .. ": " .. tostring(res))
	end
	return ok, res
end

function OD:_sanitize()
	local s = self._settings
	s.enabled = not not s.enabled
	s.show_hints = not not s.show_hints
	s.freecam_on_start = not not s.freecam_on_start
	s.ghost_mode = s.ghost_mode ~= false
	s.spawn_cooldown = tonumber(s.spawn_cooldown) or 0.12
	if s.spawn_cooldown < 0 then
		s.spawn_cooldown = 0
	end
	s.ray_distance = tonumber(s.ray_distance) or 12000
	s.ray_distance = math.max(1000, math.min(s.ray_distance, 100000))
	s.nav_project = not not s.nav_project
	s.participate_to_group_ai = not not s.participate_to_group_ai
	s.crosshair = not not s.crosshair
	s.crosshair_size = math.max(2, math.min(tonumber(s.crosshair_size) or 6, 30))
	s.move_speed = math.max(100, math.min(tonumber(s.move_speed) or 1200, 20000))
	s.turn_speed = math.max(0.2, math.min(tonumber(s.turn_speed) or 1.6, 8))
	s.fast_mult = math.max(1, math.min(tonumber(s.fast_mult) or 3, 8))
	s.slow_mult = math.max(0.05, math.min(tonumber(s.slow_mult) or 0.35, 1))
	s.max_pitch = math.max(10, math.min(tonumber(s.max_pitch) or 80, 89))
	s.control_scope = tostring(s.control_scope or "all")
	if s.control_scope ~= "all" and s.control_scope ~= "last" and s.control_scope ~= "selected" then
		s.control_scope = "all"
	end
	s.control_enemies = not not s.control_enemies
	s.control_civilians = not not s.control_civilians
	s.category = tostring(s.category or "all")
end

function OD:Load()
	local f = io.open(self._save_path, "r")
	if f then
		local raw = f:read("*all")
		f:close()
		if raw and raw ~= "" and json and json.decode then
			local ok, data = pcall(json.decode, raw)
			if ok and type(data) == "table" then
				for k, v in pairs(data) do
					self._settings[k] = v
				end
			end
		end
	end
	self:_sanitize()
	self._state.category = self._settings.category or "all"
end

function OD:Save()
	if not json or not json.encode then
		return
	end
	local ok, raw = pcall(json.encode, self._settings)
	if not ok or not raw then
		return
	end
	local f = io.open(self._save_path, "w+")
	if not f then
		return
	end
	f:write(raw)
	f:close()
end

function OD:_hint(text, force)
	if not self._settings.show_hints then
		return
	end
	text = tostring(text or "")
	if text == "" then
		return
	end
	local t = self:_now()
	if not force and t < (self._state.last_hint_t + 0.2) then
		return
	end
	self._state.last_hint_t = t
	if managers and managers.hud and managers.hud.show_hint then
		managers.hud:show_hint({ text = text })
	end
end

function OD:_is_host()
	if Network and Network.is_server then
		return Network:is_server()
	end
	return true
end

function OD:_require_host()
	if self:_is_host() then
		return true
	end
	self:_hint("Host only", true)
	return false
end

function OD:_pool_reset()
	self._state.pool_ready = false
	self._state.pool = {}
	self._state.categories = {}
end

function OD:_ensure_pool()
	if self._state.pool_ready then
		return true
	end
	self:_pool_reset()
	local set = {}
	local function add_path(p)
		if type(p) ~= "string" or p == "" then
			return
		end
		p = p:gsub("\\", "/")
		p = p:gsub("^%s+", ""):gsub("%s+$", "")
		if p == "" then
			return
		end
		set[p] = true
	end
	local function add_id(id)
		if not id then
			return
		end
		local p = nil
		if type(id) == "userdata" and id.raw then
			p = id:raw()
		else
			p = tostring(id)
		end
		add_path(p)
	end

	for i = 1, 14 do
		add_path(string.format("units/payday2/characters/civ_male_casual_%d/civ_male_casual_%d", i, i))
	end
	for i = 1, 5 do
		add_path(string.format("units/payday2/characters/civ_female_casual_%d/civ_female_casual_%d", i, i))
	end
	for i = 1, 2 do
		add_path(string.format("units/payday2/characters/civ_male_business_%d/civ_male_business_%d", i, i))
	end
	add_path("units/payday2/characters/civ_female_bank_1/civ_female_bank_1")
	add_path("units/payday2/characters/civ_male_janitor_1/civ_male_janitor_1")
	for i = 1, 2 do
		add_path(string.format("units/payday2/characters/civ_male_worker_%d/civ_male_worker_%d", i, i))
	end

	local ga = tweak_data and tweak_data.group_ai
	local cats = ga and ga.unit_categories
	if type(cats) == "table" then
		for _, cat in pairs(cats) do
			local ut = cat and cat.unit_types
			if type(ut) == "table" then
				for _, region in pairs(ut) do
					if type(region) == "table" then
						for _, uid in ipairs(region) do
							add_id(uid)
						end
					end
				end
			end
		end
	end

	local paths = {}
	for p, _ in pairs(set) do
		if p:find("/characters/", 1, true) then
			paths[#paths + 1] = p
		end
	end
	table.sort(paths)
	for _, p in ipairs(paths) do
		local name = p:match("([^/]+)$") or ""
		local low = name:lower()
		local is_civ = low:sub(1, 4) == "civ_" or low:find("civilian", 1, true) or p:lower():find("/civilians/", 1, true)
		local kind = is_civ and "civilian" or "enemy"
		self._state.pool[#self._state.pool + 1] = {
			path = p,
			id = Idstring(p),
			kind = kind,
			name = name
		}
	end

	local cat = {
		all = {},
		enemy = {},
		civilian = {},
		stealth = {},
		loud = {}
	}
	for i, e in ipairs(self._state.pool) do
		cat.all[#cat.all + 1] = i
		if e.kind == "civilian" then
			cat.civilian[#cat.civilian + 1] = i
			cat.stealth[#cat.stealth + 1] = i
		else
			cat.enemy[#cat.enemy + 1] = i
			local low = (e.name or ""):lower()
			local is_stealth = low:match("^ene_cop") or low:match("^ene_security")
			if is_stealth then
				cat.stealth[#cat.stealth + 1] = i
			else
				cat.loud[#cat.loud + 1] = i
			end
		end
	end
	self._state.categories = cat
	if not cat[self._state.category] or #cat[self._state.category] == 0 then
		self._state.category = "all"
	end
	if #cat[self._state.category] == 0 then
		self._state.idx = 1
	else
		self._state.idx = math.min(self._state.idx, #cat[self._state.category])
	end
	self._state.pool_ready = true
	return true
end

function OD:_category_list()
	return { "all", "enemy", "civilian", "stealth", "loud" }
end

function OD:_active_list()
	local list = self._state.categories[self._state.category]
	if list and #list > 0 then
		return list
	end
	return self._state.categories.all or {}
end

function OD:_current_entry()
	if not self:_ensure_pool() then
		return nil
	end
	local list = self:_active_list()
	if #list == 0 then
		return nil
	end
	if self._state.idx < 1 or self._state.idx > #list then
		self._state.idx = 1
	end
	return self._state.pool[list[self._state.idx]]
end

function OD:_move_selection(step)
	if not self:_ensure_pool() then
		return
	end
	local list = self:_active_list()
	if #list == 0 then
		return
	end
	self._state.idx = ((self._state.idx - 1 + step) % #list) + 1
	local e = self._state.pool[list[self._state.idx]]
	if e then
		self:_hint("Unit: " .. e.path)
	end
end

function OD:NextUnit()
	self:_move_selection(1)
end

function OD:PrevUnit()
	self:_move_selection(-1)
end

function OD:CycleCategory()
	if not self:_ensure_pool() then
		return
	end
	local order = self:_category_list()
	local cur = self._state.category
	local idx = 1
	for i, v in ipairs(order) do
		if v == cur then
			idx = i
			break
		end
	end
	for _ = 1, #order do
		idx = idx % #order + 1
		local cat = order[idx]
		if self._state.categories[cat] and #self._state.categories[cat] > 0 then
			self._state.category = cat
			self._settings.category = cat
			self:Save()
			self._state.idx = 1
			local e = self:_current_entry()
			self:_hint("Category: " .. cat .. (e and (" | " .. e.path) or ""), true)
			return
		end
	end
end

function OD:_controller()
	local pm = managers and managers.player
	local pu = pm and pm:player_unit()
	if alive(pu) and pu.base and pu:base() and pu:base().controller then
		return pu:base():controller()
	end
	return nil
end

function OD:_get_player_attention_handler()
	local pm = managers and managers.player
	local pu = pm and pm:player_unit()
	if not pu or not pu:alive() then
		return nil
	end
	local mov = pu.movement and pu:movement()
	if mov and mov.attention_handler then
		return mov:attention_handler()
	end
	return nil
end

function OD:_enable_ghost()
	if self._state.ghost_active then
		return
	end
	local handler = self:_get_player_attention_handler()
	if not handler then
		return
	end
	local backup_data = handler._attention_data
	if backup_data then
		self._state.ghost_backup = {}
		for k, v in pairs(backup_data) do
			self._state.ghost_backup[k] = v
		end
	end
	if handler._registered and handler._unregister then
		handler:_unregister()
	end
	handler._attention_data = nil
	self._state.ghost_active = true
end

function OD:_disable_ghost()
	if not self._state.ghost_active then
		return
	end
	local handler = self:_get_player_attention_handler()
	if handler then
		local backup = self._state.ghost_backup
		if backup and next(backup) then
			handler._attention_data = backup
			if not handler._registered and handler._register then
				handler:_register()
			end
		end
	end
	self._state.ghost_backup = nil
	self._state.ghost_active = false
end

function OD:_ensure_freecam()
	if self._state.cam and self._state.vp then
		return true
	end
	if not managers or not managers.viewport then
		return false
	end
	local cam = World:create_camera()
	cam:set_near_range(3)
	cam:set_far_range(250000)
	cam:set_fov(75)
	local prio = CoreManagerBase and CoreManagerBase.PRIO_FREEFLIGHT or nil
	local vp = managers.viewport:new_vp(0, 0, 1, 1, "overlord_freecam", prio)
	vp:set_camera(cam)
	vp:set_active(false)
	self._state.cam = cam
	self._state.vp = vp
	return true
end

function OD:_sync_freecam_to_view()
	if not self._state.cam then
		return
	end
	local src = nil
	if managers and managers.viewport and managers.viewport.first_active_viewport then
		local vp = managers.viewport:first_active_viewport()
		src = vp and vp:camera()
	end
	if not src then
		local pm = managers and managers.player
		local pu = pm and pm:player_unit()
		if alive(pu) and pu.camera and pu:camera() and pu:camera().camera_unit then
			src = pu:camera():camera_unit()
		end
	end
	if src then
		self._state.cam:set_position(src:position())
		self._state.cam:set_rotation(src:rotation())
	end
	local rot = self._state.cam:rotation()
	self._state.cam_pos = self._state.cam:position()
	self._state.cam_rot = rot
	self._state.yaw = rot:yaw()
	self._state.pitch = rot:pitch()
end

function OD:_update_freecam(t, dt)
	if not self._state.cam then
		return
	end
	dt = dt or 0
	local ctrl = self:_controller()
	local look = ctrl and ctrl.get_input_axis and ctrl:get_input_axis("look") or Vector3()
	local yaw = (self._state.yaw or 0) - look.x * self._settings.turn_speed
	local pitch = (self._state.pitch or 0) + look.y * self._settings.turn_speed
	pitch = math.clamp(pitch, -self._settings.max_pitch, self._settings.max_pitch)
	local rot = Rotation(yaw, pitch, 0)
	local move = ctrl and ctrl.get_input_axis and ctrl:get_input_axis("move") or Vector3()
	local kb = Input and Input:keyboard() or nil
	local up = 0
	if kb then
		if kb:down(Idstring("space")) then
			up = up + 1
		end
		if kb:down(Idstring("left ctrl")) or kb:down(Idstring("right ctrl")) then
			up = up - 1
		end
	end
	local speed = self._settings.move_speed
	if kb then
		if kb:down(Idstring("left shift")) or kb:down(Idstring("right shift")) then
			speed = speed * self._settings.fast_mult
		end
		if kb:down(Idstring("left alt")) then
			speed = speed * self._settings.slow_mult
		end
	end
	local dir = rot:y() * move.y + rot:x() * move.x + Vector3(0, 0, 1) * up
	local pos = (self._state.cam_pos or self._state.cam:position()) + dir * speed * dt
	self._state.cam_pos = pos
	self._state.cam_rot = rot
	self._state.yaw = yaw
	self._state.pitch = pitch
	self._state.cam:set_position(pos)
	self._state.cam:set_rotation(rot)
end

function OD:_ensure_crosshair()
	if self._state.ui.ws then
		return true
	end
	if not Overlay or not Overlay.gui then
		return false
	end
	local ws = Overlay:gui():create_screen_workspace()
	if not ws then
		return false
	end
	if TimerManager and TimerManager.main then
		ws:set_timer(TimerManager:main())
	end
	local panel = ws:panel()
	local h = panel:rect({ w = 1, h = 1, color = Color.white, layer = 1000000 })
	local v = panel:rect({ w = 1, h = 1, color = Color.white, layer = 1000000 })
	self._state.ui = {
		ws = ws,
		panel = panel,
		h = h,
		v = v,
		size = self._settings.crosshair_size,
		visible = false
	}
	ws:hide()
	return true
end

function OD:_layout_crosshair()
	local ui = self._state.ui
	if not ui or not ui.ws then
		return
	end
	local res = RenderSettings and RenderSettings.resolution
	if not res then
		return
	end
	local size = self._settings.crosshair_size
	local thick = 2
	ui.h:set_size(size * 2 + 1, thick)
	ui.v:set_size(thick, size * 2 + 1)
	ui.h:set_center(res.x * 0.5, res.y * 0.5)
	ui.v:set_center(res.x * 0.5, res.y * 0.5)
end

function OD:_set_crosshair(visible)
	if not self._settings.crosshair then
		visible = false
	end
	if not visible then
		if self._state.ui.ws then
			self._state.ui.ws:hide()
		end
		self._state.ui.visible = false
		return
	end
	if not self:_ensure_crosshair() then
		return
	end
	self:_layout_crosshair()
	self._state.ui.ws:show()
	self._state.ui.visible = true
end

function OD:_update_crosshair()
	local ui = self._state.ui
	if not ui or not ui.ws or not ui.visible then
		return
	end
	local res = RenderSettings and RenderSettings.resolution
	if not res then
		return
	end
	if not self._state.last_res or self._state.last_res.x ~= res.x or self._state.last_res.y ~= res.y or ui.size ~= self._settings.crosshair_size then
		ui.size = self._settings.crosshair_size
		self._state.last_res = { x = res.x, y = res.y }
		self:_layout_crosshair()
	end
end

function OD:ToggleFreecam()
	if not self._settings.enabled then
		return
	end
	if not self:_ensure_freecam() then
		self:_hint("Freecam unavailable", true)
		return
	end
	if self._state.freecam_on then
		self._state.freecam_on = false
		if self._state.vp then
			self._state.vp:set_active(false)
		end
		self:_set_crosshair(false)
		if self._settings.ghost_mode then
			self:_disable_ghost()
		end
	else
		self._state.freecam_on = true
		self:_sync_freecam_to_view()
		if self._state.vp then
			self._state.vp:set_active(true)
		end
		self:_set_crosshair(true)
		if self._settings.ghost_mode then
			self:_enable_ghost()
		end
	end
end

function OD:_get_camera()
	if self._state.freecam_on and self._state.cam then
		return self._state.cam
	end
	local pm = managers and managers.player
	local pu = pm and pm:player_unit()
	if alive(pu) and pu.camera and pu:camera() and pu:camera().camera_unit then
		return pu:camera():camera_unit()
	end
	return nil
end

function OD:_slotmask()
	if managers and managers.slot and managers.slot.get_mask then
		return managers.slot:get_mask("world_geometry", "statics")
	end
	return nil
end

function OD:_aim_pos_rot()
	local cam = self:_get_camera()
	if not cam then
		return nil
	end
	local from = cam:position()
	local dir = cam:rotation():y()
	local to = from + dir * self._settings.ray_distance
	local mask = self:_slotmask()
	local ray = nil
	if mask then
		ray = World:raycast("ray", from, to, "slot_mask", mask)
	else
		ray = World:raycast("ray", from, to)
	end
	local pos = ray and ray.position or to
	if ray and ray.normal then
		pos = pos + ray.normal * 5
	end
	local rot = Rotation(cam:rotation():yaw(), 0, 0)
	return pos, rot, ray
end

function OD:_nav_project(pos)
	local nav = managers and managers.navigation
	if not nav then
		return pos, nil
	end
	if nav.create_nav_tracker then
		local tracker = nav:create_nav_tracker(pos, true)
		if tracker then
			local p = tracker:field_position()
			local seg = tracker:nav_segment()
			nav:destroy_nav_tracker(tracker)
			return p or pos, seg
		end
	end
	if nav.get_nav_seg_from_pos then
		return pos, nav:get_nav_seg_from_pos(pos, true)
	end
	return pos, nil
end

function OD:_spawn_cooldown_ok()
	local t = self:_now()
	if t < (self._state.last_spawn_t + (self._settings.spawn_cooldown or 0)) then
		return false
	end
	self._state.last_spawn_t = t
	return true
end

function OD:_register_spawn(unit, kind)
	if not alive(unit) then
		return
	end
	local key = unit:key()
	self._state.spawned[key] = {
		unit = unit,
		kind = kind
	}
	self._state.last_spawn_key = key
end

function OD:_prune_spawned()
	local spawned = self._state.spawned
	for k, e in pairs(spawned) do
		local u = e and e.unit
		if not alive(u) then
			spawned[k] = nil
			if self._state.last_spawn_key == k then
				self._state.last_spawn_key = nil
			end
			if self._state.selected_key == k then
				self._state.selected_key = nil
			end
		end
	end
end

function OD:_unit_kind(unit)
	if managers and managers.enemy then
		if managers.enemy.is_enemy and managers.enemy:is_enemy(unit) then
			return "enemy"
		end
		if managers.enemy.is_civilian and managers.enemy:is_civilian(unit) then
			return "civilian"
		end
	end
	return "unknown"
end

function OD:_control_targets()
	self:_prune_spawned()
	local out = {}
	local scope = self._settings.control_scope
	if scope == "last" then
		local k = self._state.last_spawn_key
		local e = k and self._state.spawned[k]
		if e and alive(e.unit) then
			out[1] = e.unit
		end
	elseif scope == "selected" then
		local k = self._state.selected_key
		local e = k and self._state.spawned[k]
		if e and alive(e.unit) then
			out[1] = e.unit
		end
	else
		for _, e in pairs(self._state.spawned) do
			if e and alive(e.unit) then
				out[#out + 1] = e.unit
			end
		end
	end
	return out
end

function OD:_aim_unit()
	local cam = self:_get_camera()
	if not cam then
		return nil
	end
	local from = cam:position()
	local dir = cam:rotation():y()
	local to = from + dir * self._settings.ray_distance
	local mask = managers and managers.slot and managers.slot.get_mask and managers.slot:get_mask("enemies", "civilians", "criminals") or nil
	local ray = nil
	if mask then
		ray = World:raycast("ray", from, to, "slot_mask", mask)
	else
		ray = World:raycast("ray", from, to)
	end
	return ray and ray.unit or nil
end

function OD:_move_objective_for(unit, pos, nav_seg)
	local kind = self:_unit_kind(unit)
	if kind == "enemy" and not self._settings.control_enemies then
		return nil
	end
	if kind == "civilian" and not self._settings.control_civilians then
		return nil
	end
	local use_seg = nav_seg
	if not use_seg then
		local nav = managers and managers.navigation
		if nav and nav.get_nav_seg_from_pos then
			use_seg = nav:get_nav_seg_from_pos(pos, true)
		end
	end
	if not use_seg and unit.movement and unit:movement() and unit:movement().nav_tracker and unit:movement():nav_tracker() then
		use_seg = unit:movement():nav_tracker():nav_segment()
	end
	if kind == "enemy" then
		return self:_build_enemy_objective(pos, use_seg)
	elseif kind == "civilian" then
		return self:_build_civilian_objective(pos, use_seg)
	end
	return nil
end

function OD:SelectUnit()
	local unit = self:_aim_unit()
	if not alive(unit) then
		self:_hint("No unit", true)
		return
	end
	local key = unit:key()
	if not self._state.spawned[key] then
		self:_hint("Not controlled", true)
		return
	end
	self._state.selected_key = key
	self:_hint("Selected: " .. tostring(unit:name()), true)
end

function OD:OrderMove()
	if not self._settings.enabled then
		return
	end
	if not self:_require_host() then
		return
	end
	local pos = nil
	local nav_seg = nil
	local p, r = self:_aim_pos_rot()
	if p then
		pos = p
	end
	if not pos then
		self:_hint("No aim point", true)
		return
	end
	if self._settings.nav_project then
		pos, nav_seg = self:_nav_project(pos)
	else
		local nav = managers and managers.navigation
		if nav and nav.get_nav_seg_from_pos then
			nav_seg = nav:get_nav_seg_from_pos(pos, true)
		end
	end
	local targets = self:_control_targets()
	if #targets == 0 then
		self:_hint("No units", true)
		return
	end
	local n = 0
	for _, unit in ipairs(targets) do
		if alive(unit) then
			local brain = unit.brain and unit:brain() or nil
			if brain and brain.set_objective then
				local obj = self:_move_objective_for(unit, pos, nav_seg)
				if obj then
					brain:set_objective(obj)
					if brain.set_update_enabled_state then
						brain:set_update_enabled_state(true)
					end
					n = n + 1
				end
			end
		end
	end
	self:_hint("Move order: " .. tostring(n), true)
end

function OD:_build_spawn_ai(entry, follow_objective)
	local stance = "ntl"
	local st = managers and managers.groupai and managers.groupai:state()
	if st and st.enemy_weapons_hot and st:enemy_weapons_hot() then
		stance = "cbt"
	end
	local redirects = nil
	if CopActionAct and CopActionAct._act_redirects then
		redirects = entry.kind == "civilian" and CopActionAct._act_redirects.civilian_spawn or CopActionAct._act_redirects.enemy_spawn
	end
	if redirects and redirects[1] and redirects[1] ~= "none" then
		local action = {
			align_sync = true,
			type = "act",
			body_part = 1,
			variant = redirects[1],
			blocks = {
				heavy_hurt = -1,
				hurt = -1,
				action = -1,
				walk = -1
			}
		}
		return {
			init_state = "idle",
			stance = stance,
			objective = {
				type = "act",
				action = action,
				stance = stance,
				followup_objective = follow_objective
			}
		}
	end
	return { init_state = "idle", stance = stance, objective = follow_objective }
end

function OD:_path_data(pos)
	return {
		points = {
			{
				position = mvector3.copy(pos)
			}
		}
	}
end

function OD:_build_enemy_objective(pos, nav_seg)
	local st = managers and managers.groupai and managers.groupai:state()
	if not st or not nav_seg or not st.get_area_from_nav_seg_id then
		return nil
	end
	local area = st:get_area_from_nav_seg_id(nav_seg)
	if not area then
		return nil
	end
	local stance = st.enemy_weapons_hot and st:enemy_weapons_hot() and "hos" or "ntl"
	return {
		type = "defend_area",
		forced = true,
		stance = stance,
		pose = "stand",
		scan = true,
		interrupt_dis = 200,
		interrupt_suppression = true,
		attitude = "engage",
		area = area,
		nav_seg = nav_seg,
		pos = pos,
		path_style = "precise",
		path_data = self:_path_data(pos)
	}
end

function OD:_build_civilian_objective(pos, nav_seg)
	if not nav_seg then
		return nil
	end
	return {
		type = "free",
		forced = true,
		stance = "ntl",
		pose = "stand",
		scan = true,
		nav_seg = nav_seg,
		pos = pos,
		path_style = "precise",
		path_data = self:_path_data(pos)
	}
end

function OD:_team_id_for_unit(unit)
	local levels = tweak_data and tweak_data.levels
	if not levels or not levels.get_default_team_ID then
		return nil
	end
	local ct = unit and unit.base and unit:base() and unit:base().char_tweak and unit:base():char_tweak() or nil
	local access = ct and ct.access
	local team_type = access == "gangster" and "gangster" or "combatant"
	return levels:get_default_team_ID(team_type)
end

function OD:_spawn_entry(entry, pos, rot, nav_seg)
	if not entry or not pos or not rot then
		return nil
	end
	if not CoreUnit or not CoreUnit.safe_spawn_unit then
		return nil
	end
	local unit = CoreUnit.safe_spawn_unit(entry.id, pos, rot)
	if not alive(unit) then
		return nil
	end
	if unit.base and unit:base() and unit:base().hide_and_remove_collisions_for_a_few_frames then
		unit:base():hide_and_remove_collisions_for_a_few_frames()
	end
	local objective = nil
	if entry.kind == "enemy" then
		local use_seg = nav_seg
		if not use_seg and unit.movement and unit:movement() and unit:movement().nav_tracker and unit:movement():nav_tracker() then
			use_seg = unit:movement():nav_tracker():nav_segment()
		end
		objective = self:_build_enemy_objective(pos, use_seg)
	end
	local brain = unit.brain and unit:brain() or nil
	if brain and brain.set_spawn_ai then
		local spawn_ai = self:_build_spawn_ai(entry, objective)
		if spawn_ai then
			brain:set_spawn_ai(spawn_ai)
			if brain.set_update_enabled_state then
				brain:set_update_enabled_state(true)
			end
		end
	end
	local st = managers and managers.groupai and managers.groupai:state()
	if st then
		local team_id = self:_team_id_for_unit(unit) or (tweak_data and tweak_data.levels and tweak_data.levels.get_default_team_ID and tweak_data.levels:get_default_team_ID("combatant") or nil)
		if entry.kind == "civilian" then
			if st.set_char_team and team_id then
				st:set_char_team(unit, team_id)
			end
			if managers.enemy and managers.enemy.register_civilian and not managers.enemy:is_civilian(unit) then
				managers.enemy:register_civilian(unit)
			end
		else
			if self._settings.participate_to_group_ai and st.assign_enemy_to_group_ai and team_id then
				st:assign_enemy_to_group_ai(unit, team_id)
			elseif st.set_char_team and team_id then
				st:set_char_team(unit, team_id)
			end
			if managers.enemy and managers.enemy.register_enemy and not managers.enemy:is_enemy(unit) then
				managers.enemy:register_enemy(unit)
			end
		end
	end
	if objective and brain and brain.set_objective then
		brain:set_objective(objective)
		if brain.set_update_enabled_state then
			brain:set_update_enabled_state(true)
		end
	end
	self:_register_spawn(unit, entry.kind)
	return unit
end

function OD:SpawnAtAim()
	if not self._settings.enabled then
		return
	end
	if not self:_require_host() then
		return
	end
	if not self:_ensure_pool() then
		self:_hint("Pool not ready", true)
		return
	end
	if not self:_spawn_cooldown_ok() then
		return
	end
	local pos, rot = self:_aim_pos_rot()
	if not pos or not rot then
		self:_hint("No aim point", true)
		return
	end
	local nav_seg = nil
	if self._settings.nav_project then
		pos, nav_seg = self:_nav_project(pos)
	else
		local nav = managers and managers.navigation
		if nav and nav.get_nav_seg_from_pos then
			nav_seg = nav:get_nav_seg_from_pos(pos, true)
		end
	end
	local entry = self:_current_entry()
	if not entry then
		self:_hint("No unit selected", true)
		return
	end
	local unit = self:_spawn_entry(entry, pos, rot, nav_seg)
	if unit then
		self:_hint("Spawned: " .. entry.path, true)
	else
		self:_hint("Spawn failed", true)
	end
end

function OD:Update(t, dt)
	if not self._settings.enabled then
		return
	end
	if self._settings.freecam_on_start and not self._state.freecam_on then
		self._settings.freecam_on_start = false
		self:Save()
		self:ToggleFreecam()
	end
	if self._state.freecam_on then
		self:_update_freecam(t, dt)
	end
	self:_update_crosshair()
end

function OD:_ensure_default_keybinds()
	local keybinds = BLT and BLT.Keybinds
	if not keybinds or not keybinds.get_keybind then
		return
	end
	local defaults = {
		{ id = "overlord_toggle_freecam", key = "f6" },
		{ id = "overlord_spawn_unit", key = "mouse3" },
		{ id = "overlord_next_unit", key = "]" },
		{ id = "overlord_prev_unit", key = "[" },
		{ id = "overlord_cycle_category", key = "f7" },
		{ id = "overlord_order_move", key = "g" },
		{ id = "overlord_select_unit", key = "mouse4" }
	}
	for _, d in ipairs(defaults) do
		local kb = keybinds:get_keybind(d.id)
		if kb and kb.HasKey and kb.SetKey and not kb:HasKey() then
			kb:SetKey(d.key)
		end
	end
end

OD:Load()
OD:_ensure_default_keybinds()

Hooks:Add("GameSetupUpdate", "OverlordDirector_Update", function(t, dt)
	if _G.OverlordDirector then
		_G.OverlordDirector:_safe_call("update", _G.OverlordDirector.Update, _G.OverlordDirector, t, dt)
	end
end)

Hooks:Add("LocalizationManagerPostInit", "OverlordDirector_Localization", function(loc)
	if not loc or not loc.add_localized_strings then
		return
	end
	loc:add_localized_strings({
		overlord_menu_name = "Overlord Director",
		overlord_menu_desc = "Freecam director and unit spawner.",
		overlord_opt_enabled = "Enabled",
		overlord_opt_enabled_desc = "Enable or disable the mod.",
		overlord_opt_hints = "Hints",
		overlord_opt_hints_desc = "Show HUD hints.",
		overlord_opt_ghost_mode = "Ghost Mode",
		overlord_opt_ghost_mode_desc = "Make player invisible to AI while freecam is active.",
		overlord_opt_category = "Category",
		overlord_opt_category_desc = "Unit pool category.",
		overlord_opt_nav_project = "Project to navmesh",
		overlord_opt_nav_project_desc = "Snap spawn position to navigation mesh.",
		overlord_opt_group_ai = "Group AI participation",
		overlord_opt_group_ai_desc = "Assign enemies into group AI.",
		overlord_opt_crosshair = "Crosshair",
		overlord_opt_crosshair_desc = "Show crosshair in freecam.",
		overlord_opt_crosshair_size = "Crosshair size",
		overlord_opt_crosshair_size_desc = "Pixel size of the crosshair.",
		overlord_opt_spawn_cooldown = "Spawn cooldown",
		overlord_opt_spawn_cooldown_desc = "Minimum time between spawns.",
		overlord_opt_ray_distance = "Ray distance",
		overlord_opt_ray_distance_desc = "Max distance for aim ray.",
		overlord_opt_control_scope = "Control scope",
		overlord_opt_control_scope_desc = "Which spawned units receive orders.",
		overlord_opt_control_enemies = "Control enemies",
		overlord_opt_control_enemies_desc = "Allow enemy units to receive orders.",
		overlord_opt_control_civilians = "Control civilians",
		overlord_opt_control_civilians_desc = "Allow civilian units to receive orders."
	}, true)
end)

Hooks:Add("MenuManager_Base_SetupModOptionsMenu", "OverlordDirector_SetupMenu", function(menu_manager, nodes)
	if not _G.OverlordDirector or not MenuHelper then
		return
	end
	MenuHelper:NewMenu("overlord_director_options")
end)

Hooks:Add("MenuManager_Base_PopulateModOptionsMenu", "OverlordDirector_PopulateMenu", function(menu_manager, nodes)
	if not _G.OverlordDirector or not MenuHelper then
		return
	end
	local OD = _G.OverlordDirector

	MenuCallbackHandler.overlord_set_enabled = function(this, item)
		OD._settings.enabled = item:value() == "on"
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_hints = function(this, item)
		OD._settings.show_hints = item:value() == "on"
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_ghost_mode = function(this, item)
		OD._settings.ghost_mode = item:value() == "on"
		OD:Save()
		if OD._state.freecam_on then
			if OD._settings.ghost_mode then
				OD:_enable_ghost()
			else
				OD:_disable_ghost()
			end
		end
	end
	MenuCallbackHandler.overlord_set_category = function(this, item)
		local v = tostring(item:value())
		OD._settings.category = v
		OD._state.category = v
		OD:Save()
		OD:_ensure_pool()
		OD._state.idx = 1
	end
	MenuCallbackHandler.overlord_set_nav_project = function(this, item)
		OD._settings.nav_project = item:value() == "on"
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_group_ai = function(this, item)
		OD._settings.participate_to_group_ai = item:value() == "on"
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_crosshair = function(this, item)
		OD._settings.crosshair = item:value() == "on"
		OD:Save()
		if OD._state.freecam_on then
			OD:_set_crosshair(OD._settings.crosshair)
		end
	end
	MenuCallbackHandler.overlord_set_crosshair_size = function(this, item)
		OD._settings.crosshair_size = tonumber(item:value())
		OD:_sanitize()
		OD:Save()
		if OD._state.freecam_on then
			OD:_set_crosshair(true)
		end
	end
	MenuCallbackHandler.overlord_set_spawn_cooldown = function(this, item)
		OD._settings.spawn_cooldown = tonumber(item:value())
		OD:_sanitize()
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_ray_distance = function(this, item)
		OD._settings.ray_distance = tonumber(item:value())
		OD:_sanitize()
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_control_scope = function(this, item)
		OD._settings.control_scope = tostring(item:value())
		OD:_sanitize()
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_control_enemies = function(this, item)
		OD._settings.control_enemies = item:value() == "on"
		OD:Save()
	end
	MenuCallbackHandler.overlord_set_control_civilians = function(this, item)
		OD._settings.control_civilians = item:value() == "on"
		OD:Save()
	end

	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_enabled",
		title = "overlord_opt_enabled",
		desc = "overlord_opt_enabled_desc",
		callback = "overlord_set_enabled",
		value = OD._settings.enabled,
		priority = 100
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_hints",
		title = "overlord_opt_hints",
		desc = "overlord_opt_hints_desc",
		callback = "overlord_set_hints",
		value = OD._settings.show_hints,
		priority = 95
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_ghost_mode",
		title = "overlord_opt_ghost_mode",
		desc = "overlord_opt_ghost_mode_desc",
		callback = "overlord_set_ghost_mode",
		value = OD._settings.ghost_mode,
		priority = 93
	})
	MenuHelper:AddMultipleChoice({
		menu_id = "overlord_director_options",
		id = "overlord_category",
		title = "overlord_opt_category",
		desc = "overlord_opt_category_desc",
		callback = "overlord_set_category",
		items = { "All", "Enemy", "Civilian", "Stealth", "Loud" },
		item_values = { "all", "enemy", "civilian", "stealth", "loud" },
		localized_items = false,
		value = OD._settings.category or "all",
		priority = 90
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_nav_project",
		title = "overlord_opt_nav_project",
		desc = "overlord_opt_nav_project_desc",
		callback = "overlord_set_nav_project",
		value = OD._settings.nav_project,
		priority = 80
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_group_ai",
		title = "overlord_opt_group_ai",
		desc = "overlord_opt_group_ai_desc",
		callback = "overlord_set_group_ai",
		value = OD._settings.participate_to_group_ai,
		priority = 75
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_crosshair",
		title = "overlord_opt_crosshair",
		desc = "overlord_opt_crosshair_desc",
		callback = "overlord_set_crosshair",
		value = OD._settings.crosshair,
		priority = 70
	})
	MenuHelper:AddSlider({
		menu_id = "overlord_director_options",
		id = "overlord_crosshair_size",
		title = "overlord_opt_crosshair_size",
		desc = "overlord_opt_crosshair_size_desc",
		callback = "overlord_set_crosshair_size",
		value = OD._settings.crosshair_size,
		min = 2,
		max = 30,
		step = 1,
		show_value = true,
		priority = 69
	})
	MenuHelper:AddSlider({
		menu_id = "overlord_director_options",
		id = "overlord_spawn_cooldown",
		title = "overlord_opt_spawn_cooldown",
		desc = "overlord_opt_spawn_cooldown_desc",
		callback = "overlord_set_spawn_cooldown",
		value = OD._settings.spawn_cooldown,
		min = 0,
		max = 1,
		step = 0.02,
		show_value = true,
		display_precision = 2,
		priority = 60
	})
	MenuHelper:AddSlider({
		menu_id = "overlord_director_options",
		id = "overlord_ray_distance",
		title = "overlord_opt_ray_distance",
		desc = "overlord_opt_ray_distance_desc",
		callback = "overlord_set_ray_distance",
		value = OD._settings.ray_distance,
		min = 1000,
		max = 50000,
		step = 500,
		show_value = true,
		priority = 55
	})
	MenuHelper:AddMultipleChoice({
		menu_id = "overlord_director_options",
		id = "overlord_control_scope",
		title = "overlord_opt_control_scope",
		desc = "overlord_opt_control_scope_desc",
		callback = "overlord_set_control_scope",
		items = { "All", "Last Spawned", "Selected" },
		item_values = { "all", "last", "selected" },
		localized_items = false,
		value = OD._settings.control_scope or "all",
		priority = 50
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_control_enemies",
		title = "overlord_opt_control_enemies",
		desc = "overlord_opt_control_enemies_desc",
		callback = "overlord_set_control_enemies",
		value = OD._settings.control_enemies,
		priority = 45
	})
	MenuHelper:AddToggle({
		menu_id = "overlord_director_options",
		id = "overlord_control_civilians",
		title = "overlord_opt_control_civilians",
		desc = "overlord_opt_control_civilians_desc",
		callback = "overlord_set_control_civilians",
		value = OD._settings.control_civilians,
		priority = 44
	})
end)

Hooks:Add("MenuManager_Base_BuildModOptionsMenu", "OverlordDirector_BuildMenu", function(menu_manager, nodes)
	if not _G.OverlordDirector or not MenuHelper then
		return
	end
	nodes["overlord_director_options"] = MenuHelper:BuildMenu("overlord_director_options")
	local parent = nodes and nodes["blt_options"]
	if parent and parent._items then
		local btn = MenuHelper:AddMenuItem(parent, "overlord_director_options", "overlord_menu_name", "overlord_menu_desc")
		if btn and btn._parameters then
			btn._parameters.priority = nil
		end
	end
end)
