-- xread/core/queue_guard.lua
-- 0.7.94：KOReader 的 UIManager:schedule 只在 dbg 构建里校验 action，
-- release 构建下若有外部模块以 nil/非函数调度延时任务，会在 _checkTasks
-- 执行 task.action(...) 时直接把整个阅读器打崩。
-- 这里给调度入口加一层极轻量护栏：非法 action 丢弃并记录 traceback，合法任务原样放行。
local UIManager = require("ui/uimanager")
local logger = require("logger")
local M = {}
local function callable(value)
    if type(value) == "function" then return true end
    if type(value) == "table" then
        local mt = getmetatable(value)
        return type(mt) == "table" and type(mt.__call) == "function"
    end
    return false
end
function M.install()
    if rawget(UIManager, "_xread_schedule_guarded") then return false end
    local original = rawget(UIManager, "schedule")
    if type(original) ~= "function" then return false end
    rawset(UIManager, "_xread_schedule_guarded", true)
    local dropped = 0
    rawset(UIManager, "schedule", function(self, sched_time, action, ...)
        if not callable(action) then
            dropped = dropped + 1
            if dropped <= 3 then
                local tb = debug and debug.traceback and debug.traceback("", 2) or ""
                tb = tostring(tb):gsub("stack traceback:", "schedule caller:")
                pcall(function()
                    logger.warn(string.format(
                        "[XRead][QueueGuard] invalid scheduled action type=%s dropped=%d\n%s",
                        type(action), dropped, tb))
                end)
            end
            return
        end
        return original(self, sched_time, action, ...)
    end)
    return true
end
return M