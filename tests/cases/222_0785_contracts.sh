#!/bin/bash
# TC-222 0.7.86：
# ① 3x3 布局时首页书架预览为 3 列×1 行，每页最多 3 本；4x4 保持 4 列×2 行最多 8 本。
# ② 首页分页、列数、行数均同步传给布局层与分页计算。
# ③ 版本号推进到 0.7.88。
CASE_ID="222_0785_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-222 0.7.86 3x3 首页预览 3列×1行"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

home = read("xread/home/home_screen.lua")
assert "local shelf_home_rows = (shelf_cols == 3) and 1 or 2" in home, "3x3 首页行数未固定为 1 行"
assert "local per_page = shelf_cols * shelf_home_rows" in home, "首页每页数量未按列数×首页行数计算"
assert "shelf_home_rows = shelf_home_rows" in home, "首页未把行数传给布局层"

layout = read("xread/home/layout.lua")
assert "self.opts.shelf_home_rows or 2" in layout, "首页网格未读取布局行数"
assert layout.count("self.opts.shelf_home_rows or 2") >= 2, "首页横竖屏渲染未全部接入首页行数"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/home/home_screen.lua", "xread/home/layout.lua",
            "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0785_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.86 静态契约未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/222_home_layout.png"
emu_start "home" "home_layout_follow"
emu_wait_mark "flow=home_layout_follow done" 180
assert_no_fatal
emu_stop
grep -q 'home_layout_mode mode=3x3 cols=3 rows=1 books=3' "$EMU_LOG" || fail "3x3 首页未切换为 3列×1行 / 3本"
grep -q 'home_layout_mode mode=4x4 cols=4 rows=2 books=8' "$EMU_LOG" || fail "4x4 首页未保持 4列×2行 / 8本"
grep -q 'flow=home_layout_follow done 3x3=3x1/3 4x4=4x2/8 verdict=PASS' "$EMU_LOG" || fail "首页布局跟随流程未通过"
for tag in 3x3 4x4; do
    shot="$EMU_LOG_DIR/222_home_layout_${tag}.png"
    [ -s "$shot" ] || fail "缺少首页布局截图 $shot"
    sz=$(stat -c %s "$shot"); [ "$sz" -gt 5000 ] || fail "首页布局截图无效 $shot size=$sz"
done
grep -E 'home_layout_mode|home_layout_follow' "$EMU_LOG" | tail -6 | while read -r l; do log "  $l"; done

case_finish