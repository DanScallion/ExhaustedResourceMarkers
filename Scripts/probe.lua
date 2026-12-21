-- Temporary read-only callback probe. Remove after identifying reliable events.
local M = {}
local seen = setmetatable({}, { __mode = "k" })
local hooked, inspected, lastEvent = {}, {}, {}
local hookCount, attempts, eventKeys = 0, 0, 0
local targets = {
    OnDamaged = true,
    BroadcastDestroyPoolableObjectWithDestroyFX = true,
    BroadcastPlayRespawnFX = true,
}
local function log(message) print("[ERM Probe] " .. message .. "\n") end

function M.observe(entry, kind, state, location)
    local previous = seen[entry]
    seen[entry] = state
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
