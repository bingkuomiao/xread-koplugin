#!/bin/bash
# TC-89 删除书籍后返回原书架分页（0.6.215）
# 背景：书架翻到第 2 页后长按删除一本书，重建书架却落回第 1 页。
#       旧实现只在 miui 内部维护 page，插件 _shelf_page 从不更新，
#       _refreshShelvesAfterRemove 用旧值重建，永远回到进入书架时的页。
# 断言：第 2 页删除后，插件保留页=2，原地刷新请求页=2，视图仍为同一视图且停在第 2 页。
CASE_ID="89_shelf_remove_keep_page"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-89 删除书籍后返回原书架分页"

emu_start "home" "shelf_remove_keep_page"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=shelf_remove_keep_page done" 90
emu_settle 4
emu_shot
assert_shot 20000
assert_no_fatal

line=$(grep -m1 'flow=shelf_remove_keep_page done' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 shelf_remove_keep_page 标记"
else
    log "  $line"
    echo "$line" | grep -q 'view_page=2' || fail "删除后书架视图不在第 2 页（期望 view_page=2）"
    echo "$line" | grep -q 'retained=2'  || fail "插件没有保留删除前的页码（期望 retained=2）"
    echo "$line" | grep -q 'refresh=2' || fail "删除原地刷新请求没有带原页码（期望 refresh=2）"
    echo "$line" | grep -q 'same_view=true' || fail "删除后书架被关闭重建（期望 same_view=true）"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
emu_stop
