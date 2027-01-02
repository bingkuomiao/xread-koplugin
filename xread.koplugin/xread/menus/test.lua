local Safe = require("xread.core.err").scope("test")
local M, P = {}, require("xread.menus.prelude")
local Paths = require("xread.core.paths")
local Event = require("ui/event")
local Autotest, UIManager, Screen = P.Autotest, P.UIManager, P.Screen
local logger, _, T, Repaint, MenuBuilder = P.logger, P._, P.T, P.Repaint, P.MenuBuilder
local function utf8_chunks(s)
    local out, i, n = {}, 1, #s
    while i <= n do
        local b = s:byte(i) or 0
        local len = 1
        if b >= 0xC2 and b <= 0xDF then len = 2
        elseif b >= 0xE0 and b <= 0xEF then len = 3
        elseif b >= 0xF0 and b <= 0xF4 then len = 4 end
        out[#out + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return out
end
function M.setup(env)
    local XRead, now_ms, display_address =
        env.XRead, env.now_ms, env.display_address
    local Shared = env.SHARED
    local MenuEntries = Shared.services.menu_entries or {}; Shared.services.menu_entries = MenuEntries
    local LogApi = Shared and Shared.services.settings_log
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
        local LC = Shared.services.lifecycle
        local dialog_scope = LC and LC.open("modal:test_manage", "modal", LC.app())
        local level = LogApi.debugLogLevel()   -- "debug"|"normal"|"warn"|nil
        local test_running = false
        local test_gen = 0
        if LC and dialog_scope and type(LC.add_cleanup) == "function" then
            LC.add_cleanup(dialog_scope, function()
                -- 关窗即作废在飞的连通测试回调，避免迟到结果写已关闭控件。
                test_gen = test_gen + 1
                test_running = false
            end)
        end
        local SettingRows = require("xread.panels.setting_rows")
        local test_btn
        local status_tw    -- 连通性结论
        local level_tw     -- 日志级别当前值
        local status_box, box
        local body_rows   -- 0.6.265（问题归档 #9）：状态行改高度后要重排
        local backend_tw, backend_box
        local level_btns = {}
        local level_box
        local function rect_copy(w)
            local d = w and (w._screen_rect or w.dimen)
            if type(d) == "table" and d.x and d.y and d.w and d.h and d.w > 0 and d.h > 0 then
                return Geom:new{ x = math.floor(d.x), y = math.floor(d.y),
                    w = math.ceil(d.w), h = math.ceil(d.h) }
            end
        end
        local function region_union(a, b)
            if not a then return b end
            if not b then return a end
            local x1 = math.min(a.x, b.x)
            local y1 = math.min(a.y, b.y)
            local x2 = math.max(a.x + a.w, b.x + b.w)
            local y2 = math.max(a.y + a.h, b.y + b.h)
            return Geom:new{ x = x1, y = y1, w = math.max(1, x2 - x1), h = math.max(1, y2 - y1) }
        end
        local function paint(region)
            if dialog and not dialog._closed then
                Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect)
            end
        end
        local SegButton = SettingRows.segButton(face_seg); SegButton.on_dirty = function(btn) paint(Repaint.region_of(btn)) end
        local function setText(tw, text)
            if not tw then return end
            Safe.safe(function()
                tw:setText(tostring(text or ""))
                tw:getSize()
            end)
        end
        -- 改状态行文字并返回需要刷新的局部区域；调用方与按钮区域合并后一次 paint。
        -- 高度不变只刷状态文本行；确实换行导致下方控件位移时，才刷「状态行顶部到面板
        -- 底边」的底部条带，绝不退回整面板刷新。
        local function setStatus(text)
            local old_rect = rect_copy(status_box)
            setText(status_tw, text)
            local region
            if status_tw and status_box then
                local ok, sz = Safe.safe(function() return status_tw:getSize() end)
                if ok and sz and sz.h and sz.h > 0 then
                    local old_h = (status_box.dimen and status_box.dimen.h) or 0
                    local h_changed = math.abs(old_h - sz.h) > 0.5
                    status_box.dimen.h = sz.h
                    if body_rows then
                        Safe.safe(function() body_rows:resetLayout() end)
                    end
                    if box and type(box.resetLayout) == "function" then
                        Safe.safe(function() box:resetLayout() end)
                    end
                    if h_changed then
                        local pr = dialog and dialog._xread_panel_rect
                        if pr and old_rect then
                            local top = math.max(pr.y, old_rect.y - 2)
                            region = Geom:new{ x = pr.x, y = top, w = pr.w, h = math.max(1, pr.y + pr.h - top) }
                        else
                            region = Repaint.region_of(status_box, level_box, backend_box)
                        end
                    else
                        region = Repaint.region_of(status_box)
                    end
                end
            end
            if not region then region = Repaint.region_of(status_box, level_box, backend_box) end
            if old_rect then
                region = region_union(region, Geom:new{ x = old_rect.x - 2, y = old_rect.y - 2,
                    w = old_rect.w + 4, h = old_rect.h + 4 })
            end
            return region
        end
        local function paint_with(base_region, extra_region)
            local region = region_union(base_region, extra_region)
            if region then paint(region) else paint() end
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
                local sr = setStatus(_("已取消本次测试。"))
                paint_with(Repaint.region_of(test_btn), sr)
                return
            end
            test_running = true
            test_gen = test_gen + 1
            local gen = test_gen
            test_btn:setActive(true)
            test_btn:setText(_("测试中…"))
            local sr = setStatus(T(_("正在检测 %1 …"), display_address(Shared.services.backend.backendAddress(self))))
            paint_with(Repaint.region_of(test_btn), sr)
            Shared.services.backend.testConnection(self, {
                quiet = true,
                on_result = function(ok, short)
                    if gen ~= test_gen then return end   -- 已取消/已重开，丢弃
                    test_running = false
                    test_btn:setActive(false)
                    test_btn:setText(_("测试"))
                    local sr2 = setStatus(short or (ok and _("已连接") or _("连接失败")))
                    paint_with(Repaint.region_of(test_btn), sr2)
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
        open_btn = SegButton:new{
            text = _("隐藏"),
            width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = (open_current == "hide"),
            callback = function() setOpenProgress(open_current == "hide" and "center" or "hide", true) end,
        }
        local open_row = ctlRow(_("引擎加载进度"), open_btn)
        local diag_btn
        local backend_url_shown = ""
        local wrapFixedLines   -- 前向声明：finish() 原地更新后端地址行时也要用
        local function exportPaint(extra_region)
            paint_with(Repaint.region_of(diag_btn, status_box, backend_box), extra_region)
        end
        local function exportDiag()
            if diag_btn._busy then return end
            diag_btn._busy = true
            diag_btn:setActive(true)
            diag_btn:setText(_("打包中…"))
            local sr = setStatus(_("正在打包诊断信息…"))
            exportPaint(sr)
            self._diag_export_result = nil
            local ok_d, D = Safe.probe(require, "xread.core.diag")
            if not ok_d or not D then
                diag_btn._busy = false
                diag_btn:setActive(false)
                diag_btn:setText(_("导出"))
                local sr_err = setStatus(_("诊断模块加载失败"))
                self._diag_export_result = { ok = false, msg = _("诊断模块加载失败") }
                exportPaint(sr_err)
                return
            end
            local function finish(path, up_ok, up_msg, up_target, pack_err)
                diag_btn._busy = false
                diag_btn:setActive(false)
                diag_btn:setText(_("导出"))
                if not path then
                    local msg = tostring(pack_err or _("未知错误"))
                    self._test_status = T(_("打包失败：%1"), msg)
                    self._diag_export_result = { ok = false, msg = msg }
                    local sr_fail = setStatus(self._test_status)
                    exportPaint(sr_fail)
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
                local panel_open = dialog and not dialog._closed
                local new_url = tostring(self._test_backend_url or "")
                local need_reopen = panel_open and not backend_box and new_url ~= ""
                if need_reopen then
                    backend_url_shown = new_url
                    Safe.safe(function()
                        if dialog and not dialog._closed then
                            if LC and dialog_scope then LC.close(dialog_scope, "dialog_close") end
                            Repaint.close(dialog, "defer")
                        end
                    end)
                    MenuEntries.showTestManage(self)
                else
                    local sr_done = setStatus(self._test_status)
                    if panel_open then
                        if backend_tw and new_url ~= backend_url_shown then
                            setText(backend_tw, table.concat(wrapFixedLines(
                                _("后端日志文件：") .. new_url, 2), "\n"))
                            backend_url_shown = new_url
                        end
                        exportPaint(sr_done)
                    end
                end
            end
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
                        scope = dialog_scope,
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
            local sr = setStatus(T(_("已清除诊断日志，释放 %1 KB"), string.format("%.1f", freed / 1024)))
            paint_with(Repaint.region_of(log_btn), sr)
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
        -- 0.8.140：走 KOReader 原生 Exit 事件链（DeviceListener/FileManager 收尾 + XRead:onExit 恢复 Kindle 状态栏）
        local exit_btn = SegButton:new{ text = _("退出"), width = power_w, height = seg_h, active = false,
            callback = function() Safe.safe(function() UIManager:broadcastEvent(Event:new("Exit")) end) end }
        local power_group = HorizontalGroup:new{ align = "center", sleep_btn,
            HorizontalSpan:new{ width = seg_gap }, restart_btn,
            HorizontalSpan:new{ width = seg_gap }, exit_btn }
        local power_row = ctlRow(_("系统设备管理"), power_group)
        local wall_label = _("后端壁纸文件"); local wall_btn = SegButton:new{
            text = _("同步"), width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = false,
            callback = function()
                Repaint.close(dialog)
                Shared.services.lifecycle.next_tick(function() Shared.services.menu_entries.syncWallpapers(self) end, Shared.services.lifecycle.app())
            end,
        }
        local wall_row = MB.ctl_row(wall_label, wall_btn)
        local device_card = card{ wall_row, open_row, power_row }
        local log_card = card{ test_row, level_row, diag_row }
        local HINT_FG = Blitbuffer.COLOR_BLACK
        local init_status = tostring(self._test_status or "")
        status_tw = TextBoxWidget:new{
            text = init_status ~= "" and init_status
                or _("尚未测试（点右侧「测试」检测后端连通性）"),
            face = face_hint, bold = true, fgcolor = HINT_FG, width = inner_w,
        }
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
        body_rows[#body_rows + 1] = groupTitle(_("日志"))
        body_rows[#body_rows + 1] = log_card
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(10) }
        body_rows[#body_rows + 1] = status_box
        body_rows[#body_rows + 1] = level_box
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(6) }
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
        local log_tw = TextBoxWidget:new{
            text = _("前端日志文件：") .. wrapPathText(log_full),
            face = face_hint, fgcolor = Blitbuffer.COLOR_BLACK, width = inner_w,
        }
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
        body_rows[#body_rows + 1] = LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = log_tw:getSize().h }, log_tw,
        }
        local function width_of_hint(str)
            return TextWidget:new{ text = str, face = face_hint }:getSize().w
        end
        wrapFixedLines = function(text, max_lines)
            local txt = tostring(text or "")
            local parts, buf = {}, ""
            for _, ch in ipairs(utf8_chunks(txt)) do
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
                local chars = utf8_chunks(parts[max_lines] or "")
                while #chars > 1 and width_of_hint(table.concat(chars) .. "…") > inner_w do
                    chars[#chars] = nil
                end
                parts[max_lines] = table.concat(chars) .. "…"
                for i = #parts, max_lines + 1, -1 do parts[i] = nil end
            end
            if #parts == 0 then parts[1] = "" end
            return parts
        end
        local hint_line_h = math.max(1, TextBoxWidget:new{
            text = _("测"), face = face_hint, width = inner_w }:getSize().h)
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
                if LC and dialog_scope then LC.close(dialog_scope, "dialog_close") end
                Repaint.close(dialog)   -- 0.6.132：close 自带 full
            end,
        }
        dialog = box
        if Autotest.enabled() then
            self._test_manage_ui = {
                test = test_btn, levels = level_btns,
                run_test = runTest, set_level = setLevel,
                open_progress = open_btn, set_open_progress = setOpenProgress,
                diag = diag_btn, export_diag = exportDiag,
                clear_log_btn = log_btn, clear_log = clearLog, sleep_btn = sleep_btn, restart_btn = restart_btn, exit_btn = exit_btn,
                status = status_tw,
                dialog = dialog,
                backend = backend_tw, backend_box = backend_box,
                wall_btn = wall_btn,
            }
            Autotest.logf("test_manage_open level=%s open_progress=%s",
                tostring(level), tostring(open_current))
            Autotest.flush()
        end
    end
end
return M
