#!/bin/bash
# TC-253 0.8.21：非正文字体样式审计与层级优化契约
CASE_ID="253_0815_typography"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-253 0.8.21 非正文字体样式层级"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path

root = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, root)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"

fp = read("xread/panels/form_panel.lua")
row = fp[fp.index("local function makeFieldRow"):fp.index("function FieldRow:onTap")]
assert "text = self.label, face = face_row, bold = true" in row, "表单标签未加粗建立字段名层级"
assert row.count("fgcolor = Blitbuffer.COLOR_BLACK") >= 2, "表单标签与取值未保持纯黑"
assert "fgcolor = Blitbuffer.COLOR_GRAY," not in fp, "表单说明文字仍用浅灰 #AAA"
assert "fgcolor = Blitbuffer.COLOR_GRAY_6," in fp, "表单说明文字未统一到可读灰 #666"

cat = read("xread/book/catalog_view.lua")
row = read("xread/book/catalog_row.lua")
assert "local emphasis = is_cur or is_focus or is_active" in row, "已缓存章节仍被加粗"
assert "bold = emphasis, fgcolor = no_fg" in row or "bold = emphasis" in row, "已缓存章标题仍被加粗"
cover = cat[cat.index("text = _(\"无封面\")"):][:240]
assert "COLOR_GRAY_B" not in cover, "无封面占位字仍用极浅灰"
assert "fgcolor = Blitbuffer.COLOR_DARK_GRAY" in cover, "无封面占位字未改为可读灰"

cards = read("xread/home/cards.lua")
hero_cards = read("xread/home/cards_hero.lua")
cards_all = cards + hero_cards
assert "muted     = Blitbuffer.COLOR_BLACK" in cards, "首页辅助信息未统一为纯黑"
assert "{ text = author_line, fgcolor = Blitbuffer.COLOR_BLACK }" in hero_cards, "Hero 作者行未统一为纯黑"
assert "{ text = origin_line, fgcolor = Blitbuffer.COLOR_BLACK }" in hero_cards, "Hero 元信息未统一为纯黑"
assert "info_line(row.text, rows_bottom, false, row.fgcolor)" in hero_cards, "Hero 详情行仍粗体"
assert "bold=false,fgcolor=Blitbuffer.COLOR_BLACK,halign='center'" in hero_cards, "经典首页星期行未统一为纯黑"
assert "Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY" not in cards_all, "首页禁用按钮仍有灰色字"

lay = read("xread/home/layout.lua") + read("xread/home/layout_dashboard.lua")
assert "bold = false, alignment = \"center\", halign = \"center\", fgcolor = Blitbuffer.COLOR_BLACK" in lay
assert "fgcolor = Blitbuffer.COLOR_GRAY_3" not in lay, "首页仍有灰字"
assert lay.count("bold = false") >= 4, "首页时钟日期/星期/仪表盘辅助行字重未减负"
assert "COLOR_GRAY_5" not in lay and "COLOR_GRAY_6" not in lay, "首页仪表盘仍有偏浅灰字"
stats = read("xread/book/reading_stats.lua") + read("xread/book/reading_stats_data.lua")
assert "COLOR_GRAY_6" not in stats and "COLOR_GRAY_5" not in stats, "阅读记录页仍有偏浅灰字"
assert "Tokens.tf(\"dash.caption\"), {\n                bold = false" in lay, "仪表盘说明行仍粗体"

tb = read("xread/uikit/reader_toolbar.lua") + read("xread/uikit/reader_toolbar_content.lua")
assert tb.count("COLOR_BLACK or Blitbuffer.COLOR_GRAY") >= 6, "正文工具栏禁用态未保持 #AAA 灰"
assert "COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY" not in tb, "正文工具栏禁用态仍残留旧 #888"
assert "fgcolor = Blitbuffer.COLOR_GRAY_5" not in tb, "工具栏章节位置文字仍为旧次级灰"
assert "location_box=Ui.text(location_text, middle_w, height," in tb and "fgcolor = Blitbuffer.COLOR_BLACK})" in tb, "工具栏章节位置未保持纯黑高对比"

for rel in ("xread/panels/more_panel.lua", "xread/menus/server.lua"):
    s = read(rel)
    assert "fgcolor = Blitbuffer.COLOR_GRAY," not in s, f"{rel} 仍有 #AAA 说明文字"
    assert "COLOR_GRAY_6" in s, f"{rel} 说明文字未统一到 #666"

dc = read("xread/uikit/dialog_card.lua")
assert "addLines(self.note, face_note, false, Blitbuffer.COLOR_GRAY_5)" in dc, "弹窗说明文字未降为次级灰"
assert "local function addLines(str, face, bold, fgcolor)" in dc, "弹窗说明文字颜色参数未打通"

fs = read("xread/uikit/full_shelf_view.lua")
assert "COLOR_GRAY_6" in fs and "COLOR_DARK_GRAY" not in fs, "独立书架作者/数量仍偏浅"

pin = read("xread/panels/pinlock_screen.lua")
assert "self.status_tw = TextWidget:new{ text = self.status_text, face = Font:getFace(\"cfont\", 16), bold = false,\n        fgcolor = Blitbuffer.COLOR_GRAY_6" in pin, "锁屏状态提示未统一到 #666"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/panels/form_panel.lua", "xread/panels/more_panel.lua",
            "xread/panels/pinlock_screen.lua", "xread/menus/server.lua",
            "xread/home/cards.lua", "xread/home/layout.lua",
            "xread/book/catalog_view.lua", "xread/book/catalog_row.lua", "xread/uikit/dialog_card.lua",
            "xread/uikit/full_shelf_view.lua", "xread/uikit/reader_toolbar.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("typography=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 字体层级契约未通过"

case_finish