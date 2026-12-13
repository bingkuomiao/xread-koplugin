#!/bin/bash
# TC-55 诊断上传 409 自动建目录（0.6.210 补丁）
# 背景：WebDAV 只建了 plugin/，诊断默认 diag/ 不存在，PUT 返回 409；
#       后端连通测试只读根路径所以正常，点「导出」才失败。
# 断言：首次 PUT 409 后发 MKCOL，再重试 PUT 成功，共 3 次请求。
CASE_ID="55_diag_upload_409"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-55 诊断上传 409 自动建目录"

emu_start "home" "diag_upload_409_unit"
emu_wait_mark "flow=diag_upload_409_unit done" 90
emu_settle 3
assert_no_fatal

line=$(grep -m1 'diag409_verdict=' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 diag409_verdict 标记"
fi
log "  $line"
echo "$line" | grep -q 'diag409_verdict=true' || fail "409 后没有 MKCOL 建目录并重试成功"
grep -q 'diag409_calls=3' "$EMU_LOG" || fail "请求次数不是 3（PUT→MKCOL→PUT）"
grep -q 'MKCOL http://127.0.0.1:7777/reader3/webdav/diag/' "$EMU_LOG" \
    || fail "MKCOL 没有打到 diag/ 目录"

case_finish
emu_stop
