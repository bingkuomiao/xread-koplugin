#!/bin/bash
# TC-167 一屏缓存状态只算一次（0.6.299）
# 同一屏 12 行的状态原来在建行、签名、局部刷色三处各算一遍；现在统一到
# xread/core/cache_states.lua，建行与签名共用一份快照。
# 断言：① 一页 12 行只调用 12 次 cache_fn（不是 24）；② 倒序映射与 bookIndex 一致；
#       ③ 签名与状态表同源；④ 三处调用点都改读快照、且没有第二套循环残留。
CASE_ID="167_cache_states_snapshot"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-167 一屏缓存状态只算一次"

TMPLUA=$(mktemp /tmp/xread_cachestates_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. package.path
local CS = require("xread.core.cache_states")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

-- ① 一页 12 行，cache_fn 只能被调 12 次
local calls = 0
local seen = {}
local function cache_fn(bi)
    calls = calls + 1
    seen[#seen + 1] = bi
    if bi % 2 == 0 then return "cached" end
    return nil
end

local states, sig = CS.collect(100, 1, 12, false, cache_fn)
eq(calls, 12, "第 1 页应只算 12 次")
eq(seen[1], 1, "正序第 1 格应为第 1 章")
eq(seen[12], 12, "正序第 12 格应为第 12 章")
eq(states[2], "cached", "第 2 行应为 cached")
eq(states[1], nil, "第 1 行应为空")

-- ② 倒序：第 1 格是最后一章，映射与 bookIndex 一致
calls = 0
local dseen = {}
states, sig = CS.collect(100, 1, 12, true, function(bi)
    calls = calls + 1
    dseen[#dseen + 1] = bi
    return nil
end)
eq(calls, 12, "倒序也应只算 12 次")
eq(dseen[1], 100, "倒序第 1 格应为第 100 章")
eq(dseen[12], 89, "倒序第 12 格应为第 89 章")

-- ③ 末页越界：只算存在的那几行，不多算
calls = 0
CS.collect(13, 2, 12, false, function() calls = calls + 1; return nil end)
eq(calls, 1, "13 章的末页应只算 1 行")

-- ④ 签名与状态同源：状态变化一定改变签名，状态不变签名恒定
local flip = false
local function f2(bi)
    if flip then return "active" end
    return nil
end
local s1, sig1 = CS.collect(50, 1, 12, false, f2)
local s1b, sig1b = CS.collect(50, 1, 12, false, f2)
eq(sig1, sig1b, "状态没变时签名必须一致")
flip = true
local s2, sig2 = CS.collect(50, 1, 12, false, f2)
if sig1 == sig2 then fail("状态变了签名没变") end

-- ⑤ cache_fn 缺失：不崩，返回空表与空串
local es, esig = CS.collect(10, 1, 12, false, nil)
eq(esig, "", "cache_fn 缺失时签名应为空串")
eq(next(es), nil, "cache_fn 缺失时状态表应为空")

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "缓存状态快照校验失败：$(echo "$out" | tail -3)"
fi
log "  一页 12 行只算 12 次、倒序映射/末页/签名同源 PASS"

# ⑥ 目录视图必须只走这一套：建行读快照、签名产出快照、刷色优先读快照
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

cv = __import__("xread_contract").resolve_path("xread/book/catalog_view.lua", root).read_text(encoding="utf-8") + "\n" + __import__("xread_contract").resolve_path("xread/book/catalog_view_pages.lua", root).read_text(encoding="utf-8")
assert 'require("xread.core.cache_states")' in cv, "catalog_view 没接统一快照模块"
assert "self._cache_sig = self:_cacheSignature()" in cv, "建行前没先算一次快照"
assert "local cache_state = self._cache_states and self._cache_states[bi] or nil" in cv, \
    "建行没读快照（仍在逐行调 cache_fn）"
assert "self._cache_states = states" in cv, "签名没把快照留在视图上"
# 0.7.17：刷色改「有快照就取值（nil 也是结论）」，不再 or 链回退重算；旧断言找不到新写法。
assert "if self._cache_states then" in cv and "state = self._cache_states[bi]" in cv, \
    "局部刷色没优先用快照"
assert "or self.cache_fn(bi, self._book_is_comic) or nil" not in cv, \
    "快照里的 nil（未缓存）会被 or 链抛去现场重算"

# 建行之后不该再算一遍签名（同一页同一瞬间的第二次 12 次 state()）
tail = cv.split("self._cache_sig = self:_cacheSignature()", 1)[1]
build_tail = tail.split("function CatalogView:_cacheSignature", 1)[0]
second = build_tail.count("self:_cacheSignature()")
assert second <= 1, f"init 里仍在重算签名（出现 {second} 次）"

# 三处口径统一后，catalog_view 里自己不该再有 cache_fn 的循环
assert "for i = first, last do" not in cv or "cache_fn(bi" not in cv.split("for i = first, last do", 1)[1][:400], \
    "签名里还留着第二套 cache_fn 循环"
PY
# 0.7.17：本段原先没有 || fail —— python 断言失败只是退出码非 0，case_finish 只看
# FAIL_REASONS，于是这一段自 0.6.299 起一直是「跑但不判」，断言失效也没人发现。
[ "$?" -eq 0 ] || fail "目录视图快照接线契约失败"

case_finish
