#!/bin/bash
# TC-243 0.8.0：架构分层边界守卫（只允许收敛，不允许新增反向依赖）
CASE_ID="243_0800_architecture_bounds"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-243 0.8.0 架构分层边界守卫"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys
from pathlib import Path

root = Path(sys.argv[1])

# core 只依赖 core/data；历史遗留反向边已全部清零，白名单为空（只许保持为空）。
LEGACY_CORE_EDGES = set()

# 表现层不允许依赖功能装配层。
UI_FORBIDDEN = {"feature", "menus", "session", "host", "book", "quick", "home", "reader", "net", "cache", "data"}
# 基础设施层不允许反向依赖表现/页面/流程层。
INFRA_FORBIDDEN = {"ui", "xreadui", "feature", "menus", "session", "host", "quick", "home", "reader"}

core_edges = set()
core_seen = set()
violations = []
for path in sorted(root.glob("xread/**/*.lua")):
    rel = path.relative_to(root).as_posix()
    layer = rel.split("/")[1]
    text = path.read_text(encoding="utf-8", errors="ignore")
    deps = set(re.findall(r'require\("(xread[.][A-Za-z0-9_.]+)"\)', text))
    for dep in deps:
        parts = dep.split(".")
        dep_layer = parts[1] if len(parts) > 1 else ""
        if layer == "core":
            if dep_layer not in ("core", "data"):
                edge = f"{rel}->{dep}"
                if edge in LEGACY_CORE_EDGES:
                    core_seen.add(edge)
                else:
                    violations.append("core 新增反向依赖: " + edge)
                    core_edges.add(edge)
        elif layer in ("ui", "xreadui"):
            if dep_layer in UI_FORBIDDEN:
                violations.append(f"{layer} 依赖功能装配层: {rel}->{dep}")
        elif layer in ("net", "cache", "data"):
            if dep_layer in INFRA_FORBIDDEN:
                violations.append(f"{layer} 反向依赖页面/流程层: {rel}->{dep}")

# 白名单必须与现状精确一致；已清理的边应同步删除，避免变成隐形技术债。
stale = sorted(LEGACY_CORE_EDGES - core_seen)
if stale:
    violations.append("core 遗留反向边已减少，请同步收紧白名单: " + ",".join(stale))

if violations:
    for v in violations:
        print("FAIL: " + v)
    sys.exit(1)
print(f"architecture_bounds=1 core_legacy_edges={len(core_seen)} violations=0")
PY
rc=$?
if [ "$rc" -ne 0 ]; then
    fail "架构分层边界断言失败（rc=$rc）"
else
    log "  架构分层边界断言通过"
fi

case_finish