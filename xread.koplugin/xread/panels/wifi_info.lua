-- xread/panels/wifi_info.lua — 顶栏 Wi-Fi 图标点击后的网络信息弹窗（0.7.66；0.7.70 改分组信息卡）
-- 以前当前 SSID 直接铺在图标右边：网络名长短不同会把昵称左右两侧的间距拉得不一样，
-- 顶栏也白占了 24% 行宽。现在图标只表示「有 Wi-Fi」，具体信息点一下看弹窗。
-- 首页 header 与正文顶栏共用这一份，两页点同一个图标看到的内容完全一致。
-- 0.7.70：布局与「关于本机」统一，走 InfoPanel（分组白卡片行 + 灰色提示）。
-- 0.7.71：去掉小标题「网络信息」，网络名称取值加粗，左标签统一四字（连接状态/网络接口/网络地址/物理地址）。
local _ = require("gettext")
local Safe = require("xread.core.err").scope("wifiinfo")
local Repaint = require("xread.uikit.repaint")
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
    push(_("连接状态"), not on and _("已关闭") or (connected and _("已连接") or _("未连接")))
    push(_("网络接口"), info.iface)
    push(_("网络地址"), info.ipv4)
    push(_("物理地址"), info.mac)
    if #rows == 0 then
        return head, _("拿不到本机网络信息，可到系统 Wi-Fi 设置里查看。")
    end
    return head, table.concat(rows, "\n")
end
--- 组装 InfoPanel 描述：与「关于本机」同款白卡片行；0.7.71 起无分组小标题。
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
        { label = _("网络名称"), value = name, value_bold = true },
        { label = _("连接状态"), value = state },
    }
    local function push(label, value)
        value = tostring(value or "")
        if value ~= "" then rows[#rows + 1] = { label = label, value = value } end
    end
    push(_("网络接口"), info.iface)
    push(_("网络地址"), info.ipv4)
    push(_("物理地址"), info.mac)
    local hints = {}
    if tostring(info.iface or "") == "" and tostring(info.ipv4 or "") == ""
        and tostring(info.mac or "") == "" then
        hints[1] = _("拿不到本机网络信息，可到系统 Wi-Fi 设置里查看。")
    end
    return {
        title = _("我的网络"),
        -- 0.7.71：去掉「网络信息」小标题，标题下留白后直接进入白卡片，避免多一行层级。
        groups = {
            { rows = rows },
        },
        hints = hints,
        -- 0.7.79：与地址管理/账号管理（FormPanel 的 saveAndClose）统一关闭方式——
        -- 业务层自己关闭面板。InfoPanel 会把 dialog 作为参数传给本回调，这里直接
        -- Repaint.close(d)，不再依赖 InfoPanel 组件层的兜底。
        on_close = function(d)
            if d then Repaint.close(d) end
        end,
    }
end
--- 弹出 Wi-Fi 信息卡（单例与置顶语义由 Modal/Overlay 负责）。
function M.show()
    local ActivityStatus = require("xread.core.activity_status")
    local info
    Safe.safe(function() info = ActivityStatus.wifi_info() end)
    local InfoPanel = require("xread.panels.info_panel")
    return InfoPanel.new(M.spec(info)):show()
end
return M
