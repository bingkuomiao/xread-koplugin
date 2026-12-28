#!/bin/bash
# TC-119 小说分页全量（0.6.229）
# 8 章文本夹具（每章 30 段），夹具把 max_chapters 压到 1，让窗口真的分成两个文档
# （doc1 = 第1~4章，doc2 = 第5~8章），覆盖：
#   A 章内 + 跨章正向全量（doc1 第1页 -> 末页，页序 +1、正文段落号单调不跳段）；
#   B 跨文档正向（末页再翻一次 -> 下一章第 1 段）；
#   C 章内前后镜像（doc2 落点 -> 前进 3 页 -> 倒回第 1 页，页序必须是镜像）；
#   D 跨文档反向（doc2 第 1 页再往前翻 -> 上一章最后一段）；
#   E 跳章落第一页后前后翻（跳第3章 -> 章首，+1，-1 回原页，再 -1 -> 第2章末段）。
CASE_ID="119_novel_paging_sweep"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-119 小说分页全量"
novel_src_start 7791

emu_start "open" "novel_paging_sweep_unit"
emu_wait_mark "novel_paging_sweep_unit" 300 || true
emu_settle 3
assert_no_fatal

line=$(grep -m1 'novel_paging_sweep_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
if [ -z "$line" ]; then
    fail "没有 novel_paging_sweep_unit 标记"
else
    echo "$line" | grep -q 'verdict=PASS' || fail "小说分页全量未通过"
    # A 起点：第1章第1页，正文第一段
    echo "$line" | grep -q 'A_start idx=1 p=1 pages=12' || fail "doc1 起点不是第1页/12页"
    echo "$line" | grep -q 'A_start .*mark=1:1' || fail "第1章起点正文不是第1段"
    # A 章内 + 跨章正向：页序连续、正文连续、章节从第1章走到第4章
    echo "$line" | grep -qE 'A_fwd n=[0-9]+ p1\.\.12 c1\.\.4 okp=1 okt=1' \
        || fail "章内/跨章正向页序或正文不连续"
    # B 跨文档正向：落下一章第1段
    echo "$line" | grep -qE 'B_cross idx=5 p=1 pages=12 mark=5:1' || fail "跨文档落点不是第5章第1段"
    # C 前后镜像
    echo "$line" | grep -qE 'C_fwd n=[0-9]+ p1\.\.4 .*okp=1 okt=1' || fail "文档内正向翻页不连续"
    echo "$line" | grep -qE 'C_back n=[0-9]+ p1\.\.4 .*okp=1 okt=1' || fail "倒回第1页的页序/正文不连续"
    # D 跨文档反向
    echo "$line" | grep -qE 'D_prev_cross idx=4 p=[0-9]+ mark=4:30' || fail "跨文档反向不是上一章末段"
    # E 跳章落第一页后前后翻
    echo "$line" | grep -qE 'E_jump idx=3 p=1 mark=3:1' || fail "跳章没有落到目标章第一页"
    echo "$line" | grep -qE 'E_fwd idx=3 p=2 mark=3:[0-9]+' || fail "跳章后向后翻失败"
    echo "$line" | grep -qE 'E_back idx=3 p=1 mark=3:1' || fail "跳章后向前翻没回到原页"
    echo "$line" | grep -qE 'E_back_cross idx=2 p=[0-9]+ mark=2:30' || fail "章首再向前翻没落到上一章末段"
    if echo "$line" | grep -q 'fails='; then
        fail "存在失败断言: $(echo "$line" | sed -n 's/.*\(fails=[^|]*\).*/\1/p')"
    fi
fi

if grep -q 'chapter_index_out_of_range' "$EMU_LOG" 2>/dev/null; then
    fail "出现章节号越界: $(grep -m1 'chapter_index_out_of_range' "$EMU_LOG")"
fi

case_finish
emu_stop
novel_src_stop