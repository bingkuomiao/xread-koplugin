#!/bin/bash
# TC-136 正文昼夜切换画面（像素级，0.6.270 新增）
# 背景：0.6.268 改了切换顺序，但真机仍是「切夜晚整页黑 / 切日间整页黑」。
# 0.6.270 定位：applyBookNightCss 恢复日间时 cre_background_color 常为 nil，
# 于是「设回白底」被整段跳过，黑底 + 黑字 = 整页黑。修好后重跑此用例锁定。
# 做法：进阅读页后开书内夜晚 → 0.7s / 3.0s 各截一张；再切回 → 同样两张。
# 判据：每帧不许是纯色；夜晚帧深色为主且能看见字；日间帧浅色为主且能看见字；
#       并且 0.7s 早帧就要稳定（不许闪一下）。
CASE_ID="136_night_paint"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-136 正文昼夜切换画面"

# 0.6.288（夹具根治）：原来直接开书架第一项，而书架第一项现在是「第01集」这类
# 漫画/视频条目（正文 1 页、没有图），昼夜切换时截到的是空页 → 四帧全判「整屏黑/白」。
# 改用本地夹具书（40 章、每章多页正文），跳第 3 章再切昼夜，判据不变且脱网。
export XREAD_AUTOTEST_JUMP="${TC136_JUMP:-3}"
export XREAD_AUTOTEST_BOOK="${TC136_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

force_day_mode
rm -f /tmp/xr_night_*.png
novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"
emu_start "open" "book_night"
emu_wait_mark "flow=book_night done" 200
emu_settle 3
assert_no_fatal

if grep -q 'attempt to index global\|attempt to call a nil value' "$EMU_LOG"; then
    fail "切换过程中有未定义全局/空函数调用"
fi

out=$(python3 - <<'PY'
import os
from PIL import Image

FRAMES = [
    ("on_early", "night"), ("on_late", "night"),
    ("off_early", "day"), ("off_late", "day"),
]
bad = []
res = {}
for tag, want in FRAMES:
    p = "/tmp/xr_night_%s.png" % tag
    if not os.path.exists(p):
        bad.append("%s: 没有截图" % tag)
        continue
    im = Image.open(p).convert("L")
    w, h = im.size
    # 只看正文区：去掉顶部标题条和底部页码条
    box = (int(w * 0.04), int(h * 0.06), int(w * 0.96), int(h * 0.92))
    px = list(im.crop(box).getdata())
    n = len(px)
    dark = sum(1 for v in px if v < 64) / n
    bright = sum(1 for v in px if v > 200) / n
    mid = 1.0 - dark - bright
    res[tag] = "dark=%.3f/bright=%.3f/mid=%.3f" % (dark, bright, mid)
    if dark > 0.98:
        bad.append("%s: 整屏黑（看不出字）" % tag)
    elif bright > 0.98:
        bad.append("%s: 整屏白（看不出字）" % tag)
    elif want == "night" and dark < 0.60:
        bad.append("%s: 夜晚帧底色不够深" % tag)
    elif want == "night" and mid < 0.005:
        bad.append("%s: 夜晚帧没有正文像素" % tag)
    elif want == "day" and bright < 0.60:
        bad.append("%s: 日间帧底色不够浅" % tag)
    elif want == "day" and mid < 0.005:
        bad.append("%s: 日间帧没有正文像素" % tag)
# 早帧/晚帧必须同结论，防「先闪一下再稳」
for a, b in (("on_early", "on_late"), ("off_early", "off_late")):
    if res.get(a) != res.get(b):
        bad.append("%s 与 %s 画面不一致（存在闪烁）: %s vs %s" % (a, b, res.get(a), res.get(b)))
for tag, _ in FRAMES:
    if tag in res:
        print("night_paint %s %s" % (tag, res[tag]))
print("verdict=%s" % ("FAIL" if bad else "PASS"))
if bad:
    print("fails=" + " | ".join(bad))
PY
)
echo "$out"
log "$(echo "$out" | tr '\n' ' ')"

echo "$out" | grep -q 'verdict=PASS' || fail "昼夜切换画面异常: $(echo "$out" | sed -n 's/^fails=//p')"

case_finish
emu_stop
novel_src_stop
settings_restore
