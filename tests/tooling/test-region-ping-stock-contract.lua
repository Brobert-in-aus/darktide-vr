-- Optional source integration: the real region_latency.lua and promise.lua of
-- the game, with a simulated network, once with the stock loop and once with
-- the short one. Shows the backend gets the same fields and, over many seeded
-- starts, how often the region with the lowest median changes.
--   luajit test-region-ping-stock-contract.lua <region_ping.lua> <game source>
local Region = dofile(assert(arg[1]))
local root = assert(arg[2] or os.getenv("DARKTIDE_GAME_SOURCE"), "game source tree")
local function class_of(name)
    local c = {}
    c.__index = c
    c.new = function(_, ...)
        local o = setmetatable({}, c)
        if o.init then o:init(...) end
        return o
    end
    return c
end
class = class_of
implements = function() end
table.tostring = tostring
Log = {error = function(...) error(string.format(select(2, ...), select(3, ...))) end, warning = print}
local function load_game(path)
    local file = assert(io.open(root .. "/" .. path .. ".lua", "rb"))
    local text = file:read("*all"):gsub("^\239\187\191", "")
    file:close()
    return assert(loadstring(text, "@" .. path))()
end
package.loaded["scripts/foundation/utilities/priority_queue"] = class_of()
local Promise = load_game("scripts/foundation/utilities/promise")
Promise._check_delayed = function() end
package.loaded["scripts/foundation/utilities/promise"] = Promise

local now, network, posted, backend_regions = 0
Managers = {
    ping = {ping = function(_, timeout, targets)
        local results, wait = {}, 0
        for _, target in ipairs(targets) do
            local latency = network(target)
            if latency > timeout then latency = -1 end
            results[target] = {latency = latency, failed = false}
            wait = math.max(wait, latency == -1 and timeout or latency)
        end
        now = now + wait
        return Promise.resolved(results)
    end},
    backend = {title_request = function(_, path, options)
        if path == "/matchmaker/regions" then return Promise.resolved({body = {regions = backend_regions}}) end
        posted = options.body.latencyList
        return Promise.resolved({body = {reefName = "reef"}})
    end},
}
local setting
local mod = {
    get = function() return setting end, info = function() end, warning = error,
    hook = function(_, object, method, handler)
        local original = object[method]
        object[method] = function(...) return handler(original, ...) end
    end,
}
local RegionLatency = load_game("scripts/backend/region_latency")
package.loaded["scripts/backend/region_latency"] = RegionLatency
assert(Region.install(mod, false, function() return now end))
local function start(mode)
    setting, now, posted = mode, 0, nil
    local result
    RegionLatency:new():matchmaker_regions():next(function(value) result = value end)
    for _ = 1, 100 do Promise.update(0, 0) end
    assert(result and posted == result.region_latencies and result.preferred_reef == "reef")
    local by_name = {}
    for _, entry in ipairs(posted) do by_name[entry.region] = entry end
    return by_name, now
end
local function fields(entry)
    local names = {}
    for key, value in pairs(entry) do
        names[#names + 1] = key
        if type(value) == "table" and value.sent then
            for name in pairs(value) do names[#names + 1] = key .. "." .. name end
        end
    end
    table.sort(names)
    return table.concat(names, ",")
end

-- Same fields for a live, a fast and a silent target, and stock values for silence.
backend_regions = {
    {region = "eu", reefs = {"eu"}, pingTarget = "eu", fastPingTarget = "eu-fast"},
    {region = "us", reefs = {"us"}, pingTarget = "us"},
    {region = "dead", reefs = {"dead"}, pingTarget = "dead"},
}
local base = {eu = 0.03, ["eu-fast"] = 0.025, us = 0.11, dead = 9}
network = function(target) return base[target] end
local stock, stock_time = start("never")
local fast, fast_time = start("always")
for name, entry in pairs(stock) do
    assert(fields(entry) == fields(fast[name]), name)
    assert(entry.latency == fast[name].latency and entry.fast_latency == fast[name].fast_latency)
end
for _, result in ipairs({stock, fast}) do
    local dead = result.dead
    assert(dead.latency == -1 and dead.stats.median == -1 and dead.stats.min == -1 and dead.stats.max == -1 and
        dead.stats.avg == -1 and dead.stats.jitter == -1 and dead.stats.diff_min_max == -1)
    assert(dead.stats.sent == dead.stats.lost)
end
assert(stock.dead.stats.sent == 10 and fast.dead.stats.sent == 2 and fast.eu.stats.sent == 5)
print(string.format("one silent target: stock_s=%.2f fast_s=%.2f", stock_time, fast_time))

-- Seeded starts with noisy latencies (exponential tail, 1 per cent loss).
math.randomseed(1)
local function noisy(target)
    if target == "dead" or math.random() < 0.01 then return 9 end
    return base[target] - 0.004 * math.log(1 - math.random())
end
local function best(result)
    local name, low
    for region, entry in pairs(result) do
        if entry.latency ~= -1 and (not low or entry.latency < low) then name, low = region, entry.latency end
    end
    return name
end
network = noisy
backend_regions[1].fastPingTarget = nil
for _, gap in ipairs({1, 2, 5, 10, 20}) do
    base.us = base.eu + gap / 1000
    local starts, wrong, shift, jitter, spread = 1000, {never = 0, always = 0}, 0, {never = 0, always = 0}, {never = 0, always = 0}
    for _ = 1, starts do
        local median = {}
        for _, mode in ipairs({"never", "always"}) do
            local result = start(mode)
            if best(result) ~= "eu" then wrong[mode] = wrong[mode] + 1 end
            median[mode] = result.eu.latency
            jitter[mode] = jitter[mode] + result.eu.stats.jitter / starts
            spread[mode] = spread[mode] + result.eu.stats.diff_min_max / starts
        end
        shift = shift + math.abs(median.never - median.always) / starts
    end
    print(string.format(
        "gap_ms=%d not_nearest stock=%.1f%% fast=%.1f%% median_shift_ms=%.1f jitter_ms=%.1f/%.1f min_max_ms=%.1f/%.1f",
        gap, wrong.never * 100 / starts, wrong.always * 100 / starts, shift,
        jitter.never, jitter.always, spread.never, spread.always))
    if gap >= 10 then assert(wrong.always <= starts * 0.01, "the short check changes a clear choice") end
end
print("region_ping_stock_contract=pass")
