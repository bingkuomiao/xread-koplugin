#!/bin/bash
# TC-165 章节号口径统一（0.6.297）
# 真机回归：《姻缘宝典》读到第194话，目录左栏写「已读 196/458」。
# 根因是左栏/hero 用列表下标，页尾/菜单栏用标题编号。本用例直接跑统一模块：
#   458 条里夹 5 条无编号条目（停更通知/小剧场/停更公告/通知/请假条），
#   pos 196 → 第194话，总数 → 第453话；无编号条目自身回退为列表下标。
CASE_ID="165_chapter_number"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-165 章节号口径统一"

TMPLUA=$(mktemp /tmp/xread_chapterno_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. package.path
local ChapterNo = require("xread.core.chapter_no")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

-- 真机数据复刻：458 条，5 条无编号条目分别落在 66/180/257/359/391
local NOTICE = { [66] = "停更通知", [180] = "小剧场", [257] = "10月22日停更公告",
                 [359] = "通知", [391] = "请假条" }
local chapters = {}
local n = 0
for pos = 1, 458 do
    if NOTICE[pos] then
        chapters[pos] = { title = NOTICE[pos] }
    else
        n = n + 1
        chapters[pos] = { title = "第" .. n .. "话" }
    end
end

local no, tot = ChapterNo.pos(chapters, 1, 458)
eq(no, 1, "pos 1 应为第1话")
eq(tot, 453, "总数应取最后一话编号 453（不是 458）")

no, tot = ChapterNo.pos(chapters, 196, 458)
eq(no, 194, "pos 196 应为第194话（真机 196 vs 194 的原始问题）")
eq(tot, 453, "pos 196 的分母仍应为 453")

no = ChapterNo.pos(chapters, 458, 458)
eq(no, 453, "末条 pos 458 应为第453话")

no = ChapterNo.pos(chapters, 66, 458)
eq(no, 66, "无编号条目（停更通知）回退列表下标 66")

-- 小说口径：中文数字要归一化，且「第 N 章 标题」能拆开
eq(ChapterNo.number("第四百二十章 建安五年"), 420, "中文数字未归一化")
eq(ChapterNo.label("第四百二十章 建安五年"), "第420章 建安五年", "chapterLabel 输出不对")
eq(ChapterNo.number("序章"), nil, "无编号标题不该硬塞编号")
eq(ChapterNo.number("第334话2 交流会"), 334, "漫画话号解析失败")

-- 0.7.17：全角数字（「第１２３章」是网文真实写法）与中文数字话号。
-- 旧实现：split 字符类认全角，但 number 用 %d / tonumber 只认 ASCII → 取不到号回退下标。
eq(ChapterNo.number("第１２３章 标题"), 123, "全角章号取不到号")
eq(ChapterNo.number("第１２３话 标题"), 123, "全角话号取不到号")
eq(ChapterNo.label("第１２３章 标题"), "第123章 标题", "全角章号未归一成半角")
eq(ChapterNo.number("第三百三十四话 交流会"), 334, "中文数字话号取不到号")
local wno, wrest = ChapterNo.split("第12章 郑成功")
eq(wrest, "郑成功", "全角转半角误伤含 0x91 续字节的汉字（不许写 [０-９] 字节字符类）")
eq(wno, "第12章", "半角章号不应被改写")

-- 整本无编号：全部回退下标 / 后端 total
local plain = {}
for i = 1, 10 do plain[i] = { title = "序章" .. i } end
no, tot = ChapterNo.pos(plain, 7, 10)
eq(no, 7, "无编号书应回退下标")
eq(tot, 10, "无编号书应回退后端 total")

-- 章节表缺失：不能崩，仍要回退下标
no, tot = ChapterNo.pos(nil, 5, 100)
eq(no, 5, "chapters=nil 应回退下标")
eq(tot, 100, "chapters=nil 应回退 total")

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "章号口径校验失败：$(echo "$out" | tail -3)"
fi
log "  章号口径: 458 条含 5 条无编号 → pos196=第194话 / 总数453 PASS"

# 三处显示面必须都走同一模块，不许再出现「dur + 1」直出
python3 - "$PLUGIN_SRC" <<'PY'
import sys, re
from pathlib import Path
root = Path(sys.argv[1])

cv = __import__("xread_contract").resolve_path("book/catalog_view", root).read_text(encoding="utf-8")
assert 'require("xread.core.chapter_no")' in cv, "catalog_view 没有接统一章号模块"
assert "CatalogView.chapterPos(chapters, dur + 1, total)" in cv, "目录左栏「已读 N/M」没走 chapterPos"
assert "CatalogView.totalNo(chapters" in cv, "目录页头总数没走 totalNo"
assert "CatalogView.chapterLabel(ch.title)" in cv, "目录行标题没归一章号"

hero = __import__("xread_contract").resolve_path("home/hero_info", root).read_text(encoding="utf-8")
# 0.7.17：原断言写的是 `"dur + 1)" in hero`，但 0.6.297 起源码就是
# `chapterPos(hero_chapters, dur + 1, total)` —— 子串带右括号永远匹配不上，
# 本用例自那时起就挂在静态段（和 TC-48 一样属于「改了没复跑」的欠账）。
# 改回真正的意图：不许把 dur + 1 直接拼进文案（tostring），且章节号走 chapterPos。
assert "tostring(dur + 1)" not in hero, "hero 卡片仍在直出 dur + 1"
assert "CatalogView.chapterPos(hero_chapters, dur + 1, total)" in hero, "hero 章号没走 chapterPos"
assert "CatalogView.totalNo(hero_chapters, total)" in hero, "hero「共 N 话」没走 totalNo"

# 页尾 / 菜单栏必须仍然走 posLabel（本次不许被改坏）；正文工具栏已改为本地封装 + core.chapter_no
for rel, needle in (("quick/reader_page", "CatalogView.posLabel("),
                    ("reader/reader_toolbar_ui", 'posLabel(chapters, index, total, SHARED.session:get("is_comic"))')):
    txt = __import__("xread_contract").resolve_path(rel, root).read_text(encoding="utf-8")
    assert needle in txt, f"{rel} 丢了 posLabel 调用"
tb = __import__("xread_contract").resolve_path("reader/reader_toolbar_ui", root).read_text(encoding="utf-8")
assert "xread.book.catalog_view" not in tb, "正文工具栏又直连 book.catalog_view"
assert 'require("xread.core.chapter_no")' in tb, "正文工具栏未走统一章号模块"
PY

case_finish
