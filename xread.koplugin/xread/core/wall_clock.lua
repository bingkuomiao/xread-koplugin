-- xread.koplugin/xread/core/wall_clock.lua
-- os.clock() 是进程 CPU 时间：阅读器大部分时间在等待 I/O 和画图，CPU 时间几乎不走，
-- 拿它做 1.5~2s 的去重/防重入窗口，实际窗口会变成几十秒甚至几分钟，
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
