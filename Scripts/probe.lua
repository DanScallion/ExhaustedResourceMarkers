-- Temporary read-only callback probe. Remove after identifying reliable events.
local M = {}
local seen = setmetatable({}, { __mode = "k" })
local hooked, inspected, lastEvent = {}, {}, {}
local hookCount, attempts = 0, 0
local function log(message) print("[ERM Probe] " .. message .. "\n") end

function M.observe(entry, kind, state, location)
    local previous = seen[entry]
    seen[entry] = state
    if previous ~= nil and previous ~= state then
        log(string.format("%s (%.0f, %.0f, %.0f) %s -> %s",
            kind, location.x, location.y, location.z, tostring(previous), tostring(state)))
    end
end

local function inspect(class)
    for depth = 1, 8 do
        if not class or not class:IsValid() then return end
        local name = class:GetFullName()
        if inspected[name] then return end
        inspected[name] = true
        class:ForEachFunction(function(fn)
            local full = fn:GetFullName()
            local lower = (full:match(":([^:]+)$") or ""):lower()
            local relevant = lower:find("damage", 1, true) or lower:find("respawn", 1, true)
                or lower:find("harvest", 1, true) or lower:find("destroy", 1, true)
                or lower:find("changestate", 1, true)
            local path = full:match("^Function (.+)$")
            if relevant and path and not hooked[path] and hookCount < 24 then
                local ok, err = pcall(RegisterHook, path, function()
                    local time = os.time()
                    if not lastEvent[path] or time - lastEvent[path] >= 5 then
                        lastEvent[path] = time
                        log("callback " .. path)
                    end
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
