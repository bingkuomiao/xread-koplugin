#!/bin/bash
# TC-254 0.8.21：退出 KOReader 恢复 Kindle 状态栏；前光开关双图标；四格电池图标与 25% 分档
CASE_ID="254_0816_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-254 0.8.21 退出首页修复 / 前光图标 / 四格电池"

python3 - "$PLUGIN_SRC" <<'PY'
import re, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

# 1) 退出 KOReader 时恢复 Kindle 状态栏 / pillow
main = read("main.lua")
start = main.index("function XRead:onExit()")
block = main[start:start + 1800]
assert "showKindleStatusBar" in block, "onExit 未恢复 Kindle 状态栏"
assert "xread.menus.autosleep" in block, "onExit 缺少 autosleep 兜底恢复"
sleep = read("xread/menus/autosleep.lua")
for token in (
    "function M.show_kindle_statusbar()",
    "disableEnablePillow enable",
    "start statusbar",
    "default_status_bar",
    "nativeBridge.showMe()",
    "plugin.showKindleStatusBar",
    "M.show_kindle_statusbar()",
):
    assert token in sleep, "autosleep 缺少退出恢复契约: %s" % token
cmd_start = sleep.index("function M.show_kindle_statusbar()")
cmd_block = sleep[cmd_start:cmd_start + 1000]
assert cmd_block.index("disableEnablePillow enable") < cmd_block.index("nativeBridge.showMe()"), \
    "恢复命令应先启用 pillow 再 showMe"
assert cmd_block.index("start statusbar") < cmd_block.index("nativeBridge.showMe()"), \
    "恢复命令应先启动 statusbar 再 showMe"

# 2) 前光开关使用独立灯泡图标，且开 / 关图标明显区分（不再用太阳）
fl = read("resources/icons/xread/frontlight.svg")
fl_on = read("resources/icons/xread/frontlight-on.svg")
fl_off = read("resources/icons/xread/frontlight-off.svg")
night = read("resources/icons/xread/night.svg")
assert fl_on != fl_off, "前光开 / 关图标仍相同"
assert fl_on != night and fl_off != night, "前光图标仍与夜晚图标相同"
assert "M12 1.2v1.3" in fl_on and "M4 4 20 20" not in fl_on, "前光开启图标缺少光芒"
assert "M12 1.2v1.3" not in fl_off and "M4 4 20 20" not in fl_off, "前光关闭图标应为无斜线普通灯泡"
assert fl == fl_off, "frontlight.svg 未同步为关闭灯泡图标"
for svg in (fl, fl_on, fl_off):
    assert 'viewBox="0 0 24 24"' in svg and "a6.7 6.7" in svg, "前光灯泡未加胖到统一图标体量"
ui = read("xread/reader/reader_toolbar_ui.lua")
assert 'icon_on = "frontlight-on"' in ui and 'icon_off = "frontlight-off"' in ui, "前光按钮未配置开关双图标"
tb = read("xread/uikit/reader_toolbar.lua") + read("xread/uikit/reader_toolbar_content.lua")
assert "entry.active == true and entry.icon_on" in tb and "entry.icon_off" in tb, "工具栏未按 active 切换前光图标"

# 3) 四格电池图标与 25% 分档
for level in range(5):
    svg = read(f"resources/icons/xread/battery-{level}.svg")
    bars = len(re.findall(r'd="M[\d.]+ 10v4"', svg))
    assert bars == level, f"battery-{level}.svg 竖线数量 {bars} != {level}"
fb = read("resources/icons/xread/battery.svg")
assert len(re.findall(r'd="M[\d.]+ 10v4"', fb)) == 4, "battery.svg 兜底应为四条竖线"
icon = read("xread/uikit/icon_registry.lua")
for token in ("if pct <= 25 then return 1 end", "if pct <= 50 then return 2 end",
              "if pct <= 75 then return 3 end", "return 4"):
    assert token in icon, "电池四格分档缺失: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/menus/autosleep.lua", "xread/uikit/icon_registry.lua",
            "xread/uikit/reader_toolbar.lua", "xread/reader/reader_toolbar_ui.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0816_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 静态契约未通过"

LUA_TEST="/tmp/xread_0816_restore_test.lua"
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

local device_mod
device_mod = {
    isKindle = function(self)
        assert(self == device_mod, "Device:isKindle() 未以 Device 作为 self 调用")
        return true
    end,
    getPowerDevice = function() return nil end,
    canSuspend = function() return true end,
}
package.loaded["device"] = nil
package.preload["device"] = function() return device_mod end
package.path = plugin_root .. "/?.lua;" .. package.path
local AS = dofile(plugin_root .. "/xread/menus/autosleep.lua")

assert(AS.show_kindle_statusbar() == true, "Kindle 恢复状态栏应返回成功")
assert(#exec_cmds == 1, "Kindle 恢复状态栏未执行命令")
local cmd = exec_cmds[1]
local enable_pos = cmd:find("disableEnablePillow enable", 1, true)
local start_pos = cmd:find("start statusbar", 1, true)
local show_pos = cmd:find("nativeBridge.showMe()", 1, true)
assert(enable_pos and start_pos and show_pos, "恢复命令缺少 enable / start statusbar / showMe")
assert(enable_pos < show_pos and start_pos < show_pos, "恢复命令顺序不正确")

device_mod.isKindle = function() return false end
exec_cmds = {}
assert(AS.show_kindle_statusbar() == false, "非 Kindle 不应执行恢复命令")
assert(#exec_cmds == 0, "非 Kindle 设备执行了恢复命令")

os.execute = orig_exec
print("0816_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.21 退出恢复状态栏单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish