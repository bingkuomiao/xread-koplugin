#!/bin/bash
# TC-197 插件管理页亮度调节运行时（0.7.28）
# 模拟有前光 Kindle，打开「插件管理」页确认亮度区域可构建、绘制且无致命错误。
CASE_ID="197_boot_manage_brightness_runtime"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-197 插件管理亮度调节运行时"

force_day_mode
mkdir -p "$RUN_DIR"
SHOT="$RUN_DIR/197_light.png"
EMU_LOG="$RUN_DIR/197_light.emu.log"

emu_start "home" "boot_manage_light"
if emu_wait_mark "flow=boot_manage_light done" 180; then
    emu_settle 5
    emu_shot
    assert_shot 20000 || fail "亮度调节面板截图无效"
    assert_no_fatal || fail "亮度调节面板出现致命错误"
    line=$(grep -m1 'boot_manage_light_state supported=1 min=0 max=24 value=5' "$EMU_LOG" 2>/dev/null)
    [ -n "$line" ] || fail "未产生模拟前光状态标记（亮度调节未接入或未渲染）"
    log "  $line"
fi
emu_stop

case_finish