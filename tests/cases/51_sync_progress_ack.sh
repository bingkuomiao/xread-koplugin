#!/bin/bash
# TC-51 同步进度卡（0.6.210 补丁）
# 断言：同步进度卡底部有「知道了」(ack=true)，同步结束后卡片自动关闭（sync_progress_closed=1）。
CASE_ID="51_sync_progress_ack"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-51 同步进度卡知道了/自动关闭"

emu_start "home" "home_sync"
emu_wait_mark "flow=home_sync done" 240
emu_wait_mark "sync_progress_closed=1" 120
emu_settle 3
assert_no_fatal

grep -q 'progress_card buttons=false ack=true' "$EMU_LOG" \
    || fail "同步进度卡未生成「知道了」按钮区（ack=true 缺失）"
grep -q 'sync_progress_closed=1' "$EMU_LOG" \
    || fail "同步结束后进度卡没有自动关闭"
grep -q 'flow=home_sync done' "$EMU_LOG" \
    || fail "同步 flow 未跑完"
grep -q 'progress_update text=正在同步 1/' "$EMU_LOG" \
    || fail "进度卡没有从 0 刷到 1（首本开始前未更新）"
grep -q 'progress_force=1' "$EMU_LOG" \
    || fail "同步进度更新没有强制上屏，可能被阻塞请求挡住"

case_finish
emu_stop
