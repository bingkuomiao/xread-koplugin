#!/bin/bash
# TC-47 full_mode 盲区守卫（0.6.209）
# 断言：lint 的 raw_full_mode=0；home_view 不再直接 UIManager:setDirty(..., Repaint.full_mode())。
CASE_ID="47_full_mode_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-47 full_mode 盲区守卫"
cd "$PLUGIN_SRC" || { fail "无法进入 $PLUGIN_SRC"; case_finish; exit 0; }

out=$(python3 tools/lint_xread.py 2>&1)
echo "$out" | tee -a "$CASE_LOG"
echo "$out" | grep -q "raw_full_mode=0" || fail "lint raw_full_mode 不为 0"
echo "$out" | grep -q "^OK:" || fail "lint 未通过"

if grep -nE "UIManager:setDirty\([^)]*Repaint\.full_mode" "$(xread_src home/home_view)" "$(xread_src home/home_view_refresh)" >/dev/null; then
    fail "home_view 仍有 setDirty(..., Repaint.full_mode()) 直呼"
fi

case_finish
