#!/bin/bash
# TC-34 字号角色守卫（0.6.202）
# 背景：0.6.202 把 66 处散落的 face("font", n, max, min) 收敛成 tokens.M.type 的具名角色。
#       这条规则要能自动守住，否则下次又会有人直接写字面量、或改角色值改出整屏漂移。
# 断言：
#   1. 视图层不再出现字面量 face("font", 数字) 调用（tokens/ui_scale/字体工厂除外）
#   2. 每个角色的最终像素字号与基线一致（3 种屏幕 × 3 档显示模式，共 N 组）
#   3. Tokens.tf() 引用的角色都存在于角色表，且角色表里没有无人使用的死角色
# 纯 Lua 桩件运行，不起模拟器，~2s。
CASE_ID="34_font_roles"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-34 字号角色守卫"

LJ="/opt/koreader/lib/koreader/luajit"
CHECK="$TESTS_DIR/lib/face_roles_check.lua"
BASELINE="$TESTS_DIR/lib/face_baseline.txt"

if [ ! -f "$CHECK" ]; then
    fail "缺少 $CHECK"
elif [ ! -f "$BASELINE" ]; then
    fail "缺少基线 $BASELINE"
else
    out=$("$LJ" "$CHECK" "$PLUGIN_SRC" "$BASELINE" 2>&1)
    rc=$?
    printf '%s\n' "$out" | tee -a "$CASE_LOG" | sed 's/^/    /'
    echo "$out" | grep -q 'verdict=PASS' || fail "face_roles_check verdict != PASS"
    [ "$rc" -eq 0 ] || fail "face_roles_check 退出码 $rc"
    echo "$out" | grep -q 'Drift\|DRIFT' && fail "角色字号偏离基线"
    n=$(echo "$out" | sed -n 's/.*\[2\] 比对 \([0-9]*\) 组.*/\1/p')
    if [ -z "$n" ] || [ "$n" -lt 100 ]; then
        fail "比对组数异常（$n），基线可能没读到"
    fi
fi

log "  TC-34 完成"
case_finish
