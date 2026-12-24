#!/bin/bash
# TC-277 0.8.39：架构第二十七批（feature_home 8 个首页方法迁入 SHARED.services.home）
CASE_ID="277_0839_arch_batch27"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-277 0.8.39 架构第二十七批首页服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"

fh = read("feature/feature_home")
assert "SHARED.services.home = api" in fh, "home 服务未挂载"
for name, sig in (
    ("openHome", "api.openHome = function(self)"),
    ("rebuildHomeNow", "api.rebuildHomeNow = function(self)"),
    ("refreshHomeIfOpen", "api.refreshHomeIfOpen = function(self)"),
    ("refreshRecentBook", "api.refreshRecentBook = function(self)"),
    ("openReaderMenuFromHome", "api.openReaderMenuFromHome = function(self)"),
    ("syncProgressFromHome", "api.syncProgressFromHome = function(self, opts)"),
    ("searchAndAddBook", "api.searchAndAddBook = function(self)"),
    ("buildHomeActions", "api.buildHomeActions = function(self)"),
):
    assert sig in fh, "首页服务方法缺失: %s" % name
old_defs = ("openHome", "_rebuildHomeNow", "_refreshHomeIfOpen", "refreshRecentBook",
            "openReaderMenuFromHome", "syncProgressFromHome", "searchAndAddBook", "buildHomeActions")
for name in old_defs:
    assert "function XRead:%s(" % name not in fh, "feature_home 仍有 XRead 方法: %s" % name

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))
pat = re.compile(r"(?:self|XRead):(?:_rebuildHomeNow|_refreshHomeIfOpen|refreshRecentBook|openReaderMenuFromHome|syncProgressFromHome|searchAndAddBook|buildHomeActions|openHome)\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), "%s 残留旧 XRead 方法式调用" % p.name

assert "SHARED.services.home.openHome(self)" in read("main")
assert "SHARED.services.home.openHome(self)" in read("menus/update")
assert "SHARED.services.home.refreshHomeIfOpen(self)" in read("net/backend")
assert "Shared.services.home.refreshHomeIfOpen(self)" in read("menus/account")
assert "SHARED.services.home.openReaderMenuFromHome(self)" in read("menus/more")
assert "SHARED.services.home.buildHomeActions(self)" in read("home/home_screen")
assert "function M.build(self, hero_book, cover_paths, SHARED)" in read("home/hero_info")
assert "SHARED.services.home.refreshRecentBook(self)" in read("home/hero_info")
assert "HeroInfo.build(self, hero_book, cover_paths, SHARED)" in read("feature/feature_home")

svc = set()
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "home" in svc and len(svc) >= 23, "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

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

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/feature/feature_home.lua", "xread/home/hero_info.lua",
            "xread/home/home_screen.lua", "xread/menus/update.lua", "xread/net/backend.lua",
            "xread/feature/cache/remove.lua", "xread/host/shelf_ui.lua", "xread/menus/account.lua",
            "xread/menus/more.lua", "xread/menus/settings.lua", "xread/quick/local_books.lua",
            "dev/autotest_boot.lua", "dev/autotest_flows.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch27_0839=1 xread_methods<=39 edges<=675 services=23 lines=%d" % lines)
PY
[ "$?" -eq 0 ] || fail "0.8.39 架构第二十七批契约未通过"

case_finish