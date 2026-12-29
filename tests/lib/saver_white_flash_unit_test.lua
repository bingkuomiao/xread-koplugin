-- tests/lib/saver_white_flash_unit_test.lua
-- 0.8.7 回归契约：未开启 PIN 锁屏时，Kindle 图片屏保也不应在绘制前整屏 refreshFull 刷白。
local plugin_root = assert(arg[1])
package.path = plugin_root .. "/?.lua;" .. package.path

local ui = { _window_stack = {} }
function ui:show(widget) table.insert(self._window_stack, { widget = widget }); return widget end
function ui:close() return true end
function ui:isWidgetShown(widget)
    for _, entry in ipairs(self._window_stack) do
        if entry.widget == widget then return true end
    end
    return false
end

local Timer = { after = function() end, cancel = function() end }
local Err = {}
function Err.scope()
    local S = {}
    function S.safe(fn, ...)
        if type(fn) ~= "function" then return false, "not-a-function" end
        local res = { pcall(fn, ...) }
        if res[1] then return true, unpack(res, 2, #res) end
        return false, "EFK0001", tostring(res[2])
    end
    function S.probe(fn, ...)
        if type(fn) ~= "function" then return false, "not-a-function" end
        return pcall(fn, ...)
    end
    return S
end

local Screen = { clear_calls = 0, refresh_calls = 0 }
function Screen:refreshFull()
    self.refresh_calls = self.refresh_calls + 1
end
local original_refresh = Screen.refreshFull
local device = { screen = Screen, kindle = true }
function device:isKindle() return self.kindle == true end

local saver = {
    image_mode = true,
    background = true,
    show_fails = false,
}
function saver:modeIsImage() return self.image_mode end
function saver:withBackground() return self.background end
function saver:show()
    Screen.clear_calls = Screen.clear_calls + 1
    Screen:refreshFull(0, 0, 100, 200)
    if self.show_fails then error("show failed") end
    return "shown"
end
function saver:close() return true end
function saver:close_widget() return true end

package.preload["ui/uimanager"] = function() return ui end
package.preload["xread.core.timer"] = function() return Timer end
package.preload["xread.core.err"] = function() return Err end
package.preload["xread.core.plog"] = function() return { dlog = function() end, dlogw = function() end } end
package.preload["ffi/sha2"] = function() return { sha256 = function() return string.rep("0", 64) end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/util"] = function() return { template = function(s) return s end } end
local repaint_stub
repaint_stub = { begin_calls = 0, end_calls = 0, panel_mode = function() return "ui" end, setDirty = function() end,
    close = function() end, on_after_paint = function() end,
    begin_quiet_gc16 = function() repaint_stub.begin_calls = repaint_stub.begin_calls + 1 end,
    end_quiet_gc16 = function() repaint_stub.end_calls = repaint_stub.end_calls + 1 end }
package.preload["xread.uikit.repaint"] = function() return repaint_stub end
package.preload["xread.panels.pinlock_screen"] = function() return { new = function() return {} end } end
package.preload["device"] = function() return device end
package.preload["ui/screensaver"] = function() return saver end

local PinLock = require("xread.menus.pinlock")
PinLock.set_ui{ timer = Timer, err = Err, repaint = require("xread.uikit.repaint"), screen_class = require("xread.panels.pinlock_screen"),
    shared = { services = { settings_log = {
        getSetting = function(self, k, d) return self:getSetting(k, d) end,
        saveSetting = function(self, k, v) return self:saveSetting(k, v) end,
    } } } }
local store = {}
local plugin = { store = store }
function plugin:getSetting(key, default)
    local v = self.store[key]
    if v == nil or v == "" then return default end
    return v
end
function plugin:saveSetting(key, value) self.store[key] = value end
PinLock.setup(plugin)
assert(not PinLock.is_enabled(), "测试前置：PIN 锁屏应默认关闭")

-- 1) 关闭 PIN 时（真机最常见路径），Kindle 图片屏保仍必须压制绘制前的整屏刷白。
Screen.refresh_calls, Screen.clear_calls = 0, 0
assert(saver:show() == "shown", "屏保 show 返回值丢失")
assert(Screen.refresh_calls == 0,
    "未开 PIN 时 Kindle 图片屏保仍在 show 内整屏 refreshFull 刷白，calls=" .. tostring(Screen.refresh_calls))
assert(Screen.clear_calls == 1, "屏保 clear 调用次数不对")
assert(Screen.refreshFull == original_refresh, "show 返回后未恢复 Screen.refreshFull")
assert(repaint_stub.begin_calls == 1 and repaint_stub.end_calls == 1,
    "Kindle 图片屏保 show 未进入/退出 quiet GC16 守卫")

-- 2) 非图片屏保模式仍保留 KOReader 自己的刷新行为。
saver.image_mode = false
Screen.refresh_calls = 0
saver:show()
assert(Screen.refresh_calls == 1, "非图片屏保不应被压制刷白防护")
saver.image_mode = true

-- 3) 非 Kindle 不接管 KOReader 的原生屏保刷新。
device.kindle = false
Screen.refresh_calls = 0
saver:show()
assert(Screen.refresh_calls == 1, "非 Kindle 设备不应压制 refreshFull")
device.kindle = true

-- 4) 开启 PIN 后既有行为保持，且异常返回时仍恢复 refreshFull。
assert(PinLock.set_pin(plugin, "1234"), "设置 PIN 失败")
Screen.refresh_calls = 0
saver:show()
assert(Screen.refresh_calls == 0, "开启 PIN 后 Kindle 图片屏保仍刷白")
saver.show_fails = true
local ok = pcall(saver.show, saver)
assert(ok, "show 异常应被守卫吸收")
assert(Screen.refreshFull == original_refresh, "show 异常后未恢复 Screen.refreshFull")
Screen:refreshFull(0, 0, 1, 1)
assert(Screen.refresh_calls == 1, "恢复后的 refreshFull 不可用")
saver.show_fails = false

-- 5) 0.8.130：唤醒关闭屏保与显式 close 都延长 quiet GC16 窗口，覆盖 Kindle 3s 后的 full。
local b, e = repaint_stub.begin_calls, repaint_stub.end_calls
assert(saver:close_widget() == true, "close_widget 返回值丢失")
assert(repaint_stub.begin_calls == b and repaint_stub.end_calls == e + 1, "唤醒关闭屏保未结束 quiet GC16")
b, e = repaint_stub.begin_calls, repaint_stub.end_calls
assert(saver:close() == true, "close 返回值丢失")
assert(repaint_stub.begin_calls == b + 1 and repaint_stub.end_calls == e + 1, "显式关闭 Kindle 图片屏保未包裹 quiet GC16")

print("saver_white_flash_unit=PASS")