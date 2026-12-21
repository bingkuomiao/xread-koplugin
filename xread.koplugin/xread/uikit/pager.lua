-- 分页条「‹ x / y ›」的唯一实现（0.6.279）。
--
-- 首页和满屏书架原来各写一份：箭头宽度公式一样、左右可用性判据一样，
-- 但一份是 Button、一份是 tappable+TextWidget，中间还一个显示页码一个不显示。
-- 0.6.276 只改「末页不环回」这一个语义，就得同时改两个文件、两个用例。
-- 现在两边都调 M.footer，语义只在这里定义一次。
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local Screen = require("device").screen
local TextWidget = require("ui/widget/textwidget")
local Prims = require("xread.uikit.ui_primitives")
local Tokens = require("xread.uikit.tokens")
local UiScale = require("xread.uikit.ui_scale")
local M = {}
--- 左右可用性：默认按页码算，opts.can_prev / opts.can_next 可显式覆盖。
--- 首页是书架的「第 0 页」，页码恒为 1/1 但右箭头要能进第 1 页，所以必须能覆盖。
function M.avail(page, pages, opts)
    page = math.max(1, tonumber(page) or 1)
    pages = math.max(1, tonumber(pages) or 1)
    local can_prev, can_next = page > 1, page < pages
    opts = opts or {}
    if opts.can_prev ~= nil then can_prev = opts.can_prev == true end
    if opts.can_next ~= nil then can_next = opts.can_next == true end
    return can_prev, can_next
end
--- 箭头可点宽度：屏宽 20% 与 dp74 取大，且不超过整条的一半。
function M.arrowWidth(width)
    local arrow_w = math.max(UiScale.dp(74, 66, 108), math.floor(Screen:getWidth() * 0.20))
    if arrow_w * 2 > width then arrow_w = math.floor(width / 2) end
    return math.max(1, arrow_w)
end
--- 分页条。
--- @param width 整条宽度（首页传内容区宽度，书架传屏宽减左右 margin）
--- @param height 条高
--- @param page/pages 当前页 / 总页数
--- @param on_page function(delta)，delta = -1 上一页 / +1 下一页
--- @param opts.show_page 是否显示「x / y」（首页不显示，默认显示）
--- @param opts.can_prev/can_next 显式覆盖可用性
--- @param opts.mode 墨水模式（"ui" / "fast" 等），透传给按钮
function M.footer(width, height, page, pages, on_page, opts)
    opts = opts or {}
    width = math.max(2, tonumber(width) or 2)
    height = math.max(1, tonumber(height) or 1)
    page = math.max(1, tonumber(page) or 1)
    pages = math.max(1, tonumber(pages) or 1)
    local can_prev, can_next = M.avail(page, pages, opts)
    local arrow_w = M.arrowWidth(width)
    local middle_w = math.max(1, width - arrow_w * 2)
    on_page = on_page or function() end
    local function arrow(glyph, enabled, delta)
        -- 0.7.108：回调常驻、用 state 控制可用性，目录原地翻页后可动态启用/禁用箭头。
        return Prims.button(glyph, arrow_w, height, function() on_page(delta) end, {
            kind = "ghost",
            state = enabled and "normal" or "disabled",
            bordersize = 0,
            face = UiScale.iconFace("cfont", 18, 25),
            mode = opts.mode,
        })
    end
    local show_page = opts.show_page ~= false
    local label = show_page and (tostring(page) .. " / " .. tostring(pages)) or ""
    local middle = CenterContainer:new{
        dimen = Geom:new{w = middle_w, h = height},
        TextWidget:new{
            text = label,
            face = opts.page_big and Tokens.tf("catalog.pager") or Tokens.tf(show_page and "grid.pager" or "pager.gap"),
            bold = true,
        },
    }
    return HorizontalGroup:new{
        align = "center",
        arrow("‹", can_prev, -1),
        middle,
        arrow("›", can_next, 1),
    }
end
return M
