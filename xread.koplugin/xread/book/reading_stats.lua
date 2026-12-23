local Safe = require("xread.core.err").scope("readingstats")
local Layout = require("xread.uikit.layout")   -- 0.6.232：布局统一实现
-- xread.koplugin/xread/book/reading_stats.lua
-- 阅读记录（Overall 统计弹窗，自绘统计页样式）：
-- Week / Month / Year / Total 四个范围、总时长与四项小统计、
-- 阅读时长趋势柱状图、读得最多的书 Top 榜。
-- 数据：KOReader 自带 statistics.sqlite3 + 插件自己的阅读会话记录（兜底）。
local UICommon        = require("xread.uikit.ui_common"); local Perf = require("xread.core.perf"); local Repaint         = require("xread.uikit.repaint")
local Prims           = require("xread.uikit.ui_primitives"); local Blitbuffer      = require("ffi/blitbuffer"); local Geom            = require("ui/geometry")
local Font            = require("ui/font"); local Device          = require("device"); local Paths           = require("xread.core.paths")
local BookFilter      = require("xread.data.book_filter"); local TextWidget      = require("ui/widget/textwidget"); local FrameContainer  = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer"); local VerticalGroup   = require("ui/widget/verticalgroup"); local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan"); local VerticalSpan    = require("ui/widget/verticalspan"); local LineWidget      = require("ui/widget/linewidget")
local Widget          = require("ui/widget/widget"); local InputContainer  = require("ui/widget/container/inputcontainer")
local _               = require("gettext")
local T               = require("ffi/util").template; local UiKit = require("xread.uikit.ui_kit")
local StatsData = require("xread.book.reading_stats_data").setup{ Safe = Safe, Paths = Paths, BookFilter = BookFilter }
local ReadingStats = InputContainer:extend{ _xread_owned = true }
local scaled = UiKit.scaled
local clamp = require("xread.core.metrics").clamp
local fillRound = UiKit.fill_round
local function fmtDuration(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h > 0 then return T(_("%1 h %2 min"), tostring(h), tostring(m)) end
    return T(_("%1 min"), tostring(m))
end
-- ---------- 数据 ----------
function ReadingStats.record(book_name, seconds) return StatsData.record(book_name, seconds) end
local inRange, bucketize = StatsData.inRange, StatsData.bucketize
-- ---------- 自绘小部件 ----------
local BarChart = Widget:extend{ width = nil, height = nil, bars = nil, max_value = 1 }
function BarChart:getSize()
    return Geom:new{ w = self.width, h = self.height }
end
function BarChart:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    local bars = self.bars or {}
    local n = math.max(1, #bars)
    local slot = self.width / n
    local bw = math.min(slot * 0.52, scaled(46))
    local base_y = y + self.height - 1
    bb:paintRect(x, base_y, self.width, 1, Blitbuffer.COLOR_GRAY_D)
    for i, b in ipairs(bars) do
        local value = tonumber(b.value) or 0
        local bh = math.floor((value / math.max(1, self.max_value)) * (self.height - scaled(8)))
        if value > 0 and bh < scaled(3) then bh = scaled(3) end
        if bh > 0 then
            local bx = x + math.floor((i - 0.5) * slot - bw / 2)
            bb:paintRect(bx, base_y - bh, math.floor(bw), bh, Blitbuffer.COLOR_GRAY_4)
        end
    end
end
local BarLine = Widget:extend{ width = nil, height = nil, ratio = 0 }
function BarLine:getSize()
    return Geom:new{ w = self.width, h = self.height }
end
function BarLine:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    fillRound(bb, x, y, self.width, self.height, Blitbuffer.COLOR_GRAY_D, self.height / 2)
    local w = math.floor(self.width * clamp(self.ratio or 0, 0, 1))
    if w > 0 then
        fillRound(bb, x, y, w, self.height, Blitbuffer.COLOR_GRAY_4, self.height / 2)
    end
end
local TapBox = Prims.TapBox
local function smallCard(w, h, inner)
    local pad = scaled(8)
    -- 0.7.37：卡片高度以内容实测高度为下限，避免固定高度小于排版高度时
    -- 边框/分隔线穿进正文（阅读记录概览卡曾出现「读过/读完/阅读」压在下边框上）。
    local needed = inner:getSize().h + 2 * (pad + 1)
    if not h or h < needed then h = needed end
    return FrameContainer:new{
        bordersize = 1, radius = scaled(10),
        color = Blitbuffer.COLOR_GRAY_D,
        background = Blitbuffer.COLOR_WHITE,
        padding = pad, margin = 0,
        width = w, height = h,
        inner,
    }
end
-- ---------- 布局 ----------
function ReadingStats.computeLayout(top_count)
    -- 0.6.232：实现在 xread/uikit/layout.lua（Layout.stats），这里只保留入口。
    return Layout.stats(top_count)
end
local loadData = StatsData.loadData
function ReadingStats.getHomeStats() return StatsData.getHomeStats() end
function ReadingStats:init()
    Perf.begin("stats_init")
    -- 0.7.71：全屏白页：墨水屏用清底模式（[partial]）显示/关闭，避免整屏 full 黑闪；
    -- 同时声明为首页遮挡页，首页后台统计刷新不会在阅读记录页上再闪一块局部更新。
    self._xread_refresh_mode = Repaint.panel_mode()
    self._xread_home_occluder = true
    -- 默认展示「周」：日视图对大部分人只有今天一根柱子，周视图才能看出这周读了多少
    self.tab = "Week"
    self.data = loadData()
    local ranked_count = 0
    for _n in pairs(self.data.books or {}) do ranked_count = ranked_count + 1 end
    local L = ReadingStats.computeLayout(ranked_count)
    self.L = L
    self.dimen = Geom:new{ x = 0, y = 0, w = L.screen_w, h = L.screen_h }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    -- 关闭按钮与其它弹出页统一：纯黑 ✕、贴到卡片边框内侧
    local close_w = UICommon.closeButtonSize()
    local close_mark = UICommon.closeButtonAtEdge(
        function() self:close() end, L.pad)
    -- 标题按实际宽度算 span（原来写死 scaled(90)，实际字宽更大，
    -- 会把 ✕ 顶出卡片边框）
    local title_tw = TextWidget:new{
        text = _("阅读记录"),
        face = Font:getFace("tfont", scaled(19)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local header = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = L.inner_w, height = L.header_h,
        CenterContainer:new{
            dimen = Geom:new{ w = L.inner_w, h = L.header_h },
            HorizontalGroup:new{
                align = "center",
                -- 与页签/卡片边框左对齐：页签行居中后左右各留约 16，标题同步内缩
                HorizontalSpan:new{ width = scaled(9) },
                title_tw,
                HorizontalSpan:new{ width = math.max(0, L.inner_w - title_tw:getSize().w - close_w - scaled(9)) },
                close_mark,
            },
        },
    }
    self.tabs_frame = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = L.inner_w, height = L.tabs_h,
    }
    self.content_frame = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = L.inner_w, height = L.content_h,
    }
    self.tabs_frame[1] = self:buildTabs()
    self.content_frame[1] = self:buildContent()
    local card = FrameContainer:new{
        bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        padding = 0, margin = 0,
        width = L.card_w, height = L.card_h,
        VerticalGroup:new{
            align = "left",
            VerticalSpan:new{ width = scaled(8) },
            HorizontalGroup:new{ HorizontalSpan:new{ width = L.pad }, header },
            HorizontalGroup:new{ HorizontalSpan:new{ width = L.pad }, self.tabs_frame },
            HorizontalGroup:new{ HorizontalSpan:new{ width = L.pad }, self.content_frame },
            VerticalSpan:new{ width = scaled(8) },
        },
    }
    self._card = card
    self[1] = card
    -- 0.7.93：整屏弹出的空白关闭必须绕过 Tap 事件广播（否则会误触第一个页签/按钮）。
    self.ges_events = {}
    Perf.finish("stats_init", "books=" .. tostring(ranked_count))
end
function ReadingStats:buildTabs()
    local L = self.L
    local names = { "Day", "Week", "Month", "Year", "Total" }
    local labels = { _("日"), _("周"), _("月"), _("年"), _("全部") }
    local w = math.floor(L.inner_w / 5)
    local h = L.tabs_h - scaled(10)
    local row = HorizontalGroup:new{ align = "center" }
    for i = 1, 5 do
        local selected = (names[i] == self.tab)
        local item = FrameContainer:new{
            bordersize = 1, radius = scaled(6),
            color = selected and Blitbuffer.COLOR_GRAY_4 or Blitbuffer.COLOR_GRAY_D,
            background = selected and Blitbuffer.COLOR_GRAY_4 or Blitbuffer.COLOR_WHITE,
            padding = 0, margin = 0,
            width = w, height = h,
            CenterContainer:new{
                dimen = Geom:new{ w = w, h = h },
                TextWidget:new{
                    text = labels[i],
                    face = Font:getFace("cfont", scaled(14)),
                    fgcolor = selected and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
                },
            },
        }
        local name = names[i]
        row[#row + 1] = TapBox:new{
            widget = item, width = w, height = h,
            callback = function() self:setTab(name) end,
        }
    end
    return row
end
function ReadingStats:setTab(tab)
    if self.tab == tab then return end
    self.tab = tab
    self:rebuild()
end
function ReadingStats:rebuild()
    self.tabs_frame[1] = self:buildTabs()
    self.content_frame[1] = self:buildContent()
    -- 切 tab 仅重建页签+内容区，panel_mode 局部清底，避免整屏 full 黑闪（旧代码刷整卡区域）。
    local L = self.L
    if L and L.left and L.top and L.inner_w and L.header_h then
        local safety = 4
        local top = (L.top or 0) + scaled(8) + L.header_h
        local region = {
            x = math.max(0, (L.left or 0) + L.pad - safety),
            y = math.max(0, top - safety),
            w = math.min(self.dimen.w, L.inner_w + 2 * safety),
            h = math.min(self.dimen.h, L.tabs_h + L.content_h + 2 * safety),
        }
        Repaint.paint("reading_stats.tab", Repaint.panel_mode(), region)
    else
        Repaint.setDirty(self, Repaint.panel_mode())
    end
end
function ReadingStats:buildContent()
    local L = self.L
    -- smallCard 自身有 1px 边框和 8 的左右内边距：卡内内容宽度必须减去这部分，
    -- 否则底部排行条和分隔线会溢出卡片右边缘（阅读记录页右侧不齐的主因）。
    local card_inner_w = L.inner_w - 2 * (scaled(8) + 1)
    local data = self.data or {}
    local days = data.days or {}
    local books = data.books or {}
    local now = os.time()
    -- 总时长 / 阅读天数（随范围变化）
    local total_sec, day_count = 0, 0
    for k, v in pairs(days) do
        if inRange(k, self.tab, now) then
            total_sec = total_sec + (tonumber(v) or 0)
            day_count = day_count + 1
        end
    end
    local book_count = 0
    for _n in pairs(books) do book_count = book_count + 1 end
    -- 总览卡
    local big = TextWidget:new{
        text = fmtDuration(total_sec),
        face = Font:getFace("tfont", scaled(26)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local overview_w = card_inner_w
    local stat_items = {
        T(_("读过 %1 本"), tostring(book_count)),
        T(_("读完 %1 本"), tostring(data.finished or 0)),
        T(_("阅读 %1 天"), tostring(day_count)),
    }
    local stat_row = HorizontalGroup:new{ align = "center" }
    local slot = math.floor(overview_w / #stat_items)
    for i = 1, #stat_items do
        stat_row[#stat_row + 1] = CenterContainer:new{
            dimen = Geom:new{ w = slot, h = scaled(26) },
            TextWidget:new{
                text = stat_items[i],
                face = Font:getFace("cfont", scaled(12)),
                fgcolor = Blitbuffer.COLOR_GRAY_3,
                max_width = slot - scaled(4),
            },
        }
    end
    local overview_inner = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            align = "bottom",
            big,
            HorizontalSpan:new{ width = scaled(10) },
            FrameContainer:new{
                bordersize = 0, padding = 0,
                -- bottom 对齐时大字号的下沿留白更多，底部补白把标签抬到同一基线
                padding_bottom = scaled(13),
                TextWidget:new{
                    text = _("总阅读时长"),
                    face = Font:getFace("cfont", scaled(12)),
                    fgcolor = Blitbuffer.COLOR_GRAY_3,
                },
            },
        },
        VerticalSpan:new{ width = scaled(4) },
        TextWidget:new{
            text = T(_("共 %1 天有阅读记录"), tostring(day_count)),
            face = Font:getFace("cfont", scaled(12)),
            fgcolor = Blitbuffer.COLOR_GRAY_3,
        },
        VerticalSpan:new{ width = scaled(6) },
        LineWidget:new{ dimen = Geom:new{ w = overview_w, h = 1 },
                        background = Blitbuffer.COLOR_GRAY_D },
        VerticalSpan:new{ width = scaled(6) },
        stat_row,
    }
    local overview = smallCard(L.inner_w, L.overview_h, overview_inner)
    -- 趋势卡
    local bars = bucketize(days, self.tab)
    local max_value = 1
    for _i, b in ipairs(bars) do
        if (b.value or 0) > max_value then max_value = b.value end
    end
    local chart_w = card_inner_w
    local chart_h = scaled(60)
    local chart = BarChart:new{ width = chart_w, height = chart_h,
                                bars = bars, max_value = max_value }
    local labels = HorizontalGroup:new{ align = "center" }
    local lslot = math.floor(chart_w / math.max(1, #bars))
    for _i, b in ipairs(bars) do
        labels[#labels + 1] = CenterContainer:new{
            dimen = Geom:new{ w = lslot, h = scaled(20) },
            TextWidget:new{
                text = b.label or "",
                face = Font:getFace("cfont", scaled(11)),
                fgcolor = Blitbuffer.COLOR_GRAY_3,
                max_width = lslot - scaled(2),
            },
        }
    end
    local trend_inner = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            TextWidget:new{
                text = _("阅读时长趋势"),
                face = Font:getFace("tfont", scaled(15)),
                fgcolor = Blitbuffer.COLOR_BLACK,
            },
            HorizontalSpan:new{ width = scaled(10) },
            TextWidget:new{
                text = T(_("最高 %1"), fmtDuration(max_value)),
                face = Font:getFace("cfont", scaled(11)),
                fgcolor = Blitbuffer.COLOR_GRAY_3,
            },
        },
        VerticalSpan:new{ width = scaled(6) },
        chart,
        labels,
    }
    local trend = smallCard(L.inner_w, L.trend_h, trend_inner)
    -- 读得最多的书
    local ranked = {}
    for name, b in pairs(books) do
        ranked[#ranked + 1] = { name = name, sec = tonumber(b.sec) or 0 }
    end
    table.sort(ranked, function(a, b) return a.sec > b.sec end)
    local top = {}
    for i = 1, math.min(self.L.top_count or 0, #ranked) do top[i] = ranked[i] end
    local top_max = (top[1] and top[1].sec > 0) and top[1].sec or 1
    local list_title = TextWidget:new{
        text = _("读得最多的书 · 累计"),
        face = Font:getFace("tfont", scaled(15)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local list_inner = VerticalGroup:new{
        align = "left",
        list_title,
        VerticalSpan:new{ width = scaled(5) },
    }
    local row_w = card_inner_w
    -- smallCard 的 padding + 边框；预算用「排名区可用高度」，不再按条目常量硬算
    local pad_px = scaled(8) + 1
    local budget = (L.max_list_h or L.list_h or 0) - 2 * pad_px
    local head_h = list_title:getSize().h + scaled(6)
    if #top == 0 then
        local empty = TextWidget:new{
            text = _("暂无阅读记录，读一会儿书再来看看吧"),
            face = Font:getFace("cfont", scaled(12)),
            fgcolor = Blitbuffer.COLOR_GRAY_3,
        }
        list_inner[#list_inner + 1] = empty
        head_h = head_h + empty:getSize().h
    end
    -- 0.6.291：按实测行高决定放几本，剩余高度均分作行距（上限 L.row_gap）。
    local avail = math.max(0, budget - head_h)
    local rows, used = {}, 0
    for _i, item in ipairs(top) do
        local name = TextWidget:new{
            text = tostring(_i) .. ". " .. item.name,
            face = Font:getFace("cfont", scaled(13)),
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = math.floor(row_w * 0.68),
        }
        local dur = TextWidget:new{
            text = fmtDuration(item.sec),
            face = Font:getFace("cfont", scaled(11)),
            fgcolor = Blitbuffer.COLOR_GRAY_3,
        }
        local row_h = name:getSize().h + scaled(2) + scaled(5) + scaled(5)
        if used + row_h > avail then break end
        used = used + row_h
        rows[#rows + 1] = { name = name, dur = dur, ratio = item.sec / top_max }
    end
    local row_gap = 0
    if #rows > 0 then
        row_gap = math.min(L.row_gap or 0,
            math.max(0, math.floor((avail - used) / #rows)))
    end
    for _i, r in ipairs(rows) do
        list_inner[#list_inner + 1] = VerticalGroup:new{
            align = "left",
            HorizontalGroup:new{
                align = "bottom",
                r.name,
                HorizontalSpan:new{ width = math.max(scaled(6),
                    row_w - r.name:getSize().w - r.dur:getSize().w) },
                r.dur,
            },
            VerticalSpan:new{ width = scaled(2) },
            BarLine:new{ width = row_w - scaled(7), height = scaled(5),
                         ratio = r.ratio },
            -- 行间留白：基础 5 + 自适应出来的 row_gap（0~14dp）
            VerticalSpan:new{ width = scaled(5) + row_gap },
        }
    end
    do
        local AT = package.loaded["xread.core.autotest"]
        if AT and AT.enabled and AT.enabled() then
            AT.log(string.format("stats_fit max_list=%d budget=%d head=%d avail=%d used=%d gap=%d rows=%d title_h=%d",
                L.max_list_h or -1, budget, head_h, avail, used, row_gap, #rows, list_title:getSize().h))
        end
    end
    local list = smallCard(L.inner_w, head_h + used + row_gap * #rows + 2 * pad_px, list_inner)
    return VerticalGroup:new{
        align = "left",
        overview,
        VerticalSpan:new{ width = scaled(12) },
        trend,
        VerticalSpan:new{ width = scaled(12) },
        list,
    }
end
function ReadingStats:paintTo(bb, x, y)
    local L = self.L
    self.dimen.x = x
    self.dimen.y = y
    if self._card then self._card:paintTo(bb, x + L.left, y + L.top) end
end
function ReadingStats:onGesture(ges)
    if ges and ges.ges == "tap" then
        return self:onTap(nil, ges)
    end
    return false
end
function ReadingStats:onTap(_arg, ges)
    -- 0.7.92：阅读记录是整屏弹出页（卡片占满屏幕，没有页外区域），按整屏例外规则
    -- 支持点页面空白区域关闭；页签/关闭按钮等子控件会先消费自己的 Tap，不会走到这里。
    self:close()
    return true
end
function ReadingStats:onClose()
    self:close()
    return true
end
function ReadingStats:close()
    if self._closed then return end
    self._closed = true
    Repaint.cancel_paint("reading_stats.tab")
    Repaint.close(self)
end
return ReadingStats
