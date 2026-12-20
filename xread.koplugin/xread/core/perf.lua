-- xread.koplugin/xread/core/perf.lua
-- 性能采样口。两层：
--   · 详细采样（begin/finish/mark/seg/flush/watchdog）只在 XREAD_PERF=1 时输出，
--     其余时候零副作用 —— 调性能时自己开环境变量看；
--   · 常开卡顿看门狗（stall_watch，0.7.16）不看环境变量：它只回答「主线程有没有被
--     同步占住 ≥200ms」，一行一条落进诊断日志。用户不会为了报障去开 XREAD_PERF，
--     而「卡住了」这种反馈过去在诊断包里只剩几十秒空白（0.7.14 那次 78s 无日志）。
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
--   local Perf = require("xread.core.perf")
--   Perf.begin("open_book")     -- 记起点
--   Perf.finish("open_book")    -- 打 [XREAD_PERF] open_book ms=123.4 mem_kb=8123 ui=1 full=0
--   Perf.mark("catalog_shown")  -- 只打当前时刻 + 内存 + 累计刷新次数
-- 输出前缀固定 [XREAD_PERF]，不会干扰 [XREAD_AUTOTEST] 的断言。
local Safe = require("xread.core.err").scope("perf")
-- 常开看门狗的自调度走 core/timer：裸 scheduleIn 不可撤、抛错会冒到
-- UIManager:_checkTasks（那条路会弹错误框并拆掉阅读器），定时器在这里是硬规则。
local Timer = require("xread.core.timer")
local M = {}
local function enabled()
    return os.getenv("XREAD_PERF") == "1"
end
local function now()
    local ok, socket = Safe.probe(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.clock()
end
local function emit(fmt, ...)
    local ok, line = Safe.safe(string.format, fmt, ...)
    if not ok then return end
    print("[XREAD_PERF] " .. line)
    Safe.safe(function() io.stdout:flush() end)
end
-- ---------- setDirty 计数（e-ink 物理刷新成本） ----------
M.paint = { ui = 0, full = 0, partial = 0, flush = 0 }
local function installPaintCounter()
    local ok, UIManager = Safe.probe(require, "ui/uimanager")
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
M.current_at = 0
-- 0.7.18（P3）：phase 只是「此刻在哪」的瞬时标记，不配对也不收尾；超过这个秒数
-- 就当它过期显示 "-"，否则常开后 stall 行会永远挂着最后一次 phase 名，误导排查。
local PHASE_TTL = 5
local function phase_now()
    if M.current == "-" then return "-" end
    if (now() - (M.current_at or 0)) > PHASE_TTL then return "-" end
    return tostring(M.current)
end
--- 采样是否开启。调用方要自己跳过计时/计数时用它，别在热路径里反复 getenv。
function M.on() return enabled() end
--- 开始一段计时（同 key 重复 begin 会覆盖起点）
function M.begin(key)
    if not enabled() then return end
    installPaintCounter()
    started[key] = now()
    M.current = tostring(key)
    M.current_at = now()
end
--- 结束计时并输出；note 原样附加在行尾
function M.finish(key, note)
    if not enabled() then return end
    local s = started[key]
    if not s then return end
    started[key] = nil
    if M.current == tostring(key) then
        M.current = "-"
        M.current_at = 0
    end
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
-- ---------- 轻量聚合（高频点用，避免每张卡都 print/flush） ----------
local sums = {}
--- 当前毫秒；未开启性能采样时返回 0，调用方可直接做差。
function M.now_ms()
    if not enabled() then return 0 end
    return now() * 1000
end
--- 累加一次采样，不立即输出。key 由 flush 统一打印。
function M.add(key, ms, note)
    if not enabled() then return end
    local s = sums[key]
    if not s then
        s = { n = 0, total = 0, last = nil }
        sums[key] = s
    end
    ms = tonumber(ms) or 0
    s.n = s.n + 1
    s.total = s.total + ms
    s.last = note or s.last
end
--- seg(key)：同一轮构建内的分段取点器。
--- 每次调用只累加「距上一次取点」的毫秒数，不 print、不 flush；
--- 一轮结束用 flush(key) 打一行。原来的做法是每段一次 Perf.mark（print + flush），
--- 十几段就把 I/O 时间算进了被测量的构建耗时里，既是噪声也是真实开销。
--- @return function(name, note) 取点闭包；未开启性能采样时是空函数
function M.seg(key)
    if not enabled() then return function() end end
    local k = tostring(key)
    local last = now()
    return function(name, note)
        local t = now()
        M.add(k .. "." .. tostring(name), (t - last) * 1000, note)
        last = t
    end
end
--- 输出聚合并清空；用于 build 一轮结束后的单行汇总。
function M.flush(key, note)
    if not enabled() then return end
    local s = sums[key]
    if not s then return end
    sums[key] = nil
    local avg = s.n > 0 and (s.total / s.n) or 0
    emit("%s n=%d ms=%.1f avg=%.1f mem_kb=%.0f %s %s", tostring(key), s.n,
        s.total, avg, collectgarbage("count"), paint_suffix(),
        note and tostring(note) or (s.last and tostring(s.last) or ""))
end
-- ---------- flush_parts(prefix, note)：把同一前缀下的分段累加合成一行，按耗时降序。
--- 用于「一轮构建由十几段组成」的场景：只打一行，既能看总账也能一眼看到大头。
function M.flush_parts(prefix, note)
    if not enabled() then return end
    local p = tostring(prefix)
    local parts, total = {}, 0
    for k, s in pairs(sums) do
        if k:sub(1, #p) == p then
            parts[#parts + 1] = { name = k:sub(#p + 1), ms = s.total }
            total = total + s.total
            sums[k] = nil
        end
    end
    if #parts == 0 then return end
    table.sort(parts, function(a, b) return a.ms > b.ms end)
    local out = {}
    for _, it in ipairs(parts) do
        out[#out + 1] = string.format("%s=%.1f", it.name, it.ms)
    end
    emit("%s n=%d sum=%.1f mem_kb=%.0f %s %s", p, #parts, total,
        collectgarbage("count"), paint_suffix(), table.concat(out, " "))
    if note then emit("%s note=%s", p, tostring(note)) end
end
--- 主线程卡顿看门狗 ----------
-- 每 100ms 排一次 tick，记录两次 tick 的实际间隔；>300ms 说明主线程被同步
-- 网络/大文件解码/大循环占住了（e-ink 上就是「点了没反应」的那几秒）。
-- Trapper 协程里的 socket.http 不会让出，所以这类阻塞能被直接抓出来。
local _watching = false
function M.watchdog(threshold_ms)
    if not enabled() or _watching then return end
    local ok_ui, UIManager = Safe.probe(require, "ui/uimanager")
    if not ok_ui or not UIManager then return end
    _watching = true
    local limit = tonumber(threshold_ms) or 300
    -- 起点必须在【第一个 tick 真正跑起来时】才取。init 阶段就取 now() 的话，
    -- KOReader 启动画面 + FileManager 首帧这段时间事件循环根本没转，
    -- 首个 tick 会把「开机耗时」当成一次卡顿误报（实测误报 2.5~5s）。
    local last = nil
    -- 自动翻页/滚动用例在两次操作之间会主动等 1–3s，Xvfb 下外部抓屏也会让 SDL 停一下；
    -- 这类空档里插件既没有在跑的采样段（M.current == "-"），也没有任何 setDirty 计数变化。
    -- 之前一律记成 stall，性能报告就把这些空窗算成「主线程被占住」。现在只有
    -- 空档期间确有活干（有采样段在跑，或期间发生过重绘）才记 stall，其余记 idle_gap。
    local snap = nil
    local function snap_now()
        local p = M.paint or {}
        return { p.ui or 0, p.full or 0, p.partial or 0, p.flush or 0 }
    end
    local function tick()
        local t = now()
        local gap = last and (t - last) * 1000 or 0
        last = t
        if gap >= limit then
            local cur = snap_now()
            local busy = (phase_now() ~= "-")
            if snap then
                for i = 1, #cur do
                    if cur[i] ~= snap[i] then
                        busy = true
                        break
                    end
                end
            end
            if busy then
                emit("stall ms=%.0f mem_kb=%.0f %s phase=%s", gap, collectgarbage("count"),
                    paint_suffix(), phase_now())
            else
                emit("idle_gap ms=%.0f mem_kb=%.0f %s phase=-", gap, collectgarbage("count"),
                    paint_suffix())
            end
        end
        snap = snap_now()
        UIManager:scheduleIn(0.1, tick)
    end
    UIManager:scheduleIn(0.1, tick)
end
--- 标记「当前所处阶段」（不配对、不计时），卡顿看门狗会把它一起打出来。
--- 0.7.16 起常开（不再看 XREAD_PERF）：常开看门狗落盘的 stall 行带 phase=，
--- 用户日志里也能看出「卡在哪一步」，而不是只有一行毫秒数。
function M.phase(name)
    M.current = tostring(name)
    M.current_at = now()
end
-- ---------- 常开卡顿看门狗（0.7.16） ----------
-- 与上面的 watchdog() 分工：
--   watchdog()    —— XREAD_PERF=1 才跑，100ms 采样，打 [XREAD_PERF] stall / idle_gap，
--                    给「正在调性能」的人看，能分辨空转与真卡；
--   stall_watch() —— 0.7.109 起默认关闭（原 1s 常驻心跳会持续唤醒主线程、增加耗电）；
--                    排查卡顿时设 XREAD_STALL_WATCH=1 或 XREAD_PERF=1 才挂定时器，
--                    只写「主线程被同步占住」这一件事到 xread_debug.log。
--
-- 判定只看三个量（M.stall_rule 是纯函数，单测直接打表）：
--   gap      —— 两拍实际间隔；标称 tick*1000，超出部分就是主线程被占住的时长；
--   painted  —— 空档内是否发生过 setDirty：e-ink 一次 full 物理刷新本就 300~500ms，
--               那是「该慢」不是卡顿，记下来只会把真正的问题淹掉；
--   sleep    —— gap ≥ 10s 当待机/睡醒/外部抓屏（睡醒后第一拍必然是大 gap），丢掉。
-- 剩下的 over ≥ 200ms 才落一行，最多一行/3s、整会话 500 行封顶；
-- 每 60s 若有新增卡顿再补一行 stall_summary —— 即使明细被限流，导出包里也有总账。
local STALL_SLEEP_MS, STALL_LIMIT_MS = 10000, 200
local STALL_GAP_S, STALL_CAP, STALL_SUM_S = 3, 500, 60
local STALL_KEY = "perf.stall"
--- 卡顿判定（纯函数）
--- @param gap_ms 两拍实际间隔（毫秒）
--- @param over_ms gap − 标称间隔（负值按小于阈值处理）
--- @param painted 空档内是否发生过重绘
--- @param opts { sleep_ms = 10000, limit_ms = 200 }
--- @return "stall" | "sleep" | "paint" | nil
function M.stall_rule(gap_ms, over_ms, painted, opts)
    opts = opts or {}
    local sleep_ms = tonumber(opts.sleep_ms) or STALL_SLEEP_MS
    local limit = tonumber(opts.limit_ms) or STALL_LIMIT_MS
    gap_ms, over_ms = tonumber(gap_ms) or 0, tonumber(over_ms) or 0
    if gap_ms >= sleep_ms then return "sleep" end
    if over_ms < limit then return nil end
    if painted then return "paint" end
    return "stall"
end
--- 会话内卡顿累计（诊断用；stall_summary 就是把它念出来）
M.stall = { n = 0, max_ms = 0, total_ms = 0 }
local _stall_on = false
--- 启动卡顿看门狗（幂等；默认按需开启，XREAD_STALL_WATCH=1 / XREAD_PERF=1）
--- @param opts { tick = 1, limit_ms = 200, sleep_ms = 10000, cap = 500 }
--- @return boolean 本次是否新装
function M.stall_watch(opts)
    if _stall_on then return false end
    if type(Timer.after) ~= "function" then return false end
    -- 省电：默认不启动周期心跳，只有显式诊断开关才启用
    if not ((opts and opts.force == true) or os.getenv("XREAD_STALL_WATCH") == "1" or enabled()) then
        return false
    end
    local tick = tonumber(opts and opts.tick) or 1
    -- 阈值可被 XREAD_STALL_MS 覆盖：验收时设 1 就能在快机器上确认「记录链路真的通」
    -- （否则模拟器里很难凑出一次 ≥200ms 的真阻塞）。正常使用不设，走 200ms。
    local limit = tonumber(opts and opts.limit_ms)
        or tonumber(os.getenv("XREAD_STALL_MS")) or STALL_LIMIT_MS
    local sleep_ms = tonumber(opts and opts.sleep_ms) or STALL_SLEEP_MS
    local cap = tonumber(opts and opts.cap) or STALL_CAP
    _stall_on = true
    -- 重绘计数要装：它决定「这次大间隔算不算卡顿」。每 setDirty 只是 4 个整数自增。
    installPaintCounter()
    local function paint_total()
        local p = M.paint
        return (p.ui or 0) + (p.full or 0) + (p.partial or 0) + (p.flush or 0)
    end
    -- 落盘走 logger.warn + "xread " 前缀：settings_log 的分流器只接管这个前缀，
    -- 而 warn 是 rank 1，「警告」档也写 —— 卡顿属降级事实，不该被日志级别过滤掉。
    local function say(fmt, ...)
        local ok_l, logger = Safe.probe(require, "logger")
        if not ok_l or not logger or type(logger.warn) ~= "function" then return end
        Safe.safe(logger.warn, "xread " .. string.format(fmt, ...))
    end
    -- 装上了就记一行：用户日志里能确认「这一版真有看门狗」，
    -- 也顺手把本次阈值写死，避免以后看日志时猜参数。info 级（不是降级事实）。
    local function note(fmt, ...)
        local ok_l, logger = Safe.probe(require, "logger")
        if not ok_l or not logger or type(logger.info) ~= "function" then return end
        Safe.safe(logger.info, "xread " .. string.format(fmt, ...))
    end
    note("stall_watch on tick=%.1fs limit=%.0fms sleep=%.0fs",
        tick, limit, sleep_ms / 1000)
    local last, last_write, sum_at, sum_n = nil, 0, nil, 0
    local seen = paint_total()
    local function record(over, gap)
        local s = M.stall
        s.n = s.n + 1
        s.total_ms = s.total_ms + over
        if over > s.max_ms then s.max_ms = over end
        local t = now()
        -- 封顶与限流都不影响统计：s.n / max / total 照常累计，只是不再写明细行。
        if s.n > cap or (t - last_write) < STALL_GAP_S then return end
        last_write = t
        local p = M.paint
        say("stall over=%.0fms gap=%.0fms phase=%s ui=%d full=%d mem_kb=%.0f",
            over, gap, phase_now(), p.ui or 0, p.full or 0,
            collectgarbage("count"))
    end
    local function summary(t)
        local s = M.stall
        if not sum_at then
            sum_at, sum_n = t, s.n
            return
        end
        if (t - sum_at) < STALL_SUM_S or s.n <= sum_n then return end
        sum_at, sum_n = t, s.n
        say("stall_summary n=%d max=%.0fms total=%.0fms", s.n, s.max_ms, s.total_ms)
    end
    local function tick_fn()
        -- 同一 key 自调度：Timer.after 会先撤上一拍，永远不会叠出两条链。
        local t = now()
        if not last then last = t end
        local gap_ms = (t - last) * 1000
        last = t
        local seen_now = paint_total()
        local painted = seen_now ~= seen
        seen = seen_now
        local over = gap_ms - tick * 1000
        if M.stall_rule(gap_ms, over, painted,
                { sleep_ms = sleep_ms, limit_ms = limit }) == "stall" then
            record(over, gap_ms)
        end
        summary(t)
        Timer.after(STALL_KEY, tick, tick_fn)
    end
    Timer.after(STALL_KEY, tick, tick_fn)
    return true
end
--- 念一遍本次会话的卡顿总账（用户说「卡」时先看这一行）
function M.stall_summary()
    local s = M.stall
    return s.n, s.max_ms, s.total_ms
end
--- 当前内存（KB，Lua 堆），诊断用
function M.mem_kb()
    return collectgarbage("count")
end
return M
