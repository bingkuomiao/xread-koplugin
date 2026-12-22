#!/bin/bash
# TC-137 目录末页从顶部起排（像素级，0.6.271 新增）
# 背景：0.6.265 把 center_off 改成 0，但末页仍然垂直居中——因为右侧列表包在
#      CenterContainer 里，矮的 grid 会被容器居中，改坐标变量没用。
# 判据：末页首项距列表顶边不超过一个行高；末项下面必须留出一大段空白
#      （被居中时上下各占一半，下面不会有这么大的空）。
#
# 0.6.288（夹具根治）：原来挂在 NAS 书架那本书上，书源目录取不到 → 目录页是空的，
# 像素判据每次读同一个 1252px 空页（假失败）。改用本地夹具书（40 章 / 每页 10 行 /
# 末页 4 行），末页才真的「很短」，这条判据才有意义。
CASE_ID="137_catalog_last_page_top"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-137 目录末页顶部对齐"

export XREAD_AUTOTEST_BOOK="${TC137_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

force_day_mode
novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"
emu_start "open" "catalog_last"
emu_wait_mark "flow=catalog_last done" 200
emu_settle 3
assert_no_fatal
emu_shot
assert_shot 20000

out=$(python3 - "$SHOT" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("L")
w, h = im.size
px = im.load()
x0 = int(w * 0.30) + 4
xc = (x0 + w - 8) // 2
def is_row(v):  return v >= 250
def is_gap(v):  return 210 <= v <= 240   # 0.8.34 起目录项底色加深为约 221
start = int(h * 0.06)          # 跳过「目录 / 共 N 章」标题带
first = None
for y in range(start, h):
    if all(is_row(px[xc, y + k]) for k in range(6) if y + k < h):
        first = y
        break
if first is None:
    print("verdict=FAIL fails=找不到目录项白块")
    sys.exit(0)
# 从首项往下走：白=行，短灰=行缝，长灰段=列表结束
y, last, blank = first, first, 0
while y < h:
    v = px[xc, y]
    if is_row(v):
        last = y
        y += 1
        continue
    if is_gap(v):
        k = y
        while k < h and is_gap(px[xc, k]):
            k += 1
        if k - y > 40:        # 大段空白 = 列表到此为止
            blank = k - y
            break
        y = k
        continue
    y += 1
top_gap = first - start
print("first_row=%d top_gap=%d last_row=%d blank=%d h=%d" % (first, top_gap, last, blank, h))
bad = []
if top_gap > 30:
    bad.append("末页首项距顶部 %dpx（>30，仍在垂直居中）" % top_gap)
if blank < 200:
    bad.append("末项下空白只有 %dpx（<200，列表没贴顶）" % blank)
print("verdict=%s" % ("FAIL" if bad else "PASS"))
if bad:
    print("fails=" + " | ".join(bad))
PY
)
echo "$out"
log "$(echo "$out" | tr '\n' ' ')"
echo "$out" | grep -q 'verdict=PASS' || fail "末页未从顶部起排: $(echo "$out" | sed -n 's/^fails=//p')"

case_finish
emu_stop
novel_src_stop
settings_restore
