local Autotest = require("xread.autotest")
local Blitbuffer = require("ffi/blitbuffer")
local _ = require("gettext")
local T = require("ffi/util").template
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local UiScale = require("xread.miui.ui_scale")
local U = require("xread.miui.util")
local Ui = require("xread.miui.ui_components")
local Memory = require("xread.miui.memory")
local Prims = require("xread.miui.ui_primitives")
local Repaint = require("xread.miui.repaint")

local Screen = Device.screen

local function face(name, nominal, maximum, minimum)
    return UiScale.face(name, nominal, maximum, minimum)
end

local OffsetContainer = Prims.OffsetContainer
local RoundedImage = Prims.RoundedImage
local fixed_frame = Prims.frame

local function tappable(width, height, child, callback, hold_callback)
    return Prims.tappable(width, height, child, callback, hold_callback)
end

-- stretch=true 时按盒子尺寸拉伸铺满（首页书架同款），不留等比缩放的上下白边；
-- 默认仍按等比 best-fit，供「我的书架」保持原样。
local function image_widget(path, width, height, stretch)
    path = tostring(path or "")
    if path == "" then return nil end
    local image
    local ok = pcall(function()
        -- 注意：不能写 `stretch and nil or 0` —— Lua 里 nil or 0 仍是 0，
        -- 会悄悄退回等比缩放，封面顶部又出现一条空白。
        local params = {
            file = path,
            width = width,
            height = height,
            file_do_cache = Memory.cover_do_cache(),
        }
        if not stretch then params.scale_factor = 0 end
        image = ImageWidget:new(params)
        image:getSize()
        image.width = nil
        image.height = nil
    end)
    if not ok or not image then
        if image and type(image.free) == "function" then pcall(image.free, image) end
        return nil
    end
    local rounded = RoundedImage:new{
        width = width,
        height = height,
        radius = UiScale.radius(7, 5, 12),
        ink_boost = .11,
    }
    rounded[1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, image}
    return rounded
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
    body[#body + 1] = TextBoxWidget:new{
        text = U.utf8_truncate(title, 24, "…"), face = face("cfont", 10.8, 15.5), bold = true,
        width = math.max(1, content_w - UiScale.dp(4, 3, 7)), height = title_h,
        height_adjust = false, height_overflow_show_ellipsis = true, alignment = "center",
    }
    if author ~= "" then
        body[#body + 1] = TextBoxWidget:new{
            text = U.utf8_truncate(author, 18, "…"), face = face("smallinfofont", 7.8, 10.8),
            width = math.max(1, content_w - UiScale.dp(4, 3, 7)), height = math.max(1, content_h - title_h),
            height_adjust = false, height_overflow_show_ellipsis = true, alignment = "center",
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        }
    end
    return fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = UiScale.radius(7, 5, 12),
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
                text = text, face = face("smallinfofont", 8.4, 12.2), bold = true, fgcolor = Blitbuffer.COLOR_WHITE,
            }}}
    end
    layer[#layer + 1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, TextWidget:new{
        text = text, face = face("smallinfofont", 8.4, 12.2), bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }}
    return layer
end

local function book_card(book, width, height, on_select, on_hold, opts)
    -- 本地书架只要封面：不画「已下载 ✓ / 阅读进度」角标，封面也铺满不留白边。
    local plain = opts and opts.plain_covers == true
    local title_h = UiScale.dp(31, 27, 44)
    local gap = UiScale.dp(3, 2, 5)
    local cover_h = math.max(UiScale.dp(116, 98, 190), height - title_h - gap)
    local cover_w = math.max(UiScale.dp(76, 65, 126), math.min(math.floor(width * .92), math.floor(cover_h * .715)))
    local badge_h = UiScale.dp(18, 16, 25)
    local badge_inset = UiScale.dp(3, 2, 5)
    local progress = math.max(0, math.min(100, tonumber(book.progress) or 0))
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
        TextBoxWidget:new{
            text = tostring(book.title or "未命名"),
            face = face("cfont", 11.6, 16.5),
            bold = true,
            width = width,
            height = title_h,
            height_adjust = false,
            height_overflow_show_ellipsis = true,
            alignment = "center",
        },
    }
    return tappable(width, height, body,
        function(anchor) if on_select then on_select(book, anchor) end end,
        on_hold and function(anchor) on_hold(book, anchor) end or nil)
end

local GridShelfWidget = InputContainer:extend{    name = "miuread_full_shelf",
    _miuread_transient = true,
    covers_fullscreen = true,
    stop_events_propagation = true,   -- 空白点击不落到下层 FileManager，防止误开 KOReader 菜单
    opts = nil,
    page = 1,
    pages = 1,
    perpage = 12,
    _closed = false,
    _miu_closed = false,
}

function GridShelfWidget:_metrics()
    local m = UiScale.metrics()
    local sw, sh = m.sw, m.sh
    local margin = math.max(UiScale.dp(9, 8, 17), math.floor(math.min(sw, sh) * .012))
    local header_h = UiScale.dp(54, 48, 74)
    local footer_h = UiScale.dp(45, 40, 62)
    local gap = UiScale.dp(6, 5, 10)
    -- 封面收小一档，竖屏 4 行 / 横屏 3 行（用户要求多显示一行）
    local rows = m.portrait and 4 or 3
    return m, margin, header_h, footer_h, gap, rows
end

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
        pcall(self.opts.on_back, self)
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

function GridShelfWidget:_notify_page()
    if not self.opts or not self.opts.on_page_changed then return end
    local first = (self.page - 1) * self.perpage + 1
    local last = math.min(#(self.opts.books or {}), first + self.perpage - 1)
    pcall(self.opts.on_page_changed, self.page, first, last, self)
end

function GridShelfWidget:_add(group, x, y, child)
    group[#group + 1] = OffsetContainer:new{x_off = x, y_off = y, child}
end

function GridShelfWidget:_build()
    local m, margin, header_h, footer_h, gap, rows = self:_metrics()
    local sw, sh = m.sw, m.sh
    self._last_screen_w, self._last_screen_h = sw, sh
    self._last_rotation = Screen.getRotationMode and Screen:getRotationMode() or nil
    local columns = 4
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
        face = face("cfont", 16, 22), bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local count = tonumber(#(self.opts.books or {}))
    if count and count > 0 then
        title_inner[#title_inner + 1] = HorizontalSpan:new{width = UiScale.dp(7, 5, 10)}
        title_inner[#title_inner + 1] = TextWidget:new{
            text = T(_("共 %1 本"), tostring(math.floor(count))),
            face = face("cfont", 9.8, 13, 8.2), fgcolor = Blitbuffer.COLOR_DARK_GRAY,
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
                left_child=Ui.text(left_label, action_w, header_h, face("smallinfofont", 9.6, 13.5), {
                    bold=true, halign="center", valign="center",
                })
            end
            header[#header + 1] = tappable(action_w, header_h, left_child, self.opts.on_left_action)
            header[#header + 1] = HorizontalSpan:new{width = action_gap}
        end
        header[#header + 1] = tappable(action_w, header_h,
            Ui.text(right_label, action_w, header_h, face("smallinfofont", 9.6, 13.5), {
                bold = true, halign = "center", valign = "center",
            }), self.opts.on_right_action)
    end
    self:_add(layers, margin, margin, header)
    self:_add(layers, margin, margin + header_h, LineWidget:new{
        background = Blitbuffer.COLOR_GRAY,
        dimen = Geom:new{w = sw - margin * 2, h = UiScale.line("thin")},
    })

    local grid_y = margin + header_h + UiScale.line("thin") + gap
    local grid_h = math.max(1, sh - grid_y - footer_h - margin)
    local col_gap = UiScale.dp(4, 3, 7)
    local row_gap = UiScale.dp(5, 4, 9)
    local card_w = math.floor((sw - margin * 2 - col_gap * (columns - 1)) / columns)
    local card_h = math.floor((grid_h - row_gap * (rows - 1)) / rows)
    if Autotest.enabled() then
        Autotest.logf("full_shelf_geom rows=%d cols=%d card=%dx%d progress_badge=off",
            rows, columns, card_w, card_h)
        Autotest.flush()
    end
    local first = (self.page - 1) * self.perpage + 1
    local last = math.min(#(self.opts.books or {}), first + self.perpage - 1)
    local slot = 0
    for index = first, last do
        local row = math.floor(slot / columns)
        local col = slot % columns
        local book = self.opts.books[index]
        self:_add(layers,
            margin + col * (card_w + col_gap),
            grid_y + row * (card_h + row_gap),
            book_card(book, card_w, card_h, self.opts.on_select, self.opts.on_hold, self.opts))
        slot = slot + 1
    end

    local arrow_w = UiScale.dp(74, 66, 108)
    local middle_w = math.max(1, sw - margin * 2 - arrow_w * 2)
    local footer = HorizontalGroup:new{
        align = "center",
        tappable(arrow_w, footer_h, TextWidget:new{
            text = "‹",
            face = UiScale.iconFace("cfont", 18, 25),
            bold = true,
            fgcolor = self.page > 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
        }, self.page > 1 and function() self:_change_page(-1) end or nil),
        CenterContainer:new{dimen = Geom:new{w = middle_w, h = footer_h}, TextWidget:new{
            text = tostring(self.page) .. " / " .. tostring(self.pages),
            face = face("smallinfofont", 10.5, 14.5),
            bold = true,
        }},
        tappable(arrow_w, footer_h, TextWidget:new{
            text = "›",
            face = UiScale.iconFace("cfont", 18, 25),
            bold = true,
            fgcolor = self.page < self.pages and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
        }, self.page < self.pages and function() self:_change_page(1) end or nil),
    }
    self:_add(layers, margin, sh - margin - footer_h, footer)
    -- 每次翻页/刷新都重建整棵树。旧树不释放的话，它下面的每张封面
    -- Blitbuffer 都会一直挂着（file_do_cache=false 时归 widget 所有），
    -- PW3 上翻十几页就能把可用内存吃光。free() 在 WidgetContainer 上是
    -- 递归的，一次调用即可回收整棵树。
    local previous = self[1]
    self[1] = layers
    if previous and previous ~= layers and type(previous.free) == "function" then
        pcall(previous.free, previous)
    end
end

function GridShelfWidget:init()
    self.page = tonumber(self.opts and self.opts.page) or 1
    if Device:hasKeys() then
        self.key_events = self.key_events or {}
        if Device.input and Device.input.group and Device.input.group.Back then self.key_events.Back = {{Device.input.group.Back}} end
        if Device.input and Device.input.group and Device.input.group.PgFwd then self.key_events.ShelfNext = {{Device.input.group.PgFwd}} end
        if Device.input and Device.input.group and Device.input.group.PgBack then self.key_events.ShelfPrevious = {{Device.input.group.PgBack}} end
    end
    self:_build()
end

function GridShelfWidget:updateItems()
    if self._miu_closed then return false end
    self:_build()
    UIManager:setDirty(self, "ui")
    return true
end

function GridShelfWidget:onShelfSwipe(_, ges)
    if ges and ges.direction == "west" then return self:_change_page(1) end
    if ges and ges.direction == "east" then return self:_change_page(-1) end
    return false
end
function GridShelfWidget:onShelfNext() return self:_change_page(1) end
function GridShelfWidget:onShelfPrevious() return self:_change_page(-1) end
-- 0.6.131：物理返回键与标题返回同一条路径——都回上一级，不再停留/翻页。
function GridShelfWidget:onBack() return self:_back() end
function GridShelfWidget:onShow()
    UIManager:setDirty(self, "full")
    self:_notify_page()
    if self.opts and self.opts.on_rendered then UIManager:scheduleIn(0, function() pcall(self.opts.on_rendered, self) end) end
end
function GridShelfWidget:onCloseWidget()
    self._miu_closed = true
    self._dimension_generation=(tonumber(self._dimension_generation) or 0)+1
    if self._dimension_task then UIManager:unschedule(self._dimension_task); self._dimension_task=nil end
    if self.opts and self.opts.on_close then
        local callback = self.opts.on_close
        self.opts.on_close = nil
        pcall(callback, self)
    end
end
function GridShelfWidget:onSetDimensions()
    return self:_schedule_dimension_refresh()
end
function GridShelfWidget:_schedule_dimension_refresh()
    self._dimension_generation = (tonumber(self._dimension_generation) or 0) + 1
    local generation = self._dimension_generation
    if self._dimension_task then UIManager:unschedule(self._dimension_task) end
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
            UIManager:setDirty(self,"full")
            return
        end
        UIManager:scheduleIn(.08,task)
    end
    self._dimension_task=task
    UIManager:scheduleIn(.06,task)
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
