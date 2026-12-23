#!/bin/bash
# TC-76 剩余三套弹层迁移（0.6.212）
# 断言：快捷面板、目录页、阅读工具栏的 show/close 都走 Overlay；
# Overlay 保留工具栏 fast 首帧参数；不再各自直接 UIManager:show/Repaint.close。
CASE_ID="76_overlay_remaining_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-76 剩余三套弹层迁移"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

quick = read("xread/reader/quick_panel.lua")
ui = read("xread/reader/reader_toolbar_ui.lua")
toolbar = read("xread/uikit/reader_toolbar.lua")
main = read("main.lua")
# 0.6.287：目录页入口已从 main 搬到 xread/host/catalog.lua，弹层断言改指该文件
catalog = read("xread/host/catalog.lua")
overlay = read("xread/uikit/overlay.lua")

# 快捷面板：关闭走 Overlay，show 也不再直接 UIManager:show(panel)
assert 'Overlay.close(self, { channel = "quick_panel" })' in quick
qclose = quick[quick.find("function QuickPanel:close"):][:260]
assert "Repaint.close(self)" not in qclose, "QuickPanel.close 仍直接 Repaint.close"
assert 'Overlay.show(panel, {' in ui and 'channel = "quick_panel"' in ui
assert "UIManager:show(panel)" not in ui, "快捷面板仍直接 UIManager:show"

# 阅读工具栏：show/close 走 Overlay，保留 fast 首帧
assert 'channel = "toolbar"' in toolbar
assert "Overlay.show" in toolbar and "Overlay.close(self, { channel = \"toolbar\" })" in toolbar
assert "show_mode = rt" in toolbar, "工具栏丢失 fast 刷新参数"

# 目录页：阅读器与书架两个入口都走 Overlay（入口已在 host/catalog.lua）
assert 'channel = "catalog"' in catalog
assert 'Overlay.show(view, { channel = "catalog"' in catalog
assert "UIManager:show(view)" not in catalog, "目录页仍直接 UIManager:show"
assert "UIManager:close(self._catalog_view)" not in catalog, "目录页仍直接 UIManager:close"

# Overlay 本身支持 show_mode/show_dimen
assert "opts.show_mode" in overlay and "opts.show_dimen" in overlay
assert "local show_dimen = opts.show_dimen" in overlay
assert "UIManager:show(widget, opts.show_mode, show_dimen)" in overlay
print("overlay_remaining=3")
PY
[ "$?" -eq 0 ] || fail "剩余弹层未完成迁移"

for f in xread/reader/quick_panel.lua xread/reader/reader_toolbar_ui.lua xread/uikit/reader_toolbar.lua xread/uikit/overlay.lua main.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
