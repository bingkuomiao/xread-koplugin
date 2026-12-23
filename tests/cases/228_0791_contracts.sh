#!/bin/bash
# TC-228 0.7.91：真机反馈四项修复契约
# ① 休眠管理迁到插件管理页，自动休眠新增 1 分钟、去掉 10 分钟；插件管理整屏排布收紧。
# ② 本地书架也跟随 shelf_layout（3x3 / 4x4）。
# ③ 更多面板不再被已失效的 SHARED 引用去重挡住（点更多无反应）。
# ④ Kindle 原生状态栏（时间 / Wi-Fi）在启动、唤醒、首页/书架显示时隐藏。
# ⑤ 版本号推进到 0.7.91。
CASE_ID="228_0791_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-228 0.7.91 真机反馈四项修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

settings = read("xread/menus/settings.lua")
assert "休眠管理" not in settings, "首页设置页仍残留休眠管理"
assert "AutoSleep" not in settings, "首页设置页仍 require AutoSleep"

upd = read("xread/menus/update.lua") + "\n" + read("xread/menus/boot_manage.lua")
for token in (
    "休眠管理", "自动休眠", "合盖休眠", "AutoSleep.set_idle_minutes",
    "AutoSleep.set_cover_enabled", "IDLE_OPTIONS = { 0, 1, 5, 15, 30 }",
    "我的书架与本地书架同时生效。", "refreshBootManage",
):
    assert token in upd, "插件管理缺少 0.7.91 契约: %s" % token
assert "{ 0, 5, 10, 15, 30 }" not in upd, "自动休眠仍包含 10 分钟选项"
opt_line = next(l for l in upd.splitlines() if "IDLE_OPTIONS =" in l)
assert "10" not in opt_line, "自动休眠选项行仍含 10 分钟"

sleep = read("xread/menus/autosleep.lua")
for token in (
    "M.DEFAULT_IDLE_MINUTES = 15",
    "function M.normalize_minutes(value)",
    "if minutes == 10 then return 15 end",
    "function M.hide_kindle_statusbar(force)",
    "disableEnablePillow disable",
    "default_status_bar",
    "plugin.hideKindleStatusBar",
    'if type(a) == "boolean" then force = a end',
    "M.hide_kindle_statusbar(true)",
):
    assert token in sleep, "autosleep 缺少 0.7.91 契约: %s" % token
assert "M.DEFAULT_IDLE_MINUTES = 10" not in sleep, "默认自动休眠仍为 10 分钟"

local_books = read("xread/quick/local_books.lua")
assert "layout_mode = SHARED.services.settings_log.shelfLayoutMode(self)" in local_books, "本地书架未跟随书架布局设置"

mp = read("xread/panels/more_panel.lua")
for token in (
    "local function panel_alive(w)",
    "UIManager:isWidgetShown(w)",
    "if prev and not panel_alive(prev) then",
    "SHARED.more_panel_sig = nil",
    "M.panel_alive = panel_alive",
):
    assert token in mp, "更多面板缺少失效引用校验: %s" % token

for rel in ("xread/home/home_screen.lua", "xread/host/shelf_ui.lua", "xread/quick/local_books.lua"):
    assert "hideKindleStatusBar" in read(rel), "%s 未调用 Kindle 状态栏隐藏" % rel

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/settings.lua", "xread/menus/update.lua", "xread/menus/autosleep.lua",
            "xread/quick/local_books.lua", "xread/panels/more_panel.lua",
            "xread/home/home_screen.lua", "xread/host/shelf_ui.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0791_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.91 静态契约未通过"

# 纯 Lua 单测：更多面板 liveness 判定 + Kindle 状态栏隐藏命令
LUA_TEST="/tmp/xread_0791_unit_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local shown_ids = {}
local stack = {}
local fake_ui = {
    isWidgetShown = function(_, w) return shown_ids[w] == true end,
    _window_stack = stack,
    getElapsedTimeSinceBoot = function() return 0 end,
    suspend = function() end,
    event_hook = { register = function() end },
}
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
local fake_err = { scope = function() return scoped() end }
package.preload["xread.core.err"] = function() return fake_err end
package.preload["xread.core.perf"] = function()
    return { begin = function() end, finish = function() end }
end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["xread.uikit.repaint"] = function() return {} end
package.preload["ui/uimanager"] = function() return fake_ui end
package.preload["device"] = function() return { screen = { getWidth = function() return 800 end, getHeight = function() return 1200 end } } end
package.preload["xread.core.autotest"] = function() return { enabled = function() return false end, log = function() end, logf = function() end } end
package.preload["xread.uikit.ui_common"] = function() return { closeButtonSize = function() return 40 end } end
package.preload["xread.uikit.icon_registry"] = function() return { widget = function() return {} end } end
package.preload["xread.panels.menu_builder"] = function() return {} end
package.preload["gettext"] = function() return function(s) return s end end
package.path = plugin_root .. "/?.lua;" .. package.path
local MP = dofile(plugin_root .. "/xread/panels/more_panel.lua")
assert(type(MP.panel_alive) == "function", "缺少 panel_alive")
local dead = { _xread_panel = true }
assert(MP.panel_alive(dead) == false, "已不在窗口栈的面板被误判为存活")
assert(MP.panel_alive(nil) == false, "nil 面板被误判为存活")
assert(MP.panel_alive({ _miu_closed = true }) == false, "已标记关闭的面板被误判为存活")
shown_ids[dead] = true
assert(MP.panel_alive(dead) == true, "在屏面板未判定为存活")
-- isWidgetShown 缺失时退回扫描真实窗口栈
fake_ui.isWidgetShown = nil
stack[1] = { widget = dead }
assert(MP.panel_alive(dead) == true, "窗口栈回退判定失效")
local other = {}
assert(MP.panel_alive(other) == false, "窗口栈回退漏判不存在面板")

-- Kindle 状态栏隐藏
local exec_cmds = {}
local orig_exec = os.execute
os.execute = function(cmd) exec_cmds[#exec_cmds + 1] = tostring(cmd); return 0 end
local device_mod = { isKindle = true, getPowerDevice = function() return nil end, canSuspend = function() return true end }
package.loaded["device"] = nil
package.preload["device"] = function() return device_mod end
package.preload["xread.core.timer"] = function() return { after = function() end, cancel = function() end } end
package.preload["xread.core.plog"] = function() return { dlog = function() end, dlogw = function() end } end
local AS = dofile(plugin_root .. "/xread/menus/autosleep.lua")
assert(AS.hide_kindle_statusbar(true) == true, "Kindle 状态栏隐藏应返回成功")
assert(#exec_cmds == 1, "未执行 Kindle 状态栏隐藏命令")
local cmd = exec_cmds[1]
for _, token in ipairs({
    "lipc-set-prop com.lab126.pillow disableEnablePillow disable",
    "default_status_bar", "nativeBridge.hideMe()", "stop statusbar",
}) do
    assert(cmd:find(token, 1, true), "隐藏命令缺少: " .. token)
end
device_mod.isKindle = false
exec_cmds = {}
assert(AS.hide_kindle_statusbar(true) == false, "非 Kindle 不应执行隐藏命令")
assert(#exec_cmds == 0, "非 Kindle 设备执行了 lipc 命令")
os.execute = orig_exec
print("0791_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.7.91 纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

# 模拟器实跑：插件管理页含休眠管理且整屏排布不依赖滚动
SHOT="$EMU_LOG_DIR/228_boot_manage.png"
EMU_LOG="$EMU_LOG_DIR/228_boot_manage.emu.log"
emu_start "home" "boot_manage"
if emu_wait_mark "flow=boot_manage done" 180; then
    emu_settle 3
    emu_shot
    assert_shot 20000 || fail "插件管理面板截图无效"
    assert_no_fatal || fail "插件管理页出现致命错误"
    LINE=$(grep 'boot_manage_layout rows_h=' "$EMU_LOG" | tail -1)
    [ -n "$LINE" ] || fail "插件管理未输出排版高度"
    ROWS_H=$(echo "$LINE" | sed -E 's/.*rows_h=([0-9]+).*/\1/')
    SCREEN_H=$(echo "$LINE" | sed -E 's/.*screen_h=([0-9]+).*/\1/')
    [ -n "$ROWS_H" ] && [ "$ROWS_H" -gt 0 ] || fail "插件管理 rows_h 无效: $LINE"
    # 面板还有 header + 上下 pad，rows 本身至少要比屏高留出 160px 安全区
    [ $((ROWS_H + 160)) -le "$SCREEN_H" ] || fail "插件管理内容过高可能滚动: $LINE"
    log "  $LINE"
fi
emu_stop

case_finish
