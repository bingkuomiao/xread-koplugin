#!/bin/bash
# TC-53 首页设置面板（0.6.210 补丁）
# 断言：打开设置面板不因 PAGE_MODES=nil 崩溃；若开启截图，产出两张面板图供人工核对留白。
CASE_ID="53_home_settings_panel"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-53 首页设置面板"

export XREAD_SHOT=1
export XREAD_SHOT_PATH="$RUN_DIR/53_settings.png"

emu_start "home" "settings"
emu_wait_mark "flow=settings done" 180
emu_settle 5
assert_no_fatal

grep -q 'flow=settings done' "$EMU_LOG" || fail "设置面板 flow 未跑完"

shots=$(ls "$RUN_DIR"/53_settings_*.png 2>/dev/null | wc -l)
log "  settings screenshots=$shots"
[ "$shots" -ge 1 ] || fail "没有生成设置面板截图"

case_finish
emu_stop
