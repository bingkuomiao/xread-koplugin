#!/bin/bash
# TC-20 边缘横滑「划一次即执行」（0.6.191）
# 背景：原来连划模式第一次横滑只弹「再划一次以确认」并吞掉动作，用户反馈打断操作。
# 步骤：开书 → flow=swipe_unit 直接调 onReaderSwipe("east")（右滑 = 开目录）
# 断言：ret=true、_swipe_confirm=nil（没有进入待确认状态）
CASE_ID="20_swipe_single"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-20 横滑一次即执行"

export XREAD_AUTOTEST_JUMP="${TC20_JUMP:-100}"
export XREAD_AUTOTEST_BOOK="${TC20_BOOK:-三国之蜀汉我做主}"

emu_start "open" "swipe_unit"
emu_wait_mark "mode=open done" 180
emu_wait_mark "swipe_unit ok=" 150
emu_settle 4
assert_no_fatal

line=$(grep -m1 'swipe_unit ok=' "$EMU_LOG" 2>/dev/null)
log "  $line"
[ -z "$line" ] && fail "没有 swipe_unit 标记"
echo "$line" | grep -q 'ret=true' || fail "一次横滑没有执行动作（ret 不是 true）"
echo "$line" | grep -q 'confirm=nil' || fail "仍进入待二次确认状态（界面又提示「再划一次」）"

# 不应再出现「等待二次确认」的日志
if grep -q 'swipe_confirm.*ok=0' "$EMU_LOG"; then
    fail "日志出现 swipe_confirm ok=0（连划确认分支仍在走）"
fi

case_finish
emu_stop
