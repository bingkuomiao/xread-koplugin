#!/bin/bash
# TC-39 清除诊断日志（0.6.205）
CASE_ID="39_clear_log"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-39 清除诊断日志"

# 先确保有日志：写一行再清
mkdir -p /root/.config/koreader/xread/diag /root/.config/koreader/xread-diag
for d in /root/.config/koreader/xread/diag /root/.config/koreader/xread-diag; do
    printf '[%s] === tc39 seed\n' "$(date '+%m-%d %H:%M:%S')" >> "$d/xread_debug.log" 2>/dev/null || true
done

emu_start "home" "clear_log"
emu_wait_mark "flow=clear_log done" 240
emu_settle 3
assert_no_fatal

line=$(grep -h 'clear_log before=' "$RUN_DIR/39_clear_log.emu.log" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *verdict=PASS*) : ;;
  *) fail "清除后日志仍存在（$line）" ;;
esac
case "$line" in
  *still_exists=false*) : ;;
  *) fail "清除后文件未删除" ;;
esac

case_finish
emu_stop
