#!/bin/bash
# TC-189 0.7.22 P1 剩余两项契约（占位页先行 + 空目录异步）
# 背景：
#   1) open_chapter 里「无缓存时 UI 线程同步 getBookContentRaw(timeout=10)」弱网下整屏冻 10s；
#      改为后台预取 + 占位页先行，_watchPlaceholderFill 负责正文落盘后重开（含漫画标记）。
#   2) open_book 空目录同步 getChapterList（timeout=12）改为子进程拉 + 轮询 meta_cache。
# 验收（静态契约）：
#   - open_chapter：占位先行分支（defer_net）、后台预取、ph_skip=true 存在；
#     _watchPlaceholderFill 认漫画标记（comic_mark）且在重开前清 0.6s 去重键；
#   - open_book：_fetchChapterListAsync 存在（fork + Poll 轮询 + putChapters），
#     continueOpen 走它，不再直接同步 getChapterList。
CASE_ID="189_p1_async_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-189 P1 占位先行 + 空目录异步契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
oc = (__import__("xread_contract").resolve_path("session/open_chapter", root)).read_text(encoding="utf-8")
ob = (__import__("xread_contract").resolve_path("session/open_book", root)).read_text(encoding="utf-8")

# --- open_chapter：占位先行 ---
assert "defer_net" in oc, "缺少 defer_net 占位先行分支"
assert "SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, index, true)" in oc, "占位先行没有起后台预取"
assert "ph_skip = true" in oc, "占位先行没有置 ph_skip"
# Batch6 已移除 UI 线程同步兜底：无缓存时统一占位先行 + 后台预取
assert "getBookContentRaw" not in oc, "open_chapter 又直接同步读正文"
assert "no_sync_fallback" in oc, "占位先行分支缺少无同步兜底标记"

# --- _watchPlaceholderFill：认漫画标记 + 清去重键 ---
fill = oc[oc.find("api._watchPlaceholderFill = function(self, book, chapters, index, path, tries)"):]
fill = fill[:fill.find("Timer.after(Timer.key_for(self, \"open_chapter.placeholder_fill\"")]
assert "comic_mark" in fill, "_watchPlaceholderFill 不认漫画标记"
assert "isComic(book)" in fill, "_watchPlaceholderFill 没判 isComic"
assert "self._open_chapter_key, self._open_chapter_at = nil, 0" in fill, \
    "占位补正文重开前没清 0.6s 去重键"

# --- open_book：空目录异步 ---
assert "api._fetchChapterListAsync = function(self, book, cb)" in ob, "缺少 _fetchChapterListAsync"
fn = ob[ob.find("api._fetchChapterListAsync = function(self, book, cb)"):]
fn = fn[:fn.find("api.openBook = function(self, book, opts)")]
assert "runInSubProcess" in fn, "空目录异步没有走子进程"
assert "client:getChapterList(book)" in fn, "子进程没有调 getChapterList"
assert "cache:putChapters(book, list)" in fn, "子进程没有写 meta_cache"
assert "D.Poll.every(0.2" in fn, "空目录异步没有轮询 meta_cache"
assert "cache:getChapters(book, nil)" in fn, "轮询没有读 meta_cache"

assert "api._fetchChapterListAsync(self, book, function(list)" in ob, "continueOpen 没有走异步目录拉取"
assert "chs = self.client:getChapterList(book)" not in ob, "continueOpen 仍有同步 getChapterList"
print("p1_async_contracts=1")
PY
[ "$?" -eq 0 ] || fail "P1 占位先行/空目录异步契约未通过"

for f in session/open_chapter session/open_book; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$(xread_src "$f")]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish