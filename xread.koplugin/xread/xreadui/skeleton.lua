-- xread/xreadui/skeleton.lua
-- 启动骨架屏（0.6.212 / 性能-4）。
--
-- 目标不是“变快”，而是把首次进入「阅读X」首页前的 300ms 级同步构建
-- 变成可感知的结构：先给用户一张同版式的灰块骨架，再让首页替换它。
-- 只做第一屏；后续翻页/刷新仍走 showHome 原路径，不叠加额外刷新。
--
-- 约束：
--   · 不依赖首页数据、封面、网络；require 后即可 show；
--   · 全屏白底 + 品牌标题 + 加载提示（0.7.84 起无占位卡/竖线），一次正常 full；
--   · 只吞点击，不提供任何业务动作（避免骨架期间误触）。
local Safe = require("xread.core.err").scope("skeleton")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconRegistry = require("xread.xreadui.icon_registry")
local InputContainer = require("ui/widget/container/inputcontainer")
local Screen = Device.screen
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local M = {}

local function px(n)
    return Screen:scaleBySize(n)
end

local Skeleton = InputContainer:extend{
    _xread_owned = true,
    _closed = false,
    skeleton_text = "正在恢复书架…",
}

function Skeleton:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }

    -- 0.7.88：标题末尾的 X 改用首页左上角同款品牌字标 brand-x.png；
    -- 「阅读」保持标题字体，logo 高度按「阅」字实测与行高对齐（与首页 HeaderSpec 同思路，
    -- 但骨架首屏不额外引入首页布局依赖）。
    local title_face = Font:getFace("cfont", 30)
    local title
    local logo_path = IconRegistry.asset("brand-x.png")
    if logo_path then
        local label = TextWidget:new{
            text = "阅读",
            face = title_face,
            bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local label_size = label:getSize() or {}
        local glyph = TextWidget:new{
            text = "阅",
            face = title_face,
            bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local glyph_size = glyph:getSize() or {}
        if type(glyph.free) == "function" then Safe.safe(glyph.free, glyph) end
        local logo_size = math.max(px(12), math.floor(math.min(
            (glyph_size.w or px(30)) * 1.06,
            (label_size.h or px(36)) * 0.95)))
        local mark = IconRegistry.widget("brand-x", logo_size, {
            path = logo_path,
            face = title_face,
            bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
            fallback_text = "X",
        })
        if mark then
            title = HorizontalGroup:new{
                align = "center",
                label,
                HorizontalSpan:new{ width = math.max(2, math.floor(px(2))) },
                mark,
            }
        elseif type(label.free) == "function" then
            Safe.safe(label.free, label)
        end
    end
    if not title then
        title = TextWidget:new{
            text = "阅读X",
            face = title_face,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
    end
    local hint = TextWidget:new{
        text = self.skeleton_text,
        face = Font:getFace("cfont", 18),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
    }
    -- 0.7.84：只保留品牌标题与加载提示，去掉下方占位卡/竖线，避免 e-ink 残留。
    local group = VerticalGroup:new{ align = "center" }
    group[#group + 1] = title
    group[#group + 1] = VerticalSpan:new{ width = px(10) }
    group[#group + 1] = hint

    self[1] = CenterContainer:new{
        dimen = self.dimen,
        group,
    }
end

function Skeleton:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    InputContainer.paintTo(self, bb, x, y)
end

function Skeleton:onTap()
    return true
end

function Skeleton:close()
    if self._closed then return end
    self._closed = true
    UIManager:close(self)
end

--- 显示骨架屏。调用方负责在首页数据就绪后 close。
function M.show(text)
    local widget = Skeleton:new{ skeleton_text = text or "正在恢复书架…" }
    -- 0.7.84：骨架页只保留标题与提示，仍用 full 整屏刷新避免 e-ink 残留。
    UIManager:show(widget, "full")
    return widget
end

return M
