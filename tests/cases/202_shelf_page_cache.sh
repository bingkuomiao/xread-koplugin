#!/bin/bash
# TC-202 书架翻页页缓存（0.7.54）
CASE_ID="202_shelf_page_cache"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-202 书架翻页页缓存"

force_day_mode
emu_start "home" "shelf_page_cache_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=shelf_page_cache_unit done" 90
emu_settle 3
assert_no_fatal

line=$(grep -m1 'flow=shelf_page_cache_unit done' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 shelf_page_cache_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'hit1=false' || fail "首次翻到第 2 页不应命中缓存"
    echo "$line" | grep -q 'hit2=true'  || fail "翻回第 1 页应命中缓存"
    echo "$line" | grep -q 'hit3=true'  || fail "再翻到第 2 页应命中缓存"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
emu_stop