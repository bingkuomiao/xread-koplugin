#!/bin/bash
# TC-198 无前光设备插件管理亮度区域展示（0.7.29）
# 普通桌面模拟器无前光：插件管理页仍显示「亮度调节」禁用态与不支持提示，不报错。
CASE_ID="198_brightness_unsupported_ui"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-198 无前光亮度调节区域展示"

force_day_mode
mkdir -p "$RUN_DIR"
SHOT="$RUN_DIR/198_boot.png"
EMU_LOG="$RUN_DIR/198_boot.emu.log"

emu_start "home" "boot_manage"
if emu_wait_mark "flow=boot_manage done" 180; then
    emu_settle 5
    emu_shot
    assert_shot 20000 || fail "插件管理面板截图无效"
    assert_no_fatal || fail "无前光插件管理面板出现致命错误"
    line=$(grep -m1 'boot_manage_light_state supported=0' "$EMU_LOG" 2>/dev/null)
    [ -n "$line" ] || fail "无前光设备未进入亮度调节禁用态分支"
    log "  $line"
fi
emu_stop

case_finish