#!/bin/bash
# TC-16 3000 章目录构建成本（R3/O6）+ 内存基线（O3）
# 背景：目录按每屏 12 行分页，正确实现下建第 1 页与建第 200 页耗时同量级；
#       谁退回「一次建 3000 行」就会在这里暴露。
# 步骤：首页 mode=home + flow=catalog_3000_unit → 插件内造 3000 章表，分别建第 1/200 页
# 断言：page_size>0、real_pages=ceil(3000/page_size)、build200 <= 3*build1+30ms、
#       after_build_kb-table_kb <= 512KB、两页合计 <= 800ms、verdict=PASS
# 0.6.193：real_pages 读视图实际算出的 page_count（不再拿公式和自己比）；新增内存增量上限。
CASE_ID="16_catalog_3000"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-16 3000 章目录构建成本"

emu_start "home" "catalog_3000_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "catalog_3000_unit" 90
emu_settle 4
assert_no_fatal

line=$(grep -m1 'catalog_3000_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 catalog_3000_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS（构建成本随章数线性增长或分页算错）"
    real_pages=$(echo "$line" | sed -n 's/.*real_pages=\([0-9-]*\).*/\1/p')
    pages=$(echo "$line" | sed -n 's/.* pages=\([0-9]*\).*/\1/p')
    [ -n "$real_pages" ] && [ -n "$pages" ] || fail "缺少页数字段（real_pages/pages）"
    [ "$real_pages" = "$pages" ] || fail "视图算出的页数($real_pages)与预期($pages)不一致"
    ms1=$(echo "$line" | sed -n 's/.*build1_ms=\([0-9.]*\).*/\1/p')
    ms200=$(echo "$line" | sed -n 's/.*build200_ms=\([0-9.]*\).*/\1/p')
    [ -n "$ms1" ] && [ -n "$ms200" ] || fail "缺少构建耗时字段"
    awk -v a="$ms1" -v b="$ms200" 'BEGIN{ if (a+0 > 200 || b+0 > 200) exit 1 }' \
        || fail "单次目录构建超过 200ms（build1=${ms1}ms build200=${ms200}ms）"
fi

case_finish
