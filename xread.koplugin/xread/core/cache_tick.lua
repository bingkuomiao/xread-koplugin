-- xread/core/cache_tick.lua
-- 0.6.300：目录灰底轮询的时间策略（纯函数，便于单测）。
--
-- 原来的口径是「2s 一拍，连续 80 拍无变化自停」——合计约 160s。
-- 但灰底真正会变的窗口只有开书后的头二十几秒（预取在写），之后基本静止；
-- 静止期还每 2s 唤醒一次主线程（12 行 stat + 一次签名）没必要。
-- 现在：前 20s 保持 2s 一拍（跟手），之后降到 4s，累计静止满 160s 自停——
-- 观察总时长不变，唤醒次数少一半。
local M = {}

M.ACTIVE = 2.0        -- 秒：开书/刚变化后的间隔
M.SLOW = 4.0          -- 秒：静止期的间隔
M.SLOW_AFTER = 20     -- 秒：静止超过这么久开始降频
M.MAX_IDLE = 160      -- 秒：累计静止满这么久自停（与旧口径 2s×80 相同）

--- 下一拍该等多久
-- @param idle 已经静止了多少秒（有变化时应被重置为 0）
function M.interval(idle)
    if (tonumber(idle) or 0) >= M.SLOW_AFTER then return M.SLOW end
    return M.ACTIVE
end

--- 是否该停（静止超过 MAX_IDLE）
function M.should_stop(idle)
    return (tonumber(idle) or 0) >= M.MAX_IDLE
end

return M
