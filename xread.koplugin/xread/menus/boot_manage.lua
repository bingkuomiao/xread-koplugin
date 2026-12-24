local UIManager = require("ui/uimanager"); local Device = require("device"); local Screen = Device.screen
local VerticalGroup = require("ui/widget/verticalgroup"); local VerticalSpan = require("ui/widget/verticalspan")
local HorizontalGroup = require("ui/widget/horizontalgroup"); local HorizontalSpan = require("ui/widget/horizontalspan")
local TextBoxWidget = require("ui/widget/textboxwidget"); local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font"); local _ = require("gettext")

local M = {}; local D
function M.setup(deps) D = deps; return M end
function M.show(self)
    local SHARED, guard, Autotest = D.SHARED, D.guard, D.Autotest
    local AutoSleep, Frontlight = D.AutoSleep, D.Frontlight
    local PanelMetrics, MenuBuilder, SettingRows = D.PanelMetrics, D.MenuBuilder, D.SettingRows
    local Repaint, LightControl, BOOT_TARGETS = D.Repaint, D.LightControl, D.BootTargets
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local W = sw
    local PM = PanelMetrics.new{ W = W, sh = sh }
    local pad, inner_w, hpad, content_w, row_h =
        PM.pad, PM.inner_w, PM.hpad, PM.content_w, PM.row_h
    row_h = math.min(row_h, Screen:scaleBySize(34))
    local face_title, face_group, face_row, face_value, face_hint =
        PM.face_title, PM.face_group, PM.face_row, PM.face_value, PM.face_hint
    local label_w = math.floor(content_w * 0.50)
    local ctl_w = math.max(1, content_w - label_w)
    local MB = MenuBuilder.new{
        inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
        label_w = label_w, ctl_w = ctl_w,
        faces = { group = face_group, row = face_row, value = face_value },
        title = { color = Blitbuffer.COLOR_BLACK, gap_top = Screen:scaleBySize(4) },
    }
    local SegButton = SettingRows.segButton(Font:getFace("cfont", 17))
    local seg_h = math.max(Screen:scaleBySize(28), row_h - Screen:scaleBySize(14))
    local cur = SHARED.services.boot.bootTarget(self)
    local SHELF_LAYOUT_OPTIONS = {
        { key = "4x4", label = _("4x4布局"), desc = _("每页 4 行 4 列") },
        { key = "3x3", label = _("3x3布局"), desc = _("每页 3 行 3 列") },
    }
    local shelf_cur = SHARED.services.settings_log.shelfLayoutMode(self)
    local dialog
    local close_self = function() Repaint.close(dialog) end
    local function refreshBootManage(region)
        if dialog then Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect) end
    end
    local rows = VerticalGroup:new{ align = "left" }
    rows[#rows + 1] = MB.group_title(_("开机界面"))
    local items, boot_rows, boot_labels = {}, {}, {}
    for _i, t in ipairs(BOOT_TARGETS) do
        local key, active = t.key, t.key == cur
        boot_labels[key] = t.label
        local r
        r = MB.row((active and "● " or "○ ") .. t.label, active and _("当前") or "",
            function()
                if key == cur then return end
                local region = Repaint.region_of(boot_rows[cur], boot_rows[key])
                SHARED.services.settings_log.saveSetting(self, "boot_target", key)
                cur = key
                for k, rr in pairs(boot_rows) do
                    local hit = k == cur
                    rr:setLabel((hit and "● " or "○ ") .. boot_labels[k])
                    rr:setValue(hit and _("当前") or "")
                end
                refreshBootManage(region)
            end, { value_bold = active })
        boot_rows[key] = r
        items[#items + 1] = r
    end
    rows[#rows + 1] = MB.card(items)
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = TextBoxWidget:new{
        text = _("选择启动后进入的界面；下次开机生效。"),
        face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
        width = inner_w, alignment = "left",
    }
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = MB.group_title(_("书架布局"))
    local layout_items, layout_rows, layout_labels, layout_descs = {}, {}, {}, {}
    for _i, opt in ipairs(SHELF_LAYOUT_OPTIONS) do
        local key, active = opt.key, opt.key == shelf_cur
        layout_labels[key], layout_descs[key] = opt.label, opt.desc
        local r
        r = MB.row((active and "● " or "○ ") .. opt.label, active and _("当前") or opt.desc,
            function()
                if key == shelf_cur then return end
                local region = Repaint.region_of(layout_rows[shelf_cur], layout_rows[key])
                SHARED.services.settings_log.saveSetting(self, "shelf_layout", key)
                shelf_cur = key
                for k, rr in pairs(layout_rows) do
                    local hit = k == shelf_cur
                    rr:setLabel((hit and "● " or "○ ") .. layout_labels[k])
                    rr:setValue(hit and _("当前") or layout_descs[k])
                end
                SHARED.services.boot.refreshHomeForShelfLayout(self)
                refreshBootManage(region)
            end, { value_bold = active })
        layout_rows[key] = r
        layout_items[#layout_items + 1] = r
    end
    rows[#rows + 1] = MB.card(layout_items)
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = TextBoxWidget:new{
        text = _("选择每页行列布局，修改后立即生效；我的书架与本地书架同时生效。"),
        face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
        width = inner_w, alignment = "left",
    }
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = MB.group_title(_("休眠管理"))
    local IDLE_OPTIONS = { 0, 1, 5, 15, 30 }
    local function idle_text(minutes)
        if minutes <= 0 then return _("关闭") end
        return string.format(_("%d 分钟"), minutes)
    end
    local cur_idle = AutoSleep.get_idle_minutes(self)
    local idle_row
    idle_row = MB.row(_("自动休眠"), idle_text(cur_idle), function()
        local idx
        for i, v in ipairs(IDLE_OPTIONS) do
            if v == cur_idle then idx = i; break end
        end
        local next_idle
        if idx then
            next_idle = IDLE_OPTIONS[(idx % #IDLE_OPTIONS) + 1]
        else
            next_idle = IDLE_OPTIONS[1]
            for _, v in ipairs(IDLE_OPTIONS) do
                if v > cur_idle then next_idle = v; break end
            end
        end
        AutoSleep.set_idle_minutes(self, next_idle)
        cur_idle = next_idle
        idle_row:setValue(idle_text(cur_idle))
        refreshBootManage(Repaint.region_of(idle_row))
    end, { value_bold = true, arrow = true })
    local cover_supported = AutoSleep.cover_supported()
    local cover_on = AutoSleep.cover_enabled()
    local cover_on_now = cover_on
    local cover_row
    cover_row = MB.row(_("合盖休眠"),
        cover_supported and (cover_on_now and _("开启") or _("关闭")) or _("本机不支持"),
        function()
            if not cover_supported then return end
            cover_on_now = not cover_on_now
            AutoSleep.set_cover_enabled(self, cover_on_now)
            cover_row:setValue(cover_on_now and _("开启") or _("关闭"))
            refreshBootManage(Repaint.region_of(cover_row))
        end,
        { value_bold = cover_supported, arrow = cover_supported })
    rows[#rows + 1] = MB.card({ idle_row, cover_row })
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = TextBoxWidget:new{
        text = _("无操作达到设定时间后自动休眠；合盖休眠仅在设备支持时可用。"),
        face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
        width = inner_w, alignment = "left",
    }
    local light = Frontlight.frontlight_state()
    local light_supported = light ~= nil
    local light_h = math.max(row_h, Screen:scaleBySize(52))
    local light_ctl = LightControl.buildLightControl{
        enabled = light_supported,
        width = content_w,
        height = light_h,
        min = light and light.min or 0,
        max = light and light.max or 100,
        value = light and light.value or 0,
        active = light ~= nil and light.on == true,
        on_change = function(target, phase)
            if not light then return false end
            local actual = Frontlight.frontlight_set(light, target)
            if actual == false then return false end
            if phase == "commit" and Autotest.enabled() then
                Autotest.logf("boot_manage_light value=%s", tostring(actual))
                Autotest.flush()
            end
            return actual
        end,
        on_toggle = function()
            if not light then return nil end
            local on = Frontlight.frontlight_toggle()
            if on == nil then return nil end
            local st = Frontlight.frontlight_state() or light
            light = st
            if st.on == nil then st.on = on == true end
            if Autotest.enabled() then
                Autotest.logf("boot_manage_light on=%s value=%s", tostring(st.on), tostring(st.value))
                Autotest.flush()
            end
            return { on = st.on == true, value = st.value }
        end,
    }
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = MB.group_title(_("亮度调节"))
    rows[#rows + 1] = MB.card({
        HorizontalGroup:new{
            align = "center",
            HorizontalSpan:new{ width = hpad },
            light_ctl,
            HorizontalSpan:new{ width = hpad },
        },
    })
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = TextBoxWidget:new{
        text = light and _("拖动滑块或点击两侧按钮调节前光亮度，点击灯泡可开关前光，立即生效。")
            or _("本机不支持亮度调节。"),
        face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
        width = inner_w, alignment = "left",
    }
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = MB.group_title(_("屏保管理"))
    local wall_label = _("后端壁纸文件")
    local wall_btn = SegButton:new{
        text = _("同步"), width = math.min(ctl_w, Screen:scaleBySize(120)),
        height = seg_h, active = false,
        callback = function()
            Repaint.close(dialog)
            SHARED.services.lifecycle.next_tick(function() SHARED.services.menu_entries.syncWallpapers(self) end)
        end,
    }
    rows[#rows + 1] = MB.card({ MB.ctl_row(wall_label, wall_btn) })
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = TextBoxWidget:new{
        text = _("从服务器 wallpaper 目录同步屏保图片，并删除本机多余文件。"),
        face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
        width = inner_w, alignment = "left",
    }
    local pin_row, pin_change_row
    local function syncPinRows()
        local st = SHARED.services.pinlock.ui_state()
        if pin_row then pin_row:setValue(st.lock_value) end
        if pin_change_row then pin_change_row:setValue(st.change_value) end
        if dialog then Repaint.setDirty(dialog, Repaint.panel_mode(), Repaint.region_of(pin_row, pin_change_row) or dialog._xread_panel_rect) end
    end
    local function after_pin_change(ok)
        if ok then syncPinRows() end
    end
    local pin_state = SHARED.services.pinlock.ui_state()
    pin_row = MB.row(_("密码锁屏"), pin_state.lock_value, function()
        local st = SHARED.services.pinlock.ui_state()
        if not st.has_pin then
            SHARED.services.pinlock.open_setup(self, { after_verify = "set", on_done = after_pin_change })
        elseif st.lock_enabled then
            SHARED.services.pinlock.open_setup(self, { after_verify = "disable", on_done = after_pin_change })
        else
            SHARED.services.pinlock.open_setup(self, { after_verify = "enable", on_done = after_pin_change })
        end
    end, { value_bold = true, arrow = true })
    pin_change_row = MB.row(_("修改密码"), pin_state.change_value, function()
        SHARED.services.pinlock.open_setup(self, { after_verify = "set", on_done = after_pin_change })
    end, { value_bold = true, arrow = true })
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = MB.card({ pin_row, pin_change_row })
    rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
    rows[#rows + 1] = TextBoxWidget:new{
        text = _("开启后休眠唤醒需输入数字密码；修改或关闭前需验证当前密码。"),
        face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
        width = inner_w, alignment = "left",
    }
    if Autotest.enabled() then
        local ok_rows_h, rows_h = guard(function() return rows:getSize().h end)
        Autotest.logf("boot_manage_layout rows_h=%s screen_h=%s",
            tostring(ok_rows_h and rows_h or -1), tostring(sh))
    end
    dialog = MB.card_panel{
        title = _("插件管理"), rows = rows,
        inner_w = inner_w, pad = pad, sh = sh, W = W,
        face_title = face_title, edge = true, fullscreen = true,
        gap_top = pad,
        gap_bottom = 0,
        on_close = close_self,
    }
    if light_ctl and dialog then
        dialog._controls_ready = true
        dialog.closed = false
        dialog.panel_dimen = dialog.dimen or { x = 0, y = 0, w = W, h = sh }
        if type(light_ctl.bind) == "function" then light_ctl:bind(dialog) end
    end
    if Autotest.enabled() then
        Autotest.logf("boot_manage_open current=%s shelf_layout=%s",
            tostring(cur), tostring(shelf_cur))
        if light then
            Autotest.logf("boot_manage_light_state supported=1 min=%s max=%s value=%s",
                tostring(light.min), tostring(light.max), tostring(light.value))
        else
            Autotest.logf("boot_manage_light_state supported=0")
        end
        Autotest.flush()
    end
end

return M
