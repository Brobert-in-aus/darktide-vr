-- One launch request for the shooting range, and what an unattended start may
-- skip on the way there. The request file is read once, while the mod loads,
-- and consumed before anything acts on it: a file written after the start, or
-- left behind by an older run, does nothing. Without a request no game function
-- is hooked here.
--
--   enter         the hub first, then the training ground's own menu
--   enter_direct  from character select straight into the range, along the
--                 route the game itself uses for its locally hosted prologue
--                 missions. Whatever stops that route continues with `enter`.
local Entry = {}

Entry.FLAG = "./../mods/darktidevr/darktidevr_enter_psykhanium.flag"
Entry.MISSION = "tg_shooting_range"
-- A launcher that rebuilds the shader cache takes many minutes; a request older
-- than this belongs to a start that never happened.
Entry.MAX_AGE = 1800
-- Steam, launcher and login can take longer than five minutes.
Entry.START_SECONDS = 1200
-- The first load of the range also reads what the hub would have loaded.
Entry.LOAD_SECONDS = 300
-- The title view gets this long to settle before its own continue is called.
Entry.TITLE_SECONDS = 0.25

-- "hub", "direct" or nil, and why a request was ignored.
function Entry.parse(text, now)
    if type(text) ~= "string" then return nil end
    local action = text:match("^%s*([%a_]+)")
    local route = action == "enter" and "hub" or action == "enter_direct" and "direct" or nil
    if not route then return nil end
    local armed = tonumber(text:match("armed_utc=(%d+)"))
    if not armed then
        -- A hand-written `enter` keeps working; the direct route needs its launch.
        if route == "direct" then return nil, "no_launch_time" end
        return route
    end
    if type(now) ~= "number" then return nil, "no_clock" end
    if now - armed > Entry.MAX_AGE or armed - now > 60 then return nil, "stale_request" end
    return route
end

function Entry.take(open, now)
    local file = open(Entry.FLAG, "r")
    if not file then return nil end
    local text = file:read("*all")
    file:close()
    local route, ignored = Entry.parse(text, now)
    if not route and not ignored then return nil end
    -- Never act on a request that could not be consumed: it would fire again.
    local consumed = open(Entry.FLAG, "w")
    if not consumed then return nil, "not_consumed" end
    consumed:write("consumed\n")
    consumed:close()
    return route, ignored
end

-- The first stock condition that keeps this character out of the range now, or
-- nil. The level and chapter are what the training ground's own button checks.
function Entry.direct_blocker(menu)
    local Unlocks = require("scripts/settings/player/player_progression_unlocks")
    local Missions = require("scripts/settings/mission/mission_templates")
    local GameModes = require("scripts/settings/game_mode/game_mode_settings")
    local mission = Missions[Entry.MISSION]
    local mode = mission and GameModes[mission.game_mode_name]
    if not mission or mission.mechanism_name ~= "onboarding" or
            mission.game_mode_name ~= "shooting_range" or not mode or mode.host_singleplay ~= true then
        return "range_not_local"
    end
    local player = Managers.player:local_player(1)
    local profile = player and player:profile()
    local selected = menu._selected_profile
    if not profile or not selected or profile.character_id ~= selected.character_id then
        return "character_not_ready"
    end
    -- Prologue progress is still on its way from the backend.
    if menu._wait_for_selected_profile then return "progress_loading" end
    if type(Unlocks.shooting_range) ~= "number" or type(profile.current_level) ~= "number" or
            profile.current_level < Unlocks.shooting_range then
        return "level"
    end
    local narrative = Managers.narrative
    if not narrative:is_chapter_complete("onboarding", "play_training") then return "play_training" end
    if narrative:current_chapter(narrative.STORIES.onboarding) then return "prologue_unfinished" end
    local session = Managers.multiplayer_session
    if session:is_booting_session() or session:has_session() then return "session_active" end
    if Managers.party_immaterium:game_session_in_progress() then return "session_in_progress" end
    if Managers.data_service.social:is_in_matchmaking() then return "matchmaking" end
end

-- `startup` is the one-shot character start of darktidevr_menu_input.lua.
function Entry.install(mod, presentation, startup)
    local api = {}
    local state = presentation.psykhanium
    startup = startup or {}
    local lua = Mods and Mods.lua
    local read, route, ignored = pcall(function()
        local clock = lua.os and lua.os.time
        return Entry.take(lua.io.open, clock and clock())
    end)
    if not read then route, ignored = nil, "read_failed" end
    if ignored then mod:info("DARKTIDEVR_PSYKHANIUM ignored reason=%s", ignored) end
    api.unattended = route ~= nil or startup.armed == true

    function api.fall_back(reason)
        state.stage, state.route, state.starting = "wait_for_hub", "hub", nil
        state.deadline, state.seconds = nil, Entry.START_SECONDS
        mod:info("DARKTIDEVR_PSYKHANIUM route=direct fallback=hub reason=%s",
            (tostring(reason):gsub("%s+", " ")))
    end

    if route == "hub" then
        state.stage, state.route = "wait_for_hub", "hub"
        state.deadline, state.seconds = nil, Entry.START_SECONDS
        mod:info("DARKTIDEVR_PSYKHANIUM armed source=one_shot_flag")
    elseif route == "direct" then
        state.stage, state.route = "wait_main_menu", "direct"
        state.deadline, state.seconds = nil, Entry.START_SECONDS
        mod:info("DARKTIDEVR_PSYKHANIUM armed source=one_shot_flag route=direct")
        local installed, install_error = pcall(Entry.install_direct, mod, state, api, startup)
        if not installed then api.fall_back("install_failed:" .. tostring(install_error)) end
    end
    if api.unattended then pcall(Entry.install_title, mod) end
    return api
end

function Entry.install_direct(mod, state, api, startup)
    local StateMainMenu = require("scripts/game_states/game/state_main_menu")
    local SessionManager = require("scripts/managers/multiplayer/multiplayer_session_manager")
    for _, method in ipairs({"on_enter", "_start_game_or_onboarding", "_start_onboarding"}) do
        assert(type(StateMainMenu[method]) == "function", "missing " .. method)
    end
    for _, method in ipairs({"start_singleplayer_session", "find_available_session", "clear_session_boot"}) do
        assert(type(SessionManager[method]) == "function", "missing " .. method)
    end
    local menu
    -- Stock calls this once the Start button's character is saved. It then goes
    -- to a prologue mission or to the hub.
    mod:hook(StateMainMenu, "_start_game_or_onboarding", function(func, self, ...)
        if state.stage ~= "wait_main_menu" then return func(self, ...) end
        local checked, reason = pcall(Entry.direct_blocker, self)
        if not checked then reason = "check_failed:" .. tostring(reason) end
        if not reason then
            menu = self
            local started, start_error = pcall(self._start_onboarding, self, Entry.MISSION)
            if started then
                state.stage, state.starting = "wait_shooting_range", true
                state.deadline, state.seconds = nil, Entry.LOAD_SECONDS
                mod:info("DARKTIDEVR_PSYKHANIUM stage=start_range route=direct")
                return
            end
            self._onboarding_mission_name = nil
            reason = "start_failed:" .. tostring(start_error)
        end
        api.fall_back(reason)
        return func(self, ...)
    end)
    -- The menu's update makes this call when the character is synchronised. An
    -- error here would leave the menu closed with nothing behind it.
    mod:hook(SessionManager, "start_singleplayer_session", function(func, self, mission_name, ...)
        if not state.starting or mission_name ~= Entry.MISSION then return func(self, mission_name, ...) end
        state.starting = nil
        local ok, next_state, context = pcall(func, self, mission_name, ...)
        if ok and next_state then return next_state, context end
        if menu then menu._onboarding_mission_name = nil end
        api.fall_back(ok and "no_transition" or "session_failed:" .. tostring(next_state))
        pcall(self.clear_session_boot, self)
        pcall(function()
            if Managers.mechanism:mechanism_name() == "onboarding" then Managers.mechanism:leave_mechanism() end
        end)
        return self:find_available_session()
    end)
    -- Back at character select before the range ran: the load failed. Start the
    -- same character once more, now for the hub.
    mod:hook_safe(StateMainMenu, "on_enter", function()
        if state.stage ~= "wait_shooting_range" or state.route ~= "direct" then return end
        api.fall_back("returned_to_character_select")
        if startup.armed then
            startup.done, startup.owner, startup.ready_since = nil, nil, nil
        end
    end)
end

-- The title screen waits for a key. An unattended start calls the view's own
-- continue once; a login that fails and returns to the title is left alone.
function Entry.install_title(mod)
    local elapsed, done = 0, false
    mod:hook_safe(require("scripts/game_states/game/state_title"), "update", function(self, dt)
        if done or self:state() ~= "idle" then return end
        local ui = Managers.ui
        local view = ui and ui:view_active("title_view") and ui:view_instance("title_view")
        -- Set at the end of the view's own on_enter.
        if not view or not view._continue_input_name or view.closing_view then return end
        if view._continue_triggered then done = true; return end
        elapsed = elapsed + dt
        if elapsed < Entry.TITLE_SECONDS then return end
        done = true
        local ok, continue_error = pcall(view._continue, view, true)
        mod:info("DARKTIDEVR_TITLE continue source=unattended ok=%s%s", tostring(ok),
            ok and "" or " error=" .. tostring(continue_error))
    end)
end

return Entry
