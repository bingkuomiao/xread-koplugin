#!/bin/bash
# TC-345 0.8.133：P1 静态审查修复
# ④ 首页后台刷新 pending 随 home scope 清理复位；
# ⑤ 首页更新/同步离开首页后的回调/待办收口；
# ⑦ 账号切换登录取消后清切换状态与连接状态；
# ⑥ 书架管理拉列表/删除/移动分组/分组列表全部改后台 clientTask，UI 线程不再同步网络。
CASE_ID="345_08133_review_p1_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-345 0.8.133 P1 静态审查修复"

python3 - "$PLUGIN_SRC" <<'PY'
import sys, subprocess
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

hsc = read("home/home_screen")
assert "local refresh_epoch = {}" in hsc and "self._home_refresh_epoch = refresh_epoch" in hsc, \
    "首页刷新 pending 缺少代次标记"
assert "LC.add_cleanup(lscope, function()" in hsc and \
    "if self._home_refresh_epoch == refresh_epoch then self._home_refresh_pending = false end" in hsc, \
    "首页刷新 pending 未随 home scope 清理复位"

hs = read("feature/home_sync")
fetch = hs[hs.index("local function fetchShelfAsync"):hs.index("local function syncProgressAsync")]
assert "local scope, LC = task_scope()" in fetch, "fetchShelfAsync 未按 home→app 回退 scope"
assert "if delivered then return end; delivered = true" in fetch, "fetchShelfAsync 回调缺少只触发一次保护"
assert 'LC.add_cleanup(scope, function() deliver(false, "left_scope") end)' in fetch, \
    "fetchShelfAsync 离开 scope 时未保证回调"
assert "if LC and not scope then deliver(false" in fetch, "fetchShelfAsync 无 scope 时未直接回调"
sync = hs[hs.index("local function syncProgressFromHome"):hs.index("M.loginAsync")]
assert "local function scope_alive()" in sync, "首页同步缺少 scope 存活检查"
assert "if not scope_alive() then finish_sync() return end" in sync, "首页同步探活回调未防离开首页"
assert "SHARED.services.backend.ensureLoginAsync(self, function(ok_login)" in sync, "首页同步登录未异步化"
assert "if not ok_login or not scope_alive() then finish_sync() return end; run_sync()" in sync, \
    "首页同步登录回调未校验 scope 或未保证 pending 清理"
assert 'opts.on_scope_cancel, "scope_cancelled"' in hs, "登录 scope 取消未通知调用方原因"

fh = read("feature/feature_home")
assert 'if not ok and books == "left_scope" then return end' in fh, "首页更新回调未忽略离页取消"
assert "LC.add_cleanup(lscope, function() if self._home_update_pending then done() end end)" in fh, \
    "首页更新 pending 未随 home scope 清理"

bk = read("net/backend")
syncb = bk[bk.index("function api._syncCredentials"):bk.index("function api.testConnection")]
assert "local function clearSwitching(cancelled)" in syncb, "切号清理未区分 scope 取消"
assert 'if cancelled == "scope_cancelled" then self._auth_invalid = true; api.pushConnStatus(self, false, _("未登录")) end' in syncb, \
    "登录 scope 取消后仍停在连接中"
assert 'if err_s == "已取消登录" then clearSwitching("scope_cancelled") return end' in syncb, \
    "切号收到已取消登录未复位切换状态"
assert "and lscope == hscope then LC.add_cleanup(hscope, clearSwitching)" in syncb, \
    "app scope 登录仍错误绑定 home scope 清理"

sv = read("menus/server")
assert "Trapper" not in sv and "runQuiet" not in sv and "self.client:" not in sv and "ensureLogin(self)" not in sv, \
    "书架管理仍有 UI 线程同步网络调用"
for tag in ('"shelf.manage.list"', '"shelf.manage.delete"', '"shelf.manage.groups"', '"shelf.manage.move"'):
    assert tag in sv, f"书架管理缺少后台任务入口: {tag}"
assert "Backend.ensureLoginAsync" in sv and "Backend.clientTask" in sv and "MoveBackend.clientTask" in sv, \
    "书架管理未走异步登录/后台任务"
assert "SHARED.services.backend.withBackend(self, function()" in sv, "书架管理缺少探活入口"
assert 'readable_error(tostring(books_err or books or ""))' in sv, "书架管理失败未给具体原因"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("feature/home_sync", "feature/feature_home", "home/home_screen", "net/backend", "menus/server", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08133_p1_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.133 P1 静态契约未通过"

LTMP="$(mktemp /tmp/xread_p1_scope_test.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path="./?.lua;"..package.path
local L = require("xread.core.lifecycle")
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template=function(s) return s end }
package.loaded["ui/uimanager"] = { scheduleIn=function() end, nextTick=function() end, unschedule=function() end }

local watches, killed = {}, {}
local Subproc = {
    in_child = false, available=function() return true end,
    tmpPath=function(prefix) return "/tmp/xread_p1_" .. tostring(prefix) end,
    start=function() return 4321 end,
    watch=function(pid, opts)
        watches[#watches + 1] = opts
        if opts.scope then L.add_cleanup(opts.scope, function() killed[#killed + 1] = opts.path end) end
    end,
}
local Safe = { safe=function(fn) local ok, r = pcall(fn); return ok, r end }
local Err = { safe=function(_, _, _, fn) local ok, r = pcall(fn); return ok, r end }
local ProgressToast = { show=function() end, update=function() end, close=function() end }
local SHARED = { services = { lifecycle = L, backend = {}, home = {} } }
local HS = require("xread.feature.home_sync").setup{
    Safe=Safe, Err=Err, Autotest={ enabled=function() return false end, log=function() end },
    Subproc=Subproc, Json={ encode=function() return "{}" end, decode=function() return {} end },
    ProgressToast=ProgressToast, MessageBox={}, Repaint={}, WallClock={ now=function() return os.time() end }, SHARED=SHARED,
    LocalUtil=require("xread.core.util"),
}
SHARED.services.backend.currentAuthEpoch = function() return 1 end
SHARED.services.backend.isAuthEpoch = function(_, ep) return ep == 1 end

-- ⑤-a fetchShelfAsync：home 缺失回退 app scope；scope 关闭必回调且只回调一次
local app = L.open("app", "app")
local calls = {}
HS.fetchShelfAsync({ client = {} }, function(ok, reason) calls[#calls + 1] = { ok, reason } end)
local fw = watches[#watches]
assert(fw.scope == app, "首页拉书架未回退 app scope")
L.close_key("app", "close")
assert(#calls == 1 and calls[1][1] == false and calls[1][2] == "left_scope", "scope 关闭未回调 left_scope")
fw.on_fail("late")
assert(#calls == 1, "late 回调重复触发")

-- ⑤-b 首页同步：探活回调迟到（离开首页后）不再登录/起同步，pending 已清
app = L.open("app", "app")
local home = L.open("home", "home")
local pending_fn
SHARED.services.backend.withBackend = function(_, fn) pending_fn = fn; return true end
local login_calls = 0
SHARED.services.backend.ensureLoginAsync = function(_, cb) login_calls = login_calls + 1; cb(true) end
local self_sync = { meta_cache = { getShelf=function() return {} end }, _scheduleIdle=function() end }
HS.syncProgressFromHome(self_sync, { no_push = true })
assert(self_sync._sync_home_pending == true, "首页同步未置 pending")
local wcount = #watches
L.close_key("home", "close")
assert(self_sync._sync_home_pending == nil, "离开首页未清同步 pending")
pending_fn()
assert(login_calls == 0, "离开首页后的探活回调仍发起登录/同步")
assert(#watches == wcount, "离开首页后的探活回调仍启动同步子进程")
L.close_key("app", "close")

print("p1_scope_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "P1 scope 单元测试未通过"

LTMP2="$(mktemp /tmp/xread_p1_server_test.XXXXXX.lua)"
trap 'rm -f "$LTMP" "$LTMP2"' EXIT
cat >"$LTMP2" <<'LUA'
package.path="./?.lua;"..package.path
local errors, dialogs, tasks = {}, {}, {}
local Safe = { safe=function(fn) local ok, r = pcall(fn); return ok, r end }
package.loaded["xread.core.err"] = { scope=function() return Safe end }
package.loaded["ui/uimanager"] = { show=function() end, close=function() end, scheduleIn=function() end, nextTick=function() end, unschedule=function() end }
package.loaded["ui/widget/menu"] = { new=function() return {} end }
package.loaded["device"] = { hasKeys=function() return false end, screen={ getWidth=function() return 600 end, getHeight=function() return 800 end }, input={ group={ Back={} } } }
package.loaded["util"] = { tableDeepCopy=function(t) local c={} for k,v in pairs(t) do c[k]=v end return c end }
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template=function(s) return s end }
package.loaded["xread.panels.message_box"] = { confirm=function() end }
package.loaded["xread.uikit.repaint"] = { close=function() end, setDirty=function() end }
local SHARED = { services = { backend={}, feedback={ showInfo=function(_, opts) errors[#errors+1] = type(opts)=="table" and opts.msg or opts end } } }
local M = require("xread.menus.server")
M.setup{ XRead={}, SHARED=SHARED, readable_error=function(s) return tostring(s) end, display_address=function(s) return s end, PAGE_MODES={} }
local Backend = SHARED.services.backend
Backend.withBackend = function(_, fn) fn(); return true end
Backend.currentAuthEpoch = function() return 1 end
Backend.isAuthEpoch = function() return true end
Backend.ensureLoginAsync = function(_, cb) cb(true) end
local self_obj = { client = { getBookshelf=function() error("主线程同步网络调用") end, deleteBooks=function() error("主线程同步网络调用") end, getBookGroups=function() error("主线程同步网络调用") end } }
local api = SHARED.services.server
api._showShelfManageDialog = function(_, books, selected, page) dialogs[#dialogs+1] = { books=books, selected=selected, page=page } end
Backend.clientTask = function(_, tag, fn, on_done, opts)
    tasks[#tasks+1] = { tag=tag, opts=opts }
    local child = { getBookshelf=function() return { { name="B1", bookUrl="u1" } } end }
    local data = fn(child)
    on_done(true, data)
    return { cancel=function() end }
end
api.showShelfManage(self_obj)
assert(#tasks == 1 and tasks[1].tag == "shelf.manage.list", "书架管理未走后台拉书架任务")
assert(#dialogs == 1 and #dialogs[1].books == 1 and dialogs[1].books[1].name == "B1", "后台书架回调未展示管理弹窗")
assert(#errors == 0, "后台书架成功路径不应弹错误")
Backend.clientTask = function() return nil, "fork failed" end
api.showShelfManage(self_obj)
assert(#dialogs == 1 and #errors == 1 and tostring(errors[1]) == "fork failed", "后台任务启动失败未提示原因")
print("p1_server_async_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP2" ) || fail "书架管理异步单元测试未通过"

case_finish