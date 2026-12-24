-- xread.koplugin/xread/menus/test.lua
local Safe = require("xread.core.err").scope("test")
local M, P = {}, require("xread.menus.prelude")
local Paths = require("xread.core.paths")
local Autotest, UIManager, Screen = P.Autotest, P.UIManager, P.Screen
local logger, _, T, Repaint, MenuBuilder = P.logger, P._, P.T, P.Repaint, P.MenuBuilder
function M.setup(env)
    -- display_address 由 feature_menus 注入 env（0.7.7 修复漏取崩溃）。
    local XRead, now_ms, display_address =
        env.XRead, env.now_ms, env.display_address
    local Shared = env.SHARED
    local MenuEntries = Shared.services.menu_entries or {}; Shared.services.menu_entries = MenuEntries
    local LogApi = Shared and Shared.services.settings_log
    -- 维护管理：设备（屏保管理、引擎加载进度、系统设备管理）/ 日志（连通测试、日志级别、日志文件）两分区。
    local LOG_LEVEL_OPTIONS = {
        { key = "debug",  label = _("调试") },
        { key = "normal", label = _("正常") },
        { key = "warn",   label = _("警告") },
    }
    function MenuEntries.showTestManage(self)
        local VerticalGroup, HorizontalGroup, HorizontalSpan, VerticalSpan,
            FrameContainer, CenterContainer, LeftContainer, RightContainer,
            InputContainer, TextWidget, TextBoxWidget, Button, LineWidget,
            GestureRange, Font, Blitbuffer, Geom, Modal = require("xread.panels.menu_panel").widgets()
        local _sw, sh, W, pad, inner_w, hpad, content_w, row_h = require("xread.panels.menu_panel").dims()
        local face_title = Font:getFace("cfont", 24)
        local face_row = Font:getFace("cfont", 19)
        local face_seg = Font:getFace("cfont", 17)
        local face_hint = Font:getFace("smallinfofont", 14)
        local label_w = math.floor(content_w * 0.50)
        local ctl_w = math.max(1, content_w - label_w)
        local seg_h = math.max(Screen:scaleBySize(28), row_h - Screen:scaleBySize(14))
        local dialog
        local level = LogApi.debugLogLevel()   -- "debug"|"normal"|"warn"|nil
        local test_running = false
        local test_gen = 0
        local SettingRows = require("xread.panels.setting_rows")
        local SegButton = SettingRows.segButton(face_seg)
        local test_btn
        local status_tw    -- 连通性结论
        local level_tw     -- 日志级别当前值
        local status_box, box
        local body_rows   -- 0.6.265（问题归档 #9）：状态行改高度后要重排
        local backend_tw, backend_box
        local level_btns = {}
        local level_box
        local force_panel = false
        local function paint(region)
            if dialog and not dialog._closed then
                if force_panel then region = dialog._xread_panel_rect; force_panel = false end
                Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect)
            end
        end
        local function setText(tw, text)
            if not tw then return end
            Safe.safe(function()
                tw:setText(tostring(text or ""))
                tw:getSize()
            end)
        end
        local function setStatus(text)
            setText(status_tw, text)
            -- 状态行高度跟随文本行数，改高后重排 VerticalGroup。
            if status_tw and status_box then
                local ok, sz = Safe.safe(function() return status_tw:getSize() end)
                if ok and sz and sz.h and sz.h > 0 then
                    if status_box.dimen and math.abs((status_box.dimen.h or 0) - sz.h) > 0.5 then force_panel = true end
                    status_box.dimen.h = sz.h
                    -- 0.6.265（#9）：子项 y 在创建时算死，改高后必须重排，否则压行。
                    if body_rows then
                        Safe.safe(function() body_rows:resetLayout() end)
                    end
                    -- card_panel 无 resetLayout；改高后直接重画。
                    if box and type(box.resetLayout) == "function" then
                        Safe.safe(function() box:resetLayout() end)
                    else
                        paint()
                    end
                end
            end
        end
        local function setLevelText(text) setText(level_tw, text) end
        local LEVEL_STATUS = {
            debug  = _("当前级别：调试（最详细，含翻章/点目录等流水）"),
            normal = _("当前级别：正常（关注的诊断）"),
            warn   = _("当前级别：警告（只记失败与降级）"),
        }
        local function setLevel(key)
            if level == key then
                level = nil
            else
                level = key
            end
            Shared.services.settings_log.saveSetting(self, "log_level", level or "")
            if level then
                LogApi.logWrite("warn", "test", "===== 前端日志级别=%s =====", tostring(level))
            end
            for _i, btn in ipairs(level_btns) do
                btn:setActive(btn.level_key == level)
            end
            setLevelText(level and LEVEL_STATUS[level] or _("当前级别：已关闭诊断日志"))
            paint(Repaint.region_of(level_btns[1], level_btns[2], level_btns[3], level_box))
        end
        local function runTest()
            if test_running then
                test_running = false
                test_gen = test_gen + 1
                test_btn:setActive(false)
                test_btn:setText(_("测试"))
                setStatus(_("已取消本次测试。"))
                paint(Repaint.region_of(test_btn, status_box))
                return
            end
            test_running = true
            test_gen = test_gen + 1
            local gen = test_gen
            test_btn:setActive(true)
            test_btn:setText(_("测试中…"))
            setStatus(T(_("正在检测 %1 …"), display_address(Shared.services.backend.backendAddress(self))))
            paint(Repaint.region_of(test_btn, status_box))
            Shared.services.backend.testConnection(self, {
                quiet = true,
                on_result = function(ok, short)
                    if gen ~= test_gen then return end   -- 已取消/已重开，丢弃
                    test_running = false
                    test_btn:setActive(false)
                    test_btn:setText(_("测试"))
                    setStatus(short or (ok and _("已连接") or _("连接失败")))
                    paint(Repaint.region_of(test_btn, status_box))
                end,
            })
        end
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_w = label_w, ctl_w = ctl_w,
            faces = { group = face_seg, row = face_row },
            title = { color = Blitbuffer.COLOR_BLACK, gap_top = Screen:scaleBySize(14) },
        }
        local ctlRow, groupTitle, card = MB.ctl_row, MB.group_title, MB.card
        test_btn = SegButton:new{
            text = _("测试"), width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = false, callback = runTest,
        }
        local seg_gap = Screen:scaleBySize(8)
        local seg_w = math.max(Screen:scaleBySize(52),
            math.floor((ctl_w - seg_gap * (#LOG_LEVEL_OPTIONS - 1)) / #LOG_LEVEL_OPTIONS))
        local seg_group = HorizontalGroup:new{ align = "center" }
        for _i, opt in ipairs(LOG_LEVEL_OPTIONS) do
            local btn
            btn = SegButton:new{
                text = opt.label, width = seg_w, height = seg_h,
                active = (level == opt.key),
                callback = function() setLevel(opt.key) end,
            }
            btn.level_key = opt.key
            level_btns[#level_btns + 1] = btn
            seg_group[#seg_group + 1] = btn
            if _i < #LOG_LEVEL_OPTIONS then
                seg_group[#seg_group + 1] = HorizontalSpan:new{ width = seg_gap }
            end
        end
        local test_row = ctlRow(_("后端连通测试"), test_btn)
        local level_row = ctlRow(_("前端日志级别"), seg_group)
        -- 引擎加载进度只有一个开关：高亮=隐藏，不亮=按默认居中画。
        local open_current = Shared.services.book_settings.openProgressMode(self) == "hide" and "hide" or "center"
        local open_btn
        local function setOpenProgress(key, from_click)
            key = (key == "hide") and "hide" or "center"
            if from_click and key == open_current then return end
            open_current = key
            Shared.services.settings_log.saveSetting(self, "open_progress", key)
            Safe.safe(function() require("xread.uikit.engine_progress").set_mode(key) end)
            if open_btn then open_btn:setActive(key == "hide") end
            paint(Repaint.region_of(open_btn))
        end
        -- 文案固定「隐藏」：高亮=已隐藏。
        open_btn = SegButton:new{
            text = _("隐藏"),
            width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = (open_current == "hide"),
            callback = function() setOpenProgress(open_current == "hide" and "center" or "hide", true) end,
        }
        local open_row = ctlRow(_("引擎加载进度"), open_btn)
        -- 日志+设置快照+设备信息打包 zip（子进程），配置了 diag_upload_url 时顺带上传。
        local diag_btn
        local backend_url_shown = ""
        local wrapFixedLines   -- 前向声明：finish() 原地更新后端地址行时也要用
        local function exportPaint()
            paint(Repaint.region_of(diag_btn, status_box, backend_box))
        end
        local function exportDiag()
            if diag_btn._busy then return end
            diag_btn._busy = true
            diag_btn:setActive(true)
            diag_btn:setText(_("打包中…"))
            setStatus(_("正在打包诊断信息…"))
            exportPaint()
            self._diag_export_result = nil
            local ok_d, D = Safe.probe(require, "xread.core.diag")
            if not ok_d or not D then
                diag_btn._busy = false
                diag_btn:setActive(false)
                diag_btn:setText(_("导出"))
                setStatus(_("诊断模块加载失败"))
                self._diag_export_result = { ok = false, msg = _("诊断模块加载失败") }
                exportPaint()
                return
            end
            -- 结果统一出口：path=nil 表示打包失败；否则展示上传成功/失败与远端目标地址
            local function finish(path, up_ok, up_msg, up_target, pack_err)
                diag_btn._busy = false
                diag_btn:setActive(false)
                diag_btn:setText(_("导出"))
                if not path then
                    local msg = tostring(pack_err or _("未知错误"))
                    self._test_status = T(_("打包失败：%1"), msg)
                    self._diag_export_result = { ok = false, msg = msg }
                    setStatus(self._test_status)
                    exportPaint()
                    return
                end
                if up_ok then
                    Safe.safe(function() logger.info("xread diag upload OK " .. tostring(up_msg)) end)
                    self._test_status = _("已打包并上传成功")
                    self._test_backend_url = tostring(up_msg)
                else
                    local remote = up_target and tostring(up_target) or _("未配置")
                    Safe.safe(function()
                        logger.info("xread diag upload FAIL " .. remote .. " " .. tostring(up_msg))
                    end)
                    self._test_status = T(_("已打包\n上传失败：%1"), tostring(up_msg))
                    self._test_backend_url = remote
                end
                self._diag_export_result = { ok = true, path = path,
                    uploaded = up_ok and true or false, msg = tostring(up_msg or ""),
                    target = tostring(up_target or "") }
                -- 重复导出只原地更新后端日志文件行；首次出现该块时才重开一次。
                local panel_open = dialog and not dialog._closed
                local new_url = tostring(self._test_backend_url or "")
                local need_reopen = panel_open and not backend_box and new_url ~= ""
                if need_reopen then
                    backend_url_shown = new_url
                    Safe.safe(function()
                        if dialog and not dialog._closed and type(dialog.close) == "function" then
                            dialog:close()
                        end
                    end)
                    MenuEntries.showTestManage(self)
                else
                    setStatus(self._test_status)
                    if panel_open then
                        if backend_tw and new_url ~= backend_url_shown then
                            -- 固定两行高度与创建时一致，body_rows 不需要重新排版。
                            setText(backend_tw, table.concat(wrapFixedLines(
                                _("后端日志文件：") .. new_url, 2), "\n"))
                            backend_url_shown = new_url
                        end
                        exportPaint()
                    end
                end
            end
            -- 子进程里跑：打包 + （后端可用时）上传。返回结果表，主进程 JSON 解析。
            local can_upload = Shared.services.backend._backendUsable(self)
            local function packAndUpload()
                local res = {}
                local ok_e, Dc = Safe.probe(require, "xread.core.diag")
                if not ok_e or not Dc then
                    res.packed = false
                    res.pack_err = _("诊断模块加载失败")
                    return res
                end
                local path, err = Dc.export(self)
                if not path then
                    res.packed = false
                    res.pack_err = tostring(err or _("未知错误"))
                    return res
                end
                res.packed = true
                res.path = path
                if can_upload then
                    local NetApi = env.Net
                    local up_ok, up_msg, up_target = Dc.upload(path, self, NetApi and NetApi.request or nil)
                    res.up_ok = up_ok and true or false
                    res.up_msg = tostring(up_msg or "")
                    res.up_target = up_target and tostring(up_target) or ""
                else
                    -- 后端已知不可达：不白等 30s PUT，只打包并说明没上传
                    res.up_ok = false
                    res.up_msg = _("后端当前连不上，仅保存本地，未上传")
                    res.up_target = tostring(Dc.uploadTarget(path, self) or "")
                end
                return res
            end
            local function applyResult(res, why)
                if type(res) ~= "table" then
                    finish(nil, false, nil, nil, why or _("打包结果无法解析"))
                    return
                end
                if not res.packed then
                    finish(nil, false, nil, nil, res.pack_err)
                else
                    finish(res.path, res.up_ok == true, res.up_msg, res.up_target)
                end
            end
            local ok_s, Subproc = Safe.probe(require, "xread.core.subproc")
            local ok_j, Json = Safe.probe(require, "xread.core.json")
            if ok_s and Subproc and ok_j and Json then
                local status_path = Subproc.tmpPath("diag_export", "json")
                local pid = Subproc.start{
                    path = status_path, log_tag = "diag_export",
                    child = function()
                        local ok_c = Safe.safe(function()
                            local res = packAndUpload()
                            local ok_enc, text = Safe.probe(function() return Json.encode(res) end)
                            Subproc.write(status_path, (ok_enc and type(text) == "string")
                                and text or '{"packed":false,"pack_err":"encode failed"}')
                        end)
                        if not ok_c then
                            Subproc.write(status_path, '{"packed":false,"pack_err":"child failed"}')
                        end
                    end,
                }
                if pid then
                    Subproc.watch(pid, {
                        path = status_path, interval = .15, first = .1, timeout = 80,
                        exit_reason = _("导出进程异常退出"), timeout_reason = _("导出超时"),
                        on_result = function(text)
                            local ok_dec, res = Safe.probe(function() return Json.decode(text) end)
                            applyResult(ok_dec and res or nil)
                        end,
                        on_fail = function(reason) applyResult(nil, reason) end,
                    })
                    return
                end
            end
            applyResult(packAndUpload())
        end
        diag_btn = SegButton:new{
            text = _("导出"), width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = false, callback = exportDiag,
        }
        local log_btn
        local function clearLog()
            local freed = LogApi.clearDebugLog() or 0
            setStatus(T(_("已清除诊断日志，释放 %1 KB"), string.format("%.1f", freed / 1024)))
            paint(Repaint.region_of(log_btn, status_box))
        end
        local btn_gap = Screen:scaleBySize(8)
        local diag_w = math.min(Screen:scaleBySize(120),
            math.floor((ctl_w - btn_gap) / 2))
        log_btn = SegButton:new{
            text = _("清除"), width = diag_w, height = seg_h,
            active = false, callback = clearLog,
        }
        local diag_group = HorizontalGroup:new{ align = "center",
            diag_btn, HorizontalSpan:new{ width = btn_gap }, log_btn }
        local diag_row = ctlRow(_("前端日志文件"), diag_group)
        local power_w = math.max(Screen:scaleBySize(52),
            math.floor((ctl_w - seg_gap * 2) / 3))
        local sleep_btn = SegButton:new{ text = _("休眠"), width = power_w, height = seg_h, active = false,
            callback = function() Safe.safe(function() UIManager:suspend() end) end }
        local restart_btn = SegButton:new{ text = _("重启"), width = power_w, height = seg_h, active = false,
            callback = function() Safe.safe(function() UIManager:restartKOReader() end) end }
        local exit_btn = SegButton:new{ text = _("退出"), width = power_w, height = seg_h, active = false,
            callback = function() Safe.safe(function() UIManager:quit() end) end }
        local power_group = HorizontalGroup:new{ align = "center", sleep_btn,
            HorizontalSpan:new{ width = seg_gap }, restart_btn,
            HorizontalSpan:new{ width = seg_gap }, exit_btn }
        local power_row = ctlRow(_("系统设备管理"), power_group)
        -- 屏保管理（由插件管理并入）：后端壁纸同步、密码锁屏配置，放在设备区最上方。
        local wall_label = _("后端壁纸文件")
        local wall_btn = SegButton:new{
            text = _("同步"), width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = false,
            callback = function()
                Repaint.close(dialog)
                SHARED.services.lifecycle.next_tick(function() SHARED.services.menu_entries.syncWallpapers(self) end)
            end,
        }
        local wall_row = MB.ctl_row(wall_label, wall_btn)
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
        local device_card = card{ wall_row, pin_row, pin_change_row, open_row, power_row }
        local log_card = card{ test_row, level_row, diag_row }
        -- 弹窗提示统一纯黑加粗；状态行高度随文本。
        local HINT_FG = Blitbuffer.COLOR_BLACK
        -- 状态可能是多行；上次结论记在 self 上，重开时还原。
        local init_status = tostring(self._test_status or "")
        status_tw = TextBoxWidget:new{
            text = init_status ~= "" and init_status
                or _("尚未测试（点右侧「测试」检测后端连通性）"),
            face = face_hint, bold = true, fgcolor = HINT_FG, width = inner_w,
        }
        -- 0.6.268（#1）：TextWidget 只截宽不折行，级别这行（含括号说明）在窄屏会被切。
        level_tw = TextBoxWidget:new{
            text = level and LEVEL_STATUS[level] or _("当前级别：已关闭诊断日志"),
            face = face_hint, bold = true, fgcolor = HINT_FG, width = inner_w,
        }
        status_box = LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = status_tw:getSize().h }, status_tw,
        }
        level_box = LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = level_tw:getSize().h }, level_tw,
        }
        body_rows = VerticalGroup:new{ align = "left" }
        body_rows[#body_rows + 1] = groupTitle(_("设备"))
        body_rows[#body_rows + 1] = device_card
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(3) }
        body_rows[#body_rows + 1] = TextBoxWidget:new{ text = _("从服务器 wallpaper 目录同步屏保图片，并删除本机多余文件。"), face = face_hint, fgcolor = HINT_FG, width = inner_w }
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
        body_rows[#body_rows + 1] = TextBoxWidget:new{ text = _("开启后休眠唤醒需输入数字密码；修改或关闭前需验证当前密码。"), face = face_hint, fgcolor = HINT_FG, width = inner_w }
        body_rows[#body_rows + 1] = groupTitle(_("日志"))
        body_rows[#body_rows + 1] = log_card
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(10) }
        body_rows[#body_rows + 1] = status_box
        body_rows[#body_rows + 1] = level_box
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(6) }
        -- 长路径按「/」切段贪心折行，避免顶出卡片右边。
        local log_full = tostring(Paths.debugLogPath() or "")
        local function wrapPathText(path)
            local txt = tostring(path or "")
            local segs = {}
            for seg in txt:gmatch("[^/]+") do segs[#segs + 1] = seg end
            if #segs == 0 then return txt end
            local lead = txt:sub(1, 1) == "/" and "/" or ""
            local function fits(str)
                return TextWidget:new{ text = str, face = face_hint }:getSize().w <= inner_w
            end
            local lines, cur = {}, lead
            for i = 1, #segs do
                local piece = segs[i] .. (i < #segs and "/" or "")
                local cand = cur .. piece
                if cur ~= "" and cur ~= lead and not fits(cand) then
                    lines[#lines + 1] = cur
                    cur = lead .. piece
                else
                    cur = cand
                end
            end
            if cur ~= "" then lines[#lines + 1] = cur end
            return table.concat(lines, "\n")
        end
        -- 「前端日志文件：路径」一行起排。
        local log_tw = TextBoxWidget:new{
            text = _("前端日志文件：") .. wrapPathText(log_full),
            face = face_hint, fgcolor = Blitbuffer.COLOR_BLACK, width = inner_w,
        }
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
        body_rows[#body_rows + 1] = LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = log_tw:getSize().h }, log_tw,
        }
        -- 后端日志文件单独成块、固定两行高度，超长加省略号。
        local function width_of_hint(str)
            return TextWidget:new{ text = str, face = face_hint }:getSize().w
        end
        wrapFixedLines = function(text, max_lines)
            local txt = tostring(text or "")
            local parts, buf = {}, ""
            for i = 1, #txt do
                local ch = txt:sub(i, i)
                local cand = buf .. ch
                if buf ~= "" and width_of_hint(cand) > inner_w then
                    parts[#parts + 1] = buf
                    buf = ch
                else
                    buf = cand
                end
            end
            if buf ~= "" then parts[#parts + 1] = buf end
            if #parts > max_lines then
                local last = parts[max_lines] or ""
                while #last > 1 and width_of_hint(last .. "…") > inner_w do
                    last = last:sub(1, #last - 1)
                end
                parts[max_lines] = last .. "…"
                for i = #parts, max_lines + 1, -1 do parts[i] = nil end
            end
            if #parts == 0 then parts[1] = "" end
            return parts
        end
        local hint_line_h = math.max(1, TextBoxWidget:new{
            text = _("测"), face = face_hint, width = inner_w }:getSize().h)
        -- 没导出过不显示后端日志文件块；首次导出后重开一次出现。
        local backend_url = tostring(self._test_backend_url or "")
        backend_url_shown = backend_url
        if backend_url ~= "" then
            backend_tw = TextBoxWidget:new{
                text = table.concat(wrapFixedLines(
                    _("后端日志文件：") .. backend_url, 2), "\n"),
                face = face_hint, fgcolor = Blitbuffer.COLOR_BLACK, width = inner_w,
            }
            backend_box = LeftContainer:new{
                dimen = Geom:new{ w = inner_w, h = hint_line_h * 2 }, backend_tw,
            }
            body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
            body_rows[#body_rows + 1] = backend_box
        end
        box = MB.card_panel{
            title = _("维护管理"), rows = body_rows,
            inner_w = inner_w, pad = pad, sh = sh, W = W,
            face_title = face_title, edge = true,
            gap_top = pad,
            gap_bottom = 0,
            on_close = function()
                Repaint.close(dialog)   -- 0.6.132：close 自带 full
            end,
        }
        dialog = box
        if Autotest.enabled() then
            -- 验收脚本没有真实触摸通道：把控件暴露出来，用例可直接触发（生产环境不设）
            self._test_manage_ui = {
                test = test_btn, levels = level_btns,
                run_test = runTest, set_level = setLevel,
                open_progress = open_btn, set_open_progress = setOpenProgress,
                diag = diag_btn, export_diag = exportDiag,
                clear_log_btn = log_btn, clear_log = clearLog, sleep_btn = sleep_btn, restart_btn = restart_btn, exit_btn = exit_btn,
                -- 状态行控件（验收用：读「测试」/「导出」后的最终文案）
                status = status_tw,
                -- 0.7.97：重复导出不重开面板的回归用例要对比前后 dialog 是否为同一实例
                dialog = dialog,
                backend = backend_tw, backend_box = backend_box,
                wall_btn = wall_btn, pin_row = pin_row, pin_change_row = pin_change_row,
            }
            Autotest.logf("test_manage_open level=%s open_progress=%s",
                tostring(level), tostring(open_current))
            Autotest.flush()
        end
    end
end
return M
