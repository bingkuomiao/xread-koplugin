#!/bin/bash
# TC-52 测试连接地址显示（0.6.210 补丁）
# 断言：testConnection 走到地址缩写与网络回执，不再因 display_address 为 nil 崩溃。
CASE_ID="52_test_connection_address"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-52 测试连接地址显示"

# 0.7.7：测试管理页的「测试」按钮回调也用 display_address，此前它漏从 env 取，
# 点一下就 attempt to call global 'display_address' (a nil value) 把插件崩掉。
# 静态锁住：test.lua 必须从 env 取 display_address，且不再裸用全局。
cd "$PLUGIN_SRC" || fail "无法进入 $PLUGIN_SRC"
test_lua="$(xread_src menus/test)"
grep -q 'env.display_address' "$test_lua" || fail "test.lua 未从 env 取 display_address（测试按钮会崩）"
grep -q 'local XRead, now_ms, display_address' "$test_lua" || fail "test.lua 未把 display_address 收进局部变量"
cd - >/dev/null || true

emu_start "home" "test_conn"
emu_wait_mark "flow=test_conn done" 180
emu_settle 3
assert_no_fatal
grep -q 'flow=test_conn done' "$EMU_LOG" || fail "测试连接 flow 未跑完"

case_finish
emu_stop
