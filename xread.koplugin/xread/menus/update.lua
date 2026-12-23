-- xread.koplugin/xread/menus/update.lua
local Context = require("xread.core.context"); local Autotest = require("xread.core.autotest")
local json_update = require("xread.core.json")
local UIManager = require("ui/uimanager")
local Subproc = require("xread.core.subproc")
local Timer = require("xread.core.timer")
local Trapper = require("ui/trapper")
local Device = require("device")
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local function home_shown(self) local w = self and self._home_view; return w ~= nil and not w._miu_closed and UIManager:isWidgetShown(w) end
local MessageBox = require("xread.panels.message_box")
local Perf = require("xread.core.perf")
local ProgressToast = require("xread.panels.progress_toast")
local Repaint = require("xread.uikit.repaint")
local PinLock = require("xread.menus.pinlock")
local Net, AsyncHttp
local Err = require("xread.core.err")
local guard = Err.scope("update", "update.guard").safe
local checkUpdateBest
-- 0.8.43：关闭关于页/开始检查更新时取消在途版本查询子进程，避免 Kindle 多子进程并发。
local function cancel_about_fetch(self)
    self._about_fetch_token = (tonumber(self._about_fetch_token) or 0) + 1
    Timer.cancel("menu.update.about_fetch"); Timer.cancel("menu.update.about_slow_hint")
    local req = self._about_fetch_req; self._about_fetch_req = nil
    if req and AsyncHttp and type(AsyncHttp.cancel) == "function" then guard(function() AsyncHttp.cancel(req) end) end
    self._about_server_fetching = nil
end
local _update_check_seq = 0
local function update_result_path()
    _update_check_seq = _update_check_seq + 1
    local dir = os.getenv("TMPDIR")
    if not dir or dir == "" then dir = "/tmp" end
    return string.format("%s/xread_update_check_%d_%d.json", dir, os.time(), _update_check_seq)
end
local function childUpdateCheck(self, result_path, Shared)
    local function writeResult(tbl)
        local ok_enc, text = guard(function() return json_update.encode(tbl) end)
        if ok_enc and type(text) == "string" then Subproc.writeAtomic(result_path, text) end
    end
    local ok, res, res_err = guard(function()
        local client = self.client
        client:syncSettings(function(k, d) return Shared.services.settings_log.getSetting(self, k, d) end, { detach = true })
        local updater = require("xread.menus.updater"):new{ client = client, net = Net }
        local manifest, info = checkUpdateBest(updater)
        return { ok = true, manifest = manifest, info = info }
    end)
    if ok and type(res) == "table" then
        writeResult(res)
    else
        writeResult({ ok = false, err = tostring(res_err or res) })
    end
end
local function runUpdateCheckAsync(plugin, on_done, timeout_s, Shared)
    local function finish(...)
        local ok_cb, e = guard(on_done, ...)
        if not ok_cb then logger.warn("xread update check callback error:", tostring(e)) end
    end
    if Subproc.available() then
        local result_path = update_result_path()
        local pid = Subproc.start{
            path = result_path, log_tag = "update_check",
            child = function() childUpdateCheck(plugin, result_path, Shared) end,
        }
        if pid then
            Subproc.watch(pid, {
                path = result_path, interval = .15, first = .1, timeout = timeout_s or 25,
                exit_reason = "检查进程无响应", timeout_reason = "连接超时",
                on_result = function(text)
                    local ok_dec, data = guard(function() return json_update.decode(text) end)
                    if ok_dec and type(data) == "table" and data.ok and data.manifest and data.info then
                        finish(true, data.manifest, data.info)
                    else
                        local why = ok_dec and type(data) == "table" and data.err or nil
                        if why == nil or why == "" then
                            why = ok_dec and "检查进程未返回结果" or "检查结果无法解析"
                        end
                        finish(false, nil, nil, tostring(why))
                    end
                end,
                on_fail = function(reason) finish(false, nil, nil, reason) end,
            })
            return true
        end
    end
    local ok, manifest, info = guard(function()
        local updater = require("xread.menus.updater"):new{ client = plugin.client, net = Net }
        plugin.client:syncSettings(function(k, d) return Shared.services.settings_log.getSetting(plugin, k, d) end)
        return checkUpdateBest(updater)
    end)
    if ok and manifest and info then
        finish(true, manifest, info)
    elseif ok then
        finish(false, nil, nil, "本地和远端均没有检查可用的最新版本")
    else
        finish(false, nil, nil, tostring(info or manifest or ""))
    end
    return true
end
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Blitbuffer = require("ffi/blitbuffer")
local MenuBuilder = require("xread.panels.menu_builder")
local SettingRows = require("xread.panels.setting_rows")
local Font = require("ui/font")
local PanelMetrics = require("xread.panels.panel_metrics")
local Frontlight = require("xread.core.activity_status")
local AutoSleep = require("xread.menus.autosleep")
local Screen = Device.screen
local M = {}; local install_boot, install_update_check, install_about, install_apply
function M.setup(env)
    local XRead = env.XRead; Net, AsyncHttp = env.Net, env.AsyncHttp
    local BOOT_TARGETS = {
        { key = "home", label = _("我的首页"), desc = nil }, { key = "shelf", label = _("我的书架"), desc = nil }, { key = "koreader", label = _("原生界面"), desc = nil },
    }
    local api = {}; env.SHARED.services.boot = api
    install_boot(XRead, env, BOOT_TARGETS, api)
    install_update_check(XRead, env); install_about(XRead, env)
    install_apply(XRead, env, api)
end
install_boot = function(XRead, env, BOOT_TARGETS, api)
    local SHARED = env.SHARED
    function api.bootTarget(self)
        local v = tostring(SHARED.services.settings_log.getSetting(self, "boot_target", "home") or "home")
        for _i, t in ipairs(BOOT_TARGETS) do
            if t.key == v then return v end
        end
        return "home"
    end
    function api.refreshHomeForShelfLayout(self)
        local hv = self._home_view
        if not hv or hv._miu_closed then return false end
        local ok = guard(function()
            SHARED.services.home.showHome(self, self._home_shelf_page or 1)
        end)
        return ok == true
    end
    function api.showBootManage(self)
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
        local cur = api.bootTarget(self)
        local SHELF_LAYOUT_OPTIONS = {
            { key = "4x4", label = _("4x4布局"), desc = _("每页 4 行 4 列") },
            { key = "3x3", label = _("3x3布局"), desc = _("每页 3 行 3 列") },
        }
        local shelf_cur = SHARED.services.settings_log.shelfLayoutMode(self)
        local dialog
        local close_self = function() Repaint.close(dialog) end
        local function refreshBootManage()
            if dialog then Repaint.setDirty(dialog, Repaint.panel_mode()) end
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
                    SHARED.services.settings_log.saveSetting(self, "boot_target", key)
                    cur = key
                    for k, rr in pairs(boot_rows) do
                        local hit = k == cur
                        rr:setLabel((hit and "● " or "○ ") .. boot_labels[k])
                        rr:setValue(hit and _("当前") or "")
                    end
                    refreshBootManage()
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
                    SHARED.services.settings_log.saveSetting(self, "shelf_layout", key)
                    shelf_cur = key
                    for k, rr in pairs(layout_rows) do
                        local hit = k == shelf_cur
                        rr:setLabel((hit and "● " or "○ ") .. layout_labels[k])
                        rr:setValue(hit and _("当前") or layout_descs[k])
                    end
                    SHARED.services.boot.refreshHomeForShelfLayout(self)
                    refreshBootManage()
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
            refreshBootManage()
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
                refreshBootManage()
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
        local Toolbar = require("xread.uikit.reader_toolbar")
        local light_h = math.max(row_h, Screen:scaleBySize(52))
        local light_ctl = Toolbar.buildLightControl{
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
                UIManager:nextTick(function() SHARED.services.menu_entries.syncWallpapers(self) end)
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
            local st = PinLock.ui_state()
            if pin_row then pin_row:setValue(st.lock_value) end
            if pin_change_row then pin_change_row:setValue(st.change_value) end
            if dialog then Repaint.setDirty(dialog, Repaint.panel_mode()) end
        end
        local function after_pin_change(ok)
            if ok then syncPinRows() end
        end
        local pin_state = PinLock.ui_state()
        pin_row = MB.row(_("密码锁屏"), pin_state.lock_value, function()
            local st = PinLock.ui_state()
            if not st.has_pin then
                PinLock.open_setup(self, { after_verify = "set", on_done = after_pin_change })
            elseif st.lock_enabled then
                PinLock.open_setup(self, { after_verify = "disable", on_done = after_pin_change })
            else
                PinLock.open_setup(self, { after_verify = "enable", on_done = after_pin_change })
            end
        end, { value_bold = true, arrow = true })
        pin_change_row = MB.row(_("修改密码"), pin_state.change_value, function()
            PinLock.open_setup(self, { after_verify = "set", on_done = after_pin_change })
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
    require("xread.menus.update_wallpaper").setup(XRead, env, {
        Subproc = Subproc, json_update = json_update, ProgressToast = ProgressToast,
        Trapper = Trapper, guard = guard, logger = logger, T = T, _ = _,
    })
    local BOOT_RETRY_MAX = 200
    function api.applyBootTarget(self)
        if Autotest.enabled() and not os.getenv("XREAD_AUTOTEST_BOOT") then return end
        if SHARED.boot_target_started then return end
        SHARED.boot_target_started = true
        local target = api.bootTarget(self)
        if target == "koreader" then return end
        local function go(attempt)
            attempt = tonumber(attempt) or 1
            if SHARED.open_path or self._opening_book then return end
            local top = UIManager:getTopmostVisibleWidget()
            local own_top = (top == self._home_view) or (top == self._shelf_view)
            local base_ui = self.ui or Context.current(self)
            local base_ready = base_ui ~= nil and UIManager:isWidgetShown(base_ui)
            if not own_top and not base_ready and (top == nil or (top ~= base_ui and top ~= Context.current(self))) then
                if attempt < BOOT_RETRY_MAX then
                    Timer.after("menu.update.boot_retry", 0.1, function() go(attempt + 1) end)
                else
                    logger.warn("xread boot_target wait timeout", target, tostring(top))
                end
                return
            end
            logger.info("xread boot_target open", target, "attempt=" .. tostring(attempt))
            if target == "shelf" then
                if self._home_view and not self._home_view._miu_closed then
                    UIManager:close(self._home_view)
                    self._home_view = nil
                end
                SHARED.services.shelf.openShelf(self)
            else
                if home_shown(self) then return end
                SHARED.services.home.openHome(self)
            end
        end
        Timer.after("menu.update.boot_start", 0.05, function() go(1) end)
    end
end
install_update_check = function(XRead, env)
    local SHARED = env.SHARED; local api = SHARED.services.update or {}; SHARED.services.update = api
    function api._notifyUpdateWhenHomeReady(self, attempt)
        attempt = tonumber(attempt) or 0
        if SHARED.open_path or self._opening_book or not home_shown(self) then
            self._update_pending_notice = true
            return
        end
        if self._home_covers_busy == true and attempt < 25 then
            Timer.after("menu.update.notify_retry", 1, function() SHARED.services.update._notifyUpdateWhenHomeReady(self, attempt + 1) end)
            return
        end
        UIManager:nextTick(function() SHARED.services.update.notifyUpdateAvailable(self) end)
    end
    function api.notifyUpdateAvailable(self)
        local info = self._update_info
        if not info or not info.newer then return end
        local via_local = tostring(info.via or "") == "local"
        local text = via_local
            and T(_("插件目录里已备好新版本 %1，更新后自动重启。"),
                tostring(info.remote_version or ""))
            or T(_("发现新版本 %1（当前 %2）。"),
                tostring(info.remote_version or ""), tostring(info.local_version or ""))
        local notice
        notice = MessageBox.show{
            msg = _("发现新版本"),
            note = text,
            sticky = true,
            buttons = {
                { text = _("稍后"), callback = function() end },
                { text = _("更新"), bold = true,
                  callback = function()
                      if notice then guard(function() notice:close() end) end
                      if info.newer and self._update_manifest then
                          UIManager:nextTick(function() SHARED.services.update.confirmUpdate(self) end)
                      else
                          SHARED.services.update.showAboutPanel(self)
                      end
                  end },
            },
        }
    end
    local runUpdateCheck
    function api.quietUpdateCheck(self, delay)
        if os.getenv("XREAD_NO_UPDATER") == "1" then return end
        if self._update_check_started then return end
        self._update_check_started = true
        Timer.after("menu.update.quiet_check", delay or 45, function() runUpdateCheck(self) end)
    end
    local function handleUpdateResult(self, manifest, info)
        if Autotest.enabled() then
            Autotest.log("update_checked newer=" .. tostring(info.newer)
                .. " local=" .. tostring(info.local_version)
                .. " remote=" .. tostring(info.remote_version))
        end
        if info.newer and self._update_notified ~= info.remote_version then
            self._update_notified = info.remote_version
            self._update_manifest = manifest
            self._update_info = info
            self._update_notes = tostring(manifest.notes or "")
            logger.info("xread update available",
                tostring(info.local_version), "->", tostring(info.remote_version))
            if SHARED.open_path or self._opening_book then
                self._update_pending_notice = true
            else
                SHARED.services.update._notifyUpdateWhenHomeReady(self)
            end
        end
    end
    local function runUpdateCheckSyncLegacy(self)
        Trapper:wrap(function()
            local ok, updater = guard(function()
                return require("xread.menus.updater"):new{ client = self.client, net = Net }
            end)
            if not ok then Trapper:clear() return end
            if not self.client.accessToken then
                local u = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
                local p = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
                local addr = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
                if u ~= "" and p ~= "" then
                    guard(function()
                        self.client.address = addr
                        self.client:login(u, p)
                        self._token_addr = addr
                        self._token_user = u
                    end)
                end
            end
            local ok_check, manifest, info = guard(function() return checkUpdateBest(updater) end)
            Perf.finish("update_check", "newer=" .. tostring(info and info.newer) .. ",sync")
            Trapper:clear()
            if not ok_check or not manifest or not info then
                logger.warn("xread quiet update check failed:", tostring(ok_check and "no manifest" or manifest))
                return
            end
            handleUpdateResult(self, manifest, info)
        end)
    end
    runUpdateCheck = function(self)
        Perf.begin("update_check")
        if not Subproc.available() then
            runUpdateCheckSyncLegacy(self)
            return
        end
        local result_path = update_result_path()
        local pid = Subproc.start{
            path = result_path, log_tag = "update_check",
            child = function() childUpdateCheck(self, result_path, SHARED) end,
        }
        if not pid then
            runUpdateCheckSyncLegacy(self)
            return
        end
        Subproc.watch(pid, {
            path = result_path, interval = .3, timeout = 25,
            on_result = function(text)
                local ok_dec, data = guard(function() return json_update.decode(text) end)
                Perf.finish("update_check", "via=subprocess")
                if ok_dec and type(data) == "table" and data.ok and data.manifest and data.info then
                    handleUpdateResult(self, data.manifest, data.info)
                else
                    logger.warn("xread quiet update check failed (child):",
                        tostring(ok_dec and data and data.err or "no result"))
                end
            end,
            on_fail = function(reason, kind)
                Perf.finish("update_check", kind == "timeout" and "via=subprocess,timeout" or "via=subprocess,no-result")
                logger.warn("xread update check child failed:", tostring(reason))
            end,
        })
    end
end
install_about = function(XRead, env)
    local SHARED = env.SHARED; local api = SHARED.services.update or {}; SHARED.services.update = api
    local readable_error = env.readable_error
    local fetchAboutServerVersion
    function api.showAboutPanel(self, edge_panel)
        if self._about_panel_loading then return end
        cancel_about_fetch(self)
        if self._about_panel and self._about_panel.dialog
                and not self._about_panel.dialog._miu_closed
                and UIManager:isWidgetShown(self._about_panel.dialog) then
            return
        end
        self._about_panel_loading = true
        self._about_panel_edge = edge_panel == true
        Timer.after("menu.update.about_loading", 20, function() self._about_panel_loading = false end)
        local updater = require("xread.menus.updater"):new{ client = self.client, net = Net }
        local plugin_v = updater:getLocalVersion() or _("未知")
        local fw = nil
        guard(function()
            local Device = require("device")
            if Device.firmwareRevision then
                local rev = Device:firmwareRevision()
                if rev and rev ~= "" then fw = tostring(rev) end
            end
        end)
        if not fw then
            guard(function()
                fw = require("version"):getCurrentRevision()
            end)
        end
        local model_v, kindle_fw, screen_res = updater:getDeviceInfo()
        self._about_info = { plugin_v = plugin_v, server_v = nil, fw = fw or _("未知"),
            model = model_v, kindle_fw = kindle_fw, screen_res = screen_res }
        UIManager:nextTick(function()
            self._about_panel_loading = false
            SHARED.services.update._showAboutPanel(self)
        end)
        local fetch_token = self._about_fetch_token
        Timer.after("menu.update.about_fetch", 0.3, function()
            if self._about_fetch_token ~= fetch_token or not self._about_panel then return end
            fetchAboutServerVersion(self) end)
    end
    fetchAboutServerVersion = function(self)
        if not self._about_panel or self._about_server_fetching then return end
        self._about_server_fetching = true
        local function setRowLabel(label)
            local panel = self._about_panel
            if not panel then return end
            local ok, changed = panel:set_value("server", label)
            if ok and changed then
                guard(function() panel:repaint() end)
            end
        end
        setRowLabel(_("检测中…"))
        local reason
        guard(function()
            local addr = SHARED.services.backend.backendAddress(self)
            if addr ~= "" then self.client.address = addr end
        end)
        if self.client.accessToken == nil then
            local user = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
            local pass = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
            if user ~= "" and pass ~= "" then
                local ok_login, login_err_id, login_err = guard(function()
                    self.client.address = SHARED.services.backend.backendAddress(self)
                    self.client:login(user, pass)
                    self._token_addr = SHARED.services.backend.backendAddress(self)
                    self._token_user = user
                end)
                if not ok_login then reason = tostring(login_err or login_err_id) end
            else
                reason = _("未设置账号密码")
            end
        end
        local slow_hint = function()
            if self._about_server_fetching then
                setRowLabel(_("检测中，约 15 秒"))
            end
        end
        Timer.after("menu.update.about_slow_hint", 4, slow_hint)
        local url = self.client:apiUrl("getVersionUpdate")
        local req; req = AsyncHttp.get(url, { timeout = 22 }, function(err, code, body)
            if self._about_fetch_req == req then self._about_fetch_req = nil end
            Timer.cancel("menu.update.about_slow_hint")
            self._about_server_fetching = nil
            local v, why
            if err then
                why = err
            else
                local decoded
                local ok_dec = false
                if json_update then
                    ok_dec, decoded = guard(json_update.decode, tostring(body or ""))
                end
                local d = ok_dec and type(decoded) == "table" and decoded.data or nil
                if ok_dec and type(decoded) == "table" then
                    v = (type(d) == "table" and (d.currentVersion or d.version))
                        or decoded.currentVersion or decoded.version
                end
                if v ~= nil and tostring(v) ~= "" then
                    v = tostring(v)
                else
                    v = nil
                    why = (ok_dec and type(decoded) == "table" and tostring(decoded.errorMsg or ""))
                        or _("后端未返回版本号")
                    if why == "" then why = _("后端未返回版本号") end
                end
            end
            self._about_info = self._about_info or {}
            self._about_info.server_v = v
            local label
            if v then
                label = tostring(v)
            else
                local why_text = readable_error(tostring(why or reason or ""))
                local low = why_text:lower()
                if why_text == "" then
                    why_text = _("连不上后端")
                elseif why_text:find("管理密码", 1, true) then
                    why_text = _("需要管理密码")
                elseif why_text:find("超时", 1, true) or low:find("timeout", 1, true) then
                    why_text = _("连接超时")
                elseif why_text:find("拒绝", 1, true) or low:find("refused", 1, true) then
                    why_text = _("连接被拒绝")
                elseif why_text:find("登录", 1, true) then
                    why_text = _("未登录")
                elseif why_text:find("版本号", 1, true) then
                    why_text = _("后端未返回版本号")
                end
                label = T(_("未获取到（%1）"), why_text)
            end
            setRowLabel(label)
            if v then
                if Autotest.enabled() then Autotest.log("about_server_version " .. tostring(v)) end
            else
                logger.warn("xread backend version unavailable:", tostring(why or reason))
                if Autotest.enabled() then Autotest.log("about_server_version nil") end
            end
        end)
        self._about_fetch_req = req
    end
    function api._showAboutPanel(self)
        local info = self._about_info or {}
        local server_label
        if info.server_v then
            server_label = tostring(info.server_v)
        else
            server_label = _("检测中…")
        end
        local fw_text = tostring(info.fw or "?")
        local fw_show = fw_text:match("^([^_]+)") or fw_text
        local plugin_v = tostring(info.plugin_v or "?")
        local model_show = tostring(info.model or _("未知"))
        local kfw_show = tostring(info.kindle_fw or _("未知"))
        local res_show = tostring(info.screen_res or _("未知"))
        if plugin_v ~= "?" and not plugin_v:match("^v") then plugin_v = "v" .. plugin_v end
        if plugin_v ~= "?"
                and require("xread.menus.updater").channelOf(plugin_v) == "beta"
                and not plugin_v:lower():find("beta", 1, true) then
            plugin_v = plugin_v .. " beta"
        end
        local edge = self._about_panel_edge == true
        local dialog
        local close_self = function()
            cancel_about_fetch(self); if self._more_panel_view == dialog then self._more_panel_view = nil end
            self._about_server_row = nil; self._about_panel = nil
            Repaint.close(dialog)
        end
        local function close_and(fn)
            cancel_about_fetch(self); if self._more_panel_view == dialog then self._more_panel_view = nil end
            self._about_server_row = nil; self._about_panel = nil
            Repaint.close(dialog)
            UIManager:nextTick(fn)
        end
        local Panel = require("xread.panels.info_panel").new{
            title = _("关于本机"),
            edge = edge,
            groups = {
                {
                    title = _("设备信息"),
                    rows = {
                        { label = _("设备信息"), value = model_show },
                        { label = _("设备固件"), value = kfw_show },
                        { label = _("屏幕信息"), value = res_show },
                    },
                },
                {
                    title = _("版本信息"),
                    rows = {
                        { label = _("插件版本"), value = plugin_v },
                        { key = "server", label = _("后端版本"), value = server_label,
                            on_tap = function()
                                close_and(function() SHARED.services.update.showAboutPanel(self, edge) end)
                            end },
                        { label = _("固件版本"), value = fw_show },
                    },
                },
                {
                    title = _("版本更新"),
                    rows = {
                        { label = _("检查更新"), value = "", arrow = true,
                            on_tap = function()
                                close_and(function() SHARED.services.update.checkForUpdateInteractive(self) end)
                            end },
                    },
                },
            },
            hints = { _("优先请求后端版本校验；后端不可访问或不存在更新时，加载插件目录本地安装包（zip 为测试版本，tar.gz 为正式发布版本），校验确认后自动安装并重启。") },
            on_close = close_self,
        }
        dialog = Panel:show()
        self._about_panel = Panel
        self._about_server_row = Panel:row("server")
        self._more_panel_view = dialog
    end
    function checkUpdateBest(updater)
        local ok_r, rmanifest, rinfo = guard(function() return updater:check() end)
        local ok_l, lmanifest, linfo = guard(function() return updater:checkLocal() end)
        local use_r = ok_r and rmanifest ~= nil and rinfo ~= nil and rinfo.newer == true
        local use_l = ok_l and lmanifest ~= nil and linfo ~= nil and linfo.newer == true
        if use_r and use_l then
            if updater.versionNewer(linfo.remote_version, rinfo.remote_version) then
                use_r = false
            else
                use_l = false
            end
        end
        if use_r then return rmanifest, rinfo end
        if use_l then return lmanifest, linfo end
        if ok_r and rmanifest and rinfo then return rmanifest, rinfo end
        if ok_l and lmanifest and linfo then return lmanifest, linfo end
        if not ok_r then error(tostring(rinfo or rmanifest), 0) end
        return nil
    end
end
local function update_check_failure_text(reason)
    local text = tostring(reason or "")
    if text == "" then return _("连不上更新服务") end
    local low = text:lower()
    local denied = low:find("401", 1, true) or low:find("403", 1, true)
        or low:find("forbidden", 1, true) or low:find("unauthorized", 1, true)
        or low:find("permission", 1, true)
        or text:find("权限", 1, true) or text:find("无权", 1, true)
        or text:find("拒绝访问", 1, true)
    if not denied then
        return T(_("原因：%1"), text)
    end
    return T(_("后端拒绝了这次检查更新：当前账号没有读取更新目录的权限。\n\n服务器返回：%1\n\n可以这样处理：\n· 在 NAS 的后端管理页，把这个账号加进 /plugin 目录的可读名单；\n· 或先用有权限的账号登录再检查；\n· 也可以把本地安装包放到插件目录（xread.koplugin）后，在「关于本机 → 检查更新」重试。"), text)
end
local UPDATE_PROGRESS_INTERVAL_MS = 1000
install_apply = function(XRead, env, api)
    local SHARED = env.SHARED; api = SHARED.services.update or {}; SHARED.services.update = api
    local now_ms, readable_error = env.now_ms, env.readable_error
    function api.checkForUpdateInteractive(self)
        if self._update_checking then
            logger.info("xread update check ignored: already running")
            return
        end
        if tostring(SHARED.services.backend.backendAddress(self) or "") == "" then
            SHARED.services.feedback.showInfo(self, _("请先在菜单中填写后端地址与账号密码"))
            return
        end
        self._update_checking = true
        local done = function()
            self._update_checking = false
            Timer.cancel("menu.update.interactive_lock")
        end
        Timer.after("menu.update.interactive_lock", 40, done)
        local box
        local cancelled = false
        local function clear_box_ref()
            cancelled = true
            if self._update_check_box == box then self._update_check_box = nil end
            if self._update_confirm_box == box then self._update_confirm_box = nil end
        end
        local function box_alive()
            return box ~= nil and not box._closed and UIManager:isWidgetShown(box)
        end
        local function record_notice(msg, note)
            if Autotest.enabled() then
                self._last_notice_text = tostring(msg or "") .. " || " .. tostring(note or "")
                Autotest.log("update_check_updated len="
                    .. tostring(#(tostring(msg or "") .. tostring(note or ""))))
            end
        end
        local function show_result(msg, note, buttons)
            if cancelled then return nil end
            if box_alive() then
                box:setContent{
                    title = _("检查更新"),
                    msg = msg,
                    note = note,
                    buttons = buttons or { { text = _("知道了"), bold = true } },
                }
                record_notice(msg, note)
                return box
            end
            box = MessageBox.show{
                title = _("检查更新"),
                msg = msg,
                note = note,
                reserve_note = true,
                dismissable = true,
                buttons = buttons or { { text = _("知道了"), bold = true } },
                on_close = clear_box_ref,
            }
            self._update_check_box = box
            record_notice(msg, note)
            return box
        end
        local function fail_with(reason)
            if cancelled then return end
            reason = readable_error(tostring(reason or ""))
            if reason:find("没有检查可用的最新版本", 1, true) then
                logger.warn("xread update check no package:", tostring(reason))
                local ok_u, updater = guard(function()
                    return require("xread.menus.updater"):new{ client = self.client, net = Net }
                end)
                local local_v = ok_u and updater and updater:getLocalVersion() or nil
                show_result(local_v and T(_("当前 %1 已是最新版本"), tostring(local_v))
                    or _("当前已是最新版本"))
                return
            end
            logger.warn("xread update check failed:", tostring(reason))
            show_result(update_check_failure_text(reason))
        end
        local function on_result(ok, manifest, info, err_text)
            done()
            if cancelled then return end
            if not ok or not manifest or not info then
                fail_with(err_text)
                return
            end
            self._update_manifest = manifest
            self._update_info = info
            self._update_pending_notice = nil
            if not info.newer then
                show_result(T(_("当前 %1 已是最新版本"), tostring(info.local_version)))
                return
            end
            self._update_notified = info.remote_version
            local reuse_box = box
            UIManager:nextTick(function()
                if cancelled then return end
                guard(function() SHARED.services.update.confirmUpdate(self, reuse_box) end)
            end)
        end
        box = MessageBox.show{
            title = _("检查更新"),
            msg = _("正在检查更新…"),
            note = _("正在连接更新服务，请稍候。"),
            reserve_note = true,
            dismissable = true,
            buttons = {
                { text = _("取消"), callback = function() cancelled = true end },
            },
            on_close = clear_box_ref,
        }
        self._update_check_box = box
        local accepted = SHARED.services.backend.withBackend(self, function()
            if not runUpdateCheckAsync(self, on_result, 25, SHARED) then
                done()
                fail_with("检查更新不可用")
            end
        end, {
            force = true, quiet = true, timeout = 2.5,
            on_fail = function(reason)
                done()
                fail_with(reason)
            end,
        })
        if accepted == false then
            if self._update_checking then
                done()
                show_result(_("检查更新不可用"))
            end
        end
    end
    function api.confirmUpdate(self, existing_box)
        local manifest, info = self._update_manifest, self._update_info
        if not manifest or not info then return end
        if not info.newer then
            return
        end
        local existing = self._update_confirm_box
        if existing then
            if UIManager:isWidgetShown(existing) then return end
            self._update_confirm_box = nil
        end
        local candidate = existing_box
        if not (candidate and not candidate._closed and UIManager:isWidgetShown(candidate)) then
            candidate = self._update_check_box
        end
        if self._more_panel_view then
            local panel = self._more_panel_view
            self._more_panel_view = nil
            if SHARED.more_panel == panel then SHARED.more_panel = nil end
            guard(function() Repaint.close(panel) end)   -- 0.6.132
            if Autotest.enabled() then
                Autotest.log("confirm_closed_about_panel")
            end
        end
        local body = T(_("新版本 %1 已就绪。"), tostring(info.remote_version))
        local note = _("安装后自动重启，阅读进度不受影响。")
        local owner = self
        local box
        local function finish(ok)
            if owner._update_confirm_box == box then owner._update_confirm_box = nil end
            if ok then SHARED.services.update.applyUpdateFlow(self, manifest) end
        end
        local buttons = {
            {
                text = _("忽略"),
                callback = function() finish(false) end,
            },
            {
                text = _("升级"), bold = true,
                callback = function() finish(true) end,
            },
        }
        local can_reuse = candidate and not candidate._closed
            and UIManager:isWidgetShown(candidate)
        if can_reuse then
            box = candidate
            box:setContent{
                title = _("检查更新"),
                msg = body,
                note = note,
                buttons = buttons,
            }
            self._update_check_box = box
        else
            box = MessageBox.show{
                title = _("检查更新"),
                msg = body,
                note = note,
                reserve_note = true,
                dismissable = true,
                buttons = buttons,
                on_close = function()
                    if owner._update_confirm_box == box then owner._update_confirm_box = nil end
                    if owner._update_check_box == box then owner._update_check_box = nil end
                    finish(false)
                end,
            }
            self._update_check_box = box
        end
        self._update_confirm_box = box
        if Autotest.enabled() then
            Autotest.log("update_confirm_shown ok=升级")
        end
    end
    local function childApplyUpdate(plugin, manifest, progress_path, result_path)
        local last_t = 0
        local function on_progress(done, total, path)
            local d, cnt = tonumber(done) or 0, tonumber(total) or 0
            local now = now_ms()
            if now - last_t < UPDATE_PROGRESS_INTERVAL_MS and d < cnt then return end
            last_t = now
            local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
            Subproc.writeAtomic(progress_path, tostring(d) .. "\t" .. tostring(cnt) .. "\t" .. name)
        end
        local ok, res, res_err = guard(function()
            local client = plugin.client
            client:syncSettings(function(k, d) return SHARED.services.settings_log.getSetting(plugin, k, d) end, { detach = true })
            local updater = require("xread.menus.updater"):new{ client = client, net = Net }
            local changed, skipped
            if manifest.local_file then
                changed, skipped = updater:applyLocalPackage(manifest, on_progress)
            else
                changed, skipped = updater:apply(manifest, on_progress)
            end
            return { ok = true, changed = changed, skipped = skipped }
        end)
        local payload
        if ok and type(res) == "table" then
            payload = res
        else
            payload = { ok = false, err = tostring(res_err or res) }
        end
        local ok_enc, text = guard(function() return json_update.encode(payload) end)
        Subproc.writeAtomic(result_path, (ok_enc and type(text) == "string")
            and text or '{"ok":false,"err":"结果编码失败"}')
    end
    local function runUpdateInstallAsync(plugin, manifest, on_progress, on_done, timeout_s)
        if not Subproc.available() then return false end
        local result_path = update_result_path()
        local progress_path = result_path .. ".progress"
        local pid = Subproc.start{
            path = result_path, log_tag = "update_install",
            child = function() childApplyUpdate(plugin, manifest, progress_path, result_path) end,
        }
        if not pid then return false end
        local last_paint = 0
        local last_sig
        Subproc.watch(pid, {
            path = result_path, interval = .15, first = .1, timeout = timeout_s or 600,
            exit_reason = "更新进程异常退出", timeout_reason = "更新超时",
            on_poll = function()
                local text = Subproc.read(progress_path)
                if not text then return true end
                local done_n, total_n, name = text:match("^(%d+)\t(%d+)\t(.-)\r?\n?$")
                local now = now_ms()
                local sig = done_n and (done_n .. "\t" .. total_n .. "\t" .. tostring(name or "")) or nil
                if sig and sig ~= last_sig and now - last_paint >= UPDATE_PROGRESS_INTERVAL_MS then
                    last_paint = now
                    last_sig = sig
                    local d, cnt = tonumber(done_n) or 0, tonumber(total_n) or 0
                    local pct = cnt > 0 and math.floor(d * 100 / cnt) or 0
                    guard(on_progress, pct, d, cnt, name)
                end
                return true
            end,
            on_result = function(text)
                guard(os.remove, progress_path)
                local ok_dec, data = guard(function() return json_update.decode(text) end)
                if ok_dec and type(data) == "table" and data.ok then
                    guard(on_done, true, data.changed, data.skipped)
                else
                    local why = ok_dec and type(data) == "table" and data.err or nil
                    if why == nil or why == "" then why = "安装结果无法解析" end
                    guard(on_done, false, nil, nil, tostring(why))
                end
            end,
            on_fail = function(reason)
                guard(os.remove, progress_path)
                guard(on_done, false, nil, nil, reason)
            end,
        })
        return true
    end
    function api.applyUpdateFlow(self, manifest)
        if not manifest then return end
        if self._update_installing then
            logger.info("xread update install ignored: already running")
            return
        end
        self._update_installing = true
        ProgressToast.show(manifest.local_file and _("正在安装本地更新包…") or _("正在下载更新包…"), {
            title = _("更新软件"),
            activity = _("更新中"),
            ack = true,
        })
        local function finish_ok(changed, skipped)
            self._update_installing = false
            ProgressToast.close()
            Trapper:clear()
            self._update_manifest = nil
            self._update_info = nil
            logger.info("xread update installed:",
                tostring(changed), "changed,", tostring(skipped), "skipped")
            SHARED.services.feedback.showInfo(self, {
                msg = T(_("更新完成（变更%1个，未变更%2个文件）"),
                    tostring(changed), tostring(skipped)),
                note = _("正在重启 KOReader…"),
            })
            Timer.after("menu.update.restart", 3, function()
                local ok = guard(function() UIManager:restartKOReader() end)
                if not ok then
                    SHARED.services.feedback.showInfo(self, _("自动重启失败，请手动重启 KOReader 使更新生效"))
                end
            end)
        end
        local function finish_fail(reason)
            self._update_installing = false
            ProgressToast.close()
            Trapper:clear()
            logger.warn("xread update install failed:", tostring(reason))
            local msg = tostring(reason or "")
            if type(readable_error) == "function" then msg = readable_error(msg) end
            if msg == "" then msg = _("更新失败") end
            SHARED.services.feedback.showInfo(self, { title = _("更新失败"), msg = msg })
        end
        local function on_progress(pct, done, cnt, name)
            ProgressToast.update(T(_("正在更新 %1%（%2/%3） %4"),
                tostring(pct), tostring(done), tostring(cnt), tostring(name or "")))
        end
        local started = runUpdateInstallAsync(self, manifest, on_progress,
            function(ok, changed, skipped, err)
                if ok then finish_ok(changed, skipped) else finish_fail(err) end
            end, 600)
        if started then return end
        SHARED.services.backend.runQuiet(self, function()
            local updater = require("xread.menus.updater"):new{ client = self.client, net = Net }
            local last_t = 0
            local last_text
            local function on_progress_sync(done, total, path)
                local d, cnt = tonumber(done) or 0, tonumber(total) or 0
                local t = now_ms()
                if t - last_t < UPDATE_PROGRESS_INTERVAL_MS then return end
                local pct = cnt > 0 and math.floor(d * 100 / cnt) or 0
                local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
                local text = T(_("正在更新 %1%（%2/%3） %4"),
                    tostring(pct), tostring(d), tostring(cnt), name)
                if text == last_text then return end
                last_t = t
                last_text = text
                ProgressToast.update(text)
            end
            local changed, skipped
            if manifest.local_file then
                changed, skipped = updater:applyLocalPackage(manifest, on_progress_sync)
            else
                changed, skipped = updater:apply(manifest, on_progress_sync)
            end
            finish_ok(changed, skipped)
        end)
    end
end
return M
