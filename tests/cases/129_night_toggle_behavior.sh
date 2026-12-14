#!/bin/bash
# TC-129 0.6.256：夜间模式 7 方法下沉到 xread/reader/reader_night.lua 后，阅读器内「正文夜晚 → 首页夜晚」连续切换仍可用
# 依赖 dev/autotest_flows.lua 的 night_seq 分支（只在阅读器通道分发，因此必须 emu_start "open"）
# 备注：open 模式下 import 抓屏偶发 0B，本用例不依赖截图，只认标记与无致命错误。
CASE_ID="129_night_toggle_behavior"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-129 夜间模式下沉后行为"

emu_start "open" "night_seq"
emu_wait_mark "flow=night_seq book start" 180
emu_wait_mark "flow=night_seq book done" 60
emu_wait_mark "flow=night_seq home1 done" 90
emu_wait_mark "flow=night_seq home2 done" 90
emu_settle 4
assert_no_fatal

if grep -q 'not a function\|attempt to call a nil value' "$EMU_LOG"; then
    fail "夜间调用点到未定义的函数（下沉后的接收者/导出名不一致）"
fi

case_finish
