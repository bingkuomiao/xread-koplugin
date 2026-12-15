#!/bin/bash
# TC-181 测试管理「测试」按钮结论必须具体（0.7.19）
# 背景：无网时点「测试」只显示「连接失败：EX0004」（探活子进程把 E 号写进结果文件）。
# 验收：状态行给出中文原因（连接被拒绝/连接超时…），且不出现 E 码。
CASE_ID="181_test_conn_reason"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-181 测试按钮具体原因"

seed_offline_address
emu_start "home" "test_conn_panel"
emu_wait_mark "flow=test_conn_panel done" 180
emu_settle 2
assert_no_fatal

line=$(grep -h 'test_conn_panel status=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *连接失败*) : ;;
  *) fail "测试按钮未给出失败结论（$line）" ;;
esac
case "$line" in
  *被拒绝*|*超时*|*不可达*|*解析*|*无响应*|*未设置*|*EX*) : ;;
  *) fail "测试结论不是具体原因（$line）" ;;
esac
case "$line" in
  *EX[0-9][0-9][0-9][0-9]*) fail "测试结论仍是错误码（$line）" ;;
esac

case_finish
emu_stop
settings_restore
