#!/bin/bash
# TC-148 0.6.277：内部 require 统一点号（模块单实例）+ ui_kit.clamp 转发删除
CASE_ID="148_277_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-148 0.6.277 模块单实例契约"

python3 - "$PLUGIN_SRC" <<'PY'
import re
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 277), f"版本号低于 0.6.277：{ver}"

# ---------- ① 包内（不含 dev/tools）不许再有斜杠形态的内部 require ----------
slash = []
for f in sorted(root.rglob("*.lua")):
    rel = str(f.relative_to(root)).replace("\\", "/")
    if rel.startswith(("dev/", "tools/", "release/")):
        continue
    for i, line in enumerate(read(rel).splitlines(), 1):
        if line.lstrip().startswith("--"):
            continue
        for m in re.finditer(r'require\("(xread/[^"]*)"\)', line):
            slash.append(f"{rel}:{i}: {m.group(1)}")
assert not slash, "仍有斜杠 require：" + "; ".join(slash[:5])

# ---------- ② timer 只有一条入口：全部点号，且没有第二份实例可被加载 ----------
timer_hits = []
for f in sorted(root.rglob("*.lua")):
    rel = str(f.relative_to(root)).replace("\\", "/")
    if rel.startswith(("dev/", "tools/", "release/")):
        continue
    t = read(rel)
    timer_hits += [(rel, m.group(0)) for m in re.finditer(r'require\("xread[./]core[./]timer"\)', t)]
assert timer_hits, "找不到 core/timer 的引用"
bad = [h for h in timer_hits if "/" in h[1]]
assert not bad, f"timer 仍有斜杠写法：{bad[:3]}"
assert len({h[1] for h in timer_hits}) == 1, "timer 存在两种写法"

# ---------- ③ ui_kit 不再包一层 clamp，实现在 metrics 叶子 ----------
kit = read("xread/uikit/ui_kit.lua")
assert "M.clamp" not in kit, "ui_kit 仍在转发 clamp（两份入口）"
assert "function M.scaled" in kit and "function M.fill_round" in kit, "ui_kit 其他原语被误删"
metrics = read("xread/core/metrics.lua")
assert "function M.clamp(v, a, b)" in metrics, "metrics 里的 clamp 实现丢了"
for rel in ("xread/reader/quick_panel.lua", "xread/book/reading_stats.lua"):
    t = read(rel)
    assert "UiKit.clamp" not in t, f"{rel} 仍在用 UiKit.clamp"
    assert 'require("xread.core.metrics").clamp' in t, f"{rel} 没有直连 core.metrics.clamp"

# ---------- ④ lint 有 R9，且基线没有被放宽 ----------
lint = read("tools/lint_xread.py")
assert "def slash_requires()" in lint and "R9 内部模块斜杠 require" in lint, "lint 缺 R9"
assert "slash_require={len(slash_requires())}" in lint, "lint 汇总行没有输出 slash_require"

print("contracts_277=1")
PY
[ "$?" -eq 0 ] || fail "0.6.277 静态契约未通过"

# 运行时：启动链跑完后 package.loaded 里不许有斜杠键，点号写法命中同一张表
EMU_TIMEOUT=340 emu_start "home" "module_identity_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=module_identity_unit done" 150
emu_settle 3
assert_no_fatal
line=$(grep -m1 'flow=module_identity_unit done' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 module_identity_unit 标记"
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "模块单实例自判不是 PASS"
echo "$line" | grep -q 'slash_keys=0' || fail "package.loaded 里仍有斜杠形态的内部模块键"

case_finish
