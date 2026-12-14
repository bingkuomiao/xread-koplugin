-- xread.koplugin/xread/core/wall_clock.lua
-- 统一的「墙钟」时间源（0.6.184）。
-- os.clock() 是进程 CPU 时间：阅读器大部分时间在等待 I/O 和画图，CPU 时间几乎不走，
-- 拿它做 1.5~2s 的去重/防重入窗口，实际窗口会变成几十秒甚至几分钟，
-- 用户连点、二次长按、重开面板都可能被静默吞掉（0.6.170/0.6.172 两次踩过）。
-- ffiutil.gettime() 返回 (秒, 微秒)，是真正的墙钟，精度也够做亚秒窗口。
local Safe = require("xread.core.err").scope("wallclock")
local M = {}

function M.now()
    local ffiutil = require("ffi/util")
    local ok, sec, usec = Safe.safe(function()
        local s, u = ffiutil.gettime()
        return s, u
    end)
    if ok and sec then
        return (tonumber(sec) or 0) + (tonumber(usec) or 0) / 1000000
    end
    return os.time()
end

return M
