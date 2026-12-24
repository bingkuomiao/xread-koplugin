#!/bin/bash
# TC-278 0.8.47：架构第二十八批（quick/close 4 个关书方法与 reader_toolbar_ui 4 个工具栏 UI 方法服务化）
CASE_ID="278_0840_arch_batch28"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-278 0.8.47 架构第二十八批关书与工具栏服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"

cl = read("quick/close")
assert "SHARED.services.reader_close = api" in cl, "reader_close 服务未挂载"
for sig in (
    "api.releaseReadingState = function(self, reason, force)",
    "api._commitReadProgress = function(self)",
    "api.closeBookToShelf = function(self)",
    "api.closeBookToHome = function(self, direct)",
):
    assert sig in cl, "reader_close 方法缺失: %s" % sig
assert "api.releaseReadingState(self, \"close_book\", true)" in cl, "onCloseDocument 未走服务落盘"
assert "api._commitReadProgress(self)" in cl, "关书进度未走服务入口"

ui = read("reader/reader_toolbar_ui")
assert "SHARED.services.toolbar_ui = ui_api" in ui, "toolbar_ui 服务未挂载"
for sig in (
    "ui_api._plateTapOpenMenu = function(self)",
    "ui_api._flushPlateTapPending = function(self)",
    "ui_api.showMiuiToolbar = function(self)",
    "ui_api.showQuickPanel = function(self)",
):
    assert sig in ui, "toolbar_ui 方法缺失: %s" % sig
assert "SHARED.services.toolbar_ui.showQuickPanel" in ui, "工具栏补弹检查未改服务入口"

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))
names = ("releaseReadingState", "_commitReadProgress", "closeBookToShelf", "closeBookToHome",
         "_plateTapOpenMenu", "_flushPlateTapPending", "showMiuiToolbar", "showQuickPanel")
for name in names:
    assert ("function XRead:%s(" % name) not in cl and ("function XRead:%s(" % name) not in ui, \
        "仍存在 XRead 方法定义: %s" % name
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(" + "|".join(names) + r")\s*\(")
for p in prod:
    m = pat.search(p.read_text(encoding="utf-8"))
    assert not m, "%s 残留旧方法式调用: %s" % (p.name, m.group(0))

assert "SHARED.services.reader_close.releaseReadingState, self, \"open_shelf\", true" in read("book/bookshelf_view")
assert 'SHARED.services.reader_close.releaseReadingState(self, "open_home", true)' in read("feature/feature_home")
assert "SHARED.services.toolbar_ui._plateTapOpenMenu(self)" in read("feature/cache/comic_open")
assert "SHARED.services.toolbar_ui._plateTapOpenMenu(self)" in read("session/open_book")
assert "SHARED.services.reader_close.closeBookToHome(self)" in read("quick/local_books")
assert "SHARED.services.toolbar_ui._flushPlateTapPending(self)" in read("quick/reader_page")
flows = read("dev/autotest_flows.lua")
assert "SHARED.services.toolbar_ui.showQuickPanel(self)" in flows
assert "SHARED.services.reader_close.closeBookToHome(self, true)" in flows
assert "SHARED.services.toolbar_ui.showMiuiToolbar(p)" in flows
assert "SHARED.services.reader_close.releaseReadingState(plugin," in read("dev/autotest_home_flow.lua")

svc = set()
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert {"reader_close", "toolbar_ui"} <= svc and len(svc) >= 25, \
    "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

methods = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/39"
for name in ("releaseReadingState", "_commitReadProgress", "closeBookToShelf", "closeBookToHome",
             "_plateTapOpenMenu", "_flushPlateTapPending", "showMiuiToolbar", "showQuickPanel"):
    assert ("'%s'" % name) in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/quick/close.lua", "xread/reader/reader_toolbar_ui.lua",
            "xread/book/bookshelf_view.lua", "xread/feature/feature_home.lua",
            "xread/feature/cache/comic_open.lua", "xread/quick/local_books.lua",
            "xread/quick/reader_page.lua", "xread/session/open_book.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch28_0840=1 xread_methods<=39 edges<=675 services=25 lines=%d" % lines)
PY
[ "$?" -eq 0 ] || fail "0.8.47 架构第二十八批契约未通过"

case_finish