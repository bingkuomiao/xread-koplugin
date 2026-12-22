-- xread.koplugin/xread/panels/book_settings_panel.lua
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
local MenuBuilder = require("xread.panels.menu_builder")
local Repaint = require("xread.uikit.repaint")
local M = {}
function M.show(self)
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
        local function repaintDialog()
            Repaint.setDirty(dialog or "all", Repaint.panel_mode())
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
            title = { color = Blitbuffer.COLOR_BLACK,
                gap_top = Screen:scaleBySize(16), gap_bottom = Screen:scaleBySize(7) },
            value = { color = Blitbuffer.COLOR_BLACK },
        }
        local ctl_w = MB.ctl_w
        local groupTitle, card = MB.group_title, MB.card
        local ctlRow, row = MB.ctl_row, MB.row
        local function pickFromList(title, items, on_done)
            local entries = {}
            for _i, it in ipairs(items) do
                entries[#entries + 1] = {
                    label = (it.current and "● " or "○ ") .. tostring(it.label),
                    callback = function()
                        it.on_pick()
                        if on_done then on_done() end
                        repaintDialog()
                    end,
                }
            end
            self:showMoreListPanel(title, entries, { hint = _("点击选择；点右上角 ✕ 或弹窗外区域返回。") })
        end
        local function segmented(options, current, on_pick)
            return MenuBuilder.segmented{
                options = options, current = current, on_pick = on_pick,
                ctl_w = ctl_w, row_h = row_h,
                target = function() return dialog or "all" end,
            }
        end
        local function toggleRow(label, on, on_tap)
            local r
            r = row(label, on and _("开") or _("关"), function()
                local now = on_tap()
                r:setValue(now and _("开") or _("关"))
                repaintDialog()
            end, { value_bold = true })
            return r
        end
        local indent_row = toggleRow(_("段落缩进"), self:paraIndentEnabled(), function()
            self:saveSetting("para_indent", self:paraIndentEnabled() and "0" or "1")
            Safe.safe(function() self:applyParaIndent() end)
            return self:paraIndentEnabled()
        end)
        local footer_row = toggleRow(_("页尾页码"), tostring(self:getSetting("reader_footer", "1")) ~= "0", function()
            local on = tostring(self:getSetting("reader_footer", "1")) ~= "0"
            self:saveSetting("reader_footer", on and "0" or "1")
            Safe.safe(function() self:_applyReaderFooter() end)
            return not on
        end)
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
            return tostring(v or self:fontSizePref())
        end
        local font_face_row, font_size_row
        font_face_row = row(_("字体"),
            currentFontFace() ~= "" and currentFontFace() or _("系统默认"),
            function()
                local items = {}
                local ok_f, faces = Safe.safe(function()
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
                pickFromList(_("字体"), items, function()
                    local face = currentFontFace()
                    font_face_row:setValue(face ~= "" and face or _("系统默认"))
                end)
            end, { arrow = true })
        font_size_row = row(_("字号"), currentFontSize() .. "px", function()
            local items = {}
            local cur = tonumber(currentFontSize()) or self:fontSizePref()
            for _i, s in ipairs({16, 18, 20, 22, 23, 24, 26, 28, 30, 32, 34, 36, 38}) do
                items[#items + 1] = {
                    label = tostring(s),
                    current = s == cur,
                    on_pick = function()
                        Safe.safe(function()
                            local fo = Context.current(self) and Context.current(self).font
                            if fo then
                                fo.configurable.font_size = s
                                Context.current(self).document:setFontSize(Screen:scaleBySize(s))
                                self:rememberFontSize(s)
                                local Event = require("ui/event")
                                Context.current(self):handleEvent(Event:new("UpdatePos"))
                            end
                        end)
                    end,
                }
            end
            pickFromList(_("字号"), items, function()
                font_size_row:setValue(currentFontSize() .. "px")
            end)
        end, { arrow = true })
        local bold_row = toggleRow(_("字体加粗"), self:fontBoldEnabled(), function()
            local on = self:fontBoldEnabled()
            self:saveSetting("font_bold", on and "0" or "1")
            Safe.safe(function() self:applyFontBold(true) end)
            return not on
        end)
        local ZH_OPTIONS = {
            { key = "none", label = _("原文") },
            { key = "s", label = _("简体") },
            { key = "t", label = _("繁体") },
        }
        local zh_row = ctlRow(_("简繁转换"), segmented(ZH_OPTIONS, self:zhMode(), function(key, setActive)
            if key == self:zhMode() then return end
            self:saveZhConvertSetting(key)
            zh_pending = true
            if setActive then setActive(key) end
        end))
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
        local enter_sync_row = toggleRow(_("进入拉取进度"), self:syncOnOpenEnabled(), function()
            local on = self:syncOnOpenEnabled()
            self:saveSetting("sync_on_open", on and "0" or "1")
            return not on
        end)
        local exit_sync_row = toggleRow(_("退出上传进度"), self:syncOnExitEnabled(), function()
            local on = self:syncOnExitEnabled()
            self:saveSetting("sync_on_exit", on and "0" or "1")
            return not on
        end)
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
            text = _("改动即时生效并自动保存；点右上角 ✕ 或弹窗外区域关闭。"),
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
