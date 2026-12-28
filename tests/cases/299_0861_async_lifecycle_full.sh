#!/bin/bash
# TC-299 0.8.61+ 显式异步生命周期协议：
# 1) Timer/Poll/Subproc/AsyncHttp/nextTick 必须显式传 scope，不再按最大 id 猜测当前 scope；
# 2) 多 scope 并存时关闭非归属 scope 不影响任务，关闭归属 scope 撤销任务并丢弃迟到回调；
# 3) 缺少 scope 时 fail-closed 并记录 missing_scope，suspend/resume 仍自动重建 app scope。
CASE_ID="299_0861_async_lifecycle_full"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-299 0.8.61+ 显式异步生命周期协议"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PYINNER"
import os, re
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)
life = read("core/lifecycle")
for token in ("function M.resolve(scope)", "function M.require(scope, tag)",
              "function M.task(key, parent)", "function M.app()",
              "function M.next_tick(fn, scope)", "function M.attach(deps)", "function M.resume()"):
    assert token in life, f"lifecycle 缺少统一协议接口: {token}"
assert "pick_scope" not in life, "lifecycle 仍残留 pick_scope 隐式选择"
assert "current_scope" not in life, "lifecycle 仍残留 current_scope 隐式协议"
assert "if scope == nil then return nil end" in life, "Lifecycle.resolve(nil) 必须返回 nil"
for rel, tokens in {
    "core/timer.lua": ("set_lifecycle", "LC.require(scope", "LC.next_tick", "LC.bind", "function M.app_scope()", "function M.book_scope()"),
    "core/poll.lua": ("set_lifecycle", "LC.require(scope", "LC.bind"),
    "core/subproc.lua": ("set_lifecycle", "LC.require(scope", "function M.track(pid, path, scope)", "bind_cb(scope, opts.on_result)", "bind_cb(scope, opts.on_fail)"),
    "net/async_http.lua": ("set_lifecycle", "LC.require(opts.scope", "LC.bind(scope, callback)"),
    "core/err.lua": ("function Err.next_tick(fn, scope)", "S.next_tick"),
}.items():
    text = read(rel)
    for token in tokens:
        assert token in text, f"{rel} 缺少异步协议接入: {token}"
prod = list((plugin / "xread").rglob("*.lua")) + [C.resolve_path("main", plugin)]
raw_sched, raw_tick = [], []
for p in prod:
    rel = str(p.relative_to(plugin)).replace(os.sep, "/")
    key = rel[len("xread/"):-len(".lua")] if rel.startswith("xread/") and rel.endswith(".lua") else rel[:-len(".lua")] if rel.endswith(".lua") else rel
    text = p.read_text(encoding="utf-8")
    if re.search(r"UIManager:scheduleIn\s*\(", text) and key not in ("core/timer", "core/poll"):
        raw_sched.append(rel)
    if re.search(r"UIManager:nextTick\s*\(", text) and key not in ("core/lifecycle", "core/err"):
        raw_tick.append(rel)
assert not raw_sched, f"仍有裸 scheduleIn: {raw_sched}"
assert not raw_tick, f"仍有裸 nextTick: {raw_tick}"
direct_allowed = {"core/subproc", "book/book_export", "feature/cache/pack"}
tracked = {
    "cache/cover_pipeline": "services.subproc.track(pid, res_path, Timer.app_scope())",
    "feature/cache/cache_ops": "services.subproc.track(pid, prog_file, task_scope)",
    "feature/cache/comic_open": "services.subproc.track(pid",
    "feature/cache/comic_open_prefetch": "services.subproc.track(pid",
    "feature/cache/download": "services.subproc.track(pid, prog_file, task_scope)",
    "panels/feedback": "Subproc.track(pid, nil, scope)",
    "session/bg_cache": "scope._cleanups",
    "session/open_book": "L.add_cleanup(scope",
    "session/prefetch": "L.add_cleanup(book_scope",
}
for p in prod:
    rel = str(p.relative_to(plugin)).replace(os.sep, "/")
    key = rel[len("xread/"):-len(".lua")] if rel.startswith("xread/") and rel.endswith(".lua") else rel[:-len(".lua")] if rel.endswith(".lua") else rel
    text = p.read_text(encoding="utf-8")
    if re.search(r"runInSubProcess\s*,\s*function", text):
        assert key in direct_allowed or key in tracked, f"直接 fork 未纳入生命周期: {rel}"
        if key in tracked:
            assert tracked[key] in text, f"{rel} 直接 fork 缺少登记标记 {tracked[key]}"
main = C.read_text("main", plugin)
assert "Lifecycle.acquire(\"app\", \"app\")" in main, "main 未创建 app scope"
assert "Lifecycle.attach" in main and "package.loaded[\"xread.core.poll\"]" in main, "main 未装配生命周期协议"
assert "SHARED.services.subproc" in main, "main 未注册 subproc 服务"
assert "WallClock.app_scope()" in main, "warmup 未走 app scope"
print("async_lifecycle_static=PASS")
PYINNER
[ "$?" -eq 0 ] || fail "异步生命周期静态契约未通过"

LTMP="$(mktemp /tmp/xread_async_lifecycle.XXXXXX.lua)"
trap "rm -f \"$LTMP\"" EXIT
cat >"$LTMP" <<"LUAINNER"
package.path = "./?.lua;" .. package.path
local scheduled, ticks, killed = {}, {}, {}
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end, err=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ltn12"] = { sink = { table = function() return function() end end } }
package.loaded["ffi/util"] = {
    runInSubProcess = function() return 999 end,
    isSubProcessDone = function() return false end,
    terminateSubProcess = function(pid) killed[#killed + 1] = pid end,
    sleep = function() end,
}
local UIManager = {}
function UIManager:scheduleIn(delay, fn)
    scheduled[#scheduled + 1] = { delay = delay, fn = fn }
    return fn
end
function UIManager:unschedule(fn)
    for i = #scheduled, 1, -1 do if scheduled[i].fn == fn then table.remove(scheduled, i) end end
end
function UIManager:nextTick(fn) ticks[#ticks + 1] = fn end
package.loaded["ui/uimanager"] = UIManager
local L = require("xread.core.lifecycle")
local Timer = require("xread.core.timer")
local Poll = require("xread.core.poll")
local Subproc = require("xread.core.subproc")
local Async = require("xread.net.async_http")
local Err = require("xread.core.err")
L.attach({ Timer, Poll, Subproc, Async })
L.acquire("app", "app")
local home = L.open("home", "home")
local book = L.open("book", "book")  -- 故意让 book.id > home.id，验证不再选最大 id
assert(L.current_scope == nil, "仍暴露 current_scope 隐式入口")
assert(L.resolve(nil) == nil, "resolve(nil) 必须返回 nil")

-- 隐式调用必须被拒绝并计数
local missing0 = L.stats().missing_scope
Timer.after("implicit.timer", 1, function() end); assert(#scheduled == 0, "无 scope Timer 仍被调度")
Poll.every(0.2, function() return true end); assert(#scheduled == 0, "无 scope Poll 仍被调度")
L.add_cleanup(nil, function() end)
assert(L.stats().missing_scope >= missing0 + 2, "缺 scope 未计入 missing_scope")

local fired, cleaned, ticked, async_cb, book_fired = 0, 0, 0, 0, 0
-- home 任务在 book(max id) 存活时仍显式绑定 home
Timer.after("home.timer", 1, function() fired = fired + 1 end, home)
assert(#scheduled == 1, "显式 home Timer 未调度")
local stale_home_task = scheduled[1].fn
L.add_cleanup(home, function() cleaned = cleaned + 1 end)
Poll.every(0.2, function() return true end, 0.2, home)
assert(#scheduled == 2, "显式 home Poll 未调度")
L.next_tick(function() ticked = ticked + 1 end, home)
Err.next_tick(function() ticked = ticked + 1 end, home)
assert(#ticks == 2, "显式 nextTick 未进入生命周期队列")
assert(Subproc.track(4321, nil, home) ~= nil, "显式 Subproc.track 未登记")
local req1 = Async.get("", { scope = home }, function() async_cb = async_cb + 1 end)
assert(#ticks == 3, "AsyncHttp 显式 scope 未进入生命周期队列")
local req_missing = Async.get("", {}, function() async_cb = async_cb + 1 end)
assert(req_missing.cancelled == true, "AsyncHttp 缺 scope 未 fail-closed")
Subproc.watch(5555, { scope = book, path = "/tmp/xread_missing_299", interval = 0.1, timeout = 1, on_result = function() end })
assert(#killed == 0, "watch 在 scope 存活时不应终止进程")

-- 关闭非归属 book：home 任务和 4321 不受影响
L.close(book, "test")
assert(cleaned == 0, "关闭 book 误清理 home cleanup")
assert(#killed == 1 and killed[1] == 5555, "关闭 book 未清理 book 的 watch")
scheduled[1].fn()
assert(fired == 1, "关闭非归属 scope 误取消 home Timer")

-- 关闭归属 home：迟到回调被丢弃，cleanup 和 track/watch 清理执行
L.close(home, "test")
assert(cleaned == 1, "显式 add_cleanup 未在归属 scope 关闭时执行")
assert(killed[2] == 4321, "Subproc.track 未在归属 scope 关闭时终止 pid")
stale_home_task()
for _, fn in ipairs(ticks) do fn() end
assert(fired == 1, "关闭后 Timer 回调仍执行")
assert(ticked == 0, "关闭后 nextTick 回调仍执行")
assert(async_cb == 0, "关闭后 AsyncHttp 回调仍执行")
assert(L.stats().skipped >= 3, "迟到回调未计入 skipped")

local before = #scheduled
L.suspend("sleep")
Timer.after("after.suspend", 1, function() fired = fired + 1 end, L.current("app"))
Poll.every(0.2, function() return true end, 0.2, L.current("app"))
assert(#scheduled == before, "suspend 后仍在调度异步任务")
assert(L.current("app") == nil, "suspend 未关闭 app scope")
L.resume()
assert(L.current("app") ~= nil, "resume 未恢复 app scope")
Timer.after("after.resume", 1, function() fired = fired + 1 end, L.current("app"))
assert(#scheduled == before + 1, "resume 后显式 app Timer 不可用")
print("async_lifecycle_unit=PASS")
LUAINNER
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "异步生命周期运行单测未通过"

case_finish