-- xread/core/timer.lua
-- 0.6.261：给「延时/自调度」装上统一句柄表。此前多数自调度只靠 generation 或 _closed
-- 做逻辑作废，已经排进 UIManager 队列的那一拍没人撤：闭包连同它捕获的 widget 树一直
-- 活到触发为止。0.6.260 的封面补救循环就是这类问题，每回一次首页漏 150–260KB。
-- 约定：同一个 key 再排会先撤旧的一拍；页面关闭按 key 前缀批量撤。
--
-- 0.7.3：全仓 47 处裸 scheduleIn 收口到这里，两个入口二选一：
--   * after(key, delay, fn)     —— 同一 key 只需要「最新那一拍」时用（防抖、重建）
--   * fire(prefix, delay, fn)   —— 「delay 后做一次」，key 自动唯一，互不撤销
-- 兜底只写在一个地方（下面的 task）：延时回调抛错不再冒到 UIManager:_checkTasks，
-- 那条路会弹错误框并拆掉阅读器，是 0.6.259 ui/feedback 注释里记的那个坑。
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")
local Safe = Err.scope("timer")
local M = {}
local tasks = {}
function M.after(key, delay, fn)
    M.cancel(key)
    local task
    task = function()
        if tasks[key] ~= task then return end
        tasks[key] = nil
        -- 统一兜底：失败留 E 号 + traceback 后吞掉，控制流不回传。
        -- 调用点自己已经 guard 过的不会重复记日志——Err.safe 见到内层返回的 E 号
        -- 就原样透传，不再补一条 traceback。
        Err.safe("timer", "task:" .. tostring(key), nil, fn)
    end
    tasks[key] = task
    UIManager:scheduleIn(delay, task)
end
-- 0.7.3：一次性的延时任务。key 用 prefix#序号 自动派生，因此同一前缀下的多拍
-- 互不撤销（landing 的 0.25/0.6/1.0/1.5/2.0 五个累进探测点就是靠这个才安全）。
-- 前缀带来的是「可撤」：页面关闭时 cancel_prefix("landing") 一把撤掉全部待触发拍，
-- 不必像以前那样各自把句柄存在 widget 上再逐个 unschedule。
local fire_seq = 0
--- @return string key 需要提前撤销时传给 M.cancel
function M.fire(prefix, delay, fn)
    fire_seq = fire_seq + 1
    local key = tostring(prefix or "fire") .. "#" .. tostring(fire_seq)
    M.after(key, delay, fn)
    return key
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
--- 0.8.13：wall_clock 合并进统一计时模块，去掉 9 处重复 require 边。
--- os.clock() 是 CPU 时间，等待 I/O/绘图时几乎不走；ffiutil.gettime() 才是墙钟。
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
