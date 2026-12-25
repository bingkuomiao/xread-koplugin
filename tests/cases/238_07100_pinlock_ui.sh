#!/bin/bash
# TC-238 0.7.110：PIN 锁屏 UI 改版（图3极简键盘 + 图2按键高亮 + 屏保背景 + 无整屏闪烁）
CASE_ID="238_07100_pinlock_ui"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-238 0.7.110 PIN 锁屏 UI 极简键盘与局部刷新"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)
def runtime_allow_guard_ok(pin):
    return pin.index("runtime.allow_saver_show = true") < pin.index("Safe.probe(orig_show") < pin.index("runtime.allow_saver_show = false")

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

screen = read("panels/pinlock_screen")
for token in (
    "WallpaperBg", "self.wallpaper_bg", "bb:blitFrom", "self.bg_bb",
    'title = tostring(self.title or _("输入密码"))', "input_placeholder",
    "IconWidget", 'self.kind == "backspace"', "icon_kind", "icon_w", "icon_h",
    "KeyButton:_set_pressed", "bb:paintRoundedRect", "self.text_color",
    "refresh_region", "_changed_region", "opts.placeholder", "input_line",
    "self.backspace_btn", "self.enter_btn", "_finish_press",
    "_input_text_region", "input_region",
    "card_refresh_region",
):
    assert token in screen, "pinlock_screen.lua 缺少新界面契约: %s" % token
assert "digit_btn(" not in screen, "旧版大矩形按键模板仍在"
assert 'Repaint.setDirty(self, Repaint.panel_mode())\n' not in screen, \
    "输入刷新仍存在整屏 setDirty，会每输一位闪屏"

pin = read("menus/pinlock")
for token in (
    "capture_bg()", "Screen.bb:copy()", "release_bg()", "bg_bb = runtime.bg_bb",
    "input_display(flow)", 'placeholder = runtime.input == ""',
    'title = _("输入密码"), prompt = _("输入密码")', "has_bg = runtime.bg_bb ~= nil",
    "if not already and not runtime.bg_bb then capture_bg(true) end", "close_screen(kind == \"config\", mode)",
    "local mode = Repaint.transition_mode()", "runtime.bg_from_saver", "Repaint.on_after_paint", "saver_held", "Screensaver.close = function",
    "screen.refreshFull = function() end", "UIManager:show(screen, mode)",
    "orig_dirty = UIManager.setDirty", 'if mode ~= "full" then return orig_dirty',
    "runtime.allow_saver_show", "not runtime.allow_saver_show",
):
    assert token in pin, "pinlock.lua 缺少屏保快照背景/占位符契约: %s" % token
assert 'readSetting("screensaver_delay")' not in pin, "Screensaver.close 不应按 screensaver_delay 决定是否保持屏保"
assert runtime_allow_guard_ok(pin), "Screensaver.show 未放行屏幕保护控件（会露出首页）"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("menus/pinlock", "panels/pinlock_screen",
            "core/local_util", "menus/updater"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("07100_pinlock_ui_static=1")
PY
[ "$?" -eq 0 ] || fail "0.7.110 PIN 锁屏 UI 静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/pinlock_unit_test.lua" "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "PIN 锁屏纯 Lua 单测未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/238_pinlock_ui.png"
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
    sys.exit(1)
checks, passed, verdict = m[-1]
print("pinlock_ui:", m[-1])
if int(checks) < 31 or checks != passed or verdict not in ("true", "PASS"):
    for line in log.splitlines():
        if "pinlock" in line:
            print("  ", line.strip())
    print("FAIL pinlock_ui assertions failed")
    sys.exit(1)
print("verdict=OK")
PY
[ "$?" -eq 0 ] || fail "PIN 锁屏 UI 模拟器运行验收未通过"
SHOT="$XREAD_SHOT_PATH"
assert_shot 10000 || fail "PIN 锁屏改版页截图无效"
emu_stop

case_finish