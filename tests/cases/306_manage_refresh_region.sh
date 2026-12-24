#!/bin/bash
# TC-306 管理页按钮局部刷新（只刷新变化控件区域）+ 关于本机检查更新不关闭重开整页
CASE_ID="306_manage_refresh_region"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-306 管理页按钮局部刷新与检查更新无整页重开"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
from xread_contract import read_text
root = Path(sys.argv[1])

rep = read_text("uikit/repaint", root)
assert "function M.region_of(...)" in rep, "缺少 Repaint.region_of 局部区域合并工具"
assert "w._screen_rect or w.dimen" in rep and "d.x and d.y and d.w and d.h" in rep, \
    "region_of 未兼容 ParamRow/_screen_rect 与普通 dimen"
assert "return Geom:new{ x = x1, y = y1," in rep, "region_of 未返回 Geom 区域"

test = read_text("menus/test", root)
assert "local function paint(region)" in test, "测试管理 paint 未接收局部 region"
assert "Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect)" in test, \
    "测试管理未把 region 传给 setDirty"
for token in ("Repaint.region_of(level_btns[1], level_btns[2], level_btns[3], level_box)",
              "Repaint.region_of(test_btn, status_box)",
              "Repaint.region_of(open_btn)",
              "Repaint.region_of(diag_btn, status_box, backend_box)",
              "Repaint.region_of(log_btn, status_box)"):
    assert token in test, "测试管理按钮刷新缺少区域: %s" % token
assert "force_panel = true" in test, "状态行改高未回退面板区域刷新"

cache = read_text("menus/cache", root)
assert "local function refreshDialog(region)" in cache and \
       "Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect)" in cache, \
       "缓存管理 refreshDialog 未支持局部 region"
for token in ("Repaint.region_of(stepper_row and stepper_row[3])",
              "Repaint.region_of(depth_row and depth_row[3])",
              "Repaint.region_of(opt_row and opt_row[3])",
              "Repaint.region_of(seg_row and seg_row[3])",
              "Repaint.region_of(usage_boxes[1], usage_boxes[2])"):
    assert token in cache, "缓存管理按钮刷新缺少区域: %s" % token

boot = read_text("menus/boot_manage", root)
assert "local function refreshBootManage(region)" in boot and \
       "Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect)" in boot, \
       "插件管理 refreshBootManage 未支持局部 region"
for token in ("Repaint.region_of(boot_rows[cur], boot_rows[key])",
              "Repaint.region_of(layout_rows[shelf_cur], layout_rows[key])",
              "Repaint.region_of(idle_row)",
              "Repaint.region_of(cover_row)"):
    assert token in boot, "插件管理按钮刷新缺少区域: %s" % token
assert "Repaint.region_of(pin_row, pin_change_row)" in test, "维护管理 PIN 行刷新缺少区域"

about = read_text("menus/update_about", root)
assert "close_and(function() SHARED.services.update.checkForUpdateInteractive(self) end)" not in about, \
    "检查更新仍先关闭关于本机整页再打开弹窗"
assert "SHARED.services.update.checkForUpdateInteractive(self)" in about, "检查更新入口缺失"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/uikit/repaint.lua", "xread/menus/test.lua", "xread/menus/cache.lua",
            "xread/menus/boot_manage.lua", "xread/menus/update_about.lua",
            "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("manage_refresh_region=1")
PY
[ "$?" -eq 0 ] || fail "管理页局部刷新/检查更新契约未通过"

case_finish
