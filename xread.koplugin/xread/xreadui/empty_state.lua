-- xread.koplugin/xread/xreadui/empty_state.lua
-- 空状态（0.6.200/0.6.201）。
--
-- spec：icon / title / hint 收敛成一份，页面只负责摆放：
--   shelf    书架 0 本
--   search   搜索无结果
--   stats    没有阅读记录
--   cache    暂无缓存
--   timeline 没有阅读足迹
-- 0.6.201 起支持全屏空态页（M.dialog），供搜索无结果这类「页面级」场景使用。

local CenterContainer = require("ui/widget/container/centercontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local TextWidget = require("ui/widget/textwidget")
local IconRegistry = require("xread.xreadui.icon_registry")
local Tokens = require("xread.xreadui.tokens")
local Geom = require("ui/geometry")

local M = {}

local SPECS = {
    shelf = {
        icon = "library",
        title = "书架还是空的",
        hint = "右上角「+」搜一本书，添加后就能直接开读",
    },
    search = {
        icon = "search",
        title = "没有找到这本书",
        hint = "换个书名或作者再试一次",
    },
    stats = {
        icon = "progress",
        title = "还没有阅读记录",
        hint = "读几章之后，这里会出现时长与阅读速度",
    },
    cache = {
        icon = "cache",
        title = "暂无缓存",
        hint = "打开一本书后会自动缓存后续章节",
    },
    timeline = {
        icon = "history",
        title = "还没有阅读足迹",
        hint = "读过的书会按日期出现在这里",
    },
}

function M.spec(kind)
    local s = SPECS[kind] or SPECS.shelf
    return { kind = kind or "shelf", icon = s.icon, title = s.title, hint = s.hint }
end

--- 只构造内容块（32px 图标 + 标题 + 提示），不带居中容器。
--- opts: title / hint / mode
function M.group(kind, opts)
    opts = opts or {}
    local spec = M.spec(kind)
    local mode = opts.mode or Tokens.default_mode()
    local icon = IconRegistry.widget(spec.icon, IconRegistry.SIZES.md, {
        state = "disabled",
        fgcolor = IconRegistry.state_fg("disabled", mode),
        fallback_text = "·",
    })
    local title = TextWidget:new{
        text = tostring(opts.title or spec.title),
        face = Tokens.face("subtitle", nil, nil, nil),
        fgcolor = Tokens.color("text_dim", mode),
    }
    local hint = TextWidget:new{
        text = tostring(opts.hint or spec.hint),
        face = Tokens.face("label", nil, nil, nil),
        fgcolor = Tokens.color("disabled", mode),
    }
    local group = VerticalGroup:new{
        align = "center",
        icon,
        VerticalSpan:new{ width = Tokens.sp("sm") },
        title,
        VerticalSpan:new{ width = Tokens.sp("xs") },
        hint,
    }
    return group, spec
end

--- 构造空态组件（居中：32px 图标 + 标题 + 提示）。
--- opts: width / height / mode / title / hint
function M.build(kind, opts)
    opts = opts or {}
    local Screen = require("device").screen
    local w = tonumber(opts.width) or Screen:getWidth()
    local h = tonumber(opts.height) or Screen:getHeight()
    local group, spec = M.group(kind, opts)
    return CenterContainer:new{
        dimen = Geom:new{ w = w, h = h },
        group,
    }, spec
end

-- ---------- 全屏空态页 ----------
-- 点任意处关闭；背景走当前色板（e-ink 纯白，夜间深色，不会半夜闪白）。
local InputContainer = require("ui/widget/container/inputcontainer")
local GestureRange = require("ui/gesturerange")
local Blitbuffer = require("ffi/blitbuffer")

local Canvas = require("ui/widget/widget"):extend{width = 1, height = 1, color = nil}
function Canvas:paintTo(bb, x, y)
    bb:paintRect(x, y, self.width, self.height, self.color or Blitbuffer.COLOR_WHITE)
end

local Dialog = InputContainer:extend{
    _xread_owned = true,
    width = 1, height = 1,
    on_close = nil,
    body = nil,
    bgcolor = nil,
}
function Dialog:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = {TapClose = {GestureRange:new{ges = "tap", range = self.dimen}}}
end
function Dialog:getSize() return self.dimen end
function Dialog:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, self.bgcolor or Blitbuffer.COLOR_WHITE)
    local csize = self.body:getSize()
    local cw, ch = csize.w, csize.h
    local ox = x + math.max(0, math.floor((self.width - cw) / 2))
    local oy = y + math.max(0, math.floor((self.height - ch) / 2))
    self.body:paintTo(bb, ox, oy)
end
function Dialog:onTapClose()
    if self.on_close then self.on_close() end
    return true
end

--- 构造全屏空态页（调用方负责 UIManager:show / close）。
function M.dialog(kind, opts)
    opts = opts or {}
    local mode = opts.mode or Tokens.default_mode()
    local Screen = require("device").screen
    local body = M.group(kind, { mode = mode, title = opts.title, hint = opts.hint })
    return Dialog:new{
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        on_close = opts.on_close,
        body = body,
        bgcolor = Tokens.color("bg", mode),
    }
end

return M
