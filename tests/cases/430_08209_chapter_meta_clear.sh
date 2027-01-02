#!/bin/bash
# TC-430 0.8.209 切章时清理旧章节标题与章号元数据
# 缺陷：MetaCache:updateShelfProgress 仅在 chapters 可用且标题非空、posFromDur 有值时覆盖
#   durChapterTitle / durChapterNo / durChapterNoAt；切到新章但目录缺失/为空、章节标题为空时，
#   旧章节标题与章号残留，书架/首页/进度上传会把上一章信息误当当前章。
#   关书 quick/close.lua 写回 book.durChapterTitle 同样只在标题非空时更新，切章会保留旧标题。
# 契约：章节下标变化时先清空旧标题/章号（以及页内位置），随后仅在目录可解析时写回新值；
#   同一章内更新进度不误清；关书切章无新标题时也清理 book.durChapterTitle。
CASE_ID="430_08209_chapter_meta_clear"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-430 切章清理旧章节元数据"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
meta = C.read_text("cache/meta_cache", plugin)
close = C.read_text("quick/close", plugin)

def segment(text, start, end):
    assert start in text and end in text, f"缺少片段标记: {start} / {end}"
    return text[text.index(start):text.index(end)]

usp = segment(meta, "function MetaCache:updateShelfProgress", "function MetaCache:touchShelfBook")
assert "local chapter_changed = zero and zero ~= prev_idx" in usp, \
    "updateShelfProgress 未识别切章"
assert "if chapter_changed then" in usp and "b.durChapterTitle = nil" in usp, \
    "updateShelfProgress 切章未清理旧章节标题"
assert "b.durChapterNo, b.durChapterNoAt = nil, nil" in usp, \
    "updateShelfProgress 切章未清理旧章号"
assert "if title ~= \"\" then b.durChapterTitle = title end" in usp, \
    "updateShelfProgress 未保留非空新标题写回"

cl = segment(close, "local prev_dur = tonumber(bk.durChapterIndex)", "local url = tostring(bk.bookUrl")
assert "local chapter_changed = (idx - 1) ~= prev_dur" in cl, \
    "关书进度写回未识别切章"
assert "elseif chapter_changed then" in cl and "bk.durChapterTitle = nil" in cl, \
    "关书切章无新标题时未清理旧章节标题"

for rel in ("cache/meta_cache", "quick/close"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print("chapter_meta_static=PASS")
PY
[ "$?" -eq 0 ] || fail "TC-430 切章元数据静态契约未通过"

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
local dir = "/tmp/xread_tc430_" .. tostring({}):match("0x%x+")
os.execute("rm -rf " .. dir)
local MC = require("xread.cache.meta_cache")
local c = MC:new(dir)
assert(c:putShelf({
    { bookUrl = "u-missing", name = "目录缺失", durChapterIndex = 1, durChapterPos = 7,
      durChapterTitle = "旧章", durChapterNo = 9, durChapterNoAt = 1,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u-same", name = "同章更新", durChapterIndex = 2, durChapterPos = 5,
      durChapterTitle = "第3章", durChapterNo = 3, durChapterNoAt = 2,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u-empty", name = "空标题", durChapterIndex = 0, durChapterPos = 3,
      durChapterTitle = "旧章一", durChapterNo = 1, durChapterNoAt = 0,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u-title", name = "正常标题", durChapterIndex = 0,
      durChapterTitle = "旧章一", durChapterNo = 1, durChapterNoAt = 0,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
}))
local fixed = os.time({ year = 2027, month = 1, day = 2, hour = 13 })

local function find(url)
    for _, b in ipairs(c:getShelf(nil) or {}) do
        if b.bookUrl == url then return b end
    end
end

-- 1. 切到新章但目录缺失：清掉旧标题/章号，页码归零，总章数等非章节字段保留
assert(c:updateShelfProgress("u-missing", 2, fixed, nil), "目录缺失进度更新失败")
local b = find("u-missing")
assert(b.durChapterIndex == 2 and b.durChapterPos == 0, "切章下标/页内位置未更新")
assert(b.durChapterTitle == nil, "目录缺失切章后旧章节标题残留")
assert(b.durChapterNo == nil and b.durChapterNoAt == nil, "目录缺失切章后旧章号残留")
assert(b.chapterTotalNo == 4, "切章清理误删 chapterTotalNo")

-- 2. 同一章内更新且目录缺失：保留既有标题/章号与页内位置
assert(c:updateShelfProgress("u-same", 2, fixed, nil), "同章进度更新失败")
b = find("u-same")
assert(b.durChapterTitle == "第3章" and b.durChapterNo == 3 and b.durChapterNoAt == 2,
    "同一章内更新误清章节标题/章号")
assert(b.durChapterPos == 5, "同一章内更新误清页内位置")

-- 3. 切到标题为空的新章：旧标题清理，新章号仍按目录下标回退
local chapters = { { title = "第1章" }, { title = "" }, { title = "第3章" } }
assert(c:updateShelfProgress("u-empty", 1, fixed, chapters), "空标题切章更新失败")
b = find("u-empty")
assert(b.durChapterTitle == nil, "切到空标题章节后旧标题残留")
assert(b.durChapterNo == 2 and b.durChapterNoAt == 1, "空标题章节章号未按目录下标回退")
assert(b.chapterTotalNo == 3, "空标题章节总章数未按目录最后编号更新")

-- 4. 切到有标题新章：正常写回新标题与章号
assert(c:updateShelfProgress("u-title", 2, fixed, chapters), "正常切到第3章失败")
b = find("u-title")
assert(b.durChapterTitle == "第3章", "正常切章未写回新标题")
assert(b.durChapterNo == 3 and b.durChapterNoAt == 2, "正常切章未写回新章号")

os.execute("rm -rf '" .. dir .. "'")
print("chapter_meta_unit=PASS")
LUA
[ "$?" -eq 0 ] || fail "TC-430 切章元数据运行态单测未通过"

echo "PASS: TC-430 clear stale chapter metadata"
case_finish
