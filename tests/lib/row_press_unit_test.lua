-- tests/lib/row_press_unit_test.lua — ParamRow 按压瞬态黑底白字 / 延迟回调纯 Lua 单测。
local plugin_root = assert(arg[1])
package.path = plugin_root .. "/?.lua;" .. package.path
local BLACK, WHITE, GRAY_D = "black", "white", "gray_d"
local function new_stub(opts)
    opts = opts or {}
    opts._set = opts._set or {}
    return opts
end
local function extend(self, proto)
    local cls = {}
    for k, v in pairs(proto or {}) do cls[k] = v end
    cls.__index = cls
    cls.extend = extend
    function cls:new(o)
        o = o or {}
        setmetatable(o, cls)
        if type(o.init) == "function" then o:init() end
        return o
    end
    return cls
end
local Widget = extend{}
local InputContainer = extend{}
function InputContainer.paintTo() return true end
local function simple_widget()
    return { new = function(cls, o) return new_stub(o) end }
end
local Geom = { new = function(cls, o) return o or {} end }
local GestureRange = { new = function(cls, o) return o or {} end }
local Screen = { scaleBySize = function(self, v) return v end }
local debounced = {}
local dirty_calls = {}
local force_repaints = 0
package.loaded["ui/uimanager"] = {
    forceRePaint = function(self) force_repaints = force_repaints + 1 end,
}
local Repaint = {
    panel_mode = function() return "[partial]" end,
    region_of = function(w) return w and w._screen_rect or nil end,
    setDirty = function(target, mode, rect)
        dirty_calls[#dirty_calls + 1] = { target = target, mode = mode, rect = rect }
    end,
    debounce = function(key, delay, fn)
        debounced[#debounced + 1] = { key = key, delay = delay, fn = fn }
    end,
}
local function text_widget() return { new = function(cls, o) return new_stub(o) end } end
package.preload["xread.core.err"] = function()
    return { scope = function()
        return { safe = function(fn, ...) if type(fn) ~= "function" then return false end return pcall(fn, ...) end,
            probe = function(fn, ...) if type(fn) ~= "function" then return false end return pcall(fn, ...) end }
    end }
end
package.preload["ui/widget/widget"] = function() return Widget end
package.preload["ui/widget/container/inputcontainer"] = function() return InputContainer end
package.preload["ui/widget/container/framecontainer"] = function() return simple_widget() end
package.preload["ui/widget/container/leftcontainer"] = function() return simple_widget() end
package.preload["ui/widget/container/rightcontainer"] = function() return simple_widget() end
package.preload["ui/widget/textwidget"] = function() return text_widget() end
package.preload["ui/widget/linewidget"] = function() return simple_widget() end
package.preload["ui/widget/horizontalgroup"] = function() return simple_widget() end
package.preload["ui/widget/horizontalspan"] = function() return simple_widget() end
package.preload["ui/widget/verticalgroup"] = function() return simple_widget() end
package.preload["ui/widget/verticalspan"] = function() return simple_widget() end
package.preload["ui/gesturerange"] = function() return GestureRange end
package.preload["ui/geometry"] = function() return Geom end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["device"] = function() return { screen = Screen } end
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = BLACK, COLOR_WHITE = WHITE, COLOR_GRAY_D = GRAY_D, COLOR_GRAY_B = "gray_b" }
end
package.preload["xread.uikit.repaint"] = function() return Repaint end
package.preload["xread.uikit.ui_common"] = function() return {} end
local MenuBuilder = require("xread.panels.menu_builder")
local MB = MenuBuilder.new{
    inner_w = 300, content_w = 260, hpad = 20, row_h = 50,
    faces = { row = {}, value = {} },
}
local function fire_debounced()
    local snap = debounced
    debounced = {}
    for _, item in ipairs(snap) do item.fn() end
end
local calls = 0
local row
row = MB.row("检查更新", "", function()
    calls = calls + 1
    assert(row._pressed == false, "回调执行前应先恢复正常态")
end, { arrow = true })
local dirty = 0
row.on_dirty = function(w) dirty = dirty + 1; assert(w == row, "on_dirty 应回传行自身") end
row:paintTo(nil, 10, 20)
assert(row._screen_rect and row._screen_rect.x == 10 and row._screen_rect.y == 20, "ParamRow 未记录绝对矩形")
assert(row[1].background == WHITE and row.label_widget.fgcolor == BLACK and row.value_widget.fgcolor == BLACK,
    "初始应为白底黑字")
assert(row:onTap() == true and calls == 0, "按下瞬间不应立即执行业务回调")
assert(force_repaints == 1, "按下瞬间未强制重绘，黑底白字会被后续弹窗刷新吞掉")
assert(row._pressed == true and row[1].background == BLACK, "按下瞬间整行未变黑底")
assert(row.label_widget.fgcolor == WHITE and row.value_widget.fgcolor == WHITE, "按下瞬间文字未变白色")
assert(dirty >= 1 and #debounced == 1 and debounced[1].delay == 0.12, "按下未触发 0.12s 延迟与局部刷新")
assert(row:onTap() == true and calls == 0 and #debounced == 1, "连点不应重复排队")
fire_debounced()
assert(calls == 1 and row._pressed == false, "按压缩回后未回调或未恢复")
assert(force_repaints == 1, "松开恢复正常态不应再次强制重绘")
assert(row[1].background == WHITE and row.label_widget.fgcolor == BLACK and row.value_widget.fgcolor == BLACK,
    "释放后未恢复白底黑字")
-- 选中态（翻页管理等）与按下态一致：黑底白字
local selected_row = MB.row("上下分区", "", function() end, { selected = true })
assert(selected_row[1].background == BLACK and selected_row.label_widget.fgcolor == WHITE and selected_row.value_widget.fgcolor == WHITE, "选中行初始应为黑底白字")
selected_row:onTap()
assert(force_repaints == 2, "选中行按下未强制重绘黑底白字")
assert(selected_row[1].background == BLACK and selected_row.label_widget.fgcolor == WHITE, "选中行按压应为黑底白字")
fire_debounced()
assert(selected_row[1].background == BLACK and selected_row.label_widget.fgcolor == WHITE and selected_row.value_widget.fgcolor == WHITE, "选中行释放后应保持黑底白字")
-- 纯展示行没有回调，不应进入按压态或产生刷新
local info_dirty = 0
local info_row = MB.row("插件版本", "0.8.140", nil, {})
info_row.on_dirty = function() info_dirty = info_dirty + 1 end
info_row:onTap()
assert(info_row._pressed == false and info_dirty == 0 and #debounced == 0, "无回调行不应有按压反馈")
-- 极端环境 Repaint.debounce 不可用时直接回调保证可点
local old_debounce = Repaint.debounce
Repaint.debounce = nil
local fallback_calls = 0
local fallback_row = MB.row("兜底", "", function() fallback_calls = fallback_calls + 1 end, {})
fallback_row:onTap()
Repaint.debounce = old_debounce
assert(fallback_calls == 1 and fallback_row._pressed == false, "debounce 缺失时未直接完成回调")
print("ROW PRESS UNIT PASS")