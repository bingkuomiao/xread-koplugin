#!/bin/bash
# TC-205 0.7.64 退出释放（阅读器内）：阅读一本书时从 KOReader 菜单「退出」(Exit 广播)，
# 插件首页此时停靠在 ReaderUI 下方（parked），也必须一起关闭，进程才能退出。
# 旧版：ReaderUI 因 exitOrRestart 的 nextTick 关闭后，parked 首页留在窗口栈 → 不退出。
CASE_ID="205_exit_release_reader"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-205 阅读器内 Exit 广播后进程真正退出（parked 首页不兜栈）"

emu_start "open" "exit_release"
if emu_wait_mark "flow=exit_release_reader broadcast" 180; then
    exited=0
    waited=0
    while [ "$waited" -lt 20 ]; do
        if ! pgrep -f '[l]uajit' >/dev/null 2>&1; then exited=1; break; fi
        sleep 0.5
        waited=$((waited+1))
    done
    if [ "$exited" -ne 1 ]; then
        fail "阅读器内广播 Exit 后 10s 内进程未退出（parked 首页兜住窗口栈）"
    else
        log "  process exited after Exit broadcast (reader)"
    fi
    assert_no_fatal
fi
emu_stop
case_finish
