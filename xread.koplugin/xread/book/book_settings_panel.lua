-- xread.koplugin/xread/book/book_settings_panel.lua
-- 阅读设置面板（0.6.209 从 feature_book_settings.lua 拆出；外壳/几何/分段选择
-- 复用 xread/ui/menu_builder.lua，避免与「设置」「缓存管理」重复同一套装配）。
local Safe = require("xread.core.err").scope("booksettingspanel")
local Context = require("xread.core.context")
local SHARED = require("xread.core.shared")
local LocalUtil = require("xread.core.local_util")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local MenuBuilder = require("xread.ui.menu_builder")
local Repaint = require("xread.xreadui.repaint")

local M = {}

function M.show(self)
        -- 防重叠：已有面板开着先关掉（改任意一项都会重建面板回显）
        if self._book_settings_dialog then
            Safe.safe(function() UIManager:close(self._book_settings_dialog) end)
            self._book_settings_dialog = nil
        end
        local L = MenuBuilder.layout()
        local sh = L.sh
        local pad = L.pad
        local inner_w, hpad = L.inner_w, L.hpad
        local content_w, row_h = L.content_w, L.row_h
        local face_title, face_group = L.face_title, L.face_group
        local face_row, face_value, face_hint = L.face_row, L.face_value, L.face_hint
        local dialog  -- forward
        local zh_pending = false

        local function refreshDialog()
            if dialog then Repaint.close(dialog, "ui") end
            Repaint.setDirty("all", "ui")
            self:showBookSettingsPanel()
        end

        local function closePanel()
            Repaint.close(dialog)
            if zh_pending then
                zh_pending = false
                UIManager:nextTick(function()
                    Safe.safe(function() self:rewriteZhConvertNow() end)
                end)
            end
        end

        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_ratio = 0.46,
            faces = { group = face_group, row = face_row, value = face_value },
            title = { color = Blitbuffer.COLOR_GRAY_6,
                gap_top = Screen:scaleBySize(16), gap_bottom = Screen:scaleBySize(7) },
            value = { color = Blitbuffer.COLOR_GRAY_6 },
        }
        local ctl_w = MB.ctl_w
        local groupTitle, card = MB.group_title, MB.card
        local ctlRow, row = MB.ctl_row, MB.row

        local function pickFromList(title, items)
            local entries = {}
            for _i, it in ipairs(items) do
                entries[#entries + 1] = {
                    label = (it.current and "● " or "○ ") .. tostring(it.label),
                    callback = function()
                        it.on_pick()
                        Repaint.setDirty("all", "ui")
                        self:showBookSettingsPanel()   -- 重建面板回显新值
                    end,
                }
            end
            self:showMoreListPanel(title, entries, { hint = _("点击选择；点空白处返回。") })
        end
        -- 三段选择（简繁这种三态）：选中态可原地刷新，不重建面板。
        local function segmented(options, current, on_pick)
            return MenuBuilder.segmented{
                options = options, current = current, on_pick = on_pick,
                ctl_w = ctl_w, row_h = row_h,
                target = function() return dialog or "all" end,
            }
        end

        -- ---------- 页面管理 ----------
        local function toggleRow(label, on, on_tap)
            return row(label, on and _("开") or _("关"), function()
                on_tap()
                refreshDialog()
            end, { value_bold = true })
        end
        local indent_row = toggleRow(_("段落缩进"), self:paraIndentEnabled(), function()
            self:saveSetting("para_indent", self:paraIndentEnabled() and "0" or "1")
            Safe.safe(function() self:applyParaIndent() end)
        end)
        local footer_row = toggleRow(_("页尾页码"), tostring(self:getSetting("reader_footer", "1")) ~= "0", function()
            local on = tostring(self:getSetting("reader_footer", "1")) ~= "0"
            self:saveSetting("reader_footer", on and "0" or "1")
            Safe.safe(function() self:_applyReaderFooter() end)
        end)

        -- ---------- 字体管理 ----------
        local function currentFontFace()
            local v = nil
            Safe.safe(function() v = Context.current(self) and Context.current(self).font and Context.current(self).font.font_face end)
            return tostring(v or "")
        end

        local function currentFontSize()
            local v = nil
            Safe.safe(function()
                local f = Context.current(self) and Context.current(self).font
                v = f and f.configurable and tonumber(f.configurable.font_size)
            end)
            -- 0.6.139：兜底值改用插件持有的偏号（默认 20），不再是写死的 22
            return tostring(v or self:fontSizePref())
        end
        local font_face_row = row(_("字体"),
            currentFontFace() ~= "" and currentFontFace() or _("系统默认"),
            function()
                local items = {}
                local ok_f, faces = Safe.safe(function()
                    -- engineInit 返回 cre 库本体；字体列表是库级函数，必须点号调用
                    local cre = require("document/credocument"):engineInit()
                    return cre and cre.getFontFaces()
                end)
                local cur = currentFontFace()
                if ok_f and type(faces) == "table" then
                    for _i, f in ipairs(faces) do
                        items[#items + 1] = {
                            label = tostring(f),
                            current = tostring(f) == cur,
                            on_pick = function()
                                Safe.safe(function()
                                    local fo = Context.current(self) and Context.current(self).font
                                    if fo then
                                        fo.font_face = tostring(f)
                                        Context.current(self).document:setFontFace(tostring(f))
                                        local Event = require("ui/event")
                                        Context.current(self):handleEvent(Event:new("UpdatePos"))
                                    end
                                end)
                            end,
                        }
                    end
                end
                if #items == 0 then
                    items[#items + 1] = { label = _("无法获取字体列表"), on_pick = function() end }
                end
                pickFromList(_("字体"), items)
            end, { arrow = true })
        local font_size_row = row(_("字号"), currentFontSize() .. "px", function()
            local items = {}
            local cur = tonumber(currentFontSize()) or self:fontSizePref()
            for _i, s in ipairs({16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38}) do
                items[#items + 1] = {
                    label = tostring(s),
                    current = s == cur,
                    on_pick = function()
                        Safe.safe(function()
                            local fo = Context.current(self) and Context.current(self).font
                            if fo then
                                fo.configurable.font_size = s
                                Context.current(self).document:setFontSize(Screen:scaleBySize(s))
                                -- 0.6.139：记进插件设置，新章节打开时按这个号数对齐
                                -- （每章是独立 html，只改当前文档的话翻回老章会变回去）
                                self:rememberFontSize(s)
                                local Event = require("ui/event")
                                Context.current(self):handleEvent(Event:new("UpdatePos"))
                            end
                        end)
                    end,
                }
            end
            pickFromList(_("字号"), items)
        end, { arrow = true })
        local bold_row = toggleRow(_("字体加粗"), self:fontBoldEnabled(), function()
            local on = self:fontBoldEnabled()
            self:saveSetting("font_bold", on and "0" or "1")
            Safe.safe(function() self:applyFontBold(true) end)
        end)
        local ZH_OPTIONS = {
            { key = "none", label = _("原文") },
            { key = "s", label = _("简体") },
            { key = "t", label = _("繁体") },
        }
        local zh_row = ctlRow(_("简繁转换"), segmented(ZH_OPTIONS, self:zhMode(), function(key, setActive)
            -- 0.6.153：只存设置 + 原地刷新选中态，面板不关；
            -- 正文本章的重拼与热重载改到关面板时做（见 closePanel 的 zh_pending）
            if key == self:zhMode() then return end
            self:saveZhConvertSetting(key)
            zh_pending = true
            if setActive then setActive(key) end
        end))

        -- ---------- 漫画误判的逃生门（0.6.148 / D2） ---------- 判定已经收紧成「图片占主体才判漫画」，但历史标记是永久落盘的：
        -- 被误判成漫画的小说，正文永远不显示。这里给一行「按小说打开」， 清掉标记后重开本书即走文本通道。
        local comic_rows = {}
        do
            local is_comic = false
            Safe.safe(function()
                is_comic = LocalUtil.isComic(SHARED.book)
            end)
            if is_comic then
                comic_rows[1] = row(_("按小说打开"), _("清除漫画标记"), function()
                    Safe.safe(function() self:clearComicMark(SHARED.book) end)
                    closePanel()
                    self:showInfo(_("已清除漫画标记，重新打开本书即按小说显示"))
                end, { arrow = true })
            end
        end

        -- ---------- 同步管理：两个开关，可以同时开 ---------- 翻页管理已从这里移出（与首页齿轮「设置 → 翻页管理」重复，同一功能两处入口）。
        -- 标签写全「做什么」，下面不再挂两行解释小字：解释只会把面板撑长。
        local enter_sync_row = toggleRow(_("进入拉取进度"), self:syncOnOpenEnabled(), function()
            self:saveSetting("sync_on_open", self:syncOnOpenEnabled() and "0" or "1")
        end)
        local exit_sync_row = toggleRow(_("退出上传进度"), self:syncOnExitEnabled(), function()
            self:saveSetting("sync_on_exit", self:syncOnExitEnabled() and "0" or "1")
        end)

        -- ---------- 打开管理（0.6.136 已搬到「测试管理」弹窗） ---------- 开书进度条落点属于「诊断/试验性」开关，和日志级别放在一起更顺手，
        -- 正文设置里只保留页面 / 字体 / 同步三组，不再单开一组。
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = groupTitle(_("页面管理"))
        rows[#rows + 1] = card({ indent_row, footer_row })
        rows[#rows + 1] = groupTitle(_("字体管理"))
        rows[#rows + 1] = card({ font_face_row, font_size_row, bold_row, zh_row })
        if #comic_rows > 0 then
            rows[#rows + 1] = groupTitle(_("书籍类型"))
            rows[#rows + 1] = card(comic_rows)
        end
        rows[#rows + 1] = groupTitle(_("同步管理"))
        rows[#rows + 1] = card({ enter_sync_row, exit_sync_row })
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(14) }
        rows[#rows + 1] = TextWidget:new{
            text = _("改动即时生效并自动保存；点空白处或右上角 ✕ 关闭。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            max_width = inner_w,
        }
        dialog = MenuBuilder.show_panel{
            title = _("设置"), rows = rows,
            inner_w = inner_w, pad = pad, sh = sh, face_title = face_title,
            on_close = closePanel,
        }
        self._book_settings_dialog = dialog
end

function M.setup(env)
    local XRead = env.XRead
    function XRead:showBookSettingsPanel()
        return M.show(self)
    end
end

return M
