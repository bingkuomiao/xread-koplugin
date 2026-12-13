#!/bin/bash
# TC-19 「关于本机」三行版本与「检查更新」同字号（0.6.191）
# 背景：用户要求「插件版本 / 后端版本 / 固件版本」标签字号与「检查更新」一致，含冒号。
# 步骤：首页 mode=home + flow=more_about
# 断言：四行都画出来（more_row 日志 4 条）、无致命错误；截图供肉眼核对字号。
CASE_ID="19_about_font"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-19 关于本机字号一致"

emu_start "home" "about"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=about done" 120
emu_settle 10
wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
[ -n "$wid" ] && xdotool windowmove "$wid" 0 0 && sleep 2
emu_shot
assert_shot 20000
assert_no_fatal

rows=$(grep -c 'more_row text=' "$EMU_LOG" 2>/dev/null)
log "  more_row 行数: $rows"
[ "$rows" -ge 4 ] || fail "关于本机面板行数不足（$rows）"
grep -q 'more_row text=检查更新' "$EMU_LOG" || fail "没有「检查更新」行"
grep -q 'more_row text=插件版本' "$EMU_LOG" || fail "没有「插件版本」行"

# 行高应一致（同一 18 号字行高都是 56dp）
heights=$(grep 'more_row text=' "$EMU_LOG" | sed -n 's/.* h=\([0-9]*\).*/\1/p' | sort -u | tr '\n' ' ')
log "  行高: $heights"
count=$(echo $heights | wc -w)
[ "$count" -eq 1 ] || fail "四行行高不一致：$heights"

case_finish
emu_stop
