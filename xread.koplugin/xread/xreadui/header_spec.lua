-- xread.koplugin/xread/xreadui/header_spec.lua
-- 顶栏共用规格（0.7.6）。
--
-- 首页 header（home/layout.lua）与正文工具栏最上面一行（xreadui/reader_toolbar.lua）
-- 是两套条目，但「一格多大、一行多高、文字多宽、品牌格多宽」必须是同一套算法。
-- 0.7.4 为了让两页像素对齐，把这些公式在两边各写了一遍——只要改一边就再次分叉。
-- 这里只留一份；条目内容与点击回调仍由各自页面提供。
local TextWidget = require("ui/widget/textwidget")
local UiScale = require("xread.xreadui.ui_scale")
local Tokens = require("xread.xreadui.tokens")
local Err = require("xread.core.err")

local M = {}

local free_text = Err.scope("hdr", "hdr.free_text").safe

--- 顶栏图标边长（首页与正文共用）。
function M.icon_size() return UiScale.dp(20, 18, 28) end

--- 格内左右内边距。
function M.inner_pad() return UiScale.dp(3, 2, 5) end

--- 图标与文字之间的空隙。
function M.icon_gap() return UiScale.dp(3, 2, 5) end

--- 最小触控格宽（图标格也要有这么大才点得中）。
function M.hit_width()
    return math.max(UiScale.dp(38, 32, 48), M.icon_size() + UiScale.dp(12, 8, 18))
end

--- 顶栏距屏幕上边缘的留白。
function M.top_pad(sw, sh)
    return math.max(UiScale.dp(7, 7, 15),
        math.min(UiScale.dp(12, 9, 18), math.floor(math.min(sw, sh) * .016)))
end

--- 顶栏状态行行高。横竖屏分别夹取；两页共用，差 2px 昵称就会上下错开。
function M.row_height(sh, portrait)
    return portrait
        and math.max(UiScale.dp(42, 42, 58),
            math.min(UiScale.dp(56, 48, 64), math.floor(sh * .052)))
        or math.max(UiScale.dp(38, 38, 52),
            math.min(UiScale.dp(48, 42, 56), math.floor(sh * .068)))
end

--- 文字自然宽度。用 TextWidget 实测而不是估算，中文/标点/数字都与真渲染一致。
function M.measure(text, face, bold)
    local widget = TextWidget:new{
        text = tostring(text or ""), face = face, bold = bold == true,
    }
    local size = widget:getSize()
    local width = math.ceil(size.w or M.hit_width())
    if widget.free then free_text(widget.free, widget) end
    return math.max(1, width)
end

--- 品牌标记「X」的边长：与「阅」字同高，按标题行高封顶。
function M.logo_size(height, title_face)
    local glyph_w = M.measure("阅", title_face, true)
    return math.max(UiScale.dp(12, 12, 16),
        math.floor(math.min(glyph_w * 1.06, height * .95)))
end

--- 品牌格「阅读X」占用的宽度：文字 + 间距 + logo + 左右内边距。
-- 正文首格要撑到这个宽度，两页后面的格子才会落在同一列。
function M.brand_width(height, title_face)
    return M.measure("阅读", title_face, true)
        + UiScale.dp(2, 1, 3) + M.logo_size(height, title_face)
        + M.inner_pad() * 2
end

--- 标题字体，两处共用同一 token。
function M.title_face() return Tokens.tf("tip.title") end

return M
