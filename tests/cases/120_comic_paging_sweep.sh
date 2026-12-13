#!/bin/bash
# TC-120 漫画分页全量（0.6.229）
# 三话本地 CBZ（每话 4 页），按真实阅读顺序整段走：
#   第1话 1->4；跨话 -> 第2话 1；1->4；跨话 -> 第3话 1；1->4；
#   第3话 4->1；跨话回第2话 4；4->1；跨话回第1话 4；4->1；
#   跳第2话落第1页 -> +1 -> -1 回原页 -> -1 到第1话末页。
# 每一步都校验（话号 / 话内页码 / 页脚 n / 4）三者一致，且文档页数就是包内 4 页：
# 页码只能 +1，不许跳页、不许重复 —— 即正文（画面）连续。
CASE_ID="120_comic_paging_sweep"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-120 漫画分页全量"

python3 - <<'PY'
import io, zipfile
from PIL import Image, ImageDraw
PER = 4
for i in (1, 2, 3):
    p = "/tmp/xr_sweep_ch%d.cbz" % i
    with zipfile.ZipFile(p, "w", zipfile.ZIP_STORED) as z:
        for j in range(1, PER + 1):
            im = Image.new("L", (600, 800), 200 - i * 10 - j * 5)
            d = ImageDraw.Draw(im)
            d.rectangle((40, 40, 560, 760), outline=0, width=6)
            d.text((80, 100), "CH%d P%d" % (i, j), fill=0)
            buf = io.BytesIO()
            im.save(buf, "PNG")
            z.writestr("%04d_%04d.png" % (i, j), buf.getvalue())
        z.writestr("padding.bin", b"0" * 2048)
print("fixtures=3")
PY
[ "$?" -eq 0 ] || fail "漫画夹具生成失败"

export XREAD_SWEEP_CH1=/tmp/xr_sweep_ch1.cbz
export XREAD_SWEEP_CH2=/tmp/xr_sweep_ch2.cbz
export XREAD_SWEEP_CH3=/tmp/xr_sweep_ch3.cbz

emu_start "open" "comic_paging_sweep_unit"
emu_wait_mark "comic_paging_sweep_unit" 300 || true
emu_settle 3
assert_no_fatal

line=$(grep -m1 'comic_paging_sweep_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
if [ -z "$line" ]; then
    fail "没有 comic_paging_sweep_unit 标记"
else
    echo "$line" | grep -q 'verdict=PASS' || fail "漫画分页全量未通过"
    echo "$line" | grep -q 'start idx=1 p=1 foot=1 / 4' || fail "第1话起点不是第1页"
    # 章内正向全量
    echo "$line" | grep -q 'f_1_2 idx=1 p=2 ' || fail "第1话第2页翻页失败"
    echo "$line" | grep -q 'f_1_4 idx=1 p=4 ' || fail "第1话末页不对"
    echo "$line" | grep -q 'f_3_4 idx=3 p=4 ' || fail "第3话末页不对"
    # 跨话正向
    echo "$line" | grep -q 'f_cross12 idx=2 p=1 ' || fail "第1话末页没有落到第2话第1页"
    echo "$line" | grep -q 'f_cross23 idx=3 p=1 ' || fail "第2话末页没有落到第3话第1页"
    # 章内反向全量
    echo "$line" | grep -q 'b_3_1 idx=3 p=1 ' || fail "第3话倒翻到第1页失败"
    echo "$line" | grep -q 'b_1_1 idx=1 p=1 ' || fail "第1话倒翻到第1页失败"
    # 跨话反向
    echo "$line" | grep -q 'b_cross32 idx=2 p=4 ' || fail "第3话首没有回到第2话末页"
    echo "$line" | grep -q 'b_cross21 idx=1 p=4 ' || fail "第2话首没有回到第1话末页"
    # 跳话落第一页后前后翻
    echo "$line" | grep -q 'j_start idx=2 p=1 ' || fail "跳第2话没有落到第1页"
    echo "$line" | grep -q 'j_fwd idx=2 p=2 ' || fail "跳话后向后翻失败"
    echo "$line" | grep -q 'j_back idx=2 p=1 ' || fail "跳话后向前翻没回到第1页"
    echo "$line" | grep -q 'j_back_cross idx=1 p=4 ' || fail "跳话章首再向前翻没回到上一话末页"
    # 页脚必须始终是「话内页码 / 4」，出现别的读数说明页码记账漂了
    if echo "$line" | grep -qE 'foot=[0-9]+ / (1|2|3|5)'; then
        fail "页脚出现非包内页数的读数: $(echo "$line" | grep -oE 'foot=[0-9]+ / (1|2|3|5)' | head -3 | tr '\n' ' ')"
    fi
    if echo "$line" | grep -q 'fails='; then
        fail "存在失败断言: $(echo "$line" | sed -n 's/.*\(fails=[^|]*\).*/\1/p')"
    fi
fi

if grep -q 'chapter_index_out_of_range' "$EMU_LOG" 2>/dev/null; then
    fail "出现章节号越界: $(grep -m1 'chapter_index_out_of_range' "$EMU_LOG")"
fi

case_finish
emu_stop