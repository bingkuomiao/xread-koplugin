#!/bin/bash
# TC-225 0.7.88：
# ① 骨架页「阅读X」末尾的 X 改用首页左上角同款品牌 logo（brand-x.png），资源缺失才回退文字 X。
# ② 自动休眠：优先复用 KOReader 内置 AutoSuspend（保持 Kindle t1 复位）；缺失时由 xread 兜底定时器接管。
# ③ 盒盖休眠：首次升级到 0.7.88 默认开启 Kindle 霍尔传感器（覆盖 0.7.72 遗留的 false），之后尊重用户关闭；
#    兜底触发前必须有 ReaderUI/FileManager 底座，避免重演「无 Screensaver UI → 唤醒后输入一直抑制」。
# ④ 休眠管理（自动休眠 / 合盖休眠）0.7.91 起在插件管理页，不再放首页设置页。
# ⑤ 版本号推进到 0.7.91。
CASE_ID="225_0788_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-225 0.7.88 骨架品牌 logo + 空闲/盒盖自动休眠契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

skel = read("uikit/skeleton")
assert 'IconRegistry.asset("brand-x.png")' in skel, "骨架页未读取品牌 logo 资源 brand-x.png"
assert 'IconRegistry.widget("brand-x"' in skel, "骨架页未装配品牌 logo 控件"
assert 'fallback_text = "X"' in skel, "骨架页缺少 logo 缺失时 X 兜底"
assert 'text = "阅读"' in skel and "HorizontalGroup:new{" in skel, "骨架页标题未按「阅读 + 品牌 logo」组合"
assert 'text = "阅读X"' not in skel.split('if not title then')[0], "骨架页正常路径仍直接渲染纯文字 阅读X"

sleep = read("menus/autosleep")
for token in (
    "function M.setup(plugin, shared)",
    "function M.suspend_now",
    "function M.ensure_cover_events",
    "M.DEFAULT_IDLE_MINUTES = 15",
    "kindle_hall_effect_sensor_enabled",
    "onToggleHallSensor",
    "hasHallSensor",
    "cover_sleep_default_0788",
    "idle_sleep_default_0788",
    "screensaver_ui_present",
    "trigger_reject",
    "mode=native",
    "mode=fallback",
    "auto_suspend_timeout_seconds",
    "UIManager:suspend()",
):
    assert token in sleep, "autosleep 缺少契约片段: %s" % token
assert "pcall" not in sleep, "autosleep 不得裸 pcall"

main = read("main")
assert 'require("xread.menus.autosleep").setup(self, SHARED)' in main, "main 未接入 autosleep.setup"
for token in ("ensureKindleCoverEvents", "kindle_hall_effect_sensor_enabled", "onToggleHallSensor", "hasHallSensor"):
    assert token not in main, "main 不应重新内联霍尔代码: %s" % token

settings = read("menus/settings")
assert "休眠管理" not in settings and "AutoSleep" not in settings, "首页设置页仍残留休眠管理"
update = read("menus/update") + "\n" + read("menus/boot_manage")
for token in ("休眠管理", "自动休眠", "开合盖休眠", "AutoSleep.set_idle_minutes", "AutoSleep.set_cover_enabled"):
    assert token in update, "插件管理页缺少休眠管理项: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/skeleton", "menus/autosleep",
            "menus/settings", "main", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0788_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.88 静态契约未通过"

# 纯 Lua 单测：桩掉 KOReader 宿主，验证兜底空闲休眠 / 无 UI 保护 / 盒盖默认迁移 / 原生 AutoSuspend 复用。
LUA_TEST="/tmp/xread_0788_autosleep_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local clock_now = 0
local timer_tasks = {}
local fake_timer = {
    after = function(key, delay, fn, scope) timer_tasks[key] = { delay = delay, fn = fn, scope = scope }; return key end,
    cancel = function(key) timer_tasks[key] = nil end,
    app_scope = function() return nil end,
}
local suspend_count = 0
local input_hook
local fake_ui = {
    getElapsedTimeSinceBoot = function() return clock_now end,
    suspend = function() suspend_count = suspend_count + 1 end,
    event_hook = { register = function(_, name, fn) if name == "InputEvent" then input_hook = fn end end },
}
local gsettings = { data = {} }
function gsettings:has(k) return self.data[k] ~= nil end
function gsettings:readSetting(k, d) if self.data[k] ~= nil then return self.data[k] end return d end
function gsettings:saveSetting(k, v) self.data[k] = v end
_G.G_reader_settings = gsettings

local power = { hall = false }
function power:hasHallSensor() return true end
function power:isHallSensorEnabled() return self.hall end
function power:onToggleHallSensor(on)
    self.hall = on and true or false
    gsettings:saveSetting("kindle_hall_effect_sensor_enabled", self.hall)
end
local fake_device = {
    getPowerDevice = function(self) return power end,
    canSuspend = function(self) return true end,
}
local logs = {}
local function fake_fmt(fmt, ...)
    if select("#", ...) == 0 then return tostring(fmt) end
    return string.format(tostring(fmt), ...)
end
local fake_plog = {
    dlog = function(tag, fmt, ...) logs[#logs + 1] = tostring(tag) .. " " .. fake_fmt(fmt, ...) end,
    dlogw = function(tag, fmt, ...) logs[#logs + 1] = tostring(tag) .. " " .. fake_fmt(fmt, ...) end,
}
local function probe(fn, ...)
    if type(fn) ~= "function" then return false, "not function" end
    local ok, a = pcall(fn, ...)
    return ok, a
end
local function safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return false
end
local fake_err = { scope = function() return { safe = safe, probe = probe } end }
local FM = { instance = nil }
local Reader = { instance = nil }
package.preload["device"] = function() return fake_device end
package.preload["ui/uimanager"] = function() return fake_ui end
package.preload["xread.core.timer"] = function() return fake_timer end
package.preload["xread.core.err"] = function() return fake_err end
package.preload["xread.core.plog"] = function() return fake_plog end
package.preload["apps/filemanager/filemanager"] = function() return FM end
package.preload["apps/reader/readerui"] = function() return Reader end
local wake_requests = 0
package.preload["xread.uikit.repaint"] = function() return { request_wake_cleanup = function() wake_requests = wake_requests + 1; return true end } end

package.path = plugin_root .. "/?.lua;" .. package.path
local AS = require("xread.menus.autosleep")

assert(AS.timeout_seconds(nil) == 900, "默认空闲阈值不是 15 分钟")
assert(AS.timeout_seconds(10) == 900, "旧 10 分钟设置未归一为 15 分钟")
assert(AS.normalize_minutes(10) == 15 and AS.normalize_minutes(1) == 1, "分钟归一错误")
assert(AS.timeout_seconds("5") == 300, "分钟转秒错误")
assert(AS.timeout_seconds(0) == 0 and AS.timeout_seconds(-3) == 0, "关闭阈值语义错误")
assert(AS.due(600, 600) == true and AS.due(599, 600) == false, "到期判定错误")

local function new_plugin()
    local s = {}
    local p = { ui = {}, _settings = s }
    function p:getSetting(k, d) local v = s[k]; if v == nil then return d end return v end
    function p:saveSetting(k, v) s[k] = v end
    return p
end
local plugin = new_plugin()

-- 升级迁移：0.7.72 遗留 G 设置 false，首次 0.7.88 默认开启盒盖休眠。
gsettings.data["kindle_hall_effect_sensor_enabled"] = false
gsettings.data["auto_suspend_timeout_seconds"] = 0
local shared = { services = { settings_log = {
        getSetting = function(self, k, d) return self:getSetting(k, d) end,
        saveSetting = function(self, k, v) return self:saveSetting(k, v) end,
    } } }
AS.setup(plugin, shared)
assert(power.hall == true, "首次升级未默认开启霍尔盒盖休眠")
assert(gsettings.data["kindle_hall_effect_sensor_enabled"] == true, "未持久化霍尔开启状态")
assert(plugin._settings.cover_sleep_default_0788 == true, "未写盒盖默认迁移标记")
assert(plugin.onSuspend and plugin.onResume, "未挂 Suspend/Resume 事件")
assert(timer_tasks["autosleep.detect"] ~= nil, "未安排启动后的模式判定")

-- 迁移标记存在后，用户关闭不应被再次覆盖。
power.hall = false
gsettings.data["kindle_hall_effect_sensor_enabled"] = false
AS.ensure_cover_events(plugin)
assert(power.hall == false, "迁移后仍强制重开盒盖休眠")

-- 开合盖休眠：打开即启用霍尔传感器（合盖休眠 + 开盖唤醒），关闭即写回 0。
assert(AS.set_cover_enabled(plugin, true) == true and power.hall == true, "开合盖休眠打开未同时启用合盖/开盖检测")
assert(AS.set_cover_enabled(plugin, false) == true and power.hall == false, "开合盖休眠关闭未禁用霍尔传感器")
assert(AS.set_cover_enabled(plugin, true) == true and power.hall == true, "开合盖休眠再次打开失败")
local wake_log = false
for _, l in ipairs(logs) do if tostring(l):find("close=sleep open=wake", 1, true) then wake_log = true end end
assert(wake_log, "开合盖休眠日志未声明合盖休眠/开盖唤醒双向")
-- 唤醒（含开盖 HALL_WAKEUP 与按键唤醒）必须请求 repaint 放行一次整屏清理。
AS.onResume()
assert(wake_requests == 1, "onResume 未请求夜间唤醒整屏清理")

-- 无内置 AutoSuspend 时走兜底定时器；0.05 分钟 = 3 秒（测试用）。
FM.instance = {}
plugin._settings.auto_sleep_minutes = 0.05
local detect = timer_tasks["autosleep.detect"]; timer_tasks["autosleep.detect"] = nil
detect.fn()
assert(AS.debug_state().mode == "fallback", "无原生插件时未进入兜底模式")
assert(timer_tasks["autosleep.idle"] ~= nil, "兜底模式未排空闲定时器")

clock_now = 2
input_hook()
clock_now = 4
local task = timer_tasks["autosleep.idle"]; timer_tasks["autosleep.idle"] = nil
task.fn()
assert(suspend_count == 0, "用户操作后计时未从最近一次输入重算")
assert(timer_tasks["autosleep.idle"] ~= nil, "未到期时未续排剩余时间")
clock_now = 5
task = timer_tasks["autosleep.idle"]; timer_tasks["autosleep.idle"] = nil
task.fn()
assert(suspend_count == 1, "空闲到期未触发 UIManager:suspend")

-- 无 UI 底座时拒绝休眠，避免 Screensaver skipped 后唤醒输入卡死。
FM.instance = nil
Reader.instance = nil
clock_now = 10
AS.reload(plugin)
clock_now = 13
task = timer_tasks["autosleep.idle"]; assert(task, "重排后缺少定时器")
timer_tasks["autosleep.idle"] = nil
task.fn()
assert(suspend_count == 1, "无 ReaderUI/FileManager 底座时仍触发了休眠")
assert(timer_tasks["autosleep.idle"] ~= nil, "无 UI 拒绝后未安排重试")

-- 有内置 AutoSuspend 时复用其计时，不再排第二套兜底定时器；设置页可同步改其阈值。
local native = {
    auto_suspend_timeout_seconds = 900,
    last_action_time = 0,
    unsched = 0, unsched_k = 0, started = 0, started_k = 0,
}
function native:_enabled() return self.auto_suspend_timeout_seconds > 0 end
function native:_unschedule() self.unsched = self.unsched + 1 end
function native:_unschedule_kindle() self.unsched_k = self.unsched_k + 1 end
function native:_start() self.started = self.started + 1 end
function native:_start_kindle() self.started_k = self.started_k + 1 end
FM.instance = { autosuspend = native }
plugin._settings.auto_sleep_minutes = nil
AS.reload(plugin)
assert(AS.debug_state().mode == "native", "存在启用中的 AutoSuspend 时未复用原生")
assert(timer_tasks["autosleep.idle"] == nil, "原生模式仍排了兜底定时器")
assert(AS.get_idle_minutes(plugin) == 15, "设置页未读到原生 15 分钟阈值")
AS.set_idle_minutes(plugin, 15)
assert(native.auto_suspend_timeout_seconds == 900, "设置页改阈值未同步到原生 AutoSuspend")
assert(gsettings.data["auto_suspend_timeout_seconds"] == 900, "设置页改阈值未持久化")
assert(native.unsched > 0 and native.started > 0 and native.started_k > 0, "原生 AutoSuspend 定时器未重排")
AS.set_idle_minutes(plugin, 0)
assert(native.auto_suspend_timeout_seconds == 0, "关闭自动休眠未同步到原生")
assert(AS.debug_state().mode == "disabled", "关闭后模式不是 disabled")
print("autosleep_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "autosleep 纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

# 模拟器实跑：启动后休眠控制器就绪（模拟器无 Kindle 霍尔传感器，盒盖应走 unsupported 分支不报错）
emu_start "home" "autosleep_probe"
emu_wait_mark "flow=autosleep_probe done" 120
assert_no_fatal
emu_stop
grep -q 'flow=autosleep_probe done verdict=PASS' "$EMU_LOG" || fail "休眠控制器启动流程未通过"
grep -q 'flow=autosleep_probe mode=\(native\|fallback\)' "$EMU_LOG" || fail "未进入 native/fallback 休眠模式"
grep -q '\[autosleep\] cover supported=0 enabled=0 action=unsupported' "$EMU_LOG" || fail "模拟器盒盖分支未安全降级"
grep -E 'flow=autosleep_probe|\[autosleep\] ' "$EMU_LOG" | tail -10 | while read -r l; do log "  $l"; done

case_finish