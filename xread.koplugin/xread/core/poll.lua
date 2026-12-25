-- xread/core/poll.lua — 统一轮询出口；必须显式传 scope，不再猜测当前 scope。
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")
local M = {}
local LC
function M.set_lifecycle(lc) LC = lc end
local function resolve(scope, tag)
    if LC then return LC.require(scope, tag or "poll"), true end
    if scope and scope.alive then return scope, false end
    if scope == nil then return nil, false end
    return nil, true
end
function M.every(interval, step, first, scope)
    local managed = LC ~= nil
    local resolved, explicit = resolve(scope, "poll.every")
    scope = resolved
    if scope == nil and (managed or explicit) then return end
    if managed and type(step) == "function" then step = LC.bind(scope, step) end
    local stopped, tick, entry = false, nil, nil
    if scope then
        entry = { done = false, fn = function()
            stopped = true
            Err.probe("misc", "poll.cancel", function() UIManager:unschedule(tick) end)
        end }
        scope._cleanups = scope._cleanups or {}
        scope._cleanups[#scope._cleanups + 1] = entry
    end
    tick = function()
        if stopped or (scope and not scope.alive) then return end
        local ok, cont = Err.safe("misc", "poll.step", nil, step)
        if ok and cont then
            if not stopped then UIManager:scheduleIn(interval, tick) end
        else
            if entry then entry.done = true; entry.fn = nil end
            return
        end
    end
    UIManager:scheduleIn(first or interval, tick)
end
return M
