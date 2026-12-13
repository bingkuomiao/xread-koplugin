#!/bin/bash
# TC-143 引擎加载进度开关真的生效（0.6.273 新增）
# 背景：0.6.139 把「居中/隐藏」两态改成一个「隐藏」开关时，engine_progress.lua 里
#      留下两份同名 M.set_mode，后一份把带 install 的前一份整个盖掉 ——
#      ReaderRolling.showEngineProgress 从没被替换过，不管设置成什么都照画左上角进度条。
# 判据：① installed=true；② center 档画在屏幕中部（geom 有 x/y）；③ hide 档 geom=nil（一点不画）。
CASE_ID="143_open_progress_toggle"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-143 引擎加载进度开关生效"

emu_start "progressbar"
emu_wait_mark "mode=progressbar done" 120
emu_settle 1
assert_no_fatal

grep -q 'progressbar installed=true' "$EMU_LOG" \
    || fail "补丁没装上（ReaderRolling.showEngineProgress 未被替换）"

center=$(grep -o 'progress_center p=[^ ]* screen=[^ ]* geom=.*' "$EMU_LOG" | tail -1)
log "  $center"
[ -n "$center" ] || fail "center 档没有绘制记录"
case "$center" in
    *"geom=x="*) ;;
    *) fail "center 档没有拿到几何（可能没画出来）：$center" ;;
esac
case "$center" in
    *"mode=center"*) ;;
    *) fail "center 档没有走中间落点：$center" ;;
esac

grep -q 'progress_native screen=' "$EMU_LOG" || fail "native 对照没有执行"
grep -q 'progress_hide geom=nil' "$EMU_LOG" \
    || fail "hide 档仍然画了进度条（geom 非 nil）"

case_finish
emu_stop
