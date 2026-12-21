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
INFRA_FORBIDDEN = {"ui", "xreadui", "feature", "menus", "session", "host", "quick", "home", "reader", "book"}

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

# core 也不得用 Safe.probe/dep 等动态字符串 require 穿透到非 core/data 层；
# 组合根 plugin_host 负责按名装配各层模块，是唯一白名单。
CORE_DYNAMIC_ALLOW = {"xread/core/plugin_host.lua"}
for path in sorted(root.glob("xread/core/**/*.lua")):
    rel = path.relative_to(root).as_posix()
    if rel in CORE_DYNAMIC_ALLOW:
        continue
    text = path.read_text(encoding="utf-8", errors="ignore")
    for lineno, line in enumerate(text.splitlines(), 1):
        code = line.split("--", 1)[0]
        for m in re.finditer(r"xread[.][a-z_]+[.][A-Za-z0-9_.]+", code):
            dep = m.group(0)
            dep_layer = dep.split(".")[1]
            if dep_layer not in ("core", "data"):
                violations.append(f"core 动态穿透到其他层: {rel}:{lineno}->{dep}")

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