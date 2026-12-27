-- Calibration end to end over the real provider and view: a recentre before the
-- T-pose, samples only from the new reference, and no crossed hands saved.
local folder = arg[1] .. "/"
local function load_module(name) return assert(loadfile(folder .. name .. ".lua"))() end

local stubs = {
    ["scripts/managers/ui/ui_widget"] = {create_definition = function(passes, node, content)
        return {passes = passes, node = node, content = content} end},
    ["scripts/ui/pass_templates/button_pass_templates"] = {},
    ["scripts/settings/ui/ui_sound_events"] = {},
    ["scripts/settings/breed/breeds"] = {},
    ["scripts/ui/views/main_menu_view/main_menu_view"] = {},
    ["scripts/managers/ui/ui_font_settings"] = {header_1 = {}, body = {}},
    ["scripts/settings/ui/ui_workspace_settings"] = {screen = {position = {0, 0, 0}}},
}
for name, value in pairs(stubs) do package.preload[name] = function() return value end end
table.clone = function(source)
    local copy = {}
    for key, value in pairs(source) do copy[key] = type(value) == "table" and table.clone(value) or value end
    return copy
end

local saved, logged, saves = {}, {}, 0
local mod = {}
function mod:get(key) return saved[key] end
function mod:set(key, value) saved[key], saves = value, saves + 1 end
function mod:info(format, ...) logged[#logged + 1] = string.format(format, ...) end
mod.warning = mod.info
function mod:io_dofile(path) return load_module(path:match("([^/]+)$")) end
for _, name in ipairs({"add_require_path", "register_view", "hook_safe", "command"}) do mod[name] = function() end end
get_mod = function() return mod end

local listeners = {}
Managers = {event = {
    register = function(_, object, event, method) listeners[event] = {object, method} end,
    trigger = function(_, event, ...)
        local listener = listeners[event]
        listener[1][listener[2]](listener[1], ...)
    end,
}}
class = function() return {super = {init = function() end, on_enter = function() end, update = function() end}} end
callback = function(object, method, ...)
    local arguments = {...}
    return function() return object[method](object, unpack(arguments)) end
end

-- The tracked world: hands in a fixed room, the head facing head_facing, the
-- reference turned by reference_yaw. All in the Darktide basis (z up).
local world = {reference_yaw = 0, head_facing = 0, generation = 1, trigger = 0, requests = 0, honours = true, asks = true}
local state = {left_grip_tracking_live = true, right_grip_tracking_live = true}
local function to_reference(point)
    local c, s = math.cos(world.reference_yaw), math.sin(world.reference_yaw)
    return c * point[1] + s * point[2], -s * point[1] + c * point[2], point[3]
end
local function refresh()
    if world.untracked then return false end
    state.left_grip_x, state.left_grip_y, state.left_grip_z = to_reference(world.left)
    state.right_grip_x, state.right_grip_y, state.right_grip_z = to_reference(world.right)
    state.left_trigger, state.right_trigger = world.trigger, world.trigger
    return true
end
local function head()
    local yaw = world.head_facing - world.reference_yaw
    local pose = {[0] = 0, 0, 0, 0, math.sin(yaw / 2), 0, math.cos(yaw / 2)}
    pose[23], pose[24] = world.generation, 1.62
    return pose
end
local function request()
    world.requests = world.requests + 1
    if world.asks and world.honours then world.answer_in = 5 end
    return world.asks
end
local provider = load_module("darktidevr_calibration").install(mod, state, head, refresh, request)
provider.apply_official_character_height = nil

local View = load_module("darktidevr_calibration_view")
local definitions = load_module("darktidevr_calibration_view_definitions")
local function open()
    local view = setmetatable({_widgets_by_name = {}, _ui_scenegraph = {}, positions = {}}, {__index = View})
    for name in pairs(definitions.widget_definitions) do
        view._widgets_by_name[name] = {content = {hotspot = {}}}
    end
    view._set_scenegraph_position = function(self, name, x, y) self.positions[name] = {x, y} end
    view:init({}, {}); view:on_enter()
    return view
end
local function press(view, name) view._widgets_by_name[name].content.hotspot.pressed_callback() end
local function text(view, name) return view._widgets_by_name[name].content.text end
local seen_stage_generation = {}
local function run(view, frames)
    for _ = 1, frames do
        if world.answer_in then
            world.answer_in = world.answer_in - 1
            if world.answer_in == 0 then
                world.answer_in, world.reference_yaw = nil, world.head_facing
                world.generation = world.generation + 1
            end
        end
        view:update(0.02, 0)
        for _, sample in ipairs(view._runtime.samples) do seen_stage_generation[sample.generation] = true end
    end
end
local function pull(view, frames)
    world.trigger = 0; run(view, 3); world.trigger = 1; run(view, 1); run(view, frames or 0)
end

-- The saved result of 27 December 2026 (x right, y forward): the reference was
-- 110 degrees off, so the left hand was saved on the right.
local ArmLength = load_module("darktidevr_arm_length")
local recorded = {head = {0, 0, 0}, left = {0.405, -0.674, -0.238}, right = {-0.129, 0.819, -0.188}}
local facing = math.rad(109.7)
assert(ArmLength.hands_crossed(recorded, 0) and ArmLength.hands_crossed(recorded), "the recorded hands passed")
assert(not ArmLength.hands_crossed(recorded, facing), "the same arms fail where the player really faced")
assert(not ArmLength.hands_crossed({left = {-0.8, 0, 0}}, 0) and not ArmLength.hands_crossed(nil, 0))
assert(ArmLength.hands_crossed({left = {0, 0, 0}, right = {0, 0, 0}}, 0 / 0), "coincident hands")

-- The same player, room and wrong reference, through the new calibration.
world.left, world.right, world.head_facing = recorded.left, recorded.right, facing
local view = open()
assert(text(view, "instruction"):find("Face this panel", 1, true))
press(view, "standing_bilateral")
assert(world.requests == 1, "picking a mode did not recentre")
assert(text(view, "instruction"):find("left box", 1, true) and text(view, "instruction"):find("both triggers", 1, true))
run(view, 1)
assert(view.positions.pose_left[1] > view.positions.pose_right[1], "the fixture is not the reported one")
run(view, 10)
assert(world.generation == 2 and view.positions.pose_left[1] < -190 and view.positions.pose_right[1] > 190,
    "the hands did not reach their own boxes")

-- Turned away again before the trigger: the T-pose still gets its own reference.
world.reference_yaw, seen_stage_generation = 0, {}
pull(view)
assert(view._runtime.stage == "recenter_t_pose" and world.requests == 2, "the T-pose did not ask for a recentre")
run(view, 3)
assert(#view._runtime.samples == 0, "sampled before the new reference")
run(view, 60)
assert(view._runtime.stage == "ready_sides", view._runtime.stage)
assert(seen_stage_generation[3] and not seen_stage_generation[2], "sampled in the old reference")
local pose = view._runtime.t_pose
assert(pose.left[1] < -0.7 and pose.right[1] > 0.7 and math.abs(pose.left[2] - pose.right[2]) < 0.05)
assert(saves == 0)

-- Arms down. No recentre here: only the view itself asks for one.
local function rotated(x, y, z)
    return {math.cos(facing) * x - math.sin(facing) * y, math.sin(facing) * x + math.cos(facing) * y, z}
end
world.left, world.right = rotated(-0.25, 0, -0.75), rotated(0.25, 0, -0.75)
pull(view, 50)
assert(view._runtime.stage == "complete" and world.requests == 2 and saves == 1, view._runtime.stage)
local result = saved.vr_calibration_v1
assert(result.schema == 4 and result.recenter_generation == 3 and result.t_pose.left[1] < 0 and result.sides.left[1] < 0)
for _, problem in ipairs(result.t_pose_problems) do assert(problem ~= "forward", "still forward") end

-- The controllers in the wrong hands: refused, nothing saved, asked again.
world.left, world.right = rotated(0.8, 0, -0.2), rotated(-0.8, 0, -0.2)
view = open(); press(view, "standing_bilateral"); run(view, 10); pull(view, 70)
assert(view._runtime.stage == "ready_t_pose" and view._runtime.t_pose == nil and saves == 1, "crossed hands were kept")
assert(text(view, "status"):find("Not saved", 1, true) and logged[#logged]:find("hands_crossed", 1, true))
run(view, 100)
assert(view._runtime.stage == "ready_t_pose", "a held trigger captured again")
assert(text(view, "status"):find("Not saved", 1, true), "the reason did not stay")
-- A single arm has no other hand to be crossed with.
view = open(); press(view, "standing_left"); run(view, 10); pull(view, 70)
assert(view._runtime.stage == "ready_sides")

-- The viewer never answers: a time limit, a reason, and nothing captured.
world.left, world.right, world.honours = rotated(-0.8, 0, -0.2), rotated(0.8, 0, -0.2), false
view = open(); press(view, "standing_bilateral"); pull(view, 100)
assert(view._runtime.stage == "recenter_t_pose", "gave up too early")
run(view, 60)
assert(view._runtime.stage == "ready_t_pose" and text(view, "status"):find("could not be recentred", 1, true))
-- Also while tracking is lost, and at once when nothing can be asked.
pull(view); world.untracked = true; run(view, 160); world.untracked = nil
assert(view._runtime.stage == "ready_t_pose", "lost tracking stopped the clock")
world.asks = false
pull(view)
assert(view._runtime.stage == "ready_t_pose" and view._runtime.notice, "waited for a request never sent")
world.asks, world.honours = true, true
pull(view, 70)
assert(view._runtime.stage == "ready_sides" and not view._runtime.notice, "did not recover")

-- RECENTER drops a capture under way and needs the triggers again.
local before = world.requests
view = open(); press(view, "standing_bilateral"); run(view, 10); pull(view, 25)
assert(view._runtime.stage == "capture_t_pose" and #view._runtime.samples > 0)
press(view, "recenter")
assert(world.requests == before + 3 and view._runtime.stage == "ready_t_pose" and #view._runtime.samples == 0)
run(view, 30)
assert(view._runtime.stage == "ready_t_pose")

-- The buttons fit the panel and do not overlap.
local nodes, previous = definitions.scenegraph_definition, 0
for _, name in ipairs({"status", "standing_bilateral", "seated_bilateral", "standing_left", "standing_right",
        "recenter", "capture", "retry", "back"}) do
    assert(nodes[name].position[2] >= previous, name .. " overlaps")
    previous = nodes[name].position[2] + nodes[name].size[2]
end
assert(previous <= nodes.panel.size[2])

print("calibration_view=pass regression recenter_wait timeout crossed single_arm recenter_button layout")
