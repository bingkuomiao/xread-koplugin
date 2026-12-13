#!/bin/bash
# TC-31 设计 token / 断点 / 交互态 / 空态 / 图标两档（0.6.200）
# 背景：字号（15/17/22/26）、圆角（5/6/7/9/12）、间距（4/8/12）散落在各模块；
#       书架列数固定 4，600×800 上封面被挤；按钮只有「正常」一态。
# 本用例验 token 层本身，不依赖任何页面渲染：
#   阶梯单调、断点映射（600×800→3 列 / 1072×1448→4 列）、e-ink 黑白对比、
#   四态样式可分、空态 spec 可区分、图标只有 24/32 两档。
# 步骤：首页 mode=home + flow=design_tokens_unit
# 断言：fonts/space/radius/motion/bp/grid/contrast/states/empty/icons 全 true，verdict=PASS
CASE_ID="31_design_tokens"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-31 设计 token 与断点"

emu_start "home" "design_tokens_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "design_tokens_unit" 90
emu_settle 3
assert_no_fatal

line=$(grep -m1 'design_tokens_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 design_tokens_unit 标记"
else
    log "  $line"
    for k in fonts space radius motion bp grid contrast states empty icons; do
        echo "$line" | grep -q "$k=true" || fail "token 检查项 $k 未通过"
    done
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
emu_stop
