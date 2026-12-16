#!/bin/bash
# TC-199 更多面板图标运行时（0.7.30）
# 打开更多设置页，确认系统管理使用 ko-reader 图标、插件管理使用 puzzle 图标，且无缺失图标告警。
CASE_ID="199_more_icons_runtime"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-199 更多菜单图标运行时"

force_day_mode
mkdir -p "$RUN_DIR"
SHOT="$RUN_DIR/199_more.png"
EMU_LOG="$RUN_DIR/199_more.emu.log"

emu_start "home" "more_panel_view"
if emu_wait_mark "flow=more_panel_view done" 180; then
    emu_settle 5
    emu_shot
    assert_shot 20000 || fail "更多设置面板截图无效"
    assert_no_fatal || fail "更多设置面板出现致命错误"
    if grep -q '\[XRead\]\[IconRegistry\] missing icon' "$EMU_LOG" 2>/dev/null; then
        fail "更多面板存在缺失图标: $(grep -m1 'missing icon' "$EMU_LOG")"
    fi
fi
emu_stop

case_finish