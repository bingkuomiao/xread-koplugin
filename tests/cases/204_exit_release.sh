#!/bin/bash
# TC-204 0.7.64 退出释放：插件首页在窗口栈上时，KOReader 菜单「退出」(Exit 事件广播)
# 必须真的退出进程。旧版 exitOrRestart 只关 FileManager/ReaderUI，插件首页兜住窗口栈，
# UIManager 等不到空栈 → 点了退出仍停在插件页。本用例从 home 自动验收模式广播 Exit，
# 断言 luajit 进程在 10s 内自行退出且无 Lua 致命错误。
CASE_ID="204_exit_release"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-204 Exit 广播后进程真正退出（插件不再兜住窗口栈）"

emu_start "home" "exit_release"
if emu_wait_mark "flow=exit_release broadcast" 180; then
    exited=0
    waited=0
    while [ "$waited" -lt 20 ]; do
        if ! pgrep -f '[l]uajit' >/dev/null 2>&1; then exited=1; break; fi
        sleep 0.5
        waited=$((waited+1))
    done
    if [ "$exited" -ne 1 ]; then
        fail "广播 Exit 后 10s 内进程未退出（窗口栈被插件页兜住）"
    else
        log "  process exited after Exit broadcast"
    fi
    assert_no_fatal
fi
emu_stop
case_finish
