#!/bin/bash
# TC-221 0.7.86：
# ① 首页「我的书架」预览跟随 4x4 / 3x3 布局：4x4 为 4 列×2 行（最多 8 本），3x3 为 3 列×1 行（最多 3 本）。
# ② 插件管理「屏保壁纸」同步按钮改用测试管理页同款 SegButton（cfont 15、120×seg_h、MB.ctl_row）。
# ③ 恢复书架加载页只保留标题与提示，去掉下方占位卡/竖线。
# ④ 版本号推进到 0.7.88。
CASE_ID="221_0784_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-221 0.7.86 首页布局跟随/同步按钮同款/加载页去竖线"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

home = read("xread/home/home_screen.lua")
assert "Layout.shelf_grid(SHARED.services.settings_log.shelfLayoutMode(self))" in home, "首页未读取书架布局模式"
assert "local per_page = shelf_cols * shelf_home_rows" in home, "首页每页数量未按布局列数×首页行数计算"
assert "shelf_columns = shelf_cols" in home, "首页未把列数传给布局层"

layout = read("xread/home/layout.lua")
assert "self.opts and self.opts.shelf_columns" in layout, "首页网格列数未从 opts 读取"
assert "columns ~= 3 and columns ~= 4" in layout, "首页网格列数未限定 3/4"

upd = read("xread/menus/update.lua") + "\n" + read("xread/menus/boot_manage.lua")
assert "SettingRows.segButton(Font:getFace(\"cfont\", 17))" in upd, "同步按钮字体/组件未对齐测试管理页"
assert 'SegButton:new{' in upd and 'text = _("同步")' in upd, "同步按钮未改用 SegButton"
assert "MB.ctl_row(wall_label, wall_btn)" in upd, "同步按钮行未改用 MB.ctl_row"
assert "height = seg_h" in upd and "width = math.min(ctl_w, Screen:scaleBySize(120))" in upd, "同步按钮尺寸未对齐测试管理页"
assert "local wall_btn = Button:new{" not in upd, "同步按钮仍保留旧 Button 实现"

skel = read("xread/uikit/skeleton.lua")
assert "FrameContainer" not in skel and "cards" not in skel, "加载页仍残留占位卡/竖线实现"
assert 'IconRegistry.asset("brand-x.png")' in skel, "加载页品牌 X 未使用首页同款 brand-x.png"
assert 'IconRegistry.widget("brand-x"' in skel and 'fallback_text = "X"' in skel, "加载页品牌 logo 未装配或缺少 X 兜底"
assert 'text = "阅读"' in skel and "self.skeleton_text" in skel, "加载页标题或提示缺失"
assert "HorizontalGroup:new{" in skel, "加载页标题未组合文字与 logo"
assert 'UIManager:show(widget, "full")' in skel, "加载页刷新模式被改动"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/home/home_screen.lua", "xread/home/layout.lua",
            "xread/menus/update.lua", "xread/uikit/skeleton.lua",
            "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0784_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.86 静态契约未通过"

# 模拟器实跑：首页 3x3 / 4x4 布局跟随
export XREAD_SHOT_PATH="$EMU_LOG_DIR/221_home_layout.png"
emu_start "home" "home_layout_follow"
emu_wait_mark "flow=home_layout_follow done" 180
assert_no_fatal
emu_stop
grep -q 'home_layout_mode mode=3x3 cols=3 rows=1 books=3' "$EMU_LOG" || fail "3x3 首页未切换为 3 列 / 1 行 / 3 本"
grep -q 'home_layout_mode mode=4x4 cols=4 rows=2 books=8' "$EMU_LOG" || fail "4x4 首页未保持 4 列 / 8 本"
grep -q 'flow=home_layout_follow done .*verdict=PASS' "$EMU_LOG" || fail "首页布局跟随流程未通过"
for tag in 3x3 4x4; do
    shot="$EMU_LOG_DIR/221_home_layout_${tag}.png"
    [ -s "$shot" ] || fail "缺少首页布局截图 $shot"
    sz=$(stat -c %s "$shot"); [ "$sz" -gt 5000 ] || fail "首页布局截图无效 $shot size=$sz"
done

# 模拟器实跑：加载页无下方竖线
export XREAD_SHOT_PATH="$EMU_LOG_DIR/221_skeleton.png"
emu_start "home" "skeleton_view"
emu_wait_mark "flow=skeleton_view done" 120
assert_no_fatal
emu_stop
grep -q 'flow=skeleton_view done verdict=PASS' "$EMU_LOG" || fail "加载页流程未通过"
[ -s "$EMU_LOG_DIR/221_skeleton.png" ] || fail "缺少加载页截图"
sz=$(stat -c %s "$EMU_LOG_DIR/221_skeleton.png"); [ "$sz" -gt 3000 ] || fail "加载页截图无效 size=$sz"

# 模拟器实跑：插件管理页同步按钮样式截图
emu_start "home" "boot_manage"
emu_wait_mark "flow=boot_manage done" 120
assert_no_fatal
emu_shot
emu_stop
[ -s "$SHOT" ] || fail "缺少插件管理页截图"

grep -E 'home_layout_mode|home_layout_follow|skeleton_view' "$EMU_LOG" | tail -8 | while read -r l; do log "  $l"; done
case_finish