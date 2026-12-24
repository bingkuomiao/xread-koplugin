#!/bin/bash
# TC-304 测试管理新增「系统重启退出」行（重启 / 退出）
CASE_ID="304_0866_test_manage_power"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-304 测试管理系统重启退出行"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
from xread_contract import read_text
root = Path(sys.argv[1])
t = read_text("menus/test", root)
assert 'local restart_btn = SegButton:new{ text = _("重启")' in t, "缺少重启按钮"
assert 'local exit_btn = SegButton:new{ text = _("退出")' in t, "缺少退出按钮"
assert 'ctlRow(_("系统重启退出"), power_group)' in t, "缺少系统重启退出控制行"
assert 'rowLine(), diag_row, rowLine(), power_row' in t, "新增行未加入卡片"
assert 'UIManager:restartKOReader()' in t, "重启按钮未调用 restartKOReader"
assert 'UIManager:quit()' in t, "退出按钮未调用 quit"
assert 'restart_btn = restart_btn, exit_btn = exit_btn' in t, "验收未暴露重启/退出按钮"
print("test_manage_power_static=PASS")
PY
[ "$?" -eq 0 ] || fail "测试管理重启退出静态契约未通过"

if [ "${XREAD_STATIC_ONLY:-0}" != "1" ]; then
    emu_start "home" "test_manage_power"
    emu_wait_mark "flow=test_manage_power done" 240
    emu_settle 3
    assert_no_fatal
    line=$(grep -h 'tm_power ' "$EMU_LOG_DIR/304_0866_test_manage_power.emu.log" 2>/dev/null | tail -1)
    log "  $line"
    echo "$line" | grep -q 'has_ui=true r=1 q=1' || fail "重启/退出回调计数不符（$line）"
    emu_stop
fi

case_finish
