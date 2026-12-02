-- xread.koplugin/xread/perf.lua
-- 性能采样口（只在 XREAD_PERF=1 时输出，其余时候零副作用）。
--
-- 为什么自己做而不是看 logger 时间戳：
--   · 模拟器/真机 stdout 通过管道重定向时是块缓冲，墙钟时间戳会整段挤在一起，
--     分不清「哪一行花了几百毫秒」；
--   · 所以每个采样点自己在进程内用 socket.gettime（毫秒精度）算差值，
--     直接把 ms 打进日志行，落盘顺序不影响读数。
--
-- 除 CPU 时间外，还统计 e-ink 真正贵的东西：`UIManager:setDirty` 的调用次数。
-- 一次 "full" 在 PW3 上是 300~500ms 的物理黑白闪，比任何 Lua 计算都贵一个量级；
-- 所以「一次交互闪了几次」比「Lua 花了多少 ms」更能解释用户感知的卡顿。
--
-- 用法：
--   local Perf = require("xread.perf")
--   Perf.begin("open_book")     -- 记起点
--   Perf.finish("open_book")    -- 打 [XREAD_PERF] open_book ms=123.4 mem_kb=8123 ui=1 full=0
--   Perf.mark("catalog_shown")  -- 只打当前时刻 + 内存 + 累计刷新次数
-- 输出前缀固定 [XREAD_PERF]，不会干扰 [XREAD_AUTOTEST] 的断言。

local M = {}

local function enabled()
    return os.getenv("XREAD_PERF") == "1"
end

local function now()
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.clock()
end

local function emit(fmt, ...)
    local ok, line = pcall(string.format, fmt, ...)
    if not ok then return end
    print("[XREAD_PERF] " .. line)
    pcall(function() io.stdout:flush() end)
end

-- ---------- setDirty 计数（e-ink 物理刷新成本） ----------
M.paint = { ui = 0, full = 0, partial = 0, flush = 0 }

local function installPaintCounter()
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not ok or not UIManager or UIManager._xread_perf_patched then return end
    UIManager._xread_perf_patched = true
    local orig = UIManager.setDirty
    if type(orig) ~= "function" then return end
    UIManager.setDirty = function(self, widget, mode, ...)
        local m = mode or "ui"
        if m == "full" then
            M.paint.full = M.paint.full + 1
        elseif m == "partial" then
            M.paint.partial = M.paint.partial + 1
        else
            M.paint.ui = M.paint.ui + 1
        end
        return orig(self, widget, mode, ...)
    end
    local orig_flush = UIManager.forceRePaint
    if type(orig_flush) == "function" then
        UIManager.forceRePaint = function(self, ...)
            M.paint.flush = M.paint.flush + 1
            return orig_flush(self, ...)
        end
    end
end

--- 重置刷新计数（测「某一次交互」时用）
function M.reset_paint()
    M.paint.ui, M.paint.full = 0, 0
    M.paint.partial, M.paint.flush = 0, 0
end

local function paint_suffix()
    return string.format("ui=%d full=%d partial=%d flush=%d",
        M.paint.ui, M.paint.full, M.paint.partial, M.paint.flush)
end

local started = {}
--- 当前正在跑的采样段名（卡顿看门狗把它打出来，用来定位「卡在哪一步」）
M.current = "-"

--- 开始一段计时（同 key 重复 begin 会覆盖起点）
function M.begin(key)
    if not enabled() then return end
    installPaintCounter()
    started[key] = now()
    M.current = tostring(key)
end

--- 结束计时并输出；note 原样附加在行尾
function M.finish(key, note)
    if not enabled() then return end
    local s = started[key]
    if not s then return end
    started[key] = nil
    if M.current == tostring(key) then M.current = "-" end
    emit("%s ms=%.1f mem_kb=%.0f %s %s", tostring(key), (now() - s) * 1000,
        collectgarbage("count"), paint_suffix(), note and tostring(note) or "")
end

--- 打一个时刻点（不配对），用于跨调用对齐：t 是 epoch 秒（毫秒精度）
function M.mark(name, note)
    if not enabled() then return end
    installPaintCounter()
    emit("%s t=%.3f mem_kb=%.0f %s %s", tostring(name), now(),
        collectgarbage("count"), paint_suffix(), note and tostring(note) or "")
end

-- ---------- 主线程卡顿看门狗 ----------
-- 每 100ms 排一次 tick，记录两次 tick 的实际间隔；>300ms 说明主线程被同步
-- 网络/大文件解码/大循环占住了（e-ink 上就是「点了没反应」的那几秒）。
-- Trapper 协程里的 socket.http 不会让出，所以这类阻塞能被直接抓出来。
local _watching = false

function M.watchdog(threshold_ms)
    if not enabled() or _watching then return end
    local ok_ui, UIManager = pcall(require, "ui/uimanager")
    if not ok_ui or not UIManager then return end
    _watching = true
    local limit = tonumber(threshold_ms) or 300
    -- 起点必须在【第一个 tick 真正跑起来时】才取。init 阶段就取 now() 的话，
    -- KOReader 启动画面 + FileManager 首帧这段时间事件循环根本没转，
    -- 首个 tick 会把「开机耗时」当成一次卡顿误报（实测误报 2.5~5s）。
    local last = nil
    local function tick()
        local t = now()
        local gap = last and (t - last) * 1000 or 0
        last = t
        if gap >= limit then
            emit("stall ms=%.0f mem_kb=%.0f %s phase=%s", gap, collectgarbage("count"),
                paint_suffix(), tostring(M.current))
        end
        UIManager:scheduleIn(0.1, tick)
    end
    UIManager:scheduleIn(0.1, tick)
end

--- 标记「当前所处阶段」（不配对、不计时），卡顿看门狗会把它一起打出来
function M.phase(name)
    if not enabled() then return end
    M.current = tostring(name)
end

--- 当前内存（KB，Lua 堆），诊断用
function M.mem_kb()
    return collectgarbage("count")
end

return M
