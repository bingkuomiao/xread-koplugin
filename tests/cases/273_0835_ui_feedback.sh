#!/bin/bash
# TC-273 0.8.35：六项真机 UI 反馈 + 中部呼出区 1/5 -> 1/4 契约
CASE_ID="273_0835_ui_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-273 0.8.35 UI 反馈与呼出区"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

# 1) 翻页管理选项切换只局部刷新两行，不整屏刷
mb = read("xread/panels/menu_builder.lua")
assert "self._screen_rect = Geom:new{" in mb, "ParamRow 未记录屏幕矩形"
st = read("xread/menus/settings.lua")
assert "local ra = page_rows_by_key[prev_key] and page_rows_by_key[prev_key]._screen_rect" in st, "设置页未按行取刷新区域"
assert 'Repaint.setDirty(dialog, Repaint.panel_mode(),' in st, "设置页未走区域局部刷新"

# 2) 首页两处竖条尺寸统一
cards = read("xread/home/cards.lua") + read("xread/home/cards_hero.lua")
layout = read("xread/home/layout.lua") + read("xread/home/layout_dashboard.lua")
assert "local mark_h = UiScale.dp(10, 9, 13)" in cards, "最近阅读竖条未统一固定高度"
assert "local mark_h = UiScale.dp(10, 9, 13)" in layout, "本周阅读竖条未统一固定高度"
assert "local mark_w = UiScale.dp(3, 2, 4)" in cards and "local mark_w = UiScale.dp(3, 2, 4)" in layout, "两处竖条宽度不一致"

# 3/5) 工具栏章号黑色、启用黑/禁用灰不可点、激活加粗
tb = read("xread/uikit/reader_toolbar.lua") + read("xread/uikit/reader_toolbar_content.lua")
assert "COLOR_GRAY_5" not in tb, "章号仍为灰色"
assert "fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY" not in tb, "菜单按钮禁用态仍用深灰"
assert "fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY" in tb, "菜单按钮未统一启用黑/禁用灰"
assert "bold = entry.active == true" in tb, "菜单按钮激活未加粗"
ui = read("xread/reader/reader_toolbar_ui.lua")
assert 'label = _("夜晚"), active = Night.bookNightOn(self)' in ui, "夜晚按钮激活态未绑定"

# 4) 目录管理文案
bs = read("xread/panels/book_settings_panel.lua")
assert '_("上滑翻页"), _("上滑上一页，下滑下一页")' in bs, "目录管理第一项文案未更新"
assert '_("下滑翻页"), _("下滑上一页，上滑下一页")' in bs, "目录管理第二项文案未更新"
assert "上划上一页" not in bs and "下划上一页" not in bs, "仍残留旧目录管理文案"

# 6) 目录项间隔/边框夜间可见
cv = read("xread/book/catalog_view.lua") + read("xread/book/catalog_row.lua")
assert "return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9" in cv, "普通目录项样式未与高对比边框对齐"
assert "bordersize = 1, color = border, radius = scaled(6)" in cv, "普通目录项边框状态异常"
ulayout = read("xread/uikit/layout.lua")
assert "local gap = scaled(5)" in ulayout, "目录行间距未收紧到 5"

# 7) 呼出菜单区域 1/5 -> 1/4
assert "h = 1/5, act = 0" not in ui, "仍残留 1/5 呼出区"
assert "h = 1/4, act = 0" in ui and "y = 3/8" in ui and "y = 5/8" in ui, "中部呼出区未扩为 1/4"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/panels/menu_builder.lua", "xread/menus/settings.lua",
            "xread/home/cards.lua", "xread/home/cards_hero.lua", "xread/home/layout.lua",
            "xread/uikit/reader_light_control.lua",
            "xread/panels/book_settings_panel.lua", "xread/uikit/reader_toolbar.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/uikit/layout.lua",
            "xread/book/catalog_view.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0835_ui_feedback=1")
PY
[ "$?" -eq 0 ] || fail "0.8.35 UI 反馈静态契约未通过"

case_finish