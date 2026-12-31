#!/bin/bash
# TC-116 漫画跨话落点运行态验收（0.6.229）
# 三话本地 CBZ（每话 3 页）：
#   1) 跳章落章首，且换章后残余翻页不能把页码推走；
#   2) 回翻落上一话最后一页；
#   3) 正常正向跨话落下一话第一页，反向跨话落上一话最后一页；
#   4) 目录点章（无 land 老路径）落章内第一页；
#   5) 落点锁窗口内 1.35s 的残余向前翻页不能把落章末的页码推走。
CASE_ID="116_comic_chapter_land"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-116 漫画跨话落点"

python3 - <<'PY'
import os, zipfile
try:
    from PIL import Image, ImageDraw
except Exception as e:
    raise SystemExit("PIL unavailable: %s" % e)
for i in (1, 2, 3):
    p = "/tmp/xr_comic_ch%d.cbz" % i
    with zipfile.ZipFile(p, "w", zipfile.ZIP_STORED) as z:
        for j in (1, 2, 3):
            im = Image.new("L", (600, 800), 180)
            d = ImageDraw.Draw(im)
            d.rectangle((40, 40, 560, 760), outline=0, width=6)
            d.text((80, 100), "CH%d P%d" % (i, j), fill=0)
            raw = im.tobytes()
            # 直接写原始灰度数据够大，mupdf 仍按图片条目扩展名识别失败，
            # 因此落盘用 PNG：扩展名与内容一致。
            import io
            buf = io.BytesIO(); im.save(buf, "PNG")
            z.writestr("000%d_%04d.png" % (i, j), buf.getvalue())
        z.writestr("padding.bin", b"0" * 2048)
print("fixtures=3")
PY
[ "$?" -eq 0 ] || fail "漫画夹具生成失败"

export XREAD_COMIC_CH1=/tmp/xr_comic_ch1.cbz
export XREAD_COMIC_CH2=/tmp/xr_comic_ch2.cbz
export XREAD_COMIC_CH3=/tmp/xr_comic_ch3.cbz

emu_start "open" "comic_chapter_land_unit"
emu_wait_mark "comic_chapter_land_unit" 240
assert_no_fatal

line=$(grep -m1 'comic_chapter_land_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "漫画跨话落点未通过"
echo "$line" | grep -q 'jump_start1 idx=1 page=1' || fail "跳章后不是章首"
echo "$line" | grep -q 'jump_end idx=1 page=3' || fail "向前跳章后不是章末"
echo "$line" | grep -q 'jump_start3 idx=3 page=1' || fail "跳第3话后不是章首"
echo "$line" | grep -q 'fwd_cross idx=3 page=1' || fail "正向跨话落点不是下一话章首"
echo "$line" | grep -q 'prev_cross idx=2 page=3' || fail "反向跨话落点不是上一话章末"
# 落章末后再往前翻：必须还在本话（3->2），再到页首(1)，之后才接上一话末页
echo "$line" | grep -q 'inner_back1 idx=2 page=2' || fail "落章末后再往前翻一下就越过整话"
echo "$line" | grep -q 'inner_back2 idx=2 page=1' || fail "章内倒翻到页首失败"
echo "$line" | grep -q 'inner_cross idx=1 page=3' || fail "页首再往前没接上上一话末页"
# 目录点章（真机入口，0.6.229 之前不带 land）：必须落章内第一页，且要挂上漫画落点锁
echo "$line" | grep -q 'catalog_jump idx=3 page=1' || fail "目录点章没落到章内第一页"
awk '/catalog_tap.*i=3/{f=1} f&&/chapter_land\] arm index=3 mode=start/{ok=1} END{exit !ok}' "$EMU_LOG" || fail "目录点章没有落点锁（land 缺失）"
# 布局页数过期（说 2 页、包里 3 页）：页脚要显示包内真实页数，跨章要在真末页之后
echo "$line" | grep -q 'short_footer=2 / 3' || fail "页脚没按包内页数显示（会显示成 2 / 2）"
echo "$line" | grep -q 'last_footer=3 / 3' || fail "真实末页页脚不对"
echo "$line" | grep -q 'short_p3 idx=2 page=3' || fail "真末页被误判成章末"
echo "$line" | grep -q 'short_cross idx=3 page=1' || fail "真末页之后没接上下一话"
# 落点前不再闪：换章前已把目标页写进侧车（KOReader 直接打开在目标页）
grep -q 'comic_prime.*land=start page=1' "$EMU_LOG" || fail "漫画换章没有预写侧车页码（start）"
grep -q 'comic_prime.*land=end page=3' "$EMU_LOG" || fail "漫画换章没有预写侧车页码（end）"
# 漫画目录三档：包在本地就是 cached
echo "$line" | grep -q 'cache_state=2:cached' || fail "漫画目录看不出已缓存"
# 0.6.267（问题归档 #3）：漫画开书/换话只留整屏加载牌，不再弹「切换章节」进度卡。
# 因此这里必须一张都不弹（toast_show=0），且每次换话都走 comic_skip_toast 分支。
echo "$line" | grep -q 'toast_show=0' || fail "漫画换话又弹「切换章节」卡了（toast_show 应为 0）"
grep -q "chapter_switch_key=1 comic_skip_toast=1" "$EMU_LOG" || fail "漫画换话没走跳过进度卡分支"
# 进入漫画换话后的所有换话都不得再输出切换章节文案（开测前小说占位/刷新可能留下多条）
awk '/comic_skip_toast=1/{seen=1} seen && /chapter_switch_text=/{bad=1} END{exit bad}' "$EMU_LOG" || fail "漫画换话仍输出了切换章节文案"

case_finish
emu_stop
