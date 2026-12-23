#!/bin/bash
# TC-223 0.7.86：
# ① 插件管理切换书架布局后立即原地重建首页，无需翻页才生效。
# ② hero 卡片封面基准固定沿用旧 4列×2行 几何，不随 3x3 首页预览放大。
# ③ 版本号推进到 0.7.88。
CASE_ID="223_0786_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-223 0.7.86 布局切换即时生效 + hero 封面尺寸不变"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

upd = read("xread/menus/update.lua")
bootm = read("xread/menus/boot_manage.lua")
assert "function api.refreshHomeForShelfLayout(self)" in upd, "缺少首页布局即时刷新方法"
assert "SHARED.services.boot.refreshHomeForShelfLayout(self)" in bootm, "布局切换回调未调用首页即时刷新"
idx = bootm.find("SHARED.services.boot.refreshHomeForShelfLayout(self)")
assert idx > 0 and "refreshBootManage()" in bootm[idx:idx + 220], "布局切换后未局部刷新插件管理"
assert "Repaint.close(dialog)\n                    UIManager:nextTick(function()\n                        SHARED.services.boot.refreshHomeForShelfLayout(self)" not in bootm, "布局切换仍关闭重开插件管理"

layout = read("xread/home/layout.lua")
assert "force_cols" in layout, "_grid_geometry 未支持固定列数基线"
assert layout.count("self:_grid_geometry(m, shelf_w, shelf_grid_h, #books, 2, 4)") == 1, "横屏 hero 封面未固定 4列×2行基线"
assert layout.count("self:_grid_geometry(m, w, shelf_grid_h, #books, 2, 4)") == 1, "竖屏 hero 封面未固定 4列×2行基线"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/home/layout.lua", "xread/menus/update.lua", "xread/menus/boot_manage.lua",
            "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0786_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.88 静态契约未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/223_home_layout_immediate.png"
emu_start "home" "home_layout_immediate"
emu_wait_mark "flow=home_layout_immediate done" 180
assert_no_fatal
emu_stop
grep -q 'home_layout_immediate mode=4x4 cols=4 rows=2 books=8' "$EMU_LOG" || fail "4x4 首页基线不正确"
grep -q 'home_layout_immediate mode=3x3 refreshed=true cols=3 rows=1 books=3' "$EMU_LOG" || fail "切换 3x3 后首页未立即刷新为 3列×1行 / 3本"
grep -q 'flow=home_layout_immediate done verdict=PASS' "$EMU_LOG" || fail "布局切换即时生效流程未通过"
for tag in 4x4 3x3; do
    shot="$EMU_LOG_DIR/223_home_layout_immediate_${tag}.png"
    [ -s "$shot" ] || fail "缺少即时生效截图 $shot"
    sz=$(stat -c %s "$shot"); [ "$sz" -gt 5000 ] || fail "即时生效截图无效 $shot size=$sz"
done
grep -E 'home_layout_immediate|hero_geom' "$EMU_LOG" | tail -10 | while read -r l; do log "  $l"; done

case_finish