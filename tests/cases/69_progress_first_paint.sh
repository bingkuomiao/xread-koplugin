#!/bin/bash
# TC-69 进度卡首帧强制上屏（0.6.210 回归）
# 背景：ProgressToast.update 只 setText 标脏；随后进入阻塞请求时，屏幕会停在 0。
# 断言：show 后第一次 update 自动 forceRePaint，文字真的变成 1，且卡片可正常关闭。
CASE_ID="69_progress_first_paint"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-69 进度卡首帧强制上屏"

emu_start "home" "progress_first_paint_unit"
emu_wait_mark "flow=progress_first_paint_unit done" 60
emu_settle 2
assert_no_fatal

grep -q 'progress_first_show=true' "$EMU_LOG" || fail "进度卡没有显示"
grep -q 'progress_force=1' "$EMU_LOG" || fail "首帧没有触发强制重绘"
grep -q 'progress_first_text=正在缓存到服务器：已处理 1 章' "$EMU_LOG" || fail "进度文字没有更新到 1 章"
grep -q 'progress_first_closed=true' "$EMU_LOG" || fail "进度卡关闭后仍在屏"

case_finish
emu_stop
