#!/bin/bash
# TC-279 0.8.47：架构第二十九批（open_book/open_chapter 7 个方法服务化）
CASE_ID="279_0841_arch_batch29"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-279 0.8.47 架构第二十九批开书与切章服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY2"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"

ob = read("session/open_book")
oc = read("session/open_chapter")
assert "SHARED.services.open_book = api" in ob, "open_book 服务未挂载"
assert "SHARED.services.open_chapter = api" in oc, "open_chapter 服务未挂载"
for sig in (
    "api._cancelOpenBook = function(self)",
    "api._fetchChapterListAsync = function(self, book, cb)",
    "api.openBook = function(self, book, opts)",
    "api._closeSwitchOverlay = function(self)",
):
    assert sig in ob, "open_book 方法缺失: %s" % sig
for sig in (
    "api._beginChapterSwitch = function(self, book, chapters, index)",
    "api.openAtChapter = function(self, book, chapters, index, after_open, land)",
    "api._watchPlaceholderFill = function(self, book, chapters, index, path, tries)",
):
    assert sig in oc, "open_chapter 方法缺失: %s" % sig

assert ob.count("api._cancelOpenBook(self)") == 3, "open_book 内部取消调用未走服务"
assert "api._fetchChapterListAsync(self, book, function(list)" in ob, "异步拉目录未走服务"
assert oc.count("SHARED.services.open_book._closeSwitchOverlay(self)") == 3, "切章覆盖层关闭未走服务"
assert "api._beginChapterSwitch(self, book, chapters, index)" in oc, "切章内部未走服务"
assert "api.openAtChapter(self, book, chapters, index, nil, \"start\")" in oc, "占位重开未走服务"
assert "api._watchPlaceholderFill(self, book, chapters, index, path, tries + 1)" in oc, "占位填充重试未走服务"

assert "SHARED.services.open_book.openBook(self, hero_book)" in read("home/hero_info")
assert "SHARED.services.open_book.openBook(self, mbook._xread_book)" in read("home/home_screen")
assert "SHARED.services.open_book.openBook(self, mbook._xread_book)" in read("host/shelf_ui")
assert "SHARED.services.open_chapter.openAtChapter(owner, SHARED.session.book, SHARED.session.chapters, target, nil, \"end\")" in read("quick/landing")
assert "SHARED.services.open_chapter.openAtChapter(self, found_book, new_chapters, new_index)" in read("quick/reading_ops")
assert "SHARED.services.open_chapter.openAtChapter(self, book, chapters, index, after_open, land)" in read("session/prefetch")
assert "SHARED.services.open_chapter._beginChapterSwitch(self, book, chapters, i)" in read("host/catalog")
assert "SHARED.services.open_book.openBook(self, " in read("dev/autotest_flows.lua")
assert "SHARED.services.open_chapter.openAtChapter(self, " in read("dev/autotest_flows.lua")
assert "SHARED.services.open_chapter._beginChapterSwitch(self, " in read("dev/autotest_flows.lua")

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))
names = ("_cancelOpenBook", "_fetchChapterListAsync", "openBook", "_closeSwitchOverlay",
         "_beginChapterSwitch", "openAtChapter", "_watchPlaceholderFill")
for name in names:
    assert ("function XRead:%s(" % name) not in ob and ("function XRead:%s(" % name) not in oc, \
        "仍存在 XRead 方法定义: %s" % name
for p in prod:
    text = p.read_text(encoding="utf-8")
    for name in names:
        assert (":" + name + "(") not in text, "%s 残留旧方法式调用: %s" % (p.name, name)

svc = set()
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert {"open_book", "open_chapter"} <= svc and len(svc) >= 27, \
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
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/32"
for name in names:
    assert ("\x27%s\x27" % name) in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/session/open_book.lua", "xread/session/open_chapter.lua",
            "xread/home/hero_info.lua", "xread/home/home_screen.lua",
            "xread/host/shelf_ui.lua", "xread/quick/landing.lua",
            "xread/quick/reading_ops.lua", "xread/session/prefetch.lua",
            "xread/host/catalog.lua", "dev/autotest_boot.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch29_0841=1 xread_methods<=32 edges<=675 services=%d lines=%d" % (len(svc), lines))
PY2
[ "$?" -eq 0 ] || fail "0.8.47 架构第二十九批契约未通过"

case_finish
