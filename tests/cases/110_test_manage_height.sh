#!/bin/bash
# TC-110 0.6.226 测试管理面板底部留白
# 背景：旧版强制 panel_h 至少 56% 屏高，四行控件 + 状态 + 日志路径下面留出大块白底。
# 0.6.226 改为按内容高度收紧。本用例打开测试管理并截屏，量「最后一行内容」到面板
# 底边的距离，要求 <= 70px（正常应为 padding+边框的 20~40px）。
CASE_ID="110_test_manage_height"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-110 测试管理面板底部留白"

force_day_mode
emu_start "home" "test_manage_panel"
emu_wait_mark "flow=test_manage_panel done" 180
wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
[ -n "$wid" ] && xdotool windowmove "$wid" 0 0 && sleep 2
emu_settle 6
emu_shot
assert_shot 20000
assert_no_fatal

pos=$(python3 - "$SHOT" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("L")
w, h = im.size
px = im.load()
# 面板是白色大块：按行统计白像素比例，>80% 的连续区域即面板
panel_rows = []
for y in range(h):
    bright = sum(1 for x in range(0, w, 4) if px[x, y] > 235)
    if bright > (w // 4) * 0.8:
        panel_rows.append(y)
if not panel_rows:
    print("no panel"); print("verdict=FAIL"); sys.exit()
top, bottom = min(panel_rows), max(panel_rows)
# 面板内部最后一处深色内容（排除左右边框和底部 12px 边框区）
last = top
for y in range(top + 12, max(top + 13, bottom - 12)):
    dark = sum(1 for x in range(30, w - 30, 4) if px[x, y] < 220)
    if dark >= 2:
        last = y
gap = bottom - last
print("panel_top=%d panel_bottom=%d panel_h=%d last_content=%d bottom_gap=%d"
      % (top, bottom, bottom - top + 1, last, gap))
print("verdict=%s" % ("PASS" if gap <= 70 else "FAIL"))
PY
)
log "  $pos"
echo "$pos" | grep -q 'verdict=PASS' || fail "测试管理面板底部留白过大"

case_finish
emu_stop
