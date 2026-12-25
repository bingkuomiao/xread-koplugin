-- tests/lib/pinlock_unit_test.lua
-- 0.7.98 PIN 锁屏纯 Lua 单测（不启动 KOReader，只验证状态机/加盐校验/冷却/流程/重启保留）。
local plugin_root = assert(arg[1])
package.path = plugin_root .. "/?.lua;" .. package.path

local fake_time = 1700000000
local orig_time = os.time
os.time = function(t)
    if t ~= nil then return orig_time(t) end
    return fake_time
end

local function new_plugin(store)
    local p = { store = store or {} }
    function p:getSetting(key, default)
        local v = self.store[key]
        if v == nil or v == "" then return default end
        return v
    end
    function p:saveSetting(key, value)
        self.store[key] = value
    end
    return p
end
local function copy_table(t)
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

local ui_stack = {}
local ui = { _window_stack = ui_stack }
function ui:show(widget)
    self._window_stack[#self._window_stack + 1] = { widget = widget }
    return widget
end
function ui:close(widget)
    for i = #self._window_stack, 1, -1 do
        if self._window_stack[i].widget == widget then
            table.remove(self._window_stack, i)
            return true
        end
    end
    return false
end
function ui:isWidgetShown(widget)
    for i = 1, #self._window_stack do
        if self._window_stack[i].widget == widget then return true end
    end
    return false
end

local timers = {}
local Timer = {}
function Timer.after(key, delay, fn, scope) timers[key] = { delay = delay, fn = fn, scope = scope } end
function Timer.cancel(key) timers[key] = nil end
function Timer.app_scope() return nil end

local Err = {}
function Err.scope(tag)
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

local function stub_sha256(s)
    s = tostring(s)
    local h1, h2 = 5381, 52711
    for i = 1, #s do
        local b = s:byte(i)
        h1 = (h1 * 33 + b) % 4294967296
        h2 = (h2 * 65599 + b) % 4294967296
    end
    return string.format("%08x%08x", h1, h2):rep(4)
end

local ScreenClass = {}
function ScreenClass:new(opts)
    local s = { name = "xread_pinlock" }
    for k, v in pairs(opts or {}) do s[k] = v end
    s.views = {}
    function s:update_view(v)
        self.last_view = v
        self.views[#self.views + 1] = v
    end
    return s
end

package.preload["ui/uimanager"] = function() return ui end
package.preload["xread.core.timer"] = function() return Timer end
package.preload["xread.core.err"] = function() return Err end
package.preload["xread.core.plog"] = function() return { dlog = function() end, dlogw = function() end } end
package.preload["ffi/sha2"] = function() return { sha256 = stub_sha256 } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/util"] = function()
    return {
        template = function(s, ...)
            local args = { ... }
            return (tostring(s):gsub("%%(%d+)", function(i)
                return tostring(args[tonumber(i)] or "")
            end))
        end,
    }
end
package.preload["xread.uikit.repaint"] = function()
    return {
        panel_mode = function() return "ui" end,
        transition_mode = function() return "partial" end,
        setDirty = function() end,
        close = function(widget) if ui then ui:close(widget) end end,
    }
end
package.preload["xread.panels.pinlock_screen"] = function() return ScreenClass end

local PinLock = require("xread.menus.pinlock")
PinLock.set_ui{ timer = Timer, err = Err, repaint = require("xread.uikit.repaint"), screen_class = ScreenClass,
    shared = { services = { settings_log = {
        getSetting = function(self, k, d) return self:getSetting(k, d) end,
        saveSetting = function(self, k, v) return self:saveSetting(k, v) end,
    } } } }
local store = {}
local p1 = new_plugin(store)
PinLock.setup(p1)
assert(PinLock.is_enabled() == false, "默认不应开启密码锁屏")
assert(PinLock.set_pin(p1, "1234") == true, "设置 PIN 失败")
assert(PinLock.has_pin() and PinLock.is_enabled(), "设置 PIN 后状态不对")
assert(PinLock.verify_pin("1234") == true, "正确 PIN 校验失败")
assert(PinLock.verify_pin("1235") == false, "错误 PIN 被接受")
assert(store.pinlock_hash ~= "1234" and #store.pinlock_hash >= 32, "PIN 未哈希保存")
assert(store.pinlock_salt and #store.pinlock_salt >= 16, "未保存随机盐")
for _, v in pairs(store) do
    assert(tostring(v):find("1234", 1, true) == nil, "设置里残留明文 PIN")
end
assert(PinLock.set_pin(p1, "12ab") == false, "非数字 PIN 被接受")
assert(PinLock.set_pin(p1, "123") == false, "过短 PIN 被接受")

ui:show({ name = "base" })
assert(PinLock.on_suspend() == true, "休眠未记录锁定")
assert(store.pinlock_locked == true and PinLock.is_locked(), "锁定状态未落盘")
assert(PinLock.on_resume() == true, "唤醒未弹锁屏")
local dbg = PinLock.debug_state()
assert(dbg.locked and dbg.lock_shown and dbg.flow_kind == "unlock", "唤醒锁屏状态不对")
local lock = ui._window_stack[#ui._window_stack].widget
assert(lock and lock.name == "xread_pinlock", "锁屏页不在最顶层")
local probe = { name = "blocked_popup" }
ui:show(probe)
assert(not ui:isWidgetShown(probe), "锁屏期间其它弹窗未被拦截")

-- 连续输错 5 次进入 30 秒冷却
for _i = 1, PinLock.MAX_ATTEMPTS do
    for d in ("0000"):gmatch(".") do lock.on_key(d) end
    lock.on_confirm()
end
dbg = PinLock.debug_state()
assert(dbg.locked and dbg.cooldown > 0 and dbg.cooldown <= PinLock.COOLDOWN_SECONDS,
    "连续输错未进入冷却")
assert(store.pinlock_cooldown_until > fake_time, "冷却截止时间未落盘")
-- 冷却期间正确密码也不能通过
for d in ("1234"):gmatch(".") do lock.on_key(d) end
lock.on_confirm()
assert(PinLock.is_locked(), "冷却期间正确密码被放行")
-- 冷却结束后正确解锁
fake_time = fake_time + PinLock.COOLDOWN_SECONDS + 1
for d in ("1234"):gmatch(".") do lock.on_key(d) end
lock.on_confirm()
dbg = PinLock.debug_state()
assert(not dbg.locked and not dbg.lock_shown, "正确 PIN 未能解锁")
assert(not ui:isWidgetShown(lock), "解锁后锁屏页未关闭")
local probe2 = { name = "allowed_popup" }
ui:show(probe2)
assert(ui:isWidgetShown(probe2), "解锁后弹窗仍被错误拦截")
ui:close(probe2)

-- 修改密码：旧密码 -> 新密码 -> 确认（不一致重输）
local done_ok, done_action
PinLock.open_setup(p1, {
    after_verify = "set",
    on_done = function(ok, action) done_ok = ok; done_action = action end,
})
local cs = ui._window_stack[#ui._window_stack].widget
assert(cs and cs.name == "xread_pinlock" and PinLock.debug_state().flow_stage == "old",
    "修改密码未先要求旧密码")
local function feed(w, pin)
    for i = 1, #pin do w.on_key(pin:sub(i, i)) end
    w.on_confirm()
end
feed(cs, "1234")
assert(PinLock.debug_state().flow_stage == "new", "旧密码通过后未进入新密码输入")
feed(cs, "5678")
assert(PinLock.debug_state().flow_stage == "confirm", "新密码后未进入二次确认")
feed(cs, "5679")
assert(PinLock.debug_state().flow_stage == "new", "两次不一致未退回重输")
assert(cs.last_view and tostring(cs.last_view.status):find("不一致", 1, true), "不一致缺少提示")
feed(cs, "5678")
feed(cs, "5678")
assert(done_ok == true and done_action == "set", "修改密码完成回调未触发")
assert(PinLock.verify_pin("5678") and not PinLock.verify_pin("1234"), "新密码未生效")
assert(not ui:isWidgetShown(cs), "修改完成后设置页未关闭")

-- 关闭/开启均需当前密码
local disabled_ok = false
PinLock.open_setup(p1, {
    after_verify = "disable",
    on_done = function(ok, action) disabled_ok = (ok == true and action == "disable") end,
})
local ds = ui._window_stack[#ui._window_stack].widget
feed(ds, "5678")
assert(disabled_ok and not PinLock.is_enabled(), "验证关闭密码锁屏失败")
assert(PinLock.ui_state().lock_value == "关", "关闭后 UI 状态不对")

local enabled_ok = false
PinLock.open_setup(p1, {
    after_verify = "enable",
    on_done = function(ok, action) enabled_ok = (ok == true and action == "enable") end,
})
local es = ui._window_stack[#ui._window_stack].widget
feed(es, "5678")
assert(enabled_ok and PinLock.is_enabled(), "验证开启密码锁屏失败")
assert(PinLock.ui_state().lock_value == "开", "开启后 UI 状态不对")

-- 重启（新插件实例读取同一份设置）后仍保持锁定，并在启动后补弹锁屏
PinLock.on_suspend()
local p2 = new_plugin(copy_table(store))
PinLock.reload(p2)
assert(PinLock.debug_state().locked, "重启后未恢复已锁定状态")
PinLock.setup(p2)
assert(timers["pinlock.boot"], "启动后未安排补弹锁屏")
timers["pinlock.boot"].fn()
timers["pinlock.boot"] = nil
assert(PinLock.debug_state().lock_shown, "启动补弹锁屏未显示")

-- 相同 PIN 两次设置使用不同随机盐 -> 密文不同
local p3 = new_plugin({})
PinLock.setup(p3)
PinLock.set_enabled(p3, false)
PinLock.set_pin(p3, "1111")
local hash1 = p3.store.pinlock_hash
local salt1 = p3.store.pinlock_salt
PinLock.set_pin(p3, "1111")
assert(p3.store.pinlock_hash ~= hash1 and p3.store.pinlock_salt ~= salt1,
    "相同 PIN 未使用新的随机盐")

os.time = orig_time
print("pinlock_unit=1")