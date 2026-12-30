#!/bin/bash
# TC-285 0.8.47：架构第三十四批（main 非生命周期方法分流：testConnection/heroInfo/showPanel + 局部化 hookMenuOrder/warmup）
CASE_ID="285_0847_arch_batch34"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-285 0.8.47 架构第三十四批入口方法收敛"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY2"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"
main = read("main")
assert "function XRead:testConnection(" not in main
assert "function XRead:_makeHeroInfo(" not in main
assert "function XRead:showBookSettingsPanel(" not in main
assert "function XRead:hookMenuOrder(" not in main and "local function hookMenuOrder(self)" in main
assert "function XRead:warmup(" not in main and "local function warmup(self)" in main
assert "hookMenuOrder(self)" in main and "warmup(self)" in main
assert "self:testConnection" not in main and "self:_makeHeroInfo" not in main
assert 'local HeroInfo = require("xread.home.hero_info")' not in main

be = read("net/backend")
assert "local Plog = require(\"xread.core.plog\")" in be
assert "local now_ms = env.now_ms" in be
assert "function api.testConnection(self, opts)" in be
assert 'api.clientTask(self, "backend.health", function(c)' in be
assert 'local r = c:health({ timeout = 3 })' in be
assert "self.client:health(" not in be, "测试连接仍在主线程同步 health"
assert "quiet = true" in be, "测试连接未避免 withBackend 重复弹窗"
assert "pushConnStatus(self, false)" in be

mt = read("menus/test")
assert "Shared.services.backend.testConnection(self, {" in mt, "测试管理未走 backend 服务"
assert "self:testConnection" not in mt
assert "SHARED.services.backend.testConnection(self)" in read("dev/autotest_boot.lua")
assert "SHARED.services.backend.testConnection(self)" in read("dev/autotest_home_flow.lua")

fh = read("feature/feature_home")
assert 'local HeroInfo = require("xread.home.hero_info")' in fh
assert "function api.heroInfo(self, hero_book, cover_paths)" in fh
assert "HeroInfo.build(self, hero_book, cover_paths, SHARED)" in fh
assert "api.heroInfo(self, " in fh and "self:_makeHeroInfo" not in fh
hs = read("home/home_screen")
assert "SHARED.services.home.heroInfo(self, hero_book, cover_paths)" in hs
assert "self:_makeHeroInfo" not in hs

bp = read("panels/book_settings_panel")
assert "function SHARED.services.book_settings.showPanel(self)" in bp
assert "function XRead:showBookSettingsPanel(" not in bp
tb = read("reader/reader_toolbar_ui")
assert tb.count("SHARED.services.book_settings.showPanel(self)") == 3
assert "self:showBookSettingsPanel" not in tb
af = read("dev/autotest_flows.lua")
assert "self:showBookSettingsPanel" not in af

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]
alltext = "\n".join(p.read_text(encoding="utf-8") for p in prod)
for name in ("testConnection", "_makeHeroInfo", "showBookSettingsPanel", "hookMenuOrder", "warmup"):
    assert ("function XRead:%s(" % name) not in alltext, "仍存在 XRead 方法定义: " + name
    assert ("self:" + name + "(") not in alltext, "生产代码仍残留 self 调用: " + name
assert "self:showBookSettingsPanel(" not in read("dev/autotest_flows.lua")

svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
for needed in ("backend", "home", "book_settings"):
    assert needed in svc, "服务命名空间缺 " + needed
assert len(svc) >= 30, "服务数量异常: %d" % len(svc)

methods = 0
for p in prod:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 674/9"
for name in ("testConnection", "_makeHeroInfo", "showBookSettingsPanel", "hookMenuOrder", "warmup"):
    assert ("'" + name + "'") in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main", "net/backend", "core/plugin_host", "menus/test",
            "feature/feature_home", "home/home_screen",
            "panels/book_settings_panel", "reader/reader_toolbar_ui",
            "dev/autotest_boot.lua", "dev/autotest_home_flow.lua", "dev/autotest_flows.lua", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch34_0847=1 xread_methods<=7 edges<=674 services=%d lines=%d" % (len(svc), lines))
PY2
[ "$?" -eq 0 ] || fail "0.8.47 架构第三十四批契约未通过"

case_finish
