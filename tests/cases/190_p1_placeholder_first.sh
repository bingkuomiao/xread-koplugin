#!/bin/bash
# TC-190 0.7.22 P1 运行时验收：未缓存章节直接 openAtChapter → 占位页先行 + 后台补正文
# 背景：open_chapter 里原来无缓存时在 UI 线程同步 getBookContentRaw（timeout=10）；
#       0.7.22 改为起后台预取 + 先开占位页，正文落盘后由 _watchPlaceholderFill 自动重开。
# 步骤：夹具书开书就绪 → flow=defer_probe 直接 openAtChapter 打开一个未缓存章
# 验收：defer_net → placeholder_open → placeholder_fill ok，最终落到目标章且正文已缓存。
CASE_ID="190_p1_placeholder_first"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-190 占位页先行运行时验收"

export XREAD_AUTOTEST_BOOK="${TC02_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "defer_probe"
emu_wait_mark "flow=defer_probe done" 150
emu_settle 2
emu_shot
assert_no_fatal

line=$(grep -h 'flow=defer_probe done' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
echo "$line" | grep -q 'cached=true' || fail "目标章正文没有补上（$line）"

grep -q 'defer_net index=' "$EMU_LOG" || fail "没有走占位先行分支（缺 defer_net）"
grep -qF "[placeholder_open] index=" "$EMU_LOG" || fail "没有先开占位页（缺 placeholder_open）"
grep -qF "[placeholder_fill] ok index=" "$EMU_LOG" || fail "后台补正文后没有自动重开（缺 placeholder_fill ok）"

case_finish
emu_stop
novel_src_stop
settings_restore