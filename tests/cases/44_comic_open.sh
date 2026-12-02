#!/bin/bash
# TC-44 v0.6.44 漫画打开不再「连接超时」
#
# 背景：漫画书的 getChapterList 带 refresh=1 时后端要重新抓书源目录，
#       实测「姻缘宝典」21.8s / 「星武神诀」21.3s，远超客户端 8s 超时，
#       于是点漫画（或点更新）就弹「失败：连接超时（服务器无响应）」。
# v0.6.44：目录默认 refresh=0 吃后端缓存（0.2~1.2s），只在后台 fork 里 refresh=1。
#
# 本用例真机链路：打开漫画 → 抓目录 → 取正文 HTML → 逐图下载 → 打 CBZ → 进阅读器。
# 断言：comic_chapter 至少一章 ok>0、没有 raw_error（超时）、CBZ 打开成功（截图非首页）。
# 不硬写书名：书架内容会变（「姻缘宝典」已被移出书架），指定的书找不到时插件
# 会退化到小说，拿不到 comic_chapter 日志 → 假失败。改为「优先挑漫画」。
export XREAD_AUTOTEST_KIND="${XREAD_AUTOTEST_KIND:-comic}"
CASE_ID="44_comic_open"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-44 漫画打开"

emu_start "open"
emu_wait_mark "mode=open done" 240
assert_log_contains "open_try .* comic=1" "自动用例打开的是漫画（第N话/.cbz）"
assert_log_contains "comic_chapter i=[0-9]+ urls=[0-9]+ ok=[1-9]" "漫画章节下载到图片"
if grep -aq "comic_chapter .*raw_error=" "$EMU_LOG"; then
    fail "漫画章节取正文失败（连接超时回归）: $(grep -a 'raw_error=' "$EMU_LOG" | head -1)"
else
    log "  log OK: 没有 comic raw_error"
fi
if grep -aq "连接超时" "$EMU_LOG"; then
    fail "日志里出现「连接超时」"
else
    log "  log OK: 没有连接超时"
fi
emu_settle 8
emu_shot
assert_shot 20000
cp "$SHOT" "$EMU_LOG_DIR/44_comic.png"
assert_no_fatal
emu_stop

case_finish
