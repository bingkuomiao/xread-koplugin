#!/bin/bash
# TC-117 小说跨章落点运行态验收（0.6.229）
# 本地三章文本夹具（每章多页，全程离线）：
#   1) 跳章落章首（用户报的「跳章后页码不是本章第一页」）；
#   2) 跳章落章末；
#   3) 章末继续向后翻必须落下一章第一页（不能停在中间页）；
#   4) 章首向前翻必须落上一章最后一页；
#   5) 文档本身从中间章起拼时，首屏向前翻走 prev_bridge，同样落上一章最后一页。
CASE_ID="117_novel_chapter_land"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-117 小说跨章落点"

emu_start "open" "novel_chapter_land_unit"
emu_wait_mark "novel_chapter_land_unit" 240 || true
emu_settle 3
assert_no_fatal

line=$(grep -m1 'novel_chapter_land_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
if [ -z "$line" ]; then
    fail "没有 novel_chapter_land_unit 标记"
else
    echo "$line" | grep -q 'verdict=PASS' || fail "小说跨章落点未通过"
    for tag in jump_start1 jump_end2 fwd_cross back_cross jump_start2 prev_bridge; do
        echo "$line" | grep -qE "${tag} [^|]*ok=1" || fail "${tag} 未通过（落点章号或页码不对）"
    done
    echo "$line" | grep -q 'jump_start1 idx=1 page=1 ' || fail "跳章后不是章首"
fi

# 换章/翻页过程中不应出现章节号越界
if grep -q 'chapter_index_out_of_range' "$EMU_LOG" 2>/dev/null; then
    fail "出现章节号越界: $(grep -m1 'chapter_index_out_of_range' "$EMU_LOG")"
fi

case_finish
emu_stop
