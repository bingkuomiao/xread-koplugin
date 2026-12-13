#!/bin/bash
# TC-15 末章追加三级决策（R6/O8）
# 背景：读到本批末尾且目录已没有下一章时，旧实现无条件整份热重载（实测 762ms），
#       还会在重载前把 doc_last 推到 file_last，失败就账本超前。
# 步骤：首页 mode=home + flow=end_tail_unit → 插件内调纯函数 endOfBookTailPlan 三组输入
# 断言：可寻址→incremental、目录不够→reload、账本已对齐（含 nil 输入）→skip
CASE_ID="15_end_tail"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-15 末章追加三级决策"

emu_start "home" "end_tail_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "end_tail_unit" 90
emu_settle 4
emu_shot
assert_shot 20000
assert_no_fatal

line=$(grep -m1 'end_tail_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 end_tail_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'inc=incremental' || fail "可寻址尾部应走增量（期望 inc=incremental）"
    echo "$line" | grep -q 'reload=reload'     || fail "目录不够应重载（期望 reload=reload）"
    echo "$line" | grep -q 'skip=skip'         || fail "账本已对齐应跳过（期望 skip=skip）"
    echo "$line" | grep -q 'verdict=PASS'      || fail "插件自判不是 PASS"
fi

case_finish
