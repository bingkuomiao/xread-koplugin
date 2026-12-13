#!/bin/bash
# TC-90 正文「首页」返回不闪 KOReader 原生书架（0.6.215）
# 背景：阅读页点左上角「首页」，返回过程中曾闪出 KOReader 文件管理器书架。
#       旧实现先关掉现有首页并置 nil，再 showHome；此时只能走 Skeleton 延迟重建，
#       随后 ui:onHome() 把 FileManager 拉到栈顶，关书第一帧画的就是原生书架。
# 修复：保留已有首页/Skeleton，关 ReaderUI 改走 onClose，不让 onHome 新建 FM。
# 断言：close=onClose；关书后首页在栈顶，FM 不在栈顶。
CASE_ID="90_home_return_no_native_shelf"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-90 返回首页不闪原生书架"

emu_start "open" "home_btn"
emu_wait_mark "flow=home_btn done" 150
assert_no_fatal
sleep 5
emu_shot
assert_shot 20000

line=$(grep -m1 'home_return before=' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 home_return 日志（返回首页链路未执行）"
else
    log "  $line"
    # 首次返回时首页可能已不在栈里；0.6.217 起要求同步建成（ready=true），
    # 不再接受 skeleton=true —— 返回首页不能闪现「正在恢复书架…」。
    echo "$line" | grep -q 'ready=true' || fail "返回首页没有同步建成（仍走 Skeleton）"
    echo "$line" | grep -q 'skeleton=false' || fail "返回首页仍出现骨架屏"
    echo "$line" | grep -q 'close=onClose'    || fail "关书仍走了 onHome（会拉起原生文件管理器）"
    echo "$line" | grep -q 'direct=true'      || fail "工具栏首页未走直返分支"
fi

line2=$(grep -m1 'home_return_after top_home=' "$EMU_LOG" 2>/dev/null)
if [ -z "$line2" ]; then
    fail "没有 home_return_after 日志"
else
    log "  $line2"
    echo "$line2" | grep -q 'fm_top=false'    || fail "关书后原生文件管理器在栈顶（会闪现）"
fi

grep -qF '[MiuRead][HomePaint]' "$EMU_LOG" || fail "首页最终没有上屏（无 HomePaint 日志）"

case_finish
emu_stop
