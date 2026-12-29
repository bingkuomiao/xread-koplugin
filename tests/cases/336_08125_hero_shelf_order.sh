#!/bin/bash
# TC-336 0.8.125 Hero / 我的书架最近阅读排序
# 背景：v0.8.124 真机打开漫画/小说直返首页走复用 HomeWidget，Hero 与书架首项仍是旧快照；
#       点击 Hero 刷新只更新 Hero 卡，书架区域不刷新；静默排序先清 order_dirty 再合并会导致本地置顶被服务端顺序覆盖。
# 断言：复用时检测快照过期并原位刷新 Hero+书架；刷新按钮复用同链路；静默排序先合并后清脏。
CASE_ID="336_08125_hero_shelf_order"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-336 0.8.125 Hero/书架最近阅读排序"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

# 1) 首页直返复用：检测 Hero/书架快照与 last_book_url、本地书架首项是否一致，过期则原位刷新
cl = read("quick/close")
home = cl[cl.index("api.closeBookToHome = function(self, direct)"):]
assert "local reuse_home = direct == true and home_before_shown and true or false" in home, "首页直返缺少存活首页复用判定"
assert "local reuse_refresh = false" in home, "复用路径未检测快照是否过期"
assert 'SHARED.services.settings_log.getSetting(self, "last_book_url", "")' in home, "复用路径未读取 last_book_url"
assert "hero0_url ~= tostring(last_url)" in home, "复用路径未比较 Hero 与最近阅读"
assert "page_top_url ~= top_url" in home, "复用路径未比较书架首项与本地缓存首项"
assert "SHARED.services.home.refreshHomeInPlace(self, view, self._home_shelf_page or 1)" in home, "复用路径未原位刷新 Hero/书架"
assert home.index("local reuse_refresh = false") < home.index("if reuse_home then")

# 2) 原位刷新：只更新 Hero 与书架区域，不关闭重建首页
hs = read("home/home_screen")
assert "api.refreshHomeInPlace = function(self, view, page)" in hs, "缺少 refreshHomeInPlace"
seg = hs[hs.index("api.refreshHomeInPlace = function"):hs.index("api.showHome = function")]
for token in ("BookFilter.filterReadable(books)", "pickRecent(books, last_url)",
              "view:updateSection({", "shelf_books = miui_books", "view:updateHero(hero)",
              "self._shelf_books = books"):
    assert token in seg, "refreshHomeInPlace 缺关键步骤: " + token
assert "showHome(" not in seg and "MiuiHome.show" not in seg, "refreshHomeInPlace 不应关闭重建整页"

# 3) Hero 刷新按钮：走同一条原位刷新链路，同时刷新 Hero 与书架
fh = read("feature/feature_home")
pr = fh[fh.index("api.refreshRecentBook = function"):fh.index("local function _enterXReadMenuLevel")]
assert "SHARED.services.home.refreshHomeInPlace(self, hv, self._home_shelf_page or 1)" in pr, "刷新按钮未刷新书架区域"
assert "MiuiHome.update_hero(hero)" not in pr, "刷新按钮仍只更新 Hero"

# 4) 静默排序：先按本地脏顺序合并，再清除 order_dirty
hsm = read("feature/home_sync")
fin = hsm[hsm.index("local function finish(ok, data)"):hsm.index("local pid = Subproc.start")]
i_merge = fin.index("meta:putShelf(meta:mergeShelf(data.books, current) or data.books)")
i_clear = fin.index("meta:clearOrderDirty()")
assert i_merge < i_clear, "静默排序仍先清脏标记再合并，会丢失本地置顶顺序"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("quick/close", "home/home_screen", "feature/feature_home", "feature/home_sync"):
    path = C.resolve_path(key, plugin)
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % path],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08125_hero_shelf_order_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.125 Hero/书架排序静态契约未通过"

case_finish
