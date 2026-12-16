-- xread.koplugin/xread/home/home_date.lua
-- 首页日期行：公历 + 星期 + 农历（干支年/月/日）。
--
-- 0.6.229：首页和分钟心跳原来各自拼一份「MM月DD日 周X」，农历只能靠
-- os.date 的本地化，实际设备上并没有。这里收成单一实现，并提供 1900–2100
-- 的压缩农历表（每年一个 24bit 整数），不依赖外部库或网络。
local M = {}

-- 1900–2100 每年农历数据：
-- bits 0–3   闰月月份（0 表示无闰月）
-- bit  16    闰月是否为大月（30 天）
-- bits 5–16  十二个正常月是否为大月（1=30 天，0=29 天）
local LUNAR_INFO = {
    0x04bd8, 0x04ae0, 0x0a570, 0x054d5, 0x0d260, 0x0d950, 0x16554, 0x056a0, 0x09ad0, 0x055d2,
    0x04ae0, 0x0a5b6, 0x0a4d0, 0x0d250, 0x1d255, 0x0b540, 0x0d6a0, 0x0ada2, 0x095b0, 0x14977,
    0x04970, 0x0a4b0, 0x0b4b5, 0x06a50, 0x06d40, 0x1ab54, 0x02b60, 0x09570, 0x052f2, 0x04970,
    0x06566, 0x0d4a0, 0x0ea50, 0x06e95, 0x05ad0, 0x02b60, 0x186e3, 0x092e0, 0x1c8d7, 0x0c950,
    0x0d4a0, 0x1d8a6, 0x0b550, 0x056a0, 0x1a5b4, 0x025d0, 0x092d0, 0x0d2b2, 0x0a950, 0x0b557,
    0x06ca0, 0x0b550, 0x15355, 0x04da0, 0x0a5b0, 0x14573, 0x052b0, 0x0a9a8, 0x0e950, 0x06aa0,
    0x0aea6, 0x0ab50, 0x04b60, 0x0aae4, 0x0a570, 0x05260, 0x0f263, 0x0d950, 0x05b57, 0x056a0,
    0x096d0, 0x04dd5, 0x04ad0, 0x0a4d0, 0x0d4d4, 0x0d250, 0x0d558, 0x0b540, 0x0b6a0, 0x195a6,
    0x095b0, 0x049b0, 0x0a974, 0x0a4b0, 0x0b27a, 0x06a50, 0x06d40, 0x0af46, 0x0ab60, 0x09570,
    0x04af5, 0x04970, 0x064b0, 0x074a3, 0x0ea50, 0x06b58, 0x055c0, 0x0ab60, 0x096d5, 0x092e0,
    0x0c960, 0x0d954, 0x0d4a0, 0x0da50, 0x07552, 0x056a0, 0x0abb7, 0x025d0, 0x092d0, 0x0cab5,
    0x0a950, 0x0b4a0, 0x0baa4, 0x0ad50, 0x055d9, 0x04ba0, 0x0a5b0, 0x15176, 0x052b0, 0x0a930,
    0x07954, 0x06aa0, 0x0ad50, 0x05b52, 0x04b60, 0x0a6e6, 0x0a4e0, 0x0d260, 0x0ea65, 0x0d530,
    0x05aa0, 0x076a3, 0x096d0, 0x04afb, 0x04ad0, 0x0a4d0, 0x1d0b6, 0x0d250, 0x0d520, 0x0dd45,
    0x0b5a0, 0x056d0, 0x055b2, 0x049b0, 0x0a577, 0x0a4b0, 0x0aa50, 0x1b255, 0x06d20, 0x0ada0,
    0x14b63, 0x09370, 0x049f8, 0x04970, 0x064b0, 0x168a6, 0x0ea50, 0x06b20, 0x1a6c4, 0x0aae0,
    0x0a2e0, 0x0d2e3, 0x0c960, 0x0d557, 0x0d4a0, 0x0da50, 0x05d55, 0x056a0, 0x0a6d0, 0x055d4,
    0x052d0, 0x0a9b8, 0x0a950, 0x0b4a0, 0x0b6a6, 0x0ad50, 0x055a0, 0x0aba4, 0x0a5b0, 0x052b0,
    0x0b273, 0x06930, 0x07337, 0x06aa0, 0x0ad50, 0x14b55, 0x04b60, 0x0a570, 0x054e4, 0x0d160,
    0x0e968, 0x0d520, 0x0daa0, 0x16aa6, 0x056d0, 0x04ae0, 0x0a9d4, 0x0a2d0, 0x0d150, 0x0f252,
    0x0d520,
}

local WEEK_NAMES = { "周日", "周一", "周二", "周三", "周四", "周五", "周六" }
local MONTH_NAMES = {
    "正月", "二月", "三月", "四月", "五月", "六月",
    "七月", "八月", "九月", "十月", "冬月", "腊月",
}
local DAY_NAMES = {
    "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
    "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
    "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
}
local STEMS = { "甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸" }
local BRANCHES = { "子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥" }

local function info(year)
    -- Lua 数组下标从 1 开始，1900 对应 LUNAR_INFO[1]。
    return LUNAR_INFO[year - 1899]
end

local function leap_month(year)
    local v = info(year)
    return v and (v % 16) or 0
end

local function leap_days(year)
    local m = leap_month(year)
    if m == 0 then return 0 end
    return (info(year) % 0x20000 >= 0x10000) and 30 or 29
end

local function month_days(year, month)
    -- 正常月大小在 bit15..bit4：正月对应 0x8000，腊月对应 0x0008。
    local v = info(year)
    local divisor = 2 ^ (16 - month)
    return (math.floor(v / divisor) % 2 == 1) and 30 or 29
end

local function year_days(year)
    local total = 0
    for m = 1, 12 do total = total + month_days(year, m) end
    return total + leap_days(year)
end

--- 公历转农历。返回 lunar_year, month, day, is_leap；超出表范围返回 nil。
local _lunar_key, _lunar_y, _lunar_m, _lunar_d, _lunar_leap
function M.to_lunar(year, month, day)
    local key = year * 10000 + month * 100 + day
    if key == _lunar_key then return _lunar_y, _lunar_m, _lunar_d, _lunar_leap end
    if not info(year) then return nil end
    -- 用正午求整数天差，避免夏令时/时区在午夜附近把日期挪一天。
    local base = os.time{ year = 1900, month = 1, day = 31, hour = 12 }
    local target = os.time{ year = year, month = month, day = day, hour = 12 }
    local offset = math.floor((target - base) / 86400)
    if offset < 0 then return nil end
    local lunar_year = 1900
    while lunar_year <= 2100 do
        local days = year_days(lunar_year)
        if offset < days then break end
        offset = offset - days
        lunar_year = lunar_year + 1
    end
    if lunar_year > 2100 then return nil end

    local leap = leap_month(lunar_year)
    local is_leap = false
    local lunar_month = 1
    while lunar_month <= 12 do
        local days = month_days(lunar_year, lunar_month)
        if offset < days then break end
        offset = offset - days
        if leap == lunar_month then
            local ld = leap_days(lunar_year)
            if offset < ld then
                is_leap = true
                break
            end
            offset = offset - ld
        end
        lunar_month = lunar_month + 1
    end
    if lunar_month > 12 then return nil end
    _lunar_key = key
    _lunar_y, _lunar_m, _lunar_d, _lunar_leap = lunar_year, lunar_month, offset + 1, is_leap
    return _lunar_y, _lunar_m, _lunar_d, _lunar_leap
end

local function ganzhi_year(year)
    local idx = (year - 4) % 60
    return STEMS[idx % 10 + 1] .. BRANCHES[idx % 12 + 1]
end

--- 首页日期行，例如「12月8日周二·丙午年十月三十」。
local _format_key, _format_text
function M.format(now)
    now = now or os.date("*t")
    local year, month, day = tonumber(now.year), tonumber(now.month), tonumber(now.day)
    if not (year and month and day) then return os.date("%m月%d日") end
    local wday = tonumber(now.wday) or ((tonumber(os.date("%w")) or 0) + 1)
    local cache_key = year * 1000000 + month * 10000 + day * 100 + wday
    if cache_key == _format_key then return _format_text end
    local weekday = WEEK_NAMES[wday]
    local text = string.format("%d月%d日%s", month, day, weekday or "")
    local ly, lm, ld, is_leap = M.to_lunar(year, month, day)
    if ly and MONTH_NAMES[lm] and DAY_NAMES[ld] then
        text = text .. "·" .. ganzhi_year(ly) .. "年"
            .. (is_leap and "闰" or "") .. MONTH_NAMES[lm] .. DAY_NAMES[ld]
    end
    _format_key, _format_text = cache_key, text
    return text
end

return M
