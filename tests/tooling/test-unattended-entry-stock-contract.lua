-- Optional source integration: the direct route through the game's real
-- state_main_menu.lua and multiplayer_session_manager.lua, and the real
-- settings the checks read. Engine and managers are stubs.
--   luajit test-unattended-entry-stock-contract.lua <unattended_entry.lua> <game source>
local Entry = dofile(assert(arg[1]))
local root = assert(arg[2] or os.getenv("DARKTIDE_GAME_SOURCE"), "game source tree")
local real = {
    ["scripts/game_states/game/state_main_menu"] = true,
    ["scripts/game_states/game/state_title"] = true,
    ["scripts/managers/multiplayer/multiplayer_session_manager"] = true,
    ["scripts/settings/mission/templates/onboarding_mission_templates"] = true,
    ["scripts/settings/game_mode/game_mode_settings_shooting_range"] = true,
    ["scripts/settings/player/player_progression_unlocks"] = true,
}
local loaded = {}
local function anything()
    return setmetatable({}, {__index = function(t, k) local v = anything(); rawset(t, k, v); return v end,
        __call = function() return anything() end})
end
local function load_game(name)
    if loaded[name] then return loaded[name] end
    if not real[name] then loaded[name] = anything(); return loaded[name] end
    local file = assert(io.open(root .. "/" .. name .. ".lua", "rb"), name)
    local text = file:read("*all"):gsub("^\239\187\191", ""); file:close()
    loaded[name] = assert(loadstring(text, "@" .. name))()
    return loaded[name]
end
require = load_game
class = function(name) local c = {__class_name = name}; c.__index = c; return c end
implements = function() end
settings = function(_, values) return values end
callback = function() return function() end end
table.enum = function(...) local t = {}; for _, v in ipairs({...}) do t[v] = v end; return t end
GameParameters = {prod_like_backend = true}
IS_XBS, IS_GDK, IS_PLAYSTATION = false, false, false
Log = {info = function() end, error = print, warning = print}
loaded["scripts/settings/mission/mission_templates"] =
    load_game("scripts/settings/mission/templates/onboarding_mission_templates")
loaded["scripts/settings/game_mode/game_mode_settings"] = {
    shooting_range = load_game("scripts/settings/game_mode/game_mode_settings_shooting_range")}
loaded["scripts/game_states/game/state_loading"] = "StateLoading"

local log = {}
local mod = {info = function(_, format, ...) log[#log + 1] = string.format(format, ...) end}
function mod:hook(object, method, handler)
    local original = assert(object[method], method)
    object[method] = function(...) return handler(original, ...) end
end
function mod:hook_safe(object, method, handler)
    local original = assert(object[method], method)
    object[method] = function(...) local a, b = original(...); handler(...); return a, b end
end
local content = "enter_direct\narmed_utc=1000"
Mods = {lua = {os = {time = function() return 1000 end}, io = {open = function(_, mode)
    return {read = function() return content end, write = function(_, v) content = v end, close = function() end}
end}}}
local presentation = {psykhanium = {stage = "idle"}}
Entry.install(mod, presentation, {armed = true})
local state = presentation.psykhanium
assert(state.stage == "wait_main_menu", log[#log])

local StateMainMenu = load_game("scripts/game_states/game/state_main_menu")
local SessionManager = load_game("scripts/managers/multiplayer/multiplayer_session_manager")
local function world(level, fail)
    log = {}
    state.stage, state.route = "wait_main_menu", "direct"
    local mechanism, joined = nil, 0
    local profile = {character_id = "a", current_level = level}
    Managers = {
        ui = {view_active = function() return false end, handle_view_hotkeys = function() end},
        account = {leaving_game = function() return false end},
        event = {unregister = function() end, trigger = function() end},
        error = {wanted_transition = function() end},
        player = {local_player = function() return {profile = function() return profile end} end},
        narrative = {STORIES = {onboarding = "onboarding"}, is_chapter_complete = function() return true end,
            current_chapter = function() return nil end},
        party_immaterium = {game_session_in_progress = function() return false end,
            consume_matched_hub_server_session_id = function() joined = joined + 1 end},
        data_service = {social = {is_in_matchmaking = function() return false end}},
        mechanism = {
            change_mechanism = function(_, name, context)
                mechanism = {name = name, mission = context.mission_name}
                if fail then error("mechanism broke") end
            end,
            wanted_transition = function() return "StateLoading", {mission_name = mechanism.mission} end,
            mechanism_name = function() return mechanism and mechanism.name end,
            leave_mechanism = function() mechanism = nil end,
        },
    }
    Managers.multiplayer_session = setmetatable({}, SessionManager)
    local nothing = function() end
    local menu = setmetatable({_selected_profile = profile, _events_registered = true,
        _creation_context = {network_receive_function = nothing, network_transmit_function = nothing}}, StateMainMenu)
    DevParameters = {}
    assert(menu:update(0, 0) == nil)
    menu:_start_game_or_onboarding()
    local next_state, context = menu:update(0, 0)
    return next_state, context, mechanism, joined
end
-- `anything()` cannot stand in for the session boots; the manager needs only delete().
for _, path in ipairs({"scripts/multiplayer/singleplayer_session_boot",
        "scripts/multiplayer/party_immaterium_hub_session_boot"}) do
    local boot = load_game(path)
    rawset(boot, "new", function() return {delete = function() end} end)
end
local next_state, context, mechanism, joined = world(30)
assert(next_state == "StateLoading" and context.mission_name == Entry.MISSION, tostring(log[#log]))
assert(mechanism.name == "onboarding" and mechanism.mission == Entry.MISSION and joined == 0)
assert(state.stage == "wait_shooting_range" and state.route == "direct")
next_state, context, mechanism, joined = world(1)
assert(next_state == "StateLoading" and context.mission_name == nil and joined == 1 and not mechanism)
assert(state.stage == "wait_for_hub" and log[1]:find("fallback=hub reason=level", 1, true))
next_state, context, mechanism, joined = world(30, true)
assert(next_state == "StateLoading" and context.mission_name == nil and joined == 1 and not mechanism)
assert(state.stage == "wait_for_hub" and log[#log]:find("fallback=hub reason=session_failed:", 1, true))
print("unattended_entry_stock_contract=pass direct level_fallback session_error_fallback")
