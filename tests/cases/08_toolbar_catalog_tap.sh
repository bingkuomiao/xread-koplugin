#!/bin/bash
# TC-08 工具栏「目录」图标点击交互（新版 MIUI 工具栏布局）
# 步骤：呼出工具栏 -> 点目录图标(242,329) -> 进入章节目录
# 预期：点击后画面切换为目录页（截图变化），无致命错误
CASE_ID="08_toolbar_catalog_tap"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-08 工具栏点目录"
emu_start "open" "panel"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=panel done" 60
emu_settle 10
emu_shot
cp "$SHOT" "$EMU_LOG_DIR/${CASE_ID}_before_tap.png"

emu_tap 120 340
emu_settle 8
emu_shot
assert_shot 20000
A=$(md5sum "$EMU_LOG_DIR/${CASE_ID}_before_tap.png" | cut -d' ' -f1)
B=$(md5sum "$SHOT" | cut -d' ' -f1)
if [ "$A" != "$B" ]; then
    log "  shot OK: 目录页已打开（画面变化）"
else
    fail "点击目录后画面无变化（未进入目录页）"
fi
assert_no_fatal

case_finish
emu_stop
