-- xread/core/idle.lua
-- 0.7.17：把「全盘扫」类后台回收排到空闲期再跑。
--
-- 0.7.15 给额度回收加的 30s 冷却（TRIM_COOL）只是「慢过一次就 30s 别再扫」的被动降频：
-- 真正慢的那一次仍旧在主线程、和用户操作同一帧里把目录扫完（关书回书架、预取连落
-- 几话都会撞上）。这里补的是正向条件：距上一次输入满 quiet 秒、或者这一笔已经等满
-- max_wait 秒（防饿死——一直翻页不能永远不回收），二者满足其一才放行。
--
-- 空闲信号只有一个来源：UIManager 每收到输入就 execute("InputEvent")（AutoSuspend
-- 记「最后一次操作」用的也是它）。首次排队时装一次钩子，之后只更新时间戳，零开销。
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local Err = require("xread.core.err")
local Safe = Err.scope("idle")
local M = {}
local hooked = false
local last_input = 0
local frame_no = 0
--- 单调时钟（秒）。取不到就退回 os.time（绝对秒；此时 last_input=0 → 视为早已空闲）。
local function clock()
    local ok, v = Safe.probe(function() return UIManager:getElapsedTimeSinceBoot() end)
    if ok and tonumber(v) then return tonumber(v) end
    return os.time()
end
local function ensure_hook()
    if hooked then return end
    hooked = true
    Safe.probe(function()
        UIManager.event_hook:register("InputEvent", function()
            last_input = clock()
            frame_no = frame_no + 1
        end)
    end)
end
--- 0.7.18：当前输入帧号（每次 InputEvent 钩子 +1）。
-- 同一批积压输入共享一个帧号；TapBox 的跨控件去重据此收窄到「同帧」，
-- 快设备/自动化里正常连点不同控件（各自独立输入帧）不再被吞。
function M.frame()
    ensure_hook()
    return frame_no
end
--- 距上一次输入的秒数（从未有输入时 = 开机以来秒数）。
function M.quiet_for()
    return clock() - (tonumber(last_input) or 0)
end
--- 纯判定：这一拍放不放行（与其它判定同风格，可单测）。
-- @param quiet_s 距上次输入的秒数；waited_s 本笔已排队的秒数
-- @param opts { quiet=1.5, max_wait=30 }
-- @return "run" | "wait"（非法值按 0 处理：都不满足 → wait，等下一拍）
function M.due(quiet_s, waited_s, opts)
    opts = opts or {}
    local quiet = tonumber(opts.quiet) or 1.5
    local max_wait = tonumber(opts.max_wait) or 30
    local q = tonumber(quiet_s) or 0
    local w = tonumber(waited_s) or 0
    if q >= quiet then return "run" end
    if w >= max_wait then return "run" end
    return "wait"
end
local since = {}   -- key → 第一次排队时刻（重排时保留，max_wait 才能按「第一次请求」算）
--- 排队到空闲期执行 fn。同 key 再排会替换 fn（撤旧拍），但 max_wait 的起算点不变，
--- 免得「一直在预取、每落一话都重排一次」把等待时间无限刷新导致全局回收饿死。
-- @param opts { quiet=1.5, max_wait=30, step=0.5, first=step }
function M.schedule(key, fn, opts)
    opts = opts or {}
    key = tostring(key or "idle")
    ensure_hook()
    local step = tonumber(opts.step) or 0.5
    local scope = opts.scope or Timer.app_scope()
    since[key] = since[key] or clock()
    local t0 = since[key]
    local function tick()
        local quiet = M.quiet_for()
        local waited = clock() - t0
        if M.due(quiet, waited, opts) == "run" then
            since[key] = nil
            fn()
            return
        end
        Timer.after(key, step, tick, scope)
    end
    Timer.after(key, tonumber(opts.first) or step, tick, scope)
end
--- 撤销排队（流程关闭时用）。
function M.cancel(key)
    key = tostring(key or "idle")
    since[key] = nil
    Timer.cancel(key)
end
return M
