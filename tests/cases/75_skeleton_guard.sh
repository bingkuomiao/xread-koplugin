#!/bin/bash
# TC-75 启动骨架屏守卫（0.6.212 / 性能-4）
# 断言：骨架模块存在、只做本地绘制、showHome 首屏走“骨架 → 下一拍构建”，
# 且不会在已有首页时重复插入骨架。
CASE_ID="75_skeleton_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-75 启动骨架屏守卫"

SKEL="$PLUGIN_SRC/xread/uikit/skeleton.lua"
HOME="$PLUGIN_SRC/xread/home/home_screen.lua"
[ -f "$SKEL" ] || fail "缺少 skeleton.lua"

python3 - "$SKEL" "$HOME" "$PLUGIN_SRC/_meta.lua" <<'PY'
import sys, re
from pathlib import Path
skel, home, meta = [Path(p) for p in sys.argv[1:4]]
s = skel.read_text(encoding="utf-8")
h = home.read_text(encoding="utf-8")

assert "function M.show" in s, "skeleton 缺少 M.show"
assert "function Skeleton:close" in s, "skeleton 缺少 close"
assert "paintRect" in s, "skeleton 没有绘制占位底"
for banned in ("HttpClient", "xread.net.client", "socket.http", "getBookshelf"):
    assert banned not in s, f"skeleton 不应依赖 {banned}"

assert 'require("xread.uikit.skeleton")' in h, "showHome 未接入 skeleton"
assert "self._home_skeleton_pending" in h, "缺少骨架防重入"
assert "self._home_skip_skeleton" in h, "缺少骨架后跳过标记"
assert ("UIManager:scheduleIn(0.15" in h) or ("Timer.after(Timer.key_for(self, \"skeleton\"), 0.15" in h), "骨架后没有让出一拍"
# 只在“当前没有首页实例”时插入
cond = h[h.find("api.showHome = function(self, page)"):]
cond = cond[:cond.find("Perf.begin")]
assert "not self._home_view" in cond, "骨架未限定首次进入"
assert "not self._home_skip_skeleton" in cond, "骨架未尊重跳过标记"

m = re.search(r'version\s*=\s*"([0-9.]+)"', meta.read_text(encoding="utf-8"))
assert m, "版本号缺失"
assert tuple(int(x) for x in m.group(1).split(".")) >= (0, 6, 218), "版本早于 0.6.218"
print("skeleton_guard=1")
PY
[ "$?" -eq 0 ] || fail "骨架屏接入不达标"

for f in xread/uikit/skeleton.lua xread/home/home_screen.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
