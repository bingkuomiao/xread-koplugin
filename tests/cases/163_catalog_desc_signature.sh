#!/bin/bash
# TC-163 目录倒序时缓存签名对齐（0.6.297）
# 回归背景：_cacheSignature() 原来直接拿屏幕格号 i 当章号喂 cache_fn，
# 倒序时 monitor 的是开头几章、屏幕显示末尾几章 → 灰底该刷新不刷新。
CASE_ID="163_catalog_desc_signature"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-163 倒序缓存签名对齐"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

cv = (root / "xread/catalog_view.lua").read_text(encoding="utf-8")

start = cv.index("function CatalogView:_cacheSignature()")
body = cv[start:cv.index("-- 预加载高亮的轮询", start)]

assert 'local count = #chapters' in body, "签名函数缺少章节总数"
assert 'local desc = self.order == "desc"' in body, "签名函数没识别倒序"
assert "local bi = desc and (count - i + 1) or i" in body, "签名仍直接用格号 i 当章号"
assert "self.cache_fn(bi)" in body, "签名没有把 bookIndex 后的章号传给 cache_fn"
assert "self.cache_fn(i)" not in body, "签名里仍残留 cache_fn(i)"

# 渲染行必须用同一套 bookIndex 口径（否则签名对齐了、行又错位）
assert "local function bookIndex(pos)" in cv, "bookIndex 丢失"
assert "local bi = bookIndex(pos)" in cv, "渲染行没走 bookIndex"
assert "is_current = (bi - 1 == dur)" in cv, "在读高亮口径被动过"

# 局部刷新按行里记的真实下标查状态
assert "local bi = row.chapter_index" in cv, "局部刷新没用 row.chapter_index"
assert "local state = self.cache_fn(bi) or nil" in cv, "局部刷新没按 bookIndex 查状态"
PY

if [ $? -ne 0 ]; then fail "倒序签名契约不满足"; fi
log "  签名/渲染/局部刷新三处同用 bookIndex 口径 PASS"

case_finish
