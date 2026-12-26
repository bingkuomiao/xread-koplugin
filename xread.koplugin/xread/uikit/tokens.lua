-- xread.koplugin/xread/uikit/tokens.lua
--
-- 背景：字号（15/17/22/26）、圆角（5/6/7/9/12）、间距（4/8/12）散落在各模块里，
-- 同一类元素在不同页面取值不同；窄屏（600×800）与 1072×1448 共用一套比例缩放，
-- 书架列数固定 4，窄屏上封面被挤。
--
-- 这里只做三件事：
--   1) 把「阶梯」定义成唯一来源（字号 / 间距 / 圆角 / 动效时长）；
--   2) 给出语义色板三套（light / dark / eink），e-ink 用纯黑白 + 高对比灰阶；
--   3) 给出分辨率断点（narrow / wide）与对应的列数、边距、hero 高度。
--
-- 约定：token 只管「值从哪来」，不负责渲染；渲染仍由 UiScale / ui_primitives 做。
-- 数值刻意与现有 UiScale 调用等价（radius(card)=dp(7,5,13) 等），替换不会改变观感。
local Safe = require("xread.core.err").scope("tokens")
local UiScale = require("xread.uikit.ui_scale")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local M = {}
-- ---------- 间距阶梯（dp 名义值；实际像素走 UiScale.dp） ----------
M.space = {
    xs = 4,
    sm = 8,
    md = 12,
    lg = 16,
    xl = 24,
    xxl = 32,
}
-- ---------- 圆角阶梯 ----------
-- 与历史调用对齐：card=dp(7,5,13)、lg=dp(9,6,15)、md=dp(6,4,12)、chip=dp(5,4,9)。
M.radius = {
    chip = 5,
    sm = 6,
    md = 7,
    lg = 9,
    xl = 12,
    pill = 999,
}
-- ---------- 字号阶梯（名义值，face() 里再乘缩放） ----------
M.font = {
    caption = 15,
    label = 17,
    body = 19,
    subtitle = 22,
    title = 26,
    hero = 32,
}
-- 66 处调用里有 48 组不同数值，同一类元素在不同页面取值不同（如列表标题 10.8 /
-- 11.0 / 11.5 / 11.6 / 11.8），改一处字号要翻五个文件。
--
-- 这里把每个调用点收敛成一个具名角色：(字体, 名义字号, 上限, 下限)。
-- 34_font_roles 用「角色→像素字号」基线（3 种屏幕 × 3 档显示模式）守住这一点。
-- 以后要调字号：只改这里，再跑 34 看差异清单，不用再逐屏找字面量。
M.type = {
    -- 首页 hero 卡（最近阅读）
    ["hero.title"] = {"cfont", 14.6, 19.6, 12.2},
    ["hero.title_compact"] = {"cfont", 13.8, 18.6, 12.2},
    ["hero.title_mini"] = {"cfont", 13, 17.4, 11.2},
    ["hero.info"] = {"smallinfofont", 11.2, 14.8, 9.2},
    ["hero.info_mini"] = {"smallinfofont", 10.4, 14.0, 8.6},
    ["hero.eyebrow"] = {"smallinfofont", 8.8, 12.0, 7.2},
    ["hero.eyebrow_mini"] = {"smallinfofont", 8.4, 11.4, 7.0},
    ["hero.intro"] = {"smallinfofont", 11.6, 15.4, 9.2},
    ["hero.progress"] = {"smallinfofont", 9.8, 13, 8.2},
    -- 列表卡片（首页书单 / 书架列表）
    ["list.title"] = {"cfont", 10.8, 15.5, nil},
    ["list.author"] = {"smallinfofont", 7.8, 10.8, nil},
    ["list.badge"] = {"smallinfofont", 8.4, 12.2, nil},
    ["list.meta"] = {"cfont", 9.8, 13, 8.2},
    ["list.header_count"] = {"cfont", 9.8, 13, 8.2},
    ["list.action"] = {"smallinfofont", 9.6, 13.5, nil},
    -- 封面网格（三列 / 四列 / 分页页脚）
    ["grid.title"] = {"smallinfofont", 11.2, 15.2, nil},
    ["grid.cover_title"] = {"cfont", 11.6, 16.5, nil},
    ["grid.pager"] = {"smallinfofont", 10.5, 14.5, nil},
    ["catalog.pager"] = {"cfont", 14.2, 19.2, 11.4},
    ["grid.header_title"] = {"cfont", 16, 22, nil},
    ["grid.empty_title"] = {"smallinfofont", 11, 15, nil},
    -- 区块标题
    ["section.title"] = {"cfont", 17, 22, nil},
    -- 筛选标签
    ["filter.label"] = {"smallinfofont", 10.5, 14.5, nil},
    -- 小标签 / 筛选按钮
    ["chip.label"] = {"smallinfofont", 10.5, 15, nil},
    -- 分段 tab
    ["tab.label"] = {"smallinfofont", 10.8, 15, nil},
    -- 统计数字
    ["stat.value"] = {"smallinfofont", 10.5, 15, nil},
    -- 空态 / 占位提示
    ["empty.hint"] = {"smallinfofont", 11, 14, nil},
    -- 书籍卡片（首页大卡）
    ["card.title"] = {"cfont", 11, 15.5, nil},
    ["card.title_action"] = {"cfont", 11.5, 16, nil},
    ["card.author"] = {"smallinfofont", 8.7, 12.2, nil},
    ["card.status"] = {"smallinfofont", 8.5, 11.8, nil},
    ["card.badge"] = {"smallinfofont", 8.5, 12, nil},
    ["card.folder_title"] = {"cfont", 11.8, 16.5, nil},
    -- 徽标 / 角标
    ["badge.glyph"] = {"cfont", 9.4, 13.5, nil},
    ["badge.mini"] = {"smallinfofont", 9, 11, nil},
    -- 动作项标签
    ["action.label"] = {"smallinfofont", 9.5, 13, nil},
    -- 阅读数据卡（标题 / 简介）
    ["stats.source"] = {"smallinfofont", 9.6, 13, nil},
    ["stats.intro"] = {"smallinfofont", 10.6, 14.6, nil},
    -- 数据仪表卡
    ["dash.title"] = {"cfont", 10.5, 14.3, 8.9},
    ["dash.caption"] = {"smallinfofont", 8.8, 11.9, 7.4},
    ["dash.value"] = {"cfont", 18.5, 24.5, 15},
    ["dash.secondary"] = {"smallinfofont", 8.6, 11.6, 7.2},
    -- 周历
    ["calendar.weekday"] = {"smallinfofont", 8.1, 10.9, 6.8},
    -- 时钟卡
    ["clock.time"] = {"cfont", 25, 34, 21},
    ["clock.date"] = {"smallinfofont", 10.2, 14, nil},
    -- 提示块
    ["tip.title"] = {"cfont", 18.4, 23, nil},
    ["tip.label"] = {"smallinfofont", 12.2, 16.8, nil},
    -- 分页占位
    ["pager.gap"] = {"smallinfofont", 9, 12, nil},
    -- 阅读工具栏
    ["toolbar.title"] = {"cfont", 19.2, 25.5, 16},
    ["toolbar.action"] = {"cfont", 12.2, 16, 10.4},
    ["toolbar.action_compact"] = {"cfont", 11.4, 14.8, 9.8},
    ["toolbar.tab"] = {"cfont", 12.2, 16.2, 10.4},
    ["toolbar.section"] = {"cfont", 15.8, 20.5, 13},
    ["toolbar.location"] = {"cfont", 11.7, 15.4, 10},
    ["toolbar.chapter"] = {"cfont", 12, 15.8, 10.2},
    ["toolbar.menu_label"] = {"cfont", 12.5, 16.4, 10.6},
    ["toolbar.menu_item"] = {"cfont", 12.8, 17, 11},
    ["toolbar.menu_hint"] = {"cfont", 12.2, 16.2, 10.4},
}
--- 按角色取字号：Tokens.tf("list.title")。
-- 角色名写错不该崩整屏：回落到 label 档，并留一行 warn 方便定位。
local warn_role
local tf_cache = {}
function M.tf(role, fallback)
    local s = M.type[role]
    if s then
        local m = UiScale.metrics()
        local font = UiScale.getFontName()
        local c = tf_cache[role]
        if c and c.m == m and c.f == font and c.s == s then return c.face end
        local face = UiScale.face(s[1], s[2], s[3], s[4])
        tf_cache[role] = {m = m, f = font, s = s, face = face}
        return face
    end
    if not warn_role then
        local ok, logger = Safe.probe(require, "logger")
        warn_role = (ok and type(logger.warn) == "function") and logger.warn or function() end
    end
    warn_role("xread tokens: unknown type role", tostring(role))
    return M.face(fallback or "label")
end
-- ---------- 动效时长（秒） ----------
-- e-ink 上任何淡入都等于多一次重绘，调用方需自行按 M.motion_scale() 归零。
M.motion = {
    instant = 0,
    fast = 0.15,
    base = 0.25,
    slow = 0.40,
}
-- ---------- 语义色板 ----------
-- 值是 0xRRGGBB；e-ink 只有黑白灰，强调色也用黑色（避免彩屏专属的蓝在灰度屏上发虚）。
local PALETTE = {
    light = {
        bg = 0xFFFFFF, surface = 0xFFFFFF, surface_alt = 0xF4F4F4,
        text = 0x1A1A1A, text_dim = 0x6B6B6B, line = 0xD8D8D8,
        accent = 0x1E6FFF, on_accent = 0xFFFFFF,
        pressed = 0xE8E8E8, disabled = 0xBDBDBD, danger = 0xC0392B,
    },
    dark = {
        bg = 0x111111, surface = 0x1C1C1C, surface_alt = 0x262626,
        text = 0xEDEDED, text_dim = 0x9A9A9A, line = 0x3A3A3A,
        accent = 0x5B9CFF, on_accent = 0x0A0A0A,
        pressed = 0x333333, disabled = 0x5E5E5E, danger = 0xFF6B5E,
    },
    eink = {
        bg = 0xFFFFFF, surface = 0xFFFFFF, surface_alt = 0xEEEEEE,
        text = 0x000000, text_dim = 0x4A4A4A, line = 0x000000,
        accent = 0x000000, on_accent = 0xFFFFFF,
        pressed = 0xD8D8D8, disabled = 0x8C8C8C, danger = 0x000000,
    },
}
function M.palette(mode)
    return PALETTE[mode] or PALETTE.light
end
--- 当前设备默认色板：e-ink → eink；夜间设置由调用方传 mode 覆盖。
function M.default_mode()
    local ok, Device = Safe.probe(require, "device")
    if ok and Device and Device.hasEinkScreen and Device:hasEinkScreen() then
        return "eink"
    end
    return "light"
end
local function to_bb(hex)
    local r = math.floor(hex / 0x10000) % 0x100
    local g = math.floor(hex / 0x100) % 0x100
    local b = hex % 0x100
    local lum = (r * 299 + g * 587 + b * 114) / 1000
    if type(Blitbuffer.colorFromRGBA) == "function" then
        local ok, color = Safe.safe(Blitbuffer.colorFromRGBA, r, g, b, 0xFF)
        if ok and color then return color end
    end
    -- 老固件（本项目模拟器就是）只有 8bit 灰度：直接给灰度值，别退化成黑白。
    if Blitbuffer.Color8 then return Blitbuffer.Color8(math.floor(lum)) end
    return lum < 128 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
end
function M.color(role, mode)
    local p = M.palette(mode or M.default_mode())
    local hex = p[role]
    if hex == nil then
        p = PALETTE.light
        hex = p[role] or p.text
    end
    return to_bb(hex)
end
-- ---------- 值取用 ----------
function M.sp(name, minimum, maximum)
    local v = M.space[name]
    if v == nil then v = tonumber(name) end
    if v == nil then v = M.space.sm end
    return UiScale.dp(v, minimum, maximum)
end
function M.rd(name, minimum, maximum)
    local v = M.radius[name]
    if v == nil then v = tonumber(name) end
    if v == nil then v = M.radius.md end
    if v >= 999 then return v end
    return UiScale.radius(v, minimum or 3, maximum or 18)
end
function M.face(name, nominal, maximum, minimum)
    local v = M.font[name]
    if v == nil then v = tonumber(name) or M.font.label end
    return UiScale.face("cfont", nominal or v, maximum, minimum)
end
--- e-ink 上动效时长归零（多一帧重绘就是多一次闪烁）。
function M.motion_scale()
    return M.default_mode() == "eink" and 0 or 1
end
function M.duration(name)
    local v = M.motion[name]
    if v == nil then v = tonumber(name) or M.motion.base end
    return v * M.motion_scale()
end
-- ---------- 断点 ----------
-- 以设备像素的「短边」判定：600×800 一类 → narrow，1072×1448 一类 → wide。
-- 刻意不用 dp：e-ink 设备的 dpi 差异极大，用 dp 会把 600×800 误判成宽屏。
M.BREAKPOINT_SHORT = 700
M.breakpoints = {
    narrow = {
        cols = 3,
        margin = 12,
        gap = 10,
        hero_h = 0,      -- 0 = 交给调用方按宽度比例算（hero 是横向卡片，不做固定高）
        list_rows = 4,
        dialog_w_ratio = .92,
    },
    wide = {
        cols = 4,
        margin = 16,
        gap = 14,
        hero_h = 0,
        list_rows = 5,
        dialog_w_ratio = .72,
    },
}
function M.breakpoint(width, height)
    local w = tonumber(width) or Screen:getWidth()
    local h = tonumber(height) or Screen:getHeight()
    local short = math.min(w, h)
    local name = short < M.BREAKPOINT_SHORT and "narrow" or "wide"
    return name, M.breakpoints[name]
end
--- 书架/列表用的几何：列数、间距、边距。
function M.grid(width, height)
    local name, bp = M.breakpoint(width, height)
    return {
        name = name,
        cols = bp.cols,
        gap = M.sp(bp.gap),
        margin = M.sp(bp.margin),
    }
end
function M.describe()
    local name, bp = M.breakpoint()
    return string.format("bp=%s cols=%d margin=%d gap=%d mode=%s font(label=%d title=%d)",
        name, bp.cols, M.sp(bp.margin), M.sp(bp.gap), M.default_mode(),
        M.font.label, M.font.title)
end
return M
