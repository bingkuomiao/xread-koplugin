-- 0.8.132 CloseButton 按压态纯 Lua 单测（桩掉 KOReader 控件/绘制，只验证状态与刷新）。
local PLUGIN_SRC = assert(os.getenv("XREAD_PLUGIN_SRC"), "XREAD_PLUGIN_SRC missing")

local function fails(msg) print("CLOSE UNIT FAIL " .. msg); os.exit(1) end
local function eq(got, want, name)
    if got ~= want then fails(name .. " got=" .. tostring(got) .. " want=" .. tostring(want)) end
    print("CLOSE UNIT OK " .. name)
end

-- 1) 基础 Widget 类与容器桩
local WidgetBase = {}
WidgetBase.__index = WidgetBase
function WidgetBase:extend(subclass_prototype)
    local o = subclass_prototype or {}
    setmetatable(o, self)
    self.__index = self
    return o
end
function WidgetBase:new(o)
    o = self:extend(o)
    if o.init then o:init() end
    return o
end
function WidgetBase:paintTo(bb, x, y) end
function WidgetBase:getSize() return self.dimen end

local function container_module()
    local C = WidgetBase:extend{}
    function C:paintTo(bb, x, y) end
    return C
end

local BB = { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_GRAY = 2, COLOR_GRAY_E = 3 }
local Geom = { new = function(_, o) return o or {} end }

local function preload(name, mod) package.preload[name] = function() return mod end end
preload("xread.core.err", { scope = function()
    return { safe = function(f, ...) local ok, v = pcall(f, ...) return ok, v end,
             probe = function() return false, nil end }
end })
preload("ui/widget/container/inputcontainer", WidgetBase)
preload("ui/widget/container/centercontainer", container_module())
preload("ui/widget/container/rightcontainer", container_module())
preload("ui/widget/container/framecontainer", container_module())
preload("ui/widget/textwidget", WidgetBase)
preload("ui/widget/widget", WidgetBase)
preload("ui/gesturerange", { new = function(_, o) return o or {} end })
preload("ui/font", { getFace = function(_, name, size) return { name = name, size = size } end })
preload("ffi/blitbuffer", BB)
preload("ui/geometry", Geom)
package.preload["device"] = function()
    return { screen = { scaleBySize = function(_, n) return n end } }
end

local uc = dofile(PLUGIN_SRC .. "/xread/uikit/ui_common.lua")

-- 2) 注入运行时：记录 setDirty / forceRePaint，模拟窗口栈
local dirty, repaints = {}, 0
local stack = {}
local host = { name = "host" }
stack[1] = { widget = host }
local UIManager = {
    _window_stack = stack,
    isWidgetShown = function(_, w)
        for _, entry in ipairs(stack) do if entry.widget == w then return true end end
        return false
    end,
    forceRePaint = function() repaints = repaints + 1 end,
}
local Repaint = {
    setDirty = function(target, mode, rect)
        dirty[#dirty + 1] = { target = target, mode = mode, rect = rect }
    end,
}
uc.setupCardParts({ Repaint = Repaint, UIManager = UIManager,
    C_BG = BB.COLOR_WHITE, C_FG = BB.COLOR_BLACK, C_LINE_SUB = BB.COLOR_GRAY, FACE_BTN = 12 })

-- 3) 常态无底色，点击后宿主仍显示（校验失败未关闭）→ 恢复常态
local stays = true
local cb = uc.closeButtonAtEdge(function() stays = not stays end, 0, 36)
eq(cb._pressed, false, "init_not_pressed")
eq(cb._glyph_tw.fgcolor, BB.COLOR_BLACK, "init_glyph_black")
eq(cb._glyph_box.background, nil, "init_no_bg")
cb:paintTo(nil, 100, 200)
eq(cb:onTap(), true, "ontap_swallow")
eq(cb._pressed, false, "stays_restored")
eq(cb._glyph_tw.fgcolor, BB.COLOR_BLACK, "stays_glyph_black")
eq(cb._glyph_box.background, nil, "stays_no_bg")
eq(#dirty, 2, "stays_two_dirty")
eq(dirty[1].target, host, "dirty_host")
eq(dirty[1].mode, "ui", "dirty_mode_ui")
eq(dirty[1].rect.x, 100, "dirty_rect_x")
eq(dirty[1].rect.y, 200, "dirty_rect_y")
eq(repaints, 2, "stays_repaInts")

-- 4) 点击后回调直接关闭宿主 → 保持按压态（黑底白色符号）随弹窗消失
dirty, repaints = {}, 0
local cb2 = uc.closeButtonAtEdge(function() stack[1] = nil end, 0, 36)
cb2:paintTo(nil, 10, 20)
eq(cb2:onTap(), true, "close_swallow")
eq(cb2._pressed, true, "close_keeps_pressed")
eq(cb2._glyph_tw.fgcolor, BB.COLOR_WHITE, "close_glyph_white")
eq(cb2._glyph_box.background, BB.COLOR_BLACK, "close_bg_black")
eq(#dirty, 1, "close_one_dirty")
eq(dirty[1].target, host, "close_dirty_host")
eq(repaints, 1, "close_one_repaint")

-- 5) 同一次按压内防连点
eq(cb2:onTap(), true, "double_tap_swallowed")
eq(#dirty, 1, "double_tap_no_extra_dirty")

print("CLOSE UNIT PASS")
