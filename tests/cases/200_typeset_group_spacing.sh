#!/bin/bash
# TC-200 字号/行距控件组间距契约（0.7.31）
# 两组按整体等宽排布，中间有明确组间留白；首组左边界与末组右边界仍贴齐图标行内缩边缘。
CASE_ID="200_typeset_group_spacing"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-200 字号/行距组间距契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY' || fail "字号/行距组间距契约校验失败"
import os, sys
s = "".join(open(__import__("xread_contract").resolve_path(f, os.environ["PLUGIN_SRC"]), encoding='utf-8').read() for f in ("uikit/reader_toolbar", "uikit/reader_toolbar_content"))
assert 'group_gap = math.min(Skin.dp(78, 64, 96)' in s, '缺少组间留白 group_gap'
assert 'group_w = math.max(1, math.floor((inner_w - group_gap) / 2))' in s, '未按组等宽扣减组间留白'
assert 'x + edge + inner_w - group_w' in s, '右组未贴齐右边界'
assert 'self:_stepper(root, typeset.font' in s and '"font_value", "left"' in s, '字号组参数缺失'
assert 'self:_stepper(root, typeset.spacing' in s and '"spacing_value", "left", "right"' in s, '行距组未与字号组使用相同的 label 左对齐间距'
PY

case_finish