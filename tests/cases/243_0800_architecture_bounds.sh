#!/bin/bash
# TC-243 0.8.0：架构全层依赖矩阵与动态穿透守卫（只允许按矩阵收敛）
CASE_ID="243_0800_architecture_bounds"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-243 0.8.0 架构全层依赖守卫"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys
from collections import Counter
from pathlib import Path

root = Path(sys.argv[1])

# 全层允许依赖矩阵：按架构意图声明，不按现状兜底；新增跨层边必须改矩阵并评审。
# core/data 是纯叶子基础设施；net/cache 只能向下依赖 core/data；
# uikit 是纯 UI 基础层（只依赖 core 与自身，不得反向依赖 panels/业务层）；
# reader 只能用 core/panels/uikit，不能直连 book/net；业务装配层才允许调用多个业务域。
ALLOWED = {
    "core":    {"core"},
    "data":    {"core", "data"},
    "net":     {"core", "net"},
    "cache":   {"core", "data", "cache"},
    "uikit":   {"core", "uikit"},
    "panels":  {"core", "panels", "uikit"},
    "book":    {"core", "data", "uikit", "book"},
    "reader":  {"core", "panels", "uikit", "reader"},
    "home":    {"core", "data", "uikit", "book", "home"},
    "quick":   {"core", "data", "panels", "uikit", "book", "reader", "quick"},
    "menus":   {"core", "cache", "panels", "uikit", "menus"},
    "feature": {"core", "data", "book", "cache", "home", "menus", "quick", "reader", "panels", "uikit", "feature"},
    "session": {"core", "data", "cache", "net", "reader", "panels", "uikit", "session"},
    "host":    {"core", "data", "book", "cache", "reader", "panels", "uikit", "host"},
}
# 组合根 main 负责启动与装配，允许接触所有层。
ALL_LAYERS = set(ALLOWED) | {"main"}
ALLOWED["main"] = set(ALL_LAYERS)

# 0.8.20 架构收敛第十一批：menus→net（Net/AsyncHttp 经组合根注入）、quick→home（self._home_view:raise_window）、
# book→panels（book_settings_panel 迁 panels）、core→data（comic_read_index 迁 data）清零；
# net/reader 的 data 允许项一并移除；panels→uikit 因 book_settings_panel 归位 panels 由 19 增至 20，锁定上限。
PAIR_RATCHETS = {("panels", "uikit"): 20, ("uikit", "panels"): 0}
pair_counts = Counter()

# 组合根是唯一的动态按名装配入口；其余文件的字符串模块名也必须满足依赖矩阵。
DYNAMIC_ALLOW = {"xread/core/plugin_host.lua"}
violations = []

def layer_of(rel):
    if rel == "main.lua":
        return "main"
    parts = rel.split("/")
    if len(parts) == 2 and parts[0] == "xread" and parts[1].endswith(".lua"):
        return parts[1][:-4]
    if len(parts) >= 3 and parts[0] == "xread":
        return parts[1]
    return None

prod_files = sorted(root.glob("xread/**/*.lua")) + [root / "main.lua"]
for path in prod_files:
    rel = path.relative_to(root).as_posix()
    layer = layer_of(rel)
    if not layer or layer not in ALLOWED:
        continue
    text = path.read_text(encoding="utf-8", errors="ignore")
    deps = set(re.findall(r'require\("(xread[.][A-Za-z0-9_.]+)"\)', text))
    for dep in deps:
        parts = dep.split(".")
        dep_layer = parts[1] if len(parts) > 1 else ""
        if dep_layer not in ALLOWED[layer]:
            violations.append(f"{layer} 跨层依赖越界: {rel}->{dep}")
        if layer in ("panels", "uikit") and dep_layer in ("panels", "uikit") and layer != dep_layer:
            pair_counts[(layer, dep_layer)] += 1

for pair, cap in PAIR_RATCHETS.items():
    actual = pair_counts.get(pair, 0)
    if actual > cap:
        violations.append(f"panels<->uikit 边数上涨: {pair[0]}->{pair[1]} {actual} > {cap}")
    elif actual < cap:
        violations.append(f"panels<->uikit 边数已下降，请同步收紧棘轮: {pair[0]}->{pair[1]} {actual} < {cap}")

# 全层动态字符串穿透扫描：跳过静态 require(...)，其余字符串模块名必须落在来源层允许矩阵内。
for path in prod_files:
    rel = path.relative_to(root).as_posix()
    if rel in DYNAMIC_ALLOW:
        continue
    layer = layer_of(rel)
    if not layer or layer not in ALLOWED:
        continue
    text = path.read_text(encoding="utf-8", errors="ignore")
    for lineno, line in enumerate(text.splitlines(), 1):
        code = line.split("--", 1)[0]
        code = re.sub(r'require\("xread[.][A-Za-z0-9_.]+"\)', '', code)
        code = re.sub(r"require\('xread[.][A-Za-z0-9_.]+'\)", '', code)
        for m in re.finditer(r'(["\'])(xread[.][a-z_]+(?:[.][A-Za-z0-9_.]+)*)\1', code):
            dep = m.group(2)
            dep_layer = dep.split(".")[1]
            if dep_layer not in ALLOWED[layer]:
                violations.append(f"{layer} 动态穿透越界: {rel}:{lineno}->{dep}")

if violations:
    for v in violations:
        print("FAIL: " + v)
    sys.exit(1)
print(f"architecture_bounds=1 layers={len(ALL_LAYERS)} ui_pair={dict(pair_counts)} violations=0")
PY
rc=$?
if [ "$rc" -ne 0 ]; then
    fail "架构全层依赖边界断言失败（rc=$rc）"
else
    log "  架构全层依赖边界断言通过"
fi

case_finish