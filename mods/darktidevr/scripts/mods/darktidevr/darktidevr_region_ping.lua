-- The game measures its latency to every matchmaking region before it asks for
-- a hub, and the hub loading screen waits for that. Stock runs ten rounds one
-- after the other, and each round in which a target stays silent makes every
-- later round wait longer, up to two seconds. One region that never answers
-- costs about 17 seconds on every start.
--
-- This runs fewer rounds and stops waiting for a target that stayed silent
-- twice. Only the round loop is replaced: the pings, the statistics and the
-- request to the backend stay the game's own, so every number sent is measured
-- in this start. A silent target is still reported, as -1, by stock code.
--
-- Anything unexpected (another call shape, another result shape, an error)
-- hands the untouched arguments back to the stock loop.
local RegionPing = {}

RegionPing.SETTING = "fast_region_ping"
RegionPing.ENTRY_FLAG = "./../mods/darktidevr/darktidevr_enter_psykhanium.flag"
RegionPing.ROUNDS = 5
-- Seconds. The first round uses the stock starting value. The second gives a
-- silent target one longer chance. The third is longer again, but only when
-- nothing at all has answered yet.
RegionPing.FIRST_TIMEOUT = 0.5
RegionPing.SECOND_TIMEOUT = 1
RegionPing.MAX_TIMEOUT = 2

function RegionPing.widgets()
    return {
        setting_id = RegionPing.SETTING,
        type = "dropdown",
        default_value = "automatic",
        options = {
            {text = "fast_region_ping_automatic", value = "automatic"},
            {text = "fast_region_ping_always", value = "always"},
            {text = "fast_region_ping_never", value = "never"},
        },
    }
end

-- An armed Psykhanium entry request marks an unattended start. The request is
-- consumed later, on the first UI updates, so it is read once, at mod load.
function RegionPing.unattended(open)
    local file = open and open(RegionPing.ENTRY_FLAG, "r")
    if not file then return false end
    local text = file:read("*all")
    file:close()
    return type(text) == "string" and text:find("enter", 1, true) ~= nil
end

function RegionPing.enabled(setting, unattended)
    return setting == "always" or (setting ~= "never" and unattended == true)
end

-- nil when the call is the one this module knows, otherwise what differs.
function RegionPing.call_mismatch(service, timeout, ping_count, regions, ping_responses, promise, ...)
    if select("#", ...) > 0 then return "extra_arguments" end
    if type(service) ~= "table" or type(service._ping_targets) ~= "function" then return "service" end
    if type(timeout) ~= "number" or timeout <= 0 then return "timeout" end
    if type(ping_count) ~= "number" or ping_count <= RegionPing.ROUNDS then return "ping_count" end
    if type(ping_responses) ~= "table" or next(ping_responses) ~= nil then return "ping_responses" end
    if type(promise) ~= "table" or type(promise.resolve) ~= "function" then return "promise" end
    if type(regions) ~= "table" or #regions == 0 then return "regions" end
    for _, region in ipairs(regions) do
        if type(region) ~= "table" or type(region.pingTarget) ~= "string" then return "region" end
    end
end

-- done(samples, rounds) gets region -> list of latencies in the order they were
-- measured, -1 for no answer: what the stock loop collects.
function RegionPing.measure(service, regions, done, failed)
    local samples, answered, slowest = {}, {}, 0
    local function answering()
        local list = {}
        for _, region in ipairs(regions) do
            if answered[region] then list[#list + 1] = region end
        end
        return list
    end
    local function round(number, timeout, targets)
        service:_ping_targets(timeout, targets):next(function(response)
            for region, result in pairs(response) do
                local latency = result.latency
                assert(type(latency) == "number", "ping result without a latency")
                local list = samples[region] or {}
                samples[region] = list
                list[#list + 1] = latency
                if latency ~= -1 then
                    answered[region] = true
                    slowest = math.max(slowest, latency)
                end
            end
            local live = answering()
            if number >= RegionPing.ROUNDS or (number >= 3 and #live == 0) then
                return done(samples, number)
            end
            -- A target that answers slowly keeps enough time to answer again.
            local wait = math.min(RegionPing.MAX_TIMEOUT, math.max(RegionPing.FIRST_TIMEOUT, slowest * 1.5))
            if number == 1 then
                if #live < #regions then wait = math.max(wait, RegionPing.SECOND_TIMEOUT) end
                return round(2, wait, regions)
            end
            if #live == 0 then return round(number + 1, RegionPing.MAX_TIMEOUT, regions) end
            return round(number + 1, wait, live)
        end):catch(failed)
    end
    round(1, RegionPing.FIRST_TIMEOUT, regions)
end

function RegionPing.silent_count(samples)
    local silent, targets = 0, 0
    for _, list in pairs(samples) do
        targets = targets + 1
        local heard = false
        for _, latency in ipairs(list) do heard = heard or latency ~= -1 end
        if not heard then silent = silent + 1 end
    end
    return silent, targets
end

function RegionPing.install(mod, clock)
    clock = clock or function() return Application.time_since_launch() end
    local files = Mods and Mods.lua and Mods.lua.io
    local flag_ok, unattended = pcall(RegionPing.unattended, files and files.open)
    unattended = flag_ok and unattended
    local found, service_class = pcall(require, "scripts/backend/region_latency")
    if not found or type(service_class) ~= "table" or type(service_class._recursive_ping) ~= "function" then
        mod:warning("DARKTIDEVR_REGION_PING mode=stock reason=method_missing")
        return false
    end
    -- The stock loop calls itself through the class, so it comes back here.
    local stock = setmetatable({}, {__mode = "k"})
    mod:hook(service_class, "_recursive_ping", function(func, self, timeout, ping_count, regions,
            ping_responses, promise, ...)
        if type(promise) == "table" and stock[promise] then
            return func(self, timeout, ping_count, regions, ping_responses, promise, ...)
        end
        if not RegionPing.enabled(mod:get(RegionPing.SETTING), unattended) then
            if type(promise) == "table" then stock[promise] = true end
            return func(self, timeout, ping_count, regions, ping_responses, promise, ...)
        end
        local finished = false
        local function run_stock(reason, ...)
            if finished then return end
            finished = true
            if type(promise) == "table" then stock[promise] = true end
            mod:info("DARKTIDEVR_REGION_PING mode=stock reason=%s", tostring(reason))
            return func(self, timeout, ping_count, regions, ping_responses, promise, ...)
        end
        local checked, mismatch = pcall(RegionPing.call_mismatch, self, timeout, ping_count, regions,
            ping_responses, promise, ...)
        if not checked or mismatch then return run_stock(checked and mismatch or "check_failed", ...) end
        local started, error_value = pcall(function()
            local start = clock()
            RegionPing.measure(self, regions, function(samples, rounds)
                if finished then return end
                local silent, targets = RegionPing.silent_count(samples)
                local elapsed = (clock() - start) * 1000
                for region, list in pairs(samples) do ping_responses[region] = list end
                finished = true
                promise:resolve(ping_responses)
                mod:info("DARKTIDEVR_REGION_PING mode=fast rounds=%d time_ms=%.0f targets=%d silent=%d",
                    rounds, elapsed, targets, silent)
            end, function() return run_stock("ping_failed") end)
        end)
        if not started then return run_stock("start_failed:" .. tostring(error_value), ...) end
    end)
    return true
end

return RegionPing
