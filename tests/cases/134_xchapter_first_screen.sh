#!/bin/bash
# TC-134 跨话首屏耗时（0.6.260 新增）
# 背景：0.6.259 修过「漫画下一话已在缓存里，翻页跨到下一话第一页仍明显卡顿」，
#       这类回归只有「真的跨章一次」才看得见，逐页用例天然测不到。
# 做法：本地小说夹具开书 → catalog_jump 跳到下一章（走 switchDocument 生产路径）
#       → 读 [XREAD_PERF] reader_open note=switch 的 ms。
# 判定：中位 ≤1500ms、单次 ≤3000ms（reader_open 的 slow_ms 预算）。
CASE_ID="134_xchapter_first_screen"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-134 跨话首屏耗时"

export XREAD_AUTOTEST_BOOK="${TC134_BOOK:-长稳夹具书}"
export XREAD_PERF=1
export EMU_TIMEOUT="${EMU_TIMEOUT:-240}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

samples=()
for i in 1 2 3; do
    emu_start "open" "catalog_jump"
    emu_wait_mark "flow=catalog_jump done" 180
    emu_settle 2
    line=$(grep -E '\[XREAD_PERF\] reader_open ms=.*note=switch' "$EMU_LOG" | tail -1)
    [ -n "$line" ] || line=$(grep -E '\[XREAD_PERF\] reader_open ms=' "$EMU_LOG" | tail -1)
    echo "sample$i: $line" | tee -a "$CASE_LOG"
    ms=$(printf '%s\n' "$line" | sed -E 's/.*reader_open ms=([0-9.]+).*/\1/')
    [ -n "$ms" ] || fail "第 $i 次未采到 reader_open"
    samples+=("$ms")
    assert_no_fatal
    emu_stop
    sleep 2
done

if [ "${#samples[@]}" -ge 3 ]; then
    med=$(printf '%s\n' "${samples[@]}" | sort -n | sed -n '2p')
    echo "xchapter samples=${samples[*]} median=${med}ms" | tee -a "$CASE_LOG"
    awk -v m="$med" 'BEGIN { exit (m <= 1500) ? 0 : 1 }' || fail "跨话首屏中位 ${med}ms > 1500ms"
    for v in "${samples[@]}"; do
        awk -v m="$v" 'BEGIN { exit (m <= 3000) ? 0 : 1 }' || fail "跨话首屏单次 ${v}ms > 3000ms"
    done
else
    fail "有效采样不足 3 次"
fi

case_finish
novel_src_stop
settings_restore
