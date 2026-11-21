-- SASL-native host for migrated XTLua scripts
-- Runs all former plugins/xtlua scripts inside SASL's single LuaJIT VM,
-- eliminating the second Lua VM, worker-thread overhead, and cross-plugin dataref bridge.

local frame_period_dr = globalPropertyf("sim/operation/misc/frame_rate_period")
local in_replay_dr = globalPropertyi("sim/time/is_in_replay")
local elapsed_time = 0

local _findDataRef = sasl.findDataRef
local _createDataRef = sasl.createDataRef
local _getDataRef = sasl.getDataRef
local _setDataRef = sasl.setDataRef
local _getDataRefSize = sasl.getDataRefSize

-- Allow SASL to natively create legacy sim/custom/* datarefs (eliminating plugins/xtlua completely)
if sasl.applyDataRefsNameCheck then
	sasl.applyDataRefsNameCheck(false)
end

--------------------------------------------------------------------------------
-- DATAREF WRAPPERS (XTLua API -> SASL C API)
--------------------------------------------------------------------------------

local function dref_array_read(tbl, key)
	local idx = tonumber(key)
	if idx == nil then
		return nil
	end
	return _getDataRef(tbl.dref, idx + 1, nil)
end

local function dref_array_write(tbl, key, value)
	local idx = tonumber(key)
	if idx == nil or value == nil then
		return
	end
	_setDataRef(tbl.dref, value, idx + 1, nil)
end

local dref_array_mt = {
	__index = dref_array_read,
	__newindex = dref_array_write,
}

local function wrap_dref_array(ref, dim)
	local dr = { dref = ref, len = dim }
	setmetatable(dr, dref_array_mt)
	return dr
end

local function wrap_dref_number(ref)
	return {
		__get = function(self)
			return _getDataRef(self.dref) or 0
		end,
		__set = function(self, v)
			if v ~= nil then
				_setDataRef(self.dref, v)
			end
		end,
		dref = ref,
	}
end

local function wrap_dref_indexed(ref, idx)
	local one_based = idx + 1
	return {
		__get = function(self)
			return _getDataRef(self.dref, one_based, nil) or 0
		end,
		__set = function(self, v)
			if v ~= nil then
				_setDataRef(self.dref, v, one_based, nil)
			end
		end,
		dref = ref,
	}
end

local function wrap_dref_string(ref)
	return {
		__get = function(self)
			local s = _getDataRef(self.dref, nil, nil)
			if not s then return "" end
			return (string.gsub(s, "%z.*$", ""))
		end,
		__set = function(self, v)
			_setDataRef(self.dref, tostring(v or ""), nil, nil)
		end,
		dref = ref,
	}
end

local function wrap_dref_array_prop(ref, dim)
	local arr = wrap_dref_array(ref, dim)
	return {
		__get = function()
			return arr
		end,
		__set = function() end,
		dref = ref,
		arr = arr,
	}
end

local function wrap_dref_resolved(ref, dtype, idx)
	if idx ~= nil then
		return wrap_dref_indexed(ref, idx)
	elseif dtype == TYPE_INT_ARRAY or dtype == TYPE_FLOAT_ARRAY then
		return wrap_dref_array_prop(ref, _getDataRefSize(ref))
	elseif dtype == TYPE_STRING then
		return wrap_dref_string(ref)
	else
		return wrap_dref_number(ref)
	end
end

local deferred_props = {}

local function wrap_dref_deferred(name)
	local prop
	local function try_resolve()
		if elapsed_time < prop.next_try then
			return false
		end
		local ref, dtype = _findDataRef(name, TYPE_UNKNOWN, true)
		local idx = nil
		if not ref then
			local base, sidx = string.match(name, "(.+)%[(%d+)%]$")
			if base and sidx then
				ref, dtype = _findDataRef(base, TYPE_UNKNOWN, true)
				idx = tonumber(sidx)
			end
		end
		if not ref then
			prop.next_try = elapsed_time + 2.0
			return false
		end
		prop.dref = ref
		local resolved = wrap_dref_resolved(ref, dtype, idx)
		prop.__get = resolved.__get
		prop.__set = resolved.__set
		prop.arr = resolved.arr
		if prop.pending_val ~= nil then
			local pv = prop.pending_val
			prop.pending_val = nil
			prop:__set(pv)
		end
		return true
	end

	prop = {
		name = name,
		dref = nil,
		next_try = 0,
		pending_val = nil,
		try_resolve = try_resolve,
		__get = function(self)
			if try_resolve() then
				return self:__get()
			end
			return self.pending_val or 0
		end,
		__set = function(self, v)
			if try_resolve() then
				self:__set(v)
			else
				self.pending_val = v
			end
		end,
	}
	deferred_props[#deferred_props + 1] = prop
	return prop
end

local function xtlua_find_dataref(name)
	local ref, dtype = _findDataRef(name, TYPE_UNKNOWN, true)
	local idx = nil
	if not ref then
		local base, sidx = string.match(name, "(.+)%[(%d+)%]$")
		if base and sidx then
			ref, dtype = _findDataRef(base, TYPE_UNKNOWN, true)
			idx = tonumber(sidx)
		end
	end
	if ref then
		return wrap_dref_resolved(ref, dtype, idx)
	end
	return wrap_dref_deferred(name)
end

local function xtlua_create_dataref_raw(name, dtype, _writable, _notifier)
	local ref = _findDataRef(name, TYPE_UNKNOWN, true)
	if ref then
		return ref
	end
	if dtype == "string" then
		ref = _createDataRef(name, TYPE_STRING, false, false, false)
		if ref then _setDataRef(ref, "", nil, nil) end
	else
		ref = _createDataRef(name, TYPE_FLOAT, false, false, false)
		if ref then _setDataRef(ref, 0) end
	end
	return ref or name
end

local function xtlua_wrap_dref_any(ref, dtype)
	if type(ref) == "string" then
		return wrap_dref_deferred(ref)
	end
	if ref == nil then
		return { __get = function() return 0 end, __set = function() end, dref = nil }
	end
	if dtype == "string" then
		return wrap_dref_string(ref)
	else
		return wrap_dref_number(ref)
	end
end

local function xtlua_create_dataref(name, dtype, notifier)
	local ref = xtlua_create_dataref_raw(name, dtype, "yes", notifier)
	if ref == nil then
		return wrap_dref_deferred(name)
	end
	return xtlua_wrap_dref_any(ref, dtype)
end

--------------------------------------------------------------------------------
-- COMMAND WRAPPERS (XTLua API -> SASL C API)
--------------------------------------------------------------------------------

local replaced_handlers = {}
local cmd_start_time = {}

local function xtlua_make_command_obj(in_cmd, in_name)
	return {
		start = function(self)
			if self.cmd == nil and self.name then
				self.cmd = sasl.findCommand(self.name)
			end
			if self.cmd then
				sasl.commandBegin(self.cmd)
			end
		end,
		stop = function(self)
			if self.cmd == nil and self.name then
				self.cmd = sasl.findCommand(self.name)
			end
			if self.cmd then
				sasl.commandEnd(self.cmd)
			end
		end,
		once = function(self)
			if self.cmd == nil and self.name then
				self.cmd = sasl.findCommand(self.name)
			end
			if self.cmd then
				sasl.commandOnce(self.cmd)
			end
		end,
		cmd = in_cmd,
		name = in_name,
	}
end

local function xtlua_find_command(name)
	local c = sasl.findCommand(name)
	return xtlua_make_command_obj(c, name)
end

local function xtlua_create_command_raw(name, desc)
	return sasl.createCommand(name, desc or "")
end

local function xtlua_replace_command_raw(cmd, fn)
	if not cmd then return end
	local already_registered = replaced_handlers[cmd] ~= nil
	replaced_handlers[cmd] = fn
	if not already_registered then
		sasl.registerCommandHandler(cmd, 1, function(phase)
			local duration = 0
			if phase == 0 then
				cmd_start_time[cmd] = elapsed_time
			elseif cmd_start_time[cmd] then
				duration = elapsed_time - cmd_start_time[cmd]
			end
			local handler = replaced_handlers[cmd]
			if handler then
				handler(phase, duration)
			end
			return 0
		end)
	end
end

local function xtlua_create_command(name, desc, handler)
	local c = xtlua_create_command_raw(name, desc)
	xtlua_replace_command_raw(c, handler)
	return xtlua_make_command_obj(c, name)
end

local function xtlua_replace_command(name, func)
	local c = sasl.findCommand(name) or sasl.createCommand(name, "")
	xtlua_replace_command_raw(c, func)
	return xtlua_make_command_obj(c, name)
end

local function xtlua_wrap_command(name, before_fn, after_fn)
	local c = sasl.findCommand(name)
	if not c then
		return xtlua_make_command_obj(nil, name)
	end
	if before_fn then
		local t0 = 0
		sasl.registerCommandHandler(c, 1, function(phase)
			if phase == 0 then t0 = elapsed_time end
			before_fn(phase, phase == 0 and 0 or (elapsed_time - t0))
			return 1
		end)
	end
	if after_fn then
		local t0 = 0
		sasl.registerCommandHandler(c, 0, function(phase)
			if phase == 0 then t0 = elapsed_time end
			after_fn(phase, phase == 0 and 0 or (elapsed_time - t0))
			return 1
		end)
	end
	return xtlua_make_command_obj(c, name)
end

--------------------------------------------------------------------------------
-- TIMER UTILITIES
--------------------------------------------------------------------------------

local timers = {}
local timer_by_fn = {}

local function xtlua_run_timer(func, delay, rep)
	local t = timer_by_fn[func]
	if t == nil then
		t = { fn = func, delay = delay, remaining = delay, rep = rep, active = true }
		timer_by_fn[func] = t
		timers[#timers + 1] = t
	else
		t.delay = delay
		t.remaining = delay
		t.rep = rep
		t.active = true
	end
end

local function xtlua_stop_timer(func)
	local t = timer_by_fn[func]
	if t ~= nil then
		t.active = false
	end
end

local function xtlua_is_timer_scheduled(func)
	local t = timer_by_fn[func]
	return t ~= nil and t.active
end

local function xtlua_run_at_interval(func, interval)
	xtlua_run_timer(func, interval, true)
end

local function xtlua_run_after_time(func, delay)
	xtlua_run_timer(func, delay, false)
end

--------------------------------------------------------------------------------
-- NAMESPACE ISOLATION (matches XTLua semantics)
--------------------------------------------------------------------------------

local function seems_like_prop(v)
	return type(v) == "table" and (v.__get ~= nil or v.__set ~= nil)
end

local function seems_like_object(v)
	return type(v) == "table" and (v.once ~= nil or v.start ~= nil or v.stop ~= nil)
end

local function namespace_write(tbl, key, value)
	local ftable = rawget(tbl, "functions")
	local vtable = rawget(tbl, "values")
	if seems_like_prop(value) then
		ftable[key] = value
		return
	end
	local func = ftable[key]
	if func ~= nil then
		func.__set(func, value)
	else
		if not seems_like_object(value) and type(value) == "table" and getmetatable(value) == nil then
			-- Keep plain tables directly unless they contain props
			local has_prop = false
			for _, vv in pairs(value) do
				if seems_like_prop(vv) then
					has_prop = true
					break
				end
			end
			if has_prop then
				local v = { functions = {}, values = {}, parent = nil }
				for k, vv in pairs(value) do
					if seems_like_prop(vv) then
						v.functions[k] = vv
					else
						v.values[k] = vv
					end
				end
				setmetatable(v, getmetatable(tbl))
				vtable[key] = v
			else
				vtable[key] = value
			end
		else
			vtable[key] = value
		end
	end
end

local function namespace_read(tbl, key)
	local ftable = rawget(tbl, "functions")
	local func = ftable[key]
	if func ~= nil then
		return func.__get(func)
	end
	local vtable = rawget(tbl, "values")
	local var = vtable[key]
	if var ~= nil then
		return var
	end
	local parent = rawget(tbl, "parent")
	if parent ~= nil then
		return parent[key]
	end
	return nil
end

local namespace_mt = {
	__index = namespace_read,
	__newindex = namespace_write,
}

local host_globals = setmetatable({
	SIM_PERIOD = 0,
	IN_REPLAY = 0,
	find_dataref = xtlua_find_dataref,
	create_dataref = xtlua_create_dataref,
	find_command = xtlua_find_command,
	create_command = xtlua_create_command,
	replace_command = xtlua_replace_command,
	wrap_command = xtlua_wrap_command,
	make_command_obj = xtlua_make_command_obj,
	wrap_dref_any = xtlua_wrap_dref_any,
	XLuaCreateDataRef = xtlua_create_dataref_raw,
	XLuaCreateCommand = xtlua_create_command_raw,
	XLuaReplaceCommand = xtlua_replace_command_raw,
	XlLuaReplaceCommand = xtlua_replace_command_raw,
	XLuaGetNumber = function(ref)
		if ref then return _getDataRef(ref) or 0 end
		return 0
	end,
	XLuaSetNumber = function(ref, v)
		if ref and v ~= nil then _setDataRef(ref, v) end
	end,
	run_timer = xtlua_run_timer,
	stop_timer = xtlua_stop_timer,
	is_timer_scheduled = xtlua_is_timer_scheduled,
	run_at_interval = xtlua_run_at_interval,
	run_after_time = xtlua_run_after_time,
}, { __index = _G })

--------------------------------------------------------------------------------
-- SCRIPT LOADING & LIFECYCLE
--------------------------------------------------------------------------------

local base_dir = moduleDirectory .. "/Custom Module/xtlua_scripts/"

local script_list = {
	-- Former init/scripts (loaded first in alphabetical order)
	"init/T154.arm406/T154.arm406.lua",
	"init/T154.btwo/T154.btwo.lua",
	"init/T154.config_i/T154.config_i.lua",
	"init/T154.egpws/T154.egpws.lua",
	"init/T154.ipad/T154.ipad.lua",
	"init/T154.ipad2/T154.ipad2.lua",
	"init/T154.kontur/T154.kontur.lua",
	"init/T154.radio/T154.radio.lua",
	"init/T154.systems/T154.systems.lua",
	"init/T154.tcasCAS67/T154.tcasCAS67.lua",
	"init/T154.ubs/T154.ubs.lua",
	"init/T154.vbe_cm/T154.vbe_cm.lua",
	"init/T154.zmisc/T154.zmisc.lua",
	"init/T154.zmisc2/T154.zmisc2.lua",
	"init/T154.zmisc3/T154.zmisc3.lua",
	"init/T154.zsmooth_lights/T154.zsmooth_lights.lua",
	"init/T154.zwalk/T154.zwalk.lua",
	"init/T154.zzgnd_tech/T154.zzgnd_tech.lua",
	-- Former scripts (worker scripts, now running in SASL LuaJIT)
	"scripts/T154.config/T154.config.lua",
	"scripts/T154.ipad_s/T154.ipad_s.lua",
	"scripts/T154.ipad_s2/T154.ipad_s2.lua",
	"scripts/T154.zwalk/T154.zwalk.lua",
}

local aircraft_load_cbs = {}
local flight_start_cbs = {}
local before_physics_cbs = {}
local after_physics_cbs = {}
local after_physics_phase = {}
local after_physics_acc = {}
local after_physics_cockpit_only = {}
local after_replay_cbs = {}
local aircraft_unload_cbs = {}

-- Cockpit-only visual smoothing scripts (skipped in external view where cockpit bulbs aren't visible)
local cockpit_only_xtlua = {
	["init/T154.zsmooth_lights/T154.zsmooth_lights.lua"] = true,
}

-- Slow, non-animated XTLua scripts staggered using THROTTLE_DIVISOR from perf_scheduler.lua
local slow_xtlua_list = {
	"init/T154.tcasCAS67/T154.tcasCAS67.lua",
	"init/T154.zzgnd_tech/T154.zzgnd_tech.lua",
	"init/T154.arm406/T154.arm406.lua",
	"init/T154.radio/T154.radio.lua",
	"init/T154.egpws/T154.egpws.lua",
	"scripts/T154.ipad_s/T154.ipad_s.lua",
	"scripts/T154.ipad_s2/T154.ipad_s2.lua",
	"scripts/T154.config/T154.config.lua",
	"init/T154.ubs/T154.ubs.lua",
}
local slow_xtlua_index = {}
for i = 1, #slow_xtlua_list do
	slow_xtlua_index[slow_xtlua_list[i]] = i - 1
end
local xt_frame_phase = 0

local function load_xtlua_script(rel_path)
	local full_path = base_dir .. rel_path
	local script_dir = string.match(full_path, "^(.*/)") or base_dir
	local chunk, err = loadfile(full_path)
	if not chunk then
		sasl.logError("xtlua_host: failed to load " .. rel_path .. ": " .. tostring(err))
		return
	end

	local ns = {
		functions = {},
		values = {},
		parent = host_globals,
	}
	ns.values.dofile = function(fname)
		local p = script_dir .. fname
		local sub_chunk, sub_err = loadfile(p)
		if not sub_chunk then
			sasl.logError("xtlua_host: dofile failed for " .. p .. ": " .. tostring(sub_err))
			return nil
		end
		setfenv(sub_chunk, ns)
		return sub_chunk()
	end
	setmetatable(ns, namespace_mt)

	setfenv(chunk, ns)
	local ok, run_err = pcall(chunk)
	if not ok then
		sasl.logError("xtlua_host: runtime error in " .. rel_path .. ": " .. tostring(run_err))
		return
	end

	local v = ns.values
	if type(v.aircraft_load) == "function" then aircraft_load_cbs[#aircraft_load_cbs + 1] = v.aircraft_load end
	if type(v.flight_start) == "function" then flight_start_cbs[#flight_start_cbs + 1] = v.flight_start end
	if type(v.before_physics) == "function" then before_physics_cbs[#before_physics_cbs + 1] = v.before_physics end
	if type(v.after_physics) == "function" then
		local idx = #after_physics_cbs + 1
		after_physics_cbs[idx] = v.after_physics
		after_physics_phase[idx] = slow_xtlua_index[rel_path] or -1
		after_physics_acc[idx] = 0
		after_physics_cockpit_only[idx] = cockpit_only_xtlua[rel_path] or false
	end
	if type(v.after_replay) == "function" then after_replay_cbs[#after_replay_cbs + 1] = v.after_replay end
	if type(v.aircraft_unload) == "function" then aircraft_unload_cbs[#aircraft_unload_cbs + 1] = v.aircraft_unload end
end

for i = 1, #script_list do
	load_xtlua_script(script_list[i])
end
sasl.logInfo("xtlua_host: loaded " .. #script_list .. " migrated XTLua scripts into SASL LuaJIT")

for i = 1, #aircraft_load_cbs do
	aircraft_load_cbs[i]()
end

local flight_started = false
local function flush_deferred_props()
	for i = 1, #deferred_props do
		local p = deferred_props[i]
		if p.dref == nil then
			p.next_try = 0
			p.try_resolve()
		end
	end
end

local function fire_flight_start()
	flight_started = true
	flush_deferred_props()
	for i = 1, #flight_start_cbs do
		flight_start_cbs[i]()
	end
end

function onAirportLoaded()
	fire_flight_start()
end

function update()
	local dt = get(frame_period_dr) or 0
	elapsed_time = elapsed_time + dt
	host_globals.SIM_PERIOD = dt
	local replay = get(in_replay_dr) or 0
	host_globals.IN_REPLAY = replay

	if not flight_started then
		fire_flight_start()
	end

	-- Tick active timers
	for i = 1, #timers do
		local t = timers[i]
		if t.active then
			t.remaining = t.remaining - dt
			if t.remaining <= 0 then
				if t.rep then
					t.remaining = t.delay
				else
					t.active = false
				end
				t.fn()
			end
		end
	end

	for i = 1, #before_physics_cbs do
		before_physics_cbs[i]()
	end

	if replay == 0 then
		local div = _G.TU154_THROTTLE_DIVISOR or 3
		if div > 1 then
			xt_frame_phase = (xt_frame_phase + 1) % div
		end
		local is_ext = _G.tu154_is_external_view == true
		for i = 1, #after_physics_cbs do
			if not (is_ext and after_physics_cockpit_only[i]) then
				local slot = after_physics_phase[i]
				if slot < 0 or div <= 1 then
					after_physics_cbs[i]()
				else
					local acc = after_physics_acc[i] + dt
					if xt_frame_phase == (slot % div) then
						after_physics_acc[i] = 0
						host_globals.SIM_PERIOD = acc
						after_physics_cbs[i]()
						host_globals.SIM_PERIOD = dt
					else
						after_physics_acc[i] = acc
					end
				end
			end
		end
	else
		for i = 1, #after_replay_cbs do
			after_replay_cbs[i]()
		end
	end
end

function onModuleDone()
	for i = 1, #aircraft_unload_cbs do
		aircraft_unload_cbs[i]()
	end
end
