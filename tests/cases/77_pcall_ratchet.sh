#!/bin/bash
# TC-77 A3 pcall 棘轮与热点覆盖（0.6.211）
# 验收：lint 裸 pcall 总数 ≤700；feature_home 热点已改用 Err.safe；
#      两套开发 flow 已移出生产目录，main/feature_home 只在验收环境按需加载。
CASE_ID="77_pcall_ratchet"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-77 A3 pcall 棘轮与热点覆盖"

LINT="$PLUGIN_SRC/tools/lint_xread.py"
HOME_SRC="$PLUGIN_SRC/xread/feature/feature_home.lua"
MAIN_SRC="$PLUGIN_SRC/main.lua"
[ -f "$LINT" ] || fail "找不到 lint 脚本: $LINT"
[ -f "$HOME_SRC" ] || fail "找不到 feature_home.lua"
[ -f "$MAIN_SRC" ] || fail "找不到 main.lua"

for f in "$HOME_SRC" "$MAIN_SRC" "$PLUGIN_SRC/dev/autotest_flows.lua" "$PLUGIN_SRC/dev/autotest_home_flow.lua"; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$(basename "$f") 语法错误: $out"
done

python3 - "$PLUGIN_SRC" <<'PY'
import json, re, sys
from pathlib import Path
root = Path(sys.argv[1])
lint = root / "tools" / "lint_xread.py"
base = root / "tools" / "lint_baseline.json"
import subprocess
out = subprocess.run([sys.executable, str(lint)], cwd=str(root), text=True, capture_output=True)
text = out.stdout + out.stderr
print(text.strip())
m = re.search(r"pcall=(\d+)", text)
if out.returncode != 0 or not m:
    print("FAIL: lint 未通过")
    sys.exit(1)
pcall = int(m.group(1))
if pcall > 700:
    print(f"FAIL: pcall={pcall} > 700")
    sys.exit(1)
data = json.loads(base.read_text(encoding="utf-8")) if base.exists() else {}
if data.get("pcall_count", 9999) > 700:
    print(f"FAIL: 基线 pcall_count={data.get('pcall_count')} > 700")
    sys.exit(1)

home = (__import__("xread_contract").resolve_path("xread/feature/feature_home.lua", root)).read_text(encoding="utf-8")
if home.count("Err.safe(") < 20:
    print("FAIL: feature_home Err.safe 覆盖不足")
    sys.exit(1)
main = __import__("xread_contract").resolve_path("main.lua", root).read_text(encoding="utf-8")
if "XREAD_AUTOTEST_FLOW" not in main or 'require, "dev.autotest_flows"' not in main:
    print("FAIL: main 未按需从 dev 加载 reader flow")
    sys.exit(1)
if 'require("xread.autotest_flows")' in main or 'require("xread.autotest_home_flow")' in main:
    print("FAIL: 仍存在生产目录硬 require")
    sys.exit(1)
print(f"pcall_ratchet={pcall} baseline={data.get('pcall_count')} err_safe_home={home.count('Err.safe(')}")
PY
[ "$?" -eq 0 ] || fail "A3 pcall 棘轮/热点覆盖未通过"

case_finish
