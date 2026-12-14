-- xread/core/timer.lua
-- 0.6.261：给「延时/自调度」装上统一句柄表。此前多数自调度只靠 generation 或 _closed
-- 做逻辑作废，已经排进 UIManager 队列的那一拍没人撤：闭包连同它捕获的 widget 树一直
-- 活到触发为止。0.6.260 的封面补救循环就是这类问题，每回一次首页漏 150–260KB。
-- 约定：同一个 key 再排会先撤旧的一拍；页面关闭按 key 前缀批量撤。
local UIManager = require("ui/uimanager")
local Safe = require("xread.core.err").scope("timer")

local M = {}
local tasks = {}

function M.after(key, delay, fn)
    M.cancel(key)
    local task
    task = function()
        if tasks[key] ~= task then return end
        tasks[key] = nil
        fn()
    end
    tasks[key] = task
    UIManager:scheduleIn(delay, task)
end

-- 0.6.266：widget/实例级定时器需要「每个对象各一套」的 key。用对象地址派生
-- 一次性编号并记在对象上（随对象回收，不占全局表），同一对象同一 tag 复用同一 key。
local next_obj_id = 0
function M.key_for(obj, tag)
    tag = tostring(tag or "t")
    if type(obj) ~= "table" then return tag end
    local ids = obj._xread_timer_ids
    if type(ids) ~= "table" then
        ids = {}
        obj._xread_timer_ids = ids
    end
    local k = ids[tag]
    if not k then
        next_obj_id = next_obj_id + 1
        k = tag .. "#" .. tostring(next_obj_id)
        ids[tag] = k
    end
    return k
end

function M.cancel(key)
    local task = tasks[key]
    if not task then return end
    tasks[key] = nil
    Safe.safe(function() UIManager:unschedule(task) end)
end

function M.cancel_prefix(prefix)
    prefix = tostring(prefix or "")
    local hit = {}
    for k in pairs(tasks) do
        if k:sub(1, #prefix) == prefix then hit[#hit + 1] = k end
    end
    for i = 1, #hit do M.cancel(hit[i]) end
    return #hit
end

function M.live(key)
    return tasks[key] ~= nil
end

return M
