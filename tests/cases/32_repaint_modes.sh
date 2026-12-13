#!/bin/bash
# TC-32 三档刷新波形对照截图（0.6.200，美观验收基线）
# 背景：full / ui / partial 三档在真机 e-ink 与 SDL 上的观感完全不同，
#       但过去只有「不白闪」这一个反向断言（TC-24），没有可视基线。
# 本用例用 XREAD_REPAINT_MODE 强制三档各跑一次「正文→首页」，
# 每档留一张截图作为对照基线，并断言实际走的模式与强制值一致。
# 产物：26_... 同级的 32_repaint_modes_{full,ui,partial}.png
# 断言：每档都出现 force=<mode>、HomePaint mode=<mode>、无致命错误
CASE_ID="32_repaint_modes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-32 三档波形对照基线"

for mode in full ui partial; do
    log "  ---- force=$mode ----"
    export XREAD_REPAINT_MODE=$mode
    emu_start "open" "home_btn"
    emu_wait_mark "flow=home_btn done" 180
    sleep 5
    emu_shot
    cp "$SHOT" "$RUN_DIR/${CASE_ID}_${mode}.png"
    assert_no_fatal

    grep -q "force=$mode" "$EMU_LOG" || fail "[$mode] 没有走强制模式（force 日志缺失）"
    grep -qF "[MiuRead][HomePaint] mode=$mode" "$EMU_LOG" \
        || fail "[$mode] 首页上屏模式与强制值不一致（预期 HomePaint mode=$mode）"
    emu_stop
done

log "  基线截图: ${CASE_ID}_{full,ui,partial}.png"
case_finish
