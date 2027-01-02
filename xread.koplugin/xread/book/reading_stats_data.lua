-- xread.koplugin/xread/book/reading_stats_data.lua 0.8.56 架构第四十二批：阅读记录数据层（setup 注入，零内部 require）。 负责阅读日志读写、KOReader 统计库读取与周统计聚合；绘制与布局仍留在 reading_stats.lua。
local _ = require("gettext"); local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs"); local logger = require("logger")
local M = {}; function M.setup(deps)
    local Safe, Paths, BookFilter = deps.Safe, deps.Paths, deps.BookFilter
    local methods = {}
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
function methods.record(book_name, seconds)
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
function methods.inRange(key, tab, now)
    local today = os.date("*t", now)
    if tab == "Day" then
        return key == os.date("%Y-%m-%d", now)
    elseif tab == "Week" then
        local t = os.date("%Y-%m-%d", now - 6 * 86400)
        return key >= t
    elseif tab == "Month" then
        -- 与 bucketize 的 6×5 天趋势桶保持同一口径：含今天在内的近 30 天。
        local t = os.date("%Y-%m-%d", now - 29 * 86400)
        return key >= t
    elseif tab == "Year" then
        return key:sub(1, 4) == tostring(today.year)
    end
    return true
end
function methods.bucketize(days, tab)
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
function methods.loadData()
    local books, days = {}, {}
    local notes, highlights = 0, 0
    local db_has_days = false
    -- 1) KOReader 自带阅读统计（真实逐页数据）
    local db_ok, db_err = Safe.safe(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local db = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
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
        local db = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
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
function methods.getHomeStats()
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
    return methods
end; return M
