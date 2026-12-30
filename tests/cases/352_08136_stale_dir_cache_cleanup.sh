#!/bin/bash
# TC-352 开书前清理「已过期且与当前书目不一致」的目录缓存
# 背景：诊断中《不灭剑体》目录缓存为 1015 章旧缓存（stale_dir=true），首页却是 38 章；
#       旧缓存缺少 total 元数据时 getChapters(book, nil) 会把它当兜底旧目录继续使用。
# 验收：
#   ① 静态契约：open_book 在 getChapters 之前调用 dropStaleMismatchedChapters。
#   ② 纯 Lua 单测：总章数/标题口径总数与当前书目不一致会判为 mismatch，分卷条目不算章节。
#   ③ 纯 Lua 单测：过期且不一致（含无 hdr、total=0 的旧格式）缓存被删除并清掉 memo；
#      过期但一致、未过期但不一致两类缓存保留。
CASE_ID="352_08136_stale_dir_cache_cleanup"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-352 开书前清理过期不一致目录缓存"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])

def rd(key):
    return C.read_text(key, plugin)

ob = rd("session/open_book")
mc = rd("cache/meta_cache")
assert "function MetaCache:chaptersMismatch(book, chapters, cached_total)" in mc, "缺少目录一致性判定"
assert "function MetaCache:dropStaleMismatchedChapters(book, max_age)" in mc, "缺少过期不一致目录清理入口"
assert "self:removeChapters(book)" in mc and "self:chaptersMismatch(book, d.chapters, cached_total)" in mc, \
    "过期不一致清理未调用 removeChapters/chaptersMismatch"
assert "dropStaleMismatchedChapters" in ob, "open_book 未接入过期目录清理"
i_drop = ob.index("dropStaleMismatchedChapters")
i_get = ob.index("local chapters = self.meta_cache:getChapters(book, ttl)")
assert i_drop < i_get, "目录清理必须在 getChapters 之前执行"
assert "drop_stale_mismatch" in ob, "清理旧目录缺少可观测日志"
print("stale_dir_cleanup_static=1")
PY

LTMP="$(mktemp /tmp/xread_stale_dir_cleanup.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path

local files, hdrs = {}, {}
local function erase(path)
    files[path] = nil
    hdrs[path] = nil
    hdrs[path .. ".hdr"] = nil
end
local function safe_call(fn, ...)
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false, nil, a
end
local function safe_probe(fn, ...)
    if fn == os.remove then erase((...)); return true end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false, nil, a
end
package.loaded["xread.core.err"] = {
    scope = function() return { safe = safe_call, probe = safe_probe } end,
}
package.loaded["xread.core.paths"] = { bookDir = function() return "/tmp" end }
package.loaded["xread.core.perf"] = { begin = function() end, finish = function() end }
package.loaded["xread.core.util"] = {
    hash64 = function(id) return tostring(id or "x"):gsub("[^%w]", "_") end,
    normTime = function(v) return tonumber(v) or 0 end,
}
package.loaded["util"] = { makePath = function() end }
package.loaded["xread.data.json_cache"] = {
    fingerprint = function(path) return files[path] and "fp" or nil end,
    read_json = function(path) return files[path] end,
    write_json = function(path, data) files[path] = data; return path end,
    hdr_path = function(path) return path .. ".hdr" end,
    read_hdr = function(path) return hdrs[path .. ".hdr"] end,
    write_hdr = function(path, t, total, n)
        hdrs[path .. ".hdr"] = { time = t, total = total, n = n }
        return true
    end,
}
package.loaded["xread.cache.meta_cache"] = nil
local MetaCache = require("xread.cache.meta_cache")
local mc = MetaCache:new("/tmp/xread_meta_unit")

local function make_chapters(n)
    local out = {}
    for i = 1, n do out[i] = { title = "第" .. i .. "章 标题" .. i, url = "u" .. i } end
    return out
end
local book = { bookUrl = "local-txt:5b467", name = "不灭剑体", totalChapterNum = 38 }
local cs1015 = make_chapters(1015)
local cs38 = make_chapters(38)

-- 一致性判定：数量/标题口径总数不一致判 mismatch；分卷条目不算正文章节
assert(mc:chaptersMismatch(book, cs1015, 0) == true, "1015 章旧目录与当前 38 章未判为不一致")
assert(mc:chaptersMismatch(book, cs38, 38) == false, "一致的 38 章目录被误判")
assert(mc:chaptersMismatch({ totalChapterNum = 1015, chapterTotalNo = 38 }, cs1015, 1015) == true,
    "标题口径总数 38 与缓存 1015 不一致未判出")
local with_volume = make_chapters(38)
with_volume[#with_volume + 1] = { isVolume = true, title = "第1卷" }
assert(mc:chaptersMismatch(book, with_volume, 38) == false, "分卷条目被误算为章节数")
assert(mc:chaptersMismatch(book, cs38, 1015) == true, "缓存 total 与当前书目不一致未判出")

-- 1) 过期 + 不一致 + 无 hdr/total=0 旧格式：清理文件与 memo
local path = mc:chaptersPath(book)
files[path] = { time = os.time() - 4000, total = 0, chapters = cs1015 }
hdrs[path .. ".hdr"] = nil
assert(mc:dropStaleMismatchedChapters(book, 1800) == true, "过期且不一致旧目录未清理")
assert(files[path] == nil and hdrs[path .. ".hdr"] == nil, "清理未移除章节缓存及 hdr")
assert(mc:getChapters(book, nil) == nil, "清理后仍能读到旧目录")

-- 2) 过期但一致：保留用于离线兜底
local book2 = { bookUrl = "local-txt:good", name = "正常书", totalChapterNum = 3 }
mc:putChapters(book2, make_chapters(3))
local p2 = mc:chaptersPath(book2)
files[p2].time = os.time() - 4000
hdrs[p2 .. ".hdr"].time = os.time() - 4000
assert(mc:dropStaleMismatchedChapters(book2, 1800) == false, "过期但一致的目录被误删")
assert(files[p2] ~= nil and mc:getChapters(book2, nil) ~= nil, "过期一致目录未保留")

-- 3) 未过期但不一致：不清理（只处理过期缓存）
local book3 = { bookUrl = "local-txt:fresh", name = "新鲜书", totalChapterNum = 38 }
mc:putChapters(book3, cs1015)
local p3 = mc:chaptersPath(book3)
files[p3].time = os.time()
hdrs[p3 .. ".hdr"].time = os.time()
assert(mc:dropStaleMismatchedChapters(book3, 1800) == false, "未过期目录不应清理")
assert(files[p3] ~= nil and hdrs[p3 .. ".hdr"] ~= nil, "未过期目录被误删")

print("stale_dir_cleanup_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "过期不一致目录清理单测未通过"

case_finish