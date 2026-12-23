-- xread.koplugin/xread/home/layout_dashboard.lua 0.8.56 架构第四十二批：首页时钟与本地阅读仪表盘卡片渲染装配（setup 注入，零内部 require）。
local Blitbuffer = require("ffi/blitbuffer"); local CenterContainer = require("ui/widget/container/centercontainer"); local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup"); local HorizontalSpan = require("ui/widget/horizontalspan"); local OverlapGroup = require("ui/widget/overlapgroup")
local TextWidget = require("ui/widget/textwidget"); local VerticalGroup = require("ui/widget/verticalgroup"); local Widget = require("ui/widget/widget")
local M = {}; function M.setup(deps)
    local Ui, UiScale, Tokens, Cards, Prims = deps.Ui, deps.UiScale, deps.Tokens, deps.Cards, deps.Prims
    local fixed_frame = Prims.frame
    local methods = {}
local function dashboard_frame(width, height, pad, body)
    return fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = Tokens.rd("lg", 6, 15),
        padding = pad, background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_GRAY,
    }, body)
end
local function dashboard_clock_card(width, height, time_text, date_text)
    local pad = UiScale.dp(8, 7, 13)
    local inner_w = math.max(1, width - pad * 2)
    local inner_h = math.max(1, height - pad * 2)
    local time_h = math.max(UiScale.dp(42, 36, 58), math.floor(inner_h * .62))
    local date_h = math.max(1, inner_h - time_h)
    local time_box = Ui.text(tostring(time_text or "--:--"), inner_w, time_h,
        Tokens.tf("clock.time"), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        })
    local date_box = Ui.textbox(tostring(date_text or ""), inner_w, date_h,
        Tokens.tf("clock.date"), {
            bold = false, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
            height_overflow_show_ellipsis = true,
        })
    local card = dashboard_frame(width, height, pad,
        VerticalGroup:new{align = "center", time_box, date_box})
    return card, {time = time_box[1], date = date_box[1]}
end
local DASH_WEEKDAY = {"一", "二", "三", "四", "五", "六", "日"}
local function duration_parts(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    return math.floor(seconds / 3600), math.floor((seconds % 3600) / 60)
end
local function dashboard_duration(seconds)
    local hours, minutes = duration_parts(seconds)
    if hours > 0 then return tostring(hours) .. "小时" .. tostring(minutes) .. "分" end
    return tostring(minutes) .. "分钟"
end
local function dashboard_short_duration(seconds)
    local hours, minutes = duration_parts(seconds)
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
        labels[#labels + 1] = Ui.text(DASH_WEEKDAY[index], cell_w, label_h,
            Tokens.tf("calendar.weekday"), {
                bold = false, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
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
    -- 0.7.36：这些字段语义都是单行短文本（时间/同步/电量/星期/统计标题与主值），
    -- 用 TextWidget 直出，避免 TextBoxWidget 多行排版整条路径；首页构建少 14 个 TextBoxWidget。
    local caption_widget
    if available then
        local mark_w = UiScale.dp(3, 2, 4)
        local gap = UiScale.dp(4, 3, 6)
        local caption_text = TextWidget:new{
            text = caption, face = Tokens.tf("dash.caption"), bold = false,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = math.max(1, inner_w - mark_w - gap),
        }
        local mark_h = UiScale.dp(10, 9, 13)
        local mark_top = math.max(0, math.floor((caption_h - mark_h) / 2))
        local caption_row = HorizontalGroup:new{align = "center"}
        caption_row[#caption_row + 1] = OverlapGroup:new{
            dimen = Geom:new{w = mark_w, h = caption_h}, allow_mirroring = false,
            Cards.OffsetContainer:new{
                x_off = 0, y_off = mark_top,
                fixed_frame(mark_w, mark_h, {bordersize = 0, background = Blitbuffer.COLOR_GRAY_4}),
            },
        }
        caption_row[#caption_row + 1] = HorizontalSpan:new{width = gap}
        caption_row[#caption_row + 1] = caption_text
        caption_widget = Ui.align(caption_row, inner_w, caption_h, "left", "center")
    else
        caption_widget = Ui.text(caption, inner_w, caption_h,
            Tokens.tf("dash.caption"), {
                bold = false, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
            })
    end
    local body = VerticalGroup:new{align = "left",
        Ui.text(tostring(title or "阅读数据") .. " ›", inner_w, title_h,
            Tokens.tf("dash.title"), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
            }),
        caption_widget,
        Ui.text(main_text, inner_w, main_h,
            Tokens.tf("dash.value"), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
            }),
        Ui.textbox(secondary, inner_w, secondary_h,
            Tokens.tf("dash.secondary"), {
                bold = false, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
    }
    if available and checks_h >= UiScale.dp(25, 22, 34) then
        body[#body + 1] = dashboard_week_cells(stats, inner_w, checks_h)
    else
        body[#body + 1] = Widget:new{dimen = Geom:new{w = inner_w, h = checks_h}}
    end
    local card = dashboard_frame(width, height, pad, body)
    if type(body_callback) == "function" and type(callback) == "function" then
        -- 卡片分两个热区：标题「本地阅读 ›」仍进本地书架；
        -- 下面的时长/今日/打卡等数据区进阅读记录，不再整卡都跳本地书架。
        -- 0.6.296：改用「单一输入宿主 + 按 y 坐标分流」，不再叠两个 TapBox
        -- （OverlapGroup 里叠放的可点区域在旧 Kindle/模拟器上只有最后一块能收到
        --  tap，标题区实际点不动）。与 hero_card_classic 的 on_card_tap 同一口径。
        local title_band = math.max(1, pad + title_h)
        local function on_card_tap(anchor, ges)
            local pos = ges and ges.pos
            if pos and anchor and tonumber(anchor.y) and tonumber(pos.y) then
                if (pos.y - anchor.y) < title_band then
                    callback()
                else
                    body_callback()
                end
                return
            end
            callback()
        end
        return Cards.tappable(width, height, card, on_card_tap)
    end
    return Cards.tappable(width, height, card, callback)
end
function methods.build_dashboard(self, children, x, y, w, h, gap, clock_min, clock_ratio, gap_factor)
    local dash_gap = math.max(UiScale.dp(3, 3, 6), math.floor(gap * .72))
    local outer_inset = Cards.home_card_outer_inset()
    local dashboard_y = y + outer_inset
    local dashboard_h = math.max(1, h - outer_inset * 2)
    local show_local = self.opts.show_local_stats ~= false
    local stats_count = show_local and 1 or 0
    local show_clock = self.opts.show_clock_card ~= false
    local clock_h = 0
    self._dashboard_text_refs = {}
    self._dashboard_card_slots = {}
    self._dashboard_field_dimens = {}
    if show_clock then
        clock_h = stats_count == 0 and dashboard_h
            or math.max(clock_min, math.floor((dashboard_h - dash_gap * gap_factor) * clock_ratio))
        local clock_card, clock_refs = dashboard_clock_card(w, clock_h,
            self.opts.clock_text, self.opts.date_text)
        self:_add(children, x, dashboard_y, clock_card)
        self._dashboard_text_refs = {clock = clock_refs.time, date = clock_refs.date}
        self._dashboard_field_dimens.clock = Geom:new{x = x, y = dashboard_y, w = w, h = clock_h}
        self._dashboard_field_dimens.date = Geom:new{x = x, y = dashboard_y, w = w, h = clock_h}
    end
    if stats_count > 0 then
        -- 0.6.294：仪表盘只剩「本地阅读」一张卡（外部阅读来源的统计卡已整体移除）。
        local stats_y = dashboard_y + (show_clock and clock_h + dash_gap or 0)
        local stats_h = math.max(1, dashboard_h - (show_clock and clock_h + dash_gap or 0))
        local card = dashboard_stats_card("本地阅读", self.opts.local_stats, w, stats_h,
            self.opts.on_local_stats, true, self.opts.on_stats_page)
        self:_add(children, x, stats_y, card)
        self._dashboard_card_slots.local_stats = {
            parent = children, index = #children, x = x, y = stats_y, w = w, h = stats_h,
            title = "本地阅读", callback = self.opts.on_local_stats, expanded = true,
        }
        self._dashboard_field_dimens.local_stats = Geom:new{x = x, y = stats_y, w = w, h = stats_h}
    end
end
    methods.dashboard_clock_card, methods.dashboard_duration, methods.dashboard_short_duration, methods.dashboard_week_cells, methods.dashboard_stats_card = dashboard_clock_card, dashboard_duration, dashboard_short_duration, dashboard_week_cells, dashboard_stats_card; return methods
end; return M
