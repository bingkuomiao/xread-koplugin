-- xread.koplugin/xread/panels/book_settings_panel.lua
local Safe = require("xread.core.err").scope("booksettingspanel")
local Context = require("xread.core.context")
local SHARED = require("xread.core.shared")
local LocalUtil = require("xread.core.local_util")
local UIManager = require("ui/uimanager")
local Font = require("ui/font")
local _ = require("gettext")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local MenuBuilder = require("xread.panels.menu_builder")
local Repaint = require("xread.uikit.repaint")
local M = {}
local function prefStr(p, key, default) return tostring(SHARED.services.settings_log.getSetting(p, key, default) or default) end
local function paraIndentOn(p) return prefStr(p, "para_indent", "1") ~= "0" end
local function fontBoldOn(p) return prefStr(p, "font_bold", "0") == "1" end
local function syncExitOn(p) return prefStr(p, "sync_on_exit", "0") == "1" end
local function zhMode(p) local v = prefStr(p, "zh_convert", "none"); return (v == "s" or v == "t") and v or "none" end
local function setZhMode(p, key) local v = (key == "s" or key == "t") and key or "none"; SHARED.services.settings_log.saveSetting(p, "zh_convert", v); SHARED.runtime:set("zh_mode", v)end
function M.show(self)
        if self._book_settings_dialog then
            Safe.safe(function() UIManager:close(self._book_settings_dialog) end)
            self._book_settings_dialog = nil
        end
        local L = MenuBuilder.layout{ edge = true }
        local sh, pad = L.sh, L.pad
        local inner_w, hpad = L.inner_w, L.hpad
        local content_w, row_h = L.content_w, L.row_h
        local face_title, face_group = L.face_title, L.face_group
        local face_row, face_value, face_hint = L.face_row, L.face_value, L.face_hint
        local face_desc = Font:getFace("cfont", 15)
        local dialog  -- forward
        local zh_pending = false
        local function repaintDialog()
            Repaint.setDirty(dialog or "all", Repaint.panel_mode())
        end
        local function closePanel()
            Repaint.close(dialog)
            if zh_pending then
                zh_pending = false
                SHARED.services.lifecycle.next_tick(function() Safe.safe(function() SHARED.services.book_settings.rewriteZhConvertNow(self) end) end, SHARED.services.lifecycle.app())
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
            SHARED.services.menu_entries.showMoreListPanel(self, title, entries, { hint = _("点击选择；点右上角 ✕ 或弹窗外区域返回。") })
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
        local indent_row = toggleRow(_("段落缩进"), paraIndentOn(self), function()
            SHARED.services.settings_log.saveSetting(self, "para_indent", paraIndentOn(self) and "0" or "1")
            Safe.safe(function() SHARED.services.book_settings.applyParaIndent(self) end); return paraIndentOn(self)
        end)
        local footer_row = toggleRow(_("页尾页码"), tostring(SHARED.services.settings_log.getSetting(self, "reader_footer", "1")) ~= "0", function()
            local on = tostring(SHARED.services.settings_log.getSetting(self, "reader_footer", "1")) ~= "0"
            SHARED.services.settings_log.saveSetting(self, "reader_footer", on and "0" or "1"); Safe.safe(function() SHARED.services.reader_footer._applyReaderFooter(self) end); return not on
        end)
        local function catalogSwipeMode()
            return tostring(SHARED.services.settings_log.getSetting(self, "catalog_swipe", "up_prev") or "up_prev") == "down_prev"
                and "down_prev" or "up_prev"
        end
        local catalog_swipe_rows
        local function refreshCatalogSwipeRows()
            if not catalog_swipe_rows then return end
            local up = catalogSwipeMode() == "up_prev"
            catalog_swipe_rows[1]:setLabel((up and "● " or "○ ") .. _("上滑翻页"))
            catalog_swipe_rows[1]:setSelected(up)
            catalog_swipe_rows[2]:setLabel((not up and "● " or "○ ") .. _("下滑翻页"))
            catalog_swipe_rows[2]:setSelected(not up)
        end
        local function pickCatalogSwipe(mode)
            return function()
                if catalogSwipeMode() == mode then return end
                SHARED.services.settings_log.saveSetting(self, "catalog_swipe", mode)
                refreshCatalogSwipeRows()
                repaintDialog()
            end
        end
        local catalog_swipe_up = catalogSwipeMode() == "up_prev"
        local catalog_swipe_up_row = row(
            (catalog_swipe_up and "● " or "○ ") .. _("上滑翻页"), _("上滑上一页，下滑下一页"),
            pickCatalogSwipe("up_prev"), { value_face = face_desc, selected = catalog_swipe_up })
        local catalog_swipe_down_row = row(
            (not catalog_swipe_up and "● " or "○ ") .. _("下滑翻页"), _("下滑上一页，上滑下一页"),
            pickCatalogSwipe("down_prev"), { value_face = face_desc, selected = not catalog_swipe_up })
        catalog_swipe_rows = { catalog_swipe_up_row, catalog_swipe_down_row }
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
            return tostring(v or SHARED.services.font.fontSizePref(self))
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
            local cur = tonumber(currentFontSize()) or SHARED.services.font.fontSizePref(self)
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
                                SHARED.services.font.rememberFontSize(self, s)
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
        local bold_row = toggleRow(_("字体加粗"), fontBoldOn(self), function()
            local on = fontBoldOn(self)
            SHARED.services.settings_log.saveSetting(self, "font_bold", on and "0" or "1")
            Safe.safe(function() SHARED.services.book_settings.applyFontBold(self, true) end)
            return not on
        end)
        local ZH_OPTIONS = {
            { key = "none", label = _("原文") },
            { key = "s", label = _("简体") },
            { key = "t", label = _("繁体") },
        }
        local zh_row = ctlRow(_("简繁转换"), segmented(ZH_OPTIONS, zhMode(self), function(key, setActive)
            if key == zhMode(self) then return end
            setZhMode(self, key)
            zh_pending = true
            if setActive then setActive(key) end
        end))
        local comic_rows = {}
        do
            local is_comic = false
            Safe.safe(function()
                is_comic = LocalUtil.isComic(SHARED.session:get("book"))
            end)
            if is_comic then
                comic_rows[1] = row(_("按小说打开"), _("清除漫画标记"), function()
                    Safe.safe(function() SHARED.services.bg_cache.clearComicMark(self, SHARED.session:get("book")) end)
                    closePanel()
                    SHARED.services.feedback.showInfo(self, _("已清除漫画标记，重新打开本书即按小说显示"))
                end, { arrow = true })
            end
        end
        local enter_sync_row = toggleRow(_("进入拉取进度"), SHARED.services.book_settings.syncOnOpenEnabled(self), function()
            local on = SHARED.services.book_settings.syncOnOpenEnabled(self)
            SHARED.services.settings_log.saveSetting(self, "sync_on_open", on and "0" or "1")
            return not on
        end)
        local exit_sync_row = toggleRow(_("退出上传进度"), syncExitOn(self), function()
            local on = syncExitOn(self)
            SHARED.services.settings_log.saveSetting(self, "sync_on_exit", on and "0" or "1")
            return not on
        end)
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = groupTitle(_("页面管理"))
        rows[#rows + 1] = card({ indent_row, footer_row })
        rows[#rows + 1] = groupTitle(_("目录管理"))
        rows[#rows + 1] = card(catalog_swipe_rows)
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
        dialog = MB.card_panel{
            title = _("设置"), rows = rows,
            inner_w = inner_w, pad = pad, sh = sh, W = L.W, face_title = face_title,
            on_close = closePanel, edge = true, gap_top = pad, gap_bottom = 0,
        }
        self._book_settings_dialog = dialog
end
function M.setup(env)
    local SHARED = env.SHARED
    function SHARED.services.book_settings.showPanel(self)
        return M.show(self)
    end
end
return M
