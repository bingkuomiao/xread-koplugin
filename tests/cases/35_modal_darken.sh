#!/bin/bash
# TC-35 模态遮罩「重画即幂等」（0.6.203）
# 背景：模态浮层用 UICommon.dimBackdrop 在**当前缓冲**上原地压暗（darkenRect），
#       不是覆盖一层新像素；而 UIManager:setDirty(dialog,"ui") 默认只把浮层自身标脏，
#       下层不重画 → 每点一次按钮，同一片像素再被压暗一层。
#       用户现象（截图 1）：测试管理里连点「测试」，背景越来越黑。
# 修法（0.6.203）：Overlay / QuickPanel 声明 self.alpha ∈ (0,1)，KOReader 的 setDirty
#       就会把它下面的 widget 一并标脏，底层按原样重画、遮罩只叠一次，幂等。
# 步骤：home 模式 + flow=modal_darken_unit（开测试管理，连点 5 次「测试」，
#       每次量同一块遮罩区 (60,70)-(300,190) 的平均亮度）。
# 断言：亮度采样 6 个点（step=0..5）齐全；极差 ≤ 3（叠加就会远超这个数）。
CASE_ID="35_modal_darken"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-35 模态遮罩幂等"

emu_start "home" "modal_darken_unit"
emu_wait_mark "flow=modal_darken_unit done" 240
emu_settle 2
emu_shot
assert_no_fatal

n=$(grep -c 'darken step=' "$EMU_LOG" 2>/dev/null || echo 0)
log "  亮度采样 ${n} 个点"
[ "$n" -ge 6 ] || fail "亮度采样不足（${n} < 6），flow 可能没跑完"

spread=$(grep -o 'lum=[0-9.]*' "$EMU_LOG" | sed 's/lum=//' | awk '
    BEGIN { mn = -1; mx = -1; n = 0 }
    { v = $1 + 0; n++; if (mn < 0 || v < mn) mn = v; if (mx < 0 || v > mx) mx = v }
    END {
        if (n < 6) { print "N"; exit 1 }
        printf "min=%.2f max=%.2f spread=%.2f\n", mn, mx, mx - mn
    }')
log "  亮度 $spread"
echo "$spread" | grep -q '^min=' || fail "亮度统计失败"
sval=$(echo "$spread" | sed -n 's/.*spread=\([0-9.]*\).*/\1/p')
[ -n "$sval" ] || fail "取不到极差"
awk -v s="$sval" 'BEGIN { exit (s <= 3.0) ? 0 : 1 }' || fail "连点后背景亮度极差 ${sval} > 3，遮罩仍在累加压暗（应幂等）"

case_finish
emu_stop
