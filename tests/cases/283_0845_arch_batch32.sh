#!/bin/bash
# TC-283 0.8.47：架构第三十二批（feedback 4 个提示/调度方法迁入 SHARED.services.feedback）
CASE_ID="283_0845_arch_batch32"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-283 0.8.47 架构第三十二批提示与调度服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY2"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"
fb = read("panels/feedback")
assert "local M, api = {}, {}" in fb, "feedback 未声明服务表 api"
assert "env.SHARED.services.feedback = api" in fb, "feedback 服务未挂载"
sigs = (
    "function api.showInfo(self, text_or_opts)",
    "function api.uiHasOverlay(self)",
    "function api.spawnNetTask(self, fn, on_done)",
    "function api.scheduleNetJob(self, delay, job, max_wait)",
)
for sig in sigs:
    assert sig in fb, "方法缺失: " + sig
assert "api.uiHasOverlay(self) and waited < (max_wait or 60)" in fb, "调度器未改走服务内弹层判定"
assert "Shared.services.backend._backendUsable(self)" in fb

assert "SHARED.services.feedback.showInfo(self, {" in read("menus/update")
assert "SHARED.services.feedback.showInfo(self, _(\"自动重启失败，请手动重启 KOReader 使更新生效\"))" in read("menus/update")
assert "SHARED.services.feedback.showInfo(self, {" in read("menus/update_wallpaper")
assert "SHARED.services.feedback.showInfo(self, _(\"书架中没有小说或漫画\"))" in read("book/bookshelf_view")
assert "SHARED.services.feedback.scheduleNetJob(self, 2, function()" in read("book/bookshelf_view")
assert "SHARED.services.feedback.uiHasOverlay(self)" in read("book/bookshelf_view")
assert "SHARED.services.feedback.spawnNetTask(self, function()" in read("feature/cache/comic_open")
assert "SHARED.services.feedback.uiHasOverlay = function() return true end" in read("dev/autotest_home_flow.lua")

names = ("showInfo", "_uiHasOverlay", "_spawnNetTask", "_scheduleNetJob")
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
assert "feedback" in svc and len(svc) >= 30, "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

methods = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/17"
for name in names:
    assert ("'" + name + "'") in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/panels/feedback.lua", "xread/menus/update.lua",
            "xread/menus/update_wallpaper.lua", "xread/book/bookshelf_view.lua",
            "xread/feature/cache/comic_open.lua", "xread/feature/cache/download.lua",
            "xread/net/backend.lua", "xread/session/prefetch.lua", "main.lua",
            "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch32_0845=1 xread_methods<=14 edges<=675 services=%d lines=%d" % (len(svc), lines))
PY2
[ "$?" -eq 0 ] || fail "0.8.47 架构第三十二批契约未通过"

case_finish