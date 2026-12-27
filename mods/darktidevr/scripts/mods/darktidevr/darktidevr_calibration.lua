local UIWidget = require("scripts/managers/ui/ui_widget")
local ButtonPassTemplates = require("scripts/ui/pass_templates/button_pass_templates")
local UISoundEvents = require("scripts/settings/ui/ui_sound_events")
local Breeds = require("scripts/settings/breed/breeds")

-- Game 1.13 moved a character's height from profile.personal.character_height
-- to profile.character_height (profile_utils, player_height). With only the
-- old place read, every guard below took its "unavailable" exit and the
-- calibrated height silently stopped reaching the character. The new place is
-- read first and both are written, so a profile of either shape is right.
local function profile_height(profile)
    local height = profile.character_height
    if height == nil and profile.personal then
        height = profile.personal.character_height
    end
    return tonumber(height)
end
local function set_profile_height(profile, height)
    profile.character_height = height
    if profile.personal then profile.personal.character_height = height end
end
local calibration = {}
calibration.profile_height = profile_height

function calibration.install(mod, controller_state, get_head_pose,
        refresh_controller_state, request_recenter)
    if mod.darktidevr_calibration then
        return mod.darktidevr_calibration
    end

    local runtime = {
        controller_state = controller_state,
        get_head_pose = get_head_pose,
        refresh_controller_state = refresh_controller_state,
        -- Asks the viewer to recentre; true when it could be asked. The new
        -- reference shows as a new generation in the samples.
        request_recenter = request_recenter,
        mode = nil,
        stage = "choose_mode",
        samples = {},
        result = mod:get("vr_calibration_v1"),
    }
    mod.darktidevr_calibration = runtime

    -- Match the official barber flow: persist an in-range height through the
    -- ProfilesService, then update the live profile only after the backend
    -- accepts it. Calibration never writes an out-of-range value. Any residual
    -- beyond the stock slider remains a local visual presentation correction.
    function runtime:apply_official_character_height(result)
        if not result or result.seated or
                not tonumber(result.floor_eye_height) then
            return false, "standing_height_unavailable"
        end
        local player = Managers.player and Managers.player:local_player(1)
        local profile = player and player:profile()
        local service = Managers.data_service and
            Managers.data_service.profiles
        local character_id = player and player:character_id()
        if not profile or not service or not character_id then
            result.profile_height_status = "service_unavailable"
            return false, result.profile_height_status
        end
        local archetype = profile.archetype
        local breed = archetype and Breeds[archetype.breed]
        local height_range = breed and breed.size_variation_range
        local authored_eye_height = breed and breed.heights and
            tonumber(breed.heights.default)
        if not height_range or not authored_eye_height or
                authored_eye_height <= 0 then
            result.profile_height_status = "breed_height_unavailable"
            return false, result.profile_height_status
        end
        local target_scale = math.max(height_range[1], math.min(
            height_range[2], tonumber(result.floor_eye_height) /
                authored_eye_height))
        target_scale = tonumber(string.format("%.3f", target_scale))
        result.profile_height_previous = profile_height(profile)
        result.profile_height_requested = target_scale
        if result.profile_height_previous and math.abs(
                result.profile_height_previous - target_scale) < 0.0005 then
            result.profile_height_status = "already_current"
            mod:set("vr_calibration_v1", result)
            return true, result.profile_height_status
        end
        result.profile_height_status = "pending"
        mod:set("vr_calibration_v1", result)
        service:set_character_height(character_id, target_scale):next(function()
            set_profile_height(profile, target_scale)
            result.profile_height_status = "accepted"
            mod:set("vr_calibration_v1", result)
            mod:info(
                "DARKTIDEVR_CALIBRATION profile_height accepted previous=%s requested=%.3f archetype=%s",
                tostring(result.profile_height_previous), target_scale,
                tostring(archetype.name or archetype.breed))
        end):catch(function()
            result.profile_height_status = "rejected"
            mod:set("vr_calibration_v1", result)
            mod:warning(
                "DARKTIDEVR_CALIBRATION profile_height rejected requested=%.3f archetype=%s",
                target_scale, tostring(archetype.name or archetype.breed))
        end)
        return true, "pending"
    end

    -- A character created or picked after the calibration keeps the height
    -- its creation slider set, so its stock first-person height and mover
    -- disagree with the calibrated body. Bring it to the calibrated height
    -- when the character-select screen selects it, as saving a calibration
    -- would (same breed range and rounding as apply_official_character_height).
    function runtime:reconcile_selected_profile_height(profile)
        local result = self.result or mod:get("vr_calibration_v1")
        if not result or result.seated or
                not tonumber(result.floor_eye_height) then
            return false, "standing_height_unavailable"
        end
        if not profile or not profile.character_id then
            return false, "profile_unavailable"
        end
        local archetype = profile.archetype
        local breed = archetype and Breeds[archetype.breed]
        local height_range = breed and breed.size_variation_range
        local authored_eye_height = breed and breed.heights and
            tonumber(breed.heights.default)
        if not height_range or not authored_eye_height or
                authored_eye_height <= 0 then
            return false, "breed_height_unavailable"
        end
        local target_scale = math.max(height_range[1], math.min(
            height_range[2], tonumber(result.floor_eye_height) /
                authored_eye_height))
        target_scale = tonumber(string.format("%.3f", target_scale))
        local current = profile_height(profile)
        if current and math.abs(current - target_scale) < 0.0005 then
            return true, "already_current"
        end
        local service = Managers.data_service and
            Managers.data_service.profiles
        if not service or not service.set_character_height then
            return false, "service_unavailable"
        end
        local character_id = profile.character_id
        mod:info(
            "DARKTIDEVR_CALIBRATION profile_height reconcile character=%s current=%s requested=%.3f archetype=%s",
            tostring(character_id), tostring(current), target_scale,
            tostring(archetype.name or archetype.breed))
        service:set_character_height(character_id, target_scale):next(function()
            set_profile_height(profile, target_scale)
            mod:info(
                "DARKTIDEVR_CALIBRATION profile_height reconciled character=%s requested=%.3f",
                tostring(character_id), target_scale)
        end):catch(function()
            mod:warning(
                "DARKTIDEVR_CALIBRATION profile_height reconcile_rejected character=%s requested=%.3f",
                tostring(character_id), target_scale)
        end)
        return true, "pending"
    end

    function runtime:sample(request)
        local state = self.controller_state
        if self.refresh_controller_state and
                not self.refresh_controller_state() then
            request.error = "Waiting for a fresh controller pose."
            return
        end
        local head = self.get_head_pose and self.get_head_pose()
        if not head then
            request.error = "Waiting for a valid headset pose."
            return
        end
        if request.left and not state.left_grip_tracking_live then
            request.error = "Waiting for left controller tracking."
            return
        end
        if request.right and not state.right_grip_tracking_live then
            request.error = "Waiting for right controller tracking."
            return
        end
        request.sample = {
            generation = math.floor((tonumber(head[23]) or 0) + 0.5),
            left_tracked = state.left_grip_tracking_live == true,
            right_tracked = state.right_grip_tracking_live == true,
            left_trigger = tonumber(state.left_trigger) or 0,
            right_trigger = tonumber(state.right_trigger) or 0,
            -- Grip samples arrive in Darktide's Z-up body basis (x right,
            -- y forward, z up). The head values are raw OpenXR (y up, z back),
            -- so forward is the negated z component.
            head = {
                tonumber(head[0]), -tonumber(head[2]), tonumber(head[1]),
            },
            -- Where the head faces in the same basis, anticlockwise from
            -- forward (an OpenXR yaw about +y is a Darktide yaw about +z).
            head_yaw = math.atan2(
                2 * (tonumber(head[3]) * tonumber(head[5]) +
                    tonumber(head[6]) * tonumber(head[4])),
                1 - 2 * (tonumber(head[3]) ^ 2 + tonumber(head[4]) ^ 2)),
            floor_eye_height = tonumber(head[24]) or 0,
        }
        if state.left_grip_tracking_live then
            request.sample.left = {
                state.left_grip_x, state.left_grip_y, state.left_grip_z,
            }
        end
        if state.right_grip_tracking_live then
            request.sample.right = {
                state.right_grip_x, state.right_grip_y, state.right_grip_z,
            }
        end
    end
    Managers.event:register(
        runtime, "event_darktidevr_calibration_sample", "sample")

    local view_path =
        "darktidevr/scripts/mods/darktidevr/darktidevr_calibration_view"
    mod:add_require_path(view_path)
    mod:register_view({
        view_name = "darktidevr_calibration_view",
        view_settings = {
            init_view_function = function()
                return true
            end,
            state_bound = true,
            path = view_path,
            class = "DarktideVRCalibrationView",
            disable_game_world = false,
            load_always = true,
            load_in_hub = true,
            enter_sound_events = { UISoundEvents.system_menu_enter },
            exit_sound_events = { UISoundEvents.system_menu_exit },
        },
        view_transitions = {},
        view_options = {
            close_all = false,
            close_previous = false,
        },
    })

    local MainMenuView = require(
        "scripts/ui/views/main_menu_view/main_menu_view")
    mod:hook_safe(MainMenuView, "init", function(self)
        local definitions = self._definitions
        definitions.scenegraph_definition.dtvr_calibration_button = {
            parent = "screen",
            horizontal_alignment = "center",
            vertical_alignment = "top",
            size = { 360, 54 },
            position = { 0, 35, 200 },
        }
        definitions.widget_definitions.dtvr_calibration_button =
            UIWidget.create_definition(
                ButtonPassTemplates.terminal_button,
                "dtvr_calibration_button",
                { original_text = "VR CALIBRATION" })
    end)
    local function open_calibration_view()
        if not Managers.ui:view_instance("darktidevr_calibration_view") then
            Managers.ui:open_view(
                "darktidevr_calibration_view", nil, nil, nil, nil, {})
        end
    end

    -- First run: with nothing saved yet, the character-select screen opens the
    -- calibration once per session so a new player sets height and arm span
    -- before their first character is created.
    local first_run_offered = false
    mod:hook_safe(MainMenuView, "on_enter", function(self)
        local widget = self._widgets_by_name and
            self._widgets_by_name.dtvr_calibration_button
        if widget and widget.content and widget.content.hotspot then
            widget.content.hotspot.pressed_callback = open_calibration_view
        end
        -- Capture needs trigger pulls: with controllers disabled in keyboard
        -- and mouse mode, leave calibration to the button instead.
        -- The mod's own query also honours a KeyboardMouseOn file.
        local query = mod.darktidevr_controllers_disabled
        local controllers_disabled
        if query then
            controllers_disabled = query() == true
        else
            controllers_disabled = mod:get("keyboard_mouse_mode") == true and
                mod:get("keyboard_mouse_disable_controllers") ~= false
        end
        local first_run = mod:get("vr_calibration_v1") == nil and
            not first_run_offered and not controllers_disabled
        if first_run then
            first_run_offered = true
            open_calibration_view()
        end
        mod:info(
            "DARKTIDEVR_CALIBRATION main_menu_entry widget=%s first_run=%s",
            tostring(widget ~= nil), tostring(first_run))
    end)

    mod:hook_safe(MainMenuView, "_event_selected_profile_changed",
        function(self, profile)
            runtime:reconcile_selected_profile_height(profile)
        end)

    mod:command("dtvr_calibration", "Open VR body calibration", function()
        if not Managers.ui:view_instance("darktidevr_calibration_view") then
            Managers.ui:open_view(
                "darktidevr_calibration_view", nil, nil, nil, nil,
                {})
        end
    end)

    mod:info("DARKTIDEVR_CALIBRATION registered schema=2")
    return runtime
end

return calibration
