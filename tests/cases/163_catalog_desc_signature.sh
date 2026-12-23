#!/bin/bash
# TC-163 目录倒序时缓存签名对齐（0.6.297，0.6.299 契约随快照下沉更新）
# 回归背景：_cacheSignature() 原来直接拿屏幕格号 i 当章号喂 cache_fn，
# 倒序时 monitor 的是开头几章、屏幕显示末尾几章 → 灰底该刷新不刷新。
# 0.6.299 把这段循环下沉到 xread/core/cache_states.lua（建行/签名/刷色共用一份），
# 契约改成断言「同一份倒序映射」：collect 传 desc、indexes 用 count-pos+1，
# 渲染行仍走 bookIndex，三处口径必须仍然一致。
CASE_ID="163_catalog_desc_signature"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-163 倒序缓存签名对齐"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

cv = __import__("xread_contract").resolve_path("xread/book/catalog_view.lua", root).read_text(encoding="utf-8") + "\n" + __import__("xread_contract").resolve_path("xread/book/catalog_view_pages.lua", root).read_text(encoding="utf-8")

start = cv.index("function CatalogView:_cacheSignature()")
body = cv[start:cv.index("function CatalogView:_refreshCacheRows()", start)]

assert 'require("xread.core.cache_states")' in cv, "签名没走统一快照模块"
assert 'self.order == "desc"' in body, "签名没把倒序标志传给快照"
assert "cache_fn(bi, book_is_comic)" in body, "签名没把章号传给 cache_fn"
assert "self.cache_fn(i)" not in body, "签名里仍残留 cache_fn(i)"

# 倒序映射本身：唯一实现在 cache_states.indexes，必须是 count - pos + 1
cs = __import__("xread_contract").resolve_path("xread/core/cache_states.lua", root).read_text(encoding="utf-8")
assert "count - pos + 1" in cs, "快照里的倒序映射丢了（应为 count - pos + 1）"
assert "desc and" in cs, "快照没按 desc 分支"

# 渲染行必须用同一套 bookIndex 口径（否则签名对齐了、行又错位）
assert "local function bookIndex(pos)" in cv, "bookIndex 丢失"
assert "local bi = bookIndex(pos)" in cv, "渲染行没走 bookIndex"
assert "is_current = (bi - 1 == dur)" in cv, "在读高亮口径被动过"

# 局部刷新按行里记的真实下标查状态（0.6.299 起优先读快照）
assert "local bi = row.chapter_index" in cv, "局部刷新没用 row.chapter_index"
assert "self._cache_states[bi]" in cv, "局部刷新没按章号取状态"
PY

if [ $? -ne 0 ]; then fail "倒序签名契约不满足"; fi
log "  签名/渲染/局部刷新三处同用 bookIndex 口径 PASS"

case_finish
