#!/bin/bash
# TC-188 hero 卡冷启动章号走进度落盘字段（0.7.19）
#
# 现场（xread-diag-20261215-173636.zip，姻缘宝典 458 话）：
#   目录/页尾标题口径「第449话 / 453话」，首页 hero 却写「已读第454话 / 共458话」，差 5 话。
# 根因：hero 章号走 meta_cache:peekChapters() 内存快照，冷启动/本会话未解码目录时为 nil，
#       ChapterNo.pos(nil, dur+1, total) 回退列表下标 dur+1=454 与后端 total=458。
#       那 5 条差额正是目录里的无编号条目（停更通知/小剧场/请假条…）。
# 修复：进度落盘时把标题口径章号一并写进书架条目（durChapterNo/chapterTotalNo），
#       hero 冷启动直接读该字段（校验 durChapterNoAt==dur 防错配），无字段才回退旧逻辑。
#
# 判据：
#   ① 5 个进度落盘点都把 chapters 传给 updateShelfProgress；
#   ② updateShelfProgress 用 ChapterNo.pos 计算并写 durChapterNo/chapterTotalNo/durChapterNoAt；
#   ③ mergeShelf 的 merge_progress 保留这三个字段；
#   ④ hero 优先读落盘字段（landed_no/landed_total），且以 durChapterNoAt==dur 为门禁；
#   ⑤ 真数据数值：458 条含 5 条无编号 → pos454=第449话、总数=453（不是 454/458）。
CASE_ID="188_hero_landed_chapter_no"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-188 hero 落盘章号口径"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

def bad(msg):
    print("FAIL " + msg)
    sys.exit(0)

# ① updateShelfProgress 必须支持第 4 参数 chapters，并用统一章号模块计算
mc = read("xread/cache/meta_cache.lua")
if 'require("xread.core.chapter_no")' not in mc:
    bad("meta_cache 未接入统一章号模块")
if "when_ts, chapters)" not in mc:
    bad("updateShelfProgress 没有接受 chapters 参数")
if "pcall(ChapterNo.pos, chapters, zero + 1" not in mc:
    bad("落盘时没有用 ChapterNo.pos（dur 0-based 要 +1）算标题口径章号")
for fld in ("durChapterNo", "chapterTotalNo", "durChapterNoAt"):
    if fld not in mc:
        bad("落盘字段 %s 缺失" % fld)
if "b.durChapterNoAt = zero" not in mc:
    bad("durChapterNoAt 没有记录对应 dur（hero 侧无法防错配）")

# ② mergeShelf 保留字段（否则刷新书架会被后端条目冲掉）
if "remote_b.durChapterNo = local_b.durChapterNo" not in mc:
    bad("mergeShelf 未保留 durChapterNo")
if "remote_b.chapterTotalNo = local_b.chapterTotalNo" not in mc:
    bad("mergeShelf 未保留 chapterTotalNo")

# ③ 5 个进度落盘点都要把 chapters 传进去（fork 前取成 upvalue）
points = {
    "xread/quick/close.lua": "updateShelfProgress(url, idx - 1, os.time(), chapters)",
    "xread/feature/feature_book_settings.lua": "meta:updateShelfProgress(book_url, zero, os.time(), chapters)",
    "xread/session/open_chapter.lua": "meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters)",
    "xread/feature/cache/comic_open.lua": "meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters)",
    "xread/session/open_book.lua": "book.bookUrl or book.name, cloud - 1, os.time(), chapters)",
}
for rel, needle in points.items():
    txt = read(rel)
    if needle not in txt:
        bad("%s 的进度落盘没有传 chapters" % rel)

# ④ hero 优先读落盘字段，门禁是 durChapterNoAt==dur，且保留 chapterPos 回退分支
hero = read("xread/home/hero_info.lua")
if "tonumber(hero_book.durChapterNoAt) == dur" not in hero:
    bad("hero 未校验 durChapterNoAt==dur（云同步改章会错配）")
if "landed_no or CatalogView.chapterPos" not in hero:
    bad("hero 章号未优先用落盘字段")
if "landed_total or CatalogView.totalNo" not in hero:
    bad("hero 「共 N 话」未优先用落盘字段")
if "CatalogView.totalNo(hero_chapters, total)" not in hero:
    bad("hero 丢了 chapterPos 回退分支")

print("OK 落盘/合并/hero 读取链路齐全")
PY
out=$?
[ "$out" -eq 0 ] || fail "静态契约未通过"

# ⑤ 真数据数值复刻（与 TC-165 同源）：458 条含 5 条无编号 → pos454=第449话、总数=453
TMPLUA=$(mktemp /tmp/xread_hero_no_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. package.path
local ChapterNo = require("xread.core.chapter_no")
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local NOTICE = { [66]="停更通知", [180]="小剧场", [257]="停更公告", [359]="通知", [391]="请假条" }
local chapters, n = {}, 0
for pos = 1, 458 do
    if NOTICE[pos] then chapters[pos] = { title = NOTICE[pos] }
    else n = n + 1; chapters[pos] = { title = "第" .. n .. "话" } end
end
-- 关书落盘：dur_index=453（0-based）→ ChapterNo.pos(+1) → 第449话 / 共453话
local no, tot = ChapterNo.pos(chapters, 453 + 1, 458)
eq(no, 449, "pos454 落盘应为第449话（hero 旧值 454 是下标口径）")
eq(tot, 453, "落盘总数应为453（hero 旧值 458 是后端 total）")
-- 旧回退值（chapters=nil）恰好复现截图里的 454/458
local fno, ftot = ChapterNo.pos(nil, 453 + 1, 458)
eq(fno, 454, "无快照回退应为下标 454（截图图1 的错值来源）")
eq(ftot, 458, "无快照回退应为后端 total 458")
io.write("OK\n")
LUA
out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "真数据数值复刻失败：$(echo "$out" | tail -3)"
fi
log "  落盘第449话/453话（旧回退 454/458）PASS"

case_finish
