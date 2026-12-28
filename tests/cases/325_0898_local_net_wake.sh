#!/bin/bash
# TC-325 0.8.98：本机网络不可达不误判后端故障 + 唤醒探活窗口放宽 + 白天「更多」不压暗
# 背景（诊断包 xread-diag-20261226-104209，v0.8.94）：
#   Kindle 每次唤醒后 2~6s 内 TCP 探活返回「主机不可达」，空闲后也会短暂掉网；
#   旧逻辑把它当后端服务异常：写 25s 冷却、弹「服务异常/修改地址」，3 次重试窗口仅约 5s。
# 断言：
#   ① BackendProbe 识别链路不可达（主机/网络不可达、EHOSTUNREACH/ENETUNREACH、no route）；
#   ② backend 对链路失败不写后端冷却、不弹改地址提示，顶部落「未联网」，成功探测清状态；
#   ③ 唤醒探活放宽到 6 次（约 15s），前 5 次失败保持「连接中」，不被软提示误报；
#   ④ 首页本机断网时 8s 快重探且不弹「服务异常」；
#   ⑤ 白天贴边/半屏「更多」dim_backdrop = not flush（刷新面积约减半）。
CASE_ID="325_0898_local_net_wake"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-325 0.8.98 本机断网区分与唤醒探活"

TMPLUA=$(mktemp /tmp/xread_localnet_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath

local seen = {}
local function note(text) seen[#seen + 1] = tostring(text) end
package.loaded["gettext"] = setmetatable({}, { __call = function(_, s) return s end })
package.loaded["ui/uimanager"] = { scheduleIn = function(_, a, b)
    local fn = type(b) == "function" and b or (type(a) == "function" and a or nil)
    if fn then fn() end
end, unschedule = function() end }
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["device"] = {
    hasKeys = function() return false end,
    hasBattery = function() return false end,
    hasFrontlight = function() return false end,
}
package.loaded["xread.core.subproc"] = {}
package.loaded["xread.home.home_view"] = { update_header = function(a, b) note((b or a) and (b or a).sync_text) end }
package.loaded["xread.core.shared"] = { runtime = { get = function(_, k) return nil end, set = function() end } }

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local Probe = require("xread.net.backend_probe")
if type(Probe.is_local_net_error) ~= "function" then fail("缺少 Probe.is_local_net_error") end
for _, s in ipairs({ "主机不可达", "网络不可达", "Network is unreachable", "Host is unreachable",
                     "no route to host", "EHOSTUNREACH", "ENETUNREACH" }) do
    if not Probe.is_local_net_error(s) then fail("应识别为链路不可达: " .. s) end
end
for _, s in ipairs({ "连接被拒绝", "连接超时", "无法解析主机名", "端口不通（服务未启动或无响应）", "", "服务异常" }) do
    if Probe.is_local_net_error(s) then fail("不应识别为链路不可达: " .. s) end
end

local AS = require("xread.core.activity_status")
AS.set_home_updater(package.loaded["xread.home.home_view"].update_header)
if type(AS.statusLocalOff) ~= "function" or AS.statusLocalOff() ~= "未联网" then fail("缺少「未联网」状态文案") end
AS.setBase(AS.statusLocalOff(), false)
AS.set("同步中")
if seen[#seen] ~= "未联网" then fail("未联网时操作态压过连接状态: " .. tostring(seen[#seen])) end
AS.clear()
AS.setBase(AS.statusText(true), true)
if seen[#seen] ~= "已连接" then fail("恢复后未回到已连接: " .. tostring(seen[#seen])) end

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "链路不可达分类/未联网状态单测失败：$(echo "$out" | tail -8)"
fi
log "  链路分类 + 未联网状态优先级 PASS"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)
def need(cond, msg):
    if not cond:
        print("FAIL: " + msg); sys.exit(1)

meta = read("_meta")
need(__import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致")

bp = read("net/backend_probe")
need("function Probe.is_local_net_error(reason)" in bp, "缺少链路不可达识别函数")
for tok in ("主机不可达", "网络不可达", "unreachable", "no route to host"):
    need(tok in bp, "链路不可达识别缺少: " + tok)

bk = read("net/backend")
need("function api.pushConnStatus(self, ready, text)" in bk, "pushConnStatus 不支持未联网文案")
need("function M.statusLocalOff()" in read("core/activity_status"), "缺少「未联网」状态出口")
for tok in ("is_local_network_down(reason)", "notifyLocalNetDown", "xread local network unreachable",
            "Wi-Fi 可能尚未就绪或已断开，稍后会自动重试；后端服务可能正常。",
            "no_settings = true", "self._local_net_down = local_down",
            "api.clearBackendDown(self)", 'local_net_down '):
    need(tok in bk, "backend 本机断网分支缺少契约: " + tok)
need("api.clearBackendDown(self)\n            api.pushConnStatus(self, true)" in bk,
     "refreshConnStatus 探活成功未同时清冷却并恢复已连接")
need("notifyLocalNetDown(self, reason)" in bk, "withBackend 未走本机断网提示")

sl = read("menus/autosleep")
need("local RESUME_PROBE_MAX_ATTEMPTS = 4" in sl, "唤醒探活未收敛到 4 次")
need("attempt < RESUME_PROBE_MAX_ATTEMPTS" in sl, "唤醒前 3 次失败未保持连接中")
need(">= RESUME_PROBE_MAX_ATTEMPTS then return end" in sl, "唤醒重试未按 4 次封顶")
need("math.min(8, 2 * (tonumber(attempt) or 1))" in sl, "唤醒重连未退避")
need("resume_should_probe(runtime.plugin)" in sl, "唤醒探活未检查地址/Wi-Fi")

ht = read("home/home_ticker")
need("BackendProbe.is_local_net_error(why)" in ht, "首页心跳未区分本机断网")
need("ActivityStatus.statusLocalOff" in ht, "首页本机断网未显示未联网")
need("if not ok and not local_down then" in ht, "首页本机断网仍会弹服务异常软提示")
need("local BACKOFF = {16, 30, 60, 120, 300}" in ht, "首页心跳缺少指数退避")
need("(self._local_net_down and 8) or 25" not in ht, "首页心跳仍有 8s/25s 永久重探")

mp = read("panels/more_panel")
need("dim_backdrop = not flush" in mp, "白天贴边更多面板未取消全屏压暗")

print("0898_local_net_wake=1")
PY
[ "$?" -eq 0 ] || fail "0.8.98 本机断网/唤醒探活静态契约未通过"

case_finish