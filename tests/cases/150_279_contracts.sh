#!/bin/bash
# TC-150 0.6.279：分页条唯一实现、封面唯一实现、旧版书架删除
CASE_ID="150_279_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-150 0.6.279 分页/封面收敛与旧书架删除"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 279), f"版本号低于 0.6.279：{ver}"

# ---------- ① 分页条只有一份实现 ----------
pager = read("xread/uikit/pager.lua")
for fn in ("function M.avail(", "function M.arrowWidth(", "function M.footer("):
    assert fn in pager, f"pager.lua 缺 {fn}"
assert "page < pages" in pager, "分页条没有末页判据"
# 0.6.282：页脚装配已迁到 xread/home/layout.lua
view = read("xread/home/home_view.lua") + read("xread/home/layout.lua")
assert "Pager.footer(" in view, "首页没走 pager"
assert view.count("show_page = false") >= 2, "首页两处调用点没有关掉页码"
assert '"‹"' not in view and '"›"' not in view, "首页仍在自己画箭头"
shelf = read("xread/uikit/full_shelf_view.lua")
assert "Pager.footer(" in shelf, "书架没走 pager"
assert '"‹"' not in shelf and '"›"' not in shelf, "书架仍在自己画箭头"
assert "Tokens.tf(\"grid.pager\")" not in shelf, "书架的页码文案没进 pager"
for rel in ("xread/home/home_view.lua", "xread/uikit/full_shelf_view.lua"):
    t = read(rel)
    assert "math.floor(Screen:getWidth() * 0.20)" not in t, f"{rel} 仍在自算箭头宽度"

# ---------- ② 封面只有一份实现 ----------
prim = read("xread/uikit/ui_primitives.lua")
assert "function M.cover(" in prim, "ui_primitives 缺 cover"
assert "Tokens.rd(\"md\", 5, 13)" in prim, "封面的圆角不再在唯一实现里"
assert "cover_cache_limit()" in prim, "封面没有按内存策略决定是否进本地封面缓存"
# 0.6.282：首页卡片构建器搬到 xread/home/cards.lua，封面入口跟着走
hv = read("xread/home/cards.lua")
assert "Prims.cover(" in hv and "ImageWidget:new" not in hv.split("local function image_widget")[0], \
    "首页仍在自建封面 ImageWidget"
fs = read("xread/uikit/full_shelf_view.lua")
assert "Prims.cover(" in fs, "书架没走 Prims.cover"
assert "RoundedImage:new" not in fs, "书架仍在自建圆角封面容器"

# ---------- ③ 旧版书架彻底删除 ----------
assert not __import__("xread_contract").resolve_path("xread/shelf_grid.lua", root).exists(), "shelf_grid.lua 仍在包里"
for rel in ("xread/book/bookshelf_view.lua", "xread/cache/cover_pipeline.lua", "xread/feature/feature_home.lua",
            "xread/home/home_screen.lua", "main.lua"):
    t = read(rel)
    assert "shelf_grid" not in t.replace("旧版书架（shelf_grid.lua）已删除", "") \
        .replace("旧版书架视图（xread/shelf_grid.lua）已删除", "") \
        .replace("Layout.shelf_grid", ""), f"{rel} 仍引用 shelf_grid"
    assert "GridShelf." not in t, f"{rel} 仍调 GridShelf"
assert "XREAD_SHELF_LEGACY" not in read("xread/book/bookshelf_view.lua"), "旧版回退开关仍在"
assert "function XRead:showShelfGrid" not in read("xread/cache/cover_pipeline.lua"), "showShelfGrid 仍在"
layout = read("xread/uikit/layout.lua")
assert "function M.shelf(" in layout and "function M.miui_shelf(" in layout, "布局入口丢了"

print("contracts_279=1")
PY
[ "$?" -eq 0 ] || fail "0.6.279 静态契约未通过"

# 运行时：书架封面/分页走同一条链路后仍能建出整页
EMU_TIMEOUT=340 emu_start "home" "shelf_cover_page_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=shelf_cover_page_unit done" 150
emu_settle 3
assert_no_fatal
line=$(grep -m1 'flow=shelf_cover_page_unit done' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 shelf_cover_page_unit 标记"
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "书架整页构建自判不是 PASS"
echo "$line" | grep -q 'perpage=16' || fail "每页本数不是 16（布局漂了）"

case_finish
