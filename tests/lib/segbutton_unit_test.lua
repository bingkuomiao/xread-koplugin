-- tests/lib/segbutton_unit_test.lua — SegButton 按压瞬态黑底白字 / 区域局部刷新纯 Lua 单测。
local plugin_root = assert(arg[1])
package.path = plugin_root .. "/?.lua;" .. package.path
local BLACK, WHITE = "black", "white"
local WidgetState = {}
local function new_stub(opts) return opts or {} end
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
local InputContainer = extend{}
function InputContainer.paintTo() return true end
function InputContainer.free(self) self._freed = true end
local function simple_widget() return { new = function(cls, o) return new_stub(o) end } end
local timers, cancelled = {}, 0
local Timer = {}
function Timer.key_for(obj, tag) return tag .. "#" .. tostring(obj) end
function Timer.after(key, delay, fn, scope) timers[key] = { delay = delay, fn = fn } return key end
function Timer.cancel(key) if timers[key] then timers[key] = nil; cancelled = cancelled + 1 end end
function Timer.app_scope() return nil end
local Geom = { new = function(cls, o) return o end }
local GestureRange = { new = function(cls, o) return o end }
local Screen = { scaleBySize = function(self, v) return v end }
package.preload["ui/widget/container/inputcontainer"] = function() return InputContainer end
package.preload["ui/widget/container/framecontainer"] = function() return simple_widget() end
package.preload["ui/widget/container/centercontainer"] = function() return simple_widget() end
package.preload["ui/widget/textwidget"] = function() return simple_widget() end
package.preload["ui/widget/horizontalgroup"] = function() return simple_widget() end
package.preload["ui/widget/horizontalspan"] = function() return simple_widget() end
package.preload["ui/widget/button"] = function() return simple_widget() end
package.preload["ui/gesturerange"] = function() return GestureRange end
package.preload["ui/geometry"] = function() return Geom end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["device"] = function() return { screen = Screen } end
package.preload["ffi/blitbuffer"] = function() return { COLOR_BLACK = BLACK, COLOR_WHITE = WHITE } end
package.preload["xread.core.autotest"] = function() return { enabled = function() return false end, logf = function() end } end
package.preload["xread.core.timer"] = function() return Timer end
local SettingRows = require("xread.panels.setting_rows")
local SegButton = SettingRows.segButton({})
local function center_fg(btn) return btn[1][1][1].fgcolor end
local function fire_all()
    local snap = {}
    for k, v in pairs(timers) do snap[#snap + 1] = { k, v } end
    for _, kv in ipairs(snap) do
        timers[kv[1]] = nil
        kv[2].fn()
    end
end
local calls, dirty = 0, 0
local btn
btn = SegButton:new{
    text = "清除", width = 100, height = 40, active = false,
    callback = function()
        calls = calls + 1
        btn:setActive(false)   -- 动作结束恢复常态，仍应先完成按压黑底反馈
    end,
}
btn.on_dirty = function(w) dirty = dirty + 1; assert(w == btn, "on_dirty 应回传按钮自身") end
btn:paintTo(nil, 12, 34)
assert(btn._screen_rect and btn._screen_rect.x == 12 and btn._screen_rect.y == 34, "按钮未记录屏幕区域")
assert(btn[1].background == WHITE and center_fg(btn) == BLACK, "初始应为白底黑字")
assert(btn:onTap() == true, "onTap 未消费点击")
assert(btn._pressed == true and calls == 0, "按下瞬间未先进入按压态（不应立即执行业务回调）")
assert(btn[1].background == BLACK and center_fg(btn) == WHITE, "按下瞬间未变黑底白字")
assert(dirty >= 1, "按下瞬间未触发局部刷新")
assert(btn:onTap() == true and calls == 0, "连点不应重复触发")
fire_all()
assert(calls == 1 and btn._pressed == false, "按压缩回后未执行业务回调")
assert(btn[1].background == WHITE and center_fg(btn) == BLACK, "回调恢复后未回到白底黑字")
assert(dirty >= 2, "恢复后未再次局部刷新")
local active_btn = SegButton:new{ text = "调试", width = 80, height = 40, active = true, callback = function() end }
active_btn.on_dirty = function() dirty = dirty + 1 end
active_btn:paintTo(nil, 0, 0)
active_btn:onTap()
assert(active_btn._pressed == true and active_btn[1].background == BLACK, "选中态按压未保持黑底")
fire_all()
assert(active_btn._pressed == false and active_btn[1].background == BLACK and center_fg(active_btn) == WHITE,
    "选中态释放后应回到选中黑底白字")
local freed_calls = 0
local freed_btn = SegButton:new{ text = "同步", width = 80, height = 40, callback = function() freed_calls = freed_calls + 1 end }
freed_btn:paintTo(nil, 0, 0)
freed_btn:onTap()
local before = cancelled
freed_btn:free()
assert(cancelled > before and freed_btn._alive == false, "free 未撤销按压定时器")
fire_all()
assert(freed_calls == 0, "已释放按钮的按压定时器仍触发了回调")
print("segbutton_unit=1")