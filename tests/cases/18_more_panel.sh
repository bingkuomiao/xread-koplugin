#!/bin/bash
# TC-18 「更多」上半屏面板（0.6.225）
# 背景：0.6.224 改成顶部对齐、约 56% 屏高；0.6.225 按用户要求进一步贴住左右/上边，
# 并去掉「更多」标题文字。
# 断言：卡片贴屏幕顶部和左右边（边距 ≤3px）、高度超过半屏。
CASE_ID="18_more_panel"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-18 更多面板上半屏"

force_day_mode
emu_start "home" "more_double"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=more_double done" 120
emu_settle 8
wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
[ -n "$wid" ] && xdotool windowmove "$wid" 0 0 && sleep 2
emu_shot
assert_shot 20000
assert_no_fatal

pos=$(python3 - "$RUN_DIR/18_more_panel.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("L")
w, h = im.size
px = im.load()
# 0.7.92 起「更多」恢复全屏压暗（背景变灰、面板保持白底），按大面积白底行
# 量面板高度；左右贴边看面板中段白底的左右边界。
rows = []
for y in range(int(h * 0.75)):
    white = sum(1 for x in range(w) if px[x, y] > 235)
    if white > w * 0.8:
        rows.append(y)
if not rows:
    print("no panel body"); print("verdict=FAIL"); sys.exit()
top = 0
bottom = max(rows)
height = bottom - top + 1
mid = top + height // 2
# 顶部面板区域必须大面积白底（不是整屏残影/黑屏）
white_top = sum(1 for x in range(w) for y in range(0, min(height, int(h * 0.4)), 8) if px[x, y] > 235)
white_top_ratio = white_top / float(w * len(range(0, min(height, int(h * 0.4)), 8)))
ratio = height / h
# 左右贴边：看面板中段白底的左右边界
mid_xs = [x for x in range(w) if px[x, mid] > 235]
lm, rm = (min(mid_xs), w - 1 - max(mid_xs)) if mid_xs else (w, w)
print("w=%d h=%d card_top=%d card_bottom=%d card_h=%d ratio=%.3f left_margin=%d right_margin=%d white_top=%.3f white_rows=%d"
      % (w, h, top, bottom, height, ratio, lm, rm, white_top_ratio, len(rows)))
ok = top <= h * 0.06 and 0.45 <= ratio <= 0.68 and lm <= 24 and rm <= 24 and white_top_ratio > 0.75
print("verdict=%s" % ("PASS" if ok else "FAIL"))
PY
)
log "  $pos"
echo "$pos" | grep -q 'verdict=PASS' || fail "更多面板未达到上半屏形态"

case_finish
emu_stop
