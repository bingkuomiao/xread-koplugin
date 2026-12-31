#!/bin/bash
# TC-126 漫画「向前跳章 + 目标话无缓存」不得先亮旧话（0.6.233）+ 提示文案用话名（0.6.234）
# 夹具：第 3 话整页灰 200（在读）、第 2 话灰 130、第 1 话灰 60 且故意不落包。
# 验收：① 加载牌整屏近白（像素）；② 向前跳章不立即弹牌，超过 2s 仍在下载才上屏；
#       （0.8.153 起正常打开尽量不弹窗，超时才显示加载牌，不再把第 3 话一直留在屏幕上等下载。）
CASE_ID="126_comic_jump_plate"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-126 漫画跨话加载牌"
# 0.6.289：本用例不启夹具却要在 boot 阶段读「长稳夹具书」的目录，
# 以前靠上一条用例残留的 7791 进程，单独跑/续跑必假红，这里自己起停。
novel_src_start 7791

python3 - <<'PY'
import io, zipfile
from PIL import Image, ImageDraw
for i, gray in ((1, 60), (2, 130), (3, 200)):
    p = "/tmp/xr_plate_ch%d.cbz" % i
    with zipfile.ZipFile(p, "w", zipfile.ZIP_STORED) as z:
        for j in (1, 2, 3):
            im = Image.new("L", (600, 800), gray)
            d = ImageDraw.Draw(im)
            d.rectangle((40, 40, 560, 760), outline=0, width=6)
            d.text((80, 100), "CH%d P%d" % (i, j), fill=255 if gray < 128 else 0)
            buf = io.BytesIO(); im.save(buf, "PNG")
            z.writestr("000%d_%04d.png" % (i, j), buf.getvalue())
        z.writestr("padding.bin", b"0" * 2048)
print("fixtures=3")
PY
[ "$?" -eq 0 ] || fail "漫画夹具生成失败"

export XREAD_PLATE_CH1=/tmp/xr_plate_ch1.cbz
export XREAD_PLATE_CH2=/tmp/xr_plate_ch2.cbz
export XREAD_PLATE_CH3=/tmp/xr_plate_ch3.cbz

rm -f /tmp/xr_plate_unit.png /tmp/xr_plate_open3.png /tmp/xr_plate_jump.png

emu_start "open" "comic_plate_unit"
emu_wait_mark "comic_plate_unit" 300
assert_no_fatal

line=$(grep -m1 'comic_plate_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "加载牌用例未通过"
echo "$line" | grep -q 'unit_active=true' || fail "加载牌没上屏（unit_active）"
echo "$line" | grep -q 'plate_now=false' || fail "向前跳章不应点下即弹加载牌（正常路径不弹窗）"
echo "$line" | grep -q 'plate_deferred=true' || fail "向前跳章缺少延迟上牌标记"
echo "$line" | grep -q 'plate_delayed=true' || fail "超过 2s 仍在加载时加载牌未上屏（旧话仍露着）"
grep -q 'comic_plate.*show index=1' "$EMU_LOG" || fail "日志里没有跳章加载牌延迟上屏记录"
# 0.6.234：提示文案必须是话名，不能是 chapters 下标（否则真机写成「正在取第 314 话」）
grep -q 'comic_open.*label=第215话1 天运高原' "$EMU_LOG" || fail "等待提示仍把数组下标当话号"
grep -q 'comic_open.*toast_skip plate=1' "$EMU_LOG" || fail "加载牌在时仍叠了「正在取第 N 话」提示"
# 0.6.235：位置格「第 N / M」必须用标题里的编号（漫画用话号），不能退回数组下标
echo "$line" | grep -q 'pos_comic=第 215 / 336 话' || fail "漫画位置格没按话号显示（仍在用下标）"
echo "$line" | grep -q 'pos_text=第 421 / 421 章' || fail "文本位置格章号解析回归"

python3 - <<'PY'
import sys
from PIL import Image

def corners_mean(path):
    im = Image.open(path).convert("L")
    w, h = im.size
    pts = [(0.08, 0.08), (0.92, 0.08), (0.08, 0.92), (0.92, 0.92)]
    vals = []
    for fx, fy in pts:
        x, y = int(w * fx), int(h * fy)
        crop = im.crop((max(0, x - 12), max(0, y - 12), min(w, x + 12), min(h, y + 12)))
        vals.append(sum(crop.getdata()) / float(crop.width * crop.height))
    return sum(vals) / len(vals)

unit = corners_mean("/tmp/xr_plate_unit.png")
open3 = corners_mean("/tmp/xr_plate_open3.png")
print("  unit=%.0f open3=%.0f" % (unit, open3))
if unit < 235:
    print("FAIL: 加载牌不是整屏近白（unit=%.0f）" % unit)
    sys.exit(1)
if open3 < 170:
    print("FAIL: 第 3 话打开时不是灰 200 画面（open3=%.0f）" % open3)
    sys.exit(1)
print("  plate_pixel=OK")
PY
[ "$?" -eq 0 ] || fail "加载牌像素判读未通过"

novel_src_stop
case_finish
emu_stop
