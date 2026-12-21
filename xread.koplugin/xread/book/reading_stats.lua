local Safe = require("xread.core.err").scope("readingstats")
local Layout = require("xread.panels.layout")   -- 0.6.232：布局统一实现
-- xread.koplugin/xread/book/reading_stats.lua
-- 阅读记录（Overall 统计弹窗，自绘统计页样式）：
-- Week / Month / Year / Total 四个范围、总时长与四项小统计、
-- 阅读时长趋势柱状图、读得最多的书 Top 榜。
-- 数据：KOReader 自带 statistics.sqlite3 + 插件自己的阅读会话记录（兜底）。
local UICommon        = require("xread.panels.ui_common")
local Perf = require("xread.core.perf")
local Repaint         = require("xread.uikit.repaint")
local Prims           = require("xread.uikit.ui_primitives")
local Blitbuffer      = require("ffi/blitbuffer")
local Geom            = require("ui/geometry")
local Font            = require("ui/font")
local Device          = require("device")
local DataStorage     = require("datastorage")
local Paths           = require("xread.core.paths")
local BookFilter      = require("xread.data.book_filter")
local LuaSettings     = require("luasettings")
local lfs             = require("libs/libkoreader-lfs")
local GestureRange    = require("ui/gesturerange")
local TextWidget      = require("ui/widget/textwidget")
local FrameContainer  = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local VerticalGroup   = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local VerticalSpan    = require("ui/widget/verticalspan")
local LineWidget      = require("ui/widget/linewidget")
local Widget          = require("ui/widget/widget")
local InputContainer  = require("ui/widget/container/inputcontainer")
local logger          = require("logger")
local _               = require("gettext")
local T               = require("ffi/util").template
local UiKit = require("xread.uikit.ui_kit")
-- 分章 TXT 名（贪欢_5 / 妖神记_7）归并成书名
-- 0.6.268（#4）：本插件把每章正文写成 <16 位 stem>_<章号>.html/.cbz，KOReader 统计库里
-- 就留下 d95c06c7ed9d2263 这种哈希标题，混进「读得最多的书」。有 <stem>.name 侧车
-- 就折回真书名，没有就直接剔掉——这些不是书，不参与榜单和「读过 N 本」。
local function stemName(stem)
    local found
    Safe.safe(function()
        local p = Paths.bookDir() .. "/" .. stem .. ".name"
        if lfs.attributes(p, "mode") ~= "file" then return end
        local f = io.open(p, "r")
        if not f then return end
        local line = f:read("*l") or ""
        f:close()
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" then found = line end
    end)
    return found
end
local function normalizeTitle(s)
    s = tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local base = s:match("^(.-)_%d+$")
    if base and base ~= "" then s = base end
    if s:match("^%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x$") then
        return stemName(s) or ""
    end
    return s
end
local function logPath()
    return Paths.bookDir() .. "/reading_log.lua"
end
local function openLog()
    local ok, s = Safe.safe(function() return LuaSettings:open(logPath()) end)
    if ok and s then return s end
    return nil
end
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
function ReadingStats.record(book_name, seconds)
    if not book_name or book_name == "" then return end
    seconds = math.floor(tonumber(seconds) or 0)
    if seconds <= 0 then return end
    local s = openLog()
    if not s then return end
    local key = os.date("%Y-%m-%d")
    local days = s:readSetting("days") or {}
    days[key] = (tonumber(days[key]) or 0) + seconds
    s:saveSetting("days", days)
    local books = s:readSetting("books") or {}
    local b = books[book_name] or { sec = 0 }
    b.sec = (tonumber(b.sec) or 0) + seconds
    b.last = os.time()
    books[book_name] = b
    s:saveSetting("books", books)
    s:flush()
end
local function inRange(key, tab, now)
    local today = os.date("*t", now)
    if tab == "Day" then
        return key == os.date("%Y-%m-%d", now)
    elseif tab == "Week" then
        local t = os.date("%Y-%m-%d", now - 6 * 86400)
        return key >= t
    elseif tab == "Month" then
        return key:sub(1, 7) == string.format("%04d-%02d", today.year, today.month)
    elseif tab == "Year" then
        return key:sub(1, 4) == tostring(today.year)
    end
    return true
end
local function bucketize(days, tab)
    local now = os.time()
    local today = os.date("*t", now)
    local bars = {}
    if tab == "Day" then
        -- 数据按天粒度，日视图用单柱呈现今日总时长
        bars[#bars + 1] = { label = _("今天"), value = days[os.date("%Y-%m-%d", now)] or 0 }
    elseif tab == "Week" then
        for i = 6, 0, -1 do
            local t = now - i * 86400
            local k = os.date("%Y-%m-%d", t)
            bars[#bars + 1] = { label = os.date("%m/%d", t), value = days[k] or 0 }
        end
    elseif tab == "Month" then
        for i = 5, 0, -1 do
            local sum = 0
            for j = 0, 4 do
                sum = sum + (days[os.date("%Y-%m-%d", now - (i * 5 + j) * 86400)] or 0)
            end
            bars[#bars + 1] = {
                label = os.date("%m/%d", now - i * 5 * 86400), value = sum,
            }
        end
    elseif tab == "Year" then
        for m = 1, 12 do
            local sum = 0
            local prefix = string.format("%04d-%02d", today.year, m)
            for k, v in pairs(days) do
                if k:sub(1, 7) == prefix then sum = sum + v end
            end
            bars[#bars + 1] = { label = tostring(m), value = sum }
        end
    else
        local years = {}
        for k, v in pairs(days) do
            local y = k:sub(1, 4)
            years[y] = (years[y] or 0) + v
        end
        local first = today.year - 5
        for y in pairs(years) do
            local n = tonumber(y)
            if n and n < first then first = n end
        end
        for y = first, today.year do
            bars[#bars + 1] = { label = tostring(y), value = years[tostring(y)] or 0 }
        end
        if #bars > 8 then
            local tail = {}
            for i = #bars - 7, #bars do tail[#tail + 1] = bars[i] end
            bars = tail
        end
    end
    return bars
end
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
    -- 0.6.232：实现在 xread/panels/layout.lua（Layout.stats），这里只保留入口。
    return Layout.stats(top_count)
end
local function loadData()
    local books, days = {}, {}
    local notes, highlights = 0, 0
    local db_has_days = false
    -- 1) KOReader 自带阅读统计（真实逐页数据）
    local db_ok, db_err = Safe.safe(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local db = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
        if lfs.attributes(db, "mode") ~= "file" then return end
        local conn = SQ3.open(db)
        local res = conn:exec(
            "SELECT title, notes, highlights, total_read_time, total_read_pages, pages FROM book;")
        if res and res[1] then
            for i = 1, #res[1] do
                local name = normalizeTitle(res[1][i])
                if name ~= "" then
                    local b = books[name] or { sec = 0, read_pages = 0, pages = 0 }
                    b.sec = b.sec + (tonumber(res[4][i]) or 0)
                    b.read_pages = b.read_pages + (tonumber(res[5][i]) or 0)
                    b.pages = b.pages + (tonumber(res[6][i]) or 0)
                    books[name] = b
                    notes = notes + (tonumber(res[2][i]) or 0)
                    highlights = highlights + (tonumber(res[3][i]) or 0)
                end
            end
        end
        local ps = conn:exec("SELECT start_time, duration FROM page_stat_data;")
        if ps and ps[1] then
            for i = 1, #ps[1] do
                local ts, d = tonumber(ps[1][i]) or 0, tonumber(ps[2][i]) or 0
                if ts > 0 and d > 0 then
                    local k = os.date("%Y-%m-%d", ts)
                    days[k] = (days[k] or 0) + d
                end
            end
        end
        conn:close()
    end)
    if not db_ok then logger.warn("xread reading stats db:", tostring(db_err)) end
    for _k in pairs(days) do db_has_days = true break end
    -- 2) 插件自己的会话记录：只补 KOReader 没统计到的日期/书，避免双计
    local s = openLog()
    if s then
        for k, v in pairs(s:readSetting("days") or {}) do
            if not db_has_days or not days[k] then
                days[k] = (days[k] or 0) + (tonumber(v) or 0)
            end
        end
        for k, v in pairs(s:readSetting("books") or {}) do
            if not books[k] then
                books[k] = { sec = tonumber(v.sec) or 0, read_pages = 0, pages = 0 }
            end
        end
    end
    local finished = 0
    -- 阅读记录只保留小说/漫画：过滤视频类条目（按标题关键词黑名单）
    for name in pairs(books) do
        if BookFilter.isVideoTitle(name) then books[name] = nil end
    end
    for _n, b in pairs(books) do
        if b.pages and b.pages > 0 and b.read_pages and b.read_pages >= b.pages then
            finished = finished + 1
        end
    end
    return { books = books, days = days, notes = notes, highlights = highlights,
             finished = finished }
end
-- 0.7.35：首页只需要本周每天的阅读秒数，不再调用 loadData() 扫整库书籍表 +
-- 把全部 page_stat_data 行读进 Lua 逐行 os.date（实测后台统计卡卡顿 ~100ms）。
-- 这里只按时间范围捞本周明细（SQLite 内完成过滤），只把少量行转成日期键。
local function loadWeekDays(now)
    local days, db_has_days = {}, false
    local cutoff = math.max(0, now - 8 * 86400)
    local db_ok, db_err = Safe.safe(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local db = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
        if lfs.attributes(db, "mode") ~= "file" then return end
        local conn = SQ3.open(db)
        local res = conn:exec(string.format(
            "SELECT start_time, duration FROM page_stat_data WHERE start_time > 0 AND start_time >= %d AND duration > 0;",
            cutoff))
        if res and res[1] then
            for i = 1, #res[1] do
                local ts, d = tonumber(res[1][i]) or 0, tonumber(res[2][i]) or 0
                if ts > 0 and d > 0 then
                    local k = os.date("%Y-%m-%d", ts)
                    days[k] = (days[k] or 0) + d
                    db_has_days = true
                end
            end
        end
        conn:close()
    end)
    if not db_ok then logger.warn("xread reading stats week db:", tostring(db_err)) end
    local s = openLog()
    if s then
        for k, v in pairs(s:readSetting("days") or {}) do
            if not db_has_days or not days[k] then
                days[k] = (days[k] or 0) + (tonumber(v) or 0)
            end
        end
    end
    return days
end
-- 首页右侧卡片用：本周（周一起）每天阅读时长汇总。
-- 注意：必须定义在局部函数 loadData / loadWeekDays 之后。
local function getHomeStats()
    local now = os.time()
    local days = loadWeekDays(now)
    local today_key = os.date("%Y-%m-%d")
    local wday = tonumber(os.date("%w")) or 0   -- 0=周日
    local offset_to_monday = (wday == 0) and 6 or (wday - 1)
    local daily = {}
    local total = 0
    local read_days = 0
    for i = 1, 7 do
        local ts = now - (offset_to_monday - (i - 1)) * 86400
        local key = os.date("%Y-%m-%d", ts)
        local sec = tonumber(days[key]) or 0
        local future = ts > now
        daily[i] = { seconds = sec, future = future }
        if not future then
            total = total + sec
            if sec > 0 then read_days = read_days + 1 end
        end
    end
    return {
        available = true,
        kind = "local",
        total_seconds = total,
        today_seconds = tonumber(days[today_key]) or 0,
        average_seconds = math.floor(total / math.max(1, offset_to_monday + 1)),
        read_days = read_days,
        daily = daily,
        threshold = 60,   -- 当天 ≥1 分钟算打卡
    }
end
function ReadingStats.getHomeStats() return getHomeStats() end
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
        face = Font:getFace("tfont", scaled(18)),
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
                    face = Font:getFace("cfont", scaled(13)),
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
    -- 切 tab 时整页白底与标题/关闭按钮不变，只有页签行和内容区换了。卡片实际铺满
    -- 屏幕（Layout.stats 的 card_w=sw、card_h=sh），旧代码用 full 刷「卡片区域」
    -- 等于每次切 tab 都整屏 full 黑闪。这里只刷页签+内容区，并用 panel_mode
    -- （墨水屏 [partial] 清底 / LCD ui），既清残影又不走整屏 full。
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
        face = Font:getFace("tfont", scaled(28)),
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
            dimen = Geom:new{ w = slot, h = scaled(24) },
            TextWidget:new{
                text = stat_items[i],
                face = Font:getFace("cfont", scaled(11)),
                fgcolor = Blitbuffer.COLOR_GRAY_6,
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
                padding_bottom = scaled(14),
                TextWidget:new{
                    text = _("总阅读时长"),
                    face = Font:getFace("cfont", scaled(12)),
                    fgcolor = Blitbuffer.COLOR_GRAY_6,
                },
            },
        },
        VerticalSpan:new{ width = scaled(5) },
        TextWidget:new{
            text = T(_("共 %1 天有阅读记录"), tostring(day_count)),
            face = Font:getFace("cfont", scaled(11)),
            fgcolor = Blitbuffer.COLOR_GRAY_6,
        },
        VerticalSpan:new{ width = scaled(8) },
        LineWidget:new{ dimen = Geom:new{ w = overview_w, h = 1 },
                        background = Blitbuffer.COLOR_GRAY_D },
        VerticalSpan:new{ width = scaled(8) },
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
    local chart_h = scaled(68)
    local chart = BarChart:new{ width = chart_w, height = chart_h,
                                bars = bars, max_value = max_value }
    local labels = HorizontalGroup:new{ align = "center" }
    local lslot = math.floor(chart_w / math.max(1, #bars))
    for _i, b in ipairs(bars) do
        labels[#labels + 1] = CenterContainer:new{
            dimen = Geom:new{ w = lslot, h = scaled(20) },
            TextWidget:new{
                text = b.label or "",
                face = Font:getFace("cfont", scaled(10)),
                fgcolor = Blitbuffer.COLOR_GRAY_6,
                max_width = lslot - scaled(2),
            },
        }
    end
    local trend_inner = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            TextWidget:new{
                text = _("阅读时长趋势"),
                face = Font:getFace("tfont", scaled(14)),
                fgcolor = Blitbuffer.COLOR_BLACK,
            },
            HorizontalSpan:new{ width = scaled(10) },
            TextWidget:new{
                text = T(_("最高 %1"), fmtDuration(max_value)),
                face = Font:getFace("cfont", scaled(11)),
                fgcolor = Blitbuffer.COLOR_GRAY_6,
            },
        },
        VerticalSpan:new{ width = scaled(8) },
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
        face = Font:getFace("tfont", scaled(14)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local list_inner = VerticalGroup:new{
        align = "left",
        list_title,
        VerticalSpan:new{ width = scaled(6) },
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
            fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
        list_inner[#list_inner + 1] = empty
        head_h = head_h + empty:getSize().h
    end
    -- 0.6.291：行高随字号/设备变化，写死条目高度会把末名挤出卡片。
    -- 先按实测行高决定放几本，再把剩余高度均分给行距（上限 L.row_gap）。
    local avail = math.max(0, budget - head_h)
    local rows, used = {}, 0
    for _i, item in ipairs(top) do
        local name = TextWidget:new{
            text = tostring(_i) .. ". " .. item.name,
            face = Font:getFace("cfont", scaled(12)),
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = math.floor(row_w * 0.68),
        }
        local dur = TextWidget:new{
            text = fmtDuration(item.sec),
            face = Font:getFace("cfont", scaled(11)),
            fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
        local row_h = name:getSize().h + scaled(3) + scaled(6) + scaled(6)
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
            VerticalSpan:new{ width = scaled(3) },
            BarLine:new{ width = row_w - scaled(7), height = scaled(6),
                         ratio = r.ratio },
            -- 行间留白：基础 6 + 自适应出来的 row_gap（0~14dp）
            VerticalSpan:new{ width = scaled(6) + row_gap },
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
