#!/bin/bash
# TC-27 日志 schema 与 trace_id（0.6.197/0.6.198）
# 背景：0.6.197 引入了 traceStart + 四个节点（open.request / open.written / open.show / sync.submit），
#       但回归里没有一条断言，schema 被改坏（字段改名、trace 丢失、cost_ms 漏打）不会有人发现。
# 步骤：首页 mode=home + flow=trace_unit（纯内存，直接验 _traceLine 产出）
# 断言：id1==id2 不同（递增）、四个节点同一 trace id、op/book/chap/cost_ms 字段齐全、verdict=PASS
CASE_ID="27_trace_schema"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-27 日志 schema 与 trace_id"

emu_start "home" "trace_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "trace_unit" 90
emu_settle 3
assert_no_fatal

line=$(grep -m1 'trace_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 trace_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'same=true'   || fail "四个节点的 trace id 不一致"
    echo "$line" | grep -q 'schema=true' || fail "trace 行缺少 op=/book=/chap= 字段"
    echo "$line" | grep -q 'cost=true'   || fail "cost_ms 字段没有原样带出（open.written/open.show）"
    echo "$line" | grep -q 'bumped=true' || fail "两次 traceStart 生成了同一个 id（seq 没有递增）"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

# 真实开书链路的四个节点也要在（防止 trace 只在单测路径里成立）
# 这一条放在 02_reading_open 里跑，避免本用例再开一次书。

case_finish
emu_stop
