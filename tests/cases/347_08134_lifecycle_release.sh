#!/bin/bash
# TC-347 0.8.134：Lifecycle 释放链路专项验收
# 覆盖：兄弟 child 全关闭、cleanup 异常隔离、remove_cleanup、Timer 裸 key/自然结束、
# Poll 停止与自然结束、Subproc watchPid/track、AsyncHttp 取消、scope 关闭无残留。
CASE_ID="347_08134_lifecycle_release"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-347 0.8.134 Lifecycle 释放链路"

LTMP="$(mktemp /tmp/xread_lifecycle_release.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
local scheduled = {}
local killed, reaped, removed = {}, {}, {}
local done_marks = {}
local logger = { info=function() end, warn=function() end, dbg=function() end, err=function() end }
package.loaded["logger"] = logger
package.loaded["gettext"] = function(s) return s end
package.loaded["ltn12"] = { sink = { table = function(t) return t end } }
package.loaded["ffi/util"] = {
    runInSubProcess = function() return 9001 end,
    isSubProcessDone = function(pid, wait)
        if wait then reaped[#reaped + 1] = pid; return true end
        if done_marks[pid] then
            done_marks[pid] = nil
            return true
        end
        return false
    end,
    terminateSubProcess = function(pid) killed[#killed + 1] = pid end,
    sleep = function() end,
}
local UIManager = {}
function UIManager:scheduleIn(delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn }; return fn end
function UIManager:unschedule(fn)
    for i = #scheduled, 1, -1 do if scheduled[i].fn == fn then table.remove(scheduled, i) end end
end
function UIManager:nextTick(fn) fn() end
package.loaded["ui/uimanager"] = UIManager
local L = require("xread.core.lifecycle")
local Timer = require("xread.core.timer")
local Poll = require("xread.core.poll")
local Subproc = require("xread.core.subproc")
local Async = require("xread.net.async_http")
L.attach({ Timer, Poll, Subproc, Async })
L.acquire("app", "app")

-- 1) 父 scope 关闭时所有兄弟 child 都必须关闭
local parent = L.open("page", "page")
local seen = { c1 = 0, c2 = 0, c3 = 0 }
for _, name in ipairs({ "c1", "c2", "c3" }) do
    local c = L.open(name, "task", parent)
    L.add_cleanup(c, function() seen[name] = seen[name] + 1 end)
end
L.close(parent, "test_siblings")
assert(seen.c1 == 1 and seen.c2 == 1 and seen.c3 == 1, "兄弟 child 未全部关闭: " .. tostring(seen.c1) .. "/" .. tostring(seen.c2) .. "/" .. tostring(seen.c3))
assert(not L.alive(parent), "父 scope 关闭后仍存活")

-- 2) cleanup 抛错不能阻断后续 cleanup，active 仍必须清理
local bad = L.open("bad", "task")
local after_ok = false
L.add_cleanup(bad, function() error("boom-cleanup") end)
L.add_cleanup(bad, function() after_ok = true end)
local err_before = L.stats().cleanup_errors
L.close(bad, "test_error")
assert(after_ok, "cleanup 异常阻断了后续清理")
assert(L.stats().cleanup_errors == err_before + 1, "cleanup 异常未计入统计")
assert(L.current("bad") == nil, "异常 cleanup 后 active 未清理")

-- 3) remove_cleanup 立即生效
local rs = L.open("remove", "task")
local ran = false
local ent = L.add_cleanup(rs, function() ran = true end)
assert(L.remove_cleanup(ent) == true, "remove_cleanup 返回值异常")
assert(#rs._cleanups == 0, "remove_cleanup 未立即摘除 entry")
L.close(rs, "test_remove")
assert(not ran, "已摘除的 cleanup 仍被执行")

-- 4) Timer 裸 key 取消与自然触发都要摘除 cleanup
local ts = L.open("ts", "task")
local fired = 0
local k = Timer.after("quick.footer_guard", 5, function() fired = fired + 1 end, ts)
assert(k ~= "quick.footer_guard" and #ts._cleanups == 1, "Timer.after 未登记 scope cleanup")
Timer.cancel("quick.footer_guard")
assert(#ts._cleanups == 0 and not Timer.live(k), "Timer 裸 key 取消未摘除 scoped cleanup")
Timer.after("natural.timer", 1, function() fired = fired + 1 end, ts)
assert(#ts._cleanups == 1, "自然 timer 未登记 cleanup")
local tick = scheduled[#scheduled].fn
tick()
assert(fired == 1 and #ts._cleanups == 0, "Timer 自然触发未摘除 cleanup")
assert(Timer.live("life:" .. tostring(ts.id) .. ":natural.timer") == false, "Timer 自然触发未清 task")

-- 同逻辑 key 跨 scope 取消：裸 key 应取消全部
local ta, tb = L.open("ta", "task"), L.open("tb", "task")
Timer.after("dup.key", 1, function() end, ta)
Timer.after("dup.key", 1, function() end, tb)
assert(#ta._cleanups == 1 and #tb._cleanups == 1, "重复 key timer cleanup 异常")
Timer.cancel("dup.key")
assert(#ta._cleanups == 0 and #tb._cleanups == 0, "裸 key 取消未覆盖同 key 多 scope")

-- 5) Poll 自然结束与主动 stop 都清理
local ps = L.open("ps", "task")
local poll_calls = 0
Poll.every(1, function() poll_calls = poll_calls + 1; return false end, 1, ps)
assert(#ps._cleanups == 1, "Poll.every 未登记 cleanup")
local pf = scheduled[#scheduled].fn
pf()
assert(poll_calls == 1 and #ps._cleanups == 0, "Poll 自然结束未摘除 cleanup")
local stop = Poll.every(1, function() return true end, 1, ps)
assert(#ps._cleanups == 1, "Poll 主动 stop 前 cleanup 缺失")
stop()
assert(#ps._cleanups == 0, "Poll.stop 未摘除 cleanup")

-- 6) Subproc track / watchPid 清理
local ss = L.open("ss", "task")
Subproc.track(8100, "/tmp/xread_lifecycle_release_cleanup.tmp", ss)
assert(#ss._cleanups == 1, "Subproc.track 未登记 cleanup")
L.close(ss, "test_subproc_track")
assert(killed[#killed] == 8100 and reaped[#reaped] == 8100, "Subproc.track scope 关闭未 kill/reap")

local ws = L.open("ws", "task")
local watch_done = false
local cancel_watch = Subproc.watchPid(8101, {
    scope = ws, interval = 0.5, first = 0.5, max_tries = 3,
    on_done = function() watch_done = true end,
})
assert(type(cancel_watch) == "function", "watchPid 未返回 cancel 函数")
assert(#ws._cleanups == 2, "watchPid 未登记清理项")
done_marks[8101] = true
local wf = scheduled[#scheduled].fn
wf()
assert(watch_done, "watchPid 完成未回调")
assert(#ws._cleanups == 0, "watchPid 完成未摘除 cleanup/poll")
assert(reaped[#reaped] == 8101, "watchPid 完成未 reap 子进程")
L.close(ws, "test_subproc_watch")

-- 7) AsyncHttp 取消后摘除自身 cleanup、停止 watch/poll 并回收子进程
local hs = L.open("hs", "task")
local req = Async.get("http://example.invalid/xread", { scope = hs, timeout = 2 }, function() end)
assert(req and req.pid == 9001, "AsyncHttp 未启动子进程")
assert(#hs._cleanups == 3, "AsyncHttp 未登记完整 cleanup/watch/poll: " .. tostring(#hs._cleanups))
req._cancel()
assert(req.cancelled, "AsyncHttp 取消标志未设置")
assert(#hs._cleanups == 0, "AsyncHttp 取消后 cleanup 残留: " .. tostring(#hs._cleanups))
assert(killed[#killed] == 9001 and reaped[#reaped] == 9001, "AsyncHttp 取消未 kill/reap 子进程")

-- 8) Subproc.watch on_poll=false 主动停止时也必须 kill/reap 并摘除 cleanup
local ws2 = L.open("ws2", "task")
Subproc.watch(8102, {
    scope = ws2, path = "/tmp/xread_lifecycle_release_nores.tmp",
    interval = 0.5, first = 0.5, timeout = 5,
    on_poll = function() return false end,
})
assert(#ws2._cleanups == 2, "Subproc.watch 未登记 cleanup/poll")
local w2f = scheduled[#scheduled].fn
w2f()
assert(#ws2._cleanups == 0, "Subproc.watch on_poll=false 后 cleanup 残留")
assert(killed[#killed] == 8102 and reaped[#reaped] == 8102, "Subproc.watch on_poll=false 未 kill/reap")
L.close(ws2, "test_subproc_watch_stop")

-- 9) 所有 scope 已关闭，active 清零
L.close_all("test_end")
assert(L.stats().active == 0, "测试结束仍有活跃 scope: " .. tostring(L.stats().active))
print("lifecycle_release_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "Lifecycle 释放链路单测未通过"

case_finish