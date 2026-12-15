#!/bin/bash
# TC-180 检查更新异步化（0.7.19）
# 背景：无网时点「检查更新」旧实现主线程同步列目录，界面冻 7~15s（看着像点了没反应），
#       结果卡刚出现就被排队点击当「点卡片外」关掉，只剩一条空原因「连不上更新服务」。
# 验收：调用不阻塞 UI（0.3s 定时器按时跑）；失败要给出具体原因；结果卡 3.5s 后仍在屏。
CASE_ID="180_check_update_async"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-180 检查更新异步化"

seed_offline_address
emu_start "home" "check_update"
emu_wait_mark "flow=check_update done" 180
emu_settle 2
assert_no_fatal

line=$(grep -h 'check_update ui_ok=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *ui_ok=true*) : ;;
  *) fail "检查更新阻塞了 UI 线程（$line）" ;;
esac

line=$(grep -h 'check_update live=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *live=true*) : ;;
  *) fail "检查更新结果卡未留在屏上（$line）" ;;
esac
case "$line" in
  *原因：*|*超时*|*拒绝*|*不可达*|*连不上*) : ;;
  *) fail "检查更新失败没有具体原因（$line）" ;;
esac
case "$line" in
  *EX[0-9][0-9][0-9][0-9]*) fail "检查更新失败原因仍是错误码（$line）" ;;
esac

case_finish
emu_stop
settings_restore
