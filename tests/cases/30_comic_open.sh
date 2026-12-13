#!/bin/bash
# TC-30 漫画包「页码 ↔ 第几话」映射（0.6.198 补）
# 背景：漫画是另一条完整链路（CBZ + 页码↔话映射）。之前 24 例回归里一条都没有，
#       只有性能脚本顺手开过漫画书；而漫画的「章内翻页卡住 / 跳到第 1 话 / 页尾话号错」
#       全都由 comic_layout 决定。
# 为什么不在线开漫画：妖神记 的漫画目录接口（comic.mkzcdn.com）目前直接返回空，
#       getChapterList 必失败，在线用例会变成环境性假失败。所以这里用离线 CBZ 造包，
#       验映射算法本身：第1话3页 / 第2话2页 / 第3话1页，共 6 页。
# 步骤：py 造 /tmp/xr_comic_unit.cbz → 首页 mode=home + flow=comic_layout_unit
# 断言：n=3、每话页数/起止页正确、at(4)=2话第1页、at(6)=3话第1页、
#       rangeOf(2)=4-5、describe=1(3p),2(2p),3(1p)、verdict=PASS
CASE_ID="30_comic_open"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-30 漫画页码/话号映射"

CBZ=/tmp/xr_comic_unit.cbz
export XREAD_COMIC_CBZ="$CBZ"
rm -f "$CBZ"

python3 - <<'PY'
import zipfile
# 命名规范：%04d_%04d.jpg = 全书章号_话内页号；第1话3页、第2话2页、第3话1页
entries = ["0001_0001.jpg", "0001_0002.jpg", "0001_0003.jpg",
           "0002_0001.jpg", "0002_0002.jpg",
           "0003_0001.jpg"]
with zipfile.ZipFile("/tmp/xr_comic_unit.cbz", "w") as z:
    for i, name in enumerate(entries):
        z.writestr(name, b"\xff\xd8\xff\xd9")   # 只要条目名，内容不参与映射
print("cbz ready", len(entries))
PY

emu_start "home" "comic_layout_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "comic_layout_unit" 90
emu_settle 3
assert_no_fatal

line=$(grep -m1 'comic_layout_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 comic_layout_unit 标记（CBZ 可能没造出来或 archiver 打不开）"
else
    log "  $line"
    echo "$line" | grep -q 'n=3'            || fail "布局条目数不是 3 话（$(echo "$line" | sed -n 's/.*n=\([0-9]*\).*/\1/p')）"
    echo "$line" | grep -q 'ch1=1/3'        || fail "第 1 话页数/章号不对（期望 1/3）"
    echo "$line" | grep -q 'ch2=2/2'        || fail "第 2 话页数/章号不对（期望 2/2）"
    echo "$line" | grep -q 'at4=2/1'        || fail "第 4 页没有落在第 2 话第 1 页"
    echo "$line" | grep -q 'at6=3/1'        || fail "第 6 页没有落在第 3 话第 1 页"
    echo "$line" | grep -q 'range=4-5'      || fail "第 2 话的页范围不是 4-5"
    echo "$line" | grep -qF 'desc=1(3p),2(2p),3(1p)' || fail "describe 输出与布局不符"
    echo "$line" | grep -q 'verdict=PASS'   || fail "插件自判不是 PASS"
fi

case_finish
emu_stop
