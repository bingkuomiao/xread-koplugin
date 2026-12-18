#!/bin/bash
# TC-57 默认正文字号 18（0.6.210）
# 断言：没有 font_size 设置项时，fontSizePref 返回 25（0.7.65 起默认字号 25）。
CASE_ID="57_font_default_18"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-57 默认正文字号"

emu_start "home" "font_default_unit"
emu_wait_mark "flow=font_default_unit done" 60
emu_settle 2
assert_no_fatal

line=$(grep -m1 'font_default ok=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 font_default 标记"
log "  $line"
echo "$line" | grep -q 'font_default ok=true value=25' || fail "默认字号不是 25"

case_finish
emu_stop
