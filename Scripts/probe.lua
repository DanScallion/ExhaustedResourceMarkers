-- Temporary read-only probe. Remove after identifying reliable game events.
local M = {}
local seen = setmetatable({}, { __mode = "k" })
local notifications, lastReport = {}, os.time()

function M.observe(entry, kind, state, location)
    local previous = seen[entry]
    seen[entry] = state
    if previous ~= nil and previous ~= state then
        print(string.format("[ERM Probe] %s (%.0f, %.0f, %.0f) %s -> %s\n",
            kind, location.x, location.y, location.z, tostring(previous), tostring(state)))
    end
end

-- Observe creation notifications for resource actors. Creation alone does
-- not establish that a node was harvested or respawned.
local ok, err = pcall(NotifyOnNewObject, "/Script/Pal.PalMapObject", function(object)
    local success, name = pcall(function() return object:GetFullName() end)
    if not success or not name then return end
    local lower = name:lower()
    if not (lower:find("damagablerock", 1, true) or lower:find("destroyablewall_rock", 1, true)) then return end
    local time = os.time()
    notifications[name] = (notifications[name] or 0) + 1
    if time - lastReport >= 5 then
        for actor, count in pairs(notifications) do
            print(string.format("[ERM Probe] actor created %s count=%d\n", actor, count))
        end
        notifications, lastReport = {}, time
    end
end)
if not ok then print("[ERM Probe] creation notification unavailable: " .. tostring(err) .. "\n") end
return M
