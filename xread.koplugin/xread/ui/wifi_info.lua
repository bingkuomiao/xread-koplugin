-- xread/ui/wifi_info.lua — 顶栏 Wi-Fi 图标点击后的网络信息弹窗（0.7.66）
-- 以前当前 SSID 直接铺在图标右边：网络名长短不同会把昵称左右两侧的间距拉得不一样，
-- 顶栏也白占了 24% 行宽。现在图标只表示「有 Wi-Fi」，具体信息点一下看弹窗。
-- 首页 header 与正文顶栏共用这一份，两页点同一个图标看到的内容完全一致。
local _ = require("gettext")
local Safe = require("xread.core.err").scope("wifiinfo")
local MessageBox = require("xread.ui.message_box")

local M = {}

--- 把 ActivityStatus.wifi_info() 读数整理成弹窗两段文案。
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

--- 弹出 Wi-Fi 信息卡（单例与置顶语义由 MessageBox/Overlay 负责）。
function M.show()
    local ActivityStatus = require("xread.core.activity_status")
    local info
    Safe.safe(function() info = ActivityStatus.wifi_info() end)
    local head, note = M.texts(info)
    return MessageBox.show{
        title = _("我的网络"),
        msg = head,
        note = note,
        left_align = true,
        buttons = { { text = _("知道了"), bold = true } },
    }
end

return M