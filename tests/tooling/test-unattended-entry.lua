-- The one-shot range request: when it may act, the stock checks in front of
-- the direct route, and the way back to the hub from every failure.
local Entry = dofile(assert(arg[1]))
local NOW = 1800000000

-- What counts as a request.
for _, case in ipairs({
    {"enter\nlaunch_id=1\narmed_utc=" .. NOW - 60, "hub"},
    {"enter_direct\r\nlaunch_id=1\r\narmed_utc=" .. NOW - 60, "direct"},
    {"enter", "hub"}, {"enter_direct", nil, "no_launch_time"},
    {"enter_direct\narmed_utc=" .. NOW - Entry.MAX_AGE - 1, nil, "stale_request"},
    {"enter\narmed_utc=" .. NOW - Entry.MAX_AGE - 1, nil, "stale_request"},
    {"enter_direct\narmed_utc=" .. NOW + 3600, nil, "stale_request"},
    {"disabled\narmed_utc=" .. NOW, nil}, {"consumed\n", nil}, {"", nil}, {"enter_other", nil},
}) do
    local route, ignored = Entry.parse(case[1], NOW)
    assert(route == case[2] and ignored == case[3], case[1])
end
assert(select(2, Entry.parse("enter_direct\narmed_utc=" .. NOW, nil)) == "no_clock")
assert(Entry.parse(nil, NOW) == nil)

local file, writable, log, classes, game, state, startup, presentation, ui
package.preload = setmetatable({}, {__index = function(_, name)
    if game and game.modules[name] then return function() return game.modules[name] end end
end})
local function hooked(object, method, handler, safe)
    local original = assert(object[method], method)
    object[method] = function(...)
        if safe then
            local results = {original(...)}
            handler(...)
            return unpack(results)
        end
        return handler(original, ...)
    end
    classes.hooks = classes.hooks + 1
end
local mod = {
    info = function(_, format, ...) log[#log + 1] = string.format(format, ...) end,
    hook = function(_, object, method, handler) hooked(object, method, handler) end,
    hook_safe = function(_, object, method, handler) hooked(object, method, handler, true) end,
}
local function logged(text)
    for _, line in ipairs(log) do if line:find(text, 1, true) then return true end end
end

-- A small model of the game's own route (state_main_menu.lua and
-- multiplayer_session_manager.lua); the stock contract test runs the real one.
local function start(text, options)
    options = options or {}
    file, writable, log = text, options.writable ~= false, {}
    classes = {hooks = 0}
    local StateMainMenu = {
        on_enter = function() end,
        _start_game = function(self) self._continue = true end,
        _start_onboarding = function(self, mission)
            self._onboarding_mission_name = mission
            if options.start_error then error("start broke") end
            self:_start_game()
        end,
        _start_game_or_onboarding = function(self) self.stock = (self.stock or 0) + 1; self:_start_game() end,
        update = function(self)
            if not self._continue then return end
            if self._onboarding_mission_name then
                return Managers.multiplayer_session:start_singleplayer_session(self._onboarding_mission_name)
            end
            return Managers.multiplayer_session:find_available_session()
        end,
    }
    StateMainMenu.__index = StateMainMenu
    local Session = {
        start_singleplayer_session = function(self, mission)
            self.boot, self.mechanism = true, "onboarding"
            if options.session_error then error("session broke") end
            if options.no_transition then return nil end
            return "StateLoading", {mission_name = mission}
        end,
        find_available_session = function(self) self.hub = true; return "StateLoading", {} end,
        clear_session_boot = function(self) self.boot = nil end,
        is_booting_session = function(self) return self.boot ~= nil end,
        has_session = function() return false end,
    }
    Session.__index = Session
    local StateTitle = {update = function() return "stock" end, state = function(self) return self.current end}
    StateTitle.__index = StateTitle
    game = {
        level = 30, trained = true, chapter = nil, in_progress = false, matchmaking = false, selected = "a",
        StateMainMenu = StateMainMenu, StateTitle = StateTitle, Session = Session,
        modules = {
            ["scripts/settings/player/player_progression_unlocks"] = {shooting_range = 2},
            ["scripts/settings/mission/mission_templates"] = {tg_shooting_range = {
                mechanism_name = "onboarding", game_mode_name = "shooting_range"}},
            ["scripts/settings/game_mode/game_mode_settings"] = {shooting_range = {host_singleplay = true}},
            ["scripts/game_states/game/state_main_menu"] = StateMainMenu,
            ["scripts/game_states/game/state_title"] = StateTitle,
            ["scripts/managers/multiplayer/multiplayer_session_manager"] = Session,
        },
    }
    for name in pairs(game.modules) do package.loaded[name] = nil end
    for name, value in pairs(options.modules or {}) do game.modules[name] = value end
    local session = setmetatable({}, Session)
    ui = {active = true, view_active = function(self) return self.active end,
        view_instance = function(self) return self.view end}
    Managers = {
        player = {local_player = function() return {profile = function()
            return {character_id = "a", current_level = game.level}
        end} end},
        narrative = {STORIES = {onboarding = "onboarding"},
            is_chapter_complete = function(_, story, chapter)
                assert(story == "onboarding" and chapter == "play_training")
                return game.trained
            end,
            current_chapter = function() return game.chapter end},
        multiplayer_session = session,
        party_immaterium = {game_session_in_progress = function() return game.in_progress end},
        data_service = {social = {is_in_matchmaking = function() return game.matchmaking end}},
        mechanism = {mechanism_name = function() return session.mechanism end,
            leave_mechanism = function() session.mechanism = nil end},
        ui = ui,
    }
    Mods = {lua = {os = {time = function() return NOW end}, io = {open = function(path, mode)
        assert(path == Entry.FLAG)
        if mode == "r" then
            local content = file
            return content and {read = function() return content end, close = function() end} or nil
        end
        return writable and {write = function(_, value) file = value end, close = function() end} or nil
    end}}}
    state = {stage = "idle", deadline = 0}
    startup = options.startup or {armed = true, done = true}
    presentation = {psykhanium = state}
    return Entry.install(mod, presentation, startup)
end
local function menu()
    return setmetatable({_selected_profile = {character_id = game.selected}}, game.StateMainMenu)
end
local DIRECT = "enter_direct\nlaunch_id=1\narmed_utc=" .. NOW

-- Normal play: no request, or one that must not act, hooks nothing.
for _, text in ipairs({false, "disabled\narmed_utc=" .. NOW, "consumed\n", "enter_direct",
        "enter_direct\narmed_utc=" .. NOW - 86400}) do
    local api = start(text or nil, {startup = {}})
    assert(classes.hooks == 0 and state.stage == "idle" and api.unattended == false)
end
start("enter_direct\narmed_utc=" .. NOW - 86400, {startup = {}})
assert(file == "consumed\n" and logged("ignored reason=stale_request"))
start(DIRECT, {startup = {}, writable = false})
assert(classes.hooks == 0 and state.stage == "idle" and logged("ignored reason=not_consumed"))

-- The hub request is what it was: armed, one stage, no direct hooks.
local api = start("enter\narmed_utc=" .. NOW)
assert(state.stage == "wait_for_hub" and state.route == "hub" and state.seconds == 1200 and api.unattended)
assert(file == "consumed\n" and log[1] == "DARKTIDEVR_PSYKHANIUM armed source=one_shot_flag")
assert(classes.hooks == 1, "only the title continue")
-- A hub-only start is unattended too.
assert(start("disabled").unattended == true and state.stage == "idle" and classes.hooks == 1)

-- The direct route.
start(DIRECT)
assert(file == "consumed\n" and state.stage == "wait_main_menu" and state.route == "direct")
assert(logged("armed source=one_shot_flag route=direct"))
local view = menu()
view:on_enter()
assert(state.stage == "wait_main_menu")
view:_start_game_or_onboarding()
assert(not view.stock and state.stage == "wait_shooting_range" and state.seconds == Entry.LOAD_SECONDS)
assert(state.deadline == nil and logged("stage=start_range route=direct"))
local next_state, context = view:update()
assert(next_state == "StateLoading" and context.mission_name == Entry.MISSION and not Managers.multiplayer_session.hub)
-- Consumed: the next Start in the same process is the player's own.
state.stage = "complete"
view = menu(); view:on_enter(); view:_start_game_or_onboarding()
assert(view.stock == 1 and state.stage == "complete" and view:update() and Managers.multiplayer_session.hub)

-- Every stock condition leads to the hub with its reason.
local function expect_hub(reason, view_)
    assert(logged("DARKTIDEVR_PSYKHANIUM route=direct fallback=hub reason=" .. reason), reason)
    for _, line in ipairs(log) do assert(not line:find("blocked", 1, true), "the runner stops at blocked") end
    assert(state.stage == "wait_for_hub" and state.route == "hub" and state.deadline == nil and state.seconds == 1200)
    local target = view_:update()
    assert(target == "StateLoading" and Managers.multiplayer_session.hub, "stuck menu: " .. reason)
end
for reason, change in pairs({
    level = function() game.level = 1 end,
    play_training = function() game.trained = false end,
    prologue_unfinished = function() game.chapter = {} end,
    session_active = function() Managers.multiplayer_session.has_session = function() return true end end,
    session_in_progress = function() game.in_progress = true end,
    matchmaking = function() game.matchmaking = true end,
    character_not_ready = function() game.selected = "b" end,
    ["check_failed:"] = function() Managers.narrative = nil end,
}) do
    start(DIRECT); change()
    view = menu(); view:_start_game_or_onboarding()
    assert(view.stock == 1)
    expect_hub(reason, view)
end
start(DIRECT)
view = menu(); view._wait_for_selected_profile = true
view:_start_game_or_onboarding(); expect_hub("progress_loading", view)
start(DIRECT, {modules = {["scripts/settings/game_mode/game_mode_settings"] = {shooting_range = {}}}})
view = menu(); view:_start_game_or_onboarding(); expect_hub("range_not_local", view)
-- Errors on the way.
start(DIRECT, {start_error = true})
view = menu(); view:_start_game_or_onboarding()
assert(view.stock == 1 and view._onboarding_mission_name == nil)
expect_hub("start_failed:", view)
for reason, option in pairs({["session_failed:"] = "session_error", no_transition = "no_transition"}) do
    start(DIRECT, {[option] = true})
    view = menu(); view:_start_game_or_onboarding()
    local target = view:update()
    local session = Managers.multiplayer_session
    assert(target == "StateLoading" and session.hub and not session.boot and not session.mechanism)
    expect_hub(reason, view)
end
-- Another prologue mission is not this route's business.
start(DIRECT)
state.starting = true
assert(select(2, Managers.multiplayer_session:start_singleplayer_session("om_hub_01")).mission_name == "om_hub_01")
assert(state.starting == true)
-- A renamed game method: the hub route takes over at once.
start(DIRECT, {modules = {["scripts/game_states/game/state_main_menu"] = {}}})
assert(state.stage == "wait_for_hub" and logged("fallback=hub reason=install_failed:"))
-- The range load failed and the game came back: one more start, for the hub.
start(DIRECT)
startup.owner, startup.ready_since = {}, 5
view = menu(); view:_start_game_or_onboarding(); view:update()
view = menu(); view:on_enter()
assert(startup.armed and not startup.done and not startup.owner and not startup.ready_since)
view:_start_game_or_onboarding(); expect_hub("returned_to_character_select", view)
startup.done = true
menu():on_enter()
assert(startup.done, "the second start must not repeat")
-- Somebody who started the character by hand does so again.
start(DIRECT, {startup = {}})
view = menu(); view:_start_game_or_onboarding(); menu():on_enter()
assert(state.stage == "wait_for_hub" and not startup.armed and startup.done == nil)

-- The title's own continue, once, only when the view is ready and idle.
start(DIRECT)
local title, presses = setmetatable({current = "idle"}, game.StateTitle), 0
assert(title:update(1) == "stock" and presses == 0)
ui.view = {_continue = function(self, silent) assert(silent == true); presses = presses + 1; self._continue_triggered = true end}
title:update(1); assert(presses == 0, "the view has not entered")
ui.view._continue_input_name = "title_screen_start"
title.current = "signing_in"; title:update(1); assert(presses == 0)
title.current = "idle"; title:update(0.1); assert(presses == 0)
title:update(0.2); assert(presses == 1 and logged("DARKTIDEVR_TITLE continue source=unattended ok=true"))
ui.view._continue_triggered = false
title:update(1); assert(presses == 1, "a failed login must not loop")
start(DIRECT)
title = setmetatable({current = "idle"}, game.StateTitle)
ui.view = {_continue_input_name = "x", _continue_triggered = true, _continue = function() error("pressed twice") end}
title:update(1); assert(not logged("DARKTIDEVR_TITLE"))
print("unattended_entry=pass request normal_play hub direct checks fallback title")
