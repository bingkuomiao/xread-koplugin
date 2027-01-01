local Safe = require("xread.core.err").scope("quickpanel")
local Layout = require("xread.uikit.layout")   -- 0.6.232：布局统一实现
-- xread.koplugin/xread/reader/quick_panel.lua（0.8.3 由 quick 层迁入 reader 层）
-- 轻点屏幕中间呼出的浮动面板：圆角白卡 + 两条滑块（章节进度 / 字号）+ 3×4 图标网格。
local UICommon        = require("xread.uikit.ui_common")
local Overlay         = require("xread.uikit.overlay")
local Prims           = require("xread.uikit.ui_primitives")
local Blitbuffer      = require("ffi/blitbuffer")
local Geom            = require("ui/geometry")
local Font            = require("ui/font")
local Device          = require("device")
local GestureRange    = require("ui/gesturerange")
local IconWidget      = require("ui/widget/iconwidget")
local TextWidget      = require("ui/widget/textwidget")
local FrameContainer  = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local VerticalGroup   = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local VerticalSpan    = require("ui/widget/verticalspan")
local InputContainer  = require("ui/widget/container/inputcontainer")
local UIManager       = require("ui/uimanager")
local _               = require("gettext")
local T               = require("ffi/util").template
local UiKit = require("xread.uikit.ui_kit")
local QuickPanel = InputContainer:extend{
    book = nil,
    chapters = nil,
    index = 1,
    cache_hint = "",
    font_size = 23,
    on_catalog = nil,
    on_cache = nil,
    on_stats = nil,
    on_night = nil,
    on_prev_chapter = nil,
    on_next_chapter = nil,
    on_seek_chapter = nil,
    on_reload = nil,
    on_sync = nil,
    on_settings = nil,
    on_shelf = nil,
    on_font = nil,
    on_close = nil,
}
local scaled = UiKit.scaled
local fillRound = UiKit.fill_round
local clamp = require("xread.core.metrics").clamp
-- ---------- 可点击的小图标 / 文字 ----------
local TapBox = Prims.TapBox
local function iconBox(name, size, box_w, box_h, callback)
    local iw = IconWidget:new{ icon = name, width = size, height = size, alpha = true }
    return TapBox:new{
        widget = iw, width = box_w or size, height = box_h or size,
        callback = callback,
    }
end
local function textBox(text, face_size, color, box_w, box_h, callback)
    return TapBox:new{
        widget = TextWidget:new{
            text = text, face = Font:getFace("cfont", face_size), fgcolor = color,
        },
        width = box_w, height = box_h, callback = callback,
    }
end
-- ---------- 轨道滑块（灰色圆角轨道 + 白色圆形滑块） ----------
local SliderTrack = InputContainer:extend{
    width = nil, height = nil, ratio = 0, dark = false, on_seek = nil,
}
function SliderTrack:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end
function SliderTrack:paintTo(bb, x, y)
    self.dimen.x = x
    self.dimen.y = y
    local r = scaled(10)
    local track_h = self.dark and scaled(8) or scaled(6)
    local ty = y + math.floor((self.height - track_h) / 2)
    fillRound(bb, x, ty, self.width, track_h, Blitbuffer.COLOR_GRAY_D, track_h / 2)
    local fill_w = math.floor(self.width * clamp(self.ratio or 0, 0, 1))
    if self.dark and fill_w > 0 then
        fillRound(bb, x, ty, fill_w, track_h, Blitbuffer.COLOR_GRAY_4, track_h / 2)
    end
    local cx = x + math.max(r, math.min(self.width - r, fill_w))
    local cy = y + math.floor((self.height - 2 * r) / 2)
    fillRound(bb, cx - r, cy, 2 * r, 2 * r, Blitbuffer.COLOR_WHITE, r)
    bb:paintBorder(cx - r, cy, 2 * r, 2 * r, 1, Blitbuffer.COLOR_GRAY_6, r)
end
function SliderTrack:setRatio(ratio)
    self.ratio = clamp(ratio or 0, 0, 1)
    -- 只刷滑条自身区域
    UIManager:setDirty(self, "ui")
end
function SliderTrack:onTap(_arg, ges)
    if not self.on_seek or not ges or not ges.pos then return true end
    local x = (ges.pos.x or (self.dimen.x or 0)) - (self.dimen.x or 0)
    self.on_seek(clamp(x / math.max(1, self.width), 0, 1))
    return true
end
-- ---------- 图标网格里的一格 ----------
local GridCell = InputContainer:extend{
    icon = nil, label = nil, hint = nil,
    width = nil, height = nil, callback = nil,
}
function GridCell:init()
    local icon_size = scaled(26)
    local label = TextWidget:new{
        text = self.label or "",
        face = Font:getFace("cfont", scaled(12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        max_width = self.width - scaled(8),
    }
    local hint = TextWidget:new{
        text = self.hint or "",
        face = Font:getFace("cfont", scaled(9)),
        fgcolor = Blitbuffer.COLOR_GRAY_6,
        max_width = self.width - scaled(8),
    }
    self.hint_widget = hint
    local icon_widget
    if self.icon then
        local ok, w = Safe.safe(function()
            return IconWidget:new{ icon = self.icon, width = icon_size, height = icon_size, alpha = true }
        end)
        if ok then icon_widget = w end
    end
    if not icon_widget then
        icon_widget = TextWidget:new{
            text = "·", face = Font:getFace("cfont", icon_size), fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
    end
    self[1] = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = self.width, height = self.height,
        CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = self.height },
            VerticalGroup:new{
                align = "center",
                icon_widget,
                VerticalSpan:new{ width = scaled(5) },
                label,
                hint,
            },
        },
    }
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end
function GridCell:setHint(text)
    self.hint_widget:setText(text or "")
    -- 只刷这一格：原来整屏 setDirty("all") 会让缓存进度每更新一章就全屏闪一次
    UIManager:setDirty(self, "ui")
end
function GridCell:onTap()
    if self.callback then self.callback() end
    return true
end
-- ---------- 面板布局 ----------
function QuickPanel.computeLayout()
    -- 0.6.232：实现在 xread/uikit/layout.lua（Layout.quick），这里只保留入口。
    return Layout.quick()
end
local function buildQuickHeader(panel, L, cur, total)
    local title = TextWidget:new{
        text = (panel.book and panel.book.name) or _("阅读X"),
        face = Font:getFace("tfont", scaled(16)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        max_width = math.floor(L.inner_w * 0.60),
    }
    local counter = TextWidget:new{
        text = T(_("%1 / %2"), tostring(cur), tostring(total)),
        face = Font:getFace("cfont", scaled(12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local close_w = UICommon.closeButtonSize()
    local close_mark = UICommon.closeButtonAtEdge(function() panel:close() end, L.pad)
    return HorizontalGroup:new{
        title,
        HorizontalSpan:new{ width = math.max(scaled(6),
            L.inner_w - close_w - scaled(10) - title:getSize().w - counter:getSize().w) },
        counter,
        HorizontalSpan:new{ width = scaled(10) },
        close_mark,
    }
end
local function buildChapterRow(panel, L, cur, total)
    local chapter_ratio = total > 0 and clamp(cur / total, 0, 1) or 0
    local icon_w = scaled(30)
    local side_gap = scaled(12)
    local track_w = L.inner_w - 2 * icon_w - 2 * side_gap
    local chapter_track = SliderTrack:new{
        width = track_w, height = L.slider_h, ratio = chapter_ratio,
        on_seek = function(ratio)
            if panel.on_seek_chapter then panel.on_seek_chapter(ratio) end
        end,
    }
    panel.chapter_track = chapter_track
    return HorizontalGroup:new{
        align = "center",
        iconBox("chevron.first", scaled(20), icon_w, L.slider_h,
            function() if panel.on_prev_chapter then panel.on_prev_chapter() end end),
        HorizontalSpan:new{ width = side_gap },
        chapter_track,
        HorizontalSpan:new{ width = side_gap },
        iconBox("chevron.last", scaled(20), icon_w, L.slider_h,
            function() if panel.on_next_chapter then panel.on_next_chapter() end end),
    }
end
local function buildFontRow(panel, L)
    local FONT_MIN, FONT_MAX = 12, 48
    local font_ratio = clamp((panel.font_size - FONT_MIN) / (FONT_MAX - FONT_MIN), 0, 1)
    local icon_w = scaled(30)
    local side_gap = scaled(12)
    local track_w = L.inner_w - 2 * icon_w - 2 * side_gap
    local a_badge = FrameContainer:new{
        bordersize = 1, radius = scaled(17),
        color = Blitbuffer.COLOR_GRAY_6,
        background = Blitbuffer.COLOR_WHITE,
        padding = 0, margin = 0,
        width = scaled(34), height = scaled(34),
        CenterContainer:new{
            dimen = Geom:new{ w = scaled(34), h = scaled(34) },
            TextWidget:new{
                text = "A", face = Font:getFace("cfont", scaled(15)),
                fgcolor = Blitbuffer.COLOR_BLACK,
            },
        },
    }
    local font_track = SliderTrack:new{
        width = track_w - scaled(10), height = L.slider_h, ratio = font_ratio, dark = true,
        on_seek = function(ratio)
            local size = math.floor(FONT_MIN + ratio * (FONT_MAX - FONT_MIN) + 0.5)
            panel:applyFontDelta(size - panel.font_size)
        end,
    }
    panel.font_track = font_track
    panel.FONT_MIN, panel.FONT_MAX = FONT_MIN, FONT_MAX
    return HorizontalGroup:new{
        align = "center",
        a_badge,
        HorizontalSpan:new{ width = scaled(6) },
        textBox("−", scaled(20), Blitbuffer.COLOR_BLACK, scaled(22), L.slider_h,
            function() panel:applyFontDelta(-2) end),
        HorizontalSpan:new{ width = scaled(10) },
        font_track,
        textBox("+", scaled(20), Blitbuffer.COLOR_BLACK, scaled(22), L.slider_h,
            function() panel:applyFontDelta(2) end),
    }
end
local function buildActionGrid(panel, L)
    local function cell(icon, label, cb, hint)
        return GridCell:new{
            icon = icon, label = label, hint = hint or "",
            width = L.cell_w, height = L.cell_h, callback = cb,
        }
    end
    local cache_cell
    cache_cell = cell("move.down", _("缓存"), function()
        if panel.on_cache then panel.on_cache() end
    end, panel.cache_hint or "")
    panel.cache_cell = cache_cell
    local function closeThen(cb)
        return function()
            panel:close()
            if cb then cb() end
        end
    end
    return {
        HorizontalGroup:new{
            cell("book.opened", _("目录"), closeThen(panel.on_catalog)),
            cache_cell,
            cell("info", _("阅读记录"), closeThen(panel.on_stats)),
            cell("appbar.contrast", _("夜晚"), function()
                if panel.on_night then panel.on_night() end
            end),
        },
        HorizontalGroup:new{
            cell("chevron.left", _("上一章"), function()
                if panel.on_prev_chapter then panel.on_prev_chapter() end
            end),
            cell("chevron.right", _("下一章"), function()
                if panel.on_next_chapter then panel.on_next_chapter() end
            end),
            cell("cre.render.reload", _("刷新"), closeThen(panel.on_reload)),
            cell("wifi", _("同步进度"), function()
                if panel.on_sync then panel.on_sync() end
            end),
        },
        HorizontalGroup:new{
            cell("appbar.settings", _("设置"), closeThen(panel.on_settings)),
            cell("home", _("书架"), closeThen(panel.on_shelf)),
            cell("appbar.textsize", _("缩小"), function() panel:applyFontDelta(-2) end),
            cell("plus", _("放大"), function() panel:applyFontDelta(2) end),
        },
    }
end
function QuickPanel:init()
    local L = QuickPanel.computeLayout()
    self.layout = L
    self.dimen = Geom:new{ x = 0, y = 0, w = L.screen_w, h = L.screen_h }
    -- 与 modal 同类：声明半透明，避免反复 setDirty("ui") 把背景遮罩越压越黑。
    self.alpha = 0.5
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    local chapters = self.chapters or {}
    local total = #chapters
    local cur = math.max(1, math.min(self.index or 1, math.max(1, total)))
    self.font_size = self.font_size or 23
    local header = buildQuickHeader(self, L, cur, total)
    local row_chapter = buildChapterRow(self, L, cur, total)
    local row_font = buildFontRow(self, L)
    local grid_rows = buildActionGrid(self, L)
    local content = VerticalGroup:new{
        align = "left",
        header,
        VerticalSpan:new{ width = scaled(14) },
        row_chapter,
        VerticalSpan:new{ width = scaled(10) },
        row_font,
        VerticalSpan:new{ width = scaled(18) },
        grid_rows[1],
        VerticalSpan:new{ width = scaled(4) },
        grid_rows[2],
        VerticalSpan:new{ width = scaled(4) },
        grid_rows[3],
    }
    local card = FrameContainer:new{
        bordersize = 1,
        radius = scaled(18),
        color = Blitbuffer.COLOR_GRAY_D,
        background = Blitbuffer.COLOR_WHITE,
        padding = 0, margin = 0,
        width = L.card_w, height = L.card_h,
        VerticalGroup:new{
            align = "left",
            VerticalSpan:new{ width = L.top_pad },
            HorizontalGroup:new{
                HorizontalSpan:new{ width = L.pad },
                content,
            },
            VerticalSpan:new{ width = scaled(14) },
        },
    }
    self._card = card
    self[1] = card
    self._L = L
    -- 0.7.93：同 Modal，直接处理 Gesture，避免 Tap 事件被广播给格子/滑块子控件。
    self.ges_events = {}
end
function QuickPanel:onGesture(ges)
    if ges and ges.ges == "tap" then
        return self:onTap(nil, ges)
    end
    return false
end
-- ---------- 面板行为（重建补回：这批方法在迁移拼接时丢失） ----------
-- 全屏浅色遮罩，让正文“淡出”，圆角卡片浮在指定位置
function QuickPanel:paintTo(bb, x, y)
    local L = self._L
    self.dimen.x = x
    self.dimen.y = y
    -- 半透明压暗：保留弹窗前的正文/书架画面当背景（原整屏灰底会盖掉内容）
    UICommon.dimBackdrop(bb, x, y, L.screen_w, L.screen_h)
    if self._card then
        self._card:paintTo(bb, x + L.left, y + L.top)
    end
end
-- 点卡片外面才收起
function QuickPanel:onTap(_arg, ges)
    local card = self._card
    if card and card.dimen and ges and ges.pos and card.dimen:contains(ges.pos) then
        return true
    end
    self:close()
    return true
end
function QuickPanel:close()
    local cb = self.on_close
    -- 0.6.212：快捷面板也走 Overlay 的统一关闭/真实栈兜底，不再各自 Repaint.close。
    Overlay.close(self, { channel = "quick_panel" })
    if cb then cb() end
end
function QuickPanel:onClose()
    self:close()
    return true
end
function QuickPanel:applyFontDelta(delta)
    if not delta or delta == 0 then return end
    self.font_size = clamp(self.font_size + delta, self.FONT_MIN or 12, self.FONT_MAX or 48)
    if self.font_track then
        self.font_track:setRatio((self.font_size - (self.FONT_MIN or 12)) /
            ((self.FONT_MAX or 48) - (self.FONT_MIN or 12)))
    end
    if self.on_font then self.on_font(delta) end
end
function QuickPanel:setCacheHint(text)
    if not self.cache_cell then return end
    self.cache_cell:setHint(text or "")
end
function QuickPanel.setupToolbarOptions(deps)
    local SHARED, guard, Context, ChapterNo = deps.SHARED, deps.guard, deps.Context, deps.ChapterNo
    local ActivityStatus, Autotest, Night = deps.ActivityStatus, deps.Autotest, deps.Night
    local LocalUtil, MU, WifiInfo, MessageBox = deps.LocalUtil, deps.MU, deps.WifiInfo, deps.MessageBox
local function posLabel(chapters, index, total, is_comic)
    local no, tot = ChapterNo.pos(chapters, index, total)
    return T(is_comic and _("第 %1 / %2 话") or _("第 %1 / %2 章"), tostring(no), tostring(tot))
end
local function buildMiuiToolbarOptions(self, book, chapters, index, font_size)
    local total = #chapters
    local percent = total > 0 and math.floor(index / total * 100 + 0.5) or 0
    local name = book.name or _("未知书籍")
    local function chapterLabel()
        local ch = chapters[index]
        local t = ch and (ch.title or ch.name)
        if t and tostring(t) ~= "" then
            local ok, label = guard(function() return ChapterNo.label(t) end)
            if ok and label and label ~= "" then return tostring(label) end
            return tostring(t)
        end
        return T(_("第 %1 章"), tostring(index))
    end
    local function fontLabel()
        local f = Context.current(self) and Context.current(self).font
        local v = f and f.configurable and tonumber(f.configurable.font_size)
        return tostring(v or font_size)
    end
    local function currentLineSpacing()
        local v
        guard(function()
            local f = Context.current(self) and Context.current(self).font
            v = f and f.configurable and tonumber(f.configurable.line_spacing)
        end)
        return v or 100
    end
    local function spacingLabel()
        local v = currentLineSpacing()
        return tostring(v) .. "%"
    end
    local dev_status = ActivityStatus.device_status()
    local battery_label = dev_status.battery_text or "--%"
    local light = ActivityStatus.frontlight_state()
    local is_local_book = LocalUtil.isLocalBook(book, SHARED and SHARED.session:get("local_reading"))
    local device_actions = {
        { icon = Night.bookNightOn(self) and "sun" or "night",
          label = _("夜晚"), active = Night.bookNightOn(self), callback = function() Night.toggleBookNightMode(self) end },
        { icon = "frontlight-off", icon_on = "frontlight-on", icon_off = "frontlight-off",
          label = _("前光"), active = light ~= nil and light.on == true, enabled = light ~= nil,
          callback = function()
              local on = ActivityStatus.frontlight_toggle()
              if Autotest.enabled() then Autotest.logf("toolbar_frontlight on=%s", tostring(on)) end
          end },
        { icon = "refresh", label = _("刷新"),
          callback = function() SHARED.services.reading_ops.refreshCurrentChapter(self) end },
    }
    device_actions[#device_actions + 1] = {
        icon = "sync", label = _("书源"), enabled = not is_local_book,
        callback = function()
            if not is_local_book then SHARED.services.reading_ops.switchBookSource(self) end
        end,
    }
    device_actions[#device_actions + 1] = {
        icon = "settings", label = _("设置"), direct = true, callback = function() SHARED.services.book_settings.showPanel(self) end,
    }
    local nickname = tostring(SHARED.services.settings_log.getSetting(self, "nickname", "") or "")
    if nickname == "" then nickname = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "") end
    if nickname == "" then nickname = _("书友") end
    nickname = MU.nickname_header_text(nickname)
    if nickname == "" then nickname = _("书友") end
    local health_text = ActivityStatus.statusText(self._health_ok)
    if Autotest.enabled() then
        Autotest.logf("title_probe toolbar=%s", tostring(chapterLabel()))
    end
    local function go_home()
        SHARED.services.reader_close.closeBookToHome(self, true)
    end
    local remove_disabled = false
    guard(function()
        local co = SHARED.services.cache_ops
        if not co then return end
        if type(co.isBookDeleted) == "function" and co.isBookDeleted(self, book) then remove_disabled = true end
        if type(co.isBookRemoving) == "function" and co.isBookRemoving(self, book) then remove_disabled = true end
    end)
    local opts = {
        header = {
            home_label = _("首页"),
            nickname_label = nickname,
            title = name,
            time_label = os.date("%H:%M"),
            battery_label = battery_label,
            chapter_label = chapterLabel(),
            location_label = posLabel(chapters, index, total, SHARED.session:get("is_comic")),
            progress_label = tostring(percent) .. "%",
            wifi_callback = function() end,
            sync_label = health_text,
            sync_callback = function() SHARED.services.reading_ops.syncProgress(self) end,
            home_callback = go_home,
            more_callback = function() SHARED.services.menu_entries.showMorePanel(self) end,
            book_callback = nil,
            chapter_callback = nil,
            progress_callback = nil,
        },
        actions = {
            { icon = "toc", label = _("目录"), direct = true, callback = function() SHARED.services.catalog.showReaderCatalog(self) end },
            { icon = "cache", label = _("缓存"), value = SHARED.services.bg_cache.cacheHintText(self, book, chapters, index),
                callback = function()
                    if is_local_book then
                        SHARED.services.feedback.showInfo(self, _("本地书籍已保存在服务器，无需重复缓存"))
                        return
                    end
                    local count = SHARED.services.cache_admin.cacheDepthCount(self)
                    if count == nil then
                        MessageBox.show{
                            msg = _("请设置服务器预缓存章节数"),
                            note = _("到首页「设置」里选择缓存深度后再试。"),
                            sticky = true,
                            dismissable = false,
                            buttons = { { text = _("知道了") } },
                        }
                        return
                    end
                    local msg, note
                    if count == 0 then
                        msg = T(_("让服务器缓存「%1」的全部章节？"), book.name or "")
                    else
                        msg = T(_("让服务器缓存「%1」的 %2 章？"),
                            book.name or "", tostring(count))
                    end
                    note = _("缓存后阅读秒开，失败会提示。")
                    if Autotest.enabled() then
                        Autotest.log("cache_confirm ok=缓存")
                    end
                    MessageBox.confirm{
                        title = _("缓存书籍"),
                        msg = msg,
                        note = note,
                        ok_text = _("缓存"),
                        callback = function(ok)
                            if ok then SHARED.services.cache_ops.doCacheBook(self, book, count) end
                        end,
                    }
                end,
                hold_callback = function() SHARED.services.cache_ops.chooseBookToCache(self) end },
            { icon = "download", label = _("下载"), callback = function() SHARED.services.cache_ops.downloadBookToDevice(self, book) end },
            { icon = "trash", label = _("删除"), enabled = not remove_disabled, callback = function() SHARED.services.cache_ops.removeBookFlow(self, book) end },
            { icon = "library", label = _("书架"), callback = function() SHARED.services.reader_close.closeBookToShelf(self) end },
        },
        typeset = {
            font = {
                label = _("字号"), value = fontLabel(), direct = true,
                callback = function() SHARED.services.book_settings.showPanel(self) end,
                on_decrease = function() SHARED.services.reading_ops.changeFontSize(self, -1); return fontLabel() end,
                on_increase = function() SHARED.services.reading_ops.changeFontSize(self, 1); return fontLabel() end,
            },
            spacing = {
                label = _("行距"), value = spacingLabel(), direct = true,
                callback = function() SHARED.services.book_settings.showPanel(self) end,
                on_decrease = function() SHARED.services.reading_ops.changeLineSpacing(self, -10); return spacingLabel() end,
                on_increase = function() SHARED.services.reading_ops.changeLineSpacing(self, 10); return spacingLabel() end,
            },
        },
        device_actions = device_actions,
    }
    return opts
end
    return buildMiuiToolbarOptions
end
return QuickPanel
