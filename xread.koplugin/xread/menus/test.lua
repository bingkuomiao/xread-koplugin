-- xread.koplugin/xread/menus/test.lua

local Safe = require("xread.core.err").scope("test")
local M, P = {}, require("xread.menus.prelude")
local Paths = require("xread.core.paths")
local Autotest, UIManager, Screen = P.Autotest, P.UIManager, P.Screen
local logger, _, T, Repaint, MenuBuilder = P.logger, P._, P.T, P.Repaint, P.MenuBuilder
function M.setup(env)
    -- 0.7.7：连通测试按钮要用 display_address 把后端地址显示成可读文本。
    -- 该能力由 feature_menus 的依赖声明注入 env；此前漏取，点「测试」直接
    -- attempt to call global 'display_address' (a nil value) 把插件崩掉。
    local XRead, now_ms, display_address =
        env.XRead, env.now_ms, env.display_address

    -- ---------- 测试管理：服务端连通性 + 前端日志级别 ----------
    -- 0.6.131：按用户要求改成「我的首页 → 设置 → 缓存管理」那套版式——
    -- 白底圆角分组卡片、行内「左侧粗体标签 + 右侧分段按钮」，选中黑底白字。
    -- 交互也与设置页一致：点一次生效，再点一次取消（取消 = 回到默认/关闭）。
    -- 原来这里是「更多面板」式的一列长条，和设置页是两套观感。
    --
    -- 两行：
    --   后端连通测试  [测试]                    点一下开始，再点一下取消
    --   前端日志级别      [调试][正常][警告]        点一下生效，再点一下取消
    local LOG_LEVEL_OPTIONS = {
        { key = "debug",  label = _("调试") },
        { key = "normal", label = _("正常") },
        { key = "warn",   label = _("警告") },
    }
    function XRead:showTestManage()
        local VerticalGroup, HorizontalGroup, HorizontalSpan, VerticalSpan,
            FrameContainer, CenterContainer, LeftContainer, RightContainer,
            InputContainer, TextWidget, TextBoxWidget, Button, LineWidget,
            GestureRange, Font, Blitbuffer, Geom, Modal = require("xread.ui.menu_panel").widgets()
        local _sw, sh, W, pad, inner_w, hpad, content_w, row_h = require("xread.ui.menu_panel").dims()
        local face_title = Font:getFace("cfont", 22)
        local face_row = Font:getFace("cfont", 17)
        local face_seg = Font:getFace("cfont", 15)
        local face_hint = Font:getFace("smallinfofont", 13)
        local label_w = math.floor(content_w * 0.50)
        local ctl_w = math.max(1, content_w - label_w)
        local seg_h = math.max(Screen:scaleBySize(28), row_h - Screen:scaleBySize(14))

        local dialog
        local level = self:debugLogLevel()   -- "debug"|"normal"|"warn"|nil
        local test_running = false
        local test_gen = 0

        -- 0.6.230：分段按钮收到 xread.ui.setting_rows（与缓存管理/设置页同一份实现）
        local SettingRows = require("xread.ui.setting_rows")
        local SegButton = SettingRows.segButton(face_seg)

        local test_btn
        local status_tw    -- 连通性结论
        local level_tw     -- 日志级别当前值
        local status_box, box
        local body_rows   -- 0.6.265（问题归档 #9）：状态行改高度后要重排
        local backend_tw, backend_box
        local level_btns = {}

        local function paint()
            if dialog and not dialog._closed then
                UIManager:setDirty(dialog, "ui")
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
            -- 状态行高度跟随实际文本行数：1 行不留空，3 行不裁切。
            -- 固定高度会让短提示下面多出一条空白，用户看到的就是「消息和级别
            -- 之间凭空空一行」。改完高度手动重排 VerticalGroup，页面立即贴合。
            if status_tw and status_box then
                local ok, sz = Safe.safe(function() return status_tw:getSize() end)
                if ok and sz and sz.h and sz.h > 0 then
                    status_box.dimen.h = sz.h
                    -- 0.6.265（#9）：子项 y 在创建时算死，改高后必须重排，否则压行。
                    if body_rows then
                        Safe.safe(function() body_rows:resetLayout() end)
                    end
                    -- 0.6.259：box 是 MB.card_panel 组合对象，没有 resetLayout（真机即
                    -- [ERR] test.lua:76 attempt to call method 'resetLayout'）。改高度后
                    -- 只需重画：面板行高由 VerticalGroup 在下次绘制时按 dimen 计算。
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

        -- 日志级别：点一次生效，点同一个再取消（= 关闭诊断日志）
        local function setLevel(key)
            if level == key then
                level = nil
            else
                level = key
            end
            self:saveSetting("log_level", level or "")
            -- 老读法（0.6.120~0.6.130 只有开关）同步写一份，降级回老版本也不丢状态
            self:saveSetting("debug_log", level and "1" or "0")
            if level then
                self:_logWrite("warn", "test", "===== 前端日志级别=%s =====", tostring(level))
            end
            for _i, btn in ipairs(level_btns) do
                btn:setActive(btn.level_key == level)
            end
            setLevelText(level and LEVEL_STATUS[level] or _("当前级别：已关闭诊断日志"))
            paint()
        end

        local function runTest()
            if test_running then
                -- 再点一次 = 取消本次测试（已经发出的探测结果丢弃）
                test_running = false
                test_gen = test_gen + 1
                test_btn:setActive(false)
                test_btn:setText(_("测试"))
                setStatus(_("已取消本次测试。"))
                paint()
                return
            end
            test_running = true
            test_gen = test_gen + 1
            local gen = test_gen
            test_btn:setActive(true)
            test_btn:setText(_("测试中…"))
            setStatus(T(_("正在检测 %1 …"), display_address(self:backendAddress())))
            paint()
            self:testConnection{
                quiet = true,
                on_result = function(ok, short)
                    if gen ~= test_gen then return end   -- 已取消/已重开，丢弃
                    test_running = false
                    test_btn:setActive(false)
                    test_btn:setText(_("测试"))
                    setStatus(short or (ok and _("已连接") or _("连接失败")))
                    paint()
                end,
            }
        end

        -- ---------- 行零件（与设置页同款） ----------
        -- ---------- 行零件（与设置页共用 menu_builder） ----------
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_w = label_w, ctl_w = ctl_w,
            faces = { row = face_row },
        }
        local ctlRow, rowLine = MB.ctl_row, MB.row_line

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
        -- ---------- 引擎加载进度（0.6.139 起只保留「隐藏」） ----------
        -- 进度条默认就是屏幕居中的，没有「居中还选什么」的问题，所以不再是
        -- 「居中 / 隐藏」两态分段按钮，而是一个开关：关 = 按默认居中画，开 = 隐藏。
        -- 用户能决定的只有「要不要藏起来」这一件事。
        local open_current = self:openProgressMode() == "hide" and "hide" or "center"
        local open_btn
        local function setOpenProgress(key, from_click)
            key = (key == "hide") and "hide" or "center"
            if from_click and key == open_current then return end
            open_current = key
            self:saveSetting("open_progress", key)
            Safe.safe(function() require("xread.reader.engine_progress").set_mode(key) end)
            if open_btn then open_btn:setActive(key == "hide") end
            paint()
        end
        -- 文案固定写「隐藏」：它是一个「要不要藏起来」的勾选框，
        -- 高亮 = 已隐藏，不亮 = 按默认居中画（不再有「居中」这个选项）。
        open_btn = SegButton:new{
            text = _("隐藏"),
            width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = (open_current == "hide"),
            callback = function() setOpenProgress(open_current == "hide" and "center" or "hide", true) end,
        }
        local open_row = ctlRow(_("引擎加载进度"), open_btn)
        -- ---------- 一键诊断包（0.6.205 / 日志-4；0.7.19 改异步） ----------
        -- 日志+设置快照+版本设备信息打成 zip；配置了 diag_upload_url 时顺带 PUT 到 WebDAV。
        -- 0.7.19：打包（最多 3MB 日志 CRC32）+ 上传（30s 超时 PUT）整体挪进子进程，
        -- 主线程只轮询结果文件。旧实现同步跑：无网时点「导出」整机冻十几到几十秒，
        -- 且完成后还要关面板重开一次 —— 用户反馈的「点导出等按钮出现卡顿」就是它。
        local diag_btn
        local backend_url_shown = ""
        local function exportDiag()
            if diag_btn._busy then return end
            diag_btn._busy = true
            diag_btn:setActive(true)
            diag_btn:setText(_("打包中…"))
            setStatus(_("正在打包诊断信息…"))
            paint()
            self._diag_export_result = nil
            local ok_d, D = Safe.probe(require, "xread.core.diag")
            if not ok_d or not D then
                diag_btn._busy = false
                diag_btn:setActive(false)
                diag_btn:setText(_("导出"))
                setStatus(_("诊断模块加载失败"))
                self._diag_export_result = { ok = false, msg = _("诊断模块加载失败") }
                paint()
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
                    paint()
                    return
                end
                if up_ok then
                    -- 0.6.224：提示路径以后端为准。D.upload 成功返回的就是 WebDAV 目标 URL。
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
                -- 「后端日志文件」块首次出现/变化才重排整张卡片（关掉重开）；否则原地改状态行
                local panel_open = dialog and not dialog._closed
                local need_reopen = panel_open
                    and tostring(self._test_backend_url or "") ~= backend_url_shown
                if need_reopen then
                    backend_url_shown = tostring(self._test_backend_url or "")
                    Safe.safe(function()
                        if dialog and not dialog._closed and type(dialog.close) == "function" then
                            dialog:close()
                        end
                    end)
                    self:showTestManage()
                else
                    setStatus(self._test_status)
                    if panel_open then paint() end
                end
            end

            -- 子进程里跑：打包 + （后端可用时）上传。返回结果表，主进程 JSON 解析。
            local can_upload = self:_backendUsable()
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
                    local up_ok, up_msg, up_target = Dc.upload(path, self)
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

            local ok_f, ffiutil = Safe.probe(require, "ffi/util")
            local ok_p, Poll = Safe.probe(require, "xread.core.poll")
            local ok_j, Json = Safe.probe(require, "xread.core.json")
            if ok_f and type(ffiutil.runInSubProcess) == "function"
                    and ok_p and Poll and ok_j and Json then
                local tmp_dir = os.getenv("TMPDIR")
                if not tmp_dir or tmp_dir == "" then tmp_dir = "/tmp" end
                self._diag_export_seq = (self._diag_export_seq or 0) + 1
                local status_path = string.format("%s/xread_diag_export_%d_%d.json",
                    tmp_dir, os.time(), self._diag_export_seq)
                local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
                    local ok_c = Safe.safe(function()
                        local res = packAndUpload()
                        local f = io.open(status_path, "w")
                        if f then
                            local ok_enc, text = Safe.probe(function() return Json.encode(res) end)
                            if ok_enc and type(text) == "string" then
                                f:write(text)
                            else
                                f:write('{"packed":false,"pack_err":"encode failed"}')
                            end
                            f:close()
                        end
                    end)
                    if not ok_c then
                        Safe.probe(function()
                            local f = io.open(status_path, "w")
                            if f then
                                f:write('{"packed":false,"pack_err":"child failed"}')
                                f:close()
                            end
                        end)
                    end
                end, false)
                if ok_fork and type(pid) == "number" then
                    local t0 = os.time()
                    Poll.every(0.15, function()
                        local f = io.open(status_path, "r")
                        if f then
                            local text = f:read("*a") or ""
                            f:close()
                            Safe.probe(os.remove, status_path)
                            Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
                            local ok_dec, res = Safe.probe(function() return Json.decode(text) end)
                            applyResult(ok_dec and res or nil)
                            return false
                        end
                        local alive = true
                        Safe.safe(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
                        if not alive then
                            Safe.probe(os.remove, status_path)
                            applyResult(nil, _("导出进程异常退出"))
                            return false
                        end
                        if os.time() - t0 > 80 then
                            Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
                            Safe.safe(function() ffiutil.isSubProcessDone(pid, false) end)
                            Safe.probe(os.remove, status_path)
                            applyResult(nil, _("导出超时"))
                            return false
                        end
                        return true
                    end, 0.1)
                    return
                end
            end

            -- 极老环境没有 fork/Poll：退回同步执行（能出结果，只是会卡一下）
            applyResult(packAndUpload())
        end
        diag_btn = SegButton:new{
            text = _("导出"), width = math.min(ctl_w, Screen:scaleBySize(120)),
            height = seg_h, active = false, callback = exportDiag,
        }
        -- ---------- 前端日志文件（0.6.208：打包/导出 + 清除 合并为一行） ----------
        -- 导出 = 原来的「诊断包（日志+设置）」；清除 = 删除本地 xread_debug.log。
        local log_btn
        local function clearLog()
            local freed = self:clearDebugLog() or 0
            setStatus(T(_("已清除诊断日志，释放 %1 KB"), string.format("%.1f", freed / 1024)))
            paint()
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
        local card = FrameContainer:new{
            bordersize = 1, color = Blitbuffer.COLOR_GRAY_B, radius = 8,
            padding = 0, margin = 0, background = Blitbuffer.COLOR_WHITE,
            width = inner_w,
            VerticalGroup:new{ align = "left", test_row, rowLine(), level_row,
                rowLine(), open_row, rowLine(), diag_row },
        }

        -- 状态行固定高度：文字变了也不会把整张卡片顶得上下跳
        -- 0.6.137：用户要「灰色但别太浅」——0x55 的中深灰 + 加粗，
        -- 既和上面的黑色行标签区分开，又不会像 0xAA 那样在墨水屏上发虚。
        local HINT_FG = Blitbuffer.COLOR_GRAY_5
        -- 状态可能是「完整包路径 + 上传结果」多行；宽度固定，行数由实际文本决定。
        -- 0.6.271（#1）：导出成功后要重开面板才能「让后端日志文件那一行出现」，
        -- 所以上次的结论记在 self 上，重开时还原子原位，不退回「尚未测试」。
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
        local level_box = LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = level_tw:getSize().h }, level_tw,
        }

        body_rows = VerticalGroup:new{ align = "left" }
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(12) }
        body_rows[#body_rows + 1] = card
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(10) }
        body_rows[#body_rows + 1] = status_box
        body_rows[#body_rows + 1] = level_box
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(6) }
        -- 0.6.268（#1）：路径里没有空格，TextBoxWidget 折不了行，长路径直接顶出卡片
        -- 右边被裁掉，就是用户看到的「日志路径显示异常」。这里按「/」切段、按实际字宽
        -- 贪心拼行，标签单独一行，保证每一行都落在卡片宽度内。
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
        -- 0.6.271（#1）：用户要求提示写成「前端日志文件：路径」一行起排，
        -- 不再标签独占一行、路径另起。
        local log_tw = TextBoxWidget:new{
            text = _("前端日志文件：") .. wrapPathText(log_full),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY, width = inner_w,
        }
        body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
        body_rows[#body_rows + 1] = LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = log_tw:getSize().h }, log_tw,
        }
        -- 0.6.270（#1）：后端日志文件单独成块、固定两行高度。原来它拼在状态行里，
        -- 长的 WebDAV 地址把状态区顶高、还顶出面板右边缘。这里按字宽自己折行，
        -- 最多两行，超出加省略号；块高恒定，导出前后面板不跳。
        local function width_of_hint(str)
            return TextWidget:new{ text = str, face = face_hint }:getSize().w
        end
        local function wrapFixedLines(text, max_lines)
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
        -- 0.6.271（#1）：没导出过就完全不显示这一块（不是显示「尚未导出」占两行）。
        -- 导出完成后面板会整体重开一次，那时再按「后端日志文件：URL」出现。
        local backend_url = tostring(self._test_backend_url or "")
        backend_url_shown = backend_url
        if backend_url ~= "" then
            backend_tw = TextBoxWidget:new{
                text = table.concat(wrapFixedLines(
                    _("后端日志文件：") .. backend_url, 2), "\n"),
                face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY, width = inner_w,
            }
            backend_box = LeftContainer:new{
                dimen = Geom:new{ w = inner_w, h = hint_line_h * 2 }, backend_tw,
            }
            body_rows[#body_rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(2) }
            body_rows[#body_rows + 1] = backend_box
        end

        box = MB.card_panel{
            title = _("测试管理"), rows = body_rows,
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
                clear_log_btn = log_btn, clear_log = clearLog,
                -- 状态行控件（验收用：读「测试」/「导出」后的最终文案）
                status = status_tw,
            }
            Autotest.logf("test_manage_open level=%s open_progress=%s",
                tostring(level), tostring(open_current))
            Autotest.flush()
        end
    end

end

return M
