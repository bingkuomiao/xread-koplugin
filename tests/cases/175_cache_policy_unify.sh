#!/bin/bash
# TC-175 缓存策略融合：小说/漫画共用窗口与淘汰计划（0.7.15）
# 背景：过去四处各写一套「保护窗口 + LRU + 额度」——
#   chapter_cache:trimBook（|i-around|<=window 删）、comic_cache:trimBook（窗口内保 +
#   散落 LRU + 数量 + 总额）、comic_cache:trimGlobal 与 json_cache:gc_lru（全局 LRU）。
#   0.7.9 那次「total 只算窗口话」的口径 bug 就是重复实现漂移出来的。
# 0.7.15：窗口形状收进 JC.window(kind,...)、淘汰决策收进 JC.plan_evict(list,opts)，
#   两个缓存只保留「自己的单位怎么落盘、删完清什么附属文件」。
# 断言：① 小说窗口对称 + 裁到 1；② 漫画窗口 -1..+ahead；③ keep=0 = 窗口外全删；
#       ④ keep=n = 只留 n 个散落；⑤ 额度刀 + over 回报；⑥ 受保护项超额度只报不删；
#       ⑦ 删包连带清 .done/.man；⑧ 两套缓存都走同一个 plan_evict（不许再写本地 LRU）。
CASE_ID="175_cache_policy_unify"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-175 缓存策略融合"

TMPLUA=$(mktemp /tmp/xread_policy_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local JC = require("xread.data.json_cache")
local CC = require("xread.cache.comic_cache")
local lfs = require("libs/libkoreader-lfs")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function seq(t)
    local out = {}
    for _i, v in ipairs(t) do out[#out + 1] = tostring(v) end
    return table.concat(out, ",")
end
local function keyset(t)
    local s = {}
    for _i, v in ipairs(t) do s[v] = true end
    return s
end

-- ① 小说窗口：对称 ±window，下界裁到 1。
eq(seq(JC.window("chapter", 5, { window = 2 })), "3,4,5,6,7", "小说窗口应为 ±2")
eq(seq(JC.window("chapter", 1, { window = 20 })), seq((function()
    local t = {} for i = 1, 21 do t[#t + 1] = i end return t
end)()), "小说窗口在开头应裁到 1")
eq(#JC.window("chapter", nil, { window = 3 }), 0, "无章号时窗口应为空")

-- ② 漫画窗口：前一话 .. +ahead（往前固定 1 话）。
eq(seq(JC.window("issue", 5, { ahead = 2 })), "4,5,6,7", "漫画窗口应为 -1..+2")
eq(seq(JC.window("issue", 1, { ahead = 2 })), "1,2,3", "漫画第 1 话窗口裁掉第 0 话")
eq(seq(JC.window("issue", 5, { ahead = 0 })), "4,5", "ahead=0 时只剩前一话与当前话")

-- ③ 小说语义（keep=0）：窗口外全删，窗口内一个不动。
local novel = {}
for i = 1, 9 do novel[#novel + 1] = { index = i, size = 100 } end
local drop = JC.plan_evict(novel, { protect = keyset({ 3, 4, 5, 6, 7 }), keep = 0, limit = math.huge })
local dropped = {}
for _i, it in ipairs(drop) do dropped[#dropped + 1] = it.index end
table.sort(dropped)
eq(seq(dropped), "1,2,8,9", "窗口外分片应全删（小说 keep=0）")

-- ④ 漫画语义（keep=n）：散落只留 n 个，旧的先走。
local comic = {}
for i = 1, 10 do comic[#comic + 1] = { index = i, size = 2000, mtime = 1000 + i } end
drop = JC.plan_evict(comic, { protect = keyset({ 4, 5, 6 }), keep = 2, limit = math.huge })
dropped = {}
for _i, it in ipairs(drop) do dropped[#dropped + 1] = it.index end
table.sort(dropped)
eq(seq(dropped), "1,2,3,7,8", "散落包应只留最新 2 个（9/10），其余按 mtime 旧优先删")

-- ⑤ 额度刀（keep=nil 时只按额度收）：25MB 里保 1 个 5MB，limit=12MB 必须删 3 个。
local MB = 1024 * 1024
local big = {}
for i = 1, 5 do big[#big + 1] = { path = "p" .. i, size = 5 * MB, mtime = 1000 + i } end
drop, _, over = JC.plan_evict(big, { protect = keyset({ "p1" }), limit = 12 * MB })
eq(#drop, 3, "limit=12MB 时应删掉 3 个 5MB 包")
eq(over, 0, "删够后 over 应为 0")
local left = 0
for _i, it in ipairs(big) do
    local dropped_this = false
    for _j, d in ipairs(drop) do if d.path == it.path then dropped_this = true end end
    if not dropped_this then left = left + (it.size or 0) end
end
eq(left <= 12 * MB, true, "删完总量必须 <= 12MB（实际 " .. math.floor(left / MB) .. "MB）")

-- ⑥ 受保护项自己就超额度：删无可删，over 如实回报，不能删保护项。
drop, _, over = JC.plan_evict({ { key = "p1", size = 20 * MB, mtime = 1 } },
    { protect = { p1 = true }, limit = 12 * MB })
eq(#drop, 0, "受保护且超额度时不应删任何东西")
eq(over, 8 * MB, "over 应回报超出的 8MB")

-- ⑥-bis 0.7.17：额度 0 是「零额度」= 只留 protect（0.7.15 之前的旧语义：mb=0 → limit=0 → 删光散落包）。
-- 0.7.15 新写的 plan_evict 把 limit<=0 当 math.huge，手改配置 comic_cache_mb=0 会翻转成「不设额度」。
eq(JC.limit_bytes(0, 64), 0, "limit_bytes(0) 应返回 0 字节")
eq(JC.limit_bytes(nil, 64), 64 * MB, "limit_bytes(nil) 应回落 fallback")
eq(JC.limit_bytes(-3, 64), 0, "负额度按零额度")
local zero_list = {}
for i = 1, 4 do zero_list[#zero_list + 1] = { key = i, size = 5 * MB, mtime = 100 + i } end
drop, _, over = JC.plan_evict(zero_list, { protect = keyset({ 1 }), keep = 3, limit = JC.limit_bytes(0, 64) })
eq(#drop, 3, "mb=0 应删光窗口外散落包（只留受保护项）")
eq(over, 5 * MB, "mb=0 时受保护项 5MB 全部算超出")
drop = JC.plan_evict(zero_list, { protect = keyset({ 1 }), keep = 3, limit = nil })
eq(#drop, 0, "limit=nil 才是不按额度收")
drop = JC.plan_evict(zero_list, { protect = keyset({ 1 }), keep = 3, limit = math.huge })
eq(#drop, 0, "limit=math.huge 不按额度收")

-- ⑦ 删包连带清 .done / .man（孤儿清单会让 identityOk 判定走错分支）。
local dir = os.getenv("XREAD_POLICY_DIR")
lfs.mkdir(dir)
local stem = "book"
local function mk(index, mtime)
    local p = dir .. "/" .. stem .. "_" .. index .. ".cbz"
    local f = io.open(p, "wb")
    f:write(string.rep("x", 1200))
    f:write(string.char(80, 75, 5, 6) .. string.rep("\0", 10) .. string.char(1, 0))
    f:close()
    lfs.touch(p, mtime)
    local fd = io.open(p .. ".done", "w") fd:write("3") fd:close()
    local fm = io.open(p .. ".man", "w") fm:write("v=1\nbook=x\nchapter=y\npages=3\ntotal=3\ncomplete=1\n") fm:close()
    return p
end
local keep_p = mk(9, 2000)
local gone_p = mk(3, 1000)
CC.trimBook(dir, stem, 9, 0, 128, { 9 })
eq(lfs.attributes(gone_p, "mode"), nil, "窗口外散落包应被删")
eq(lfs.attributes(gone_p .. ".done", "mode"), nil, "被删包的 .done 必须一起清掉")
eq(lfs.attributes(gone_p .. ".man", "mode"), nil, "被删包的 .man 必须一起清掉")
eq(lfs.attributes(keep_p, "mode") ~= nil, true, "受保护包必须保留")
eq(lfs.attributes(keep_p .. ".man", "mode") ~= nil, true, "受保护包的 .man 必须保留")

-- ⑧ 回收节流（0.7.15）：同一本书在窗口内只真扫一次，换书/超窗口立刻扫，
-- 看门狗冷却期内不跟预取跑，force 永远放行。
local gate = { key = "A", at = 100.0 }
eq(JC.throttle(gate, "A", 100.5, false, 1.5), "defer", "同书 1.5s 内应节流")
eq(JC.throttle(gate, "A", 102.0, false, 1.5), "run", "过窗口应真扫")
eq(JC.throttle(gate, "B", 100.5, false, 1.5), "run", "换书不节流")
eq(JC.throttle(gate, "A", 100.5, true, 1.5), "run", "force 必须放行")
eq(JC.throttle({ key = "A", at = 100.0, cool_until = 130.0 }, "A", 101.0, false, 1.5),
    "cool", "看门狗冷却期内应跳过自动回收")
eq(JC.throttle({ key = "A", at = 100.0, cool_until = 130.0 }, "A", 101.0, true, 1.5),
    "run", "冷却期内关书仍要强制回收")

io.write("OK\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_policy_XXXX)
out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_POLICY_DIR="$TMPDIR_TEST" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
rm -rf "$TMPDIR_TEST"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "缓存策略单测失败：$(echo "$out" | tail -5)"
fi
log "  窗口形状 / keep=0 / keep=n / 额度刀 / over / 附属文件清理 PASS"

# ⑧ 两套缓存都走同一个 plan_evict，且不许再在缓存模块里写本地 LRU 排序。
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
jc = __import__("xread_contract").resolve_path("xread/data/json_cache.lua", root).read_text(encoding="utf-8")
cc = __import__("xread_contract").resolve_path("xread/cache/comic_cache.lua", root).read_text(encoding="utf-8")
ch = __import__("xread_contract").resolve_path("xread/cache/chapter_cache.lua", root).read_text(encoding="utf-8")
checks = {
    "窗口唯一实现": "function M.window(kind, center, opts)" in jc
        and 'if kind == "chapter" then' in jc
        and "for k = -1, ahead do" in jc,
    "淘汰计划唯一实现": "function M.plan_evict(list, opts)" in jc
        and "if not protect[k] then spill[#spill + 1] = it end" in jc,
    "数量刀可关": "if keep_n ~= nil then" in jc,
    "总额计入全部项": "total = total + (it.size or 0)" in jc
        and "total = total - (it.size or 0)" in jc,
    "LRU 排序": "(a.mtime or 0) < (b.mtime or 0)" in jc,
    "超额回报": "local over = total > limit and (total - limit) or 0" in jc,
    "漫画本书 trim 走计划": "local drop, freed, over = JC.plan_evict(list, {" in cc,
    "漫画全局 trim 走计划": "local drop, freed = JC.plan_evict(list, {" in cc,
    "漫画删包清附属": "function M.removePack(path)" in cc
        and "M.clearDone(path)" in cc and "M.clearMan(path)" in cc,
    # 窗口形状在 json_cache 定义一次，comic_cache 转供，comic_open 只传 ahead
    "漫画窗口转供": 'return JC.window("issue", reading, { ahead = ahead })' in cc,
    "漫画窗口委托": "ComicCache.readingWindow(reading, ahead)"
        in __import__("xread_contract").resolve_path("xread/feature/cache/comic_open.lua", root).read_text(encoding="utf-8"),
    "小说窗口走共用": 'JC.window("chapter", around, { window = window })' in ch,
    "小说淘汰走共用": "JC.plan_evict(list, { protect = keep, keep = 0, limit = math.huge })" in ch,
    "小说不再自己算窗口": "math.abs(idx - around) > window" not in ch,
    "漫画不再自己排 LRU": "table.sort(spill" not in cc and "protected[it.index]" not in cc,
    "全局 LRU 走共用": "M.plan_evict(list, { protect = protect, limit = limit })" in jc,
    "节流判定共用": "function M.throttle(state, key, now, force, gap)" in jc
        and "M.trimGate = JC.throttle" in cc,
    "漫画调用节流": "P.ComicCache.trimGate(gate, stem, now, force, TRIM_GAP)"
        in __import__("xread_contract").resolve_path("xread/feature/cache/comic_open.lua", root).read_text(encoding="utf-8"),
    "关书强制回收": "comic_open.trimCache(self, SHARED.book, idx, true)"
        in __import__("xread_contract").resolve_path("xread/quick/close.lua", root).read_text(encoding="utf-8"),
}
bad = [k for k, v in checks.items() if not v]
for k in bad:
    print("FAIL: " + k)
raise SystemExit(1 if bad else 0)
PY
out=$?
[ "$out" -eq 0 ] || fail "策略融合静态契约失败"

case_finish
