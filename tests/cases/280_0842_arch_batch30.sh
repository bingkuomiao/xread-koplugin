#!/bin/bash
# TC-280 0.8.47：架构第三十批（menu_entries 7 个菜单入口/面板方法服务化）
CASE_ID="280_0842_arch_batch30"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-280 0.8.47 架构第三十批菜单入口服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY2"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"

assert "Shared.services.menu_entries = api" in read("xread/menus/account.lua"), "account 服务未挂载"
assert "SHARED.services.menu_entries = entries" in read("xread/menus/cache.lua"), "cache 服务未挂载"
assert "SHARED.services.menu_entries = api" in read("xread/menus/more.lua"), "more 服务未挂载"
assert "SHARED.services.menu_entries = api" in read("xread/menus/settings.lua"), "settings 服务未挂载"
assert "Shared.services.menu_entries = MenuEntries" in read("xread/menus/test.lua"), "test 服务未挂载"
assert "SHARED.services.menu_entries = api" in read("xread/menus/update_wallpaper.lua"), "wallpaper 服务未挂载"
assert "SHARED.services.menu_entries = api" in read("xread/panels/more_panel.lua"), "more_panel 服务未挂载"

sigs = (
    ("xread/menus/account.lua", "function api.showAccountManage(self)"),
    ("xread/menus/cache.lua", "function entries.showCacheManage(self)"),
    ("xread/menus/more.lua", "function api.showMorePanel(self)"),
    ("xread/menus/settings.lua", "function api.showSettings(self)"),
    ("xread/menus/test.lua", "function MenuEntries.showTestManage(self)"),
    ("xread/menus/update_wallpaper.lua", "function api.syncWallpapers(self)"),
    ("xread/panels/more_panel.lua", "function api.showMoreListPanel(self, title, items, opts)"),
)
for rel, sig in sigs:
    assert sig in read(rel), "方法缺失: %s -> %s" % (rel, sig)

assert "SHARED.services.menu_entries.showAccountManage(self)" in read("main.lua")
assert "SHARED.services.menu_entries.showMorePanel(self)" in read("xread/home/home_screen.lua")
assert "SHARED.services.menu_entries.showAccountManage(self)" in read("xread/home/home_screen.lua")
assert "SHARED.services.menu_entries.showMoreListPanel(self, _(\"搜索结果\"), items" in read("xread/feature/feature_home.lua")
assert "SHARED.services.menu_entries.showSettings(self)" in read("xread/feature/feature_home.lua")
assert "SHARED.services.menu_entries.showMoreListPanel(self, _(\"更多设置\"), {" in read("xread/menus/more.lua")
assert "SHARED.services.menu_entries.showCacheManage(self)" in read("xread/menus/more.lua")
assert "SHARED.services.menu_entries.showTestManage(self)" in read("xread/menus/more.lua")
assert "SHARED.services.menu_entries.showMoreListPanel(self, _(\"翻页管理\"), rows, {" in read("xread/menus/server.lua")
assert "SHARED.services.menu_entries.syncWallpapers(self)" in (read("menus/update") + "\n" + read("menus/boot_manage"))
assert "SHARED.services.menu_entries.showMorePanel(self)" in read("xread/reader/reader_toolbar_ui.lua")
assert "SHARED.services.menu_entries.showSettings(self)" in read("xread/reader/reader_toolbar_ui.lua")
assert "SHARED.services.menu_entries.showMoreListPanel(self, title, entries," in read("xread/panels/book_settings_panel.lua")
assert "SHARED.services.menu_entries.showMorePanel(self)" in read("dev/autotest_flows.lua")
assert "SHARED.services.menu_entries.showSettings(self)" in read("dev/autotest_home_flow.lua")

names = ("showAccountManage", "showCacheManage", "showMorePanel", "showSettings",
         "showTestManage", "syncWallpapers", "showMoreListPanel")
prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))
for name in names:
    assert ("function XRead:%s(" % name) not in "\n".join(p.read_text(encoding="utf-8") for p in prod), \
        "仍存在 XRead 方法定义: %s" % name
for p in prod:
    text = p.read_text(encoding="utf-8")
    for name in names:
        assert (":" + name + "(") not in text, "%s 残留旧方法式调用: %s" % (p.name, name)

svc = set()
for p in list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"]:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "menu_entries" in svc and len(svc) >= 28, \
    "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

methods = 0
for p in list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"]:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua", plugin / "_meta.lua"]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/25"
for name in names:
    assert ("'" + name + "'") in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/account.lua", "xread/menus/cache.lua", "xread/menus/more.lua",
            "xread/menus/settings.lua", "xread/menus/test.lua", "xread/menus/update_wallpaper.lua",
            "xread/panels/more_panel.lua", "main.lua", "xread/home/home_screen.lua",
            "xread/feature/feature_home.lua", "xread/menus/server.lua", "xread/menus/update.lua",
            "xread/panels/book_settings_panel.lua", "xread/reader/reader_toolbar_ui.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch30_0842=1 xread_methods<=25 edges<=675 services=%d lines=%d" % (len(svc), lines))
PY2
[ "$?" -eq 0 ] || fail "0.8.47 架构第三十批契约未通过"

case_finish