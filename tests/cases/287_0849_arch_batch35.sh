#!/bin/bash
# TC-287 0.8.51：架构第三十五批（showHome 迁入 home 服务，_openHtmlSeamless 迁入 open_html 服务）
CASE_ID="287_0849_arch_batch35"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-287 0.8.51 架构第三十五批入口服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"

main = read("main")
assert "function XRead:_openHtmlSeamless(" not in main
assert "SHARED.services.open_html = { open = function(self, path, after_open)" in main
assert "return openHtmlModule().open(Mod232.ctx, self, path, after_open)" in main
assert main.index("local function warmup(self)") < main.index("function XRead:init()"), "warmup 局部定义晚于 init 调用点"

hs = read("home/home_screen")
assert "function XRead:showHome(" not in hs
assert "local api = SHARED.services.home or {}; SHARED.services.home = api" in hs
assert "api.showHome = function(self, page)" in hs
assert hs.count("SHARED.services.home.showHome(self, page)") >= 2
assert "self:showHome(" not in hs

for rel in ("xread/feature/cache/comic_open.lua", "xread/session/open_chapter.lua"):
    t = read(rel)
    assert "self:_openHtmlSeamless(" not in t, rel + " 仍调用旧入口"
    assert "SHARED.services.open_html.open(self, path, after_open)" in t, rel + " 未走 open_html 服务"

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]
dev = list((plugin / "dev").rglob("*.lua"))
alltext = "\n".join(p.read_text(encoding="utf-8") for p in prod + dev)
for name in ("showHome", "_openHtmlSeamless"):
    assert ("function XRead:%s(" % name) not in alltext, "仍存在 XRead 方法定义: " + name
    assert ("self:" + name + "(") not in alltext, "生产/dev 代码仍残留 self 调用: " + name
assert "SHARED.services.home.showHome(self, page)" in read("home/home_screen")

svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
for needed in ("home", "open_html"):
    assert needed in svc, "服务命名空间缺 " + needed
assert len(svc) >= 31, "服务数量异常: %d" % len(svc)

methods = 0
for p in prod:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 674/7"
for name in ("showHome", "_openHtmlSeamless"):
    assert ("'" + name + "'") in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/home/home_screen.lua", "xread/feature/feature_home.lua",
            "xread/feature/cache/comic_open.lua", "xread/session/open_chapter.lua",
            "xread/feature/cache/remove.lua", "xread/host/shelf_ui.lua",
            "xread/menus/update.lua", "xread/quick/close.lua",
            "dev/autotest_boot.lua", "dev/autotest_flows.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch35_0849=1 xread_methods<=7 edges<=674 services=%d lines=%d" % (len(svc), lines))
PY
[ "$?" -eq 0 ] || fail "0.8.51 架构第三十五批契约未通过"

case_finish