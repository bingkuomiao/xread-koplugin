#!/bin/bash
# TC-203 0.7.55 静默排序父子进程通知链路
# 背景：开章路径在子进程里把书架置顶并写 order_dirty，notify 回调也只在子进程触发，
#       父进程回到首页/关书时位置已在首位，不再 notify，导致静默排序一直不调度。
# 断言：updateShelfProgress 在已脏但未移动时也通知；开章子进程完成后父进程主动通知；
#       静默排序有日志与有限等待，不会无限期推迟。
CASE_ID="203_silent_order_unit"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-203 静默排序父子进程通知链路"

emu_start "home" "silent_order_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=silent_order_unit" 90
emu_settle 2
assert_no_fatal

line=$(grep -m1 'flow=silent_order_unit done' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 silent_order_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'hits1=1' || fail "首次置顶未通知"
    echo "$line" | grep -q 'hits2=2' || fail "已脏但未移动（父进程关书/开章收尾场景）未通知调度"
    echo "$line" | grep -q 'hits3=2' || fail "干净且未移动时误通知"
    echo "$line" | grep -q 'dirty1=true' || fail "置顶后未标脏"
    echo "$line" | grep -q 'dirty2=true' || fail "子进程已写脏状态被父进程改写丢失"
    echo "$line" | grep -q 'clean=true' || fail "清除脏标记失败"
    echo "$line" | grep -q 'top=u:c' || fail "本地置顶顺序不对"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

grep -q 'guard(function() if meta_cache:orderDirty() then meta_cache:notifyOrderDirty() end end)' "$PLUGIN_SRC/xread/session/open_chapter.lua"     || fail "开章子进程完成后父进程未通知静默排序"
grep -q 'local was_dirty = d.order_dirty == true' "$PLUGIN_SRC/xread/cache/meta_cache.lua"     || fail "meta_cache 未识别已脏状态"
grep -q 'moved or was_dirty' "$PLUGIN_SRC/xread/cache/meta_cache.lua"     || fail "updateShelfProgress 未在已脏未移动时通知"
grep -q 'xread silent_order start' "$PLUGIN_SRC/xread/feature/feature_home.lua"     || fail "静默排序缺少诊断日志"
grep -q 'xread silent_order schedule' "$PLUGIN_SRC/xread/feature/feature_home.lua"     || fail "静默排序调度缺少诊断日志"
grep -q 'max_wait = 30' "$PLUGIN_SRC/xread/feature/feature_home.lua"     || fail "静默排序空闲等待上限仍为 600s，会无限期滞后"

case_finish
emu_stop
