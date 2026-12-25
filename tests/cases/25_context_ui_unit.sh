#!/bin/bash
# TC-25 会话上下文写入/清空语义（A2 统一，0.6.198）
# 背景：插件在 FileManager 与 ReaderUI 里各有一个实例，过去两边都直接写 SHARED.runtime:get("ui")，
#       关书时还可能把 ReaderUI 刚登记的会话清掉。Context 收敛后有三条不变量：
#       1) set_ui 是唯一写入点；
#       2) clear_ui 传错对象必须返回 false 且不清（这正是 FM 晚一步 cleanup 的场景）；
#       3) reader() 不得把没有 document / 不在窗口栈的实例当成可复用阅读器。
# 步骤：首页 mode=home + flow=context_ui_unit（纯内存，不联网不开书）
# 断言：reg=true wrong=false keep=true right=true cleared=true reader_ok=true verdict=PASS
CASE_ID="25_context_ui_unit"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-25 上下文写入/清空语义"

emu_start "home" "context_ui_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "context_ui_unit" 90
emu_settle 3
assert_no_fatal

line=$(grep -m1 'context_ui_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 context_ui_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'reg=true'      || fail "set_ui 之后 Context.ui() 取不到登记的实例"
    echo "$line" | grep -q 'wrong=false'   || fail "clear_ui 传错对象时未拒绝（会把别的实例的会话清掉）"
    echo "$line" | grep -q 'keep=true'     || fail "clear_ui 传错对象后当前 ui 被误清"
    echo "$line" | grep -q 'right=true'    || fail "clear_ui 传对对象时没有清空"
    echo "$line" | grep -q 'cleared=true'  || fail "清空后 Context.ui() 不是 nil"
    echo "$line" | grep -q 'reader_ok=true' || fail "reader() 把无 document/不在栈的实例当成了可复用阅读器"
    echo "$line" | grep -q 'verdict=PASS'  || fail "插件自判不是 PASS"
fi

case_finish
emu_stop
