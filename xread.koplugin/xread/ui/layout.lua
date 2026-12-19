-- xread/ui/layout.lua
-- 0.6.232：布局层收口。原先 4 个模块各自算一份屏内布局（目录 / 快捷键面板 / 阅读记录 /
-- 书架网格），共同的 sw/sh、scaled 基准、页脚高度散在四处改；同一处改动要改 4 遍，
-- 出现过「目录底栏加高、其他页没跟」这类不一致。这里统一入口，模块侧只留委托。
--
-- 注意：本模块只依赖 device/screen 与 UiKit.scaled（运行时惰性取，避免与 ui_kit 循环 require）；
-- 具体数值仍是各页面自己的历史值，不是把 4 种布局合并成一种。
local Screen = require("device").screen
local Metrics = require("xread.ui.metrics")
local M = { name = "layout" }
local function uk()
    return require("xread.xreadui.ui_kit")
end
--- 数值夹取：0.6.243 起唯一实现在 xread/ui/metrics.lua（纯函数叶子，无依赖）。
M.clamp = Metrics.clamp

--- catalog（原 CatalogView.computeLayout）
function M.catalog()
    local scaled = uk().scaled
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local header_h = 0   -- 顶部“目录”标题行已去掉，章节列表占满内容区
    -- 中文在电纸书 cfont 下字高接近 28 这个临界值，底部仍被切一丝。加高 6px 后
    -- 字号14有充足垂直余量，彻底消除「上一页/下一页」底部残留的半截笔画。
    local footer_h = scaled(50)
    local body_h = sh - header_h - footer_h - scaled(12)
    local pad = scaled(8)
    local divider = 1
    local left_w = math.floor(sw * 0.29)
    local right_w = sw - left_w - divider
    local right_header_h = scaled(34)
    -- 单列列表：一屏 12 章（列表区大小不变，行高比 14 行时更高，章节名更松快）
    local cols = 1
    local rows = 12
    local gap = scaled(5)
    local list_h = body_h - 2 * pad - right_header_h - 1
    local row_h = math.max(scaled(30), math.floor(list_h / rows))
    local cell_w = right_w - 2 * pad
    return {
        screen_w = sw, screen_h = sh,
        header_h = header_h, footer_h = footer_h, body_h = body_h,
        pad = pad, divider = divider,
        left_w = left_w, right_w = right_w,
        right_header_h = right_header_h,
        row_h = row_h, rows = rows, cols = cols, gap = gap, cell_w = cell_w,
        page_size = rows,
    }
end
--- quick（原 QuickPanel.computeLayout）
function M.quick()
    local scaled = uk().scaled
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local card_w = math.min(sw - 2 * scaled(18), math.floor(sw * 0.88))
    local pad = scaled(20)
    local inner_w = card_w - 2 * pad - 2
    local top_pad = scaled(16)
    local header_h = scaled(34)
    local slider_h = scaled(46)
    local cell_h = scaled(92)
    local gaps = scaled(14) + scaled(10) + scaled(18) + 2 * scaled(4) + scaled(14)
    local card_h = top_pad + header_h + 2 * slider_h + 3 * cell_h + gaps + 2
    local left = math.floor((sw - card_w) / 2)
    -- 稍微偏下，跟参考图的浮动卡片位置接近
    local top = math.floor((sh - card_h) * 0.56)
    return {
        screen_w = sw, screen_h = sh,
        card_w = card_w, card_h = card_h,
        pad = pad, inner_w = inner_w,
        top_pad = top_pad, header_h = header_h, slider_h = slider_h,
        cell_w = math.floor(inner_w / 4), cell_h = cell_h,
        left = left, top = top,
    }
end
--- stats(top_count)（原 ReadingStats.computeLayout）
function M.stats(top_count)
    local scaled = uk().scaled
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- 背景还要压暗一层，读起来像弹窗而不是一页）。
    local card_w = sw
    local pad = scaled(24)
    local inner_w = card_w - 2 * pad
    local content_w = inner_w
    local header_h = scaled(56)
    local tabs_h = scaled(48)
    -- 0.6.229：排行榜由 3 本扩到 4 本；保留原来的区域高度与行距，不靠压缩间距硬塞。
    -- 0.6.291：整屏下排名区还剩大量留白，行距放宽 14dp，并把上限提到 5 本；
    -- 条目高度 item_h 同步按「文字+进度条+行距」实测口径算，空间不够时自动少放。
    -- 0.6.291：总览卡/趋势卡原先各留了约一半空白，收窄后把高度让给排行榜
    -- 0.7.37：概览卡实测内容高约需 162dp，原 150dp 会令底部统计行压出卡片边框。
    local overview_h = scaled(162)
    local trend_h = scaled(160)
    -- 整屏撑满：内容区 = 屏幕高度 - 标题 - 页签。排名区按「条目真实高度」算，
    -- 剩下多少就留多少白（不再把行距强行拉大，实测拉大后内容会溢出卡片底部、
    -- 第 4 名被裁掉）。卡片本身盖满整屏，所以底部留白是整页底色，不是弹窗缝隙。
    local card_h = sh
    local max_content_h = card_h - header_h - tabs_h - 2 * scaled(8) - scaled(8)
    local max_list_h = max_content_h - overview_h - trend_h - 2 * scaled(10)
    if max_list_h < scaled(120) then max_list_h = scaled(120) end
    -- 0.6.291：上限固定 5 本，具体放几本由渲染侧按实测行高决定（max_list_h 回传）
    top_count = math.min(top_count or 0, 5)
    -- 排名卡只占内容实际需要的高度，避免把条目挤出可视区
    -- 名义条目高度：只在渲染侧拿不到 max_list_h 时兜底，不参与本数计算
    local list_h = scaled(20) + top_count * scaled(55) + scaled(12)
    local content_h = max_list_h + overview_h + trend_h + 2 * scaled(10)
    if content_h > max_content_h then content_h = max_content_h end
    return {
        screen_w = sw, screen_h = sh,
        card_w = card_w, card_h = card_h,
        pad = pad, inner_w = inner_w, content_w = content_w,
        header_h = header_h, tabs_h = tabs_h, content_h = content_h,
        overview_h = overview_h, trend_h = trend_h, list_h = list_h,
        top_count = top_count,
        -- 行距上限（渲染侧按剩余高度取 0~14dp 之间的值）
        row_gap = scaled(14),
        max_list_h = max_list_h,
        left = 0,
        top = 0,
    }
end
--- shelf(num_books)（原 GridShelf.computeLayout）
function M.shelf(num_books)
    local scaled = uk().scaled
    local Tokens = require("xread.xreadui.tokens")
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local header_h = scaled(36)
    local pagebar_h = scaled(46)
    local content_h = sh - header_h - pagebar_h - scaled(18)
    local columns = Tokens.grid(sw, sh).cols
    if num_books and num_books > 0 and num_books < columns then
        columns = num_books
    end
    local rows = 3
    if num_books and num_books > 0 then
        rows = math.max(1, math.min(rows, math.ceil(num_books / columns)))
    end
    local cell_w = math.floor(sw / columns)
    local cell_h = math.floor(content_h / rows)
    local pad = scaled(9)
    local gap = scaled(5)
    local title_h = scaled(34)
    local avail_w = cell_w - 2 * pad - gap
    local avail_h = cell_h - 2 * pad - gap - title_h - scaled(8)
    local cover_h = math.max(1, avail_h)
    local cover_w = math.floor(cover_h * 0.75 + 0.5)
    if cover_w > avail_w then
        cover_w = math.max(1, avail_w)
        cover_h = math.floor(cover_w / 0.75 + 0.5)
    end
    return {
        screen_w = sw, screen_h = sh,
        header_h = header_h, pagebar_h = pagebar_h, content_h = content_h,
        columns = columns, rows = rows,
        cell_w = cell_w, cell_h = cell_h,
        pad = pad, gap = gap, title_h = title_h,
        cover_w = cover_w, cover_h = cover_h,
        page_size = columns * rows,
    }
end

--- 0.7.82：书架布局选项：4x4（默认，每页 16 本）/ 3x3（每页 9 本）。
-- 返回列数、行数；缺省或非法值一律回落 4x4。
local SHELF_GRID_N = { ["4x4"] = 4, ["3x3"] = 3 }
function M.shelf_grid(mode)
    local n = SHELF_GRID_N[tostring(mode or "")] or 4
    return n, n
end

--- miui_shelf(num_books, mode)：满屏书架（MiuiShelf）卡片的真实几何。
-- 0.6.274：书架页原来用 M.shelf（rows=3 → 每页 12 本）去算「本页哪几本、封面多大」，
-- 真机视图却是 4 行 × 4 列 = 16 张，两边对不上：每页最后一行 4 本永远进不了封面队列，
-- 封面缓存键（尺寸）也和视图不符，退首页再回来就整行掉回占位块。
-- 现在这里与 miui/full_shelf_view 的 _build 共用同一份算法（那边也改调本函数）。
-- 0.7.82：mode 由插件设置 shelf_layout 决定，4x4 或 3x3，行数与列数同步切换。
function M.miui_shelf(num_books, mode)
    local UiScale = require("xread.xreadui.ui_scale")
    local m = UiScale.metrics()
    local sw, sh = m.sw, m.sh
    local margin = math.max(UiScale.dp(9, 8, 17), math.floor(math.min(sw, sh) * .012))
    local header_h = UiScale.dp(54, 48, 74)
    local footer_h = UiScale.dp(56, 50, 74)
    local gap = UiScale.dp(6, 5, 10)
    local columns, rows = M.shelf_grid(mode)
    local grid_y = margin + header_h + UiScale.line("thin") + gap + UiScale.dp(12, 10, 18)
    local grid_h = math.max(1, sh - grid_y - footer_h - margin)
    local col_gap = UiScale.dp(4, 3, 7)
    local row_gap = UiScale.dp(11, 9, 17)
    local card_w = math.floor((sw - margin * 2 - col_gap * (columns - 1)) / columns)
    local card_h = math.floor((grid_h - row_gap * (rows - 1)) / rows)
    -- 卡片里封面实际占的框（与 book_card 同一套算法，封面缓存键靠它）
    local title_h = UiScale.dp(31, 27, 44)
    local title_gap = UiScale.dp(3, 2, 5)
    local cover_h = math.max(UiScale.dp(116, 98, 190), card_h - title_h - title_gap)
    local cover_w = math.max(UiScale.dp(76, 65, 126),
        math.min(math.floor(card_w * .92), math.floor(cover_h * .715)))
    return {
        screen_w = sw, screen_h = sh,
        margin = margin, header_h = header_h, footer_h = footer_h, gap = gap,
        rows = rows, columns = columns, page_size = columns * rows,
        grid_y = grid_y, grid_h = grid_h, col_gap = col_gap, row_gap = row_gap,
        card_w = card_w, card_h = card_h,
        cover_w = cover_w, cover_h = cover_h,
        num_books = num_books,
    }
end
return M
