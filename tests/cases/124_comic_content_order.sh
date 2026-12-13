#!/bin/bash
# TC-124 漫画内容级连续性（像素比对，0.6.232 新增）
# 补 120_comic_paging_sweep 的缺口：那条只校验「话号 / 话内页码 / 页脚」的记账，
# 页数不变但顺序错排时全对，画面却已经错。这里夹具每页整页一种唯一灰阶，
# 翻一页截一张图，用例端读中心像素分类，按预期色序比对。
CASE_ID="124_comic_content_order"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-124 漫画内容级连续性（像素）"

python3 - <<'PY'
import io, zipfile
from PIL import Image
# 每页唯一灰阶，间隔 50：30 / 80 / 130 / 180，归类时不会混
G = {1: 30, 2: 80, 3: 130, 4: 180}
with zipfile.ZipFile("/tmp/xr_px_ch1.cbz", "w", zipfile.ZIP_STORED) as z:
    for j, g in G.items():
        im = Image.new("L", (600, 800), g)
        buf = io.BytesIO()
        im.save(buf, "PNG")
        z.writestr("%04d_%04d.png" % (1, j), buf.getvalue())
print("fixture pages=%d" % len(G))
PY
[ "$?" -eq 0 ] || fail "像素夹具生成失败"

export XREAD_PX_CH1=/tmp/xr_px_ch1.cbz
rm -f /tmp/xr_px_*.png

emu_start "open" "comic_pixel_order_unit"
emu_wait_mark "comic_pixel_order_unit" 300 || true
emu_settle 3
assert_no_fatal

line=$(grep -m1 'comic_pixel_order_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
if [ -z "$line" ]; then
    fail "没有 comic_pixel_order_unit 标记"
else
    echo "$line" | grep -q 'verdict=PASS' || fail "像素连续性未通过"
    if echo "$line" | grep -q 'fails='; then
        fail "存在失败断言: $(echo "$line" | sed -n 's/.*\(fails=[^|]*\).*/\1/p')"
    fi
fi

python3 - <<'PY'
import os, sys
from PIL import Image
# 预期色序：第1话 1->4 正向，再 4->3->2->1 倒翻；灰阶 30/80/130/180
EXP = [
    ("px_1", 30), ("px_2", 80), ("px_3", 130), ("px_4", 180),
    ("px_b3", 130), ("px_b2", 80), ("px_b1", 30),
]
LEVELS = [30, 80, 130, 180]
bad = []
for tag, want in EXP:
    p = "/tmp/xr_px_%s.png" % tag
    if not os.path.exists(p):
        bad.append("%s: 没有截图" % tag)
        continue
    im = Image.open(p).convert("L")
    w, h = im.size
    cx, cy = w // 2, h // 2
    # 取中心 21x21 平均，避开页脚/页码叠层
    box = im.crop((cx - 10, cy - 10, cx + 11, cy + 11))
    px = list(box.getdata())
    val = sum(px) / float(len(px))
    if val < 10 or val > 245:
        bad.append("%s: 中心像素异常 %.0f（截图可能全黑/全白）" % (tag, val))
        continue
    got = min(LEVELS, key=lambda x: abs(x - val))
    if abs(got - want) > 25:
        bad.append("%s: 中心灰阶 %.0f 归类 %d，预期 %d" % (tag, val, got, want))
print("pixel_order checked=%d bad=%d" % (len(EXP), len(bad)))
for b in bad:
    print("  " + b)
sys.exit(1 if bad else 0)
PY
rc=$?
[ "$rc" -eq 0 ] || fail "像素色序与预期不一致"
pass "7 次翻页中心灰阶与预期色序一致（正向 1..4、倒翻 4..3..2..1）"

case_finish
