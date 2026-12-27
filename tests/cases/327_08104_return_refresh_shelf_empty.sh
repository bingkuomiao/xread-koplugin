#!/bin/bash
# TC-327 0.8.108：返回首页原地刷新 Hero/最近阅读 + 空目录占位进正文可换源 + 书架返回保留原页
CASE_ID="327_08104_return_refresh_shelf_empty"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-327 0.8.108 首页返回刷新、空目录占位与书架保页契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])
def rd(key): return C.read_text(key, plugin)
meta = (plugin / "_meta.lua").read_text()
assert '"0.8.108"' in meta, "版本号未升级到 0.8.108"
home = rd("home/home_screen")
for token in ("api.refreshHomeOnReturn = function(self, view, page)", "meta_cache:getShelf(nil)",
              "BookFilter.filterReadable(books)", "meta_cache:pickRecent(books",
              "view:update({ hero = SHARED.services.home.heroInfo(self, hb, paths)",
              "shelf_books = BookMap.toShelfBooks(pb, paths), shelf_page = p, shelf_pages = pages, shelf_total = #books }, \"page\"); view:_mark_dirty(\"section\")"):
    assert token in home, "首页返回整页重建契约缺失: " + token
assert "view:updateHero(" not in home and "view:updateSection(" not in home, "首页返回仍走增量图层替换，会丢失中部控制栏/最近阅读"
close = rd("quick/close")
assert "refreshHomeOnReturn(self, view, self._home_shelf_page or 1)" in close, "正文直返首页未触发原地刷新"
assert "local mode = Repaint.home_transition_mode()" in close and "Repaint.home_set_dirty(view, nil, mode)" in close, "正文直返首页未走日间局部/夜间全刷切换"
su = rd("host/shelf_ui")
assert "refreshHomeOnReturn(self, home, self._home_shelf_page or 1)" in su, "书架返首页未触发原地刷新"
assert "Repaint.home_set_dirty(home)" in su, "书架返首页未走统一刷新封装"
assert 'SHARED.runtime:set("shelf_page", page_no)' in su, "书架翻页未写入共享页码"
bv = rd("book/bookshelf_view")
assert 'SHARED.runtime:set("shelf_page", page)' in bv, "showBookshelf 未写入共享页码"
assert 'SHARED.runtime:get("shelf_page") or self._shelf_page or 1' in bv, "openShelf 未优先恢复共享页码"
shared = rd("core/shared")
assert '"shelf_page"' in shared and "runtime = {" in shared, "SHARED.runtime 未登记 shelf_page 字段"
rp = rd("uikit/repaint")
for token in ("local full_pending=false", "if full_pending then mode=M.full_mode() end", "logger.info(\"[XRead][HomePaint] resume mode="):
    assert token in rp, "resume_render 未保留待执行的 full 刷新: " + token
hs = rd("home/home_screen")
assert "view._home_return_cleanup = true" in hs, "返回首页未标记内容区补偿清理"
hvr = rd("home/home_view_refresh")
assert "self._home_return_cleanup and self.content_dimen and self.content_dimen:copy()" in hvr, "返回首页补偿刷新未覆盖中部控制栏内容区"
ob = rd("session/open_book")
assert 'showInfo(self, _("目录为空"))' not in ob, "空目录仍被弹窗拦截"
assert "book._xread_empty_catalog = true" in ob and 'list = { { title = tostring(book.name or _("正文")), url = "" } }' in ob, "空目录未合成占位章节"
assert "_openChapterPrefetched(self, book, list, st)" in ob, "空目录占位未进入正文打开链路"
oc = rd("session/open_chapter")
for token in ("local is_comic = isComic(book) and not book._xread_empty_catalog",
              "if isComic(book) and not book._xread_empty_catalog then",
              "if has_cbz or (isComic(book) and not book._xread_empty_catalog) then",
              "local ph_skip = book._xread_empty_catalog == true",
              "local is_intro_node = (not book._xread_empty_catalog)",
              "local comic = (not filled) and isComic(book) and not book._xread_empty_catalog"):
    assert token in oc, "空目录文本占位契约缺失: " + token
pf = rd("session/prefetch")
assert "if book and book._xread_empty_catalog then doOpen(); return end" in pf, "空目录占位页未跳过网络等待"
print("08104_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.108 首页返回整页重建静态契约未通过"

LUA_TEST="/tmp/xread_shelf_page_runtime.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
package.preload["xread.core.trace"] = function() return { reset = function() end } end
package.path = plugin_root .. "/?.lua;" .. package.path
local shared = dofile(plugin_root .. "/xread/core/shared.lua")
assert(shared.runtime:get("shelf_page") == nil)
shared.runtime:set("shelf_page", 3)
assert(shared.runtime:get("shelf_page") == 3)
print("runtime_shelf_page=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "SHARED.runtime.shelf_page 运行时登记校验未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
