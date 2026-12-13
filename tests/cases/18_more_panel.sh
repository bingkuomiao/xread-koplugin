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
cx = w // 2
bright = [y for y in range(h) if px[cx, y] > 235]
if not bright:
    print("no card"); print("verdict=FAIL"); sys.exit()
top, bottom = min(bright), max(bright)
height = bottom - top + 1
y = top + min(40, max(8, height // 8))
xs = [x for x in range(w) if px[x, y] > 235]
if not xs:
    print("no row"); print("verdict=FAIL"); sys.exit()
left, right = min(xs), max(xs)
lm, rm = left, w - right
ratio = height / h
print("w=%d h=%d card_top=%d card_bottom=%d card_h=%d ratio=%.3f left_margin=%d right_margin=%d"
      % (w, h, top, bottom, height, ratio, lm, rm))
ok = top <= h * 0.06 and 0.45 <= ratio <= 0.68 and lm <= 3 and rm <= 3
print("verdict=%s" % ("PASS" if ok else "FAIL"))
PY
)
log "  $pos"
echo "$pos" | grep -q 'verdict=PASS' || fail "更多面板未达到上半屏形态"

case_finish
emu_stop
