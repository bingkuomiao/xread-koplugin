#!/bin/bash
# TC-79 测试 harness 默认路径（0.6.211 工程-2）
# 验收：不设置 XREAD_PLUGIN_SRC / XREAD_PKG_DIR 时，common.sh 指向当前源码与最新 v2 包；
#      10_package_consistency 在清空环境变量后仍 PASS。
CASE_ID="79_harness_defaults"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-79 测试 harness 默认路径"

COMMON="$TESTS_DIR/lib/common.sh"
[ -f "$COMMON" ] || fail "找不到 common.sh: $COMMON"

if grep -v '^#' "$COMMON" | grep -q "work-06170"; then
    fail "common.sh 仍残留 work-06170 陈旧默认"
fi

out=$(env -u XREAD_PLUGIN_SRC -u XREAD_PKG_DIR bash -lc "source '$COMMON'; printf 'SRC=%s\nPKG=%s\n' \"\$PLUGIN_SRC\" \"\$PKG_DIR\"")
echo "$out"
SRC_DEFAULT=$(printf '%s\n' "$out" | sed -n 's/^SRC=//p')
PKG_DEFAULT=$(printf '%s\n' "$out" | sed -n 's/^PKG=//p')
[ -d "$SRC_DEFAULT" ] || fail "默认 PLUGIN_SRC 不存在: $SRC_DEFAULT"
[ -d "$PKG_DEFAULT" ] || fail "默认 PKG_DIR 不存在: $PKG_DEFAULT"
case "$(basename "$SRC_DEFAULT")" in
    xread.koplugin) ;;
    *) fail "默认 PLUGIN_SRC 不是源码目录: $SRC_DEFAULT" ;;
esac

# 直接复跑一致性用例，清空可能由全量脚本注入的环境变量。
TC10="$TESTS_DIR/cases/10_package_consistency.sh"
[ -f "$TC10" ] || fail "找不到 10_package_consistency.sh"
env -u XREAD_PLUGIN_SRC -u XREAD_PKG_DIR bash "$TC10" >>"$CASE_LOG" 2>&1
rc=$?
[ "$rc" -eq 0 ] || fail "清空环境变量后 10_package_consistency 仍失败 (rc=$rc)"
log "  default_src=$SRC_DEFAULT default_pkg=$PKG_DEFAULT tc10=rc$rc"

case_finish
