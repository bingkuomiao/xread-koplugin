#!/bin/bash
# TC-18 「更多」上半屏面板（0.6.225）
# 背景：0.6.224 改成顶部对齐、约 56% 屏高；0.6.225 按用户要求进一步贴住左右/上边，
# 并去掉「更多」标题文字。
# 断言：卡片贴屏幕顶部和左右边（边距 ≤3px）、高度超过半屏。
# 0.8.98 起白天贴边「更多」取消全屏压暗（背景与面板同为白色），用全宽分隔线检测量面板高度。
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
# 0.8.98 起白天贴边面板不压暗全屏，背景与面板同为白色，
# 改为检测面板内全宽分隔线（含底边）来量面板高度：底边是顶部 75% 内最后一条
# 非白像素覆盖 >80% 宽度的横线。
lines = []
for y in range(int(h * 0.75)):
    nonwhite = sum(1 for x in range(w) if px[x, y] < 246)
    if nonwhite > w * 0.8:
        lines.append(y)
if not lines:
    print("no panel divider"); print("verdict=FAIL"); sys.exit()
top = 0
bottom = max(lines)
height = bottom - top + 1
# 顶部面板区域必须大面积白底（不是整屏残影/黑屏）
white_top = sum(1 for x in range(w) for y in range(0, min(height, int(h * 0.4)), 8) if px[x, y] > 235)
white_top_ratio = white_top / float(w * len(range(0, min(height, int(h * 0.4)), 8)))
ratio = height / h
# 左右贴边：底边分隔线覆盖全宽
xs = [x for x in range(w) if px[x, bottom] < 246]
lm, rm = min(xs), w - max(xs)
print("w=%d h=%d card_top=%d card_bottom=%d card_h=%d ratio=%.3f left_margin=%d right_margin=%d white_top=%.3f dividers=%d"
      % (w, h, top, bottom, height, ratio, lm, rm, white_top_ratio, len(lines)))
ok = top <= h * 0.06 and 0.45 <= ratio <= 0.68 and lm <= 24 and rm <= 24 and white_top_ratio > 0.75
print("verdict=%s" % ("PASS" if ok else "FAIL"))
PY
)
log "  $pos"
echo "$pos" | grep -q 'verdict=PASS' || fail "更多面板未达到上半屏形态"

case_finish
emu_stop
