#!/bin/bash
# TC-145 0.6.274 两条现场问题契约
# #1 书架每页 16 张：页范围 / 封面尺寸必须与视图同源，最后一行也要进封面队列
# #2 目录行三态局部刷新的脏区几何必须按真实行高递推（原来多乘了 gap，灰块被裁成半条）
CASE_ID="145_274_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-145 0.6.274 整改契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 274), f"版本号低于 0.6.274：{ver}"

# ---- #1 书架几何同源 ----
lay = read("xread/uikit/layout.lua")
assert "function M.miui_shelf(num_books, mode)" in lay, "缺少 MiuiShelf 布局入口"
assert "page_size = columns * rows" in lay, "miui_shelf 没有给出每页张数"
assert "cover_w = cover_w, cover_h = cover_h" in lay, "miui_shelf 没给封面尺寸"

# 0.6.279：旧版书架入口已删，满屏书架几何只剩 Layout.miui_shelf 一条
assert not __import__("xread_contract").resolve_path("xread/shelf_grid.lua", root).exists(), "旧版书架文件仍在包里"

fsv = read("xread/uikit/full_shelf_view.lua")
assert "local L = Layout.miui_shelf(#(self.opts.books or {}), self.opts.layout_mode)" in fsv, \
    "书架视图没有用统一几何"
assert "function GridShelfWidget:updateItem(index, book)" in fsv, "缺少单卡刷新 updateItem"
assert "self._cards[slot + 1] = {" in fsv, "没有记录每格坐标，单卡刷新无法定位"

bsv = read("xread/book/bookshelf_view.lua")
assert "Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))" in bsv, "书架页切页没有跟随布局设置"

# 0.6.286：书架九宫格与目录已搬进 xread/host/，页范围计算跟着走
main = read("main.lua")
hostui = read("xread/host/shelf_ui.lua") + read("xread/host/catalog.lua")
assert hostui.count("Layout.miui_shelf(#books, shelf_mode)") >= 2, "书架/目录的页范围没有跟随布局模式"
assert "local perpage = tonumber(view.perpage) or layout.page_size" in hostui, \
    "首屏封面队列没有按视图实际 perpage 取范围"

cc = read("xread/cache/cover_cache.lua")
assert "function CoverCache:bestPathFor(book, max_w, max_h)" in cc, "缺少 bestPathFor"
assert "return self:anyPathFor(book)" in cc, "bestPathFor 没有退到任意尺寸缓存"

cp = read("xread/cache/cover_pipeline.lua")
assert cp.count("bestPathFor(") >= 3, "封面链路还有地方只查精确尺寸"
assert "view:updateItem(item.i, miui_books[item.i])" in cp, \
    "补到一张封面仍整页重建（就是「反复加载」的观感来源）"
assert "Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))" in cp, "后台封面重试循环没有跟随布局设置"

# ---- #2 目录脏区几何 ----
cat = read("xread/book/catalog_view.lua")
refresh = cat[cat.index("function CatalogView:_refreshCacheRows()"):]
refresh = refresh[:2600]
assert "(idx - 1) * L.row_h" in refresh, "脏区 y 没有按真实行高递推"
assert "(L.row_h + L.gap)" not in refresh, "脏区 y 仍在多乘 gap（灰块会被裁成半条）"

print("contracts OK: 1/2 均已落地")
PY

[ $? -eq 0 ] || fail "0.6.274 契约不满足"

# ---- 运行时 ①：54 本书 → 每页 16 张，末格可单刷，跨页下标必须被拒 ----
EMU_TIMEOUT=300 emu_start "home" "shelf_cover_page_unit"
emu_wait_mark "flow=shelf_cover_page_unit done" 150 || fail "没有分页单元输出"
emu_settle 1
assert_no_fatal

line=$(grep -m1 'shelf_cover_page_unit done' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "缺少 shelf_cover_page_unit 结果行"
fi
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "分页单元未通过"
echo "$line" | grep -qE 'perpage=16 layout=16' || fail "每页张数不是 16，或布局未同源"
echo "$line" | grep -q 'cards=16' || fail "本页卡片数不是 16"
echo "$line" | grep -q 'off=false' || fail "跨页下标没有被拒绝"

# ---- 运行时 ②：目录第 8 行变「已缓存」→ 脏区必须正好是这一行 ----
EMU_TIMEOUT=300 emu_start "home" "catalog_row_dirty_unit"
emu_wait_mark "flow=catalog_row_dirty_unit done" 150 || fail "没有目录脏区单元输出"
emu_settle 1
assert_no_fatal

line2=$(grep -m1 'catalog_row_dirty_unit done' "$EMU_LOG" 2>/dev/null)
if [ -z "$line2" ]; then
    fail "缺少 catalog_row_dirty_unit 结果行"
fi
log "  $line2"
echo "$line2" | grep -q 'verdict=PASS' || fail "目录脏区单元未通过：$line2"

case_finish
