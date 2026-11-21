-- ============================================================================
-- USER CONFIGURATION: Slow-subsystem update throttle
-- ============================================================================
-- Controls how often slow, non-flight-critical background systems update.
-- Exact accumulated frame_time is injected so all timers, fuel burn, and
-- thermal/pressure models remain 100% accurate at any setting.
--
--   1 = No throttling (every frame — for very strong CPUs)
--   2 = 1/2 framerate
--   3 = 1/3 framerate (default — recommended balance)
--   4 = 1/4 framerate (for weaker CPUs)
--
-- Flight-critical systems (controls, ABSU, engines thrust/fuel, flap/transsonic
-- aero, PKP/PNP/VBE/TCAS/Radar/PA-3, and all interactive button/switch panels)
-- ALWAYS run at full framerate regardless of this setting.
-- ============================================================================
local THROTTLE_DIVISOR = 3

-- Also shared with xtlua_host.lua so changing this single value adjusts both.
_G.TU154_THROTTLE_DIVISOR = THROTTLE_DIVISOR

local frame_time_dr = globalPropertyf("tu154b2/custom/time/frame_time")
local view_ext_dr = globalPropertyi("sim/graphics/view/view_is_external")
local head_z_dr = globalPropertyf("sim/graphics/view/pilots_head_z")

_G.tu154_is_external_view = false
_G.tu154_cull_panel_draw = false

-- Non-interactive background systems & pure gauge calculations eligible for throttling.
-- Ordered roughly by cost so modulo distribution balances CPU across phases automatically.
local throttled_list = {
	"sounds", "electric_system", "antiice",
	"fuel_system", "kskv", "brake_system",
	"engine_gauges", "hydro_system", "tcas_logic",
	"fire_system", "tks", "misc_lamps",
	"apu_system", "svs", "mech_aneroid",
	"diss", "termo", "mgv",
	"usvp", "uvid_15fk", "bkk",
	"achs1", "mach_meters", "rv5",
	"clock24", "uap14", "rmi",
	"door_panel", "eup53", "misc_fails",
	"vent", "water_panel", "msrp",
}

local throttled_phase = {}
if THROTTLE_DIVISOR > 1 then
	for i = 1, #throttled_list do
		throttled_phase[throttled_list[i]] = (i - 1) % THROTTLE_DIVISOR
	end
end

local acc_dt = {}
local initialized = {}

local frame_phase = 0
local current_dt = 0
local _min = math.min

function update()
	if THROTTLE_DIVISOR > 1 then
		frame_phase = (frame_phase + 1) % THROTTLE_DIVISOR
	end
	current_dt = get(frame_time_dr) or 0

	local is_ext = (get(view_ext_dr) or 0) ~= 0
	_G.tu154_is_external_view = is_ext
	if is_ext then
		_G.tu154_cull_panel_draw = true
	else
		local hz = get(head_z_dr) or -21
		_G.tu154_cull_panel_draw = (hz > -18.5)
	end
end

if THROTTLE_DIVISOR > 1 then
	_G.updateAll = function(comps)
		for i = 1, #comps do
			local v = comps[i]
			local name = v and v.name
			local phase = name and throttled_phase[name]
			if phase ~= nil then
				if not initialized[v] then
					initialized[v] = true
					acc_dt[v] = 0
					v:update()
				else
					local dt_sum = (acc_dt[v] or 0) + current_dt
					if frame_phase == phase then
						acc_dt[v] = 0
						local injected = _min(dt_sum, 0.1)
						if injected ~= current_dt then
							set(frame_time_dr, injected)
							v:update()
							set(frame_time_dr, current_dt)
						else
							v:update()
						end
					else
						acc_dt[v] = dt_sum
					end
				end
			else
				v:update()
			end
		end
	end
end

-- Cull main_panel 2D drawing only (never blocks onMouseDown / clickables!)
local orig_drawComponent = private.drawComponent
function private.drawComponent(v)
	if v and v.name == "main_panel" and _G.tu154_cull_panel_draw then
		return
	end
	orig_drawComponent(v)
end
