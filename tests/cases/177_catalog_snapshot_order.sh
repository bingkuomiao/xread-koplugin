#!/bin/bash
# TC-177 目录快照时序与缓存返回值（0.7.17）
# 背景（静态审查 2cd86bb→73a9f6d 发现的两处遗漏 + 一处口径）：
#   ① catalog_view init 里 `_cache_sig = _cacheSignature()` 早于 `_book_is_comic = is_comic`
#      → 首次签名的 cache_fn(bi, nil) 让 state() 回退 isComicBook(book)，小说书 12 行
#      各 lfs.attributes 一次；0.6.298「构建期算一次」要等 2s 后第一拍轮询才生效。
#   ② _refreshCacheRows 用 `self._cache_states and self._cache_states[bi] or cache_fn(...)`：
#      未缓存行在快照里就是 nil（与「无此键」不可区分）→ or 链现场重算，一屏多数行每拍
#      stat/io.open，0.6.299「一屏只算一次」在刷新路径上等于没落地。
#   ③ ChapterCache:trimBook 第二返回值用 #list - #drop（计划数），删失败的项也被算成已删。
# 断言：① is_comic 赋值先于签名、且全文件只算一次；② 快照存在时 nil 直接当结论、
#       回退分支只在没有快照时才走；③ 返回 n_removed 口径；并用 CacheStates.collect
#       实测「未缓存行在快照里是 nil」这一前提成立（上面两条正是建立在它之上）。
CASE_ID="177_catalog_snapshot_order"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-177 目录快照时序与缓存返回值"

# ① 静态：顺序与唯一性
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

cv = __import__("xread_contract").resolve_path("xread/book/catalog_view.lua", root).read_text(encoding="utf-8") + "\n" + __import__("xread_contract").resolve_path("xread/book/catalog_view_pages.lua", root).read_text(encoding="utf-8")
i_calc = cv.find("local is_comic = LocalUtil.isComic(self.book)")
i_set = cv.find("self._book_is_comic = is_comic")
i_sig = cv.find("self._cache_sig = self:_cacheSignature()")
assert i_calc > 0, "找不到 is_comic 计算点"
assert i_set > 0, "找不到 _book_is_comic 赋值"
assert i_sig > 0, "找不到首次签名"
assert i_calc < i_set < i_sig, (
    f"顺序不对：is_comic({i_calc}) 应先赋值({i_set})再算签名({i_sig})，否则首次签名仍拿 nil")
assert cv.count("LocalUtil.isComic(self.book)") == 1, "isComic(self.book) 被算了多次（只应 init 里一次）"
assert "or self.cache_fn(bi, self._book_is_comic) or nil" not in cv, (
    "_refreshCacheRows 仍在用 or 链兜底：快照里的 nil 会被现场重算")
assert "if self._cache_states then" in cv, "快照存在性判断丢了"
assert "state = self.cache_fn(bi, self._book_is_comic) or nil" in cv, (
    "没有快照时的回退分支丢了（外部直接调用时仍要能算）")

ch = __import__("xread_contract").resolve_path("xread/cache/chapter_cache.lua", root).read_text(encoding="utf-8")
assert "return n_removed, #list - n_removed" in ch, "trimBook 第二返回值未改为 #list - n_removed"
assert "#list - #drop" not in ch, "trimBook 仍在用计划数 #drop 充实际删除数"
print("OK")
PY
[ "$?" -eq 0 ] || fail "目录快照时序静态断言失败"
log "  ① is_comic 先于签名 / 唯一计算点 / ② 快照 nil 不再 or 回退 / ③ 返回 n_removed PASS"

# 前提复核：一屏状态确由 CacheStates.collect 逐行算出，未缓存行写入的就是 nil
TMPLUA=$(mktemp /tmp/xread_snap_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local CacheStates = require("xread.core.cache_states")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

local seen = {}
local calls = 0
local states = CacheStates.collect(6, 1, 12, false, function(bi)
    calls = calls + 1
    seen[bi] = true
    if bi == 2 then return "cached" end
    if bi == 4 then return "active" end
    return nil
end)
eq(calls, 6, "一屏 6 行应每行各算一次")
eq(states[2], "cached", "第 2 行状态应入快照")
eq(states[4], "active", "第 4 行状态应入快照")
eq(states[1], nil, "未缓存行在快照里就是 nil（这是结论，不是缺键）")
eq(next(states, 4), nil, "未缓存行不应写入任何占位值（nil 与缺键等价，故读取侧不能靠 or 兜底）")
-- 倒序页同样按 bookIndex 写入（与目录渲染口径一致）
local d = CacheStates.collect(6, 1, 12, true, function(bi) return bi == 6 and "cached" or nil end)
eq(d[6], "cached", "倒序页第 1 格对应章节 6，快照应记在 6 上")
eq(d[1], nil, "倒序页章节 1 不在本页快照里")
io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "快照前提复核失败：$(echo "$out" | tail -3)"
fi
log "  CacheStates.collect：逐行各算一次 / 未缓存行写 nil / 倒序按章节号入桶 PASS"

case_finish
