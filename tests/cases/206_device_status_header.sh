#!/bin/bash
# TC-206 0.7.66 顶栏设备状态：Wi-Fi 纯图标 + 点击弹窗看信息 / 实际电量 / 默认字号 23
# 1) ActivityStatus 统一读电量（PowerDevice:getCapacity）与网络明细（wifi_info）；
# 2) 首页 header 与正文顶栏的 Wi-Fi 都只画图标、点开走同一份 xread/panels/wifi_info 弹窗，
#    不再把 SSID 铺在图标右边（那样昵称两侧间距会被网络名长短拉歪）；
# 3) 正文默认字号 FONT_SIZE_DEFAULT = 23。
CASE_ID="206_device_status_header"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-206 顶栏 Wi-Fi 图标弹窗/电量与默认字号 25"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

status = read("core/activity_status")
assert "function M.device_status()" in status, "缺少 device_status 统一读数"
assert "function M.wifi_status()" in status, "缺少 wifi_status"
assert "function M.wifi_info()" in status, "缺少 wifi_info 网络明细读数"
assert "function M.battery_text()" in status, "缺少 battery_text"
assert '"ui/network/manager"' in status and "getCurrentNetwork" in status, "Wi-Fi 名称未走 NetworkMgr:getCurrentNetwork"
assert '"ffi/netinfo"' in status, "网络明细未走 KOReader ffi/netinfo"
assert "getCapacity" in status, "电量未走 PowerDevice:getCapacity"

# 0.7.66：Wi-Fi 信息弹窗只有一份实现，首页与正文共用
wifi = read("panels/wifi_info")
assert "function M.show()" in wifi, "Wi-Fi 信息弹窗缺少 show"
assert "function M.texts(" in wifi, "Wi-Fi 信息弹窗缺少可单测的文案组装"
assert "function M.spec(" in wifi, "Wi-Fi 信息弹窗缺少 InfoPanel 分组描述"
assert "InfoPanel.new(M.spec(info)):show()" in wifi, "Wi-Fi 信息弹窗没有走关于本机同款 InfoPanel"
assert "ActivityStatus.wifi_info()" in wifi, "Wi-Fi 信息弹窗没有读 ActivityStatus.wifi_info"

layout = read("home/layout")
assert 'self.opts.wifi_icon or "wifi"' in layout, "首页 header 没有渲染 Wi-Fi 图标"
assert "self.opts.battery_text" in layout, "首页 header 未渲染 battery_text"
assert "end,self.opts.on_wifi,0)" in layout, "Wi-Fi 仍不应回退到书架快捷入口"
assert "self.opts.wifi_text" not in layout, "首页 header 仍在顶栏渲染 SSID 文本"

home = read("home/home_screen")
assert "wifi_text = dev_status.wifi_text" not in home, "首页初始 opts 仍带 wifi_text（SSID 不该进顶栏）"
assert "battery_text = dev_status.battery_text" in home, "首页初始 opts 未带 battery_text"
assert "on_wifi = function() env.Ctx.WifiInfo.show() end" in home, "首页 Wi-Fi 图标未恢复网络信息弹窗"
assert "on_wifi = function() end" not in home, "首页 Wi-Fi 图标仍为无动作"
ticker = read("home/home_ticker")
assert "ActivityStatus.device_status()" in ticker and "updateHeader(patch)" in ticker, "首页心跳未刷新电量"
assert "patch.wifi_text" not in ticker, "首页心跳仍在按 SSID 重排顶栏"

rt = read("reader/reader_toolbar_ui")
assert "dev_status.battery_text" in rt, "正文顶栏未用真实电量"
qp = read("reader/quick_panel")
assert "wifi_callback = function() end" in qp, "正文 Wi-Fi 图标仍可点击弹窗（0.8.128 起不弹窗）"
assert "WifiInfo.show()" not in qp, "正文仍残留 Wi-Fi 信息弹窗入口"
assert "wifi_label" not in rt, "正文顶栏仍传 wifi_label（SSID 不该进顶栏）"
toolbar = read("uikit/reader_toolbar") + read("uikit/reader_toolbar_content")
assert 'label = header.wifi_label' not in toolbar, "正文顶栏仍在显示 Wi-Fi 名称"
assert toolbar.count('{icon = "wifi", icon_only = true, enabled = type(header.wifi_callback) == "function"') == 2, \
    "正文 Wi-Fi 不是纯图标（有/无蓝牙两条分支都要改）"

font = read("feature/feature_font")
assert "local FONT_SIZE_DEFAULT = 23" in font, "默认正文字号不是 23"

print("device_status_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.66 顶栏状态静态契约未通过"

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
-- 网络明细读硬件（ioctl），单测里用空实现替掉，只测文案组装
package.loaded["ffi/netinfo"] = {
    new = function() return { retrieve = function() return {} end, free = function() end } end,
}
-- 弹窗底座依赖 ffi/util（要 libkoreader-lfs），单测只验文案：把提示卡换成空实现
package.loaded["xread.panels.message_box"] = { show = function() return true end }
-- 0.7.92：repaint 依赖 ui/geometry 计算合并矩形；单测不加载 KOReader 整套 dbg 链，给空实现
package.loaded["ui/geometry"] = { new = function(_, o) return o end }
local A = require("xread.core.activity_status")
local d = A.device_status()
print("status battery=" .. tostring(d.battery_text) .. " wifi=" .. tostring(d.wifi_text))
local info = A.wifi_info()
print("info on=" .. tostring(info.on) .. " connected=" .. tostring(info.connected) .. " ssid=" .. tostring(info.ssid))
package.loaded["ui/network/manager"] = { isWifiOn = function() return false end }
local off = A.device_status()
print("offwifi=" .. tostring(off.wifi_text))
local offinfo = A.wifi_info()
print("offinfo on=" .. tostring(offinfo.on) .. " ssid=[" .. tostring(offinfo.ssid) .. "]")
-- activity_status 在 require 时已捕获 device 表，这里必须就地改同一张表
package.loaded["device"].getPowerDevice = function() return { getCapacity = function() return nil end } end
print("nobatt=" .. tostring(A.battery_text()))
-- 弹窗文案：主信息是网络名，明细是状态/接口/IP/MAC
local W = require("xread.panels.wifi_info")
local head, note = W.texts({ on = true, connected = true, ssid = "MyHomeWiFi", iface = "wlan0",
    ipv4 = "192.168.1.8", mac = "aa:bb:cc:dd:ee:ff" })
print("card head=" .. tostring(head) .. " note=" .. tostring(note):gsub("\n", "|"))
local hoff = W.texts({ on = false })
print("cardoff=" .. tostring(hoff))
local sp = W.spec({ on = true, connected = true, ssid = "MyHomeWiFi", iface = "wlan0",
    ipv4 = "192.168.1.8", mac = "aa:bb:cc:dd:ee:ff" })
print("spec=" .. tostring(sp.title) .. "/" .. tostring(sp.groups[1].title or "") .. "/" .. tostring(#sp.groups[1].rows))
local spoff = W.spec({ on = false })
print("specoff=" .. tostring(spoff.groups[1].rows[1].value) .. "/" .. tostring(spoff.groups[1].rows[2].value)
    .. "/rows=" .. tostring(#spoff.groups[1].rows))
LUA
)
echo "$unit_out"
echo "$unit_out" | grep -q 'status battery=73% wifi=MyHomeWiFi' || fail "设备状态读数错误：$unit_out"
echo "$unit_out" | grep -q 'info on=true connected=true ssid=MyHomeWiFi' || fail "网络明细读数错误：$unit_out"
echo "$unit_out" | grep -q 'offwifi=未连接' || fail "Wi-Fi 关闭文案错误：$unit_out"
echo "$unit_out" | grep -q 'offinfo on=false ssid=\[\]' || fail "Wi-Fi 关闭明细错误：$unit_out"
echo "$unit_out" | grep -q 'nobatt=--%' || fail "电量缺失兜底错误：$unit_out"
echo "$unit_out" | grep -q 'card head=MyHomeWiFi note=连接状态：已连接|网络接口：wlan0|网络地址：192.168.1.8|物理地址：aa:bb:cc:dd:ee:ff' \
    || fail "Wi-Fi 信息弹窗文案错误：$unit_out"
echo "$unit_out" | grep -q 'cardoff=Wi-Fi 未开启' || fail "Wi-Fi 关闭时弹窗标题错误：$unit_out"
echo "$unit_out" | grep -q 'spec=我的网络//5' || fail "Wi-Fi 信息卡分组字段数量错误：$unit_out"
echo "$unit_out" | grep -q 'specoff=未开启/已关闭/rows=2' || fail "Wi-Fi 关闭时信息卡兜底错误：$unit_out"

case_finish