#!/bin/bash
# TC-298 0.8.60 生命周期残余收口与头部模块拆分：
# ① home_sync/open_book 子进程绑定 home/book scope，关闭清理复位运行态与 pending；
# ② backend 登录切换标记与 home_screen 冷启动加载标记随 scope 清理；
# ③ util/updater/pinlock 拆分后的行数上限、路径清单与零内部 require 约束。
CASE_ID="298_0860_arch_batch44"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-298 0.8.60 生命周期残余收口与头部模块拆分"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import json, os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

home_sync = read("feature/home_sync")
watches = re.findall(r"Subproc\.watch\(pid,\s*\{\s*scope\s*=\s*scope", home_sync)
assert len(watches) == 4, f"home_sync 仍有未绑定 scope 的 watch: {len(watches)}"
for token in ("local function home_scope()", "type(LC.add_cleanup) == \"function\"", "_silent_order_running = false",
              "local done = false", "local scope, LC = task_scope(opts.scope)", "type(opts.on_scope_cancel) == \"function\"",
              "os.remove(ppath)", "_sync_home_pending = nil", "ProgressToast.close()"):
    assert token in home_sync, f"home_sync 缺少关闭清理标记: {token}"
assert home_sync.count("bind_home_cleanup(") >= 2 and home_sync.count("task_scope(") >= 3, "home_sync 清理绑定缺失"

book = read("session/open_book")
for token in ("local function startCloudProgressFetch(plugin, scope)", "L.add_cleanup(scope, function()",
              "CLOUD_PROGRESS.pending == pending", "cloudResolveWaiters(pending, nil)",
              "scope = scope,", "startCloudProgressFetch(self, scope)"):
    assert token in book, f"open_book 缺少云进度 scope 绑定: {token}"
assert book.count("awaitCloudChapterIndex(self, book") == 2
assert book.count("end, nil, scope)") == 2, "open_book 云进度 waiter 调用未传 scope"

backend = read("net/backend")
for token in ('LC.current("home")', "LC.add_cleanup(hscope, clearSwitching)", "login_async(self, address"):
    assert token in backend, f"backend 登录切换清理缺失: {token}"

hs = read("home/home_screen")
assert "LC.add_cleanup(lscope, function() self._home_loading = false end)" in hs, "冷启动加载标记未绑定 scope 清理"

for key, cap_key in (("uikit/util", "util_lines_max"),
                     ("uikit/intro_text", "intro_text_lines_max"),
                     ("menus/updater", "updater_lines_max"),
                     ("menus/updater_package", "updater_package_lines_max"),
                     ("menus/pinlock", "pinlock_lines_max"),
                     ("menus/pinlock_state", "pinlock_state_lines_max")):
    p = C.resolve_path(key, plugin)
    assert p.exists(), f"拆分模块缺失: {key}"
    n = len(p.read_text(encoding="utf-8").splitlines())
    cap = BASELINE[cap_key]
    assert cap and 0 < n <= cap, f"{key} 行数 {n} 超过上限 {cap}"
    if key in ("uikit/intro_text", "menus/updater_package", "menus/pinlock_state"):
        assert 'require("xread.' not in p.read_text(encoding="utf-8"), f"新模块不得有内部 require: {key}"

main = read("main")
assert "U.setup{ paths = Paths }" in main, "main 未注入 Updater paths"
assert "timer = WallClock" in main and "err = Err" in main, "main 未注入 PinLock timer/err"

paths = json.loads((plugin.parent / "tests" / "contracts" / "paths.json").read_text(encoding="utf-8"))
mods = paths.get("modules") or {}
for key in ("uikit/intro_text", "menus/updater_package", "menus/pinlock_state"):
    assert key in mods, f"paths.json 缺少新模块: {key}"

prod = list((plugin / "xread").rglob("*.lua")) + [C.resolve_path("main", plugin), C.resolve_path("_meta", plugin)]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"], f"生产文件数漂移: {len(prod)}"
assert lines == BASELINE["prod_lines_baseline"] <= BASELINE["prod_lines_ceiling"], f"生产行数异常: {lines}"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("feature/home_sync", "session/open_book", "home/home_screen",
            "net/backend", "uikit/intro_text", "menus/updater_package",
            "menus/pinlock_state", "main"):
    p = C.resolve_path(key, plugin)
    r = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % p], capture_output=True, text=True)
    assert r.returncode == 0, f"语法错误 {key}: {r.stderr}"
print(f"batch44_static=PASS files={len(prod)} lines={lines}")
PY
[ "$?" -eq 0 ] || fail "0.8.60 生命周期与拆分静态契约未通过"

LTMP="$(mktemp /tmp/xread_close_order_test.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path="./?.lua;"..package.path
local L = require("xread.core.lifecycle")
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template=function(s) return s end }
package.loaded["ui/uimanager"] = { scheduleIn=function() end, nextTick=function() end, unschedule=function() end }

local watches, killed, toast_closed = {}, {}, 0
local Subproc = {
    in_child = false,
    available = function() return true end,
    tmpPath = function(prefix) return "/tmp/xread_test_" .. tostring(prefix) end,
    start = function() return 4321 end,
    watch = function(pid, opts)
        watches[#watches + 1] = opts
        if opts.scope then
            L.add_cleanup(opts.scope, function() killed[#killed + 1] = opts.path end)
        end
    end,
}
local Safe = { safe=function(fn) local ok, r = pcall(fn); return ok, r end }
local Err = { safe=function(_, _, _, fn) local ok, r = pcall(fn); return ok, r end }
local ProgressToast = { show=function() end, update=function() end, close=function() toast_closed = toast_closed + 1 end }
local SHARED = { services = { lifecycle = L, backend = {}, home = {} } }
local HS = require("xread.feature.home_sync").setup{
    Safe = Safe, Err = Err, Autotest = { enabled=function() return false end, log=function() end },
    Subproc = Subproc, Json = { encode=function() return "{}" end, decode=function() return {} end },
    ProgressToast = ProgressToast, MessageBox = {}, Repaint = {}, WallClock = { now=function() return os.time() end },
    SHARED = SHARED,
    LocalUtil = require("xread.core.util"),
}
SHARED.services.backend.withBackend = function(_, fn) fn(); return true end
SHARED.services.backend.ensureLogin = function() return true end
SHARED.services.backend.ensureLoginAsync = function(_, cb) cb(true) end
SHARED.services.backend.currentAuthEpoch = function() return 1 end
SHARED.services.backend.isAuthEpoch = function(_, ep) return ep == 1 end

-- 1) 静默排序：关闭 home scope 后运行标记复位，子进程取消清理执行
local scope = L.open("home", "home")
local self_order = {
    meta_cache = { orderDirty=function() return true end, getShelf=function() return {{ bookUrl="u1" }} end,
        clearOrderDirty=function() end, putShelf=function() end, mergeShelf=function() end },
    client = { accessToken="token", reorderBooks=function() end },
    _scheduleIdle = function() end,
}
HS.runSilentOrderSync(self_order)
assert(self_order._silent_order_running == true, "静默排序未置运行标记")
assert(watches[#watches].scope == scope, "静默排序 watch 未绑定 home scope")
L.close_key("home", "close")
assert(self_order._silent_order_running == false, "关闭后静默排序运行标记未复位")
assert(#killed == 1 and killed[1] == watches[#watches].path, "关闭时未取消静默排序子进程")

-- 2) 登录异步：关闭后迟到 on_fail 不再回调
scope = L.open("home", "home")
local login_cb = 0
HS.loginAsync({ client={} }, "addr", "u", "p", function() login_cb = login_cb + 1 end)
local login_watch = watches[#watches]
assert(login_watch.scope == scope, "登录 watch 未绑定 home scope")
L.close_key("home", "close")
login_watch.on_fail("late")
assert(login_cb == 0, "关闭后登录迟到回调仍触发")

-- 3) 首页同步：关闭后 pending 复位、清理 ppath 且关闭进度卡
scope = L.open("home", "home")
local self_sync = {
    meta_cache = { getShelf=function() return {} end },
    _scheduleIdle = function() end,
}
SHARED.services.home = {}
HS.syncProgressFromHome(self_sync, { no_push=true })
assert(self_sync._sync_home_pending == true, "首页同步未置 pending")
local sync_watch = watches[#watches]
assert(sync_watch.scope == scope, "首页同步 watch 未绑定 home scope")
L.close_key("home", "close")
assert(self_sync._sync_home_pending == nil, "关闭后首页同步 pending 未复位")
assert(toast_closed > 0, "关闭后未关闭进度卡")
assert(#killed >= 2, "关闭后未取消首页同步子进程")
print("close_order_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "关闭时序单元测试未通过"

case_finish