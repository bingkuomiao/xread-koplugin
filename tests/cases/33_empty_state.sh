#!/bin/bash
# TC-33 搜索空态页 + 按钮三态（0.6.201）
# 背景：搜索无结果原来只弹一句 toast，一闪而过；页码到头（callback=nil）
#       的「‹ / ›」看起来仍然可点。本用例验：
#   1. 空态页能正常构建并显示（标题/提示/32px 图标），日志有 empty_state kind=search
#   2. 按钮三态：callback=nil → disabled；有回调 → normal；显式 loading → loading
# 步骤：首页 mode=home + flow=empty_state_search，4s 后建空态并截图
# 断言：buttons=true、无致命错误、截图非空
CASE_ID="33_empty_state"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-33 搜索空态与按钮三态"

emu_start "home" "empty_state_search"
emu_wait_mark "mode=home done" 180
emu_wait_mark "empty_state kind=search" 90
emu_settle 2
emu_shot
assert_no_fatal

line=$(grep -m1 'empty_state kind=search' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 empty_state 标记"
else
    log "  $line"
    echo "$line" | grep -q 'kind=search' || fail "空态类型不是 search"
    echo "$line" | grep -q 'buttons=true' || fail "按钮三态判定失败（disabled/normal/loading 未按预期）"
fi

if [ ! -s "$SHOT" ]; then
    fail "截图为空"
else
    size=$(stat -c%s "$SHOT" 2>/dev/null || echo 0)
    log "  截图 ${size} B"
    [ "$size" -gt 10000 ] || fail "截图过小，空态页可能没画出来（${size} B）"
fi

case_finish
emu_stop
