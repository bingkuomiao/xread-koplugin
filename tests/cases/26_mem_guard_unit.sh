#!/bin/bash
# TC-26 内存水位线触发/不触发（0.6.198）
# 背景：水位线默认 soft=180MB / hard=260MB，模拟器上永远不会触发，等于这段代码零覆盖。
#       这里用 memGuard(tag, soft, hard) 的验收专用入参把阈值压到 MB 级：
#       停 GC 造 40MB 不受引用垃圾 → 调 memGuard(1, 2) 必须 acted=true 且堆明显回落；
#       再调 memGuard(100000, 100001) 必须 acted=false（高阈值不动作）。
# 步骤：首页 mode=home + flow=mem_guard_unit
# 断言：acted_low=true acted_high=false drop_mb>=10 verdict=PASS
CASE_ID="26_mem_guard_unit"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-26 内存水位线"

emu_start "home" "mem_guard_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "mem_guard_unit" 120
emu_settle 3
assert_no_fatal

line=$(grep -m1 'mem_guard_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 mem_guard_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'acted_low=true'  || fail "越过 soft 阈值时没有执行回收（acted_low 不是 true）"
    echo "$line" | grep -q 'quiet_high=true' || fail "高阈值下仍然动作了（水位线没有短路）"
    echo "$line" | grep -q 'verdict=PASS'    || fail "插件自判不是 PASS"
    drop=$(echo "$line" | sed -n 's/.*drop_mb=\([0-9.]*\).*/\1/p')
    [ -n "$drop" ] || fail "缺少 drop_mb 字段"
    awk -v a="$drop" 'BEGIN{ if (a+0 < 10) exit 1 }' \
        || fail "回收后堆只降了 ${drop}MB（期望 ≥10MB，说明 collect 没真正执行）"
fi

# 水位线日志本身也要能对上（mem_guard 只在越过阈值时写）
if grep -q 'tag=unit_low' "$EMU_LOG" 2>/dev/null; then
    log "  mem_guard 日志存在"
else
    fail "没有 mem_guard 日志（回收动作没有走统一打点）"
fi

case_finish
emu_stop
