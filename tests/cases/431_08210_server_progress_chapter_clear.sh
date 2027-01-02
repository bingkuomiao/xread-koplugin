#!/bin/bash
# TC-431 0.8.210 服务端拒绝进度回写切章清理旧章节元数据
# 缺陷：net/client.lua 保存进度被服务端以 accepted=false 拒绝时，仅在有新值时覆盖
#   book.durChapterTitle/durChapterPos；MetaCache:applyServerProgress 同样只在 p 有标题时覆盖，
#   切章但服务端进度未带标题/页内位置时保留旧章标题与旧位置，且目录可用时只重算章号不补标题。
# 契约：切章时先清理旧标题/章号并把缺省页内位置归零，再写回服务端新值或按目录补标题/章号；
#   同一章内更新保留既有标题/章号；目录可用且服务端缺标题时从新章节目录补标题。
CASE_ID="431_08210_server_progress_chapter_clear"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-431 服务端拒绝进度切章清理旧元数据"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
meta = C.read_text("cache/meta_cache", plugin)
client = C.read_text("net/client", plugin)

def segment(text, start, end):
    assert start in text and end in text, f"缺少片段标记: {start} / {end}"
    return text[text.index(start):text.index(end)]

asp = segment(meta, "function MetaCache:applyServerProgress", "function MetaCache:replaceShelfBook")
for token in (
    "local chapter_changed = new_idx and new_idx ~= prev_idx",
    "elseif chapter_changed then",
    "b.durChapterPos = 0",
    "if chapter_changed then",
    "b.durChapterTitle = nil",
    "b.durChapterNo, b.durChapterNoAt = nil, nil",
    'local p_title = p.durChapterTitle and tostring(p.durChapterTitle) or ""',
    'if p_title ~= "" then b.durChapterTitle = p.durChapterTitle end',
    'local ctitle = type(ch) == "table" and (ch.title or ch.name) or nil',
    'if p_title == "" and (chapter_changed or tostring(b.durChapterTitle or "") == "") and ctitle ~= "" then',
    "b.durChapterTitle = ctitle",
    "b.durChapterNo, b.durChapterNoAt = no, zero",
):
    assert token in asp, "applyServerProgress 切章元数据处理缺少: " + token

cli = segment(client, "if type(data) == \"table\" and data.accepted == false", "function Client:saveProgressBatch")
for token in (
    "local chapter_changed = p_idx and p_idx ~= prev_idx",
    "if p_idx then book.durChapterIndex = p_idx end",
    "elseif chapter_changed then",
    "book.durChapterPos = 0",
    "if chapter_changed then",
    "book.durChapterTitle = nil",
    "book.durChapterNo, book.durChapterNoAt = nil, nil",
    'local p_title = p.durChapterTitle and tostring(p.durChapterTitle) or ""',
    'if p_title ~= "" then book.durChapterTitle = p.durChapterTitle end',
):
    assert token in cli, "saveBookProgress 拒绝进度切章处理缺少: " + token

for rel in ("cache/meta_cache", "net/client"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print("server_progress_static=PASS")
PY
[ "$?" -eq 0 ] || fail "TC-431 服务端进度切章元数据静态契约未通过"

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
local dir = "/tmp/xread_tc431_" .. tostring({}):match("0x%x+")
os.execute("rm -rf " .. dir)
local MC = require("xread.cache.meta_cache")
local c = MC:new(dir)
assert(c:putShelf({
    { bookUrl = "u-nochap", name = "目录缺失切章", durChapterIndex = 1, durChapterPos = 7,
      durChapterTitle = "旧章", durChapterNo = 9, durChapterNoAt = 1,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u-same", name = "同章更新", durChapterIndex = 2, durChapterPos = 5,
      durChapterTitle = "第3章", durChapterNo = 3, durChapterNoAt = 2,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u-chapters", name = "目录补标题", durChapterIndex = 0, durChapterPos = 3,
      durChapterTitle = "旧章一", durChapterNo = 1, durChapterNoAt = 0,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
    { bookUrl = "u-chapters-same", name = "目录同章", durChapterIndex = 2, durChapterPos = 5,
      durChapterTitle = "第3章", durChapterNo = 3, durChapterNoAt = 2,
      totalChapterNum = 3, chapterTotalNo = 3, durChapterTime = 0 },
    { bookUrl = "u-empty-title", name = "目录空标题", durChapterIndex = 0,
      durChapterTitle = "旧章一", durChapterNo = 1, durChapterNoAt = 0,
      totalChapterNum = 3, chapterTotalNo = 3, durChapterTime = 0 },
    { bookUrl = "u-p-title", name = "服务端标题", durChapterIndex = 0,
      durChapterTitle = "旧章一", durChapterNo = 1, durChapterNoAt = 0,
      totalChapterNum = 4, chapterTotalNo = 4, durChapterTime = 0 },
}))
local chapters = { { title = "第1章" }, { title = "" }, { title = "第3章" } }
c.getChapters = function(_self, b)
    if b.bookUrl == "u-chapters" or b.bookUrl == "u-chapters-same"
        or b.bookUrl == "u-empty-title" then
        return chapters
    end
    return nil
end
local fixed = os.time({ year = 2027, month = 1, day = 2, hour = 15 })

local function find(url)
    for _, b in ipairs(c:getShelf(nil) or {}) do
        if b.bookUrl == url then return b end
    end
end

-- 1. 服务端进度切章且目录缺失、未带标题/页内位置：清理旧标题/章号，位置归零
assert(c:applyServerProgress("u-nochap", { durChapterIndex = 3, durChapterTime = fixed }),
    "目录缺失服务端进度应用失败")
local b = find("u-nochap")
assert(b.durChapterIndex == 3 and b.durChapterPos == 0, "目录缺失切章下标/页内位置未清理")
assert(b.durChapterTitle == nil, "目录缺失切章后旧章节标题残留")
assert(b.durChapterNo == nil and b.durChapterNoAt == nil, "目录缺失切章后旧章号残留")
assert(b.chapterTotalNo == 4, "切章清理误删 chapterTotalNo")

-- 2. 同一章服务端进度更新（未带标题）：保留既有标题，位置与章号按服务端值更新
assert(c:applyServerProgress("u-same", { durChapterIndex = 2, durChapterPos = 8,
    durChapterNo = 3, durChapterNoAt = 2, durChapterTime = fixed }), "同章服务端进度应用失败")
b = find("u-same")
assert(b.durChapterTitle == "第3章" and b.durChapterNo == 3 and b.durChapterNoAt == 2,
    "同一章服务端进度更新误清标题/章号")
assert(b.durChapterPos == 8, "同一章服务端进度未更新页内位置")

-- 3. 切章且目录可用、服务端未带标题：按新章节目录补标题与章号
assert(c:applyServerProgress("u-chapters", { durChapterIndex = 2, durChapterTime = fixed }),
    "目录可用切章进度应用失败")
b = find("u-chapters")
assert(b.durChapterTitle == "第3章", "目录可用切章未从目录补新标题")
assert(b.durChapterNo == 3 and b.durChapterNoAt == 2, "目录可用切章未重算新章号")
assert(b.durChapterPos == 0, "目录可用切章未将缺省页内位置归零")
assert(b.chapterTotalNo == 3, "目录可用切章未更新总章数")

-- 4. 目录可用且同一章、服务端未带标题：保留既有标题
assert(c:applyServerProgress("u-chapters-same", { durChapterIndex = 2,
    durChapterPos = 6, durChapterTime = fixed }), "目录同章进度应用失败")
b = find("u-chapters-same")
assert(b.durChapterTitle == "第3章" and b.durChapterNo == 3 and b.durChapterNoAt == 2,
    "目录同章更新误清标题/章号")
assert(b.durChapterPos == 6, "目录同章更新未更新页内位置")

-- 5. 切到目录中空标题章节：旧标题清理，章号按目录下标回退
assert(c:applyServerProgress("u-empty-title", { durChapterIndex = 1,
    durChapterTime = fixed }), "目录空标题切章进度应用失败")
b = find("u-empty-title")
assert(b.durChapterTitle == nil, "切到空标题章节后旧标题残留")
assert(b.durChapterNo == 2 and b.durChapterNoAt == 1, "空标题章节章号未按目录下标回退")

-- 6. 服务端带非空新标题与页内位置：优先采用服务端值
assert(c:applyServerProgress("u-p-title", { durChapterIndex = 1, durChapterPos = 9,
    durChapterTitle = "服务端新章", durChapterTime = fixed }), "服务端标题进度应用失败")
b = find("u-p-title")
assert(b.durChapterTitle == "服务端新章" and b.durChapterIndex == 1 and b.durChapterPos == 9,
    "服务端新标题/页内位置未写回")

os.execute("rm -rf '" .. dir .. "'")
print("server_progress_unit=PASS")
LUA
[ "$?" -eq 0 ] || fail "TC-431 服务端进度切章元数据运行态单测未通过"

echo "PASS: TC-431 clear stale chapter metadata on server progress"
case_finish
