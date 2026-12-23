#!/bin/bash
# TC-233 0.7.96：修复 Kindle 原生状态栏隐藏判定（真实 Device.isKindle 是方法）
CASE_ID="233_0796_kindle_statusbar_method"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-233 0.7.96 Kindle 状态栏隐藏方法判定"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

sleep = read("xread/menus/autosleep.lua")
for token in (
    "local function is_kindle_device()",
    'if type(Device.isKindle) == "function" then',
    "return Device:isKindle()",
    "if not is_kindle_device() then return false end",
):
    assert token in sleep, "autosleep 缺少 Kindle 方法判定契约: %s" % token
assert "Device.isKindle == true) then return false" not in sleep, "仍保留布尔字段误判"

for rel in ("xread/home/home_screen.lua", "xread/host/shelf_ui.lua", "xread/quick/local_books.lua"):
    assert "hideKindleStatusBar" in read(rel), "%s 未调用 Kindle 状态栏隐藏" % rel
print("0796_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.96 Kindle 状态栏静态契约未通过"

LUA_TEST="/tmp/xread_0796_kindle_method_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local function scoped()
    return {
        safe = function(fn, ...)
            if type(fn) ~= "function" then return false end
            local ok, a = pcall(fn, ...)
            if ok then return true, a end
            return false
        end,
        probe = function(fn, ...)
            if type(fn) ~= "function" then return false end
            return pcall(fn, ...)
        end,
    }
end
package.preload["xread.core.err"] = function() return { scope = function() return scoped() end } end
package.preload["xread.core.perf"] = function() return { begin = function() end, finish = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["xread.uikit.repaint"] = function() return {} end
package.preload["ui/uimanager"] = function() return { event_hook = { register = function() end } } end
package.preload["xread.core.autotest"] = function() return { enabled = function() return false end, log = function() end, logf = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["xread.core.timer"] = function() return { after = function() end, cancel = function() end } end
package.preload["xread.core.plog"] = function() return { dlog = function() end, dlogw = function() end } end

local exec_cmds = {}
local orig_exec = os.execute
os.execute = function(cmd) exec_cmds[#exec_cmds + 1] = tostring(cmd); return 0 end

-- 真实 KOReader Kindle 设备：Device.isKindle 是方法，调用时必须带 Device self。
local device_method_calls = 0
local device_mod
device_mod = {
    isKindle = function(self)
        assert(self == device_mod, "Device:isKindle() 未以 Device 作为 self 调用")
        device_method_calls = device_method_calls + 1
        return true
    end,
    getPowerDevice = function() return nil end,
    canSuspend = function() return true end,
}
package.loaded["device"] = nil
package.preload["device"] = function() return device_mod end
package.path = plugin_root .. "/?.lua;" .. package.path
local AS = dofile(plugin_root .. "/xread/menus/autosleep.lua")

assert(AS.hide_kindle_statusbar(true) == true, "方法式 isKindle=true 时隐藏应成功")
assert(device_method_calls >= 1, "未调用 Device:isKindle() 方法")
assert(#exec_cmds == 1, "方法式 Kindle 未执行隐藏命令")
local cmd = exec_cmds[1]
local hide_pos = cmd:find("nativeBridge.hideMe()", 1, true)
local disable_pos = cmd:find("disableEnablePillow disable", 1, true)
assert(hide_pos and disable_pos, "隐藏命令缺少 hideMe 或 disableEnablePillow")
assert(hide_pos < disable_pos, "应先 hideMe 再 disableEnablePillow，避免 pillow 已停时 hideMe 不生效")
assert(cmd:find("stop statusbar", 1, true), "隐藏命令缺少 stop statusbar")

device_mod.isKindle = function() return false end
exec_cmds = {}
assert(AS.hide_kindle_statusbar(true) == false, "方法式 isKindle=false 不应执行隐藏")
assert(#exec_cmds == 0, "非 Kindle 设备执行了 lipc 命令")

-- 兼容简单布尔 mock / 旧设备表。
device_mod.isKindle = true
exec_cmds = {}
assert(AS.hide_kindle_statusbar(true) == true, "布尔字段 true 兼容路径失效")
assert(#exec_cmds == 1, "布尔字段兼容路径未执行命令")

os.execute = orig_exec
print("0796_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.7.96 Kindle 状态栏纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish