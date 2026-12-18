#!/bin/bash
# TC-140 本地书架底部 ‹ › 环形回首页（0.6.272 新增）
# 背景：本地书架 1/1 时两个箭头是灰的、点了没反应——feature_quick_actions 里的
#      MiuiShelf.show 没传 on_swipe_back，full_shelf_view 判定「没有下一页」。
# 0.6.276 现场口径修正：单页书架左键回首页（on_swipe_back 1 次），
# 末页右键按用户拍板「无法翻页」静默，不再打 on_swipe_back（原 backs=2 已废）。
CASE_ID="140_local_shelf_footer_cycle"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-140 本地书架底部箭头环形回首页"

force_day_mode
emu_start "open" "shelf_footer_cycle"
emu_wait_mark "flow=shelf_footer_cycle" 260
emu_settle 2
assert_no_fatal

line=$(grep -o 'shelf_footer prev=[^ ]* next=[^ ]* backs=[0-9]* pages=[0-9]* footer_prev=[^ ]*' "$EMU_LOG" | tail -1)
log "  $line"

if [ -z "$line" ]; then
    fail "没有收到 shelf_footer 标记（flow 没跑起来）"
fi
case "$line" in
    *"prev=true"*) ;;
    *) fail "左箭头 _prev() 没有走到回首页" ;;
esac
case "$line" in
    *"next=true"*) ;;
    *) fail "右箭头 _next() 没有走到回首页" ;;
esac
case "$line" in
    *"backs=1"*) ;;
    *) fail "on_swipe_back 未被打到 1 次（0.6.276：仅第 1 页左键回首页；实际：$line）" ;;
esac
case "$line" in
    *"footer_prev=true"*) ;;
    *) fail "0.7.70：第 1 页左箭头按钮仍被禁用（没有回调）：$line" ;;
esac

case_finish
emu_stop
