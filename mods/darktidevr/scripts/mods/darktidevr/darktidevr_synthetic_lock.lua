-- Keeps synthetic (test) input out of every session but a private range.
--
-- The viewer and the test publishers mark each sample as synthetic or live
-- (src/core/input_source.h). The native reader answers a synthetic sample with
-- neutral input and BLOCKED, unless this module opened the lock for that one
-- read (src/core/synthetic_input_gate.h). It opens it only when the game mode
-- and the session, asked in the same call, say this is a range this process
-- simulates. A read that does not go through here therefore stays blocked.
--
-- A session with only live input never sees BLOCKED, so it never asks: its
-- whole cost is one comparison before and one after each read.
local Lock = {BLOCKED = 4}

function Lock.install(mod, presentation, permit)
    -- seen: a synthetic sample arrived in this process. let_in: test input was
    -- allowed to act and nothing has checked its end yet (revoked).
    local api = {BLOCKED = Lock.BLOCKED, seen = false, let_in = false}
    local logged

    local function decide()
        local state = Managers.state
        return presentation.gameplay_context.synthetic_input(state.game_mode, state.game_session)
    end

    -- Whether synthetic input may act right now. Also the gate for the mod's
    -- own test requests, which press buttons without any controller sample.
    -- One log line per change of the answer or its reason.
    function api.allowed()
        local ok, allowed, reason = pcall(decide)
        allowed = ok and allowed == true
        reason = ok and reason or "context_error"
        local answer = (allowed and "allowed" or "blocked") .. " reason=" .. tostring(reason)
        if answer ~= logged then
            logged = answer
            mod:info("DARKTIDEVR_SYNTHETIC_INPUT %s", answer)
        end
        if allowed then api.let_in = true end
        return allowed
    end

    -- Runs one native read. Returns its status; BLOCKED means a synthetic
    -- sample was dropped.
    function api.read(native, ...)
        if api.seen then
            pcall(permit, api.allowed() and 1 or 0)
        end
        local status = tonumber(native(...))
        if status == Lock.BLOCKED and not api.seen then
            api.seen = true
            api.allowed()
        end
        return status
    end

    -- For poses, buttons and sticks: a dropped sample is a valid neutral one,
    -- so its readers see an ordinary release.
    function api.read_state(native, ...)
        local status = api.read(native, ...)
        return status == Lock.BLOCKED and 0 or status
    end

    -- True once when input that was let in may no longer act: the gameplay
    -- hooks merge holds again after the read, in the fixed update.
    function api.revoked()
        if not api.let_in or api.allowed() then return false end
        api.let_in = false
        return true
    end

    return api
end

return Lock
