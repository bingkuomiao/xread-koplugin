#!/bin/bash
# TC-327 0.8.112：清理 0.8.104~0.8.109 猜测性返回首页重建/整区补刷/共享页码镜像；保留空目录占位修复
CASE_ID="327_08104_return_refresh_shelf_empty"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-327 0.8.112 返回首页清理契约与空目录占位"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])
def rd(key): return C.read_text(key, plugin)
meta = rd("_meta")
assert re.search(r'version = "\d+\.\d+\.\d+"', meta), "版本号格式异常"
home = rd("home/home_screen")
assert "refreshHomeOnReturn" not in home, "返回首页重建新实例的猜测 API 未清理"
assert "返回首页改为重建全新 Home 实例" not in home, "返回首页重建猜测注释未清理"
assert "api.refreshHomeOnReturn" not in home, "home_screen 仍残留刷新重建 API"
close = rd("quick/close")
assert "refreshHomeOnReturn" not in close, "正文直返首页仍在调用重建 API"
assert "rebuilt=true" not in close and "cards=" not in close, "正文直返首页残留猜测诊断字段"
assert "Repaint.home_set_dirty(view, nil, mode)" in close, "正文直返首页未走统一刷新封装"
su = rd("host/shelf_ui")
assert "refreshHomeOnReturn" not in su, "书架返首页仍在调用重建 API"
assert 'SHARED.runtime:set("shelf_page"' not in su, "书架返首页仍在写共享页码镜像"
assert "Repaint.home_set_dirty(home, nil, Repaint.home_shelf_transition_mode())" in su, "书架返首页未走统一刷新封装"
bv = rd("book/bookshelf_view")
assert 'SHARED.runtime:set("shelf_page"' not in bv and 'SHARED.runtime:get("shelf_page")' not in bv, "书架仍依赖已删除的共享页码镜像"
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, cached)" in bv, "openShelf 缓存路径未恢复实例页码"
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, books_f, true)" in bv, "openShelf 网络路径未恢复实例页码"
shared = rd("core/shared")
assert '"shelf_page"' not in shared, "SHARED.runtime 仍登记已删除的 shelf_page 字段"
hv = rd("home/home_view_refresh")
assert "_home_return_cleanup" not in hv, "首页返回整内容区补刷猜测逻辑未清理"
assert "local clean_region=region:copy()" in hv, "首页 section 清理区域未恢复原逻辑"
rp = rd("uikit/repaint")
for token in ("local full_pending=false", "if full_pending then mode=M.full_mode() end"):
    assert token in rp, "resume_render 未保留待执行的 full 刷新: " + token
assert "[XRead][HomePaint] resume mode=" not in rp, "resume_render 仍残留临时诊断日志"
ob = rd("session/open_book")
assert 'showInfo(self, _("目录为空"))' not in ob, "空目录仍被弹窗拦截"
assert "book._xread_empty_catalog = true" in ob and 'list = { { title = tostring(book.name or _("正文")), url = "" } }' in ob, "空目录未合成占位章节"
assert "_openChapterPrefetched(self, book, list, st)" in ob, "空目录占位未进入正文打开链路"
oc = rd("session/open_chapter")
for token in ("local is_comic = isComic(book) and not book._xread_empty_catalog",
              "guard(function() SHARED.services.comic_landing._armComicLanding(self, index, land) end)",
              "if (has_cbz and not novel_forced) or (isComic(book) and not book._xread_empty_catalog) then",
              "local ph_skip = book._xread_empty_catalog == true",
              "local is_intro_node = (not book._xread_empty_catalog)",
              "local comic = (not filled) and isComic(book) and not book._xread_empty_catalog"):
    assert token in oc, "空目录文本占位契约缺失: " + token
pf = rd("session/prefetch")
assert "if book and book._xread_empty_catalog then doOpen(); return end" in pf, "空目录占位页未跳过网络等待"
print("08104_static=1")
PY
[ "$?" -eq 0 ] || fail "返回首页清理/空目录占位静态契约未通过"

case_finish
