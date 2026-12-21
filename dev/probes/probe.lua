-- Temporary read-only callback probe. Remove after identifying reliable events.
local M = {}
local listener
function M.setListener(fn) listener = fn end
local function log(message) print("[ERM Probe] " .. message .. "\n") end
local seen = setmetatable({}, { __mode = "k" })
local hooked, inspected, lastEvent = {}, {}, {}
local hookCount, attempts, eventKeys = 0, 0, 0
local pending, totals = {}, { matched = 0, unmatched = 0, missed = 0 }
local rockSamples, callbacks, lastReport = 0, 0, 0
local function cell(x, y)
    return math.floor(x / 500) .. ":" .. math.floor(y / 500)
end
local function queueEvent(path, x, y, z)
    local expected = path:find("BroadcastPlayRespawnFX", 1, true) and "occupied"
        or path:find("BroadcastDestroyPoolableObjectWithDestroyFX", 1, true) and "depleted"
    if not expected then return end
    local key = cell(x, y)
    local bucket = pending[key] or {}
    pending[key] = bucket
    if #bucket < 16 then
        bucket[#bucket + 1] = { x = x, y = y, z = z, state = expected, at = os.time() }
    end
end
local function compare(location, state)
    local cx, cy = math.floor(location.x / 500), math.floor(location.y / 500)
    for dx = -1, 1 do
        for dy = -1, 1 do
            local bucket = pending[(cx + dx) .. ":" .. (cy + dy)]
            if bucket then
                for i = #bucket, 1, -1 do
                    local e = bucket[i]
                    if e.state == state and (e.x-location.x)^2 + (e.y-location.y)^2 + (e.z-location.z)^2 <= 300^2 then
                        totals.matched = totals.matched + 1
                        table.remove(bucket, i)
                        return true
                    end
                end
            end
        end
    end
    return false
end
function M.report()
    local time = os.time()
    for key, bucket in pairs(pending) do
        for i = #bucket, 1, -1 do
            if time - bucket[i].at > 60 then
                totals.unmatched = totals.unmatched + 1
                table.remove(bucket, i)
            end
        end
        if #bucket == 0 then pending[key] = nil end
    end
    if time - lastReport < 15 then return end
    lastReport = time
    log(string.format("comparison rocks_scanned=%d rock_callbacks=%d matched=%d expired=%d scan_transitions_without_event=%d",
        rockSamples, callbacks, totals.matched, totals.unmatched, totals.missed))
    totals = { matched = 0, unmatched = 0, missed = 0 }
    rockSamples, callbacks = 0, 0
end
local targets = {
    OnDamaged = true,
    BroadcastDestroyPoolableObjectWithDestroyFX = true,
    BroadcastPlayRespawnFX = true,
}


function M.observe(entry, kind, state, location)
    local previous = seen[entry]
    seen[entry] = state
    if kind == "rock" then
        rockSamples = rockSamples + 1
        local matched = compare(location, state)
        if previous ~= nil and previous ~= state and not matched then totals.missed = totals.missed + 1 end
    end
    if previous ~= nil and previous ~= state then
        log(string.format("%s (%.0f, %.0f, %.0f) %s -> %s",
            kind, location.x, location.y, location.z, tostring(previous), tostring(state)))
    end
end

-- Read the hook context while it is valid. Do not retain the UObject.
local function describeContext(context)
    local object = context:get()
    if not object or not object:IsValid() then return nil end
    local class = object:GetClass():GetFName():ToString()
    local position = object:K2_GetActorLocation()
    if not position then return nil end
    return class, position.X, position.Y, position.Z
end

local function recordCallback(path, context)
    local ok, class, x, y, z = pcall(describeContext, context)
    if not ok or not class or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        local key, time = path .. ":unknown", os.time()
        if not lastEvent[key] or time - lastEvent[key] >= 5 then
            lastEvent[key] = time
            log("callback " .. path .. " context unavailable")
        end
        return
    end
    local key = string.format("%s:%s:%.0f:%.0f:%.0f", path, class, x, y, z)
    local time = os.time()
    if lastEvent[key] and time - lastEvent[key] < 5 then return end
    eventKeys = eventKeys + 1
    if eventKeys > 4096 then lastEvent, eventKeys = {}, 1 end
    lastEvent[key] = time
    if class:find("DamagableRock", 1, true) then
        callbacks = callbacks + 1
        queueEvent(path, x, y, z)
        if listener and (path:find("BroadcastPlayRespawnFX", 1, true)
            or path:find("BroadcastDestroyPoolableObjectWithDestroyFX", 1, true)) then
            listener(x, y, z, path)
        end
    end
    log(string.format("callback %s class=%s position=(%.0f, %.0f, %.0f)", path, class, x, y, z))
end

local function inspect(class)
    for depth = 1, 8 do
        if not class or not class:IsValid() then return end
        local name = class:GetFullName()
        if inspected[name] then return end
        inspected[name] = true
        class:ForEachFunction(function(fn)
            local full = fn:GetFullName()
            local relevant = targets[full:match(":([^:]+)$")] == true
                and full:find("/Script/Pal.PalMapObject:", 1, true) ~= nil
            local path = full:match("^Function (.+)$")
            if relevant and path and not hooked[path] and hookCount < 24 then
                local ok, err = pcall(RegisterHook, path, function(context)
                    recordCallback(path, context)
                end)
                if ok then
                    hooked[path] = true
                    hookCount = hookCount + 1
                    log("hooked candidate " .. path)
                else
                    log("hook unavailable " .. path .. " " .. tostring(err))
                end
            end
        end)
        class = class:GetSuperStruct()
    end
end

local classes = { "PalFoliageInstance", "PalMapObjectSpawnerBase",
    "BP_MapObject_DamagableRock0002_C", "BP_MapObject_DamagableRock0003_C",
    "BP_MapObject_DamagableRock0006_C" }
local function discover()
    attempts = attempts + 1
    for _, name in ipairs(classes) do
        local ok, err = pcall(function()
            local object = FindFirstOf(name)
            if object and object:IsValid() then inspect(object:GetClass()) end
        end)
        if not ok then log("inspection failed " .. name .. ": " .. tostring(err)) end
    end
    if attempts < 12 and hookCount < 24 then
        ExecuteInGameThreadWithDelay(15000, discover)
    else
        log("discovery finished, candidate hooks=" .. hookCount)
    end
end
ExecuteInGameThreadWithDelay(15000, discover)
return M
