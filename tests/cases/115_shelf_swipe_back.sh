#!/bin/bash
# TC-115 首页/书架环形翻页：滑动与左右按钮同序（0.6.229）
CASE_ID="115_shelf_swipe_back"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-115 首页书架环形翻页"

EMU_TIMEOUT=340 emu_start "home" "shelf_swipe_back_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=shelf_swipe_back_unit done" 120 || true
emu_settle 3
assert_no_fatal

line=$(grep -m1 'shelf_swipe_back_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 shelf_swipe_back_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'pages=' || fail "没有页数"
    echo "$line" | grep -q 'p1=1' || fail "第 1 页右滑后页码不应变化"
    echo "$line" | grep -q 'backs1=1' || fail "第 1 页右滑未触发回首页回调"
    echo "$line" | grep -q 'p2=2' || fail "左滑未进入第 2 页"
    echo "$line" | grep -q 'p3=1' || fail "第 2 页右滑未回到第 1 页"
    echo "$line" | grep -q 'p4=1' || fail "第 1 页再次右滑页码不应变化"
    echo "$line" | grep -q 'backs=2' || fail "回退次数不对"
    echo "$line" | grep -q 'pN=' || fail "没有末页测试"
    echo "$line" | grep -q 'backsN=2' || fail "末页继续向后滑不应再回首页（0.6.276 取消环回）"
    echo "$line" | grep -q 'backsPrev=3' || fail "第 1 页左箭头未回首页"
    echo "$line" | grep -q 'backsNext=3' || fail "末页右箭头不应再回首页（0.6.276 取消环回）"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
