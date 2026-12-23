#!/bin/bash
# TC-299 0.8.61 异步生命周期协议完全实施：
# 1) Timer/Poll/Subproc/AsyncHttp/nextTick 默认解析当前 scope，关闭/睡眠后撤销与丢弃迟到回调；
# 2) 直接 fork、裸 scheduleIn/nextTick 静态清零或显式登记 track/cleanup；
# 3) app scope 初始化与 suspend/resume 自动重建。
CASE_ID="299_0861_async_lifecycle_full"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-299 0.8.61 异步生命周期协议完全实施"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PYINNER"
import os, re
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)
life = read("core/lifecycle")
for token in ("function M.current_scope()", "function M.resolve(scope)", "function M.next_tick(fn, scope)",
              "function M.attach(deps)", "M.acquire(\"app\", \"app\")", "function M.resume()"):
    assert token in life, f"lifecycle 缺少统一协议接口: {token}"
for rel, tokens in {
    "core/timer.lua": ("set_lifecycle", "LC.resolve(scope)", "LC.next_tick", "LC.bind", "function M.app_scope()"),
    "core/poll.lua": ("set_lifecycle", "LC.resolve(scope)", "LC.bind"),
    "core/subproc.lua": ("set_lifecycle", "LC.resolve(scope)", "function M.track(pid, path, scope)", "bind_cb(scope, opts.on_result)", "bind_cb(scope, opts.on_fail)"),
    "net/async_http.lua": ("set_lifecycle", "LC.resolve(opts.scope)", "LC.bind(scope, callback)"),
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
    "cache/cover_pipeline": "services.subproc.track(pid)",
    "feature/cache/cache_ops": "services.subproc.track(pid)",
    "feature/cache/comic_open": "services.subproc.track(pid",
    "feature/cache/comic_open_prefetch": "services.subproc.track(pid",
    "feature/cache/download": "services.subproc.track(pid)",
    "panels/feedback": "Subproc.track(pid)",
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
local fired, cleaned, ticked, async_cb = 0, 0, 0, 0
Timer.after("auto.timer", 1, function() fired = fired + 1 end)
assert(#scheduled == 1, "Timer 未自动绑定当前 scope")
local stale_task = scheduled[1].fn
L.add_cleanup(nil, function() cleaned = cleaned + 1 end)
Poll.every(0.2, function() return true end)
assert(#scheduled == 2, "Poll 未自动绑定当前 scope")
L.next_tick(function() ticked = ticked + 1 end)
Err.next_tick(function() ticked = ticked + 1 end)
assert(#ticks == 2, "nextTick 未进入生命周期队列")
assert(Subproc.track(4321) ~= nil, "Subproc.track 未登记")
Async.get("", {}, function() async_cb = async_cb + 1 end)
assert(#ticks == 3, "AsyncHttp nextTick 未绑定 scope")
local book = L.open("book", "book")
Subproc.watch(5555, { path = "/tmp/xread_missing_299", interval = 0.1, timeout = 1, on_result = function() end })
assert(#killed == 0, "watch 在 scope 存活时不应终止进程")
L.close(home, "test")
assert(cleaned == 1, "add_cleanup 未自动绑定当前 scope")
assert(killed[1] == 4321, "Subproc.track 未在 scope 关闭时终止 pid")
stale_task()
for _, fn in ipairs(ticks) do fn() end
assert(fired == 0, "关闭后 Timer 回调仍执行")
assert(ticked == 0, "关闭后 nextTick 回调仍执行")
assert(async_cb == 0, "关闭后 AsyncHttp 回调仍执行")
assert(L.stats().skipped >= 2, "迟到回调未计入 skipped")
L.close(book, "test")
assert(killed[2] == 5555, "Subproc.watch 未默认绑定 scope 清理")
local before = #scheduled
L.suspend("sleep")
Timer.after("after.suspend", 1, function() fired = fired + 1 end)
Poll.every(0.2, function() return true end)
assert(#scheduled == before, "suspend 后仍在调度异步任务")
assert(L.current("app") == nil, "suspend 未关闭 app scope")
L.resume()
assert(L.current("app") ~= nil, "resume 未恢复 app scope")
Timer.after("after.resume", 1, function() fired = fired + 1 end)
assert(#scheduled == before + 1, "resume 后 Timer 不可用")
print("async_lifecycle_unit=PASS")
LUAINNER
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "异步生命周期运行单测未通过"

case_finish
