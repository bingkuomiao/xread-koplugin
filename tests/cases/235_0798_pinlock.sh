#!/bin/bash
# TC-235 0.7.98：PIN 密码锁屏（仿 KOReader/Kindle 原生）
# ① autosleep 休眠/唤醒钩子接入 PinLock：熄屏/合盖休眠记锁定，唤醒先弹全屏 PIN 页；
# ② 数字键盘、输入拦截、加盐 SHA-256 校验、输错提示与连续输错冷却；
# ③ 正确后回原页面；修改/开关密码需先验证当前密码；
# ④ 配置并入插件管理屏保区域，状态原地刷新；版本推进到 0.7.98。
CASE_ID="235_0798_pinlock"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-235 0.7.98 PIN 密码锁屏"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

sleep = read("xread/menus/autosleep.lua")
for token in (
    '"xread.menus.pinlock"', "pinlock_module()",
    "pin.on_suspend()", "pin.on_resume()", "pin.setup(plugin)",
):
    assert token in sleep, "autosleep 未接入 PIN 锁屏: %s" % token

pin = read("xread/menus/pinlock.lua") + "\n" + read("menus/pinlock_state")
for token in (
    'require("ffi/sha2")', "sha2.sha256", "pinlock_salt", "pinlock_hash",
    "pinlock_locked", "MAX_ATTEMPTS = 5", "COOLDOWN_SECONDS = 30",
    "function M.on_suspend()", "function M.on_resume()", "function M.show_lock()",
    "function M.open_setup(", "popup_blocked", "function M.setup(plugin)",
    "function M.set_ui(deps)", "ScreenClass = deps.screen_class or ScreenClass",
):
    assert token in pin, "pinlock.lua 缺少契约: %s" % token
assert "pin_set len=%d" in pin and "pin_set pin=" not in pin, "日志可能回显明文 PIN"

screen = read("xread/panels/pinlock_screen.lua")
for token in (
    'name = "xread_pinlock"', "covers_fullscreen = true", "modal = true",
    "function PinLockScreen:onKeyPress", "function PinLockScreen:onKeyRepeat",
    "function PinLockScreen:onGesture", "function PinLockScreen:onClose",
    'self.on_key(d)', "self.on_confirm", "self.on_clear", "self.on_delete",
):
    assert token in screen, "pinlock_screen.lua 缺少契约: %s" % token

upd = read("xread/menus/update.lua") + "\n" + read("xread/menus/boot_manage.lua")
for token in (
    'MB.group_title(_("屏保管理"))', 'MB.row(_("密码锁屏")', 'MB.row(_("修改密码")',
    "SHARED.services.pinlock.open_setup(self", 'after_verify = "disable"', 'after_verify = "enable"',
    "syncPinRows()", "pin_row:setValue", "Repaint.setDirty(dialog, Repaint.panel_mode())",
):
    assert token in upd, "插件管理屏保区域缺少 PIN 配置: %s" % token

mb = read("xread/panels/menu_builder.lua")
assert "function ParamRow:setValue(value)" in mb, "ParamRow 缺少原地更新取值接口"
sl = read("xread/core/settings_log.lua")
assert "pinlock_hash = true" in sl and "pinlock_salt = true" in sl, "PIN 哈希/盐日志未脱敏"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in (
    "xread/menus/pinlock.lua", "xread/panels/pinlock_screen.lua",
    "xread/menus/autosleep.lua", "xread/menus/update.lua", "xread/menus/boot_manage.lua",
    "xread/panels/menu_builder.lua", "xread/core/settings_log.lua",
    "dev/autotest_home_flow.lua", "_meta.lua",
):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0798_static=1")
PY
[ "$?" -eq 0 ] || fail "0.7.98 PIN 锁屏静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/pinlock_unit_test.lua" "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "PIN 锁屏纯 Lua 单测未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/235_pinlock.png"
emu_start "home" "pinlock_ui"
emu_wait_mark "flow=pinlock_ui done" 180
emu_settle 1
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.findall(r"pinlock_ui checks=(\d+) passed=(\d+) verdict=(\w+)", log)
if not m:
    print("FAIL missing pinlock_ui verdict")
    for line in log.splitlines():
        if "pinlock" in line:
            print("  ", line.strip())
    sys.exit(1)
checks, passed, verdict = m[-1]
print("pinlock_ui:", m[-1])
if checks != passed or verdict not in ("true", "PASS"):
    for line in log.splitlines():
        if "pinlock" in line:
            print("  ", line.strip())
    print("FAIL pinlock_ui assertions failed")
    sys.exit(1)
print("verdict=OK")
PY
[ "$?" -eq 0 ] || fail "PIN 锁屏模拟器运行验收未通过"
SHOT="$XREAD_SHOT_PATH"
assert_shot 10000 || fail "PIN 锁屏页截图无效"
emu_stop

case_finish