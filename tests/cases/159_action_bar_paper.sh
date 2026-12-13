#!/bin/bash
# TC-159 首页按钮排白底（0.6.291 灰带修复）
# 步骤：开书态跑 actions_probe flow，把按钮排画到灰底离屏图并读点位
# 预期：四角/中线底色均为纸白（255），不是页面灰（COLOR_GRAY_D）
CASE_ID="159_action_bar_paper"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-159 首页按钮排白底"

export XREAD_AUTOTEST_BOOK="${TC02_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "actions_probe"
emu_wait_mark "flow=actions_probe done" 180
emu_settle 4

line=$(grep -o 'actions_probe bg=[0-9,-]* mid=[0-9-]*' "$EMU_LOG" | tail -1)
if [ -z "$line" ]; then fail "未见 actions_probe 输出（按钮排没渲染）"; fi
log "  $line"
bg=$(echo "$line" | sed 's/.*bg=//; s/ mid=.*//')
IFS=',' read -r a b c d <<< "$bg"
for v in "$a" "$b" "$c" "$d"; do
    if [ "$v" != "255" ]; then
        fail "按钮排底色不是纸白：点位值 $a,$b,$c,$d（应为 255）"
    fi
done
assert_no_fatal

case_finish
emu_stop
