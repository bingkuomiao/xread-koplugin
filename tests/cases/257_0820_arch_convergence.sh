#!/bin/bash
# TC-257 0.8.21 架构收敛第十一批：menus→net / quick→home / book→panels / core→data 清零
CASE_ID="257_0820_arch_convergence"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-257 0.8.21 架构收敛第十一批"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

# 1) menus -> net 清零：组合根注入 Net / AsyncHttp
upd = read("xread/menus/update.lua")
assert 'require("xread.net' not in upd, "menus/update 仍直接 require net"
assert 'local Net, AsyncHttp' in upd and 'Net, AsyncHttp = env.Net, env.AsyncHttp' in upd, "update 未从 env 接 Net/AsyncHttp"
wp = read("xread/menus/update_wallpaper.lua")
assert 'require("xread.net' not in wp, "menus/update_wallpaper 仍直接 require net"
assert 'Net = env.Net' in wp, "update_wallpaper 未从 env 接 Net"
main = read("main.lua")
assert 'Net = require("xread.net.api"), AsyncHttp = require("xread.net.async_http")' in main, "组合根未注入 Net/AsyncHttp"
host = read("xread/core/plugin_host.lua")
assert '"display_address", "Net", "AsyncHttp"' in host, "feature_menus 依赖声明缺 Net/AsyncHttp"

# 2) quick -> home 清零：改用已有首页实例的窗口抬升方法
close = read("xread/quick/close.lua")
assert 'require("xread.home.home_view")' not in close and "MiuiHome.raise" not in close, "quick/close 仍依赖 home.home_view"
assert 'view:raise_window()' in close, "quick/close 未改用 view:raise_window()"
hv = read("xread/home/home_view.lua")
assert 'function HomeWidget:raise_window(skip_dirty)' in hv, "home_view 缺 HomeWidget:raise_window"
assert 'return live_widget:raise_window(skip_dirty)' in hv, "HomeView.raise 未委托 HomeWidget:raise_window"

# 3) 数据/面板归位：comic_read_index -> data，book_settings_panel -> panels
assert __import__("xread_contract").resolve_path("xread/data/comic_read_index.lua", root).is_file() and not __import__("xread_contract").resolve_path("xread/core/comic_read_index.lua", root).exists(), "comic_read_index 未迁入 data"
assert __import__("xread_contract").resolve_path("xread/panels/book_settings_panel.lua", root).is_file() and not __import__("xread_contract").resolve_path("xread/book/book_settings_panel.lua", root).exists(), "book_settings_panel 未迁入 panels"
assert 'require("xread.data.comic_read_index")' in read("xread/feature/cache/comic_open.lua"), "comic_open 未切到 data.comic_read_index"
assert 'require("xread.panels.book_settings_panel")' in read("xread/feature/feature_book_settings.lua"), "feature_book_settings 未切到 panels.book_settings_panel"

# 4) 矩阵与棘轮
t243 = (root.parent / "tests/cases/243_0800_architecture_bounds.sh").read_text(encoding="utf-8")
for needle in ('"core":    {"core"}', '"net":     {"core", "net"}', '"reader":  {"core", "panels", "uikit", "reader"}',
               '"book":    {"core", "data", "uikit", "book"}', '"quick":   {"core", "data", "panels", "uikit", "reader", "quick"}',
               '"menus":   {"core", "cache", "panels", "uikit", "menus"}', '("panels", "uikit"): BASELINE["panels_to_uikit_max"]'):
    assert needle in t243, "243 矩阵/棘轮未更新: " + needle
t58 = (root.parent / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58, "58 依赖边棘轮未收紧到 675"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/core/plugin_host.lua", "xread/menus/update.lua",
            "xread/menus/update_wallpaper.lua", "xread/quick/close.lua",
            "xread/home/home_view.lua", "xread/data/comic_read_index.lua",
            "xread/panels/book_settings_panel.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0820_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 架构收敛契约未通过"

case_finish
