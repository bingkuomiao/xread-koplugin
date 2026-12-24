#!/bin/bash
# TC-290 0.8.52 架构第三十七批（P0×2）：
# ① 测试契约/基线配置集中化：版本断言从 _meta.lua 经 common.sh 导出，架构阈值统一 tests/baseline.json；
# ② 物理拆分 menus/update.lua：「插件管理」面板迁到 menus/boot_manage.lua，update 压到 ≤850 行。
CASE_ID="290_0852_arch_batch37"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-290 0.8.52 架构第三十七批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

# 1) 版本与基线集中化：版本来自 _meta.lua，阈值来自 baseline.json
meta = read("_meta")
assert VERSION_LINE in meta, f"版本基线不一致: {VERSION}"
assert (root / "tests/baseline.json").is_file(), "缺少 tests/baseline.json"
assert (root / "tests/lib/xread_baseline.py").is_file(), "缺少 tests/lib/xread_baseline.py"
common = (root / "tests/lib/common.sh").read_text(encoding="utf-8")
for token in ("XREAD_VERSION_LINE", "PYTHONPATH", "baseline.json"):
    assert token in common, f"common.sh 未导出基线: {token}"
assert int(os.environ["XREAD_DEP_EDGES_MAX"]) == BASELINE["dep_edges_max"]
assert int(os.environ["XREAD_XREAD_METHODS_MAX"]) == BASELINE["xread_methods_max"]

# 2) 历史用例不再手写当前版本断言或过期「版本号未推进到 x.y.z」消息（版本唯一来源 _meta.lua）
hard = []
cmp_re = re.compile(r'(?:VERSION|XREAD_VERSION|version|ver)\s*(?:==|!=)\s*["\']\d+\.\d+\.\d+["\']')
stale_re = re.compile(r'版本号未推进到\s*0\.\d+\.\d+')
for p in sorted((root / "tests/cases").glob("*.sh")):
    for i, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        s = line.strip()
        if s.startswith("#"):
            continue
        if cmp_re.search(line) or stale_re.search(line):
            hard.append(f"{p.name}:{i}")
assert not hard, "用例仍手写当前版本断言或过期版本消息: " + ", ".join(hard[:5])

# 3) 核心棘轮用例已改为读取 baseline
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58
t78 = (root / "tests/cases/78_production_slim.sh").read_text(encoding="utf-8")
assert 'BASELINE["prod_lines_ceiling"]' in t78
t243 = (root / "tests/cases/243_0800_architecture_bounds.sh").read_text(encoding="utf-8")
assert 'BASELINE["panels_to_uikit_max"]' in t243 and 'BASELINE["uikit_to_panels_max"]' in t243

# 4) menus/update.lua 拆分：面板逻辑迁到 boot_manage.lua
up = read("menus/update")
boot = read("menus/boot_manage")
up_lines, boot_lines = len(up.splitlines()), len(boot.splitlines())
assert up_lines <= BASELINE["menu_update_lines_max"], f"update.lua 仍超过 {BASELINE['menu_update_lines_max']} 行: {up_lines}"
assert boot_lines <= BASELINE["boot_manage_lines_max"], f"boot_manage.lua 超过 {BASELINE['boot_manage_lines_max']} 行: {boot_lines}"
assert "function M.setup(deps)" in boot and "function M.show(self)" in boot, "boot_manage 缺少 setup/show"
assert 'require("xread' not in boot, "boot_manage 不得直接 require xread 内部模块（应依赖注入）"
for token in ('D.LightControl', 'D.BootTargets', 'SHARED.services.boot.bootTarget(self)',
              'MB.group_title(_("开机界面"))', 'MB.group_title(_("休眠管理"))',
              'MB.group_title(_("锁屏管理"))', 'SHARED.services.pinlock.open_setup(self',
              'MB.row(_("密码锁屏")', 'MB.row(_("密码修改")',
              'MB.group_title(_("亮度调节"))'):
    assert token in boot, f"boot_manage 缺少契约: {token}"
assert '屏保管理' not in boot, "boot_manage 仍残留屏保管理区域"
maint = read("menus/test")
assert 'Shared.services.menu_entries.syncWallpapers(self)' in maint, "维护管理缺少壁纸同步"
assert 'pinlock' not in maint, "维护管理仍残留锁屏管理配置"
assert 'function api.showBootManage(self) return BootManage.show(self) end' in up, "update 未保留薄入口"
assert 'MB.group_title(_("开机界面"))' not in up, "update.lua 仍残留插件管理面板体"
assert 'BootManage = require("xread.menus.boot_manage").setup{' in up, "update 未装配 boot_manage"
assert 'require("xread.core.context")' not in up, "update 仍直接依赖 Context（应经 env 注入）"
assert "local Context = env.Context" in up or "Context = env.now_ms" in up or "env.Context" in up, "update 未从 env 接 Context"
host = read("core/plugin_host")
assert '{ name = "feature_menus", module = "xread.feature.feature_menus",' in host
start = host.index('{ name = "feature_menus"')
assert '"Context"' in host[start:host.index('feature_book_settings', start)], "feature_menus 未注入 Context"
main = read("main")
assert "Context = Context" in main, "main 未把 Context 注入 feature 装配面"

# 5) 生产体量与依赖边（单一基线口径）
prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"], f"生产文件数异常: {len(prod)}"
assert lines <= BASELINE["prod_lines_baseline"] <= BASELINE["prod_lines_ceiling"], f"生产行数超基线: {lines}"
mods = {}
for f in glob.glob(str(plugin / "xread/**/*.lua"), recursive=True) + [str(__import__("xread_contract").resolve_path("main", plugin))]:
    rel = os.path.relpath(f, str(plugin)).replace(os.sep, "/")
    mods[rel] = "main" if rel == "main" else rel[:-4].replace("/", ".")
edges = set()
for rel, mod in mods.items():
    src = __import__("xread_contract").resolve_path(rel, plugin).read_text(encoding="utf-8")
    for dep in re.findall(r'require\("(xread[.][A-Za-z0-9_.]+)"\)', src):
        if dep != mod:
            edges.add((mod, dep))
assert len(edges) <= BASELINE["dep_edges_max"], f"依赖边上涨: {len(edges)}"
methods = sum(len(re.findall(r"function XRead:[A-Za-z_]", __import__("xread_contract").resolve_path(rel, plugin).read_text(encoding="utf-8"))) for rel in mods)
assert methods <= BASELINE["xread_methods_max"], f"XRead 方法数反弹: {methods}"
svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert len(svc) >= BASELINE["services_min"], f"服务数不足: {len(svc)}"

# 6) Lua 语法
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main", "core/plugin_host", "menus/update",
            "menus/boot_manage", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"arch_batch37_0852=1 version={VERSION} files={len(prod)} lines={lines} update={up_lines} boot_manage={boot_lines} edges={len(edges)} methods={methods} services={len(svc)}")
PY
[ "$?" -eq 0 ] || fail "0.8.52 架构第三十七批契约未通过"

case_finish