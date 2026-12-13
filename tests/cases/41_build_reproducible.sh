#!/bin/bash
# TC-41 发布包可复现（0.6.207）
# 同一源码 + 同一 stamp 连打两次，tar.gz 与 zip 的 md5 必须完全一致。
CASE_ID="41_build_reproducible"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-41 可复现构建"

SRC="$PLUGIN_SRC"
BUILDER="$SRC/tools/build_release.py"
[ -f "$BUILDER" ] || fail "缺少 tools/build_release.py"
rm -rf /tmp/xr_repro
STAMP=20261205-1700
out=$(python3 "$BUILDER" --out /tmp/xr_repro --stamp "$STAMP" 2>&1)
log "  first: $(echo "$out" | tail -1)"
md5a=$(echo "$out" | awk '/^TAR/{print $3}')_$(echo "$out" | awk '/^ZIP/{print $3}')

out=$(python3 "$BUILDER" --out /tmp/xr_repro --stamp "$STAMP" 2>&1)
md5b=$(echo "$out" | awk '/^TAR/{print $3}')_$(echo "$out" | awk '/^ZIP/{print $3}')

if [ "$md5a" = "$md5b" ] && [ -n "$md5a" ]; then
    log "  REPRODUCIBLE $md5a"
else
    fail "两次构建不一致: $md5a vs $md5b"
fi

case_finish
