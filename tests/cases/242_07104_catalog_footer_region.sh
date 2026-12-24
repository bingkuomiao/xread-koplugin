#!/bin/bash
# TC-242 0.7.110：目录翻页仅刷新右侧章节列表与底栏页码框，不刷左侧书籍信息栏/整条底栏。
CASE_ID="242_07104_catalog_footer_region"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-242 0.7.110 目录翻页局部刷新范围（左侧不刷）"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

cv = read("book/catalog_view")
for token in (
    'local Pager = require("xread.uikit.pager")',
    "Pager.footer(L.screen_w, L.footer_h, self.page, page_count,",
    "self._footer_info_region = Geom:new{",
    "self._footer_arrow_regions = {",
    "if self.page ~= old_page and self._footer_info_region then",
    'Repaint.setDirty(self, "ui", self._footer_info_region)',
    "local list_top_gap = scaled(4)",
    "local list_region = Geom:new{",
    "x = L.left_w + L.divider, y = list_top,",
    "local header_actual_h = right_header:getSize().h",
    "local bottom_line_y = list_top_y + list_body_h",
):
    assert token in cv, "catalog_view 缺少目录局部刷新契约: %s" % token
assert '"(上一页)"' not in cv and '"(下一页)"' not in cv, "目录底栏仍保留旧文字按钮"
assert 'self._page_info_text = footer_bar[2] and footer_bar[2][1]' in cv, "页码未复用 Pager 文本控件"
assert "w = L.screen_w, h = L.footer_h" not in cv, "目录底栏仍在整条/整屏宽度刷新"
assert 'Repaint.setDirty(self, "ui", footer_region)' not in cv, "目录翻页仍刷新整条底栏"
assert "function CatalogView:setPage(new_page, new_order)" in cv
btn = read("uikit/ui_primitives")
assert 'UIManager:widgetRepaint(self, self.dimen.x, self.dimen.y)' in btn, "自定义按钮点击未重绘自身"
assert 'Repaint.setDirty(nil, "ui", self.dimen:copy())' in btn, "自定义按钮点击未按局部区域刷新"
assert 'UIManager:setDirty(self, "ui")' not in btn, "自定义按钮点击仍整窗标脏"
assert "VerticalSpan:new{ width = bottom_gap }" in cv, "左栏底部未与列表底部分割线对齐"
for token in (
    "self._swipe_region = Geom:new{",
    'CatalogSwipe = { GestureRange:new{ ges = "swipe", range = self._swipe_region } }',
    "function CatalogView:onCatalogSwipe(_, ges)",
    'if dir == "west" or dir == "east" then',
    'local step = (dir == "north") and -1 or 1',
    'if self.swipe_reverse == true then step = -step end',
    'local target = (tonumber(self.page) or 1) + step',
):
    assert token in cv, "目录滑动手势契约缺失: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("book/catalog_view", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("07104_catalog_footer_static=1")
PY
[ "$?" -eq 0 ] || fail "0.7.110 目录局部刷新静态契约未通过"

emu_start "home" "catalog_page_inplace_unit"
emu_wait_mark "flow=catalog_page_inplace_unit done" 120
assert_no_fatal
emu_stop
grep -q 'flow=catalog_page_inplace_unit done .*verdict=PASS' "$EMU_LOG" || fail "目录翻页局部刷新流程未通过"
grep -E 'flow=catalog_page_inplace_unit' "$EMU_LOG" | tail -4 | while read -r l; do log "  $l"; done

case_finish
