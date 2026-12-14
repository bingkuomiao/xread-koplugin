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
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local UiScale = require("xread.xreadui.ui_scale")
local Tokens = require("xread.xreadui.tokens")
local U = require("xread.xreadui.util")
local Ui = require("xread.xreadui.ui_components")
local Prims = require("xread.xreadui.ui_primitives")
local Pager = require("xread.xreadui.pager")
local Repaint = require("xread.xreadui.repaint")
local Perf = require("xread.core.perf")
local Layout = require("xread.ui.layout")

local Screen = Device.screen

local OffsetContainer = Prims.OffsetContainer
local fixed_frame = Prims.frame

local function tappable(width, height, child, callback, hold_callback)
    return Prims.tappable(width, height, child, callback, hold_callback)
end

-- 0.6.192：封面统一成首页「最近阅读」那张卡片的样式（用户要求）：
--   ① 按盒子尺寸拉伸铺满（不再 scale_factor=0 等比留白边，封面上下的白条消失）；
--   ② 圆角与首页一致（7/5/13，原来书架是 12）；
--   ③ 墨色加粗一致（ink_boost .08，首页默认；原来书架 .11 偏重）。
-- 0.6.279：封面图收敛到 Prims.cover（圆角 5/13、墨色 .08 只在那一处定义）。
local function image_widget(path, width, height)
    return Prims.cover(path, width, height, { ink_boost = .08, perf = "shelf_card_image" })
end

local function placeholder(width, height, title, author, top_inset)
    title = U.trim(tostring(title or "未命名"))
    author = U.trim(tostring(author or ""))
    if title == "" then title = "未命名" end
    local pad = UiScale.dp(3, 2, 5)
    -- 右上角要画「已读/xx%」徽标时，标题必须避开它：原来两都画在同一块
    -- 区域，长书名会直接压在百分比上，看起来像「铁血残1%」。
    local reserve = math.max(0, tonumber(top_inset) or 0)
    local content_w = math.max(1, width - pad * 2)
    local content_h = math.max(1, height - pad * 2 - reserve)
    local title_h = math.max(1, math.floor(content_h * (author ~= "" and .60 or .80)))
    local body = VerticalGroup:new{align = "center"}
    if reserve > 0 then
        body[#body + 1] = VerticalSpan:new{width = reserve}
    end
    -- 0.6.290：占位封面里这两行都是单行短文本，原来用 TextBoxWidget 会走多行
    -- 排版 + 溢出省略的整条路径（16 张卡片实测占掉书架构建的近一半）。换成
    -- 单行 TextWidget（Ui.text 自带 max_width + 省略号），视觉一致、排版便宜。
    body[#body + 1] = Ui.text(U.utf8_truncate(title, 24, "…"),
        math.max(1, content_w - UiScale.dp(4, 3, 7)), title_h, Tokens.tf("list.title"),
        { bold = true })
    if author ~= "" then
        body[#body + 1] = Ui.text(U.utf8_truncate(author, 18, "…"),
            math.max(1, content_w - UiScale.dp(4, 3, 7)), math.max(1, content_h - title_h),
            Tokens.tf("list.author"), { fgcolor = Blitbuffer.COLOR_DARK_GRAY })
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
    -- 本地书架只要封面：不画「已下载 ✓ / 阅读进度」角标，封面也铺满不留白边。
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
    -- 用户要求去掉所有封面的百分比角标；只保留「已下载 ✓」时给占位留空。
    local badge_reserve = (not plain and downloaded) and (badge_h + badge_inset * 2) or 0
    local cover = image_widget(book.cover_path, cover_w, cover_h, plain)
        or placeholder(cover_w, cover_h, book.title, book.author, badge_reserve)
    local layer = OverlapGroup:new{dimen = Geom:new{w = cover_w, h = cover_h}, allow_mirroring = false}
    layer[#layer + 1] = cover

    if downloaded and not plain then
        local badge = UiScale.dp(20, 18, 28)
        layer[#layer + 1] = OffsetContainer:new{x_off = badge_inset, y_off = badge_inset, outlined_badge("✓", badge, badge)}
    end
    -- 阅读进度角标已按用户要求移除（进度仍写进正文/详情）。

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

local GridShelfWidget = InputContainer:extend{    name = "xread_full_shelf",
    _xread_transient = true,
    covers_fullscreen = true,
    stop_events_propagation = true,   -- 空白点击不落到下层 FileManager，防止误开 KOReader 菜单
    opts = nil,
    page = 1,
    pages = 1,
    perpage = 12,
    _closed = false,
    _miu_closed = false,
}

-- 0.6.274：几何常量统一在 xread/ui/layout.lua 的 M.miui_shelf 里，
-- 这里的 _metrics 已删除（同一套数值写两份正是「每页 12 vs 16」错位的根源）。

function GridShelfWidget:_close()
    if self._closed then return true end
    self._closed = true
    Repaint.close(self)   -- 0.6.132：关闭全屏书架必须排整屏 full
    return true
end

-- 标题左侧「返回」：**任何一页**都回上一级（我的首页 / 本地书架回首页）。
-- 0.6.131：原来「非第一页先退回上一页」，用户在第 2、3 页点返回只是翻回上一页，
-- 要连点好几次才出得去，和「返回」这个位置的语义（退出当前页面）不符。
-- 分页本身有底部「‹ 2 / 3 ›」和左右滑动，翻页不再占用返回键。
function GridShelfWidget:_back()
    if self.opts and type(self.opts.on_back) == "function" then
        Safe.safe(self.opts.on_back, self)
        return true
    end
    return self:_close()
end

function GridShelfWidget:_change_page(delta)
    local next_page = math.max(1, math.min(self.pages, self.page + (tonumber(delta) or 0)))
    if next_page == self.page then return true end
    self.page = next_page
    self:_build()
    UIManager:setDirty(self, "ui")
    self:_notify_page()
    return true
end

-- 0.6.229：首页是书架的「第 0 页」。
-- 书架第 1 页再往前 = 首页（第 0 页）；0.6.276 起末页再往后没有下一页，不再环回。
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
    -- 0.6.276：已经是末页，右键/向左滑都没有下一页，就停在末页（不环回首页）。
    return true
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

function GridShelfWidget:_build()
    Perf.begin("shelf_build_header")
    -- 0.6.274：几何收口到 Layout.miui_shelf，书架页算页范围与封面尺寸跟这里同源，
    -- 不再出现「视图每页 16 张、外面按每页 12 张补封面」的错位。
    local L = Layout.miui_shelf(#(self.opts.books or {}))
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
    -- 本地阅读页隐藏左侧「统计」：右侧只留「返回」，标题可以占满腾出的宽度
    local hide_left = self.opts.hide_left_action == true
    local right_w = self.opts.show_actions and (action_w * (hide_left and 1 or 2) + (hide_left and 0 or action_gap)) or 0
    local title_gap = UiScale.dp(5, 4, 8)
    local title_w = math.max(1, inner_w - back_w - title_gap - right_w)
    -- 0.6.103：与首页 section_header 同款 toc-kit 标题——粗标题 + 灰色小字「共 N 本」。
    -- 图1「本地书架」/ 图2「我的书架」原先只有粗标题、没有数量，这里统一补上。
    -- opts.books 是全部藏书（分页在 widget 内部按 perpage 切），#books 与首页 shelf_total 同源。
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
            face = Tokens.tf("list.header_count"), fgcolor = Blitbuffer.COLOR_DARK_GRAY,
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

    -- 0.6.259：用户反馈「我的书架」标题下分割线离第一排书籍太近，
    -- 这里在 gap 之外再加一段固定留白（分割线不贴卡片）。
    local grid_y = L.grid_y
    local col_gap, row_gap = L.col_gap, L.row_gap
    local card_w, card_h = L.card_w, L.card_h
    if Autotest.enabled() then
        Autotest.logf("full_shelf_geom rows=%d cols=%d card=%dx%d progress_badge=off",
            rows, columns, card_w, card_h)
        Autotest.flush()
    end
    local first = (self.page - 1) * self.perpage + 1
    local last = math.min(#(self.opts.books or {}), first + self.perpage - 1)
    local slot = 0
    -- 记住每一格的节点与坐标：封面异步补到一张时只换这一格，避免整页重建的闪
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

    -- 0.6.155：翻页箭头可点区域放大。
    Perf.begin("shelf_build_footer")
    -- 用户反馈「当前翻页区域可点击的范围太小」：原来左右各 74dp 的窄条，
    -- 手指经常点在空白上没反应。这里把每侧的可点宽度提到屏宽的 20%
    -- （不小于原来的 74dp），视觉上仍是居中的 ‹ ›，看到的位置和能点的位置一致。
    -- 0.6.279：分页条与首页共用 xread/xreadui/pager.lua。末页右键不环回这条语义
    -- 现在只在 pager.lua 里定义一次（page < pages 才亮）。
    local footer = Pager.footer(sw - margin * 2, footer_h, self.page, self.pages,
        function(delta) if delta < 0 then self:_prev() else self:_next() end end)
    self:_add(layers, margin, sh - margin - footer_h, footer)
    Perf.finish("shelf_build_footer")
    -- 每次翻页/刷新都重建整棵树。旧树不释放的话，它下面的每张封面
    -- Blitbuffer 都会一直挂着（file_do_cache=false 时归 widget 所有），
    -- PW3 上翻十几页就能把可用内存吃光。free() 在 WidgetContainer 上是
    -- 递归的，一次调用即可回收整棵树。
    local previous = self[1]
    self[1] = layers
    if previous and previous ~= layers and type(previous.free) == "function" then
        Safe.safe(previous.free, previous)
    end
end

function GridShelfWidget:init()
    -- 0.6.267（问题归档 #2）：书架是盖在首页之上的全屏层。
    -- 首页原来只把 dialog/toolbar 这类 _xread_modal_surface 当遮挡物，
    -- 于是首页在书架下面仍照常 setDirty（时钟心跳、进度回写），
    -- 真机上就是翻到书架/回书架时中间夹一帧首页。这里显式声明遮挡关系。
    self._xread_home_occluder = true
    self.page = tonumber(self.opts and self.opts.page) or 1
    -- 0.6.155：翻页键不再只在「带物理按键」的设备上注册。
    -- 原来整块都包在 Device:hasKeys() 里，桌面/模拟器和手机（无实体翻页键）上
    -- 左右方向键完全没反应。现在：
    --   · 物理翻页键（PgFwd/PgBack，有就注册）
    --   · 左右方向键（Left/Right，无键盘的设备不吃事件，不影响触摸）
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
    UIManager:setDirty(self, "ui")
    return true
end

--- 只换掉某一本书的卡片（封面异步补到一张就刷一格）。
-- 旧实现每补到一张封面就 updateItems() 整页重建：KPW3 上 16 张卡片连同封面
-- 一起反复解码重画，肉眼就是「最后一行封面反复加载」。index 用整本书的全局下标。
function GridShelfWidget:updateItem(index, book)
    if self._miu_closed then return false end
    local first = (self.page - 1) * self.perpage + 1
    local slot = (tonumber(index) or 0) - first + 1
    local rec = self._cards and self._cards[slot]
    if not rec or not rec.node then return false end
    local b = book or (self.opts.books or {})[index]
    if not b then return false end
    local card = book_card(b, rec.w, rec.h, self.opts.on_select, self.opts.on_hold, self.opts)
    local old = rec.node[1]
    rec.node[1] = card
    if old and old ~= card and type(old.free) == "function" then Safe.safe(old.free, old) end
    Repaint.setDirty(self, function() return "ui", Geom:new{x = rec.x, y = rec.y, w = rec.w, h = rec.h} end)
    return true
end

function GridShelfWidget:onShelfSwipe(_, ges)
    if ges and ges.direction == "west" then return self:_next() end
    if ges and ges.direction == "east" then return self:_prev() end
    return false
end
function GridShelfWidget:onShelfNext() return self:_next() end
function GridShelfWidget:onShelfPrevious() return self:_prev() end
-- 0.6.131：物理返回键与标题返回同一条路径——都回上一级，不再停留/翻页。
function GridShelfWidget:onBack() return self:_back() end
function GridShelfWidget:onShow()
    Repaint.setDirty(self, "full")
    self:_notify_page()
    if self.opts and self.opts.on_rendered then
        Timer.after(Timer.key_for(self, "on_rendered"), 0, function() Safe.safe(self.opts.on_rendered, self) end)
    end
end
function GridShelfWidget:onCloseWidget()
    self._miu_closed = true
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
        if self._miu_closed or self._dimension_task~=task or generation~=self._dimension_generation then return end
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
        Timer.after(Timer.key_for(self, "dimension"), .08, task)
    end
    self._dimension_task=task
    Timer.after(Timer.key_for(self, "dimension"), .06, task)
    return true
end
function GridShelfWidget:onScreenResize() return self:_schedule_dimension_refresh() end
function GridShelfWidget:onRotation() return self:_schedule_dimension_refresh() end

local FullShelfView = {}
function FullShelfView.show(opts)
    local view = GridShelfWidget:new{opts = opts or {}}
    UIManager:show(view)
    return view
end

return FullShelfView
