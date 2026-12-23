-- xread/core/poll.lua
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")
local M = {}
function M.every(interval, step, first, scope)
    if scope and not scope.alive then return end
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
