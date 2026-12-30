#!/bin/bash
# TC-344 0.8.133：P0 静态审查修复
# ① 登录异步任务按显式 scope 绑定，scope 关闭释放登录运行态/待回调，账号切换登录用 app scope；
# ② 静默排序 home 缺失时回退 app scope，不留下永久运行标记；
# ③ 漫画坏包在写 session 前拦截，失败/成功均释放开篇锁并清理上下文。
CASE_ID="344_08133_review_p0_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-344 0.8.133 P0 静态审查修复"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

hs = read("feature/home_sync")
fh = read("feature/feature_home")
bk = read("net/backend")
assert "local function task_scope(preferred)" in hs, "缺少统一任务 scope 解析"
assert "local scope, LC = task_scope(opts.scope)" in hs, "登录任务未按显式 scope 解析"
assert "type(opts.on_scope_cancel) == \"function\"" in hs and "home.login.scope_cancel" in hs, \
    "登录 scope 关闭未通知调用方释放运行态"
assert "local function loginAsync(plugin, address, username, password, cb, opts)" in hs, "登录入口未接收 scope 选项"
assert "local function loginAsync(plugin, address, username, password, cb, opts)" in fh and \
    "HomeSync.loginAsync(plugin, address, username, password, cb, opts)" in fh, "feature_home 未透传登录 scope 选项"
assert "local scope, LC = task_scope()" in hs, "静默排序未使用统一 scope 回退"
assert "if LC and not scope then return end" in hs, "无可用 scope 时静默排序仍置运行标记"
assert "tick(function() finish(false, \"无法启动登录进程\")" in hs and "lifecycle.app()" not in hs, "登录 fork 失败分支仍引用未定义 lifecycle"

ela = bk[bk.index("local function ensure_login_async"):bk.index("function api.cancelLogin")]
assert "login_async(self, address, user, pass," in ela and "on_scope_cancel = cancel_pending" in ela, \
    "异步登录未把 scope 与取消通知传给登录子进程"
assert "local function cancel_pending()" in ela and 'Safe.safe(fn, false, "已取消登录")' in ela, \
    "登录 scope 关闭未复位 _login_running/pending"
sync = bk[bk.index("function api._syncCredentials"):]
assert "local lscope = LC and ((type(LC.app) == \"function\" and LC.app()) or hscope) or nil" in sync, \
    "账号切换登录未优先使用 app scope（开书关闭 home 后会被杀）"
assert "login_async(self, address, username, password, on_login, { scope = lscope, on_scope_cancel = clearSwitching })" in sync, \
    "账号切换登录未传 scope/取消回调"

co = read("feature/cache/comic_open")
assert "function api.downloadAndOpen(self, book, chapters, start_index, after_open)" in co, "漫画打开入口签名被破坏"
i_pack = co.index('if not ComicCache.packOk(path) then\n                Plog.dlogw("comic_open", "bad_pack')
i_sess = co.index('SHARED.session:set("book", book)')
assert i_pack < i_sess, "漫画坏包校验仍在写 session 之后"
assert "local function finish_attempt(abort)" in co and "ob._finishOpenAttempt" in co and "ob._abortOpenAttempt" in co, "漫画打开缺少统一收口释放开篇锁"
assert co.count("finish_attempt(") >= 4, "漫画成功/坏包/兜底失败路径未释放开篇锁"
assert "self._comic_retry = { key = retry_key, n = retry_count + 1, at = os.time() }" in co, "坏包提示重排队但未实际重新下载"
assert "api.downloadAndOpen(self, book, chapters, start_index, after_open)" in co, "坏包后未以原入口重排当前话"

lj = "/opt/koreader/lib/koreader/luajit"
import subprocess
for rel in ("feature/home_sync", "feature/feature_home", "net/backend", "feature/cache/comic_open", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08133_p0_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.133 P0 静态契约未通过"

LTMP="$(mktemp /tmp/xread_p0_scope_test.XXXXXX.lua)"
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
    tmpPath=function(prefix) return "/tmp/xread_p0_" .. tostring(prefix) end,
    start=function() return 4321 end,
    watch=function(pid, opts)
        watches[#watches + 1] = opts
        if opts.scope then L.add_cleanup(opts.scope, function() killed[#killed + 1] = opts.path end) end
    end,
}
local Safe = { safe=function(fn) local ok, r = pcall(fn); return ok, r end }
local Err = { safe=function(_, _, _, fn) local ok, r = pcall(fn); return ok, r end }
local SHARED = { services = { lifecycle = L, backend = {}, home = {} } }
local HS = require("xread.feature.home_sync").setup{
    Safe=Safe, Err=Err, Autotest={ enabled=function() return false end, log=function() end },
    Subproc=Subproc, Json={ encode=function() return "{}" end, decode=function() return {} end },
    ProgressToast={ show=function() end, update=function() end, close=function() end },
    MessageBox={}, Repaint={}, WallClock={ now=function() return os.time() end }, SHARED=SHARED,
    LocalUtil=require("xread.core.util"),
}
SHARED.services.backend.currentAuthEpoch = function() return 1 end
SHARED.services.backend.isAuthEpoch = function(_, ep) return ep == 1 end

-- ① home 缺失：静默排序回退 app scope，关闭后运行标记复位
local app = L.open("app", "app")
local self_order = {
    meta_cache = { orderDirty=function() return true end, getShelf=function() return {{ bookUrl="u1" }} end,
        clearOrderDirty=function() end, putShelf=function() end, mergeShelf=function() end },
    client = { accessToken="token", reorderBooks=function() end },
    _scheduleIdle = function() end,
}
HS.runSilentOrderSync(self_order)
assert(self_order._silent_order_running == true, "回退 app 后静默排序未启动")
assert(watches[#watches].scope == app, "home 缺失时静默排序未绑定 app scope")
L.close_key("app", "close")
assert(self_order._silent_order_running == false, "app 关闭后静默排序运行标记未复位")

-- ② 显式 scope：登录绑定 book scope；scope 关闭通知 on_scope_cancel，用户 cb 不触发
app = L.open("app", "app")
local book = L.open("book", "book")
local login_cb, canceled = 0, 0
HS.loginAsync({ client={} }, "addr", "u", "p", function() login_cb = login_cb + 1 end, {
    scope = book, on_scope_cancel = function() canceled = canceled + 1 end,
})
local lw = watches[#watches]
assert(lw.scope == book, "显式 book scope 登录未绑定 book scope")
L.close_key("book", "close")
assert(canceled == 1, "登录 scope 关闭未触发 on_scope_cancel")
lw.on_fail("late")
assert(login_cb == 0, "登录 scope 关闭后迟到回调仍触发")
L.close_key("app", "close")

-- ③ 登录显式 scope 已死：不偷偷回退，直接取消回调
L.open("app", "app")
local dead_scope = L.open("book", "book"); L.close_key("book", "close")
local dead_ok, dead_msg = nil, nil
HS.loginAsync({ client={} }, "addr", "u", "p", function(ok, msg) dead_ok, dead_msg = ok, msg end, { scope = dead_scope })
assert(dead_ok == false and dead_msg == "已取消登录", "已关闭的显式 scope 登录未直接取消")
L.close_key("app", "close")
print("p0_scope_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "P0 scope 单元测试未通过"

case_finish
