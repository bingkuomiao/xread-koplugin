#!/bin/bash
# TC-166 目录缓存判定不再逐行重算漫画身份（0.6.298）
# 背景：一屏 12 行 state() 原来每行调一次 isComicBook()，小说书不吃 SHARED.session:get("is_comic") 短路，
# 等于每屏 12 次 lfs.attributes。现在视图构建期算一次、随 cache_fn 传进来。
# 断言：① 传入 is_comic 时 ctx.isComicBook 调用 0 次；② 不传时仍回退（12 行 12 次）；
#       ③ is_comic=true 真的走漫画分支；④ 调用链三处都传了第二参、子进程会摘 onPut。
CASE_ID="166_catalog_state_probe"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-166 目录缓存判定不再逐行重算漫画身份"

TMPLUA=$(mktemp /tmp/xread_stateprobe_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. package.path
-- 只测判定入口：把依赖换成最小桩，不加载 widget / 文件系统
package.loaded["libs/libkoreader-lfs"] = {}
package.loaded["xread.cache.comic_cache"] = {
    packOk = function() return true end,
    hasDone = function() return true end,
    readMan = function() return nil end,
}
package.loaded["xread.core.paths"] = { bookDir = function() return "/tmp/xread-probe" end }

local Fs = require("xread.cache.chapter_state")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end

local comic_calls = 0
local ctx = {
    guard = function(fn, ...) return fn(...) end,
    SHARED = { session = { get = function() return nil end, set = function() end } },
    bookCacheStem = function() return "book" end,
    isComic = function() comic_calls = comic_calls + 1; return false end,
}
local has_calls = 0
local self_ = { chapter_cache = { has = function() has_calls = has_calls + 1; return false end } }
local book = { bookUrl = "u://probe", name = "probe" }
local chapters = { { title = "第1章", url = "c1" } }

-- ① 传入 is_comic=false：12 行一次都不许问 ctx
for i = 1, 12 do Fs.state(self_, ctx, book, i, chapters, false) end
if comic_calls ~= 0 then
    fail("传了 is_comic 仍逐行调 isComic：" .. comic_calls .. " 次")
end

-- ② 不传：必须回退到 ctx，12 行 12 次（证明这个参数是可选回退，不是把旧路径删掉）
comic_calls = 0
for i = 1, 12 do Fs.state(self_, ctx, book, i, chapters) end
if comic_calls ~= 12 then
    fail("未传 is_comic 时应回退 12 次，实际 " .. comic_calls)
end

-- ③ 传入 is_comic=true：必须真的走漫画分支（.cbz 命中即 cached，不再查文本分片）
has_calls = 0
local s = Fs.state(self_, ctx, book, 1, chapters, true)
if s ~= "cached" then fail("漫画分支未生效，state=" .. tostring(s)) end
if has_calls ~= 0 then fail("漫画已命中 .cbz 却还在查文本分片") end

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "state() 判定校验失败：$(echo "$out" | tail -3)"
fi
log "  传入 is_comic 后 12 行 0 次 isComic；不传仍回退 12 次 PASS"

# ④ 调用链：三处 cache_fn 都要带第二参，子进程写分片前要摘 onPut
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

cv = __import__("xread_contract").read_text("book/catalog_view", root)
assert "self._book_is_comic = is_comic" in cv, "视图没把漫画判定存下来"
# 0.6.299 起一屏状态走 cache_states 快照：建行用局部 cache_fn(bi, book_is_comic)，
# 局部刷新回退用 self.cache_fn(bi, self._book_is_comic)，所以带第二参的点从 3 降到 2。
n_local = cv.count("function(bi) return cache_fn and cache_fn(bi, book_is_comic) or nil end")
n_self = cv.count("self.cache_fn(bi, self._book_is_comic)")
assert n_local == 1, f"建行闭包没带 is_comic（找到 {n_local} 处）"
assert n_self == 1, f"局部刷新回退没带 is_comic（找到 {n_self} 处）"
assert "cache_fn(bi) or" not in cv and 'cache_fn and cache_fn(bi) or ""' not in cv, \
    "仍有不带 is_comic 的 cache_fn 调用"

host = __import__("xread_contract").resolve_path("host/catalog", root).read_text(encoding="utf-8")
assert host.count("function(i, is_comic) return SHARED.services.catalog.chapterCacheState(self, book, i, chapters, is_comic) end") == 1, \
    "cache_fn 闭包没带上 is_comic"
assert "function api.chapterCacheState(self, book, i, chapters, is_comic)" in host, \
    "chapterCacheState 没转发 is_comic"

fs = __import__("xread_contract").resolve_path("cache/chapter_state", root).read_text(encoding="utf-8")
assert "function M.state(self, ctx, book, i, chapters, is_comic)" in fs, "state 签名没加 is_comic"

cc = __import__("xread_contract").resolve_path("cache/chapter_cache", root).read_text(encoding="utf-8")
assert "function ChapterCache.detachNotify() _onPut = nil end" in cc, "chapter_cache 没有 detachNotify"

bg = __import__("xread_contract").resolve_path("session/bg_cache", root).read_text(encoding="utf-8")
assert "Safe.safe(job.cache.detachNotify, job.cache)" in bg, "预取子进程写分片前没摘 onPut"
PY

case_finish
