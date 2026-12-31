#!/bin/bash
# TC-300 目录/漫画生命周期 scope 关闭时序定向契约。
CASE_ID="300_0862_scope_close_timing"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-300 目录/漫画 scope 关闭时序"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

host = read("host/catalog")
for token in ("LC.open(\"catalog\", \"catalog\", \"book\")",
              "on_lifecycle_close = LC and function() api.cancelCatalogJump(self); LC.close(cat_scope, \"catalog_close\") end",
              "LC.close_key(\"catalog\", \"catalog_reopen\")"):
    assert token in host, f"目录 scope 生命周期标记缺失: {token}"

view = read("book/catalog_view")
assert "self.lifecycle.add_cleanup(self.lifecycle_scope, function() self._closed = true end)" in view, "目录视图未绑定 scope cleanup"
assert "if self._closed then return end" not in view, "目录视图回调仍依赖局部 closed guard"
assert "on_lifecycle_close" in view and "not self._lifecycle_closed" in view, "目录视图关闭回调缺少一次性保护"

pages = read("book/catalog_view_pages")
assert "self.lifecycle.bind(self.lifecycle_scope, tick)" in pages, "目录缓存 tick 未绑定 lifecycle"
assert "Timer.after(self._cache_tick_key, interval_this, tick, self.lifecycle_scope)" in pages, "目录缓存 Timer 未绑定 catalog scope"

comic = read("feature/cache/comic_open")
for token in ("LC.acquire(\"book\", \"book\")", "scope = scope }",
              "and (not scope or LC.alive(scope))", "open_ctx.scope",
              "SHARED.services.subproc.track(pid, nil, open_ctx.scope)"):
    assert token in comic, f"漫画开书 scope 标记缺失: {token}"

pref = read("feature/cache/comic_open_prefetch")
for token in ("LC.add_cleanup(scope, function()", "cancelComicPrefetch(\"lifecycle_close\")",
              "SHARED.services.subproc.track(pid, job.part, job.scope)",
              'job.cancelled or SHARED.tasks:get("_comic_job") ~= job'):
    assert token in pref, f"漫画预取关闭清理缺失: {token}"
print("scope_close_static=PASS")
PY
[ "$?" -eq 0 ] || fail "目录/漫画 scope 静态契约未通过"

LTMP="$(mktemp /tmp/xread_catalog_comic_scope.XXXXXX.lua)"
trap "rm -f \"$LTMP\"" EXIT
cat >"$LTMP" <<"LUAINNER"
package.path = "./?.lua;" .. package.path
local scheduled, killed = {}, {}
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end, err=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = {
    runInSubProcess = function() return 7001 end,
    isSubProcessDone = function() return false end,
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
L.attach({ Timer, Poll, Subproc })
L.acquire("app", "app")
local book = L.open("book", "book")
local catalog = L.open("catalog", "catalog", book)
local catalog_closed, catalog_fired = false, 0
L.add_cleanup(catalog, function() catalog_closed = true end)
Timer.after("catalog.tick", 1, function() catalog_fired = catalog_fired + 1 end, catalog)
local stale_tick = scheduled[#scheduled].fn
L.close(catalog, "catalog_close")
assert(catalog_closed == true, "catalog cleanup 未执行")
assert(not L.alive(catalog), "catalog scope 关闭后仍存活")
assert(L.alive(book), "关闭目录不应关闭 book scope")
local before = #scheduled
stale_tick()
assert(catalog_fired == 0, "catalog 关闭后 tick 仍触发")
assert(#scheduled == before, "catalog 关闭后定时器未撤销")

local book_fired = 0
Timer.after("book.timer", 1, function() book_fired = book_fired + 1 end, book)
local book_timer = scheduled[#scheduled].fn
assert(#scheduled == before + 1, "book scope Timer 未调度")
book_timer()
assert(book_fired == 1, "book scope Timer 被目录关闭误撤销")

local cancelled, killed_ok = false, false
local cscope = L.acquire("book", "book")
L.add_cleanup(cscope, function()
    cancelled = true
    killed_ok = killed[1] == 7001
end)
Subproc.track(7001, "/tmp/xread_comic_scope_tmp", cscope)
L.close(cscope, "book_close")
assert(cancelled and killed_ok, "漫画 book scope 关闭未取消任务/子进程")
assert(not L.alive(cscope), "漫画 book scope 关闭后仍存活")
local fresh = L.acquire("book", "book")
assert(fresh ~= cscope and L.alive(fresh), "重开漫画未获得新 book scope")
L.close(fresh, "test")
print("scope_close_unit=PASS")
LUAINNER
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "目录/漫画 scope 关闭时序单测未通过"

case_finish
