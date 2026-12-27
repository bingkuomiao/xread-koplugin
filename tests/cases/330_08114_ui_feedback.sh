#!/bin/bash
# TC-330 0.8.114 真机 UI 三项反馈：
#   1) 更多/缓存/维护/关于本机/正文设置等贴边弹窗下边沿增加整宽黑色边线；
#   2) 关于本机异步回填后端版本只刷该取值行，贴边面板上屏不走整屏压暗刷新；
#   3) 维护管理日志区按钮状态变化只刷局部区域，首次导出出现后端地址走 defer 合并刷新。
CASE_ID="330_08114_ui_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-330 0.8.114 底边黑线与局部刷新"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
from xread_contract import read_text, resolve_path
plugin = Path(os.environ["PLUGIN_SRC"])

modal = read_text("uikit/modal", plugin)
assert 'local Blitbuffer = require("ffi/blitbuffer")' in modal, "Modal 未引入 Blitbuffer"
assert "opts.bottom_rule == true" in modal and "self._xread_bottom_rule" in modal, \
    "Modal 未支持底部黑色边线绘制"
assert "bb:paintRect(px, math.floor(py + fh - rule), fw, rule, Blitbuffer.COLOR_BLACK)" in modal, \
    "Modal 底部边线未按整宽黑色绘制"

mb = read_text("panels/menu_builder", plugin)
assert "dim_backdrop = not edge" in mb, "贴顶/整屏卡片未取消全屏压暗"
assert "bottom_rule = edge and not fullscreen" in mb, "贴顶弹窗未启用底部黑色边线"

mp = read_text("panels/more_panel", plugin)
assert "bottom_rule = flush" in mp and "dim_backdrop = not flush" in mp, \
    "更多面板未启用整宽黑色底边或无压暗"
assert "if idx < #items then\n                rows[#rows + 1] = MenuBuilder.divider(inner_w, row_inset, row_inset)" in mp, \
    "更多面板末行下方仍残留内缩灰色分隔线"

info = read_text("panels/info_panel", plugin)
assert "function InfoPanel:repaint_row(key)" in info and "Repaint.region_of(w)" in info, \
    "InfoPanel 缺少按取值行局部刷新"
about = read_text("menus/update_about", plugin)
assert 'panel:repaint_row("server")' in about and "panel:repaint()" not in about, \
    "关于本机版本回填仍整面板刷新"

tst = read_text("menus/test", plugin)
assert "force_panel" not in tst, "维护管理仍残留整面板 force_panel"
assert "local function setStatus(text)" in tst and "return region" in tst, \
    "维护管理 setStatus 未返回局部区域"
assert "paint_with(Repaint.region_of(test_btn), sr)" in tst and \
       "paint_with(Repaint.region_of(log_btn), sr)" in tst, \
    "维护管理测试/清除按钮未合并局部刷新区域"
assert 'Repaint.close(dialog, "defer")' in tst, "首次导出重开面板未走 defer 合并刷新"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/modal", "panels/menu_builder", "panels/more_panel",
            "panels/info_panel", "menus/update_about", "menus/test"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08114_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.114 UI 静态契约未通过"

force_day_mode
emu_start "home" "more_panel_view"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=more_panel_view done" 120
emu_settle 6
wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
[ -n "$wid" ] && xdotool windowmove "$wid" 0 0 && sleep 2
emu_shot
assert_shot 20000
assert_no_fatal
line=$(python3 - "$RUN_DIR/330_08114_ui_feedback.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("L")
w, h = im.size
px = im.load()
cands = []
for y in range(4, int(h * 0.85)):
    dark = sum(1 for x in range(w) if px[x, y] < 110)
    if dark < w * 0.9 or y < 4:
        continue
    above = sum(1 for x in range(w) if px[x, y - 3] > 230)
    if above > w * 0.85:
        cands.append(y)
if not cands:
    print("bottom_rule=none"); print("verdict=FAIL"); sys.exit()
y = max(cands)
# 黑线应至少 1px，贯穿全宽，且紧贴白色面板内底边
thick = 0
yy = y
while yy < h and sum(1 for x in range(w) if px[x, yy] < 110) >= w * 0.9:
    thick += 1; yy += 1
print("bottom_rule y=%d thick=%d w=%d h=%d" % (y, thick, w, h))
print("verdict=%s" % ("PASS" if thick >= 1 else "FAIL"))
PY
)
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "更多面板下边沿未出现整宽黑色边线"

case_finish
emu_stop