#!/bin/bash
# TC-182 诊断导出不阻塞 UI（0.7.19）
# 背景：旧版点「导出」在主线程同步打包 + PUT 上传（30s 超时），无网时整机冻十几到几十秒。
# 验收：export_diag() 调用本身 <0.8s 返回；结果经轮询落定（ok=true）；上传失败有可读原因。
CASE_ID="182_diag_export_async"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-182 诊断导出异步化"

seed_offline_address
emu_start "home" "diag_export_async"
emu_wait_mark "flow=diag_export_async done" 240
emu_settle 2
assert_no_fatal

line=$(grep -h 'diag_export_async call_dt=' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *ui_ok=true*) : ;;
  *) fail "导出调用阻塞了 UI 线程（$line）" ;;
esac

line=$(grep -h 'diag_export_async done ' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *ok=true*) : ;;
  *) fail "导出结果失败（$line）" ;;
esac
case "$line" in
  *msg=nil*|*msg=HTTP\ nil*) fail "上传失败原因仍不可读（$line）" ;;
esac

case_finish
emu_stop
settings_restore
