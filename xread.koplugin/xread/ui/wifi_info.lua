-- xread/ui/wifi_info.lua — 顶栏 Wi-Fi 图标点击后的网络信息弹窗（0.7.66；0.7.70 改分组信息卡）
-- 以前当前 SSID 直接铺在图标右边：网络名长短不同会把昵称左右两侧的间距拉得不一样，
-- 顶栏也白占了 24% 行宽。现在图标只表示「有 Wi-Fi」，具体信息点一下看弹窗。
-- 首页 header 与正文顶栏共用这一份，两页点同一个图标看到的内容完全一致。
-- 0.7.70：布局与「关于本机」统一，走 InfoPanel（分组标题 + 白卡片行 + 灰色提示）。
local _ = require("gettext")
local Safe = require("xread.core.err").scope("wifiinfo")

local M = {}

--- 把 ActivityStatus.wifi_info() 读数整理成弹窗两段文案（首页/正文旧接口保留，供单测与兼容）。
--- @return head 主信息（网络名 / 状态）、note 明细多行
function M.texts(info)
    info = type(info) == "table" and info or {}
    local ssid = tostring(info.ssid or "")
    local on = info.on == true
    local connected = info.connected == true
    local head
    if not on then
        head = _("Wi-Fi 未开启")
    elseif ssid ~= "" then
        head = ssid
    elseif connected then
        head = _("Wi-Fi 已连接")
    else
        head = _("Wi-Fi 未连接")
    end
    local rows = {}
    local function push(label, value)
        value = tostring(value or "")
        if value ~= "" then rows[#rows + 1] = label .. "：" .. value end
    end
    push(_("状态"), not on and _("已关闭") or (connected and _("已连接") or _("未连接")))
    push(_("接口"), info.iface)
    push(_("IP 地址"), info.ipv4)
    push(_("MAC 地址"), info.mac)
    if #rows == 0 then
        return head, _("拿不到本机网络信息，可到系统 Wi-Fi 设置里查看。")
    end
    return head, table.concat(rows, "\n")
end

--- 组装 InfoPanel 描述：与「关于本机」同款分组标题 + 标签/取值行。
function M.spec(info)
    info = type(info) == "table" and info or {}
    local ssid = tostring(info.ssid or "")
    local on = info.on == true
    local connected = info.connected == true
    local state = (not on) and _("已关闭") or (connected and _("已连接") or _("未连接"))
    local name = ssid
    if name == "" then
        name = (not on) and _("未开启") or (connected and _("已连接") or _("未连接"))
    end
    local rows = {
        { label = _("网络名称"), value = name },
        { label = _("状态"), value = state },
    }
    local function push(label, value)
        value = tostring(value or "")
        if value ~= "" then rows[#rows + 1] = { label = label, value = value } end
    end
    push(_("接口"), info.iface)
    push(_("IP 地址"), info.ipv4)
    push(_("MAC 地址"), info.mac)
    local hints = {}
    if tostring(info.iface or "") == "" and tostring(info.ipv4 or "") == ""
        and tostring(info.mac or "") == "" then
        hints[1] = _("拿不到本机网络信息，可到系统 Wi-Fi 设置里查看。")
    end
    return {
        title = _("我的网络"),
        groups = {
            { title = _("网络信息"), rows = rows },
        },
        hints = hints,
    }
end

--- 弹出 Wi-Fi 信息卡（单例与置顶语义由 Modal/Overlay 负责）。
function M.show()
    local ActivityStatus = require("xread.core.activity_status")
    local info
    Safe.safe(function() info = ActivityStatus.wifi_info() end)
    local InfoPanel = require("xread.ui.info_panel")
    return InfoPanel.new(M.spec(info)):show()
end

return M