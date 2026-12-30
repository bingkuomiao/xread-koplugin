#!/bin/bash
# TC-304 测试管理「系统设备管理」行（休眠 / 重启 / 退出）与设备/日志两分区
CASE_ID="304_0866_test_manage_power"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-304 测试管理系统设备管理与两分区"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
from xread_contract import read_text
root = Path(sys.argv[1])
t = read_text("menus/test", root)
assert 'local sleep_btn = SegButton:new{ text = _("休眠")' in t, "缺少休眠按钮"
assert 'local restart_btn = SegButton:new{ text = _("重启")' in t, "缺少重启按钮"
assert 'local exit_btn = SegButton:new{ text = _("退出")' in t, "缺少退出按钮"
assert 'ctlRow(_("系统设备管理"), power_group)' in t, "缺少系统设备管理控制行"
assert 'HorizontalGroup:new{ align = "center", sleep_btn,' in t, "休眠按钮未排在重启前"
assert 'math.floor((ctl_w - seg_gap * 2) / 3)' in t, "三个设备按钮未按日志级别三段式等宽"
assert 'UIManager:suspend()' in t, "休眠按钮未调用 UIManager:suspend"
assert 'UIManager:restartKOReader()' in t, "重启按钮未调用 restartKOReader"
assert 'UIManager:broadcastEvent(Event:new("Exit"))' in t, "退出按钮未走原生 Exit 事件链"
assert 'local Event = require("ui/event")' in t, "退出按钮缺少 Event 依赖"
assert 'sleep_btn = sleep_btn, restart_btn = restart_btn, exit_btn = exit_btn' in t, "验收未暴露休眠/重启/退出按钮"
assert 'groupTitle(_("设备"))' in t and 'groupTitle(_("日志"))' in t, "测试管理未分成设备/日志两区"
assert 'local device_card = card{ wall_row, open_row, power_row }' in t and 'card{ test_row, level_row, diag_row }' in t, "两分区行归属错误"
assert 'MB.card' in t and 'faces = { group = face_seg, row = face_row }' in t, "两分区未复用缓存管理卡片/分区标题样式"
assert '系统重启退出' not in t, "仍残留旧标题系统重启退出"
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
    echo "$line" | grep -q 'has_ui=true s=1 r=1 e=1 q=0' || fail "休眠/重启/退出回调计数不符（$line）"
    emu_stop
fi

case_finish
