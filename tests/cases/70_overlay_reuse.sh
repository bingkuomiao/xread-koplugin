#!/bin/bash
# TC-70 卡片关闭后复用重开（0.6.210 回归）
# 背景：Overlay.close 会置 _closed=true；同一 Card 复用重开若不复位，按钮/✕ 会失效。
# 断言：重开后 _closed=false，再次 close 能真正下屏。
CASE_ID="70_overlay_reuse"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-70 卡片关闭后复用重开"

emu_start "home" "overlay_reuse_unit"
emu_wait_mark "flow=overlay_reuse_unit done" 60
emu_settle 2
assert_no_fatal

grep -q 'overlay_reuse_show=true' "$EMU_LOG" || fail "卡片首次显示失败"
grep -q 'overlay_reuse_closed=true' "$EMU_LOG" || fail "卡片首次关闭失败"
grep -q 'overlay_reuse_reopen=true closed_flag=false' "$EMU_LOG" || fail "复用重开后 _closed 没有复位"
grep -q 'overlay_reuse_reclose=true' "$EMU_LOG" || fail "复用后的卡片再次 close 仍在屏"

case_finish
emu_stop
