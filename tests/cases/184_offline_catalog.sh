#!/bin/bash
# TC-184 离线目录页与阅读器同款（0.7.19）
# 背景：无网点有目录缓存的书时直接开目录页，但左下角是「书架」——与阅读器里呼出的
#       目录（「返回」）不是同一套页面。
# 验收：离线打开的目录页 back_label=返回；点返回后目录关闭并回到书架。
CASE_ID="184_offline_catalog"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-184 离线目录与阅读器同款"

seed_offline_address
emu_start "home" "offline_catalog"
emu_wait_mark "flow=offline_catalog done" 90
emu_settle 1
assert_no_fatal

line=$(grep -h 'flow=offline_catalog view=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *view=true*) : ;;
  *) fail "离线点书没有打开目录页（$line）" ;;
esac
case "$line" in
  *back=返回*) : ;;
  *) fail "离线目录页左下按钮不是「返回」（$line）" ;;
esac

line=$(grep -h 'flow=offline_catalog done' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *shelf_back=true*) : ;;
  *) fail "离线目录点返回未回到书架（$line）" ;;
esac

case_finish
emu_stop
settings_restore
