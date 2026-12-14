-- xread/core/poll.lua
-- 0.6.244：轮询骨架唯一实现。此前 7 处「自己 schedule 自己直到条件满足」的写法
-- （子进程等待、封面落盘、更新检查）每处都复制一遍 scheduleIn 递归，且「结束条件」
-- 散在 closure 的多个 return 上。这里只统一骨架，不改各现场的业务判定：
--   step 返回 truthy → 继续按 interval 排下一次；返回假 → 停止。
-- 首跳延迟可与后续间隔不同（有的现场第一次探得更早），故留 first 参数。
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")

local M = {}

function M.every(interval, step, first)
    local function tick()
        -- 0.6.259：step 抛错就结束本轮轮询（已经在 Err 里留了号 + traceback），
        -- 不再让异常从定时器回调冒到 UIManager —— 那会弹错误框并拆阅读器。
        local ok, cont = Err.safe("misc", "poll.step", nil, step)
        if ok and cont then
            UIManager:scheduleIn(interval, tick)
        elseif not ok then
            -- 出错即停，避免同一处错误每隔 interval 刷一次日志
            return
        end
    end
    UIManager:scheduleIn(first or interval, tick)
end

return M
