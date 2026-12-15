#!/bin/bash
# TC-187 小说在读章的上一章无条件自动加载（0.7.19 缓存融合补齐）
# 背景：小说 _precachePrevChapter 走 _scheduleNetJob(2.5)，该调度器为同步网络任务
#       设计，_uiHasOverlay() 在阅读器里恒真 → 每 1.5s 让路到 60s 上限，届时用户已
#       切书（真机诊断包：14:02:37 schedule target=17 → 14:03:40 left_book）。
#       漫画开话即把 start_index-1 并入预取队列，所以漫画正常。
# 验收：夹具让 overlay 恒真，当前章已缓存、上一章未缓存；10s 内上一章必须落盘；
#       落盘后再次触发应「已缓存直接跳过」；日志里有 delegate 且有 skip reason=cached。
CASE_ID="187_prev_chapter_autoload"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-187 小说上一章自动加载（与漫画融合方案对齐）"

emu_start "home" "prev_chapter_autoload"
emu_wait_mark "flow=prev_chapter_autoload" 90
emu_settle 1
assert_no_fatal

line=$(grep -h 'flow=prev_chapter_autoload ' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *cached=true*) : ;;
  *) fail "在读章的上一章没有自动加载（$line）" ;;
esac
case "$line" in
  *done=true*) : ;;
  *) fail "异步预取流程未完成（$line）" ;;
esac
python3 - "$line" <<'PY'
import re, sys
m = re.search(r'dt=([0-9.]+)', sys.argv[1])
if not m or float(m.group(1)) > 8:
    print('FAIL: 上一章落盘太慢（旧调度器让路回归）: ' + sys.argv[1])
    sys.exit(1)
PY
[ $? -eq 0 ] || fail "上一章落盘耗时超标（疑似又走了让路调度器）"

# 本次模拟器日志里应同时有「入队 delegate」与「已缓存跳过」
# （Plog 经 host:_logWrite 同时回显到 stdout，emu.log 天然只含本次运行）
python3 - "$EMU_LOG" <<'PY'
import sys
try:
    seg = open(sys.argv[1], encoding='utf-8', errors='replace').read()
except OSError:
    seg = ''
if 'delegate index=2 target=1' not in seg:
    print('FAIL: 没有入队上一章的 delegate 日志')
    sys.exit(1)
if 'skip index=1 reason=cached' not in seg:
    print('FAIL: 已缓存的上一章没有被跳过（重复入队）')
    sys.exit(1)
print('delegate=1 cached_skip=1 log_bytes=%d' % len(seg))
PY
[ $? -eq 0 ] || fail "预取日志契约未通过"

case_finish
emu_stop
