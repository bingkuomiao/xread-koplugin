-- xread.koplugin/xread/menus/update.lua

local Context = require("xread.core.context")
local Autotest = require("xread.core.autotest")
local ffiutil = require("ffi/util")
local json_update = require("xread.menus.json")
local UIManager = require("ui/uimanager")
local Poll = require("xread.core.poll")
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
-- 0.6.256：本文件不再用裸 pcall，统一走 guard（Err.safe 的薄封装，语义与 pcall 一致：
-- 成功原样透传返回值，失败返回 false, err_id 并写一行 [ERR]）
local guard = Err.scope("update", "update.guard").safe
-- 0.6.250：checkUpdateBest 不碰 self，下沉为文件级 local（前置声明，供前面的调用点用）
local checkUpdateBest

-- 0.7.19：检查更新统一走「子进程 + 主线程轮询」，主线程零阻塞。
-- 旧交互检查在主线程同步列目录：后端不通时要冻 7~15s（用户体感「点检查更新没反应」），
-- 这期间连点的触摸事件会排队，等结果卡弹出来又被下一拍点击当「点卡片外」瞬间关掉。
-- 子进程与启动静默检查共用 _childUpdateCheck：结果写 JSON 文件，主线程每 0.15s 轮询。
-- 回调 on_done(ok, manifest, info, err_text)：ok=false 时 err_text 是给人看的原因原文。
local function runUpdateCheckAsync(plugin, on_done, timeout_s)
    local function finish(...)
        local ok_cb, e = guard(on_done, ...)
        if not ok_cb then logger.warn("xread update check callback error:", tostring(e)) end
    end
    local can_fork = type(ffiutil) == "table" and type(ffiutil.runInSubProcess) == "function"
    if can_fork then
        local result_path = plugin:_updateResultPath()
        local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
            plugin:_childUpdateCheck(result_path)
        end, false)
        if ok_fork and type(pid) == "number" then
            local t0 = os.time()
            Poll.every(0.15, function()
                local f = io.open(result_path, "r")
                if f then
                    local text = f:read("*a") or ""
                    f:close()
                    guard(os.remove, result_path)
                    -- 子进程已写完文件、即将退出：阻塞回收近乎为 0，避免僵尸
                    guard(function() ffiutil.isSubProcessDone(pid, true) end)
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
                    return false
                end
                local alive = true
                guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
                if not alive then
                    guard(os.remove, result_path)
                    finish(false, nil, nil, "检查进程无响应")
                    return false
                end
                if os.time() - t0 > (timeout_s or 25) then
                    guard(function() ffiutil.terminateSubProcess(pid) end)
                    guard(function() ffiutil.isSubProcessDone(pid, false) end)
                    guard(os.remove, result_path)
                    finish(false, nil, nil, "连接超时")
                    return false
                end
                return true
            end, 0.1)
            return true
        end
    end
    -- 极老环境没有 fork：退回本线程同步跑一次（至少能出结论，行为与旧版一致）
    local ok, manifest, info = guard(function()
        local updater = require("xread.core.updater"):new{ client = plugin.client }
        if not plugin.client.accessToken then
            local u = tostring(plugin:getSetting("username", "") or "")
            local p = tostring(plugin:getSetting("password", "") or "")
            local addr = tostring(plugin:getSetting("address", "") or "")
            if u ~= "" and p ~= "" then
                plugin.client.address = addr
                plugin.client:login(u, p)
            end
        end
        return checkUpdateBest(updater)
    end)
    if ok and manifest and info then
        finish(true, manifest, info)
    elseif ok then
        finish(false, nil, nil, "本地和远端均没有检查可用的最新版本")
    else
        -- guard 失败返回 (false, err_id, 原文)：原文在第三个返回值
        finish(false, nil, nil, tostring(info or manifest or ""))
    end
    return true
end

-- 0.6.280：两个贴边面板（插件管理 / 关于本机）原来各自在函数体里 require
-- 同一批 widget，抄了两遍。这里提到模块级，一处加载两处共用。
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Blitbuffer = require("ffi/blitbuffer")
local MenuBuilder = require("xread.ui.menu_builder")
local PanelMetrics = require("xread.ui.panel_metrics")
local Frontlight = require("xread.core.frontlight")
local Screen = Device.screen

local M = {}

local install_boot, install_update_check, install_about, install_apply

function M.setup(env)
    local XRead = env.XRead
    local BOOT_TARGETS = {
        { key = "home",     label = _("我的首页"), desc = nil },
        { key = "shelf",    label = _("我的书架"), desc = nil },
        -- 0.6.120：第三个选项名改为「原生界面」四个字（原来是「进入 KOReader　原生界面」）。
        -- key 仍是 koreader，开机行为不变，只改显示文案。
        { key = "koreader", label = _("原生界面"), desc = nil },
    }
    -- 0.6.262：796 行的装配体按职责拆成四块，M.setup 只保留入口与装配顺序。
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

    function XRead:showBootManage()
        -- 0.6.228：插件管理与缓存/测试管理统一为同一套「贴边白底 + 分组卡片」版式。
        -- 原来复用 showMoreListPanel 的一列大行，行高和字号与后两页明显两套观感。
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local W = sw
        local PM = PanelMetrics.new{ W = W, sh = sh }
        local pad, inner_w, hpad, content_w, row_h =
            PM.pad, PM.inner_w, PM.hpad, PM.content_w, PM.row_h
        local face_title, face_group, face_row, face_value, face_hint =
            PM.face_title, PM.face_group, PM.face_row, PM.face_value, PM.face_hint
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            faces = { group = face_group, row = face_row, value = face_value },
            title = { color = Blitbuffer.COLOR_GRAY_5, gap_top = Screen:scaleBySize(14) },
        }
        local cur = self:bootTarget()
        local dialog
        local close_self = function() Repaint.close(dialog) end
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = MB.group_title(_("开机默认界面"))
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
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(12) }
        rows[#rows + 1] = TextBoxWidget:new{
            text = _("开机后自动进入的界面，下次开机生效。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            width = inner_w, alignment = "left",
        }

        -- 0.7.29：亮度调节区域始终显示；有前光设备可调，无前光设备展示禁用态并提示。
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
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(16) }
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
            rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(8) }
            rows[#rows + 1] = TextBoxWidget:new{
                text = _("当前设备不支持亮度调节。"),
                face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
                width = inner_w, alignment = "left",
            }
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
            -- 顶层 Overlay 才是窗口栈中的 widget；滑条拖动需要它来 setDirty。
            dialog._controls_ready = true
            dialog.closed = false
            dialog.panel_dimen = dialog.dimen or { x = 0, y = 0, w = W, h = sh }
            if type(light_ctl.bind) == "function" then light_ctl:bind(dialog) end
        end
        if Autotest.enabled() then
            Autotest.logf("boot_manage_open current=%s", tostring(cur))
            if light then
                Autotest.logf("boot_manage_light_state supported=1 min=%s max=%s value=%s",
                    tostring(light.min), tostring(light.max), tostring(light.value))
            else
                Autotest.logf("boot_manage_light_state supported=0")
            end
            Autotest.flush()
        end
    end

    function XRead:applyBootTarget()
        if Autotest.enabled() then return end
        if self._boot_applied then return end
        self._boot_applied = true
        local target = self:bootTarget()
        if target == "koreader" then return end

        local function go(attempt)
            attempt = tonumber(attempt) or 1
            -- 已经进正文 / 用户已经点开了别的东西：不抢
            if SHARED.open_path or self._opening_book then return end
            local top = UIManager:getTopmostVisibleWidget()
            -- 自己的首页/书架也算“根页”：目标是从首页切到书架时不能因为 top 不是 FM 就放弃
            local own_top = (top == self._home_view) or (top == self._shelf_view)
            if top and top ~= Context.current(self) and not own_top then
                -- 启动首帧/升级后的原生页可能还没稳定；不要一次失败就永久放弃
                if attempt < 5 then
                    Timer.after("menu.update.boot_retry", 1.5, function() go(attempt + 1) end)
                end
                return
            end
            if target == "shelf" then
                -- 目标书架：即使首页已经被别的启动路径建出来，也要切过去
                if self._home_view and not self._home_view._miu_closed then
                    UIManager:close(self._home_view)
                    self._home_view = nil
                end
                self:openShelf()
            else
                -- 目标首页：已经在首页就不重复叠一层
                if self._home_view and not self._home_view._miu_closed then return end
                self:openHome()
            end
        end
        Timer.after("menu.update.boot_start", 1.5, function() go(1) end)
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
        -- 一句话说清「有新版本 / 在哪」；更新说明不再塞进弹窗（点「去更新」看关于页）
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
                  -- 直接进升级确认框，不再绕去「关于本机」让用户找「检查更新」。
                  -- 必须先收掉这张 sticky 卡：否则 MessageBox.show 的 sticky 单实例
                  -- 保护会把紧随其后的确认框整个吞掉。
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
        -- 首页会反复重建，别每次都发一遍列目录请求：整个会话只查这一次
        if self._update_check_started then return end
        self._update_check_started = true
        -- 延后到 45s：开机前 30s 是用户最可能连点的时候，别在这时候抢 UI 线程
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
            -- 正在看书就先攒着，回首页再提示，避免糊在正文上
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
            if not ok_enc or type(text) ~= "string" then return end
            local f = io.open(result_path .. ".tmp", "w")
            if not f then return end
            f:write(text)
            f:close()
            os.rename(result_path .. ".tmp", result_path)
        end
        local ok, res, res_err = guard(function()
            local client = self.client
            -- fork 拿到的是写时复制副本，禁掉写回只影响本进程
            client.auth_sink = nil
            -- 地址/账号跟设置同步：token 过期时 _reauthorize 需要 username/password
            local u = tostring(self:getSetting("username", "") or "")
            local p = tostring(self:getSetting("password", "") or "")
            local addr = tostring(self:getSetting("address", "") or "")
            if addr ~= "" then client.address = addr end
            if u ~= "" then client.username = u end
            if p ~= "" then client.password = p end
            -- 列目录要有效 token：未登录时后端直接 400 NEED_LOGIN，这一轮就白跑。
            -- 子进程里静默补一次登录（不弹窗、不写设置），只为拿一个可用 token。
            if not client.accessToken and u ~= "" and p ~= "" then
                client:login(u, p)
            end
            local updater = require("xread.core.updater"):new{ client = client }
            local manifest, info = checkUpdateBest(updater)
            return { ok = true, manifest = manifest, info = info }
        end)
        if ok and type(res) == "table" then
            writeResult(res)
        else
            -- guard 失败返回 (false, err_id, 原文)：要写回的是原文，不是 E 号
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
        -- 每次启动只查一次，不再排周期任务；想再查走「关于本机 → 检查更新」
        if not (type(ffiutil) == "table" and type(ffiutil.runInSubProcess) == "function") then
            self:_runUpdateCheckSyncLegacy()
            return
        end
        local result_path = self:_updateResultPath()
        local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
            self:_childUpdateCheck(result_path)
        end, false)
        if not (ok_fork and type(pid) == "number") then
            logger.warn("xread update check fork failed:", tostring(pid))
            self:_runUpdateCheckSyncLegacy()
            return
        end
        local t0 = os.time()
        Poll.every(0.3, function()
            local f = io.open(result_path, "r")
            if f then
                local text = f:read("*a") or ""
                f:close()
                guard(os.remove, result_path)
                -- 子进程已写完文件、即将退出，这里阻塞回收近乎为 0，避免僵尸
                guard(function() ffiutil.isSubProcessDone(pid, true) end)
                local ok_dec, data = guard(function() return json_update.decode(text) end)
                Perf.finish("update_check", "via=subprocess")
                if ok_dec and type(data) == "table" and data.ok and data.manifest and data.info then
                    self:_handleUpdateResult(data.manifest, data.info)
                else
                    logger.warn("xread quiet update check failed (child):",
                        tostring(ok_dec and data and data.err or "no result"))
                end
                return false
            end
            -- 子进程已退出却没写结果（崩溃/被杀）：不必等满超时
            local alive = true
            guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
            if not alive then
                guard(os.remove, result_path)
                Perf.finish("update_check", "via=subprocess,no-result")
                logger.warn("xread update check child exited without result")
                return false
            end
            if os.time() - t0 > 25 then
                guard(function() ffiutil.terminateSubProcess(pid) end)
                guard(function() ffiutil.isSubProcessDone(pid, false) end)
                guard(os.remove, result_path)
                Perf.finish("update_check", "via=subprocess,timeout")
                return false
            end
            return true
        end)
    end
end

install_about = function(XRead, env)
    local readable_error = env.readable_error
    function XRead:showAboutPanel(edge_panel)
        -- 连点「关于本机」会起多个任务，每个任务都建一份同名面板叠在栈里
        if self._about_panel_loading then return end
        self._about_panel_loading = true
        self._about_panel_edge = edge_panel == true
        -- 兜底：任务异常时也要把标记放回去，否则「关于本机」以后都点不开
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
        -- 面板立即弹出：后端版本先显示「检测中…」，不为一个网络请求把入口卡住。
        -- （以前是先同步取版本再建面板，地址不通时要等 3~12s 才看到界面。）
        self._about_info = { plugin_v = plugin_v, server_v = nil, fw = fw or _("未知") }
        UIManager:nextTick(function()
            self._about_panel_loading = false
            self:_showAboutPanel()
        end)
        -- 后台补后端版本：拿到后就地改那一行文字。
        -- 注意不能走 _scheduleNetJob：它会在「有弹层时让路」，而「关于本机」面板
        -- 本身就是弹层，于是版本请求永远排不上队，界面一直停在「检测中…」。
        -- 也不因短暂冷却期就跳过：用户主动点开就是想看版本，给一次强制尝试。
        Timer.after("menu.update.about_fetch", 0.3, function() self:_fetchAboutServerVersion() end)
    end

    function XRead:_fetchAboutServerVersion()
        if self._about_server_fetching then return end
        self._about_server_fetching = true
        local function setRowLabel(label)
            -- 0.6.284：改字与刷新都由 info_panel 负责（面板已关时它是空操作）
            local panel = self._about_panel
            if panel and panel:set_value("server", label) then
                guard(function() panel:repaint() end)
            end
        end
        setRowLabel(_("检测中…"))
        local reason
        -- getVersionUpdate 需要 accessToken；首页有缓存时 openHome 会直接渲染不登录，
        -- 此时 client 还没有 token。账号密码已配置的话先静默补一次登录，再取版本。
        -- 地址也同步一次：设置里改过后 client.address 可能仍是旧值。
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
                -- 0.7.19：取原文（第三个返回值），只取第二个会让版本行显示成 E 号
                if not ok_login then reason = tostring(login_err or login_err_id) end
            else
                reason = _("未设置账号密码")
            end
        end
        -- 0.6.180：这条接口在后端「更新缓存为空」时会同步去 GitHub 查最新版，外网不通
        -- 时后端要等自己的 15s 超时才返回（实测 15.6s，返回体里 currentVersion 仍是有效的）。
        -- 在主线程同步等 = 整机冻结 15 秒；给 2.5s/4s 超时 = 版本永远「未知」。
        -- 所以放到子进程请求 + 轮询，UI 不冻结，超时给到 22s（后端 15s + 余量）。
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
                -- 原因洗掉 URL/路径/行号，再压成短句：这一行是单行 TextWidget，
                -- 整天把「连接超时（服务器无响应）」贴上去会被截成「连接超时（服…」。
                -- 原文仍进日志。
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
        -- 0.6.284：版式交给 ui/info_panel（只读信息卡），这里只声明「几组、每行什么」。
        -- 0.6.228：从「更多 → 关于本机」进入时贴边，KOReader 主菜单进入时居中。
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
                        -- 后端版本要先发一次请求：先显示「检测中…」，拿到后原地改字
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
        -- 两边都要查。原来远端目录一成功就直接返回（哪怕远端没有更高版本），
        -- 插件目录里已经放好的本地升级包永远轮不到，启动时自然不提示。
        local ok_r, rmanifest, rinfo = guard(function() return updater:check() end)
        local ok_l, lmanifest, linfo = guard(function() return updater:checkLocal() end)
        local use_r = ok_r and rmanifest ~= nil and rinfo ~= nil and rinfo.newer == true
        local use_l = ok_l and lmanifest ~= nil and linfo ~= nil and linfo.newer == true
        -- 两边都有新版：装版本更高的那个
        if use_r and use_l then
            if updater.versionNewer(linfo.remote_version, rinfo.remote_version) then
                use_r = false
            else
                use_l = false
            end
        end
        if use_r then return rmanifest, rinfo end
        if use_l then return lmanifest, linfo end
        -- 都没有更高版本：优先返回远端结果（「已是最新」的口径），其次本地
        if ok_r and rmanifest and rinfo then return rmanifest, rinfo end
        if ok_l and lmanifest and linfo then return lmanifest, linfo end
        -- 两者都没有：把远端错误抛出去（本地无包时保持原报错语义）
        -- 0.7.19：rinfo 在失败时才是「错误原文」（成功时才是 info 表）；旧写法只抛
        -- rmanifest（E 号），外层 guard 拿到的原因就是「EX0001」，用户看不到
        -- 「无法列出更新目录：网络错误」这类真正原因。
        if not ok_r then error(tostring(rinfo or rmanifest), 0) end
        return nil
    end
end

--- 检查更新失败的正文（0.6.273 #4）
-- 后端 WebDAV 的 /plugin 目录没给当前账号读权限时，接口回 401/403，洗白后就是一句
-- 干巴巴的「后端返回 401」，或者干脆只剩错误号。用户不知道是自己的账号没权限、
-- 该怎么办。这里把「权限类」单独识别出来，写清楚原因和三条出路。
-- @return string 给对话框用的正文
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
        -- 单实例：连点「检查更新」会并发出多个子进程/多个结果卡。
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
        -- 兜底：子进程异常/回调丢失时也要解锁，否则以后点「检查更新」毫无反应
        Timer.after("menu.update.interactive_lock", 40, done)

        -- 0.7.39：过程与结果复用同一张卡片，原地 setContent 更新正文/按钮/备注，
        -- 不再先关「正在检查」进度卡再弹结果卡（用户看到两次弹窗）。
        local box
        local function clear_box_ref()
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
            -- 检查途中用户已关闭过程卡：结果仍按原语义独立出示，避免结果丢失。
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
            reason = readable_error(tostring(reason or ""))
            -- 「确实没有可用包」与「真异常」分开说（0.6.182 用户口径）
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
            -- 真正异常必须让用户看到原因，否则「点了没反应 / 静默失败」
            show_result(update_check_failure_text(reason))
        end

        -- 子进程回调（主线程轮询触发）：ok=false 时 err_text 是人话原文
        local function on_result(ok, manifest, info, err_text)
            done()
            if not ok or not manifest or not info then
                fail_with(err_text)
                return
            end
            self._update_manifest = manifest
            self._update_info = info
            -- 用户是主动点的「检查更新」，已经看到结果了，不再重复自动提示
            self._update_pending_notice = nil
            if not info.newer then
                show_result(T(_("当前 %1 已是最新版本"), tostring(info.local_version)))
                return
            end
            self._update_notified = info.remote_version
            -- 确认框复用当前卡片原地刷新（已关闭时 confirmUpdate 会退回独立弹框）
            local reuse_box = box
            UIManager:nextTick(function() self:confirmUpdate(reuse_box) end)
        end

        -- 0.7.19：点击后立刻给反馈。旧实现是主线程同步列目录（后端不通冻 7~15s），
        -- 看着像「点了没反应」，期间排队的点击还会在结果卡弹出后被当成「点卡片外」关掉它。
        -- 现在：先 2.5s 探活（失败立刻出原因卡）→ 子进程列目录 + 主线程轮询 → 原地结果。
        box = MessageBox.show{
            title = _("检查更新"),
            msg = _("正在检查更新…"),
            dismissable = true,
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
            -- 地址为空已在入口拦过；走到这里说明探活没起来（极端情况），
            -- 若 on_fail 尚未给出原因，至少把卡片从「正在检查」切成明确失败态。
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
        -- 已经有一个确认框在屏幕上：绝不再叠第二个
        local existing = self._update_confirm_box
        if existing then
            if UIManager:isWidgetShown(existing) then return end
            self._update_confirm_box = nil
        end
        -- 收掉底层「关于本机」面板：确认框独占一屏，避免两层文字互相透出像残影
        if self._more_panel_view then
            local panel = self._more_panel_view
            self._more_panel_view = nil
            -- 面板引用已提到 SHARED（FM/ReaderUI 两个实例共享）：这里也必须清，
            -- 否则 SHARED.more_panel 残留一个已关闭的 dialog，下次开面板时
            -- showMoreListPanel 会拿到失效引用、白关一次并误报 more_panel_reuse。
            if SHARED.more_panel == panel then SHARED.more_panel = nil end
            guard(function() Repaint.close(panel) end)   -- 0.6.132
            if Autotest.enabled() then
                Autotest.log("confirm_closed_about_panel")
            end
            -- 0.6.132：整屏 full 已由 Repaint.close(panel) 同 tick 排出，无需再补刷。
        end
        -- 唯一确认框：一句话说明，更新 + 重启合并成一次询问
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
        local can_reuse = existing_box and not existing_box._closed
            and UIManager:isWidgetShown(existing_box)
        if can_reuse then
            -- 0.7.39：检查更新卡原地变为升级确认卡，不关旧卡再开新卡。
            box = existing_box
            box:setContent{
                title = _("检查更新"),
                msg = body,
                note = note,
                buttons = buttons,
            }
            self._update_check_box = box
        else
            box = MessageBox.confirm{
                title = _("检查更新"),
                msg = body,
                note = note,
                ok_text = _("升级"),
                -- 更新前这一步关框后整屏重刷一次，清掉叠层残影
                full_refresh = true,
                callback = function(ok) finish(ok) end,
            }
        end
        self._update_confirm_box = box
        if Autotest.enabled() then
            Autotest.log("update_confirm_shown ok=升级")
        end
    end

    -- 0.7.19：更新安装（下载/解包/逐文件替换）整体挪到子进程，主线程只轮询进度与结果。
    -- 旧实现在 runQuiet 的协程里同步下载 + 解包（socket 不让出），大包下载期间 UI
    -- 实际冻住、只有进度卡文字在变；现在与检查更新同款：子进程干重活，进度写临时
    -- 文件（150ms 节流），主线程 Poll 读来刷新进度卡，最终结果写 JSON。
    local function childApplyUpdate(plugin, manifest, progress_path, result_path)
        local function writeFile(path, text)
            local f = io.open(path .. ".tmp", "w")
            if not f then return end
            f:write(text)
            f:close()
            os.rename(path .. ".tmp", path)
        end
        local last_t = 0
        local function on_progress(done, total, path)
            local d, cnt = tonumber(done) or 0, tonumber(total) or 0
            local now = now_ms()
            if now - last_t < 150 and d < cnt then return end
            last_t = now
            local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
            writeFile(progress_path, tostring(d) .. "\t" .. tostring(cnt) .. "\t" .. name)
        end
        local ok, res, res_err = guard(function()
            local client = plugin.client
            -- fork 拿到的是写时复制副本，禁掉写回只影响本进程
            client.auth_sink = nil
            local u = tostring(plugin:getSetting("username", "") or "")
            local p = tostring(plugin:getSetting("password", "") or "")
            local addr = tostring(plugin:getSetting("address", "") or "")
            if addr ~= "" then client.address = addr end
            if u ~= "" then client.username = u end
            if p ~= "" then client.password = p end
            if not client.accessToken and u ~= "" and p ~= "" then
                client:login(u, p)
            end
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
            -- guard 失败时第三个返回值才是人话原文
            payload = { ok = false, err = tostring(res_err or res) }
        end
        local ok_enc, text = guard(function() return json_update.encode(payload) end)
        writeFile(result_path, (ok_enc and type(text) == "string")
            and text or '{"ok":false,"err":"结果编码失败"}')
    end

    local function runUpdateInstallAsync(plugin, manifest, on_progress, on_done, timeout_s)
        local can_fork = type(ffiutil) == "table" and type(ffiutil.runInSubProcess) == "function"
        if not can_fork then return false end
        local result_path = plugin:_updateResultPath()
        local progress_path = result_path .. ".progress"
        local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
            childApplyUpdate(plugin, manifest, progress_path, result_path)
        end, false)
        if not (ok_fork and type(pid) == "number") then return false end
        local t0 = os.time()
        local last_paint = 0
        Poll.every(0.15, function()
            local pf = io.open(progress_path, "r")
            if pf then
                local text = pf:read("*a") or ""
                pf:close()
                local done_n, total_n, name = text:match("^(%d+)\t(%d+)\t(.-)\r?\n?$")
                local now = now_ms()
                if done_n and now - last_paint >= 150 then
                    last_paint = now
                    local d, cnt = tonumber(done_n) or 0, tonumber(total_n) or 0
                    local pct = cnt > 0 and math.floor(d * 100 / cnt) or 0
                    guard(on_progress, pct, d, cnt, name)
                end
            end
            local rf = io.open(result_path, "r")
            if rf then
                local text = rf:read("*a") or ""
                rf:close()
                guard(os.remove, result_path)
                guard(os.remove, progress_path)
                -- 子进程已写完文件、即将退出：阻塞回收近乎为 0，避免僵尸
                guard(function() ffiutil.isSubProcessDone(pid, true) end)
                local ok_dec, data = guard(function() return json_update.decode(text) end)
                if ok_dec and type(data) == "table" and data.ok then
                    guard(on_done, true, data.changed, data.skipped)
                else
                    local why = ok_dec and type(data) == "table" and data.err or nil
                    if why == nil or why == "" then why = "安装结果无法解析" end
                    guard(on_done, false, nil, nil, tostring(why))
                end
                return false
            end
            -- 子进程已退出却没写结果（崩溃/被杀）：不必等满超时
            local alive = true
            guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
            if not alive then
                guard(os.remove, progress_path)
                guard(os.remove, result_path)
                guard(on_done, false, nil, nil, "更新进程异常退出")
                return false
            end
            if os.time() - t0 > (timeout_s or 600) then
                guard(function() ffiutil.terminateSubProcess(pid) end)
                guard(function() ffiutil.isSubProcessDone(pid, false) end)
                guard(os.remove, progress_path)
                guard(os.remove, result_path)
                guard(on_done, false, nil, nil, "更新超时")
                return false
            end
            return true
        end, 0.1)
        return true
    end

    function XRead:applyUpdateFlow(manifest)
        if not manifest then return end
        if self._update_installing then
            logger.info("xread update install ignored: already running")
            return
        end
        self._update_installing = true
        -- 进度提示统一走整套居中卡片（ProgressToast：单实例、文字原地刷新、不闪），
        -- 与下载/缓存/同步进度卡观感一致；不再用系统 Trapper:info 小横幅。
        -- 0.6.224：更新不可取消；底部统一「知道了」，点击后静默继续。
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
            -- 0.6.95：精简括号内容，避免一行放不下换行。
            -- 原「变更 %1 个文件，跳过 %2 个未变更」→「变更%1个，未变更%2个文件」。
            self:showInfo{
                msg = T(_("更新完成（变更%1个，未变更%2个文件）"),
                    tostring(changed), tostring(skipped)),
                note = _("正在重启 KOReader…"),
            }
            -- 确认框已包含「会重启」，这里直接重启；真重启不了才提示手动重启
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
        -- 极老环境没有 fork（或 fork 失败）：退回本线程同步安装，至少保证更新可用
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
