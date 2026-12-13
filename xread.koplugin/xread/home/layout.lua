local Autotest = require("xread.autotest")
local Blitbuffer = require("ffi/blitbuffer")
local _ = require("gettext")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local U = require("xread.miui.util")
local Config = require("xread.miui.config")
local UiScale = require("xread.miui.ui_scale")
local Tokens = require("xread.miui.tokens")
local Ui = require("xread.miui.ui_components")
local HeaderLayout = require("xread.miui.home_header_layout")
local Memory = require("xread.miui.memory")
local Pager = require("xread.miui.pager")
local Perf = require("xread.perf")
local Prims = require("xread.miui.ui_primitives")
local fixed_frame = Prims.frame
local Cards = require("xread.home.cards")


-- 0.6.282：从 miui/home_view.lua 拆出的首页布局层（原样搬运，逻辑不变）。
local M = {}

function M._add(self, children, x, y, widget)
    children[#children + 1] = Cards.OffsetContainer:new{x_off = x, y_off = y, widget}
end


function M._metrics(self)
    local scale = UiScale.metrics()
    local sw, sh = scale.sw, scale.sh
    local portrait = scale.portrait
    local margin = math.max(UiScale.dp(7, 7, 15), math.min(UiScale.dp(12, 9, 18), math.floor(scale.short * .016)))
    local items=self.opts and self.opts.header_items
    local all_hidden=type(items)=="table"
    if all_hidden then
        for _,key in ipairs({"title","account","wifi","bluetooth","sync","battery","tools"}) do
            if items[key]~=false and (key~="bluetooth" or self.opts.bluetooth_visible==true) then
                all_hidden=false
                break
            end
        end
    end
    local header_hidden = self.opts and (self.opts.header_visible == false or all_hidden)
    local header_h = portrait
        and math.max(UiScale.dp(42, 42, 58), math.min(UiScale.dp(56, 48, 64), math.floor(sh * .052)))
        or math.max(UiScale.dp(38, 38, 52), math.min(UiScale.dp(48, 42, 56), math.floor(sh * .068)))
    local gap = math.max(UiScale.dp(4, 4, 8), math.min(UiScale.dp(7, 5, 10), math.floor(sh * .006)))
    local line = header_hidden and 0 or UiScale.line("thin")
    local body_y = header_hidden and margin or (margin + header_h + line + gap)
    if header_hidden then header_h = 0; gap = 0 end
    return {
        sw = sw,
        sh = sh,
        portrait = portrait,
        margin = margin,
        gap = gap,
        line = line,
        content_w = sw - margin * 2,
        header_h = header_h,
        body_y = body_y,
        body_h = sh - body_y - margin,
    }
end


function M._build_header(self, children, m)
    self._header_text_refs={}
    self._header_field_dimens={}
    if m.header_h==0 then return end
    local edge_pad=math.max(UiScale.dp(7,6,12),math.floor(m.content_w*.010))
    local header_x=m.margin+edge_pad
    local header_w=math.max(1,m.content_w-edge_pad*2)
    local fields=type(self.opts.header_items)=="table" and self.opts.header_items or {}
    local function enabled(key) return fields[key]~=false end
    local icon_size=UiScale.dp(20,18,28)
    local min_hit=math.max(UiScale.dp(38,32,48),icon_size+UiScale.dp(12,8,18))
    local inside=UiScale.dp(3,2,5)
    local items={}
    local function add(key,w,make,callback,priority)
        if enabled(key) and (key~="bluetooth" or self.opts.bluetooth_visible==true) then
            items[#items+1]={key=key,width=math.max(min_hit,math.floor(w)),make=make,callback=callback,priority=priority or 0}
        end
    end
    local title_face=Tokens.tf("tip.title")
    local label_face=Tokens.tf("tip.label")
    local function measured(str,font,bold)
        local text=TextWidget:new{text=tostring(str or ""),face=font,bold=bold==true}
        local size=text:getSize()
        local w=math.ceil(size.w or min_hit)
        if text.free then Cards.guard(text.free,text) end
        return math.max(1,w)
    end
    local account=tostring(self.opts.account_name or "")
    if account=="" then account="未登录" end
    local battery=tostring(self.opts.battery_text or "--%")
    local sync=tostring(self.opts.sync_text or "已连接")
    local account_width=math.min(math.floor(header_w*.22),measured(account,label_face,true)+inside*2)
    local battery_width=math.max(min_hit,icon_size+UiScale.dp(3,2,5)+measured("100%",label_face,true)+inside*2)
    local sync_width=math.min(math.floor(header_w*.19),icon_size+UiScale.dp(3,2,5)+measured(sync,label_face,true)+inside*2)
    local time_string=tostring(self.opts.time_text or "--:--")
    local time_cell
    -- 0.6.293：兜底标题与插件名对齐（原为 miui 品牌名「觅阅」，一旦 opts 丢字段
    -- 就会在用户面前露出另一套品牌，见 home_view:update 的浅合并修复）。
    add("title",measured(self.opts.title or "阅读X",title_face,true)+inside*2,function(w)
        return Ui.text(self.opts.title or "阅读X",w,m.header_h,title_face,{bold=true})
    end,self.opts.on_header_title,0)
    local account_cell
    add("account",account_width,function(w)
        account_cell=Ui.textbox(account,w,m.header_h,label_face,{bold=true,alignment="center",halign="center"})
        return account_cell
    end,self.opts.on_account,4)
    -- Wi-Fi 图标只是状态展示：不再回退到 on_quick_panel，避免误触跳到书架。
    -- 仍保留 on_wifi，方便其他首页形态需要时显式提供自己的动作。
    add("wifi",min_hit,function(w)
        return Ui.icon(self.opts.wifi_icon or "wifi",w,m.header_h,icon_size,{icon_key=self.opts.wifi_icon or "wifi"})
    end,self.opts.on_wifi,0)
    add("bluetooth",min_hit,function(w)
        return Ui.icon("bluetooth",w,m.header_h,icon_size,{icon_key="bluetooth"})
    end,self.opts.on_bluetooth or self.opts.on_quick_panel,5)
    local sync_cell
    add("sync",sync_width,function(w)
        local icon_w=icon_size+UiScale.dp(3,2,5)
        sync_cell=Ui.textbox(sync,math.max(1,w-icon_w),m.header_h,label_face,{bold=true,alignment="center"})
        return HorizontalGroup:new{align="center",Ui.icon("sync",icon_size,m.header_h,icon_size),sync_cell}
    end,self.opts.on_sync or self.opts.on_quick_panel,3)
    local battery_cell
    add("battery",battery_width,function(w)
        local icon_w=icon_size+UiScale.dp(3,2,5)
        battery_cell=Ui.textbox(battery,math.max(1,w-icon_w),m.header_h,label_face,{bold=true,alignment="center"})
        return HorizontalGroup:new{align="center",Ui.icon("battery",icon_size,m.header_h,icon_size),battery_cell}
    end,self.opts.on_battery,2)
    add("time",measured(time_string,label_face,true)+inside*2,function(w)
        time_cell=Ui.textbox(time_string,w,m.header_h,label_face,{bold=true,alignment="center",halign="center"})
        -- 0.6.179：时间块每分钟单独标脏重绘。原来直接返回 TextBoxWidget，它只覆写
        -- 自己那块 bb；一旦底下被弹层遮罩压过，重绘后这块就和周围不是同一个白。
        -- 套一层无边框白底 frame，保证每次重绘都把整格刷成与顶栏一致的纸白。
        return fixed_frame(w, m.header_h, {
            bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        }, time_cell)
    end,nil,1)
    add("tools",min_hit,function(w)
        -- 「更多」用三横杠（menu）图标，与正文工具栏保持一致
        return Ui.icon("menu",w,m.header_h,icon_size,{icon_key="menu"})
    end,function()
        if self.opts and self.opts.on_menu then self.opts.on_menu()
        elseif self.opts and self.opts.on_quick_panel then self.opts.on_quick_panel() end
    end,0)
    local arranged=HeaderLayout.arrange(header_w,items,UiScale.dp(8,6,14))
    self._header_layout=arranged
    local header=HorizontalGroup:new{align="center"}
    local cursor=0
    for _,item in ipairs(arranged) do
        local space=item.x-cursor
        if space>0 then header[#header+1]=HorizontalSpan:new{width=space} end
        local visual=item.make(item.width)
        local target=CenterContainer:new{dimen=Geom:new{w=item.width,h=m.header_h},visual}
        header[#header+1]=Cards.tappable(item.width,m.header_h,target,item.callback)
        self._header_field_dimens[item.key]=Geom:new{x=header_x+item.x,y=m.margin,w=item.width,h=m.header_h}
        cursor=item.x+item.width
    end
    self._header_text_refs={
        account=account_cell and account_cell[1] or nil,
        sync=sync_cell and sync_cell[1] or nil,
        battery=battery_cell and battery_cell[1] or nil,
        time=time_cell and time_cell[1] or nil,
    }
    self:_add(children,header_x,m.margin,header)
    self:_add(children,m.margin,m.margin+m.header_h,LineWidget:new{
        background=Blitbuffer.COLOR_GRAY,dimen=Geom:new{w=m.content_w,h=m.line or UiScale.line("thin")},
    })
end


function M._grid_geometry(self, m, width, available_h, count, force_rows)
    local columns = 4
    -- 首页封面维持 4×2（用户明确要求不变）；末页留空格，不放大剩余封面。
    local rows = force_rows or 2
    rows = math.max(1, math.min(rows, 2))
    local col_gap = math.max(UiScale.dp(2, 2, 4), math.floor(m.gap * .55))
    local row_gap = math.max(UiScale.dp(3, 2, 5), math.floor(m.gap * .65))
    if rows == 2 and math.floor((available_h - row_gap) / 2) < UiScale.dp(118, 96, 170) then rows = 1 end
    local card_w = math.max(1, math.floor((width - col_gap * (columns - 1)) / columns))
    local raw_card_h = math.max(1, math.floor((available_h - row_gap * (rows - 1)) / rows))
    local preferred_card_h = math.max(UiScale.dp(160, 132, 228), math.floor(card_w * 1.80))
    local card_h = math.min(raw_card_h, preferred_card_h)
    return columns, rows, col_gap, row_gap, card_w, card_h
end


local function shelf_book_key(book)
    if type(book) ~= "table" then return "" end
    local id = tostring(book.bookId or book.book_id or "")
    if id ~= "" then return id end
    local file = tostring(book.file or "")
    if file ~= "" then return "file:" .. file end
    return ""
end


function M._render_grid(self, children, m, x, y, width, height, books, on_open, on_hold, force_rows)
    if #books == 0 then return 0 end
    local columns, rows, col_gap, row_gap, card_w, card_h = self:_grid_geometry(m, width, height, #books, force_rows)
    if Autotest.enabled() then
        Autotest.logf("home_shelf_geom rows=%d cols=%d card=%dx%d progress_badge=off",
            rows, columns, card_w, card_h)
        Autotest.flush()
    end
    local capacity = columns * rows
    local slot = 0
    for _,book in ipairs(books) do
        local folder=book and (book.local_folder==true or book.kind=="folder")
        if slot>=capacity then break end
        local row = math.floor(slot / columns)
        local col = slot % columns
        local item_w = card_w
        local item_x = x + col * (card_w + col_gap)
        local item_y = y + row * (card_h + row_gap)
        self:_add(children,item_x,item_y,Cards.shelf_book_card(book, item_w, card_h, on_open, on_hold,self.opts.show_shelf_covers~=false))
        if self._building_shelf_slots and not folder then
            local key=shelf_book_key(book)
            if key~="" then
                self._building_shelf_slots[key]={
                    parent=children,index=#children,x=item_x,y=item_y,w=item_w,h=card_h,book=book,
                }
            end
        end
        slot = slot + 1
    end
    return rows * card_h + math.max(0, rows - 1) * row_gap
end

-- 0.6.279：分页条实现收敛到 xread/miui/pager.lua（首页与书架共用一条）。
-- 首页 = 书架第 0 页：页码恒为 1/1，左右可用性由调用点显式覆盖，且不显示页码。

local function page_footer(width, height, page, pages, on_page, opts)
    opts = opts or {}
    opts.show_page = false
    return Pager.footer(width, height, page, pages, on_page, opts)
end


local function dashboard_clock_card(width, height, time_text, date_text)
    local pad = UiScale.dp(8, 7, 13)
    local inner_w = math.max(1, width - pad * 2)
    local inner_h = math.max(1, height - pad * 2)
    local time_h = math.max(UiScale.dp(42, 36, 58), math.floor(inner_h * .62))
    local date_h = math.max(1, inner_h - time_h)
    local time_box = Ui.textbox(tostring(time_text or "--:--"), inner_w, time_h,
        Tokens.tf("clock.time"), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        })
    local date_box = Ui.textbox(tostring(date_text or ""), inner_w, date_h,
        Tokens.tf("clock.date"), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
            height_overflow_show_ellipsis = true,
        })
    local card = fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = Tokens.rd("lg", 6, 15),
        padding = pad, background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_GRAY,
    }, VerticalGroup:new{align = "center", time_box, date_box})
    return card, {time = time_box[1], date = date_box[1]}
end

local DASH_WEEKDAY = {"一", "二", "三", "四", "五", "六", "日"}


local function dashboard_duration(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    if hours > 0 then return tostring(hours) .. "小时" .. tostring(minutes) .. "分" end
    return tostring(minutes) .. "分钟"
end


local function dashboard_short_duration(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    if hours > 0 then return tostring(hours) .. "时" .. tostring(minutes) .. "分" end
    return tostring(minutes) .. "分"
end


local function dashboard_week_cells(stats, width, height)
    stats = type(stats) == "table" and stats or {}
    local rows = type(stats.daily) == "table" and stats.daily or {}
    local threshold = math.max(0, tonumber(stats.threshold) or 1)
    local gap = math.max(1, UiScale.dp(2, 1, 3))
    local cell_w = math.max(1, math.floor((width - gap * 6) / 7))
    local label_h = math.max(UiScale.dp(14, 12, 19), math.floor(height * .34))
    local mark_h = math.max(1, height - label_h)
    local mark_size = math.max(UiScale.dp(12, 10, 17), math.min(math.floor(cell_w * .64), math.floor(mark_h * .76)))
    local marks = HorizontalGroup:new{align = "center"}
    local labels = HorizontalGroup:new{align = "center"}
    for index = 1, 7 do
        local row = rows[index] or {}
        local checked = (tonumber(row.seconds) or 0) >= threshold and row.future ~= true
        local mark
        if checked then
            mark = fixed_frame(mark_size, mark_size, {
                bordersize = 0, padding = 0, radius = math.floor(mark_size / 2),
                background = Blitbuffer.COLOR_BLACK, color = Blitbuffer.COLOR_BLACK,
            }, Widget:new{dimen = Geom:new{w = 1, h = 1}})
        else
            mark = fixed_frame(mark_size, mark_size, {
                bordersize = math.max(1, UiScale.line("thick")), padding = 0, radius = math.floor(mark_size / 2),
                background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK,
            }, Widget:new{dimen = Geom:new{w = 1, h = 1}})
        end
        marks[#marks + 1] = CenterContainer:new{dimen = Geom:new{w = cell_w, h = mark_h}, mark}
        labels[#labels + 1] = Ui.textbox(DASH_WEEKDAY[index], cell_w, label_h,
            Tokens.tf("calendar.weekday"), {
                bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
            })
        if index < 7 then
            marks[#marks + 1] = HorizontalSpan:new{width = gap}
            labels[#labels + 1] = HorizontalSpan:new{width = gap}
        end
    end
    return VerticalGroup:new{align = "left", marks, labels}
end


local function dashboard_stats_card(title, stats, width, height, callback, expanded, body_callback)
    stats = type(stats) == "table" and stats or {}
    local pad = math.max(UiScale.dp(5, 4, 8), math.floor(math.min(width, height) * .025))
    local inner_w = math.max(1, width - pad * 2)
    local inner_h = math.max(1, height - pad * 2)
    local title_h = math.max(UiScale.dp(20, 18, 28), math.floor(inner_h * .17))
    local caption_h = math.max(UiScale.dp(17, 15, 23), math.floor(inner_h * .13))
    local main_h = math.max(UiScale.dp(30, 27, 42), math.floor(inner_h * .25))
    local secondary_h = math.max(UiScale.dp(18, 16, 25), math.floor(inner_h * .15))
    local checks_h = math.max(1, inner_h - title_h - caption_h - main_h - secondary_h)

    local available = stats.available ~= false and tonumber(stats.total_seconds) ~= nil
    local main_text = available and dashboard_duration(stats.total_seconds) or "--"
    local caption = available and "本周阅读" or tostring(stats.message or "暂无阅读数据")
    local secondary = ""
    if available then
        if tostring(stats.kind or "") == "local" then
            secondary = "今日 " .. dashboard_short_duration(stats.today_seconds or 0)
            if tonumber(stats.today_pages) then secondary = secondary .. " · " .. tostring(math.floor(stats.today_pages + .5)) .. "页" end
            if expanded==true then
                if tonumber(stats.average_seconds) then secondary = secondary .. " · 日均 " .. dashboard_short_duration(stats.average_seconds) end
                if tonumber(stats.read_days) then secondary = secondary .. " · 本周 " .. tostring(math.floor(stats.read_days + .5)) .. "天" end
            end
        else
            secondary = "今日 " .. dashboard_short_duration(stats.today_seconds or 0)
            if tonumber(stats.average_seconds) then secondary = secondary .. " · 日均 " .. dashboard_short_duration(stats.average_seconds) end
            if expanded==true and tonumber(stats.read_days) then
                secondary = secondary .. " · 本周 " .. tostring(math.floor(stats.read_days + .5)) .. "天"
            end
        end
    end

    local body = VerticalGroup:new{align = "left",
        Ui.textbox(tostring(title or "阅读数据") .. " ›", inner_w, title_h,
            Tokens.tf("dash.title"), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
        Ui.textbox(caption, inner_w, caption_h,
            Tokens.tf("dash.caption"), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
        Ui.textbox(main_text, inner_w, main_h,
            Tokens.tf("dash.value"), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
        Ui.textbox(secondary, inner_w, secondary_h,
            Tokens.tf("dash.secondary"), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
    }
    if available and checks_h >= UiScale.dp(25, 22, 34) then
        body[#body + 1] = dashboard_week_cells(stats, inner_w, checks_h)
    else
        body[#body + 1] = Widget:new{dimen = Geom:new{w = inner_w, h = checks_h}}
    end

    local card = fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = Tokens.rd("lg", 6, 15),
        padding = pad, background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_GRAY,
    }, body)
    if type(body_callback) == "function" and type(callback) == "function" then
        -- 卡片分两个热区：标题「本地阅读 ›」仍进本地书架；
        -- 下面的时长/今日/打卡等数据区进阅读记录，不再整卡都跳本地书架。
        local root = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
        root[1] = card
        root[2] = Cards.tappable(width, math.max(1, pad + title_h),
            Widget:new{dimen = Geom:new{w = width, h = 1}}, callback)
        local body_y = pad + title_h
        root[3] = Cards.OffsetContainer:new{x_off = 0, y_off = body_y,
            Cards.tappable(width, math.max(1, height - body_y),
                Widget:new{dimen = Geom:new{w = width, h = 1}}, body_callback)}
        return root
    end
    return Cards.tappable(width, height, card, callback)
end


function M._build_landscape_sections(self, children, m, ctx)
    local x, y, w, gap, bottom = ctx.x, ctx.y, ctx.w, ctx.gap, ctx.bottom
    local actions, action_h = ctx.actions, ctx.action_h
    local tabs_h, subtabs_h = ctx.tabs_h, ctx.subtabs_h
    local books, title, section_h = ctx.books, ctx.title, ctx.section_h
    local section_pad_y = ctx.section_pad_y or 0
    local build_static, build_section = ctx.build_static, ctx.build_section
    local compact = ctx.compact
if #actions > 0 and y + action_h < bottom then
    if build_static then self:_add(children, x, y, Cards.action_bar(actions, w, action_h)) end
    y = y + action_h + gap
end
local available_h = math.max(1, bottom - y)
local hero_w = math.max(UiScale.dp(205, 180, 300), math.floor(w * .245))
local dashboard_visible=self.opts.show_clock_card~=false or self.opts.show_weread_stats~=false or self.opts.show_local_stats~=false
local dashboard_w = dashboard_visible and math.max(UiScale.dp(205, 180, 300), math.floor(w * .245)) or 0
local dashboard_x = x + hero_w + gap
local shelf_x = dashboard_x + (dashboard_visible and dashboard_w + gap or 0)
local shelf_w = math.max(1, w - hero_w - (dashboard_visible and dashboard_w + gap * 2 or gap))
if build_static then
    local shelf_sy = y + (tabs_h > 0 and (tabs_h + math.max(3, math.floor(gap * .35))) or 0)
    if subtabs_h > 0 then shelf_sy = shelf_sy + subtabs_h + math.max(2, math.floor(gap * .25)) end
    if section_h > 0 then shelf_sy = shelf_sy + section_pad_y + section_h + section_pad_y + math.max(6, math.floor(gap * .70)) end
    local shelf_footer_h = math.max(34, math.min(44, math.floor(available_h * .10)))
    local shelf_grid_h = math.max(1, bottom - shelf_sy - shelf_footer_h)
    local _, _, _, _, shelf_card_w, shelf_card_h = self:_grid_geometry(m, shelf_w, shelf_grid_h, #books, 2)
    local shelf_cover_w, shelf_cover_h = Cards.shelf_cover_target_size(shelf_card_w, shelf_card_h, 1.0)
    if self.opts.hero then
        self:_add(children, x, y, Cards.hero_card(self.opts.hero, hero_w, available_h, self.opts.hero.on_tap, compact, self.opts.on_hold_book, shelf_cover_w, shelf_cover_h,self.opts.show_shelf_covers~=false))
    else
        self:_add(children, x, y, Cards.welcome_card(hero_w, available_h, self.opts.on_empty_account))
    end
    local dash_gap = math.max(UiScale.dp(3, 3, 6), math.floor(gap * .72)); local outer_inset=Cards.home_card_outer_inset()
    local dashboard_y=y+outer_inset; local dashboard_h=math.max(1,available_h-outer_inset*2)
    local show_weread=self.opts.show_weread_stats~=false
    local show_local=self.opts.show_local_stats~=false
    local stats_count=(show_weread and 1 or 0)+(show_local and 1 or 0)
    local show_clock=self.opts.show_clock_card~=false
    local clock_h=0
    self._dashboard_text_refs={}
    self._dashboard_card_slots={}
    self._dashboard_field_dimens={}
    if show_clock then
        clock_h=stats_count==0 and dashboard_h or math.max(UiScale.dp(66,58,90),math.floor((dashboard_h-dash_gap*2)*.32))
        local clock_card,clock_refs=dashboard_clock_card(dashboard_w,clock_h,
            self.opts.clock_text,self.opts.date_text)
        self:_add(children,dashboard_x,dashboard_y,clock_card)
        self._dashboard_text_refs={clock=clock_refs.time,date=clock_refs.date}
        self._dashboard_field_dimens.clock=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
        self._dashboard_field_dimens.date=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
    end
    if stats_count>0 then
        local stats_y=dashboard_y+(show_clock and clock_h+dash_gap or 0)
        local stats_total_h=math.max(1,dashboard_h-(show_clock and clock_h+dash_gap or 0))
        if stats_count==1 then
            local title=show_weread and "微信读书" or "本地阅读"
            local data=show_weread and self.opts.weread_stats or self.opts.local_stats
            local callback=show_weread and self.opts.on_weread_stats or self.opts.on_local_stats
            local card=dashboard_stats_card(title,data,dashboard_w,stats_total_h,callback,true,self.opts.on_weread_stats)
            self:_add(children,dashboard_x,stats_y,card)
            local slot_key=show_weread and "weread" or "local_stats"
            self._dashboard_card_slots[slot_key]={parent=children,index=#children,x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_total_h,title=title,callback=callback,expanded=true}
            self._dashboard_field_dimens[slot_key]=Geom:new{x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_total_h}
        else
            local stats_h=math.max(1,math.floor((stats_total_h-dash_gap)/2))
            local final_stats_h=math.max(1,stats_total_h-dash_gap-stats_h)
            local weread_card=dashboard_stats_card("微信读书",self.opts.weread_stats,dashboard_w,stats_h,self.opts.on_weread_stats)
            self:_add(children,dashboard_x,stats_y,weread_card)
            self._dashboard_card_slots.weread={parent=children,index=#children,x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h,title="微信读书",callback=self.opts.on_weread_stats}
            self._dashboard_field_dimens.weread=Geom:new{x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h}
            local local_y=stats_y+stats_h+dash_gap
            local local_card=dashboard_stats_card("本地阅读",self.opts.local_stats,dashboard_w,final_stats_h,self.opts.on_local_stats,false,self.opts.on_weread_stats)
            self:_add(children,dashboard_x,local_y,local_card)
            self._dashboard_card_slots.local_stats={parent=children,index=#children,x=dashboard_x,y=local_y,w=dashboard_w,h=final_stats_h,title="本地阅读",callback=self.opts.on_local_stats}
            self._dashboard_field_dimens.local_stats=Geom:new{x=dashboard_x,y=local_y,w=dashboard_w,h=final_stats_h}
        end
    end
end
self.section_dimen = Geom:new{x = shelf_x, y = y, w = shelf_w, h = available_h}
if build_section then
    self:_add(children, shelf_x, y, Cards.category_tabs(self.opts.tabs, shelf_w, tabs_h, self.opts.on_shelf_all))
    local sy = y + tabs_h + math.max(3, math.floor(gap * .35))
    if subtabs_h > 0 then
        self:_add(children, shelf_x, sy, Cards.category_tabs(shelf_subtabs, shelf_w, subtabs_h, nil))
        sy = sy + subtabs_h + math.max(2, math.floor(gap * .25))
    end
    if section_h > 0 then
        sy = sy + section_pad_y
        self:_add(children, shelf_x, sy, Cards.section_header(title, shelf_w, section_h, self.opts.on_shelf_filter, self.opts.on_shelf_source, self.opts.shelf_filter_label, self.opts.on_shelf_title, self.opts.shelf_total or #books))
        sy = sy + section_h + section_pad_y + math.max(6, math.floor(gap * .70))
    end
    -- 0.6.259：与书架页（full_shelf_view 的 footer_h = dp(56,50,74)）同一度量，
    -- 且同样贴住内容区底边（body 底 = 屏高 - margin），两页的 ‹ › 才会纵向同高。
    local footer_h = math.max(34, math.min(UiScale.dp(56, 50, 74), math.floor(available_h * .16)))
    local grid_h = math.max(1, bottom - sy - footer_h)
    if #books > 0 then
        self:_render_grid(children, m, shelf_x, sy, shelf_w, grid_h, books, self.opts.on_open_book, self.opts.on_hold_book, 2)
    else
        self:_add(children, shelf_x, sy, Cards.empty_section(shelf_w, grid_h, self.opts.empty_text or "暂时没有内容", self.opts.on_shelf_all))
    end
    self:_add(children, shelf_x, bottom - footer_h, page_footer(shelf_w, footer_h, self.opts.shelf_page, self.opts.shelf_pages, self.opts.on_shelf_page or function() end, { can_prev = false, can_next = true, show_page = false }))
end
end


function M._portrait_hero_height(self, m, compact)
    local dashboard_visible = self.opts.show_clock_card ~= false
        or self.opts.show_weread_stats ~= false or self.opts.show_local_stats ~= false
    local hero_h
    if not dashboard_visible then
        local has_description = self.opts.hero
            and U.trim(tostring(self.opts.hero.description or self.opts.hero.intro or self.opts.hero.summary or '')) ~= ''
        local ratio = has_description and .245 or .205
        hero_h = compact
            and math.max(UiScale.dp(190, 180, 245), math.min(UiScale.dp(250, 220, 285), math.floor(m.body_h * ratio)))
            or math.max(UiScale.dp(220, 205, 300), math.min(UiScale.dp(290, 265, 340), math.floor(m.body_h * ratio)))
    else
        hero_h = compact
            and math.max(UiScale.dp(238, 215, 292), math.min(UiScale.dp(315, 276, 350), math.floor(m.body_h * .26)))
            or math.max(UiScale.dp(314, 272, 356), math.min(UiScale.dp(372, 326, 410), math.floor(m.body_h * .32)))
    end
    return dashboard_visible, hero_h
end


function M._build_portrait_hero(self, children, m, ctx)
    local x, y, w, gap, bottom = ctx.x, ctx.y, ctx.w, ctx.gap, ctx.bottom
    local compact = ctx.compact
    local actions, action_h = ctx.actions, ctx.action_h
    local tabs_h, subtabs_h = ctx.tabs_h, ctx.subtabs_h
    local books, title, section_h = ctx.books, ctx.title, ctx.section_h
    local section_pad_y = ctx.section_pad_y or 0
    local build_static = ctx.build_static

    local dashboard_visible, hero_h = self:_portrait_hero_height(m, compact)
if y + hero_h < bottom then
    if build_static then
        local hero_w = dashboard_visible
            and math.max(UiScale.dp(250, 215, 350), math.floor((w - gap) * .50)) or w
        local dashboard_x = x + hero_w + gap
        local dashboard_w = math.max(1, w - hero_w - gap)
        local shelf_y = y + hero_h + gap
        if #actions > 0 and shelf_y + action_h < bottom then shelf_y = shelf_y + action_h + gap end
        if shelf_y + tabs_h < bottom then shelf_y = shelf_y + tabs_h + math.max(3, math.floor(gap * .35)) end
        if subtabs_h > 0 and shelf_y + subtabs_h < bottom then shelf_y = shelf_y + subtabs_h + math.max(2, math.floor(gap * .25)) end
        if section_h > 0 and shelf_y + section_h < bottom then shelf_y = shelf_y + section_h + math.max(4, math.floor(gap * .55)) end
        local shelf_footer_h = math.max(36, math.min(48, math.floor(m.body_h * .045)))
        local shelf_grid_h = math.max(1, bottom - shelf_y - shelf_footer_h)
        local _, _, _, _, shelf_card_w, shelf_card_h = self:_grid_geometry(m, w, shelf_grid_h, #books, 2)
        local shelf_cover_w, shelf_cover_h = Cards.shelf_cover_target_size(shelf_card_w, shelf_card_h, 1.0)
        if self.opts.hero then
            if dashboard_visible then
                self:_add(children, x, y, Cards.hero_card(self.opts.hero, hero_w, hero_h, self.opts.hero.on_tap, compact,
                    self.opts.on_hold_book, shelf_cover_w, shelf_cover_h,self.opts.show_shelf_covers~=false))
            else
                self:_add(children, x, y, Cards.hero_card_classic(self.opts.hero, hero_w, hero_h,
                    self.opts.hero.on_tap, self.opts.on_hold_book, self.opts.show_shelf_covers~=false,
                    self.opts.embedded_stats_mode or 'both',self.opts.weread_stats,self.opts.local_stats,
                    self.opts.on_weread_stats,self.opts.on_local_stats))
            end
        else
            self:_add(children, x, y, Cards.welcome_card(hero_w, hero_h, self.opts.on_empty_account))
        end

        local dash_gap = math.max(UiScale.dp(3, 3, 6), math.floor(gap * .72))
        -- beta.26: the visible dashboard uses the same top/bottom inset as
        -- the recent-reading frame, so both outer borders align exactly.
        local outer_inset=Cards.home_card_outer_inset()
        local dashboard_y=y+outer_inset
        local dashboard_h=math.max(1,hero_h-outer_inset*2)
        local show_weread=self.opts.show_weread_stats~=false
        local show_local=self.opts.show_local_stats~=false
        local stats_count=(show_weread and 1 or 0)+(show_local and 1 or 0)
        local show_clock=self.opts.show_clock_card~=false
        local clock_h=0
        self._dashboard_text_refs={}
        self._dashboard_card_slots={}
        self._dashboard_field_dimens={}
        if show_clock then
            clock_h=stats_count==0 and dashboard_h
                or math.max(UiScale.dp(68,60,92),math.floor((dashboard_h-dash_gap)*.29))
            local clock_card,clock_refs=dashboard_clock_card(dashboard_w,clock_h,
                self.opts.clock_text,self.opts.date_text)
            self:_add(children,dashboard_x,dashboard_y,clock_card)
            self._dashboard_text_refs={clock=clock_refs.time,date=clock_refs.date}
            self._dashboard_field_dimens.clock=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
            self._dashboard_field_dimens.date=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
        end
        if stats_count>0 then
            local stats_y=dashboard_y+(show_clock and clock_h+dash_gap or 0)
            local stats_h=math.max(1,dashboard_h-(show_clock and clock_h+dash_gap or 0))
            if stats_count==1 then
                local title=show_weread and "微信读书" or "本地阅读"
                local data=show_weread and self.opts.weread_stats or self.opts.local_stats
                local callback=show_weread and self.opts.on_weread_stats or self.opts.on_local_stats
                local card=dashboard_stats_card(title,data,dashboard_w,stats_h,callback,true,self.opts.on_weread_stats)
                self:_add(children,dashboard_x,stats_y,card)
                local slot_key=show_weread and "weread" or "local_stats"
                self._dashboard_card_slots[slot_key]={parent=children,index=#children,x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h,title=title,callback=callback,expanded=true}
                self._dashboard_field_dimens[slot_key]=Geom:new{x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h}
            else
                local pair_gap=dash_gap
                local weread_w=math.max(1,math.floor((dashboard_w-pair_gap)/2))
                local local_w=math.max(1,dashboard_w-pair_gap-weread_w)
                local local_x=dashboard_x+weread_w+pair_gap
                local weread_card=dashboard_stats_card("微信读书",self.opts.weread_stats,weread_w,stats_h,self.opts.on_weread_stats)
                self:_add(children,dashboard_x,stats_y,weread_card)
                self._dashboard_card_slots.weread={parent=children,index=#children,x=dashboard_x,y=stats_y,w=weread_w,h=stats_h,title="微信读书",callback=self.opts.on_weread_stats}
                self._dashboard_field_dimens.weread=Geom:new{x=dashboard_x,y=stats_y,w=weread_w,h=stats_h}
                local local_card=dashboard_stats_card("本地阅读",self.opts.local_stats,local_w,stats_h,self.opts.on_local_stats,false,self.opts.on_weread_stats)
                self:_add(children,local_x,stats_y,local_card)
                self._dashboard_card_slots.local_stats={parent=children,index=#children,x=local_x,y=stats_y,w=local_w,h=stats_h,title="本地阅读",callback=self.opts.on_local_stats}
                self._dashboard_field_dimens.local_stats=Geom:new{x=local_x,y=stats_y,w=local_w,h=stats_h}
            end
        end
    end
    y = y + hero_h + gap
end
    return y
end


function M._build_sections(self, children, m, compact, mode)
    local build_static = mode ~= "section"
    local build_section = mode ~= "static"
    local x, y, w, gap = m.margin, m.body_y, m.content_w, m.gap
    local bottom = m.body_y + m.body_h
    local notice = (self.opts.alerts or {})[1] or self.opts.download_notice
    if notice then
        local h = math.max(42, math.min(52, math.floor(m.body_h * .07)))
        if build_static then self:_add(children, x, y, Cards.notice_strip(notice, w, h)) end
        y = y + h + gap
    end

    local action_h = math.max(UiScale.dp(58, 54, 76), math.min(UiScale.dp(76, 64, 86), math.floor(m.body_h * .070)))
    local actions = self.opts.home_actions or {}
    -- 没有分类页签时不要占位：以前空 tabs 仍留一行高度 + 缝隙，
    -- 表现就是「中部操作行下面空一大块才到我的书架」。
    local tabs_list = self.opts.tabs or {}
    local tabs_h = #tabs_list > 0
        and math.max(UiScale.dp(34, 31, 44), math.min(UiScale.dp(46, 37, 52), math.floor(m.body_h * .050)))
        or 0
    local shelf_subtabs = self.opts.shelf_subtabs or {}
    -- A second shelf-level selector is used by 本地书库 only. The root row is
    -- hidden when only one view is enabled; inside a child folder one compact
    -- breadcrumb row remains so the user can go back without leaving Home.
    local subtabs_h = #shelf_subtabs > 0
        and math.max(UiScale.dp(29, 26, 39), math.min(UiScale.dp(38, 32, 45), math.floor(m.body_h * .041)))
        or 0
    local books = self.opts.shelf_books or {}
    local title = tostring(self.opts.shelf_title or "")
    -- 标题行高度加大、上下留白更足：原来 title 行高偏小、字号偏细，
    -- 在 KPW3 上「我的书架」夹在操作栏和封面之间显得拥挤。加高后文字垂直居中，
    -- 视觉上和上下区域拉开距离；标题文字本身可点进书架页。
    -- 0.6.224：用户反馈「我的书架」这行离上下区域太近。进一步加高标题行，
    -- 并在行上下各留一段呼吸间距；高度按屏高自适应，避免小屏挤压书架网格。
    local section_h = title ~= "" and math.max(UiScale.dp(36, 32, 46), math.min(UiScale.dp(46, 40, 56), math.floor(m.body_h * .048))) or 0
    local section_pad_y = section_h > 0 and math.max(UiScale.dp(4, 3, 6), math.floor(gap * .35)) or 0

    local ctx = {
        x = x, y = y, w = w, gap = gap, bottom = bottom,
        actions = actions, action_h = action_h, tabs_h = tabs_h,
        subtabs_h = subtabs_h, books = books, title = title,
        section_h = section_h, build_static = build_static,
        section_pad_y = section_pad_y,
        build_section = build_section, compact = compact,
    }
    if not m.portrait then
        self:_build_landscape_sections(children, m, ctx)
        return
    end
    y = self:_build_portrait_hero(children, m, ctx)
if #actions > 0 and y + action_h < bottom then
    if build_static then self:_add(children, x, y, Cards.action_bar(actions, w, action_h)) end
    y = y + action_h + gap
end
self.section_dimen = Geom:new{x = x, y = y, w = w, h = math.max(1, bottom - y)}
if not build_section then return end
if tabs_h > 0 and y + tabs_h < bottom then
    self:_add(children, x, y, Cards.category_tabs(self.opts.tabs, w, tabs_h, self.opts.on_shelf_all))
    y = y + tabs_h + math.max(3, math.floor(gap * .35))
end
if subtabs_h > 0 and y + subtabs_h < bottom then
    self:_add(children, x, y, Cards.category_tabs(shelf_subtabs, w, subtabs_h, nil))
    y = y + subtabs_h + math.max(2, math.floor(gap * .25))
end
if section_h > 0 and y + section_pad_y + section_h < bottom then
    y = y + section_pad_y
    self:_add(children, x, y, Cards.section_header(title, w, section_h, self.opts.on_shelf_filter, self.opts.on_shelf_source, self.opts.shelf_filter_label, self.opts.on_shelf_title, self.opts.shelf_total or #books))
    y = y + section_h + section_pad_y + math.max(6, math.floor(gap * .70))
end
-- 0.6.259：同书架页度量（见上），保证首页与「我的书架」翻页箭头同高
local footer_h = math.max(36, math.min(UiScale.dp(56, 50, 74), math.floor(m.body_h * .10)))
local grid_h = math.max(1, bottom - y - footer_h)
if #books > 0 then
    local sp = Perf.seg("home_build")
    self:_render_grid(children, m, x, y, w, grid_h, books, self.opts.on_open_book, self.opts.on_hold_book, 2)
    sp("grid")
else
    self:_add(children, x, y, Cards.empty_section(w, grid_h, self.opts.empty_text or "暂时没有内容", self.opts.on_shelf_all))
end
self:_add(children, x, bottom - footer_h, page_footer(w, footer_h, self.opts.shelf_page, self.opts.shelf_pages, self.opts.on_shelf_page or function() end, { can_prev = false, can_next = true, show_page = false }))
end


function M._section_cache_id(self, opts)
    opts=opts or self.opts or {}
    local key=tostring(opts.section_cache_key or "")
    local revision=tostring(opts.section_revision or "")
    if key=="" or revision=="" then return nil end
    return key.."|"..revision
end


function M._clear_inactive_section_cache(self)
    local cache=self._section_layer_cache
    if type(cache)~="table" then return end
    for _,entry in pairs(cache) do
        local layer=type(entry)=="table" and entry.layer or nil
        if layer and layer~=self._section_layer and layer.free then Cards.guard(layer.free,layer) end
    end
    self._section_layer_cache=nil
    self._section_cache_clock=0
end


function M._remember_section_layer(self, cache_id,layer,region,slots)
    if not cache_id or not layer then return end
    self._section_layer_cache=type(self._section_layer_cache)=="table" and self._section_layer_cache or {}
    -- One logical view keeps only its newest revision. Cover/progress/header
    -- mutations must not accumulate whole rendered Home layers.
    local logical=tostring(cache_id):match("^(.*)|[^|]+$") or tostring(cache_id)
    for id,entry in pairs(self._section_layer_cache) do
        local other=tostring(id):match("^(.*)|[^|]+$") or tostring(id)
        if id~=cache_id and other==logical then
            self._section_layer_cache[id]=nil
            if entry.layer and entry.layer~=self._section_layer and entry.layer.free then Cards.guard(entry.layer.free,entry.layer) end
        end
    end
    self._section_cache_clock=(tonumber(self._section_cache_clock) or 0)+1
    self._section_layer_cache[cache_id]={
        layer=layer,region=region and region:copy() or nil,slots=slots,used=self._section_cache_clock,
    }
    local count=0
    for _ in pairs(self._section_layer_cache) do count=count+1 end
    -- 每层缓存是一整块屏幕大小的图层（1072x1448 @32bpp ≈ 6MB），
    -- 低内存设备只保留当前节，切节时重排一次换取内存。
    local max_layers=math.max(1,tonumber(Memory.section_cache_layers()) or tonumber(Config.HOME_SECTION_CACHE_LAYERS) or 3)
    while count>max_layers do
        local oldest_id,oldest_entry
        for id,entry in pairs(self._section_layer_cache) do
            if entry.layer~=self._section_layer
                and (not oldest_entry or (tonumber(entry.used) or 0)<(tonumber(oldest_entry.used) or 0)) then
                oldest_id,oldest_entry=id,entry
            end
        end
        if not oldest_id then break end
        self._section_layer_cache[oldest_id]=nil
        if oldest_entry.layer and oldest_entry.layer.free then Cards.guard(oldest_entry.layer.free,oldest_entry.layer) end
        count=count-1
    end
end


M.shelf_book_key = shelf_book_key

M.page_footer = page_footer

M.dashboard_clock_card = dashboard_clock_card

M.dashboard_duration = dashboard_duration

M.dashboard_short_duration = dashboard_short_duration

M.dashboard_week_cells = dashboard_week_cells

M.dashboard_stats_card = dashboard_stats_card

return M
