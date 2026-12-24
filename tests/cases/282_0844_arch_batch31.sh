#!/bin/bash
# TC-282 0.8.47：架构第三十一批（comic_open 4 个漫画预取/回收/打开方法迁入 SHARED.services.comic_open）
CASE_ID="282_0844_arch_batch31"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-282 0.8.47 架构第三十一批漫画链路服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY2"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"
co = read("feature/cache/comic_open")
cop = read("feature/cache/comic_open_prefetch")
assert "api = SHARED.services.comic_open or api; SHARED.services.comic_open = api" in co, "comic_open 服务未挂载"
assert co.find("local M, api = {}, {}") < co.find("Prefetch.install(XRead, SHARED, api)"), "api 未在预取模块装配前声明"
assert cop.find("function methods.install(XReadArg, SHAREDArg, apiArg)") < cop.find("function api.prefetchChapters"), "预取模块未在安装入口绑定 api"
combined = co + "\n" + cop
sigs = (
    "function api.prefetchChapters(self, book, chapters, from_index, count)",
    "function api.trimCache(self, book, around, force)",
    "function api.extendIfNeeded(self, book, chapters, index, attempt)",
    "function api.downloadAndOpen(self, book, chapters, start_index, after_open)",
)
for sig in sigs:
    assert sig in combined, "方法缺失: " + sig
assert "api.trimCache(self, book, target)" in combined
assert "api.extendIfNeeded(self, book, chapters, index, attempt + 1)" in co
assert "api.prefetchChapters(self, book, chapters, index, 1)" in co
assert "api.prefetchChapters(self, book, chapters, last_ch + 1, batch)" in co
assert "api.prefetchChapters(self, book, chapters, start_index, 1)" in co
assert "api.extendIfNeeded(self, book, chapters, start_index, 0)" in co
assert "BC.SHARED.services.comic_open.trimCache(self, book, opts.first, true)" in read("feature/cache/pack")
assert "SHARED.services.comic_open.trimCache(self, SHARED.session.book, idx, true)" in read("quick/close")
oc = read("session/open_chapter")
assert oc.count("SHARED.services.comic_open.downloadAndOpen(self, book, chapters, index, after_open)") == 2
pf = read("session/prefetch")
assert "SHARED.services.comic_open.prefetchChapters(self, book, chapters, ctarget, 1)" in pf
assert 'SHARED.services.comic_open and type(SHARED.services.comic_open.prefetchChapters) == "function"' in pf
for rel in ("dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    assert "SHARED.services.comic_open.downloadAndOpen(self, " in read(rel), "dev 调用未迁移: " + rel

names = ("_prefetchComicChapters", "trimComicCache", "_comicExtendIfNeeded", "downloadComicAndOpen")
prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))
texts = {p: p.read_text(encoding="utf-8") for p in prod}
for name in names:
    assert ("function XRead:%s(" % name) not in "\n".join(texts.values()), "仍存在 XRead 方法定义: " + name
for p, t in texts.items():
    for name in names:
        assert (":" + name + "(") not in t, "%s 残留旧方法式调用: %s" % (p.name, name)

svc = set()
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "comic_open" in svc and len(svc) >= 29, "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

methods = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/21"
for name in names:
    assert ("'" + name + "'") in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/feature/cache/comic_open.lua", "xread/feature/cache/pack.lua",
            "xread/quick/close.lua", "xread/session/open_chapter.lua",
            "xread/session/prefetch.lua", "dev/autotest_flows.lua",
            "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch31_0844=1 xread_methods<=14 edges<=675 services=%d lines=%d" % (len(svc), lines))
PY2
[ "$?" -eq 0 ] || fail "0.8.47 架构第三十一批契约未通过"

case_finish
