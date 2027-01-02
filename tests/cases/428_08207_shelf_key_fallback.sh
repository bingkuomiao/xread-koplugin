#!/bin/bash
# TC-428 0.8.207 MetaCache 书架匹配统一支持 bookUrl/name 回退键
# 缺陷：MetaCache 的 touch/applyServerProgress/remove/merge 均按 bookUrl or name 识别书架书，
#   而 updateShelfProgress/replaceShelfBook/updateShelfIntro/pickRecent 只比较 bookUrl；
#   对仅有 name（本地/导入书）的书，进度、简介、备用源回写与最近阅读定位都会静默失败。
# 契约：上述入口统一使用 shelf_book_key（bookUrl 优先、回退 name），并保持既有 bookUrl 行为。
CASE_ID="428_08207_shelf_key_fallback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-428 MetaCache 书架键回退一致性"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
meta = C.read_text("cache/meta_cache", plugin)
assert "local function shelf_book_key(book_or_url)" in meta, "缺少统一书架键函数"
assert 'tostring(b.bookUrl or "")' not in meta, "MetaCache 仍有仅比较 bookUrl 的残留匹配"

def segment(start, end):
    assert start in meta and end in meta, f"缺少片段标记: {start} / {end}"
    return meta[meta.index(start):meta.index(end)]

usp = segment("function MetaCache:updateShelfProgress", "function MetaCache:touchShelfBook")
assert "local want = shelf_book_key(book_url)" in usp and "if shelf_book_key(b) == want then" in usp, \
    "updateShelfProgress 未使用 bookUrl/name 回退键"

rep = segment("function MetaCache:replaceShelfBook", "function MetaCache:updateShelfIntro")
assert "local want = shelf_book_key(old_url)" in rep and "if shelf_book_key(b) == want then" in rep, \
    "replaceShelfBook 未使用 bookUrl/name 回退键"

intro = segment("function MetaCache:updateShelfIntro", "function MetaCache:removeShelfBook")
assert "local want = shelf_book_key(book_url)" in intro and "if shelf_book_key(b) == want then" in intro, \
    "updateShelfIntro 未使用 bookUrl/name 回退键"

pick = meta[meta.index("function MetaCache:pickRecent"):]
assert "local want = shelf_book_key(last_url)" in pick and "shelf_book_key(b) == want" in pick, \
    "pickRecent 未使用 bookUrl/name 回退键"

p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("cache/meta_cache", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 cache/meta_cache: {p.stderr}"
print("shelf_key_static=PASS")
PY
[ "$?" -eq 0 ] || fail "MetaCache 书架键静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["util"] = { makePath = function(d) os.execute("mkdir -p '" .. tostring(d) .. "'") end }
package.loaded["ui/uimanager"] = { nextTick = function() end, scheduleIn = function() end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function(p)
    local f = io.open(p, "r"); if not f then return nil end
    local s = f:read("*a"); f:close()
    return { size = #s, modification = os.time(), ino = 1, change = 0 }
end }
local dir = "/tmp/xread_tc428_" .. tostring({}):match("0x%x+")
os.execute("rm -rf " .. dir)
local MC = require("xread.cache.meta_cache")
local c = MC:new(dir)
assert(c:putShelf({
    { bookUrl = "u1", name = "甲", durChapterIndex = 0, durChapterTime = 0 },
    { name = "本地书", author = "作者", durChapterIndex = 1, durChapterPos = 7,
      durChapterTitle = "旧章", durChapterNo = 9, durChapterNoAt = 1,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u3", name = "丙", durChapterIndex = 0, durChapterTime = 0 },
}))
local fixed = os.time({ year = 2027, month = 1, day = 2, hour = 12 })
local chapters = {
    { title = "第1章" }, { title = "第2章" }, { title = "第3章" }, { title = "第4章" },
}
assert(c:updateShelfProgress("本地书", 2, fixed, chapters), "name-only updateShelfProgress 失败")
local s = c:getShelf(nil)
assert(s[1].name == "本地书", "name-only 进度更新后未置顶")
assert(s[1].durChapterIndex == 2 and s[1].durChapterPos == 0, "name-only 进度/页内位置未更新")
assert(s[1].durChapterTitle == "第3章", "name-only 章节标题未更新")
assert(s[1].durChapterNo == 3 and s[1].durChapterNoAt == 2 and s[1].chapterTotalNo == 4, "name-only 章号未派生")
assert(s[2].bookUrl == "u1" and s[3].bookUrl == "u3", "name-only 置顶破坏了其他书顺序")

assert(c:updateShelfIntro("本地书", "本地书简介"), "name-only updateShelfIntro 失败")
local intro_ok, found
for _, b in ipairs(c:getShelf(nil)) do
    if b.name == "本地书" then intro_ok = b.intro; found = b end
end
assert(found and intro_ok == "本地书简介", "name-only 简介未写回")

assert(c:replaceShelfBook("本地书", { origin = "https://alt.example/", originName = "备用源" }), "name-only replaceShelfBook 失败")
found = nil
for _, b in ipairs(c:getShelf(nil)) do if b.name == "本地书" then found = b end end
assert(found and found.origin == "https://alt.example/" and found.originName == "备用源", "name-only 备用源未写回")

local books = {
    { name = "本地书", durChapterTime = 1000 },
    { bookUrl = "u1", name = "甲", durChapterTime = 2000 },
}
assert(c:pickRecent(books, "本地书") == books[1], "pickRecent 未按 name 回退定位最近书")
assert(c:pickRecent(books, { name = "本地书" }) == books[1], "pickRecent 传表参数未支持 name 回退")
assert(c:pickRecent(books, "") == books[2], "pickRecent 空 last_url 应回退按时间选书")

assert(c:updateShelfProgress("u1", 1, fixed, nil), "bookUrl 既有进度更新回归失败")
assert(c:getShelf(nil)[1].bookUrl == "u1" and c:getShelf(nil)[1].durChapterIndex == 1, "bookUrl 既有匹配行为被破坏")
os.execute("rm -rf '" .. dir .. "'")
print("shelf_key_unit=PASS")
LUA
[ "$?" -eq 0 ] || fail "TC-428 MetaCache 书架键运行态单测未通过"

echo "PASS: TC-428 shelf key fallback"
case_finish
