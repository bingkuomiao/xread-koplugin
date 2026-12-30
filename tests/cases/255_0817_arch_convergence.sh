#!/bin/bash
# TC-255 0.8.21 架构收敛第十批：menus→home 与 home→panels 跨层边清零 + 层矩阵收紧
CASE_ID="255_0817_arch_convergence"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-255 0.8.21 架构收敛第十批"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

upd = read("menus/update")
assert 'xread.home' not in upd, "menus/update 仍直接依赖 home 层"
assert "local function home_shown(self)" in upd and "self._home_view" in upd, "update 未改查 self._home_view"
assert upd.count("home_shown(self)") == 3, "update 的首页显示判断未全部替换"
assert "MiuiHome" not in upd, "update 仍残留 MiuiHome 引用"

home = read("home/home_screen")
assert 'xread.panels.wifi_info' not in home, "home_screen 仍直接 require panels.wifi_info"
assert "env.Ctx.WifiInfo.show()" in home, "首页 Wi-Fi 图标点击应恢复网络信息弹窗（Ctx 注入，仍不直接 require panels）"
assert "on_wifi = function() env.Ctx.WifiInfo.show() end" in home, "首页 Wi-Fi 图标点击应弹网络信息窗"

main = read("main")
assert 'WifiInfo = require("xread.panels.wifi_info")' in main, "组合根 main 未注入 WifiInfo"
host = read("core/plugin_host")
assert 'deps = { "XRead", "SHARED", "BackendProbe", "Ctx", "LocalUtil" }' in host, "feature_home 依赖声明缺少 Ctx"

t243 = (root.parent / "tests/cases/243_0800_architecture_bounds.sh").read_text(encoding="utf-8")
assert '"home":    {"core", "data", "uikit", "book", "home"}' in t243, "243 的 home 层矩阵未移除 panels"
assert '"menus":   {"core", "cache", "panels", "uikit", "menus"}' in t243, "243 的 menus 层矩阵未继续收紧 net/data"
t58 = (root.parent / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58, "58 依赖边棘轮未收紧到 675"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main", "menus/update", "home/home_screen", "core/plugin_host"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0817_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 架构契约未通过"

case_finish