-- Recentre the view while playing with controllers: hold both thumbstick clicks
-- for a second, with neither stick pushed. Works in menus, in the calibration
-- and in play. Keyboard and mouse mode keeps its own key and never gets here.
--
-- No single button is free and every one can be rebound, so the gesture is a
-- hold no binding uses: the clicks sprint and tag by default, and both at once
-- means something only while running, which pushes the left stick.
local ViewRecenter = {}

ViewRecenter.HOLD_SECONDS = 1
-- A click tilts the stick a little; running pushes it to the edge.
ViewRecenter.MAX_DEFLECTION = 0.6
-- One long frame (a loading hitch) must not count as the whole hold.
ViewRecenter.MAX_STEP = 0.1
-- The physical channels of the two clicks (darktidevr_controller_bindings).
ViewRecenter.LEFT_CLICK, ViewRecenter.RIGHT_CLICK = 128, 256
local CLICKS = ViewRecenter.LEFT_CLICK + ViewRecenter.RIGHT_CLICK

local function centred(x, y)
    return type(x) == "number" and type(y) == "number" and
        x * x + y * y <= ViewRecenter.MAX_DEFLECTION * ViewRecenter.MAX_DEFLECTION
end
local function sticks_centred(controls)
    return centred(controls.left_x or controls.left_stick_x, controls.left_y or controls.left_stick_y) and
        centred(controls.right_x or controls.right_stick_x, controls.right_y or controls.right_stick_y)
end

-- The anchor turn that keeps the player facing the same way in the world when
-- the recentred head's yaw changes from one reference to the next. Pure.
function ViewRecenter.anchor_turn(previous_yaw, yaw)
    if type(previous_yaw) ~= "number" or type(yaw) ~= "number" or
            previous_yaw ~= previous_yaw or yaw ~= yaw then return 0 end
    return (previous_yaw - yaw + math.pi) % (math.pi * 2) - math.pi
end

function ViewRecenter.new()
    local api, held_for, fired, masked = {}, 0, false, false

    -- controls: {left, right (clicks), left_x, left_y, right_x, right_y}, or nil
    -- when the controllers are unavailable. True once per completed hold.
    function api.sample(dt, controls)
        if not controls or not (controls.left and controls.right) then
            held_for, fired = 0, false
            return false
        end
        if fired then return false end
        if not sticks_centred(controls) then
            held_for = 0
            return false
        end
        dt = tonumber(dt) or 0
        held_for = held_for + (dt > 0 and math.min(dt, ViewRecenter.MAX_STEP) or 0)
        if held_for < ViewRecenter.HOLD_SECONDS then return false end
        fired = true
        return true
    end

    -- Takes the two clicks out of the gameplay input from the moment both are
    -- down until both are up, so the hold neither sprints nor tags and letting
    -- go of one click first does not press the other's action.
    function api.filter(held, controls)
        local clicks = bit.band(held or 0, CLICKS)
        if clicks == 0 then
            masked = false
        elseif clicks == CLICKS and sticks_centred(controls) then
            masked = true
        end
        return masked and bit.band(held, bit.bnot(CLICKS)) or held
    end

    function api.reset()
        held_for, fired, masked = 0, false, false
    end
    return api
end

-- read() returns the controls above, or nil while controllers are not the input;
-- request() asks the viewer for the recentre.
function ViewRecenter.install(read, request, notify)
    local api = ViewRecenter.new()
    function api.update(dt)
        if not api.sample(dt, read()) then return end
        if request("gesture") and notify then notify() end
    end
    return api
end

return ViewRecenter
