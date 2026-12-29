-- The controller recentre gesture, and the anchor turn that keeps the character
-- facing the same way through a recentre.
local ViewRecenter = assert(loadfile(arg[1]))()

local function near(actual, expected, label)
    assert(math.abs(actual - expected) < 1e-6, label .. ": " .. tostring(actual) .. " ~= " .. tostring(expected))
end
local function controls(left, right, lx, ly, rx, ry)
    return {left = left, right = right, left_x = lx or 0, left_y = ly or 0, right_x = rx or 0, right_y = ry or 0}
end
local function hold(gesture, seconds, sample)
    local fired = 0
    for _ = 1, math.floor(seconds / 0.01 + 0.5) do
        if gesture.sample(0.01, sample) then fired = fired + 1 end
    end
    return fired
end

-- One second with both clicks, once per hold.
local gesture = ViewRecenter.new()
local both = controls(true, true, 0.2, 0.1, 0, 0.3)
assert(hold(gesture, 0.95, both) == 0, "fired early")
assert(hold(gesture, 0.1, both) == 1, "did not fire after a second")
assert(hold(gesture, 5, both) == 0, "one hold fired twice")
assert(hold(gesture, 0.01, controls(true, false)) == 0)
assert(hold(gesture, 1.05, both) == 1, "a second hold did not fire")

-- One click alone (sprint, tag), and an interrupted hold.
gesture = ViewRecenter.new()
assert(hold(gesture, 3, controls(true, false)) == 0 and hold(gesture, 3, controls(false, true)) == 0)
hold(gesture, 0.9, both); hold(gesture, 0.01, controls(false, true))
assert(hold(gesture, 0.9, both) == 0, "an interrupted hold kept its time")

-- Sprinting (left stick pushed) while tagging or turning is not the gesture.
gesture = ViewRecenter.new()
assert(hold(gesture, 3, controls(true, true, 0, 1)) == 0, "sprint and tag recentred")
assert(hold(gesture, 3, controls(true, true, 0, 0, 1, 0)) == 0, "turning recentred")

-- A loading hitch is not a hold, nor is time without controllers.
gesture = ViewRecenter.new()
assert(not gesture.sample(30, both), "one long frame fired")
gesture = ViewRecenter.new()
hold(gesture, 0.9, both); assert(not gesture.sample(0.01, nil))
assert(hold(gesture, 0.9, both) == 0, "lost controllers kept the time")
gesture = ViewRecenter.new()
for _ = 1, 100 do assert(not gesture.sample(nil, both) and not gesture.sample(0 / 0, both) and not gesture.sample(-1, both)) end

-- The clicks leave the gameplay input only while they are the gesture.
local L, R, A = ViewRecenter.LEFT_CLICK, ViewRecenter.RIGHT_CLICK, 1
gesture = ViewRecenter.new()
assert(gesture.filter(L + A, controls()) == L + A and gesture.filter(R, controls()) == R, "one click was taken")
assert(gesture.filter(L + R + A, controls()) == A, "the chord reached gameplay")
assert(gesture.filter(R + A, controls()) == A, "releasing one click first tagged")
assert(gesture.filter(A, controls()) == A and gesture.filter(R, controls()) == R, "the mask outlived the chord")
local running = controls(true, true, 0, 1)
assert(gesture.filter(L + R, running) == L + R, "sprint and tag were taken while running")
-- Gameplay hands over its own observation, with its own stick names.
assert(gesture.filter(L + R, {left_stick_x = 0, left_stick_y = 1, right_stick_x = 0, right_stick_y = 0}) == L + R)
assert(gesture.filter(L + R, {left_stick_x = 0, left_stick_y = 0, right_stick_x = 0, right_stick_y = 0}) == 0)

-- Installed: asks once, and confirms only a request that went out.
local sample, accepted, asked, told = both, true, 0, 0
local api = ViewRecenter.install(function() return sample end,
    function(source) assert(source == "gesture"); asked = asked + 1; return accepted end,
    function() told = told + 1 end)
for _ = 1, 150 do api.update(0.01) end
assert(asked == 1 and told == 1)
sample = nil; api.update(0.01); sample, accepted = both, false
for _ = 1, 150 do api.update(0.01) end
assert(asked == 2 and told == 1, "a failed request was confirmed")

-- World heading = anchor yaw + head yaw, before and after.
for _, case in ipairs({{0.4, 0}, {1.9146, 0}, {3.1, -3.1}, {-3, 2.5}, {0, 0}}) do
    local anchor, before, after = 0.7, case[1], case[2]
    local turned = anchor + ViewRecenter.anchor_turn(before, after)
    near(math.cos(turned + after), math.cos(anchor + before), "heading cos")
    near(math.sin(turned + after), math.sin(anchor + before), "heading sin")
end
near(ViewRecenter.anchor_turn(3.1, -3.1), 6.2 - 2 * math.pi, "the short way round")
assert(ViewRecenter.anchor_turn(nil, 1) == 0 and ViewRecenter.anchor_turn(0 / 0, 1) == 0)

-- The wiring in the main chunk: the request itself, in both input modes.
local file = assert(io.open(arg[2], "rb"))
local source = file:read("*a"):gsub("\r\n", "\n")
file:close()
local function extract(from, to)
    local first = assert(source:find(from, 1, true), from)
    return source:sub(first, assert(source:find(to, first, true), to) - 1)
end
local keyboard_mouse, published, chatting = false, true, false
mod = {info = function() end}
presentation = {recenter_requests = 0, keyboard_mouse_enabled = function() return keyboard_mouse end,
    publish_input_preferences = function() return published end}
controller_observation = {}
Managers = {ui = {chat_using_input = function() return chatting end}}
assert(loadstring(extract("function presentation.request_view_recenter", "-- The controllers' clicks and sticks")))()
mod.recenter_vr_view()
assert(presentation.recenter_requests == 1 and not controller_observation.keyboard_mouse_recenter_pending,
    "the key did nothing with controllers")
chatting = true
mod.recenter_vr_view()
assert(presentation.recenter_requests == 1, "typing in chat recentred the view")
published, chatting = false, false
assert(presentation.request_view_recenter("gesture") == false and
    not controller_observation.keyboard_mouse_recenter_pending)
-- Keyboard and mouse as before: always, and onto the aim without a viewer.
keyboard_mouse, chatting = true, true
mod.recenter_vr_view()
assert(presentation.recenter_requests == 3 and controller_observation.keyboard_mouse_recenter_pending == true)

-- The anchor block of apply_head_tracking, with yaw-only stand-ins.
local block = extract("    controller_observation.physical_head_yaw_in_scene = active_base_rotation ~= nil",
    "    controller_observation.controller_recenter_from_yaw = nil\n")
local function box(yaw)
    return {yaw = yaw, unbox = function(self) return self.yaw end, store = function(self, value) self.yaw = value end}
end
Quaternion = {axis_angle = function(_, angle) return angle end, multiply = function(a, b) return a + b end,
    to_elements = function(yaw) return 0, 0, math.sin(yaw / 2), math.cos(yaw / 2) end}
Vector3 = {up = function() end}
local cinematic = false
presentation.view_recenter_module = ViewRecenter
presentation.cinematic_stereo_active = function() return cinematic end
local run = assert(loadstring("local clean_rotation = ...\n" .. block .. "return clean_rotation"))
controller_observation = {controller_recenter_from_yaw = 1.2, physical_head_yaw = 0.1, head_recenter_generation = 2}
active_base_rotation = box(0.5)
local clean = run(0.5)
near(active_base_rotation.yaw + 0.1, 0.5 + 1.2, "the character turned")
near(clean, active_base_rotation.yaw, "this frame's view used the old anchor")
near(controller_observation.body_anchor_qw, math.cos(clean / 2), "the hands used the old anchor")
-- In a cinematic the game camera keeps its yaw; the anchor is ready for after.
cinematic, active_base_rotation = true, box(0.5)
near(run(2.5), 2.5, "a cinematic turned")
near(active_base_rotation.yaw, 1.6, "the anchor missed the recentre")
-- Nothing recentred, nothing turned.
controller_observation.controller_recenter_from_yaw = nil
near(run(2.5), 2.5, "idle"); near(active_base_rotation.yaw, 1.6, "idle anchor")

print("view_recenter=pass gesture filter request anchor")
