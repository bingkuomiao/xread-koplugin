#!/bin/bash
# TC-272 正文工具栏「书架」返回后不得被 boot_target 再次拉回首页（0.8.33 真机回归）
# 真机日志：点书架 -> shelf_refresh ok -> xread boot_target open home attempt=1 -> HomePaint 覆盖首页。
# 根因：applyBootTarget 用 per-instance self._boot_applied，ReaderUI/FileManager 新实例会重新执行。
# 本用例强制打开 boot_target 路径（XREAD_AUTOTEST_BOOT=1），验证进程内仅执行一次且最终停在书架。
CASE_ID="272_0833_boot_target_once"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-272 书架返回不被 boot_target 覆盖"

export XREAD_AUTOTEST_BOOT=1
emu_start "open" "shelf_btn_toolbar"
emu_wait_mark "flow=shelf_btn_toolbar done" 150
assert_no_fatal
sleep 3
emu_shot
assert_shot 20000

cnt=$(grep -c 'xread boot_target open' "$EMU_LOG" 2>/dev/null)
[ "$cnt" = "1" ] && log "  boot_target count=1" || fail "boot_target 执行了 ${cnt:-0} 次（应为 1 次）"

last_shelf=$(grep -n '\[shelf_refresh\] ok' "$EMU_LOG" 2>/dev/null | tail -1 | cut -d: -f1)
last_home=$(grep -n '\[XRead\]\[HomePaint\]' "$EMU_LOG" 2>/dev/null | tail -1 | cut -d: -f1)
if [ -z "$last_shelf" ]; then
    fail "没有 shelf_refresh ok 日志（书架未显示）"
elif [ -z "$last_home" ]; then
    log "  no HomePaint after shelf (ok)"
elif [ "$last_home" -gt "$last_shelf" ]; then
    fail "书架显示后又被 HomePaint 覆盖（shelf_line=$last_shelf home_line=$last_home）"
else
    log "  order ok: last_home=$last_home < last_shelf=$last_shelf"
fi

case_finish
emu_stop