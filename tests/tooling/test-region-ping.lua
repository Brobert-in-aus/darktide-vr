-- The shorter region ping loop against a model of the game's own: what is
-- measured, what a silent target costs, and every way back to the stock loop.
local Region = dofile(assert(arg[1]))

-- Promises settle at once: enough for the loop, which only chains next/catch.
local Promise = {}
Promise.__index = Promise
function Promise.new() return setmetatable({state = "pending"}, Promise) end
function Promise.resolved(value) local p = Promise.new(); p:resolve(value); return p end
function Promise.rejected(value) local p = Promise.new(); p:reject(value); return p end
function Promise:resolve(value) if self.state == "pending" then self.state, self.value = "fulfilled", value end end
function Promise:reject(value) if self.state == "pending" then self.state, self.value = "rejected", value end end
function Promise:next(callback)
    if self.state ~= "fulfilled" then return self end
    local ok, value = pcall(callback, self.value)
    return ok and Promise.resolved(value) or Promise.rejected(value)
end
function Promise:catch(callback)
    if self.state == "rejected" then callback(self.value); return Promise.resolved() end
    return self
end

local now, stock_calls, pinged, answers
local class
local function new_class()
    local service = {}
    service.__index = service
    -- answers[target] is a latency, or a function of (round, timeout).
    function service:_ping_targets(timeout, regions)
        pinged[#pinged + 1] = {timeout = timeout, count = #regions}
        local response, wait = {}, 0
        for _, region in ipairs(regions) do
            local latency = answers[region.pingTarget]
            if type(latency) == "function" then latency = latency(#pinged, timeout) end
            if type(latency) == "number" and latency > timeout then latency = -1 end
            wait = math.max(wait, latency == -1 and timeout or tonumber(latency) or 0)
            response[region] = {latency = latency}
        end
        now = now + wait
        return Promise.resolved(response)
    end
    function service:_recursive_ping(timeout, ping_count, regions, ping_responses, promise, ...)
        stock_calls[#stock_calls + 1] = {ping_count = ping_count, extra = select("#", ...), first = (...)}
        self:_ping_targets(timeout, regions):next(function(response)
            for region, result in pairs(response) do
                if timeout < 2 and result.latency == -1 then timeout = timeout + 0.5 end
                ping_responses[region] = ping_responses[region] or {}
                table.insert(ping_responses[region], result.latency)
            end
            if ping_count <= 1 then promise:resolve(ping_responses)
            else self:_recursive_ping(timeout, ping_count - 1, regions, ping_responses, promise) end
        end):catch(function(error_value) promise:reject(error_value) end)
    end
    return service
end

local mod, log, setting
local function install(flag_text)
    now, stock_calls, pinged, log = 0, {}, {}, {}
    class = new_class()
    package.loaded["scripts/backend/region_latency"] = class
    Mods = {lua = {io = {open = function(path, mode)
        assert(path == Region.ENTRY_FLAG and mode == "r")
        return flag_text and {read = function() return flag_text end, close = function() end} or nil
    end}}}
    mod = {
        get = function(_, key) assert(key == Region.SETTING); return setting end,
        info = function(_, format, ...) log[#log + 1] = string.format(format, ...) end,
        warning = function(_, format, ...) log[#log + 1] = string.format(format, ...) end,
        hook = function(_, object, method, handler)
            local original = object[method]
            object[method] = function(...) return handler(original, ...) end
        end,
    }
    return Region.install(mod, function() return now end)
end
local function regions(...)
    local list = {}
    for i, name in ipairs({...}) do list[i] = {region = name, reefs = {name}, pingTarget = name} end
    return list
end
local function run(list, ...)
    local responses, promise = {}, Promise.new()
    class._recursive_ping(setmetatable({}, class), 0.5, 10, list, responses, promise, ...)
    return responses, promise
end
local function stock_result(list, promise, responses)
    assert(promise.state == "fulfilled" and promise.value == responses)
    for _, region in ipairs(list) do assert(#responses[region] == 10, "stock result is not ten rounds") end
end

setting = "always"
-- Everything answers: five real samples each, in order, and no stock loop.
assert(install() == true)
answers = {eu = function(round) return round / 1000 end, us = 0.1}
local list = regions("eu", "us")
local responses, promise = run(list)
assert(promise.state == "fulfilled" and promise.value == responses and #stock_calls == 0)
assert(#responses[list[1]] == 5 and #responses[list[2]] == 5)
for i = 1, 5 do assert(responses[list[1]][i] == i / 1000, "samples are not the measured ones") end
for _, call in ipairs(pinged) do assert(call.timeout == 0.5) end
assert(#log == 1 and log[1] == "DARKTIDEVR_REGION_PING mode=fast rounds=5 time_ms=500 targets=2 silent=0", log[1])

-- One dead target: two chances, then the rest go on without it.
install()
answers = {eu = 0.03, us = 0.1, dead = -1}
list = regions("eu", "dead", "us")
responses, promise = run(list)
assert(promise.state == "fulfilled" and #responses[list[1]] == 5 and #responses[list[3]] == 5)
assert(#responses[list[2]] == 2 and responses[list[2]][1] == -1 and responses[list[2]][2] == -1)
assert(pinged[1].timeout == 0.5 and pinged[2].timeout == 1 and pinged[2].count == 3)
for i = 3, 5 do assert(pinged[i].timeout == 0.5 and pinged[i].count == 2, "a dead target slows later rounds") end
assert(math.abs(now - 1.8) < 1e-9, now)
assert(log[1]:find("rounds=5 time_ms=1800 targets=3 silent=1", 1, true), log[1])
setting = "never"
install()
run(list)
assert(#pinged == 10 and now == 17, "the stock model changed: " .. now)
setting = "always"

-- All dead: three rounds, each target reported silent, nothing invented.
install()
answers = {eu = -1, us = -1}
list = regions("eu", "us")
responses, promise = run(list)
assert(promise.state == "fulfilled" and #pinged == 3 and pinged[3].timeout == 2 and now == 3.5)
for _, region in ipairs(list) do
    assert(#responses[region] == 3)
    for _, latency in ipairs(responses[region]) do assert(latency == -1) end
end
assert(log[1]:find("rounds=3 time_ms=3500 targets=2 silent=2", 1, true), log[1])

-- A slow target is measured, not called silent, and keeps enough time.
install()
answers = {slow = 0.8}
list = regions("slow")
responses = run(list)
assert(#responses[list[1]] == 5 and responses[list[1]][1] == -1 and responses[list[1]][5] == 0.8)
assert(math.abs(pinged[3].timeout - 1.2) < 1e-9)
-- Slower than the second round allows: the third still finds it.
install()
answers = {slow = 1.6}
responses = run(list)
assert(#responses[list[1]] == 5 and responses[list[1]][3] == 1.6 and pinged[4].timeout == 2)
-- One lost answer does not drop a live target.
install()
answers = {eu = function(round) return round == 3 and -1 or 0.05 end}
list = regions("eu")
responses = run(list)
assert(#responses[list[1]] == 5 and responses[list[1]][3] == -1 and responses[list[1]][5] == 0.05)

-- Another call shape goes to the stock loop with its arguments untouched.
answers = {eu = 0.03}
install()
list = regions("eu")
responses, promise = run(list, "new_argument")
stock_result(list, promise, responses)
assert(stock_calls[1].extra == 1 and stock_calls[1].first == "new_argument")
assert(#log == 1 and log[1] == "DARKTIDEVR_REGION_PING mode=stock reason=extra_arguments", log[1])
install()
responses, promise = {}, Promise.new()
-- The first two arguments swapped, as a rewritten method could have them.
pcall(class._recursive_ping, setmetatable({}, class), 10, 0.5, list, responses, promise)
assert(#stock_calls >= 1 and stock_calls[1].ping_count == 0.5 and log[1]:find("reason=ping_count", 1, true))
local shape = setmetatable({}, class)
assert(Region.call_mismatch(shape, 0.5, 10, list, {}, Promise.new()) == nil)
assert(Region.call_mismatch({}, 0.5, 10, list, {}, Promise.new()) == "service")
assert(Region.call_mismatch(shape, "0.5", 10, list, {}, Promise.new()) == "timeout")
assert(Region.call_mismatch(shape, 0.5, 5, list, {}, Promise.new()) == "ping_count")
assert(Region.call_mismatch(shape, 0.5, 10, {}, {}, Promise.new()) == "regions")
assert(Region.call_mismatch(shape, 0.5, 10, {{}}, {}, Promise.new()) == "region")
assert(Region.call_mismatch(shape, 0.5, 10, list, {1}, Promise.new()) == "ping_responses")
assert(Region.call_mismatch(shape, 0.5, 10, list, {}, nil) == "promise")

-- An error half way starts the stock loop from nothing; no sample is kept.
install()
answers = {eu = function() return #stock_calls == 0 and #pinged == 3 and "no number" or 0.03 end}
responses, promise = run(list)
stock_result(list, promise, responses)
assert(#pinged == 13 and log[1] == "DARKTIDEVR_REGION_PING mode=stock reason=ping_failed" and #log == 1)
-- An error before the first ping, too.
install()
answers = {eu = 0.03}
local ping = class._ping_targets
class._ping_targets = function(...)
    if #stock_calls == 0 then error("broken") end
    return ping(...)
end
responses, promise = run(list)
stock_result(list, promise, responses)
assert(log[1]:find("mode=stock reason=start_failed", 1, true))

-- The option, and what counts as an unattended start.
for _, case in ipairs({
    {"never", "enter\nlaunch_id=1", false}, {"never", nil, false},
    {"automatic", "enter\nlaunch_id=1", true}, {"automatic", "disabled\nlaunch_id=1", false},
    {"automatic", "consumed\n", false}, {"automatic", nil, false},
    {"always", nil, true}, {nil, nil, false},
}) do
    setting = case[1]
    install(case[2])
    responses, promise = run(list)
    if case[3] then
        assert(#stock_calls == 0 and #responses[list[1]] == 5)
    else
        stock_result(list, promise, responses)
        assert(#log == 0, "the stock choice needs no log line")
    end
end
assert(Region.widgets().default_value == "automatic")

-- A renamed or missing game file leaves the game alone and does not raise.
package.loaded["scripts/backend/region_latency"] = {}
log = {}
assert(Region.install(mod) == false and #log == 1)
package.loaded["scripts/backend/region_latency"] = nil
assert(Region.install(mod) == false and #log == 2)
print("region_ping=pass live dead all_dead slow lossy shape errors option")
