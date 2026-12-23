#!/bin/bash
# TC-284 0.8.47：架构第三十三批（settings_log 3 个设置方法迁入 SHARED.services.settings_log）
CASE_ID="284_0846_arch_batch33"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-284 0.8.47 架构第三十三批设置读写服务化"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY2"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
sl = read("xread/core/settings_log.lua")
assert "local M, api = {}, {}" in sl, "settings_log 未合并声明服务表 api"
assert "local api = {}\n" not in sl, "settings_log 仍有重复 api 声明"
assert "function api.getSetting(self, key, default)" in sl
assert "function api.saveSetting(self, key, value)" in sl
assert "function api.shelfLayoutMode(self)" in sl
assert 'api.getSetting(self, "shelf_layout", "4x4")' in sl, "shelfLayoutMode 未走服务内部 getSetting"
assert "SHARED.services.settings_log = api" in sl, "settings_log 服务未挂载"

assert 'SHARED.services.settings_log.getSetting(self, "zh_convert", "none")' in read("main.lua")
assert 'SHARED.services.settings_log.saveSetting(self, "client_id", cid)' in read("main.lua")
assert 'SHARED.services.settings_log.saveSetting(self, "shelf_layout", key)' in (read("menus/update") + read("menus/boot_manage"))
assert "SHARED.services.settings_log.shelfLayoutMode(self)" in read("xread/book/bookshelf_view.lua")
assert "SHARED.services.settings_log.getSetting(p, " in read("xread/panels/book_settings_panel.lua")
assert 'SHARED.services.settings_log.saveSetting(p, "zh_convert", v)' in read("xread/panels/book_settings_panel.lua")
assert "SHARED.services.settings_log.getSetting(plugin, " in read("xread/core/diag.lua")
assert "SHARED.services.settings_log.getSetting(p, " in read("xread/feature/feature_book_settings.lua")
assert 'Shared.services.settings_log.getSetting(plugin, k, d)' in read("menus/update_jobs")
assert 'SHARED.services.settings_log.getSetting(plugin, k, d)' in read("xread/session/open_book.lua")
assert "SHARED.services.settings_log.getSetting(plugin, " in read("xread/menus/update_wallpaper.lua")

# autosleep / pinlock 原直接访问 plugin:getSetting/saveSetting，改由 SHARED 服务注入
asl = read("xread/menus/autosleep.lua")
assert "local function settings_service()" in asl and "runtime.shared" in asl
assert "svc.getSetting" in asl and "svc.saveSetting" in asl
assert "plugin.getSetting" not in asl and "plugin.saveSetting" not in asl, "autosleep 仍直接依赖插件设置方法"
pin = read("xread/menus/pinlock.lua")
assert "local shared_ref" in pin and "shared_ref.services.settings_log" in pin
assert "svc.getSetting" in pin and "svc.saveSetting" in pin
assert "plugin.getSetting" not in pin and "plugin.saveSetting" not in pin, "pinlock 仍直接依赖插件设置方法"
assert 'screen_class = require("xread.panels.pinlock_screen"), shared = SHARED' in read("main.lua"), "main 未向 pinlock 注入 SHARED"

names = ("getSetting", "saveSetting", "shelfLayoutMode")
prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"]
alltext = "\n".join(p.read_text(encoding="utf-8") for p in prod)
for name in names:
    assert ("function XRead:%s(" % name) not in alltext, "仍存在 XRead 方法定义: " + name
    assert ("self:" + name + "(") not in alltext, "生产代码仍残留 self 调用: " + name
assert "plugin:getSetting(" not in alltext and "plugin:saveSetting(" not in alltext
assert "p:getSetting(" not in alltext and "p:saveSetting(" not in alltext

svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "settings_log" in svc and len(svc) >= 30, "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

methods = 0
for p in prod:
    methods += len(re.findall(r"function XRead:", p.read_text(encoding="utf-8")))
assert methods <= int(__import__("os").environ["XREAD_XREAD_METHODS_MAX"]), "XRead 方法数反弹: %d" % methods
lines = 0
for p in list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua", plugin / "_meta.lua"]:
    lines += len(p.read_text(encoding="utf-8").splitlines())
assert lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), "生产 Lua 行数超上限: %d" % lines

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/14"
for name in names:
    assert ("'" + name + "'") in t58, "58 下沉登记缺少 %s" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/core/settings_log.lua", "xread/menus/autosleep.lua",
            "xread/menus/pinlock.lua", "xread/core/diag.lua",
            "xread/feature/feature_book_settings.lua", "xread/panels/book_settings_panel.lua",
            "xread/menus/update.lua", "xread/menus/update_wallpaper.lua",
            "xread/menus/settings.lua", "xread/session/open_book.lua",
            "xread/book/bookshelf_view.lua", "main.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch33_0846=1 xread_methods<=14 edges<=675 services=%d lines=%d" % (len(svc), lines))
PY2
[ "$?" -eq 0 ] || fail "0.8.47 架构第三十三批契约未通过"

case_finish