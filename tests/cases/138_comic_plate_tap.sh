#!/bin/bash
# TC-138 漫画加载牌点击呼出工具栏（0.6.271 新增）
# 背景：漫画跨话要下包时整屏换「正在加载 第N话」白牌，但牌上没有手势，
#      点屏幕中间什么都不会发生（真机上这十几秒既回不了书架也开不了设置）。
# 判据：牌上点一下，能收到 on_tap（用例里挂的回调会打一条 mark）。
CASE_ID="138_comic_plate_tap"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-138 加载牌点击呼出工具栏"

force_day_mode
emu_start "open" "comic_plate_tap"
emu_wait_mark "flow=comic_plate_tap shown" 200
emu_settle 2
assert_no_fatal

# 屏幕正中：加载牌的标题就在正中间
emu_tap 536 724

got=""
for i in $(seq 1 20); do
    if grep -q 'comic_plate tap hit' "$EMU_LOG" 2>/dev/null; then got=1; break; fi
    sleep 0.5
done

if [ -n "$got" ]; then
    log "  加载牌点击已转发（on_tap hit）"
else
    fail "点屏幕中间没有命中加载牌的 Tap（菜单栏呼不出来）"
fi

case_finish
emu_stop
