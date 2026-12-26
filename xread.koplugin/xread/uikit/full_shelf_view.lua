local Safe = require("xread.core.err").scope("fullshelfview")
local Autotest = require("xread.core.autotest")
local Blitbuffer = require("ffi/blitbuffer")
local _ = require("gettext")
local T = require("ffi/util").template
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local UiScale = require("xread.uikit.ui_scale")
local Tokens = require("xread.uikit.tokens")
local U = require("xread.uikit.util")
local Ui = require("xread.uikit.ui_components")
local Prims = require("xread.uikit.ui_primitives")
local Pager = require("xread.uikit.pager")
local Repaint = require("xread.uikit.repaint")
local Perf = require("xread.core.perf")
local Layout = require("xread.uikit.layout")
local Screen = Device.screen
local OffsetContainer = Prims.OffsetContainer
local fixed_frame = Prims.frame
local function tappable(width, height, child, callback, hold_callback)
    return Prims.tappable(width, height, child, callback, hold_callback)
end
local function image_widget(path, width, height)
    return Prims.cover(path, width, height, { ink_boost = .08, perf = "shelf_card_image" })
end
local function placeholder(width, height, title, author, top_inset)
    title = U.trim(tostring(title or "未命名"))
    author = U.trim(tostring(author or ""))
    if title == "" then title = "未命名" end
    local pad = UiScale.dp(3, 2, 5)
    local reserve = math.max(0, tonumber(top_inset) or 0)
    local content_w = math.max(1, width - pad * 2)
    local content_h = math.max(1, height - pad * 2 - reserve)
    local title_h = math.max(1, math.floor(content_h * (author ~= "" and .60 or .80)))
    local body = VerticalGroup:new{align = "center"}
    if reserve > 0 then
        body[#body + 1] = VerticalSpan:new{width = reserve}
    end
    body[#body + 1] = Ui.text(U.utf8_truncate(title, 24, "…"),
        math.max(1, content_w - UiScale.dp(4, 3, 7)), title_h, Tokens.tf("list.title"),
        { bold = true })
    if author ~= "" then
        body[#body + 1] = Ui.text(U.utf8_truncate(author, 18, "…"),
            math.max(1, content_w - UiScale.dp(4, 3, 7)), math.max(1, content_h - title_h),
            Tokens.tf("list.author"), { fgcolor = Blitbuffer.COLOR_GRAY_6 })
    end
    return fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = Tokens.rd("md", 5, 13),
        padding = pad, background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_GRAY,
    }, body)
end
local function outlined_badge(text, width, height)
    local layer = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    local radius = math.max(2, UiScale.dp(2, 2, 3))
    local offsets = {
        {-radius,0},{radius,0},{0,-radius},{0,radius},
        {-radius,-radius},{-radius,radius},{radius,-radius},{radius,radius},
    }
    for _, off in ipairs(offsets) do
        layer[#layer + 1] = OffsetContainer:new{x_off = off[1], y_off = off[2],
            CenterContainer:new{dimen = Geom:new{w = width, h = height}, TextWidget:new{
                text = text, face = Tokens.tf("list.badge"), bold = true, fgcolor = Blitbuffer.COLOR_WHITE,
            }}}
    end
    layer[#layer + 1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, TextWidget:new{
        text = text, face = Tokens.tf("list.badge"), bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }}
    return layer
end
local function book_card(book, width, height, on_select, on_hold, opts)
    local perf_t0 = Perf.now_ms()
    local plain = opts and opts.plain_covers == true
    local title_h = UiScale.dp(31, 27, 44)
    local gap = UiScale.dp(3, 2, 5)
    local cover_h = math.max(UiScale.dp(116, 98, 190), height - title_h - gap)
    local cover_w = math.max(UiScale.dp(76, 65, 126), math.min(math.floor(width * .92), math.floor(cover_h * .715)))
    local badge_h = UiScale.dp(18, 16, 25)
    local badge_inset = UiScale.dp(3, 2, 5)
    local status = U.trim(tostring(book.status_text or book.download_status or ""))
    local downloaded = book.generated == true or book.downloaded == true
        or tostring(book.shelf_section or "") == "generated"
        or status == "已生成" or status == "已下载"
        or (book.file and tostring(book.file) ~= "" and U.file_exists(tostring(book.file)))
    local badge_reserve = (not plain and downloaded) and (badge_h + badge_inset * 2) or 0
    local cover = image_widget(book.cover_path, cover_w, cover_h, plain)
        or placeholder(cover_w, cover_h, book.title, book.author, badge_reserve)
    local layer = OverlapGroup:new{dimen = Geom:new{w = cover_w, h = cover_h}, allow_mirroring = false}
    layer[#layer + 1] = cover
    if downloaded and not plain then
        local badge = UiScale.dp(20, 18, 28)
        layer[#layer + 1] = OffsetContainer:new{x_off = badge_inset, y_off = badge_inset, outlined_badge("✓", badge, badge)}
    end
    local body = VerticalGroup:new{
        align = "center",
        layer,
        VerticalSpan:new{width = gap},
        Ui.text(tostring(book.title or "未命名"), width, title_h,
            Tokens.tf("grid.cover_title"), { bold = true }),
    }
    local card = tappable(width, height, body,
        function(anchor) if on_select then on_select(book, anchor) end end,
        on_hold and function(anchor) on_hold(book, anchor) end or nil)
    Perf.add("shelf_card", Perf.now_ms() - perf_t0, string.format("cover=%d downloaded=%d",
        book.cover_path and 1 or 0, downloaded and 1 or 0))
    return card
end
local view_seq = 0
local GridShelfWidget = InputContainer:extend{    name = "xread_full_shelf",
    _xread_owned = true,
    _xread_transient = true,
    covers_fullscreen = true,
    stop_events_propagation = true,   -- 空白点击不落到下层 FileManager，防止误开 KOReader 菜单
    opts = nil,
    page = 1,
    pages = 1,
    perpage = 16,
    _closed = false,
    _miu_closed = false,
    _lifecycle_scope = nil,
}
function GridShelfWidget:_close()
    if self._closed then return true end
    self._closed = true
    Repaint.close(self)   -- 0.6.132：关闭全屏书架必须排整屏 full
    return true
end
function GridShelfWidget:_back()
    if self.opts and type(self.opts.on_back) == "function" then
        Safe.safe(self.opts.on_back, self)
        return true
    end
    return self:_close()
end
function GridShelfWidget:_free_layer(layer)
    if layer and layer ~= self[1] and type(layer.free) == "function" then
        Safe.safe(layer.free, layer)
    end
end
function GridShelfWidget:_page_cache_limit() return Prims.is_low_memory() and 1 or 3 end
function GridShelfWidget:_clear_page_cache()
    local cache = type(self._page_cache) == "table" and self._page_cache or {}
    self._page_cache = {}
    for _, entry in pairs(cache) do self:_free_layer(entry and entry.layer) end
end
function GridShelfWidget:_cache_page(page, layer, cards)
    page = tonumber(page)
    if not page or not layer or layer == self[1] then return end
    local cache = type(self._page_cache) == "table" and self._page_cache or {}
    self._page_cache = cache
    self._page_clock = (tonumber(self._page_clock) or 0) + 1
    if cache[page] then self:_free_layer(cache[page].layer) end
    cache[page] = { page = page, layer = layer, cards = cards, used = self._page_clock }
    local count, victim = 0, nil
    for _, entry in pairs(cache) do
        count = count + 1
        if not victim or entry.used < victim.used then victim = entry end
    end
    if count > self:_page_cache_limit() and victim then
        cache[victim.page] = nil
        self:_free_layer(victim.layer)
    end
end
function GridShelfWidget:_change_page(delta)
    local next_page = math.max(1, math.min(self.pages, self.page + (tonumber(delta) or 0)))
    if next_page == self.page then return true end
    Perf.begin("shelf_page_flip")
    local old_page = self.page
    local cached = type(self._page_cache) == "table" and self._page_cache[next_page] or nil
    if cached then
        self._page_cache[next_page] = nil
        self._page_clock = (tonumber(self._page_clock) or 0) + 1
        cached.used = self._page_clock
        local previous, old_cards = self[1], self._cards
        self.page, self[1], self._cards = next_page, cached.layer, cached.cards
        if previous and previous ~= cached.layer then self:_cache_page(old_page, previous, old_cards) end
    else
        self.page = next_page
        self:_build(old_page)
    end
    self._last_page_cache_hit = cached ~= nil
    -- 整页换页：用清底模式（墨水屏 [partial]）清整页残影，不再用整屏 full 黑闪。
    Repaint.setDirty(self, self._xread_refresh_mode or "ui")
    self:_notify_page()
    Perf.finish("shelf_page_flip", "page=" .. tostring(next_page) .. " cache_hit=" .. tostring(cached ~= nil))
    return true
end
function GridShelfWidget:_go_home()
    if self.opts and type(self.opts.on_swipe_back) == "function" then
        Safe.safe(self.opts.on_swipe_back, self)
        return true
    end
    return false
end
function GridShelfWidget:_prev()
    if self.page > 1 then return self:_change_page(-1) end
    return self:_go_home()
end
function GridShelfWidget:_next()
    if self.page < self.pages then return self:_change_page(1) end
    return true -- 0.6.276：已经是末页，右键/向左滑都没有下一页，就停在末页（不环回首页）。
end
function GridShelfWidget:_notify_page()
    if not self.opts or not self.opts.on_page_changed then return end
    local first = (self.page - 1) * self.perpage + 1
    local last = math.min(#(self.opts.books or {}), first + self.perpage - 1)
    Safe.safe(self.opts.on_page_changed, self.page, first, last, self)
end
function GridShelfWidget:_add(group, x, y, child)
    group[#group + 1] = OffsetContainer:new{x_off = x, y_off = y, child}
end
function GridShelfWidget:_build(keep_page)
    local keep_cards = keep_page and self._cards or nil
    if not keep_page then self:_clear_page_cache() end
    Perf.begin("shelf_build_header")
    local L = Layout.miui_shelf(#(self.opts.books or {}), self.opts.layout_mode)
    local sw, sh = L.screen_w, L.screen_h
    self._last_screen_w, self._last_screen_h = sw, sh
    self._last_rotation = Screen.getRotationMode and Screen:getRotationMode() or nil
    local margin, header_h, footer_h, gap = L.margin, L.header_h, L.footer_h, L.gap
    local rows, columns = L.rows, L.columns
    self.perpage = columns * rows
    self.pages = math.max(1, math.ceil(#(self.opts.books or {}) / self.perpage))
    self.page = math.max(1, math.min(self.pages, tonumber(self.page) or 1))
    self.dimen = Geom:new{x = 0, y = 0, w = sw, h = sh}
    self.ges_events = {
        ShelfSwipe = {GestureRange:new{ges = "swipe", range = self.dimen}},
    }
    local layers = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self:_add(layers, 0, 0, fixed_frame(sw, sh, {background = Blitbuffer.COLOR_WHITE}))
    local inner_w = math.max(1, sw - margin * 2)
    local back_w = UiScale.dp(54, 49, 78)
    local action_w = self.opts.show_actions and UiScale.dp(62, 56, 92) or 0
    local action_gap = self.opts.show_actions and UiScale.dp(5, 4, 8) or 0
    local hide_left = self.opts.hide_left_action == true
    local right_w = self.opts.show_actions and (action_w * (hide_left and 1 or 2) + (hide_left and 0 or action_gap)) or 0
    local title_gap = UiScale.dp(5, 4, 8)
    local title_w = math.max(1, inner_w - back_w - title_gap - right_w)
    local title_inner = HorizontalGroup:new{align = "center"}
    title_inner[#title_inner + 1] = TextWidget:new{
        text = tostring(self.opts.title or "全部书籍"),
        face = Tokens.tf("grid.header_title"), bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local count = tonumber(#(self.opts.books or {}))
    if count and count > 0 then
        title_inner[#title_inner + 1] = HorizontalSpan:new{width = UiScale.dp(7, 5, 10)}
        title_inner[#title_inner + 1] = TextWidget:new{
            text = T(_("共 %1 本"), tostring(math.floor(count))),
            face = Tokens.tf("list.header_count"), fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
    end
    local title_widget = Ui.align(title_inner, title_w, header_h, "left", "center")
    local header = HorizontalGroup:new{
        align = "center",
        tappable(back_w, header_h, Ui.icon("back", back_w, header_h, UiScale.dp(20, 18, 28), {
            face = UiScale.iconFace("cfont", 20, 28),
        }), function() self:_back() end),
        HorizontalSpan:new{width = title_gap},
        title_widget,
    }
    if self.opts.show_actions then
        local right_label=tostring(self.opts.right_action_label or "筛选")
        if not hide_left then
            local left_label=tostring(self.opts.left_action_label or "")
            local left_child
            if left_label=="" or left_label=="搜索" then
                left_child=Ui.icon("search", action_w, header_h, UiScale.dp(19, 17, 27), {
                    face = UiScale.iconFace("cfont", 17, 24),
                })
            else
                left_child=Ui.text(left_label, action_w, header_h, Tokens.tf("list.action"), {
                    bold=true, halign="center", valign="center",
                })
            end
            header[#header + 1] = tappable(action_w, header_h, left_child, self.opts.on_left_action)
            header[#header + 1] = HorizontalSpan:new{width = action_gap}
        end
        header[#header + 1] = tappable(action_w, header_h,
            Ui.text(right_label, action_w, header_h, Tokens.tf("list.action"), {
                bold = true, halign = "center", valign = "center",
            }), self.opts.on_right_action)
    end
    self:_add(layers, margin, margin, header)
    self:_add(layers, margin, margin + header_h, LineWidget:new{
        background = Blitbuffer.COLOR_GRAY,
        dimen = Geom:new{w = sw - margin * 2, h = UiScale.line("thin")},
    })
    Perf.finish("shelf_build_header", "page=" .. tostring(self.page))
    Perf.begin("shelf_build_cards")
    local grid_y = L.grid_y
    local col_gap, row_gap = L.col_gap, L.row_gap
    local card_w, card_h = L.card_w, L.card_h
    if Autotest.enabled() then
        Autotest.logf("full_shelf_geom rows=%d cols=%d card=%dx%d progress_badge=off mode=%s",
            rows, columns, card_w, card_h, tostring(self.opts.layout_mode or "4x4"))
        Autotest.flush()
    end
    local first = (self.page - 1) * self.perpage + 1
    local last = math.min(#(self.opts.books or {}), first + self.perpage - 1)
    local slot = 0
    self._cards = {}
    for index = first, last do
        local row = math.floor(slot / columns)
        local col = slot % columns
        local book = self.opts.books[index]
        local cx = margin + col * (card_w + col_gap)
        local cy = grid_y + row * (card_h + row_gap)
        self:_add(layers, cx, cy, book_card(book, card_w, card_h,
            self.opts.on_select, self.opts.on_hold, self.opts))
        self._cards[slot + 1] = {
            node = layers[#layers], x = cx, y = cy, w = card_w, h = card_h,
        }
        slot = slot + 1
    end
    Perf.finish("shelf_build_cards", "count=" .. tostring(slot))
    Perf.flush("shelf_card", "count=" .. tostring(slot))
    Perf.flush("shelf_card_image")
    Perf.begin("shelf_build_footer")
    -- 0.7.70：第 1 页左箭头在有「回首页」回调时也要可点，点击走 _prev -> _go_home；
    -- 修复前 Pager.footer 未传 opts，can_prev 只看 page > 1，第一页左键永远是灰的。
    local can_prev = self.page > 1
        or type(self.opts and self.opts.on_swipe_back) == "function"
    local footer = Pager.footer(sw - margin * 2, footer_h, self.page, self.pages,
        function(delta) if delta < 0 then self:_prev() else self:_next() end end,
        { can_prev = can_prev })
    self._footer = footer
    self:_add(layers, margin, sh - margin - footer_h, footer)
    Perf.finish("shelf_build_footer")
    local previous = self[1]
    self[1] = layers
    if previous and previous ~= layers then
        if keep_page then
            self:_cache_page(keep_page, previous, keep_cards)
        elseif type(previous.free) == "function" then
            Safe.safe(previous.free, previous)
        end
    end
end
function GridShelfWidget:init()
    local LC = package.loaded["xread.core.lifecycle"]
    if LC and LC.app() then
        view_seq = view_seq + 1
        self._lifecycle_scope = LC.open("shelf:" .. tostring(view_seq), "shelf", LC.app())
    end
    self._xread_home_occluder = true
    self._page_cache = {}
    self._page_clock = 0
    self.page = tonumber(self.opts and self.opts.page) or 1
    self.key_events = self.key_events or {}
    local group = (Device.input and Device.input.group) or {}
    local function addKey(name, keys)
        local list = self.key_events[name] or {}
        for _i, k in ipairs(keys) do
            if k ~= nil and k ~= "" then list[#list + 1] = { k } end
        end
        self.key_events[name] = list
    end
    addKey("ShelfNext", { "Right" })
    addKey("ShelfPrevious", { "Left" })
    if Device:hasKeys() then
        if group.Back then self.key_events.Back = {{group.Back}} end
        if group.PgFwd then addKey("ShelfNext", group.PgFwd) end
        if group.PgBack then addKey("ShelfPrevious", group.PgBack) end
    end
    self:_build()
end
function GridShelfWidget:updateItems()
    if self._miu_closed then return false end
    self:_build()
    Repaint.setDirty(self, self._xread_refresh_mode or "ui")
    return true
end
function GridShelfWidget:updateItem(index, book)
    if self._miu_closed then return false end
    local first = (self.page - 1) * self.perpage + 1
    local slot = (tonumber(index) or 0) - first + 1
    local per, idx = tonumber(self.perpage) or 1, tonumber(index) or 0
    for pg, entry in pairs(type(self._page_cache) == "table" and self._page_cache or {}) do
        local cs = idx - (tonumber(pg) - 1) * per
        if cs >= 1 and cs <= per then
            self._page_cache[pg] = nil
            self:_free_layer(entry and entry.layer)
        end
    end
    local rec = self._cards and self._cards[slot]
    if not rec or not rec.node then return false end
    local b = book or (self.opts.books or {})[index]
    if not b then return false end
    local card = book_card(b, rec.w, rec.h, self.opts.on_select, self.opts.on_hold, self.opts)
    local old = rec.node[1]
    rec.node[1] = card
    if old and old ~= card and type(old.free) == "function" then Safe.safe(old.free, old) end
    -- 单格封面异步补齐只做普通 ui 局部刷新：沿用整页 [partial] 会让每张封面各自触发一次强清底波形，白天/夜间逐格闪黑闪白。
    Repaint.setDirty(self, "ui", Geom:new{x = rec.x, y = rec.y, w = rec.w, h = rec.h})
    return true
end
function GridShelfWidget:onShelfSwipe(_, ges)
    if ges and ges.direction == "west" then return self:_next() end
    if ges and ges.direction == "east" then return self:_prev() end
    return false
end
function GridShelfWidget:onShelfNext() return self:_next() end
function GridShelfWidget:onShelfPrevious() return self:_prev() end
function GridShelfWidget:onBack() return self:_back() end
function GridShelfWidget:onShow()
    -- show 已按清底模式排了一次整屏刷新；这里不再追加 full（会把上屏刷新
    -- 合并升级成整屏 full 黑闪）。
    self:_notify_page()
    if self.opts and self.opts.on_rendered then
        Timer.after(Timer.key_for(self, "on_rendered"), 0, function() Safe.safe(self.opts.on_rendered, self) end, self._lifecycle_scope)
    end
end
function GridShelfWidget:onCloseWidget()
    self._miu_closed = true
    local LC = package.loaded["xread.core.lifecycle"]
    if LC and self._lifecycle_scope then LC.close(self._lifecycle_scope, "shelf_close") end
    self:_clear_page_cache()
    self._dimension_generation=(tonumber(self._dimension_generation) or 0)+1
    if self._dimension_task then Timer.cancel(Timer.key_for(self, "dimension")); self._dimension_task=nil end
    if self.opts and self.opts.on_close then
        local callback = self.opts.on_close
        self.opts.on_close = nil
        Safe.safe(callback, self)
    end
end
function GridShelfWidget:onSetDimensions()
    return self:_schedule_dimension_refresh()
end
function GridShelfWidget:_schedule_dimension_refresh()
    self._dimension_generation = (tonumber(self._dimension_generation) or 0) + 1
    local generation = self._dimension_generation
    if self._dimension_task then Timer.cancel(Timer.key_for(self, "dimension")) end
    local last_w, last_h, stable, attempts = nil, nil, 0, 0
    local task
    task=function()
        if self._dimension_task~=task or generation~=self._dimension_generation then return end
        attempts=attempts+1
        local sw,sh=Screen:getWidth(),Screen:getHeight()
        local rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
        if sw==last_w and sh==last_h then stable=stable+1 else last_w,last_h,stable=sw,sh,0 end
        if stable>=1 or attempts>=8 then
            self._dimension_task=nil
            if sw==self._last_screen_w and sh==self._last_screen_h and rotation==self._last_rotation then return end
            self:_build()
            Repaint.setDirty(self,"full")
            return
        end
        Timer.after(Timer.key_for(self, "dimension"), .08, task, self._lifecycle_scope)
    end
    self._dimension_task=task
    Timer.after(Timer.key_for(self, "dimension"), .06, task, self._lifecycle_scope)
    return true
end
function GridShelfWidget:onScreenResize() return self:_schedule_dimension_refresh() end
function GridShelfWidget:onRotation() return self:_schedule_dimension_refresh() end
local FullShelfView = {}
function FullShelfView.show(opts)
    opts = opts or {}
    local view = GridShelfWidget:new{opts = opts}
    local mode = opts.refresh_mode or Repaint.panel_mode()
    view._xread_refresh_mode = mode
    Repaint.home_show(view, mode)
    return view
end
return FullShelfView
