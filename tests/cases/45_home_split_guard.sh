#!/bin/bash
# TC-45 feature_home 拆分守卫（0.6.209）
# 断言：feature_home <=1800 行、深嵌套 <=50%，拆分模块存在且可解析。
CASE_ID="45_home_split_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-45 feature_home 拆分守卫"
cd "$KOREADER_DIR" || { fail "无法进入 $KOREADER_DIR"; case_finish; exit 0; }

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
f = __import__("xread_contract").resolve_path("feature/feature_home", root)
lines = f.read_text().splitlines()
deep = sum(1 for l in lines if l.strip() and not l.lstrip().startswith("--")
           and len(l) - len(l.lstrip(" ")) >= 16)
ratio = deep / max(1, len(lines)) * 100
print(f"feature_home lines={len(lines)} deep={deep} ratio={ratio:.1f}%")
assert len(lines) <= 1800, "feature_home >1800"
assert ratio <= 50, "feature_home 深嵌套 >50%"
# 0.7.0：home_screen / home_ticker 进了 xread/home/，autotest 仍在 dev/
for m in ("autotest_home_flow", "home_screen", "home_ticker"):
    cands = [root / f"xread/{m}.lua", root / f"xread/home/{m}.lua",
             root / f"dev/{m}.lua"]
    p = next((c for c in cands if c.is_file()), None)
    assert p, f"missing {' / '.join(str(c) for c in cands)}"
PY
[ $? -eq 0 ] || fail "feature_home 行数/嵌套/拆分模块不达标"

for f in xread/feature/feature_home.lua xread/feature/home_sync.lua dev/autotest_home_flow.lua xread/home/home_screen.lua xread/home/home_ticker.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
