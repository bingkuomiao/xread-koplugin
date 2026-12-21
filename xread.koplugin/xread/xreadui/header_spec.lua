-- xread.koplugin/xread/xreadui/header_spec.lua
-- 顶栏共用规格（0.7.6）：首页 header 与正文工具栏首行共用一套格宽/行高/字宽/品牌格算法。
local TextWidget = require("ui/widget/textwidget")
local UiScale = require("xread.xreadui.ui_scale")
local Tokens = require("xread.xreadui.tokens")
local Err = require("xread.core.err")
local M = {}
local free_text = Err.scope("hdr", "hdr.free_text").safe
local measure_cache, measure_keys, measure_n, measure_slot = {}, {}, 0, 0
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
--- 文字自然宽度：实测一次后按 文本/字体/粗体 缓存，首页和工具栏重建不再反复排版。
function M.measure(text, face, bold)
    text = tostring(text or "")
    local key = text .. "\0" .. tostring(bold == true) .. "\0" .. tostring(face)
    local hit = measure_cache[key]
    if hit then return hit end
    local widget = TextWidget:new{ text = text, face = face, bold = bold == true }
    local size = widget:getSize()
    local width = math.max(1, math.ceil(size.w or M.hit_width()))
    if widget.free then free_text(widget.free, widget) end
    if measure_n < 128 then measure_n = measure_n + 1; measure_slot = measure_n
    else measure_slot = measure_slot % 128 + 1 end
    local old = measure_keys[measure_slot]
    if old then measure_cache[old] = nil end
    measure_keys[measure_slot], measure_cache[key] = key, width
    return width
end
--- 品牌标记「X」的边长：与「阅」字同高，按标题行高封顶。
function M.logo_size(height, title_face)
    local glyph_w = M.measure("阅", title_face, true)
    return math.max(UiScale.dp(12, 12, 16),
        math.floor(math.min(glyph_w * 1.06, height * .95)))
end
--- 品牌格「阅读X」占用的宽度：文字 + 间距 + logo + 左右内边距。
function M.brand_width(height, title_face)
    return M.measure("阅读", title_face, true)
        + UiScale.dp(2, 1, 3) + M.logo_size(height, title_face)
        + M.inner_pad() * 2
end
function M.title_face() return Tokens.tf("tip.title") end -- 标题字体，两处共用同一 token。
return M