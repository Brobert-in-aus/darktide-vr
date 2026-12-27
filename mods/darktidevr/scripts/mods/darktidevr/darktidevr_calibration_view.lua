local mod = get_mod("darktidevr")
local definitions = mod:io_dofile(
    "darktidevr/scripts/mods/darktidevr/darktidevr_calibration_view_definitions")

DarktideVRCalibrationView = class(
    "DarktideVRCalibrationView", "BaseView")

local MODE_SETTINGS = {
    standing_bilateral = {
        seated = false,
        left = true,
        right = true,
        label = "standing / both arms",
    },
    seated_bilateral = {
        seated = true,
        left = true,
        right = true,
        label = "seated / both arms",
    },
    standing_left = {
        seated = false,
        left = true,
        right = false,
        label = "standing / left arm",
    },
    standing_right = {
        seated = false,
        left = false,
        right = true,
        label = "standing / right arm",
    },
}

local SAMPLE_FRAMES = 45
-- T-pose checks from the arm length design (docs/phase1/arm-length-calibration-2026-09-16.md):
-- advisory, shown on the result; the arm length derivation falls back to the
-- span predicted from eye height when the T-pose has a problem.
local ArmLength = mod:io_dofile("darktidevr/scripts/mods/darktidevr/darktidevr_arm_length")
local T_POSE_PROBLEM_TEXT = {
    short = "shorter than expected for your height",
    forward = "held forward of your body",
    low = "below shoulder height",
    uneven = "at different heights",
}
local MAX_SAMPLE_SPREAD = 0.015
-- The T-pose is measured only in a reference taken while the player faces the
-- panel: the trigger asks for a recentre and the capture waits for it, and then
-- for the head and controller samples of the same reference to be the new ones.
local RECENTER_TIMEOUT = 3
local RECENTER_SETTLE = 0.15
local MAX_WAIT_STEP = 0.1
local RECENTER_FAILED_TEXT =
    "The view could not be recentred, so nothing was captured. Check that the headset is on and tracking, face this panel, then release the trigger(s) and pull again."
local CROSSED_TEXT =
    "Not saved: your left hand was to the right of your right hand. Turn to face this panel, check that the left controller is in your left hand, then release the triggers and pull again."
local TRIGGER_PULL_THRESHOLD = 0.75
local TRIGGER_RELEASE_THRESHOLD = 0.25

local function distance(a, b)
    local x = a[1] - b[1]
    local y = a[2] - b[2]
    local z = a[3] - b[3]
    return math.sqrt(x * x + y * y + z * z)
end

local function average(samples, key)
    local result = { 0, 0, 0 }
    for i = 1, #samples do
        local value = samples[i][key]
        result[1] = result[1] + value[1]
        result[2] = result[2] + value[2]
        result[3] = result[3] + value[3]
    end
    result[1] = result[1] / #samples
    result[2] = result[2] / #samples
    result[3] = result[3] / #samples
    return result
end

local function maximum_spread(samples, key, mean)
    local maximum = 0
    for i = 1, #samples do
        maximum = math.max(maximum, distance(samples[i][key], mean))
    end
    return maximum
end

local function average_number(samples, key)
    local total = 0
    for i = 1, #samples do
        total = total + (tonumber(samples[i][key]) or 0)
    end
    return total / #samples
end

DarktideVRCalibrationView.init = function(self, settings, context)
    self._runtime = {
        mode = nil,
        stage = "choose_mode",
        samples = {},
        trigger_armed = false,
        preview_origin = nil,
        result = mod:get("vr_calibration_v1"),
    }
    DarktideVRCalibrationView.super.init(
        self, definitions, settings, context)
end

DarktideVRCalibrationView.on_enter = function(self)
    DarktideVRCalibrationView.super.on_enter(self)
    self:_bind("standing_bilateral", "cb_select_mode")
    self:_bind("seated_bilateral", "cb_select_mode")
    self:_bind("standing_left", "cb_select_mode")
    self:_bind("standing_right", "cb_select_mode")
    self:_bind("recenter", "cb_recenter")
    self:_bind("retry", "cb_retry")
    self:_bind("back", "_on_back_pressed")
    self:_refresh_text()
end

DarktideVRCalibrationView._bind = function(self, name, callback_name)
    local widget = self._widgets_by_name[name]
    widget.content.hotspot.pressed_callback = callback(self, callback_name, name)
end

DarktideVRCalibrationView.cb_select_mode = function(self, mode)
    self._runtime.mode = mode
    self._runtime.stage = "ready_t_pose"
    self._runtime.samples = {}
    self._runtime.trigger_armed = false
    self._runtime.sample_error = nil
    self._runtime.notice = nil
    self._runtime.preview_origin = nil
    -- The player has just pointed at this panel, so they are facing it.
    self:_request_recenter()
    self:_refresh_text()
end

DarktideVRCalibrationView._request_recenter = function(self)
    local provider = mod.darktidevr_calibration
    return provider ~= nil and provider.request_recenter ~= nil and
        provider.request_recenter() == true
end

DarktideVRCalibrationView.cb_recenter = function(self)
    local runtime = self._runtime
    -- A capture under way was measured in the old view.
    if runtime.stage == "recenter_t_pose" or runtime.stage == "capture_t_pose" then
        runtime.stage = "ready_t_pose"
    elseif runtime.stage == "capture_sides" then
        runtime.stage = "ready_sides"
    end
    runtime.samples = {}
    runtime.trigger_armed = false
    runtime.sample_error = nil
    runtime.notice = not self:_request_recenter() and
        "The view could not be recentred: the VR viewer did not take the request." or nil
    self:_refresh_text()
end

DarktideVRCalibrationView.cb_retry = function(self)
    -- Two poses: T-pose (span, height) then arms at the sides (neutral).
    -- The arms-forward reach step was retired with the third-person body;
    -- a full IK overhaul will revisit the whole procedure.
    if self._runtime.stage == "complete" or
            string.find(self._runtime.stage, "sides") then
        self._runtime.stage = "ready_sides"
    elseif self._runtime.mode then
        self._runtime.stage = "ready_t_pose"
    end
    self._runtime.samples = {}
    self._runtime.trigger_armed = false
    self._runtime.sample_error = nil
    self._runtime.notice = nil
    self:_refresh_text()
end

DarktideVRCalibrationView._sample = function(self)
    local runtime = self._runtime
    local mode = MODE_SETTINGS[runtime.mode]
    if not mode then
        return nil, "Choose a calibration mode."
    end
    local request = { left = mode.left, right = mode.right }
    Managers.event:trigger("event_darktidevr_calibration_sample", request)
    return request.sample, request.error or
        "Tracking sample provider is unavailable."
end

DarktideVRCalibrationView._required_triggers = function(self, sample,
        threshold, require_above)
    local mode = MODE_SETTINGS[self._runtime.mode]
    if not mode then
        return false
    end
    local left_ok = not mode.left or
        (require_above and sample.left_trigger >= threshold or
            not require_above and sample.left_trigger <= threshold)
    local right_ok = not mode.right or
        (require_above and sample.right_trigger >= threshold or
            not require_above and sample.right_trigger <= threshold)
    return left_ok and right_ok
end

DarktideVRCalibrationView._refresh_pose_preview = function(self, sample)
    if not sample or not self._ui_scenegraph then
        return
    end
    local head = sample.head
    local scale = 260
    local runtime = self._runtime
    -- An origin from before a recentre places every marker wrong after it.
    if not runtime.preview_origin or
            runtime.preview_generation ~= sample.generation then
        runtime.preview_origin = { head[1], head[2], head[3] }
        runtime.preview_generation = sample.generation
    end
    local origin = runtime.preview_origin
    local head_x = math.max(-250,
        math.min(250, (head[1] - origin[1]) * scale))
    local head_y = math.max(35,
        math.min(210, 80 - (head[3] - origin[3]) * scale))
    self:_set_scenegraph_position("pose_head", head_x, head_y)
    local sides = string.find(runtime.stage, "sides") or
        runtime.stage == "complete"
    self:_set_scenegraph_position(
        "target_left", sides and -85 or -250, sides and 360 or 175)
    self:_set_scenegraph_position(
        "target_right", sides and 85 or 250, sides and 360 or 175)
    local mode = MODE_SETTINGS[runtime.mode]
    self._widgets_by_name.target_left.content.visible =
        mode and mode.left or false
    self._widgets_by_name.target_right.content.visible =
        mode and mode.right or false
    local function place(name, hand)
        local widget = self._widgets_by_name[name]
        widget.content.visible = hand ~= nil
        if not hand then
            return
        end
        self:_set_scenegraph_position(
            name,
            math.max(-250,
                math.min(250, (hand[1] - origin[1]) * scale)),
            math.max(45,
                math.min(430, 145 - (hand[3] - origin[3]) * scale)))
    end
    place("pose_left", sample.left)
    place("pose_right", sample.right)
end

DarktideVRCalibrationView._update_ready_stage = function(self, sample)
    local runtime = self._runtime
    self:_refresh_pose_preview(sample)
    if not runtime.trigger_armed then
        runtime.trigger_armed = self:_required_triggers(
            sample, TRIGGER_RELEASE_THRESHOLD, false)
    elseif self:_required_triggers(
            sample, TRIGGER_PULL_THRESHOLD, true) then
        runtime.samples = {}
        runtime.sample_error = nil
        runtime.notice = nil
        if runtime.stage == "ready_sides" then
            runtime.stage = "capture_sides"
        elseif self:_request_recenter() then
            runtime.stage = "recenter_t_pose"
            runtime.recenter_from = sample.generation
            runtime.recenter_waited = 0
            runtime.recenter_settled = 0
        else
            self:_refuse_capture("ready_t_pose", RECENTER_FAILED_TEXT, "recenter_unavailable")
        end
    end
end

-- Back to the start of a step with nothing kept. The reason stays on screen
-- until the triggers are pulled again.
DarktideVRCalibrationView._refuse_capture = function(self, stage, text, reason)
    local runtime = self._runtime
    runtime.stage = stage
    runtime.samples = {}
    runtime.trigger_armed = false
    runtime.sample_error = nil
    runtime.notice = text
    mod:info("DARKTIDEVR_CALIBRATION refused stage=%s reason=%s", stage, reason)
end

-- sample is nil while tracking is unavailable; the time limit still runs.
DarktideVRCalibrationView._update_recenter_stage = function(self, sample, dt)
    local runtime = self._runtime
    local step = math.max(0, math.min(tonumber(dt) or 0, MAX_WAIT_STEP))
    if sample and sample.generation ~= runtime.recenter_from then
        runtime.recenter_settled = runtime.recenter_settled + step
        if runtime.recenter_settled >= RECENTER_SETTLE then
            runtime.stage = "capture_t_pose"
        end
        return
    end
    runtime.recenter_waited = runtime.recenter_waited + step
    if runtime.recenter_waited >= RECENTER_TIMEOUT then
        self:_refuse_capture("ready_t_pose", RECENTER_FAILED_TEXT, "recenter_timeout")
    end
end

DarktideVRCalibrationView._finish_capture = function(self)
    local runtime = self._runtime
    local mode = MODE_SETTINGS[runtime.mode]
    local samples = runtime.samples
    local means = { head = average(samples, "head") }
    local spread = maximum_spread(samples, "head", means.head)
    if mode.left then
        means.left = average(samples, "left")
        spread = math.max(spread,
            maximum_spread(samples, "left", means.left))
    end
    if mode.right then
        means.right = average(samples, "right")
        spread = math.max(spread,
            maximum_spread(samples, "right", means.right))
    end
    if spread > MAX_SAMPLE_SPREAD then
        runtime.samples = {}
        runtime.sample_error = string.format(
            "Hold still - tracking spread was %.1f mm.", spread * 1000)
        return
    end
    runtime.sample_error = nil
    -- Both in the saved frame, which every reader of the result uses, and as
    -- the head faces: either one crossed is a measurement of nothing.
    local head_yaw = samples[#samples].head_yaw
    if mode.left and mode.right and (ArmLength.hands_crossed(means, 0) or
            ArmLength.hands_crossed(means, head_yaw)) then
        self:_refuse_capture(
            runtime.stage == "capture_t_pose" and "ready_t_pose" or "ready_sides",
            CROSSED_TEXT, string.format("hands_crossed head_yaw=%.2f", head_yaw or 0))
        return
    end
    if runtime.stage == "capture_t_pose" then
        runtime.t_pose = means
        runtime.stage = "ready_sides"
        runtime.trigger_armed = false
    else
        runtime.sides = means
        -- Schema 4 drops the arms-forward reach pose (schema 3); readers
        -- treat its fields as optional, so older saved results still load.
        local result = {
            schema = 4,
            mode = runtime.mode,
            seated = mode.seated,
            bilateral = mode.left and mode.right,
            source_space = "recentered_openxr_metres",
            sample_frames = SAMPLE_FRAMES,
            recenter_generation = samples[1].generation,
            t_pose = runtime.t_pose,
            sides = runtime.sides,
        }
        if not mode.seated then
            result.floor_eye_height = average_number(
                samples, "floor_eye_height")
            if result.floor_eye_height < 0.2 then
                result.floor_eye_height = nil
            end
        end
        if mode.left and mode.right then
            result.hand_span = distance(
                runtime.t_pose.left, runtime.t_pose.right)
            result.expected_hand_span = ArmLength.predicted_span(result.floor_eye_height)
            result.t_pose_problems = ArmLength.t_pose_problems(runtime.t_pose, result.floor_eye_height)
        else
            local hand = mode.left and runtime.t_pose.left or
                runtime.t_pose.right
            result.single_arm_head_distance = distance(
                runtime.t_pose.head, hand)
            result.single_arm_side = mode.left and "left" or "right"
        end
        runtime.result = result
        if mod.darktidevr_calibration then
            mod.darktidevr_calibration.result = result
        end
        runtime.stage = "complete"
        mod:set("vr_calibration_v1", result)
        if mod.darktidevr_calibration and
                mod.darktidevr_calibration.apply_official_character_height then
            mod.darktidevr_calibration:apply_official_character_height(result)
        end
        mod:info(
            "DARKTIDEVR_CALIBRATION complete schema=4 mode=%s floor_eye_height=%s hand_span=%s single_arm_distance=%s generation=%d",
            runtime.mode, tostring(result.floor_eye_height),
            tostring(result.hand_span),
            tostring(result.single_arm_head_distance),
            result.recenter_generation)
    end
    runtime.samples = {}
end

DarktideVRCalibrationView._refresh_text = function(self)
    local runtime = self._runtime
    local stage = runtime.stage
    local mode = MODE_SETTINGS[runtime.mode]
    local both = mode and mode.left and mode.right
    local side = mode and mode.left and "left" or "right"
    local triggers = both and "both triggers" or "the " .. side .. " trigger"
    local instruction =
        "Face this panel, then choose how you play. You will hold two poses: arms straight out to the sides, then arms down."
    if stage == "ready_t_pose" then
        instruction = "Step 1 of 2 (" .. mode.label .. "). " ..
            (mode.seated and "Sit" or "Stand") ..
            " straight and face this panel. " ..
            (both and
                "Stretch your left arm out to the left and your right arm out to the right, straight and at shoulder height. Your left hand (L) goes to the left box and your right hand (R) to the right box." or
                "Stretch your " .. side .. " arm out to the " .. side ..
                    ", straight and at shoulder height, with your hand at the " .. side .. " box.") ..
            " The boxes are only a guide: your arms may be longer or shorter. Keep looking at this panel. Release " ..
            triggers .. ", then pull to capture. The view recentres first."
    elseif stage == "recenter_t_pose" then
        instruction = "Recentring the view. Keep facing this panel and hold the pose."
    elseif stage == "capture_t_pose" then
        instruction = "Measuring your arms. Hold still."
    elseif stage == "ready_sides" then
        instruction = "Step 2 of 2. Keep facing this panel and let your " ..
            (both and "arms hang down at your sides" or side .. " arm hang down at your side") ..
            ". Release " .. triggers .. ", then pull to capture."
    elseif stage == "capture_sides" then
        instruction = "Measuring your relaxed pose. Hold still."
    elseif stage == "complete" then
        local result = runtime.result or {}
        local arm = result.hand_span and string.format(
            "Arm span %.1f cm", result.hand_span * 100) or
            string.format("Head-to-hand reach %.1f cm",
                (result.single_arm_head_distance or 0) * 100)
        local height = result.floor_eye_height and string.format(
            "standing eye height %.1f cm", result.floor_eye_height * 100) or
            "standing eye height unavailable"
        local profile_height = result.profile_height_requested and
            string.format("; official height %.3f (%s)",
                result.profile_height_requested,
                result.profile_height_status or "pending") or ""
        local check = ""
        if result.expected_hand_span then
            check = string.format(" (expected about %.0f cm for your height)", result.expected_hand_span * 100)
        end
        local problems = {}
        for _, id in ipairs(result.t_pose_problems or {}) do
            problems[#problems + 1] = T_POSE_PROBLEM_TEXT[id] or id
        end
        if #problems > 0 then
            check = check .. ". The T-pose arms looked " .. table.concat(problems, ", ") ..
                ": your height is used for arm length instead. Recalibrate with your arms straight out to improve it"
        end
        instruction = "Calibration saved. " .. arm .. check .. "; " .. height ..
            profile_height ..
            ". Height is applied before residual arm retargeting."
    end
    self._widgets_by_name.instruction.content.text = instruction
    local count = #(runtime.samples or {})
    self._widgets_by_name.status.content.text = runtime.sample_error or
        runtime.notice or
        (string.find(stage, "capture") and
            string.format("Stable samples: %d / %d", count, SAMPLE_FRAMES) or
            stage == "recenter_t_pose" and "Waiting for the new view..." or
            (string.find(stage, "ready") and
                (runtime.trigger_armed and
                    "Ready - pull " .. triggers .. "." or
                    "Release " .. triggers .. " first.") or
            (runtime.result and "Saved calibration schema 4" or
                "No calibration saved this session.")))
end

DarktideVRCalibrationView.update = function(self, dt, t, input_service)
    local stage = self._runtime.stage
    if stage == "recenter_t_pose" then
        local sample, error_message = self:_sample()
        self._runtime.sample_error = not sample and error_message or nil
        self:_refresh_pose_preview(sample)
        self:_update_recenter_stage(sample, dt)
        self:_refresh_text()
    elseif stage == "ready_t_pose" or stage == "ready_sides" or
            stage == "capture_t_pose" or stage == "capture_sides" then
        local sample, error_message = self:_sample()
        if sample then
            self._runtime.sample_error = nil
            self:_refresh_pose_preview(sample)
            if stage == "ready_t_pose" or stage == "ready_sides" then
                self:_update_ready_stage(sample)
            else
                local samples = self._runtime.samples
                if #samples == 0 or
                        samples[1].generation == sample.generation then
                    samples[#samples + 1] = sample
                    if #samples >= SAMPLE_FRAMES then
                        self:_finish_capture()
                    end
                else
                    self._runtime.samples = {}
                    self._runtime.sample_error =
                        "View was reset; the stable sample window restarted."
                end
            end
        else
            if string.find(stage, "capture") then
                self._runtime.samples = {}
            end
            self._runtime.sample_error = error_message
        end
        self:_refresh_text()
    end
    return DarktideVRCalibrationView.super.update(self, dt, t, input_service)
end

DarktideVRCalibrationView._on_back_pressed = function(self)
    Managers.ui:close_view(self.view_name)
end

return DarktideVRCalibrationView
