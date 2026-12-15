#!/bin/bash
# TC-186 开书云同步异步化（0.7.19）
# 背景：fetchCloudChapterIndex 原来在主线程同步 getBookshelf（4s 超时），后端慢一点
#       就白占 UI 线程。现改为子进程拉书架 + 主线程最多等 1.5s（期间定时器照常跑）。
# 验收：openBook 立刻返回；云端更靠后的章节仍接管（start=2）；等待期间主线程定时器已触发。
CASE_ID="186_cloud_progress_async"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-186 开书云同步异步化"

emu_start "home" "cloud_progress_async"
emu_wait_mark "flow=cloud_progress_async start=" 90
emu_settle 1
assert_no_fatal

line=$(grep -h 'cloud_progress_async call_dt=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
python3 - "$line" <<'PY'
import re, sys
m = re.search(r'call_dt=([0-9.]+)', sys.argv[1])
if not m or float(m.group(1)) > 0.4:
    print('FAIL: openBook 调用阻塞了主线程: ' + sys.argv[1])
    sys.exit(1)
PY
[ $? -eq 0 ] || fail "openBook 调用阻塞"

line=$(grep -h 'flow=cloud_progress_async start=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *start=2*) : ;;
  *) fail "云端进度没有接管起读章（$line）" ;;
esac
case "$line" in
  *dur=1*) : ;;
  *) fail "书架进度未回写（$line）" ;;
esac
case "$line" in
  *ticked=true*) : ;;
  *) fail "等待云端进度期间主线程被阻塞（定时器未触发，$line）" ;;
esac
case "$line" in
  *done=true*) : ;;
  *) fail "云同步异步流程未完成（$line）" ;;
esac

case_finish
emu_stop
