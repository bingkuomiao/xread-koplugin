#!/bin/bash
# TC-113 0.6.228 四个贴边面板截图几何
# 打开缓存管理、加载管理、更多里的关于本机、测试管理，检查面板上/左/右贴边且无外框。
CASE_ID="113_ui_228_edge_pages"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-113 缓存/加载/关于/测试贴边面板"

force_day_mode
mkdir -p "$RUN_DIR"

check_edge() {
    local name="$1" flow="$2"
    local shot="$RUN_DIR/113_${name}.png"
    SHOT="$shot"
    EMU_LOG="$RUN_DIR/113_${name}.emu.log"
    emu_start "home" "$flow"
    emu_wait_mark "flow=${flow} done" 180 || return 1
    wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
    [ -n "$wid" ] && xdotool windowmove "$wid" 0 0 && sleep 2
    emu_settle 6
    emu_shot
    assert_shot 20000 || return 1
    assert_no_fatal || return 1
    local pos
    pos=$(python3 - "$shot" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("L")
w, h = im.size
px = im.load()
rows = []
for y in range(h):
    bright = sum(1 for x in range(0, w, 4) if px[x, y] > 235)
    if bright > (w // 4) * 0.8:
        rows.append(y)
if not rows:
    print("no panel"); print("verdict=FAIL"); sys.exit()
top, bottom = min(rows), max(rows)
y = top + min(40, max(8, (bottom - top) // 8))
xs = [x for x in range(w) if px[x, y] > 235]
left, right = (min(xs), max(xs)) if xs else (-1, -1)
lm, rm = left, (w - 1 - right) if right >= 0 else w
print("top=%d bottom=%d left_margin=%d right_margin=%d" % (top, bottom, lm, rm))
print("verdict=%s" % ("PASS" if top <= 3 and lm <= 3 and rm <= 3 and bottom > top + 200 else "FAIL"))
PY
)
    log "  ${name}: $pos"
    echo "$pos" | grep -q 'verdict=PASS' || fail "${name} 未贴边或无外框"
    emu_stop
    sleep 2
}

check_edge cache cache_manage
check_edge boot boot_manage
check_edge about about_edge
check_edge test test_manage_panel

case_finish
