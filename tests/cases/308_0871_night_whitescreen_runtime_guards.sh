#!/bin/bash
# TC-308 0.8.71：夜间白屏回归修复 + 两个运行时未定义引用回归
# ① PW3 非 REAGL 夜间 flashpartial/full 会闪白：夜间面板/目录/首页稳态改回非闪 [partial]；
# ② autosleep 的 runtime.shared 别名必须走 session.open_path；
# ③ reading_ops 刷新按钮必须用已 require 的 WallClock.next_tick。
CASE_ID="308_0871_night_whitescreen_runtime_guards"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-308 夜间白屏与运行时未定义引用回归守卫"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])

rp = C.read_text("uikit/repaint", plugin)
assert 'and forced or "[partial]"' in rp, "night_panel_mode 未回退到非闪 [partial]"
assert "if changed then return M.full_mode() end; return M.transition_mode()" in rp, "home_transition_mode 夜间稳态仍强制 full"
assert "flashpartial = 5" in rp, "flashpartial 优先级登记不应删除（KOReader 原生可能请求）"

sleep_lua = C.read_text("menus/autosleep", plugin)
assert "shared.open_path" not in sleep_lua, "autosleep 仍读取未注册 SHARED 字段 shared.open_path"
assert "shared.session.open_path" in sleep_lua, "autosleep 未改为 shared.session.open_path"

ops = C.read_text("quick/reading_ops", plugin)
assert "Timer.next_tick(" not in ops, "reading_ops 仍引用未定义的全局 Timer"
assert "WallClock.next_tick(" in ops, "reading_ops 未使用已 require 的 WallClock.next_tick"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("uikit/repaint", "menus/autosleep", "quick/reading_ops"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("0871_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.71 静态回归守卫未通过"

case_finish