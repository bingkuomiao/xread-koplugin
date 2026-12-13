#!/bin/bash
# TC-23 字号回跳不再等满 2s（0.6.195）
# 背景：font_pref 会开书→跳下一章→返回已打开章节。返回时 self.ui 是文件管理器实例（无 document），
#       旧逻辑落到 showReader 分支，先等旧 ReaderUI 变 nil：20×100ms 全空转，实测固定 2.05s。
# 修复：doOpen 优先复用「窗口栈里已挂文档的 ReaderUI」走 switchDocument；无实例只等 0.6s。
# 断言：三次 reader_open 都 <900ms，且第三次走了 reuse(switch) 路径。
#
# 0.6.288（夹具根治）：原来靠 NAS 书架首本，该书首章已变成广告页（1 页、无目录），
# font_pref 里 jumpToChapter(idx+1) 跳不动 → 只有 2 次 reader_open，用例长期红。
# 改用本地夹具书（40 章），跳第 5 章再前后跳，判据不变且脱网。
CASE_ID="23_font_reopen_fast"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-23 字号回跳提速"

export XREAD_PERF=1
export XREAD_AUTOTEST_JUMP="${TC23_JUMP:-5}"
export XREAD_AUTOTEST_BOOK="${TC23_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "font_pref"
emu_wait_mark "font_pref done" 150
assert_no_fatal

n=$(grep -c '\[XREAD_PERF\] reader_open ms=' "$EMU_LOG" 2>/dev/null || echo 0)
[ "$n" -ge 3 ] || fail "应有 3 次 reader_open（首次/下一章/回跳），实际 ${n}"

while IFS= read -r line; do
    ms=$(echo "$line" | sed -n 's/.*reader_open ms=\([0-9.]*\).*/\1/p')
    awk -v a="$ms" 'BEGIN{ if (a+0 >= 900) exit 1 }' || fail "reader_open ${ms}ms >=900ms（回跳仍在等 ReaderUI 拆除）"
done < <(grep '\[XREAD_PERF\] reader_open ms=' "$EMU_LOG")

grep -q '\[open_path\] path=switch' "$EMU_LOG" || fail "回跳没有走复用实例的 switch 路径（open_path 日志缺失）"
grep -E '\[XREAD_PERF\] reader_open ms=' "$EMU_LOG" | sed -n '1,5p' | tee -a "$CASE_LOG"
grep -E 'font t[0-3]' "$EMU_LOG" | sed -n '1,6p' | tee -a "$CASE_LOG"

case_finish
emu_stop
novel_src_stop
settings_restore
