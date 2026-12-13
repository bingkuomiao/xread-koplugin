#!/bin/bash
# TC-40 stable / beta 双通道裁决（0.6.207）
# 断言：无后缀=stable；-beta/-rc/-alpha/-test/-dev=beta；
#       stable 通道拒绝 beta 包；beta 通道同时接受正式版；
#       updater.defaultChannel 能改变 new{} 的默认通道（设置同步路径）。
CASE_ID="40_channel_unit"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-40 stable/beta 双通道"

emu_start "home" "channel_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "channel_unit" 150
emu_settle 3
assert_no_fatal

line=$(grep -m1 'channel_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 channel_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'stable=stable'   || fail "正式版没归到 stable"
    echo "$line" | grep -q 'beta=beta'       || fail "beta 包没归到 beta"
    echo "$line" | grep -q 'st_rej=true'     || fail "stable 通道没有拒绝 beta 包"
    echo "$line" | grep -q 'st_ok=true'      || fail "stable 通道拒绝了正式版"
    echo "$line" | grep -q 'be_ok=true'      || fail "beta 通道拒绝了 beta 包"
    echo "$line" | grep -q 'be_stable=true'  || fail "beta 通道拒绝了正式版（应允许回正式版）"
    echo "$line" | grep -q 'same_beta=true'   || fail "同版本 beta 没识别为可升级"
    echo "$line" | grep -q 'beta_up=true'    || fail "beta 通道没接受同版本 beta"
    echo "$line" | grep -q 'stable_no=true'  || fail "stable 通道接受了 beta 包"
    echo "$line" | grep -q 'pick=0.6.208-beta1' || fail "同版本挑包没有优先 beta"
    echo "$line" | grep -q 'removed=2'      || fail "beta 遗留目录清理数量不对"
    echo "$line" | grep -q 'beta_gone=true' || fail "beta 遗留目录没删干净"
    echo "$line" | grep -q 'stable_kept=true' || fail "清理误删了正式版文件"
    echo "$line" | grep -q 'default=beta'    || fail "defaultChannel 没有生效"
    echo "$line" | grep -q 'verdict=PASS'    || fail "插件自判不是 PASS"
fi

case_finish
emu_stop
