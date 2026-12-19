-- xread.koplugin/xread/menus/update.lua

local Context = require("xread.core.context")
local Autotest = require("xread.core.autotest")
local json_update = require("xread.menus.json")
local UIManager = require("ui/uimanager")
local Subproc = require("xread.core.subproc")
local Timer = require("xread.core.timer")
local Trapper = require("ui/trapper")
local Device = require("device")
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local MiuiHome = require("xread.xreadui.home_view")
local MessageBox = require("xread.ui.message_box")
local Perf = require("xread.core.perf")
local ProgressToast = require("xread.ui.progress_toast")
local Repaint = require("xread.xreadui.repaint")
local Err = require("xread.core.err")
local guard = Err.scope("update", "update.guard").safe
local checkUpdateBest

local function runUpdateCheckAsync(plugin, on_done, timeout_s)
    local function finish(...)
        local ok_cb, e = guard(on_done, ...)
        if not ok_cb then logger.warn("xread update check callback error:", tostring(e)) end
    end
    if Subproc.available() then
        local result_path = plugin:_updateResultPath()
        local pid = Subproc.start{
            path = result_path, log_tag = "update_check",
            child = function() plugin:_childUpdateCheck(result_path) end,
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
        local updater = require("xread.core.updater"):new{ client = plugin.client }
        plugin.client:syncSettings(function(k, d) return plugin:getSetting(k, d) end)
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
local MenuBuilder = require("xread.ui.menu_builder")
local SettingRows = require("xread.ui.setting_rows")
local Font = require("ui/font")
local PanelMetrics = require("xread.ui.panel_metrics")
local Frontlight = require("xread.core.frontlight")
local AutoSleep = require("xread.core.autosleep")
local Screen = Device.screen

local M = {}

local install_boot, install_update_check, install_about, install_apply

function M.setup(env)
    local XRead = env.XRead
    local BOOT_TARGETS = {
        { key = "home",     label = _("我的首页"), desc = nil },
        { key = "shelf",    label = _("我的书架"), desc = nil },
        { key = "koreader", label = _("原生界面"), desc = nil },
    }
    install_boot(XRead, env, BOOT_TARGETS)
    install_update_check(XRead, env)
    install_about(XRead, env)
    install_apply(XRead, env)
end

install_boot = function(XRead, env, BOOT_TARGETS)
    local SHARED = env.SHARED
    function XRead:bootTarget()
        local v = tostring(self:getSetting("boot_target", "home") or "home")
        for _i, t in ipairs(BOOT_TARGETS) do
            if t.key == v then return v end
        end
        return "home"
    end

    -- 0.7.86：切换书架布局后立即重建当前首页，避免要翻页/重进首页才生效。
    function XRead:refreshHomeForShelfLayout()
        local hv = self._home_view
        if not hv or hv._miu_closed then return false end
        local ok = guard(function()
            self:showHome(self._home_shelf_page or 1)
        end)
        return ok == true
    end

    function XRead:showBootManage()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local W = sw
        local PM = PanelMetrics.new{ W = W, sh = sh }
        local pad, inner_w, hpad, content_w, row_h =
            PM.pad, PM.inner_w, PM.hpad, PM.content_w, PM.row_h
        -- 0.7.91：新增休眠管理后内容变多，压缩本页行高与分组间距以保持整屏显示不滚动。
        row_h = math.min(row_h, Screen:scaleBySize(36))
        local face_title, face_group, face_row, face_value, face_hint =
            PM.face_title, PM.face_group, PM.face_row, PM.face_value, PM.face_hint
        -- 0.7.77：label_w/ctl_w 供屏保壁纸那行复用「左标签 + 右按钮」的
        -- ctl_row 版式（与测试管理页「前端日志文件」行同款）。
        local label_w = math.floor(content_w * 0.50)
        local ctl_w = math.max(1, content_w - label_w)
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_w = label_w, ctl_w = ctl_w,
            faces = { group = face_group, row = face_row, value = face_value },
            title = { color = Blitbuffer.COLOR_BLACK, gap_top = Screen:scaleBySize(8) },
        }
        local SegButton = SettingRows.segButton(Font:getFace("cfont", 15))
        local seg_h = math.max(Screen:scaleBySize(28), row_h - Screen:scaleBySize(14))
        local cur = self:bootTarget()
        local SHELF_LAYOUT_OPTIONS = {
            { key = "4x4", label = _("4x4布局"), desc = _("每页 4 行 4 列") },
            { key = "3x3", label = _("3x3布局"), desc = _("每页 3 行 3 列") },
        }
        local shelf_cur = self:shelfLayoutMode()
        local dialog
        local close_self = function() Repaint.close(dialog) end
        local function refreshBootManage()
            if dialog then Repaint.close(dialog) end
            Repaint.setDirty("all", Repaint.panel_mode())
            self:showBootManage()
        end
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = MB.group_title(_("开机界面"))
        local items = {}
        for _i, t in ipairs(BOOT_TARGETS) do
            local key = t.key
            local active = key == cur
            items[#items + 1] = MB.row(
                (active and "● " or "○ ") .. t.label,
                active and _("当前") or "",
                function()
                    if key == cur then return end
                    self:saveSetting("boot_target", key)
                    Repaint.close(dialog)
                    UIManager:nextTick(function() self:showBootManage() end)
                end,
                { value_bold = active })
        end
        rows[#rows + 1] = MB.card(items)
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(6) }
        rows[#rows + 1] = TextBoxWidget:new{
            text = _("下次开机生效。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            width = inner_w, alignment = "left",
        }

        -- 0.7.82：「我的书架」整页行列布局，4x4 或 3x3，选中后立即生效。
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(8) }
        rows[#rows + 1] = MB.group_title(_("书架布局"))
        local layout_items = {}
        for _i, opt in ipairs(SHELF_LAYOUT_OPTIONS) do
            local key = opt.key
            local active = key == shelf_cur
            layout_items[#layout_items + 1] = MB.row(
                (active and "● " or "○ ") .. opt.label,
                active and _("当前") or opt.desc,
                function()
                    if key == shelf_cur then return end
                    self:saveSetting("shelf_layout", key)
                    Repaint.close(dialog)
                    UIManager:nextTick(function()
                        self:refreshHomeForShelfLayout()
                        self:showBootManage()
                    end)
                end,
                { value_bold = active })
        end
        rows[#rows + 1] = MB.card(layout_items)
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(4) }
        rows[#rows + 1] = TextBoxWidget:new{
            text = _("我的书架与本地书架同时生效。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            width = inner_w, alignment = "left",
        }

        -- 0.7.91：休眠管理从首页设置页移到插件管理（自动休眠去掉 10 分钟、新增 1 分钟）。
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(8) }
        rows[#rows + 1] = MB.group_title(_("休眠管理"))
        local IDLE_OPTIONS = { 0, 1, 5, 15, 30 }
        local function idle_text(minutes)
            if minutes <= 0 then return _("关闭") end
            return string.format(_("%d 分钟"), minutes)
        end
        local cur_idle = AutoSleep.get_idle_minutes(self)
        local idle_row = MB.row(_("自动休眠"), idle_text(cur_idle), function()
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
            refreshBootManage()
        end, { value_bold = true, arrow = true })
        local cover_supported = AutoSleep.cover_supported()
        local cover_on = AutoSleep.cover_enabled()
        local cover_row = MB.row(_("合盖休眠"),
            cover_supported and (cover_on and _("开启") or _("关闭")) or _("本机不支持"),
            function()
                if not cover_supported then return end
                AutoSleep.set_cover_enabled(self, not cover_on)
                refreshBootManage()
            end,
            { value_bold = cover_supported, arrow = cover_supported })
        rows[#rows + 1] = MB.card({ idle_row, cover_row })

        local light = Frontlight.state()
        local light_supported = light ~= nil
        local Toolbar = require("xread.xreadui.reader_toolbar")
        local light_h = math.max(row_h, Screen:scaleBySize(52))
        local light_ctl = Toolbar.buildLightControl{
            enabled = light_supported,
            width = content_w,
            height = light_h,
            min = light and light.min or 0,
            max = light and light.max or 100,
            value = light and light.value or 0,
            on_change = function(target, phase)
                if not light then return false end
                local actual = Frontlight.set(light, target)
                if actual == false then return false end
                if phase == "commit" and Autotest.enabled() then
                    Autotest.logf("boot_manage_light value=%s", tostring(actual))
                    Autotest.flush()
                end
                return actual
            end,
        }
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(8) }
        rows[#rows + 1] = MB.group_title(_("亮度调节"))
        rows[#rows + 1] = MB.card({
            HorizontalGroup:new{
                align = "center",
                HorizontalSpan:new{ width = hpad },
                light_ctl,
                HorizontalSpan:new{ width = hpad },
            },
        })
        if not light then
            rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(4) }
            rows[#rows + 1] = TextBoxWidget:new{
                text = _("本机不支持亮度调节。"),
                face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
                width = inner_w, alignment = "left",
            }
        end

        -- 0.7.77：屏保壁纸行改为「左：后端壁纸文件 / 右：同步按钮」版式，
        -- 与测试管理页「前端日志文件」行同款（MB.ctl_row）。右侧「同步」按钮
        -- 把后端 WebDAV /wallpaper 目录的壁纸拉到本机 <data>/xread/wallpaper/。
        -- 0.7.79：按反馈去掉标签里「（本机 N 张）」括号内容，只留「后端壁纸文件」。
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(8) }
        rows[#rows + 1] = MB.group_title(_("屏保壁纸"))
        local wall_label = _("后端壁纸文件")
        -- 0.7.84：与测试管理页同款 SegButton（cfont 15、圆角 6 黑边白底 120×seg_h），
        -- 经 MB.ctl_row 排成左标签右按钮。
        local wall_btn = SegButton:new{
            text = _("同步"), width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = false,
            callback = function()
                Repaint.close(dialog)
                UIManager:nextTick(function() self:syncWallpapers() end)
            end,
        }
        rows[#rows + 1] = MB.card({ MB.ctl_row(wall_label, wall_btn) })
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(4) }
        rows[#rows + 1] = TextBoxWidget:new{
            text = _("从服务器 wallpaper 目录同步，并删除本机多余文件。"),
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
            face_title = face_title, edge = true,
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

    -- 0.7.76：同步屏保壁纸（手动按钮入口，见 showBootManage）。
    -- 后端 WebDAV /wallpaper → 本机 <data>/xread/wallpaper/。
    -- 下载在子进程做；结果文件只回传纯文本摘要，壁纸二进制不经过它。
    local function wallpaperResultPath()
        local dir = os.getenv("TMPDIR")
        if not dir or dir == "" then dir = "/tmp" end
        return string.format("%s/xread_wallpaper_sync_%d.json", dir, os.time())
    end

    local function childSyncWallpapers(plugin, progress_path, result_path)
        local function on_progress(done, total, name)
            local n = tostring(name or ""):match("[^/\\]+$") or tostring(name or "")
            Subproc.writeAtomic(progress_path,
                tostring(done) .. "\t" .. tostring(total) .. "\t" .. n)
        end
        local ok, res, res_err = guard(function()
            local client = plugin.client
            if client and client.syncSettings then
                client:syncSettings(function(k, d) return plugin:getSetting(k, d) end,
                    { detach = true })
            end
            local Sync = require("xread.core.wallpaper_sync"):new{ client = client }
            return Sync:sync{ on_progress = on_progress, timeout = 30 }
        end)
        local payload
        if ok and type(res) == "table" then
            payload = res
        else
            payload = { ok = false, err = tostring(res_err or res or "同步失败") }
        end
        local ok_enc, text = guard(function() return json_update.encode(payload) end)
        Subproc.writeAtomic(result_path, (ok_enc and type(text) == "string")
            and text or '{"ok":false,"err":"结果编码失败"}')
    end

    function XRead:syncWallpapers()
        if self._wallpaper_syncing then
            logger.info("xread wallpaper sync ignored: already running")
            return
        end
        self._wallpaper_syncing = true
        ProgressToast.show(_("正在同步屏保壁纸…"), {
            title = _("屏保壁纸"), activity = _("同步中"), ack = true,
        })
        local function finish(ok, result)
            self._wallpaper_syncing = false
            ProgressToast.close()
            Trapper:clear()
            if ok then
                local msg = T(_("同步完成：新增 %1 张，跳过 %2 张，删除多余 %3 个，失败 %4 张。"),
                    tostring(result.downloaded or 0), tostring(result.skipped or 0),
                    tostring(result.removed or 0), tostring(result.failed or 0))
                self:showInfo{ msg = msg }
            else
                self:showInfo{ title = _("同步失败"), msg = tostring(result.err or "未知错误") }
            end
        end
        local function on_progress(pct, done, cnt, name)
            ProgressToast.update(T(_("正在同步壁纸 %1%（%2/%3） %4"),
                tostring(pct), tostring(done), tostring(cnt), tostring(name or "")))
        end

        if Subproc.available() then
            local result_path = wallpaperResultPath()
            local progress_path = result_path .. ".progress"
            local pid = Subproc.start{
                path = result_path, log_tag = "wallpaper_sync",
                child = function() childSyncWallpapers(self, progress_path, result_path) end,
            }
            if pid then
                local last_paint = 0
                Subproc.watch(pid, {
                    path = result_path, interval = .15, first = .1, timeout = 300,
                    exit_reason = "同步进程异常退出", timeout_reason = "同步超时",
                    on_poll = function()
                        local text = Subproc.read(progress_path)
                        if not text then return true end
                        local done_n, total_n, name = text:match("^(%d+)\t(%d+)\t(.-)\r?\n?$")
                        local t = (env.now_ms or os.time)()
                        if done_n and t - last_paint >= 150 then
                            last_paint = t
                            local d, cnt = tonumber(done_n) or 0, tonumber(total_n) or 0
                            on_progress(cnt > 0 and math.floor(d * 100 / cnt) or 0, d, cnt, name)
                        end
                        return true
                    end,
                    on_result = function(text)
                        guard(os.remove, progress_path)
                        local ok_dec, data = guard(function() return json_update.decode(text) end)
                        if ok_dec and type(data) == "table" and data.ok then
                            finish(true, data)
                        else
                            local why = ok_dec and type(data) == "table" and data.err or nil
                            finish(false, { err = (why and why ~= "") and tostring(why) or "同步结果无法解析" })
                        end
                    end,
                    on_fail = function(reason)
                        guard(os.remove, progress_path)
                        finish(false, { err = reason })
                    end,
                })
                return
            end
        end
        -- 退化：无子进程能力时同步跑（可能短暂阻塞，但保证有结论）
        self:runQuiet(function()
            local client = self.client
            if client and client.syncSettings then
                client:syncSettings(function(k, d) return self:getSetting(k, d) end, { detach = true })
            end
            local Sync = require("xread.core.wallpaper_sync"):new{ client = client }
            local res = Sync:sync{ timeout = 20 }
            if res.ok then finish(true, res) else finish(false, res) end
        end)
    end

    local BOOT_RETRY_MAX = 200

    function XRead:applyBootTarget()
        if Autotest.enabled() then return end
        if self._boot_applied then return end
        self._boot_applied = true
        local target = self:bootTarget()
        if target == "koreader" then return end

        local function go(attempt)
            attempt = tonumber(attempt) or 1
            if SHARED.open_path or self._opening_book then return end
            local top = UIManager:getTopmostVisibleWidget()
            local own_top = (top == self._home_view) or (top == self._shelf_view)
            local base_ui = self.ui or Context.current(self)
            -- 0.7.55：只要 FileManager 已显示就直接进入目标页；0.7.51 等顶层必须等于
            -- FileManager，会被启动期临时提示/浮层拖到数秒甚至几十秒，看起来像启动页没生效。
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
                self:openShelf()
            else
                if MiuiHome.is_shown() then return end
                self:openHome()
            end
        end
        Timer.after("menu.update.boot_start", 0.05, function() go(1) end)
    end
end

install_update_check = function(XRead, env)
    local SHARED = env.SHARED
    function XRead:_notifyUpdateWhenHomeReady(attempt)
        attempt = tonumber(attempt) or 0
        if SHARED.open_path or self._opening_book or not MiuiHome.is_shown() then
            self._update_pending_notice = true
            return
        end
        if self._home_covers_busy == true and attempt < 25 then
            Timer.after("menu.update.notify_retry", 1, function() self:_notifyUpdateWhenHomeReady(attempt + 1) end)
            return
        end
        UIManager:nextTick(function() self:notifyUpdateAvailable() end)
    end

    function XRead:notifyUpdateAvailable()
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
                          UIManager:nextTick(function() self:confirmUpdate() end)
                      else
                          self:showAboutPanel()
                      end
                  end },
            },
        }
    end

    function XRead:quietUpdateCheck(delay)
        if os.getenv("XREAD_NO_UPDATER") == "1" then return end
        if self._update_check_started then return end
        self._update_check_started = true
        Timer.after("menu.update.quiet_check", delay or 45, function() self:_runUpdateCheck() end)
    end

    local _update_check_seq = 0
    function XRead:_updateResultPath()
        _update_check_seq = _update_check_seq + 1
        local dir = os.getenv("TMPDIR")
        if not dir or dir == "" then dir = "/tmp" end
        return string.format("%s/xread_update_check_%d_%d.json", dir, os.time(), _update_check_seq)
    end

    function XRead:_handleUpdateResult(manifest, info)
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
                self:_notifyUpdateWhenHomeReady()
            end
        end
    end

    function XRead:_childUpdateCheck(result_path)
        local function writeResult(tbl)
            local ok_enc, text = guard(function() return json_update.encode(tbl) end)
            if ok_enc and type(text) == "string" then Subproc.writeAtomic(result_path, text) end
        end
        local ok, res, res_err = guard(function()
            local client = self.client
            client:syncSettings(function(k, d) return self:getSetting(k, d) end, { detach = true })
            local updater = require("xread.core.updater"):new{ client = client }
            local manifest, info = checkUpdateBest(updater)
            return { ok = true, manifest = manifest, info = info }
        end)
        if ok and type(res) == "table" then
            writeResult(res)
        else
            writeResult({ ok = false, err = tostring(res_err or res) })
        end
    end

    function XRead:_runUpdateCheckSyncLegacy()
        Trapper:wrap(function()
            local ok, updater = guard(function()
                return require("xread.core.updater"):new{ client = self.client }
            end)
            if not ok then Trapper:clear() return end
            if not self.client.accessToken then
                local u = tostring(self:getSetting("username", "") or "")
                local p = tostring(self:getSetting("password", "") or "")
                local addr = tostring(self:getSetting("address", "") or "")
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
            self:_handleUpdateResult(manifest, info)
        end)
    end

    function XRead:_runUpdateCheck()
        Perf.begin("update_check")
        if not Subproc.available() then
            self:_runUpdateCheckSyncLegacy()
            return
        end
        local result_path = self:_updateResultPath()
        local pid = Subproc.start{
            path = result_path, log_tag = "update_check",
            child = function() self:_childUpdateCheck(result_path) end,
        }
        if not pid then
            self:_runUpdateCheckSyncLegacy()
            return
        end
        Subproc.watch(pid, {
            path = result_path, interval = .3, timeout = 25,
            on_result = function(text)
                local ok_dec, data = guard(function() return json_update.decode(text) end)
                Perf.finish("update_check", "via=subprocess")
                if ok_dec and type(data) == "table" and data.ok and data.manifest and data.info then
                    self:_handleUpdateResult(data.manifest, data.info)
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
    local readable_error = env.readable_error
    function XRead:showAboutPanel(edge_panel)
        if self._about_panel_loading then return end
        -- 关于本机已经在屏：直接回显，不重复建面板（避免旧面板/新面板交接闪一下）。
        if self._about_panel and self._about_panel.dialog
                and not self._about_panel.dialog._miu_closed
                and UIManager:isWidgetShown(self._about_panel.dialog) then
            return
        end
        self._about_panel_loading = true
        self._about_panel_edge = edge_panel == true
        Timer.after("menu.update.about_loading", 20, function() self._about_panel_loading = false end)
        local updater = require("xread.core.updater"):new{ client = self.client }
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
        self._about_info = { plugin_v = plugin_v, server_v = nil, fw = fw or _("未知") }
        UIManager:nextTick(function()
            self._about_panel_loading = false
            self:_showAboutPanel()
        end)
        Timer.after("menu.update.about_fetch", 0.3, function() self:_fetchAboutServerVersion() end)
    end

    function XRead:_fetchAboutServerVersion()
        if self._about_server_fetching then return end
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
            local addr = self:backendAddress()
            if addr ~= "" then self.client.address = addr end
        end)
        if self.client.accessToken == nil then
            local user = tostring(self:getSetting("username", "") or "")
            local pass = tostring(self:getSetting("password", "") or "")
            if user ~= "" and pass ~= "" then
                local ok_login, login_err_id, login_err = guard(function()
                    self.client.address = self:backendAddress()
                    self.client:login(user, pass)
                    self._token_addr = self:backendAddress()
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

        local json = require("xread.core.json")   -- 0.6.259：统一出口
        local AsyncHttp = require("xread.net.async_http")
        local url = self.client:apiUrl("getVersionUpdate")
        AsyncHttp.get(url, { timeout = 22 }, function(err, code, body)
            Timer.cancel("menu.update.about_slow_hint")
            self._about_server_fetching = nil
            local v, why
            if err then
                why = err
            else
                local decoded
                local ok_dec = false
                if json then
                    ok_dec, decoded = guard(json.decode, tostring(body or ""))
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
    end

    function XRead:_showAboutPanel()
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
        if plugin_v ~= "?" and not plugin_v:match("^v") then plugin_v = "v" .. plugin_v end
        if plugin_v ~= "?"
                and require("xread.core.updater").channelOf(plugin_v) == "beta"
                and not plugin_v:lower():find("beta", 1, true) then
            plugin_v = plugin_v .. " beta"
        end

        local edge = self._about_panel_edge == true
        local dialog
        local close_self = function()
            if self._more_panel_view == dialog then self._more_panel_view = nil end
            self._about_server_row = nil
            self._about_panel = nil
            Repaint.close(dialog)
        end
        local function close_and(fn)
            if self._more_panel_view == dialog then self._more_panel_view = nil end
            self._about_server_row = nil
            self._about_panel = nil
            -- 0.7.80：关闭「关于本机」必须走与地址/账号/我的网络相同的
            -- Modal.on_close → Repaint.close(dialog) 全量关闭路径，不能 defer。
            -- defer 会冻结上屏且不标脏整屏；下一 tick 的检查更新卡片走 MessageBox
            -- 的局部区域刷新，只画中间白卡，旧关于面板会留在屏上形成两层错位弹窗，
            -- 关掉卡片后旧面板残影也不会被清掉（0.7.80 真机截图）。
            Repaint.close(dialog)
            UIManager:nextTick(fn)
        end

        local Panel = require("xread.ui.info_panel").new{
            title = _("关于本机"),
            edge = edge,
            groups = {
                {
                    title = _("版本信息"),
                    rows = {
                        { label = _("插件版本"), value = plugin_v },
                        { key = "server", label = _("后端版本"), value = server_label,
                            on_tap = function()
                                close_and(function() self:showAboutPanel(edge) end)
                            end },
                        { label = _("固件版本"), value = fw_show },
                    },
                },
                {
                    title = _("版本更新"),
                    rows = {
                        { label = _("检查更新"), value = "", arrow = true,
                            on_tap = function()
                                close_and(function() self:checkForUpdateInteractive() end)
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
    return T(_("后端拒绝了这次检查更新：当前账号没有读取更新目录的权限。\n\n服务器返回：%1\n\n可以这样处理：\n· 在 NAS 的后端管理页，把这个账号加进 /plugin 目录的可读名单；\n· 或先用有权限的账号登录再检查；\n· 也可以直接用本地安装包更新（更多 → 更新 → 本地安装）。"), text)
end

install_apply = function(XRead, env)
    local SHARED = env.SHARED
    local now_ms = env.now_ms
    local readable_error = env.readable_error
    function XRead:checkForUpdateInteractive()
        if self._update_checking then
            logger.info("xread update check ignored: already running")
            return
        end
        if tostring(self:backendAddress() or "") == "" then
            self:showInfo(_("请先在菜单中填写后端地址与账号密码"))
            return
        end
        self._update_checking = true
        local done = function()
            self._update_checking = false
            Timer.cancel("menu.update.interactive_lock")
        end
        Timer.after("menu.update.interactive_lock", 40, done)

        local box
        -- 0.7.67：检查中卡片自带「取消」三段式按钮；用户取消/关掉后，晚到的结果
        -- 与失败原因都静默丢弃，不再另弹新窗（避免又回到「关一个、弹一个」观感）。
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
                    return require("xread.core.updater"):new{ client = self.client }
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
                self:confirmUpdate(reuse_box)
            end)
        end

        box = MessageBox.show{
            title = _("检查更新"),
            msg = _("正在检查更新…"),
            note = _("正在连接更新服务，请稍候。"),
            dismissable = true,
            buttons = {
                { text = _("取消"), callback = function() cancelled = true end },
            },
            on_close = clear_box_ref,
        }
        self._update_check_box = box
        local accepted = self:withBackend(function()
            if not runUpdateCheckAsync(self, on_result, 25) then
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

    function XRead:confirmUpdate(existing_box)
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
        -- 0.7.80：检查更新的「正在检查→结果/无更新→发现新版本确认」必须复用
        -- 同一张 MessageBox(Card)，只 setContent 改中间内容；找不到旧卡时也走
        -- 同一条 MessageBox.show（不再另起一个 MessageBox.confirm 实例）。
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
            if ok then self:applyUpdateFlow(manifest) end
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
            if now - last_t < 150 and d < cnt then return end
            last_t = now
            local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
            Subproc.writeAtomic(progress_path, tostring(d) .. "\t" .. tostring(cnt) .. "\t" .. name)
        end
        local ok, res, res_err = guard(function()
            local client = plugin.client
            client:syncSettings(function(k, d) return plugin:getSetting(k, d) end, { detach = true })
            local updater = require("xread.core.updater"):new{ client = client }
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
        local result_path = plugin:_updateResultPath()
        local progress_path = result_path .. ".progress"
        local pid = Subproc.start{
            path = result_path, log_tag = "update_install",
            child = function() childApplyUpdate(plugin, manifest, progress_path, result_path) end,
        }
        if not pid then return false end
        local last_paint = 0
        Subproc.watch(pid, {
            path = result_path, interval = .15, first = .1, timeout = timeout_s or 600,
            exit_reason = "更新进程异常退出", timeout_reason = "更新超时",
            on_poll = function()
                local text = Subproc.read(progress_path)
                if not text then return true end
                local done_n, total_n, name = text:match("^(%d+)\t(%d+)\t(.-)\r?\n?$")
                local now = now_ms()
                if done_n and now - last_paint >= 150 then
                    last_paint = now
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

    function XRead:applyUpdateFlow(manifest)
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
            self:showInfo{
                msg = T(_("更新完成（变更%1个，未变更%2个文件）"),
                    tostring(changed), tostring(skipped)),
                note = _("正在重启 KOReader…"),
            }
            Timer.after("menu.update.restart", 3, function()
                local ok = guard(function() UIManager:restartKOReader() end)
                if not ok then
                    self:showInfo(_("自动重启失败，请手动重启 KOReader 使更新生效"))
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
            self:showInfo{ title = _("更新失败"), msg = msg }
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
        self:runQuiet(function()
            local updater = require("xread.core.updater"):new{ client = self.client }
            local last_t = 0
            local function on_progress_sync(done, total, path)
                local d, cnt = tonumber(done) or 0, tonumber(total) or 0
                local t = now_ms()
                if t - last_t < 150 then return end
                last_t = t
                local pct = cnt > 0 and math.floor(d * 100 / cnt) or 0
                local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
                ProgressToast.update(T(_("正在更新 %1%（%2/%3） %4"),
                    tostring(pct), tostring(d), tostring(cnt), name))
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
