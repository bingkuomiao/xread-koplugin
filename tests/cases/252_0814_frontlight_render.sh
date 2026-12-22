#!/bin/bash
# TC-252 0.8.18：模拟有前光机型，正文阅读工具栏渲染前光按钮并点击关闭前光
CASE_ID="252_0814_frontlight_render"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-252 0.8.18 正文工具栏前光按钮运行时验证"

emu_start "open" "panel_frontlight"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=panel_frontlight done" 60
emu_settle 10
emu_shot
assert_shot 20000
assert_log_contains '\[XRead\]\[ReaderToolbar\].*build' '工具栏已构建'

# 最后一行五等分：前光在第 2 列（x≈332），点击后应关闭前光并打印 on=false。
emu_tap 332 550
sleep 3
grep -q 'toolbar_frontlight on=false' "$EMU_LOG" || fail "点击前光按钮未触发关闭前光"
assert_no_fatal

case_finish
emu_stop