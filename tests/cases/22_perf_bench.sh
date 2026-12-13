#!/bin/bash
# TC-22 性能基准（纯 Lua 微基准，0.6.194）
# 步骤：首页 mode=home + flow=perf_bench_unit（书架命中/解析/合并/写盘/章节解码/3000 章分页）
# 断言：6 条以上 bench 行、字段齐全、shelf_merge 与 catalog_page1 不超阈值
CASE_ID="22_perf_bench"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-22 性能基准"

emu_start "home" "perf_bench_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=perf_bench_unit done" 120
assert_no_fatal

n=$(grep -c 'bench shelf_hit' "$EMU_LOG" 2>/dev/null || echo 0)
[ "$n" -ge 1 ] || fail "没有 bench 输出（flow 未执行）"

for name in shelf_hit shelf_parse shelf_merge shelf_write chapters_parse catalog_page1 catalog_page200; do
    grep -q "bench $name " "$EMU_LOG" || fail "缺少基准项: $name"
done

line=$(grep -m1 'bench shelf_merge ' "$EMU_LOG")
avg=$(echo "$line" | sed -n 's/.*ms_avg=\([0-9.]*\).*/\1/p')
[ -n "$avg" ] || fail "shelf_merge 缺少 ms_avg"
awk -v a="$avg" 'BEGIN{ if (a+0 > 3) exit 1 }' || fail "shelf_merge 平均 ${avg}ms > 3ms（55 本合并变慢）"

line=$(grep -m1 'bench catalog_page1 ' "$EMU_LOG")
avg=$(echo "$line" | sed -n 's/.*ms_avg=\([0-9.]*\).*/\1/p')
[ -n "$avg" ] || fail "catalog_page1 缺少 ms_avg"
awk -v a="$avg" 'BEGIN{ if (a+0 > 120) exit 1 }' || fail "catalog_page1 平均 ${avg}ms > 120ms"

grep -E 'bench (shelf_hit|shelf_parse|shelf_merge|shelf_write|chapters_parse|catalog_page1|catalog_page200)' "$EMU_LOG" | sed -n '1,10p' | tee -a "$CASE_LOG"
case_finish
emu_stop
