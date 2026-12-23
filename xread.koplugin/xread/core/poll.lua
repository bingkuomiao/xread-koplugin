-- xread/core/poll.lua — 统一轮询出口；未显式传 scope 时自动绑定当前活动 scope。
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")
local M = {}
local LC
function M.set_lifecycle(lc) LC = lc end
local function resolve(scope)
    if LC then return LC.resolve(scope), true end
    if scope and scope.alive then return scope, false end
    if scope == nil then return nil, false end
    return nil, true
end
function M.every(interval, step, first, scope)
    local managed, explicit = LC ~= nil, scope ~= nil
    scope = resolve(scope)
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
            if entry then entry.done = true end
            return
        end
    end
    UIManager:scheduleIn(first or interval, tick)
end
return M
