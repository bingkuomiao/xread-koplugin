#!/bin/bash
# TC-206 0.7.65 顶栏设备状态（Wi-Fi 名称 / 实际电量）与默认字号 25
# 1) ActivityStatus.device_status 统一读 NetworkMgr 当前 SSID 与 PowerDevice 电量；
# 2) 首页 header 与正文顶栏都消费 wifi_text / battery_text；
# 3) 正文默认字号 FONT_SIZE_DEFAULT = 25。
CASE_ID="206_device_status_header"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-206 顶栏 Wi-Fi 名称/电量与默认字号 25"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

status = read("xread/core/activity_status.lua")
assert "function M.device_status()" in status, "缺少 device_status 统一读数"
assert "function M.wifi_status()" in status, "缺少 wifi_status"
assert "function M.battery_text()" in status, "缺少 battery_text"
assert '"ui/network/manager"' in status and "getCurrentNetwork" in status, "Wi-Fi 名称未走 NetworkMgr:getCurrentNetwork"
assert "getCapacity" in status, "电量未走 PowerDevice:getCapacity"

layout = read("xread/home/layout.lua")
assert "self.opts.wifi_text" in layout, "首页 header 未渲染 wifi_text"
assert "self.opts.battery_text" in layout, "首页 header 未渲染 battery_text"
assert "end,self.opts.on_wifi,0)" in layout, "Wi-Fi 仍不应回退到书架快捷入口"

home = read("xread/home/home_screen.lua")
assert "wifi_text = dev_status.wifi_text" in home, "首页初始 opts 未带 wifi_text"
assert "battery_text = dev_status.battery_text" in home, "首页初始 opts 未带 battery_text"
ticker = read("xread/home/home_ticker.lua")
assert "ActivityStatus.device_status()" in ticker and "updateHeader(patch)" in ticker, "首页心跳未刷新 Wi-Fi/电量"

rt = read("xread/reader/reader_toolbar_ui.lua")
assert "dev_status.battery_text" in rt and "dev_status.wifi_text" in rt, "正文顶栏未用真实电量/Wi-Fi 名称"
assert "wifi_label = wifi_label" in rt, "正文顶栏未传 wifi_label"
toolbar = read("xread/xreadui/reader_toolbar.lua")
assert "label = header.wifi_label" in toolbar, "正文顶栏 Wi-Fi 仍未显示名称"
assert "icon_only = true, enabled = type(header.wifi_callback)" not in toolbar, "正文 Wi-Fi 仍是纯图标"
assert "set_ref(self._text_refs.wifi,header.wifi_label" in toolbar, "正文顶栏未支持刷新 wifi_label"

font = read("xread/feature/feature_font.lua")
assert "local FONT_SIZE_DEFAULT = 25" in font, "默认正文字号不是 25"

print("device_status_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.65 顶栏状态静态契约未通过"

unit_out=$("/opt/koreader/lib/koreader/luajit" - "$PLUGIN_SRC" <<'LUA' 2>&1
local plugin = arg[1]
package.path = plugin .. "/?.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["gettext"] = function(s) return s end
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["ui/uimanager"] = {}
package.loaded["device"] = {
    hasBattery = function() return true end,
    getPowerDevice = function() return { getCapacity = function() return 73.4 end } end,
}
package.loaded["ui/network/manager"] = {
    isWifiOn = function() return true end,
    isConnected = function() return true end,
    getCurrentNetwork = function() return { ssid = "MyHomeWiFi" } end,
}
local A = require("xread.core.activity_status")
local d = A.device_status()
print("status battery=" .. tostring(d.battery_text) .. " wifi=" .. tostring(d.wifi_text))
package.loaded["ui/network/manager"] = { isWifiOn = function() return false end }
local off = A.device_status()
print("offwifi=" .. tostring(off.wifi_text))
package.loaded["device"] = {
    hasBattery = function() return true end,
    getPowerDevice = function() return { getCapacity = function() return nil end } end,
}
print("nobatt=" .. tostring(A.battery_text()))
LUA
)
echo "$unit_out"
echo "$unit_out" | grep -q 'status battery=73% wifi=MyHomeWiFi' || fail "设备状态读数错误：$unit_out"
echo "$unit_out" | grep -q 'offwifi=未连接' || fail "Wi-Fi 关闭文案错误：$unit_out"
echo "$unit_out" | grep -q 'nobatt=--%' || fail "电量缺失兜底错误：$unit_out"

case_finish
