#!/bin/bash
# TC-162 缓存分片身份判定（0.6.297）
# 回归背景：后台预取 worker 曾漏传 ch.url，写出的分片没有 `--xread:ch=` 身份头；
# 而 has() 对无头分片「未知身份放行」，于是目录重排/换源后同序号旧片仍判「已缓存」
# （灰底虚报），且 countCachedAhead 也走 has()，旧片挡住新片、自己永远不被覆盖。
CASE_ID="162_catalog_cache_identity"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-162 缓存分片身份判定"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

cc = __import__("xread_contract").resolve_path("xread/cache/chapter_cache.lua", root).read_text(encoding="utf-8")
assert 'local HEAD = "--xread:ch="' in cc, "身份头常量丢失"

start = cc.index("function ChapterCache:has(")
body = cc[start:cc.index("function ChapterCache:get(", start)]

assert 'if url and tostring(url) ~= "" then' in body, "has() 缺少带 url 的身份校验分支"
# 带 url 时，无头分片必须判未命中（本次修复的核心）
assert 'if type(first) ~= "string" or first:sub(1, #HEAD) ~= HEAD then' in body, \
    "has() 仍把无头分片当有效缓存（未收敛）"
assert body.count("return false") >= 3, "has() 的未命中分支数目不对"
assert 'first:sub(#HEAD + 1) ~= tostring(hash(tostring(url)))' in body, "身份比对丢失"

# 写入口：后台 worker 必须带 ch.url（0.6.295 修的那处，不许回退）
bg = __import__("xread_contract").resolve_path("xread/session/bg_cache.lua", root).read_text(encoding="utf-8")
assert "job.cache.put, job.cache, job.book, i, content, ch and ch.url" in bg, \
    "bg_cache worker 写分片又漏传 ch.url"
assert "job.cache:put(job.book, i, content, ch and ch.url)" in bg, \
    "bg_cache 主进程路径没有带 ch.url"
assert "has(book, i, url)" in bg, "countCachedAhead 没带 url 调 has()"

# 开书/预取路径也要带 url，否则收敛不了
oc = __import__("xread_contract").resolve_path("xread/session/open_chapter.lua", root).read_text(encoding="utf-8")
assert oc.count("cur_ch and cur_ch.url") >= 3, "open_chapter 的 put 调用点少于 3 处带 url"
PY

if [ $? -ne 0 ]; then fail "身份判定契约不满足"; fi
log "  无头分片→未命中；worker/主进程/开书三条写入口全部带 url PASS"

case_finish
