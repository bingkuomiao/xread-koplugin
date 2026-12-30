#!/bin/bash
# TC-348 0.8.134：Lifecycle 释放链路第二轮遗漏
# 覆盖：一次性 cleanup 正常完成时立即摘除，避免首页刷新/冷启动/同步/切号在长生命周期 scope 内累积。
CASE_ID="348_08134_lifecycle_release_round2"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-348 0.8.134 Lifecycle 释放链路第二轮遗漏"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

hs = read("feature/home_sync")
assert "return scope, entry" in hs, "bind_home_cleanup 未返回 cleanup entry"
sync = hs[hs.index("local function syncProgressFromHome"):hs.index("M.loginAsync")]
assert "scope, sync_cleanup = bind_home_cleanup(self, function()" in sync, "首页同步未保存 cleanup entry"
assert "LC.remove_cleanup(sync_cleanup)" in sync, "首页同步正常结束未摘除 cleanup"

hsc = read("home/home_screen")
assert "refresh_cleanup = LC.add_cleanup(lscope, function()" in hsc, "首页后台刷新未保存 cleanup entry"
assert "LC.remove_cleanup(refresh_cleanup)" in hsc, "首页后台刷新触发后未摘除 cleanup"
assert "cold_cleanup = LC.add_cleanup(lscope, function()" in hsc, "冷启动加载标记未保存 cleanup entry"
assert "LC.remove_cleanup(cold_cleanup)" in hsc, "冷启动完成后未摘除 cleanup"

bk = read("net/backend")
assert "detach_switching_cleanup(self, seq, SHARED)" in bk, "切号完成/失败未摘除 cleanup"
assert "detach_switching_cleanup(self, nil, SHARED)" in bk, "重新切号前未释放旧 cleanup"
assert "self._auth_switch_cleanup, self._auth_switch_seq = t, seq" in bk, "切号 cleanup entry 未记录"
PY

LTMP="$(mktemp /tmp/xread_lifecycle_release2.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path="./?.lua;"..package.path
local L = require("xread.core.lifecycle")
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template=function(s) return s end }
package.loaded["ui/uimanager"] = { scheduleIn=function() end, nextTick=function() end, unschedule=function() end }

local watches, toast_closed = {}, 0
local Subproc = {
    in_child = false, available=function() return true end,
    tmpPath=function(prefix) return "/tmp/xread_lifecycle2_" .. tostring(prefix) end,
    start=function() return 5301 end,
    read=function() return nil end,
    watch=function(pid, opts) watches[#watches + 1] = opts; return function() end end,
}
local Safe = { safe=function(fn) local ok, r = pcall(fn); return ok, r end }
local Err = { safe=function(_, _, _, fn) local ok, r = pcall(fn); return ok, r end }
local ProgressToast = { show=function() end, update=function() end, close=function() toast_closed = toast_closed + 1 end }
local SHARED = { services = { lifecycle = L, backend = {}, home = {} } }
local HS = require("xread.feature.home_sync").setup{
    Safe=Safe, Err=Err, Autotest={ enabled=function() return false end, log=function() end },
    Subproc=Subproc, Json={ encode=function() return "{}" end, decode=function()
        return { ok = true, remote = {}, pushed = 0, failed = 0 }
    end },
    ProgressToast=ProgressToast, MessageBox={}, Repaint={ debounce=function() end },
    WallClock={ now=function() return os.time() end }, SHARED=SHARED,
    LocalUtil=require("xread.core.util"),
}
SHARED.services.backend.currentAuthEpoch = function() return 1 end
SHARED.services.backend.isAuthEpoch = function(_, ep) return ep == 1 end
SHARED.services.backend.withBackend = function(_, fn) fn(); return true end
SHARED.services.backend.ensureLoginAsync = function(_, cb) cb(true) end

local app = L.open("app", "app")
local home = L.open("home", "home")
local self_sync = { meta_cache = { getShelf=function() return {} end } }
for round = 1, 3 do
    HS.syncProgressFromHome(self_sync, { no_push = true })
    assert(self_sync._sync_home_pending == true, "首页同步未置 pending")
    local w = watches[#watches]
    assert(w and w.scope == home, "同步任务未绑定 home scope")
    w.on_result('{"ok":true,"remote":[],"pushed":0,"failed":0}')
    assert(self_sync._sync_home_pending == nil, "同步结束后 pending 未复位")
    assert(#home._cleanups == 0, "同步正常结束后 cleanup 残留: " .. tostring(#home._cleanups))
end

-- 未完成时关闭 scope，原清理语义仍需生效
HS.syncProgressFromHome(self_sync, { no_push = true })
assert(self_sync._sync_home_pending == true, "关闭前 pending 未置位")
assert(#home._cleanups == 2, "同步进行中应有 2 个 cleanup: " .. tostring(#home._cleanups))
local before_close = toast_closed
L.close(home, "test_close")
assert(self_sync._sync_home_pending == nil, "关闭后 pending 未复位")
assert(toast_closed > before_close, "关闭后未关闭进度卡")
L.close_key("app", "test_end")
assert(L.stats().active == 0, "测试结束仍有活跃 scope: " .. tostring(L.stats().active))
print("lifecycle_release_round2_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "Lifecycle 释放链路第二轮单测未通过"

case_finish