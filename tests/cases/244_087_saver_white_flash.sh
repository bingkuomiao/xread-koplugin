#!/bin/bash
# TC-244 0.8.7：Kindle 休眠进入图片屏保前不再整屏刷白（未开启 PIN 锁屏同样生效）
CASE_ID="244_087_saver_white_flash"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-244 0.8.7 图片屏保前禁止整屏刷白"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

pin = read("xread/menus/pinlock.lua")
for token in (
    "local pin_on = runtime.enabled and runtime.hash ~= \"\" and runtime.loaded",
    "local suppress, screen = false",
    "screen.refreshFull = function() end",
    "if pin_on then runtime.allow_saver_show = true end",
    "if pin_on then runtime.allow_saver_show = false end",
):
    assert token in pin, "pinlock.lua 缺少 0.8.7 屏保去白闪契约: %s" % token
assert pin.index("local pin_on = runtime.enabled") < pin.index("local suppress, screen = false"), \
    "屏保刷白压制被错误放进 PIN 开启分支"
assert "local res = orig_show(self, ...); watch_saver_paint(self); return res" not in pin, \
    "未开 PIN 仍走原生 Screensaver.show，休眠时会整屏刷白"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path("xread/menus/pinlock.lua", root)],
                   capture_output=True, text=True)
assert p.returncode == 0, "语法错误 pinlock.lua: %s" % p.stderr
print("087_saver_white_flash_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.7 屏保去白闪静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/saver_white_flash_unit_test.lua" "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "屏保去白闪纯 Lua 单测未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/pinlock_unit_test.lua" "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "PIN 锁屏纯 Lua 单测未通过"

case_finish