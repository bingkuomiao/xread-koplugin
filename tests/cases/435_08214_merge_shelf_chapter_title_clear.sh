#!/bin/bash
# TC-435 0.8.214 书架合并本地切章时清理服务端旧章节标题
# 缺陷：MetaCache:mergeShelf 的 merge_progress 在本地进度胜出并覆盖服务端条目时，
#   只有本地标题非空才写回 durChapterTitle；当本地切到新章但缺标题（例如目录不可用，
#   updateShelfProgress/applyServerProgress 切章清空标题后）时，服务端旧章的标题仍留在
#   合并结果中，本地书架/首页 hero 出现「新章号 + 旧章标题」错配，随后还可能被写回后端。
# 契约：本地进度胜出且章节变化时先清除服务端旧标题，再写入本地非空新标题；
#   同章更新保留服务端既有标题；远端时间更新时不覆盖远端进度与标题；orderDirty 分支同样生效。
CASE_ID="435_08214_merge_shelf_chapter_title_clear"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-435 书架合并本地切章清理旧章节标题"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
meta = C.read_text("cache/meta_cache", plugin)
start = "function MetaCache:mergeShelf"
end = "function MetaCache:warm"
assert start in meta and end in meta, "缺少 mergeShelf 片段标记"
mg = meta[meta.index(start):meta.index(end)]
for token in (
    "if li ~= ri then remote_b.durChapterPos",
    "remote_b.durChapterNo = local_b.durChapterNo",
    "remote_b.durChapterNoAt = local_b.durChapterNoAt",
    "remote_b.chapterTotalNo = local_b.chapterTotalNo",
    "if li ~= ri and (local_b.durChapterTitle == nil or tostring(local_b.durChapterTitle) == \"\") then",
    "remote_b.durChapterTitle = nil",
    "remote_b.durChapterTitle = local_b.durChapterTitle",
):
    assert token in mg, "mergeShelf 切章标题清理契约缺少: " + token

p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("cache/meta_cache", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 cache/meta_cache: {p.stderr}"
print("merge_shelf_static=PASS")
PY
[ "$?" -eq 0 ] || fail "TC-435 书架合并切章标题清理静态契约未通过"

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
local dir = "/tmp/xread_tc435_" .. tostring({}):match("0x%x+")
os.execute("rm -rf " .. dir)
local MC = require("xread.cache.meta_cache")
local c = MC:new(dir)

-- 1) 本地切到新章（时间更新）但缺标题：必须清掉服务端旧章标题，位置归零，章号/总章数按本地
local out = c:mergeShelf({
    { bookUrl = "u1", name = "甲", durChapterIndex = 1, durChapterTime = 1000,
      durChapterPos = 50, durChapterTitle = "第1章 旧标题", durChapterNo = 1,
      durChapterNoAt = 0, chapterTotalNo = 4 },
}, {
    { bookUrl = "u1", name = "甲", durChapterIndex = 3, durChapterTime = 2000,
      durChapterTitle = nil, durChapterNo = nil, durChapterNoAt = nil, chapterTotalNo = 4 },
})
assert(#out == 1, "合并结果数量异常")
local b = out[1]
assert(b.durChapterIndex == 3 and b.durChapterTime == 2000000, "本地新章进度未胜出")
assert(b.durChapterTitle == nil, "本地切章缺标题时服务端旧章标题残留")
assert(b.durChapterPos == 0, "本地切章缺省页内位置未归零")
assert(b.durChapterNo == nil and b.durChapterNoAt == nil, "本地切章旧章号未清理")
assert(b.chapterTotalNo == 4, "本地 chapterTotalNo 丢失")

-- 2) 本地切章并带新标题：新标题写回
out = c:mergeShelf({
    { bookUrl = "u2", name = "乙", durChapterIndex = 1, durChapterTime = 1000,
      durChapterTitle = "第1章 旧", durChapterNo = 1 },
}, {
    { bookUrl = "u2", name = "乙", durChapterIndex = 2, durChapterTime = 2000,
      durChapterTitle = "第2章 新标题", durChapterNo = 2, durChapterNoAt = 1 },
})
b = out[1]
assert(b.durChapterIndex == 2 and b.durChapterTitle == "第2章 新标题", "本地新标题未写回")
assert(b.durChapterNo == 2 and b.durChapterNoAt == 1, "本地新章号未写回")

-- 3) 同一章本地更新时间但未带标题：保留服务端既有标题
out = c:mergeShelf({
    { bookUrl = "u3", name = "丙", durChapterIndex = 2, durChapterTime = 1000,
      durChapterTitle = "第2章 原标题", durChapterNo = 2, durChapterNoAt = 1 },
}, {
    { bookUrl = "u3", name = "丙", durChapterIndex = 2, durChapterTime = 2000,
      durChapterPos = 7, durChapterTitle = nil, durChapterNo = 2, durChapterNoAt = 1 },
})
b = out[1]
assert(b.durChapterTitle == "第2章 原标题", "同章更新误清服务端既有标题")
assert(b.durChapterPos == 7, "同章更新未合入本地页内位置")

-- 4) 远端时间更新：保持远端进度与标题
out = c:mergeShelf({
    { bookUrl = "u4", name = "丁", durChapterIndex = 4, durChapterTime = 3000,
      durChapterPos = 12, durChapterTitle = "第4章 远端标题", durChapterNo = 4 },
}, {
    { bookUrl = "u4", name = "丁", durChapterIndex = 3, durChapterTime = 2000,
      durChapterTitle = nil, durChapterNo = nil },
})
b = out[1]
assert(b.durChapterIndex == 4 and b.durChapterTitle == "第4章 远端标题",
    "远端更新时本地旧进度覆盖了远端标题")
assert(b.durChapterPos == 12, "远端更新时页内位置被覆盖")

-- 5) orderDirty 分支走同一 merge_progress：本地顺序保留且旧章标题被清理
assert(c:putShelf({
    { bookUrl = "u-d", name = "丁二", durChapterIndex = 1, durChapterTime = 1000,
      durChapterTitle = "第1章 远端旧", durChapterNo = 1 },
}, { order_dirty = true }), "写入 orderDirty 本地书架失败")
out = c:mergeShelf({
    { bookUrl = "u-d", name = "丁二", durChapterIndex = 1, durChapterTime = 1000,
      durChapterTitle = "第1章 远端旧", durChapterNo = 1 },
    { bookUrl = "u-x", name = "新书", durChapterIndex = 0, durChapterTime = 0 },
}, {
    { bookUrl = "u-d", name = "丁二", durChapterIndex = 2, durChapterTime = 2000,
      durChapterTitle = nil, durChapterNo = nil },
})
assert(#out == 2 and out[1].bookUrl == "u-d" and out[2].bookUrl == "u-x",
    "orderDirty 分支未保留本地顺序并追加远端新书")
assert(out[1].durChapterIndex == 2 and out[1].durChapterTitle == nil,
    "orderDirty 分支合并后仍残留服务端旧章标题")

os.execute("rm -rf '" .. dir .. "'")
print("merge_shelf_unit=PASS")
LUA
[ "$?" -eq 0 ] || fail "TC-435 书架合并切章标题清理运行态单测未通过"

echo "PASS: TC-435 clear stale server chapter title when local progress wins on chapter change"
case_finish
