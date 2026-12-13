#!/bin/bash
# TC-83 启动 phase 采样（0.6.213）
# 验收：XREAD_PERF=1 时必须输出 boot_begin / settings / channel / progress /
#      caches / menu / ready 七个阶段点，以及 plugin_init 总耗时。
CASE_ID="83_boot_phase"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-83 启动 phase 采样"

export XREAD_PERF=1
emu_start "home"
emu_wait_mark "mode=home done" 180
emu_settle 2

for m in boot_begin boot_settings boot_channel boot_progress boot_caches boot_menu boot_ready; do
    grep -q "\[XREAD_PERF\] $m t=" "$EMU_LOG" || fail "缺少启动阶段点 $m"
done
grep -q "\[XREAD_PERF\] plugin_init ms=" "$EMU_LOG" || fail "缺少 plugin_init 总耗时"
grep -E "\[XREAD_PERF\] (boot_|plugin_init ms=)" "$EMU_LOG" | tee -a "$CASE_LOG"

case_finish
emu_stop
