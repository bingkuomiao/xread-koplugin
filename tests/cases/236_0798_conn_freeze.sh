#!/bin/bash
# TC-236 0.7.98：设置/唤醒网络不冻结 + 连接状态中间态不误报已连接
# 背景（真机反馈）：
#   ① 休眠前改设置或醒来第一时间连后端，首页冻结、无法点击，等后端连上才恢复；
#      根因是 _syncCredentials 的 client:login / getBookshelf 同步跑在 UI 线程，
#      以及 fork 不可用时回退为 UI 线程同步请求。
#   ② 端口故意改错后休眠唤醒，顶部状态出现「已断开 → 已连接/连接中 → 已断开」；
#      根因是 statusText(nil) 默认成已连接、setQuiet 保留旧 network_ready，
#      以及旧探活回调迟到覆盖新地址结论。
# 断言：登录/回填书架全走子进程且无同步兜底；旧探活用代次/地址校验丢弃；
#       ActivityStatus 未知态显示连接中，不沿用旧联通标志。
CASE_ID="236_0798_conn_freeze"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-236 0.7.98 连接/唤醒不冻结与中间状态"

TMPLUA=$(mktemp /tmp/xread_connf_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath

local seen = {}
local function note(text) seen[#seen + 1] = tostring(text) end
package.loaded["gettext"] = setmetatable({}, { __call = function(_, s) return s end })
package.loaded["ui/uimanager"] = { unschedule = function() end, scheduleIn = function(_, a, b)
    local fn = type(b) == "function" and b or (type(a) == "function" and a or nil)
    if fn then fn() end
end }
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["device"] = {
    hasKeys = function() return false end,
    hasBattery = function() return false end,
    hasFrontlight = function() return false end,
}
package.loaded["xread.core.plog"] = { dlog = function() end }
package.loaded["xread.home.home_view"] = { update_header = function(a, b)
    note((b or a) and (b or a).sync_text)
end }
package.loaded["xread.core.shared"] = { runtime = { get = function(_, k) return nil end, set = function() end } }

local AS = require("xread.core.activity_status")
AS.set_home_updater(package.loaded["xread.home.home_view"].update_header)
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end

if AS.statusText(nil) ~= "连接中" then fail("statusText(nil) 仍不是连接中: " .. tostring(AS.statusText(nil))) end
if AS.statusText(false) ~= "已断开" or AS.statusText(true) ~= "已连接" then fail("statusText 布尔映射异常") end

-- 未知态不能沿用旧的 true 联通标志，否则后台一设操作态就压掉连接中
AS.setBase(AS.statusText(true), true)
AS.setQuiet("连接中", nil)
AS.set("缓存中")
if seen[#seen] ~= "缓存中" then fail("setQuiet(nil) 未清旧 network_ready: " .. tostring(seen[#seen])) end

AS.clear()
AS.setBase("连接中", nil)
if seen[#seen] ~= "连接中" then fail("setBase(..., nil) 未回落到连接中: " .. tostring(seen[#seen])) end
AS.set("缓存中")
if seen[#seen] ~= "缓存中" then fail("setBase(..., nil) 后未知态仍被旧标志压住") end

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "连接状态中间态单测失败：$(echo "$out" | tail -8)"
fi
log "  状态中间态：未知→连接中、setQuiet 清旧标志 PASS"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)
def need(cond, msg):
    if not cond:
        print("FAIL: " + msg)
        sys.exit(1)

meta = read("_meta")
need(__import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致")

bk = read("net/backend")
s = bk.index("function api._syncCredentials(self, ")
e = bk.index("\nend\nend\nreturn M", s)
sync_block = bk[s:e]
need("self.client:login" not in sync_block, "_syncCredentials 仍在 UI 线程同步 client:login")
need("self.client:getBookshelf" not in sync_block, "_syncCredentials 仍在 UI 线程同步 getBookshelf")
for token in ("SHARED.hooks:get(\"loginAsync\")", "SHARED.hooks:get(\"fetchShelfAsync\")", "still_current", "self._auth_seq",
              "self._conn_seq", 'Timer.fire("net", 0.35'):
    need(token in sync_block, "异步凭据同步缺少契约: " + token)
need("if api.backendAddress(self) ~= addr then return end" in bk, "refreshConnStatus 未校验地址变更")
need("function api.pushConnStatus(self, ready, text)" in bk, "缺少 pushConnStatus 唯一写入口")

fh = read("feature/feature_home") + read("feature/home_sync")
need("local function loginAsync(plugin, address, username, password, cb, opts)" in fh, "缺少子进程异步登录入口")
need('SHARED.hooks:register("loginAsync", "feature_home", loginAsync)' in fh, "异步登录未挂到 SHARED")
need("local function fetchShelfAsync(plugin, cb)" in fh, "fetchShelfAsync 签名被破坏")
need(fh.count("client:reorderBooks(urls)") == 1, "静默排序仍有 UI 线程同步兜底")
need('finish(false, "无法启动排序进程")' in fh, "排序 fork 失败未走失败回调")
need('deliver({ ok = false, why = "无法启动同步进程" })' in fh, "首页同步 fork 失败未走失败回调")
need('deliver(false, "无法启动请求进程")' in fh, "书架拉取 fork 失败未走失败回调")
need('finish(false, "无法启动登录进程")' in fh, "登录 fork 失败未走失败回调")

hs = read("home/home_screen")
need("return self.client:getBookshelf()" not in hs, "home_screen 仍有同步 getBookshelf 兜底")
need("ActivityStatus.statusText(sync_ready)" in hs, "首页顶栏未走统一状态文案出口")

ht = read("home/home_ticker")
need("probe_seq" in ht and "SHARED.services.backend.backendAddress(self) ~= probe_addr" in ht, "首页心跳未丢弃旧地址迟到探活")
need("self._conn_pending or self._auth_switching" in ht, "首页心跳在切换登录/探活期间仍重复探活")

tb = read("reader/reader_toolbar_ui")
need("client:health()" not in tb, "正文工具栏仍在 UI 线程同步 health")
need("BackendProbe.check(addr, 2.5" in tb, "正文工具栏未知状态未改异步探活")
need("ActivityStatus.statusText(self._health_ok)" in tb, "正文工具栏未知状态仍被强制当作已连接")

sl = read("menus/autosleep")
need("plugin._conn_seq = (tonumber(plugin._conn_seq) or 0) + 1" in sl, "休眠未作废在飞探活")
need('backend.refreshConnStatus(plugin, "resume' in sl, "唤醒未走统一探活入口")
need("local RESUME_PROBE_MAX_ATTEMPTS = 4" in sl, "唤醒探活未限制为四次尝试")
need("attempt < RESUME_PROBE_MAX_ATTEMPTS" in sl, "唤醒探活未保留前三次失败为连接中")

print("conn_freeze_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.98 连接冻结静态契约未通过"

case_finish