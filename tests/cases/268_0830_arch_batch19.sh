#!/bin/bash
# TC-268 0.8.33 架构收敛第十九批：net/backend 连接与鉴权服务化（103→87）
CASE_ID="268_0830_arch_batch19"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-268 0.8.33 架构收敛第十九批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))

# 1) 新服务显式注册，旧 XRead 方法定义清零
rel = "xread/net/backend.lua"
old_methods = ["backendAddress", "clearBackendDown", "markBackendDown", "pushConnStatus",
    "refreshConnStatus", "flushConnStatus", "showBackendIssue", "notifyBackendSoftDownOnce",
    "withBackend", "_backendUsable", "runQuiet", "_persistAuthState", "_restoreAuthState",
    "_clearAuthState", "ensureLogin", "_syncCredentials"]
t = read(rel)
assert "SHARED.services.backend = api" in t, "backend.lua 未注册服务 backend"
assert "local api = {}" in t, "backend.lua 缺少服务实现表 api"
for name in old_methods:
    assert f"function XRead:{name}(" not in t, f"{name} 仍是 backend.lua 的 XRead 方法"
    assert f"function api.{name}(self" in t, f"backend.lua 缺少服务实现 api.{name}(self, ...)"

# 2) 全仓不再出现旧方法式调用（含 dev/）
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(?:" + "|".join(old_methods) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方经 SHARED.services.backend 显式取用，服务内互调改走 api
mn = read("main.lua")
for token in ("SHARED.services.backend._persistAuthState(self)",
              "SHARED.services.backend._restoreAuthState(self)"):
    assert token in mn, "main.lua 缺少显式服务调用: " + token
for rel, tokens in (
    ("home/home_ticker", ("SHARED.services.backend.backendAddress(self)",)),
    ("net/backend", ("api.markBackendDown(self, reason)",
                     "api.pushConnStatus(self, false)")),
    ("feature/feature_home", ("SHARED.services.backend.withBackend(self, function()",)),
):
    txt = __import__("xread_contract").read_text(rel, plugin)
    for token in tokens:
        assert token in txt, f"{rel} 缺少显式服务调用: {token}"

fh = read("xread/feature/feature_home.lua")
assert "SHARED.services.backend.withBackend(self, function()" in fh
assert "SHARED.services.backend.ensureLogin(self)" in fh
assert "SHARED.services.backend.showBackendIssue(self, {" in fh
assert "SHARED.services.backend.runQuiet(self, function()" in fh
assert "SHARED.services.backend.runQuiet(self, function()" in read("xread/book/bookshelf_view.lua")
assert "SHARED.services.backend.withBackend(self, function()" in read("xread/menus/server.lua")
assert "Shared.services.backend._syncCredentials(self, old_username, old_password, old_address, true)" in read("xread/menus/account.lua")
assert "Shared.services.backend.flushConnStatus(self, \"account_page\")" in read("xread/menus/account.lua")
assert "Shared.services.backend.backendAddress(self)" in read("xread/menus/test.lua")
assert "Shared.services.backend._backendUsable(self)" in read("xread/panels/feedback.lua")
assert "SHARED.services.backend.runQuiet(owner, function()" in read("xread/quick/landing.lua")
assert "SHARED.services.backend.backendAddress(self)" in read("xread/reader/reader_toolbar_ui.lua")
assert "SHARED.services.backend.runQuiet(self, function()" in read("xread/menus/update_wallpaper.lua")
sl = read("xread/menus/autosleep.lua")
assert "backend.clearBackendDown(plugin)" in sl
assert 'backend.refreshConnStatus(plugin, "resume' in sl
assert "M.setup(plugin, shared)" in sl and ".setup(self, SHARED)" in mn

# 服务内部互调走 api，保留 self 形参
for token in ("api.backendAddress(self)", "api.pushConnStatus(self, nil)",
              "api.pushConnStatus(self, true)", "api.refreshConnStatus(self, \"login_fail\")",
              "api._clearAuthState(self)", "api._persistAuthState(self)",
              "api.showBackendIssue(self, {"):
    assert token in t, "backend.lua 服务内部调用缺失: " + token
assert "self:pushConnStatus" not in t and "self:backendAddress" not in t and "self:_clearAuthState" not in t

# dev flow 覆盖点改成服务级覆盖
df = read("dev/autotest_flows.lua")
assert "SHARED.services.backend.backendAddress = function() return \"http://127.0.0.1:1\" end" in df
dh = read("dev/autotest_home_flow.lua")
assert "BackendSvc.ensureLogin = orig_ensure" in dh
assert "BackendSvc.ensureLogin = function() return true end" in dh

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/87"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/net/backend.lua", "xread/menus/account.lua", "xread/menus/autosleep.lua",
            "xread/menus/server.lua", "xread/menus/settings.lua", "xread/menus/test.lua",
            "xread/menus/update.lua", "xread/menus/update_wallpaper.lua", "xread/panels/feedback.lua",
            "xread/quick/close.lua", "xread/quick/landing.lua", "xread/quick/reading_ops.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/session/open_book.lua",
            "xread/feature/feature_home.lua", "xread/home/home_screen.lua", "xread/home/home_ticker.lua",
            "xread/host/shelf_ui.lua", "xread/book/bookshelf_view.lua", "xread/cache/cover_pipeline.lua",
            "xread/feature/cache/cache_ops.lua", "xread/feature/cache/remove.lua",
            "xread/feature/feature_book_settings.lua", "dev/autotest_boot.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch19_0830=1 xread_methods<=87 edges<=675 services=17")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第十九批契约未通过"

case_finish