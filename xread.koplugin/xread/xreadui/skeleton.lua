-- xread/xreadui/skeleton.lua
-- 启动骨架屏（0.6.212 / 性能-4）。
--
-- 目标不是“变快”，而是把首次进入「阅读X」首页前的 300ms 级同步构建
-- 变成可感知的结构：先给用户一张同版式的灰块骨架，再让首页替换它。
-- 只做第一屏；后续翻页/刷新仍走 showHome 原路径，不叠加额外刷新。
--
-- 约束：
--   · 不依赖首页数据、封面、网络；require 后即可 show；
--   · 全屏白底 + 标题 + 三块占位卡，e-ink 上就是一次正常 full；
--   · 只吞点击，不提供任何业务动作（避免骨架期间误触）。
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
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

    local title = TextWidget:new{
        text = "阅读X",
        face = Font:getFace("cfont", 30),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local hint = TextWidget:new{
        text = self.skeleton_text,
        face = Font:getFace("cfont", 18),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
    }
    local cards = VerticalGroup:new{ align = "center" }
    for _i = 1, 3 do
        cards[#cards + 1] = FrameContainer:new{
            bordersize = px(1),
            color = Blitbuffer.COLOR_LIGHT_GRAY,
            background = Blitbuffer.COLOR_WHITE,
            padding = 0,
            margin = 0,
            dimen = Geom:new{ x = 0, y = 0, w = math.floor(Screen:getWidth() * 0.82), h = px(92) },
            VerticalSpan:new{ width = px(14) },
        }
    end

    local group = VerticalGroup:new{ align = "center" }
    group[#group + 1] = VerticalSpan:new{ width = px(90) }
    group[#group + 1] = title
    group[#group + 1] = VerticalSpan:new{ width = px(10) }
    group[#group + 1] = hint
    group[#group + 1] = VerticalSpan:new{ width = px(48) }
    group[#group + 1] = cards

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
    -- 0.7.74：必须用 "full" 整屏基线刷新。骨架屏是首屏白底 + 三个占位框，
    -- 0.7.74 曾改成 panel_mode()（e-ink = "[partial]" no-merge），实测在 PW3 上
    -- 局部刷新只画出文字、三个占位框只剩一条竖线，残影/绘制不完整；且骨架屏
    -- 只在首次进入/关书回首页各出现一次，整屏 full 的开销可接受。回退到 full。
    UIManager:show(widget, "full")
    return widget
end

return M
