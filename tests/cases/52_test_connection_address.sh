#!/bin/bash
# TC-52 测试连接地址显示（0.6.210 补丁）
# 断言：testConnection 走到地址缩写与网络回执，不再因 display_address 为 nil 崩溃。
CASE_ID="52_test_connection_address"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-52 测试连接地址显示"

emu_start "home" "test_conn"
emu_wait_mark "flow=test_conn done" 180
emu_settle 3
assert_no_fatal
grep -q 'flow=test_conn done' "$EMU_LOG" || fail "测试连接 flow 未跑完"

case_finish
emu_stop
