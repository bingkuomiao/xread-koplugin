#!/bin/bash
# TC-289 0.8.51 架构收敛第三十六批：update.lua 更新作业拆分到 update_jobs，pinlock 服务登记，清理未使用依赖
CASE_ID="289_0851_arch_batch36"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-289 0.8.51 架构收敛第三十六批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"
up = read("menus/update")
boot = read("menus/boot_manage")
jobs = read("menus/update_jobs")
main = read("main")

# 1) 更新检查/安装子进程作业独立成模块，且保持依赖倒置（不直接 require 内部模块）
assert 'require("xread.menus.update_jobs").setup{' in up, "update 未装配 update_jobs"
assert 'require("xread' not in jobs, "update_jobs 不应直接 require xread 内部模块"
for fn in ("cancelAboutFetch", "resultPath", "childUpdateCheck", "runUpdateCheckAsync",
           "failureText", "childApplyUpdate", "runUpdateInstallAsync"):
    assert f"function api.{fn}(" in jobs, f"update_jobs 缺少 {fn}"
for old in ("local function cancel_about_fetch(", "local function update_result_path(",
            "local function childUpdateCheck(", "local function runUpdateCheckAsync(",
            "local function update_check_failure_text(", "local function childApplyUpdate(",
            "local function runUpdateInstallAsync("):
    assert old not in up, f"update.lua 仍残留旧作业函数 {old}"
about = read("menus/update_about")
for call in ("UpdateJobs.cancelAboutFetch(self)", "UpdateJobs.resultPath()",
             "UpdateJobs.childUpdateCheck(self, result_path, SHARED, checkUpdateBest)",
             "UpdateJobs.runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest, app_scope)",
             "UpdateJobs.failureText(reason)", "UpdateJobs.runUpdateInstallAsync(self, manifest, on_progress,"):
    hay = (up + about) if call == "UpdateJobs.cancelAboutFetch(self)" else up
    assert call in hay, f"update/update_about 未迁移调用: {call}"
assert "local app_scope = Timer.app_scope()" in up, "update 检查更新未捕获显式 app scope"
assert len(up.splitlines()) <= 1050, f"update.lua 未瘦身到 1050 行内: {len(up.splitlines())}"

# 2) pinlock 由组合根登记到 SHARED.services.pinlock，解除 update→pinlock 静态依赖
assert 'SHARED.services.pinlock = PinLock' in main, "main 未登记 pinlock 服务"
assert 'require("xread.menus.pinlock")' not in up, "update.lua 仍直接 require pinlock"
assert "SHARED.services.pinlock.ui_state()" in boot and "SHARED.services.pinlock.open_setup(self," in boot

# 3) 未使用依赖清理后的架构边界与行数护栏
assert "local Trapper      = require(\"ui/trapper\")" not in main, "main 未清理未使用 Trapper"
prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == int(__import__("os").environ["XREAD_PROD_FILES"]) and lines <= int(__import__("os").environ["XREAD_PROD_LINES_CEILING"]), f"生产行数异常: {len(prod)} 文件 / {lines} 行"
svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "pinlock" in svc and len(svc) >= int(__import__("os").environ["XREAD_SERVICES_MIN"]), f"服务命名空间异常: {len(svc)} {sorted(svc)}"

t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "TC-58 边界被放宽"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main", "menus/update", "menus/update_about", "menus/update_jobs", "menus/boot_manage", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"arch_batch36_0851=1 files={len(prod)} lines={lines} services={len(svc)}")
PY
[ "$?" -eq 0 ] || fail "0.8.51 架构第三十六批契约未通过"

case_finish