#!/bin/bash
# TC-128 0.6.237：doc_first/doc_last 被写旧后，_syncDocSpanFromToc 是否按屏上 TOC 校正
# 夹具（dev 流程 doc_span_unit 内建）：chapters 第1..8章；TOC 3..8；账本人为写旧 3..3
# 期望：derive=3..8（纯函数）、span_after=3..8（校正落账本）、span_partial=5..6（不贪多）
CASE_ID="128_doc_span_behavior"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-128 账本过期校正行为"

emu_start "open" "doc_span_unit"
emu_wait_mark "doc_span_unit" 300
assert_no_fatal

line=$(grep -m1 'doc_span_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "账本校正行为用例未通过"
echo "$line" | grep -q 'stale=3\.\.3' || fail "夹具没有把账本写旧"
echo "$line" | grep -q 'derive=3\.\.8' || fail "docSpanFromToc 没按 TOC 推出 3..8"
echo "$line" | grep -q 'span_after=3\.\.8' || fail "过期账本没有被校正（仍 3..3）"
echo "$line" | grep -q 'span_partial=5\.\.6' || fail "部分 TOC 区间没有校正成 5..6"

grep -q 'doc_span.*first=3 last=8' "$EMU_LOG" || fail "校正未落 [doc_span] 日志（3..8）"
grep -q 'doc_span.*first=5 last=6' "$EMU_LOG" || fail "校正未落 [doc_span] 日志（5..6）"
if grep -q 'doc_span.*first=2 last=2' "$EMU_LOG"; then
    fail "日志里出现了未校正的旧账本"
fi
case_finish
