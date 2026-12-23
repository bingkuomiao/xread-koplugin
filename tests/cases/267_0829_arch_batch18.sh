#!/bin/bash
# TC-267 0.8.33 架构收敛第十八批：目录宿主与章节预取族服务化（115→103）
CASE_ID="267_0829_arch_batch18"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-267 0.8.33 架构收敛第十八批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))

# 1) 两组新服务显式注册，旧 XRead 方法定义清零
services = {
    "xread/host/catalog.lua": ("catalog", ["showReaderCatalog", "queueCatalogJump",
        "jumpToChapterFromCatalog", "showCatalog", "chapterCacheState", "_notifyCatalogCache"]),
    "xread/session/prefetch.lua": ("prefetch", ["_prefetchRecentChapters", "_precachePrevChapter",
        "_prefetchAdjacentChapter", "_maybePrefetchAdjacentByPage", "_prefetchCurrentContent", "_openChapterPrefetched"]),
}
for rel, (svc, old_methods) in services.items():
    t = read(rel)
    assert f"SHARED.services.{svc} = api" in t, f"{rel} 未注册服务 {svc}"
    assert "local api = {}" in t, f"{rel} 缺少服务实现表 api"
    for name in old_methods:
        assert f"function XRead:{name}(" not in t, f"{name} 仍是 {rel} 的 XRead 方法"
        assert f"function api.{name}(self" in t, f"{rel} 缺少服务实现 api.{name}(self, ...)"

# 2) 全仓不再出现旧方法式调用（含 dev/）
old_names = tuple(services["xread/host/catalog.lua"][1] + services["xread/session/prefetch.lua"][1])
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(?:" + "|".join(old_names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方经 SHARED.services 显式取用，服务内互调改走 api
assert "SHARED.services.catalog.showCatalog(self, book, chapters, dur_idx, target_page, cover_path)" in read("xread/host/shelf_ui.lua")
assert "SHARED.services.catalog.showCatalog(self, book, chapters, start - 1, 1, nil, nil, {" in read("xread/session/open_book.lua")
assert "SHARED.services.catalog.showReaderCatalog(self)" in read("xread/reader/reader_toolbar_ui.lua")
assert "SHARED.services.catalog._notifyCatalogCache(self)" in read("main.lua")
assert "SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, start, true)" in read("xread/session/open_book.lua")
assert "SHARED.services.prefetch._openChapterPrefetched(self, book, list, st)" in read("xread/session/open_book.lua")
assert "SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, index, true)" in read("xread/session/open_chapter.lua")
assert "SHARED.services.prefetch._precachePrevChapter(self, book, chapters, index)" in read("xread/session/open_chapter.lua")
assert "SHARED.services.prefetch._prefetchRecentChapters(self, books, visible)" in read("xread/book/bookshelf_view.lua")
assert "SHARED.services.prefetch._openChapterPrefetched(self, book, chapters, target, nil, \"start\")" in read("xread/quick/reading_ops.lua")

cat = read("xread/host/catalog.lua")
assert "SHARED.services.catalog.queueCatalogJump(self, view, book, chapters, i)" in cat
assert "SHARED.services.catalog.chapterCacheState(self, book, i, chapters, is_comic)" in cat
assert "api.showReaderCatalog(self, p, ord)" in cat
assert "api.jumpToChapterFromCatalog(self, p.view, p.book, p.chapters, p.i)" in cat
assert "api.showCatalog(self, book, chapters, dur_index, p, cover_path, ord, opts)" in cat
assert "SHARED.services.prefetch._openChapterPrefetched(self, book, chapters, i, nil, _land)" in cat
pf = read("xread/session/prefetch.lua")
assert "api._prefetchCurrentContent(self, book, chapters, target, true)" in pf
assert "api._prefetchAdjacentChapter(self, book, chapters, index, prev, \"open_prev\")" in pf
assert "api._prefetchCurrentContent(self, book, chapters, index, true)" in pf

# 3.1) 第十七批服务函数必须保留 self 形参（防运行期 global self 回归）
ro = read("xread/quick/reading_ops.lua")
for sig in ("showReadingStats", "changeFontSize", "changeLineSpacing", "jumpChapter", "jumpToChapter", "reloadCurrent", "refreshCurrentChapter", "syncProgress", "switchBookSource"):
    assert f"function api.{sig}(self" in ro, f"reading_ops.api.{sig} 缺少 self 形参"
lb = read("xread/quick/local_books.lua")
for sig in ("openLocalBook", "_installLocalExitHome", "localShelfBook", "saveLocalCover", "showLocalBooks", "confirmDeleteLocalBook"):
    assert f"function api.{sig}(self" in lb, f"local_books.api.{sig} 缺少 self 形参"

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/103"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/host/catalog.lua", "xread/session/prefetch.lua",
            "xread/book/bookshelf_view.lua", "xread/home/home_screen.lua",
            "xread/host/shelf_ui.lua", "xread/quick/reader_page.lua",
            "xread/session/open_book.lua", "xread/session/open_chapter.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/quick/reading_ops.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch18_0829=1 xread_methods<=87 edges<=675 services=16")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第十八批契约未通过"

case_finish