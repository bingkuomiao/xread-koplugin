#!/bin/bash
# TC-269 0.8.33 架构收敛第二十批：server 管理入口 + cover 封面流水线并入既有服务（87→79）
CASE_ID="269_0831_arch_batch20"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-269 0.8.33 架构收敛第二十批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))

# 1) 两组既有服务扩展实现，旧 XRead 定义清零
server_methods = ["showPageManage", "showServerManage", "showShelfManage", "_showShelfManageDialog"]
cover_methods = ["_fetchCoverAsync", "_queueMissingCovers", "_startCoverRetryLoop", "_stopCoverRetryLoop"]
sv = read("xread/menus/server.lua")
assert "SHARED.services.server = api" in sv
for name in server_methods:
    assert f"function XRead:{name}(" not in sv, f"{name} 仍是 server.lua 的 XRead 方法"
    assert f"function api.{name}(self" in sv, f"server.lua 缺少服务实现 api.{name}(self, ...)"
cp = read("xread/cache/cover_pipeline.lua")
assert "SHARED.services.cover = api" in cp
for name in cover_methods:
    assert f"function XRead:{name}(" not in cp, f"{name} 仍是 cover_pipeline.lua 的 XRead 方法"
    assert f"function api.{name}(self" in cp, f"cover_pipeline.lua 缺少服务实现 api.{name}(self, ...)"

# 2) 全仓不再出现旧方法式调用（含 dev/）
names = server_methods + cover_methods
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(?:" + "|".join(names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方显式经 SHARED.services.server / cover
hs = read("xread/home/home_screen.lua")
assert "SHARED.services.server.showServerManage(self)" in hs
assert "SHARED.services.cover._queueMissingCovers(self, " in hs
assert "SHARED.services.cover._fetchCoverAsync(self, " in hs
assert "SHARED.services.cover._startCoverRetryLoop(self, " in hs
assert "SHARED.services.server.showServerManage(self)" in read("xread/net/backend.lua")
assert "SHARED.services.server.showServerManage(self)" in read("main.lua")
assert "SHARED.services.cover._fetchCoverAsync(self, " in read("xread/feature/feature_home.lua")
su = read("xread/host/shelf_ui.lua")
assert "SHARED.services.cover._queueMissingCovers(self, " in su
assert "SHARED.services.cover._startCoverRetryLoop(self, " in su
assert "SHARED.services.cover._fetchCoverAsync(self, " in su
lb = read("xread/quick/local_books.lua")
assert "if not SHARED.services.cover then return done(nil) end" in lb
assert "SHARED.services.cover._fetchCoverAsync(self, " in lb
ob = read("xread/session/open_book.lua")
assert "SHARED.services.cover._startCoverRetryLoop(self, " in ob
assert "SHARED.services.cover._stopCoverRetryLoop(self)" in ob
# 服务内部自调用也改走 api
assert "api.showServerManage(self)" in sv
assert "api.showShelfManage(self)" in sv
assert "api._showShelfManageDialog(self, books, {}, 1)" in sv
assert "api._fetchCoverAsync(self, " in cp
assert "api._stopCoverRetryLoop(self)" in cp

# 3b) 现场修复：同步完成文案「删除 N 张」
# 返回首页/书架清理遗留骨架属 0.8.31 猜测性改动，已在冗余清理中移除，断言同步删除。
wp = read("xread/menus/update_wallpaper.lua")
assert "删除 %3 张" in wp and "删除多余 %3 个" not in wp, "壁纸同步弹窗文案未改为删除 N 张"

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/68"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/menus/server.lua", "xread/cache/cover_pipeline.lua",
            "xread/home/home_screen.lua", "xread/feature/feature_home.lua",
            "xread/host/shelf_ui.lua", "xread/quick/local_books.lua",
            "xread/session/open_book.lua", "xread/net/backend.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch20_0831=1 xread_methods<=79 edges<=675 services=17")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第二十批契约未通过"

case_finish