#!/bin/bash
# TC-141 简介补全的清洗与章节挑选（0.6.272 新增）
# 背景：有的书源书架 intro 为空（实测「天下书盟」），首页一直「暂无简介」。
#      补全链路：getBookInfo → 目录里「内容简介」章节正文 → 清洗。
# 判据：clean 能去标签/压空白；空串仍为空；pickChapter 只挑「内容简介」，
#      不把「作者简介」当书籍简介。
CASE_ID="141_book_intro_clean"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-141 简介清洗与章节挑选"

force_day_mode
emu_start "open" "intro_clean_unit"
emu_wait_mark "flow=intro_clean_unit" 260
emu_settle 2
assert_no_fatal

line=$(grep -o 'intro_clean text=.* empty=[^ ]* chap=[^ ]* none=[^ ]*' "$EMU_LOG" | tail -1)
log "  $line"

if [ -z "$line" ]; then
    fail "没有收到 intro_clean 标记（flow 没跑起来）"
fi
case "$line" in
    *"<"*|*">"*|*"&nbsp;"*) fail "clean 没去掉标签/实体：$line" ;;
esac
case "$line" in
    *"text=这是一段"*) ;;
    *) fail "clean 没有保留正文（结果：$line）" ;;
esac
case "$line" in
    *"简介"*) ;;
    *) fail "clean 把正文里的「简介」也丢了" ;;
esac
case "$line" in
    *"empty=true"*) ;;
    *) fail "空串应当仍然为空" ;;
esac
case "$line" in
    *"chap=内容简介"*) ;;
    *) fail "没有挑中「内容简介」章（挑到了别的章）" ;;
esac
case "$line" in
    *"none=true"*) ;;
    *) fail "只有「作者简介」时不该挑出章节" ;;
esac

case_finish
emu_stop
