#!/bin/bash
# TC-02 点书开书 / 阅读正文
# 步骤：XREAD_AUTOTEST=open 自动打开第一本可读的书
# 预期：mode=open 标记 + opening file 日志；正文截图正常
#
# 0.6.288（夹具根治）：本用例原来开的是 NAS 账号书架里的「第一本」（蹂躙王国）。
# 书源侧首章内容已经退化成 457B 的广告页（正文只有一行「▶ 播放直鏈：…m3u8」），
# 排版只算得出 1 页 → 截图 19KB，被 assert_shot 当成「界面未渲染」误报。
# 改用 lib/novel_fixture_src.py 的本地夹具书（127.0.0.1:7791，40 章，首章 38KB），
# 与 132~136 同源，完全脱网，正文页数/截图字节数都稳定。
CASE_ID="02_reading_open"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-02 开书进入正文"

export XREAD_AUTOTEST_BOOK="${TC02_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open"
emu_wait_mark "mode=open done" 180
emu_settle 10
emu_shot
assert_shot 20000
# 正文已改为 HTML（.html）；最近在读可能是漫画（.cbz），三者都算开书成功
assert_log_contains 'opening file .*/xread(_books|/books)/.*\.(html|txt|cbz)' '书籍正文文件已打开'
# 0.6.197 的四个 trace 节点要在真实开书链路里成立（而不只是单测里成立）
assert_log_contains 'op=open.request' 'trace 起点已记录'
assert_log_contains 'op=open.written' '正文写出节点已记录'
assert_log_contains 'op=open.show' '阅读器上屏节点已记录'
assert_no_fatal
# 夹具书首章正文量大，必须真的排出多页；只排 1 页说明正文没被读到
pages=$(grep -o 'reader_ready.*pages=[0-9]*' "$EMU_LOG" 2>/dev/null | sed 's/.*pages=//' | tail -1)
if [ "${pages:-0}" -lt 2 ]; then
    fail "夹具书正文只排出 ${pages:-0} 页（应 >=2，正文可能没读全）"
fi
log "  pages=$pages"

case_finish
emu_stop
novel_src_stop
settings_restore
