#!/bin/bash
# TC-361 0.8.143 更多设置行/关于本机检查更新按压黑底白字立即上屏
CASE_ID="361_08143_row_press_force_repaint"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-361 行按压黑底白字立即上屏"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

more = read("menus/more")
for label in ("系统管理", "缓存管理", "维护管理", "插件管理", "关于本机"):
    assert f'_("{label}")' in more, f"更多设置缺少入口: {label}"

mp = read("panels/more_panel")
for token in (
    "if pressed and type(UIManager.forceRePaint) == \"function\" then",
    "Safe.safe(function() UIManager:forceRePaint() end)",
):
    assert token in mp, f"MoreRow 按压未立即强制重绘: {token}"

mb = read("panels/menu_builder")
for token in (
    "if pressed then",
    'local um = package.loaded["ui/uimanager"]',
    "Safe.safe(function() um:forceRePaint() end)",
):
    assert token in mb, f"ParamRow 按压未立即强制重绘: {token}"

ua = read("menus/update_about")
assert 'label = _("检查更新")' in ua, "关于本机缺少检查更新按钮"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("panels/more_panel", "panels/menu_builder"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08143_row_press_force_contract=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.143 行按压立即上屏静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/row_press_unit_test.lua" "$PLUGIN_SRC" \
    >"$RUN_DIR/361_row_press_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/361_row_press_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "行按压强制重绘单测未通过（见 361_row_press_unit.log）"
grep -q "ROW PRESS UNIT PASS" "$RUN_DIR/361_row_press_unit.log" || fail "单测未输出 ROW PRESS UNIT PASS"

case_finish