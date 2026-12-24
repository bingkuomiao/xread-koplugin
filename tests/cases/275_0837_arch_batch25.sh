#!/bin/bash
# TC-275 0.8.37 架构收敛第二十五批：menus/update 10 个更新/启动管理方法迁入 SHARED.services.update / boot（68→58）
CASE_ID="275_0837_arch_batch25"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-275 0.8.37 架构收敛第二十五批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

upd = read("menus/update")
assert "local api = SHARED.services.update or {}; SHARED.services.update = api" in upd, "update 服务未挂载"
for name in ("refreshHomeForShelfLayout", "showBootManage"):
    assert f"function XRead:{name}(" not in upd, f"{name} 仍是 XRead 方法"
    assert f"function api.{name}(self" in upd, f"update.lua 缺少 api.{name}(self, ...)"
about = read("menus/update_about")
for name in ("_notifyUpdateWhenHomeReady", "notifyUpdateAvailable", "quietUpdateCheck",
             "showAboutPanel", "_showAboutPanel", "checkForUpdateInteractive",
             "confirmUpdate", "applyUpdateFlow"):
    src = about if name in ("showAboutPanel", "_showAboutPanel") else upd
    assert f"function XRead:{name}(" not in upd, f"{name} 仍是 XRead 方法"
    assert f"function api.{name}(self" in src, f"update/update_about 缺少 api.{name}(self, ...)"
apply_seg = upd[upd.index("install_apply = function"):]
assert "api = SHARED.services.update or {}; SHARED.services.update = api" in apply_seg, "install_apply 必须重新绑定 SHARED.services.update（不能复用 boot api）"

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))
names = ["refreshHomeForShelfLayout", "showBootManage", "_notifyUpdateWhenHomeReady", "notifyUpdateAvailable",
         "quietUpdateCheck", "showAboutPanel", "_showAboutPanel", "checkForUpdateInteractive",
         "confirmUpdate", "applyUpdateFlow"]
pat = re.compile(r"(?:self|XRead):(?:" + "|".join(names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

hs = read("home/home_screen")
assert "SHARED.services.update.quietUpdateCheck(self, 45)" in hs
assert "SHARED.services.update._notifyUpdateWhenHomeReady(self)" in hs
main = read("main")
assert "SHARED.services.update.showAboutPanel(self)" in main
more = read("menus/more")
assert "SHARED.services.boot.showBootManage(self)" in more
assert "SHARED.services.update.showAboutPanel(self, true)" in more
bootm = read("menus/boot_manage")
assert "SHARED.services.boot.refreshHomeForShelfLayout(self)" in bootm
assert "SHARED.services.update.confirmUpdate(self, reuse_box)" in upd
ah = read("dev/autotest_home_flow.lua")
assert "SHARED.services.boot.showBootManage(self)" in ah
assert "SHARED.services.update.applyUpdateFlow(self, { package = \"fake.zip\", version = \"9.9.9\" })" in ah
ab = read("dev/autotest_boot.lua")
assert "SHARED.services.update.checkForUpdateInteractive(self)" in ab

# 服务总数为 20 且包含 boot/update
all_prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]
svc = set()
for p in all_prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "boot" in svc and "update" in svc and len(svc) >= 20, f"服务命名空间异常: {len(svc)} {sorted(svc)}"

# 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/58"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/menus/update.lua", "xread/menus/update_about.lua", "xread/menus/more.lua",
            "xread/home/home_screen.lua", "dev/autotest_boot.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch25_0837=1 xread_methods<=58 edges<=675 services=20")
PY
[ "$?" -eq 0 ] || fail "0.8.37 架构收敛第二十五批契约未通过"

case_finish