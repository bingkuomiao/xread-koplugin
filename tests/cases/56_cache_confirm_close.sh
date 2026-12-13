#!/bin/bash
# TC-56 缓存确认框关闭（0.6.210 回归）
# 背景：旧包 Overlay.show 把新确认框自己 close 掉（_closed=true 仍在屏），
#       「缓存 / 忽略 / ✕」全部失效，用户只能强杀 KOReader。
# 断言：点左侧「忽略」关闭并回调 false；再弹一张点右侧「缓存」关闭。
CASE_ID="56_cache_confirm_close"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-56 缓存确认框关闭"

emu_start "home" "cache_confirm_close"
emu_wait_mark "flow=cache_confirm_close done" 90
emu_settle 3
assert_no_fatal

grep -q 'cache_confirm_show=true' "$EMU_LOG" || fail "缓存确认框没有显示"
grep -q 'cache_confirm_order=忽略|缓存' "$EMU_LOG" || fail "确认框按钮顺序不是「忽略在左、缓存在右」"
grep -q 'cache_confirm_cancel_closed=true' "$EMU_LOG" || fail "点「忽略」后确认框仍在屏"
grep -q 'cache_confirm_cancel_cb=false' "$EMU_LOG" || fail "点「忽略」没有回调 false"
grep -q 'cache_confirm_ok_closed=true' "$EMU_LOG" || fail "点「缓存」后确认框仍在屏"

case_finish
emu_stop
