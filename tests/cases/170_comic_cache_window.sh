#!/bin/bash
# TC-170 漫画缓存相邻窗口 + 散落 LRU 回收（0.7.8）
# 真机 0.7.7：目录灰底散落在 6/7/8/11 话且随乱序预取频繁增删。根因是 trimBook 只
# 按 mtime 留「最近 keep 话 + 当前话」，预取一落盘就收，窗口外的话被反复删/建。
# 0.7.8：保护窗口 = 当前话-1 / 当前话 / 当前话+1..+comic_chapters 配置话数，
# 窗口内无条件留；窗口外散落包按 LRU（mtime 旧优先）+ keep_spill + mb 淘汰。
# 断言：① 窗口内全保（含前一话与配置话数的后续话）；② 窗口外超量的最旧先删；
#       ③ 总量超 mb 继续删最旧散落包；④ 窗口话在超容量时也一个不删；
#       ⑤ trimGlobal 的路径数组保护；⑥ 调用方窗口按 comic_chapters 配置而非写死。
CASE_ID="170_comic_cache_window"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-170 漫画缓存相邻窗口 + 散落 LRU 回收"

TMPLUA=$(mktemp /tmp/xread_comicwin_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
-- 只测 comic_cache 的文件系统行为：logger 走 stub，避免拖进 KOReader 全量依赖链。
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local CC = require("xread.cache.comic_cache")
local lfs = require("libs/libkoreader-lfs")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function exists(p) return lfs.attributes(p, "mode") == "file" end

local root_dir = os.getenv("XREAD_COMICWIN_DIR")
local stem = "book"
local step = 0
local function fresh()
    step = step + 1
    local dir = root_dir .. "/s" .. step
    lfs.mkdir(dir)
    return dir
end
-- 造包：写满 MIN_BYTES 的假 zip + EOCD 尾（packOk 需要），mtime 用 touch 控制。
local function mk(dir, index, size, mtime)
    local p = dir .. "/" .. stem .. "_" .. index .. ".cbz"
    local f = io.open(p, "wb")
    if not f then fail("写不了 " .. p) end
    f:write(string.rep("x", math.max(size, 1100)))
    f:write(string.char(80, 75, 5, 6) .. string.rep("\0", 10) .. string.char(1, 0))
    f:close()
    lfs.touch(p, mtime)
    return p
end
local function has(dir, index) return exists(dir .. "/" .. stem .. "_" .. index .. ".cbz") end
local function dir_bytes(dir)
    local sum = 0
    for name in lfs.dir(dir) do
        if name:sub(-4) == ".cbz" then sum = sum + (lfs.attributes(dir .. "/" .. name, "size") or 0) end
    end
    return sum
end

local base = 1800000000

-- ① 窗口 = 当前话-1..当前话+3（配置 3）。窗口内 5 话 + 无散落，一个不删。
local dir1 = fresh()
for i = 7, 11 do mk(dir1, i, 2000, base + i) end
local d, f = CC.trimBook(dir1, stem, 8, 0, 128, { 7, 8, 9, 10, 11 })
eq(d, 0, "窗口内 5 话不应被删")
for i = 7, 11 do eq(has(dir1, i), true, "窗口话 " .. i .. " 必须保留") end

-- ② 窗口外散落包超 keep：mtime 最旧的两个先删。
-- 窗口 {8,9,10}，散落 {1,2,3,20}，mtime 1<2<3<20，keep_spill=2 → 删 1、2。
local dir2 = fresh()
for _, i in ipairs({ 8, 9, 10, 1, 2, 3, 20 }) do mk(dir2, i, 2000, base + i) end
d = CC.trimBook(dir2, stem, 8, 2, 128, { 8, 9, 10 })
eq(has(dir2, 1), false, "散落最旧话 1 应被 LRU 删掉")
eq(has(dir2, 2), false, "散落次旧话 2 应被 LRU 删掉")
eq(has(dir2, 3), true, "散落话 3 应在 keep_spill 内保留")
eq(has(dir2, 20), true, "散落最新话 20 应保留")
for _, i in ipairs({ 8, 9, 10 }) do eq(has(dir2, i), true, "窗口话 " .. i .. " 必须保留") end

-- ③ 容量淘汰（0.7.9 补强：不只看窗口话，还要断言真实总量达标 + over 正确）。
-- 窗口话 9/10 各 5MB，散落 3/20 各 2KB、4/5 各 5MB，总量 ≈20MB；
-- mb=12、keep_spill=2：先按数量删最旧散落，再按容量删到真实总量 <=12MB。窗口 9/10 必留。
local dir3 = fresh()
local MB = 1024 * 1024
for _, i in ipairs({ 3, 20, 4, 5, 9, 10 }) do
    mk(dir3, i, (i == 3 or i == 20) and 2000 or 5 * MB, base + i)
end
local d3, f3, o3 = CC.trimBook(dir3, stem, nil, 2, 12, { 9, 10 })
eq(has(dir3, 9), true, "超容量时窗口话 9 必须保留")
eq(has(dir3, 10), true, "超容量时窗口话 10 必须保留")
eq(dir_bytes(dir3) <= 12 * MB, true,
    "回收后磁盘真实总量必须 <=12MB（实际 " .. math.floor(dir_bytes(dir3) / MB) .. "MB）")
eq(o3, 0, "散落包足够多时容量能压到限额内，over 应为 0（实际 " .. tostring(o3) .. "）")

-- ④ 边界：散落包不足 keep_spill 但总量超 mb（窗口话本身就大），不能崩、窗口话保留。
local dir4 = fresh()
mk(dir4, 9, 20 * MB, base + 9)
mk(dir4, 10, 2 * MB, base + 10)  -- 唯一散落包，keep=3 但只有 1 个
d = CC.trimBook(dir4, stem, nil, 3, 12, { 9, 10 })
eq(has(dir4, 9), true, "超容量边界下窗口话 9 必须保留")
eq(has(dir4, 10), true, "超容量边界下窗口话 10 必须保留")

-- ⑤ trimGlobal 路径数组：两个路径都保，其余最旧先删。
local dir5 = fresh()
local p1, p2 = mk(dir5, 101, 2000, base + 1), mk(dir5, 102, 2000, base + 2)
mk(dir5, 103, 2000, base + 3)
d = CC.trimGlobal(dir5, 0.001, { p1, p2 })
eq(exists(p1), true, "trimGlobal 保护数组中的路径 1 必须保留")
eq(exists(p2), true, "trimGlobal 保护数组中的路径 2 必须保留")

io.write("OK\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_comicwin_XXXX)
out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_COMICWIN_DIR="$TMPDIR_TEST" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
rm -rf "$TMPDIR_TEST"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "漫画缓存窗口单测失败：$(echo "$out" | tail -5)"
fi
log "  窗口内全保 / 散落 LRU / 容量淘汰 / 多路径保护 PASS"

# ⑤ 调用方窗口按 comic_chapters 配置（不写死 3）
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
s = __import__("xread_contract").resolve_path("xread/feature/cache/comic_open.lua", root).read_text(encoding="utf-8") + "\n" + __import__("xread_contract").resolve_path("xread/feature/cache/comic_open_prefetch.lua", root).read_text(encoding="utf-8")
checks = {
    "配置读取": 'getSetting(self, "comic_chapters"' in s,
    # 0.7.15：窗口形状下沉到 json_cache.window(kind="issue")，comic_cache 转供，
    # 调用方只传 ahead（comic_open 不再直连 json_cache，避免新增依赖边）
    "窗口委托": "ComicCache.readingWindow(reading, ahead)" in s,
    "数组保护": "P.path_of(book, idx)" in s,
    # 0.7.15：额度参数更名 quota_mb（单书/全局共用同一个 comic_cache_mb，见 doc 第十二节）
    "trimGlobal 多路径": "P.ComicCache.trimGlobal(P.BOOK_DIR, C.quota_mb, protect)" in s,
    "队列近距重排": "order_by_near(job.order, from_index)" in s
        and "math.abs(a - anchor)" in s,
    "around 窗口判定": "around_in_window" in s
        and "not reading or around_in_window" in s,
    # 0.7.10 跳章裁剪：锚点全程 start_index，两批入队后统一裁一次
    "跳章裁剪纯函数": "local function prune_comic_order(job, anchor, ahead, ranges)" in s,
    "裁剪含入队区间": "for _r, range in ipairs(ranges or {})" in s,
    "裁剪子进程终止": "local function trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)" in s,
    "openIt 统一裁剪": "trim_queue(SHARED, SHARED._comic_job, math.max(0, batch), start_index, ranges)" in s,
    "wait 跳回裁剪": "trim_queue(SHARED, cjob, ahead, start_index, { { start_index, start_index } })" in s,
    "裁剪锚点稳定": "local idx = anchor + k" in s,
    # 0.7.10 方案B：全局保护所有书 + 话号来源归一化
    "全局保护扩展": "extend_global_protect(protect," in s,
    "话号双格式归一": "local function idx_of(v)" in s
        and "if type(v) == \"table\" then return tonumber(v.index) end" in s,
}
jc = __import__("xread_contract").resolve_path("xread/data/json_cache.lua", root).read_text(encoding="utf-8")
for name, ok in checks.items():
    if not ok:
        print("FAIL: " + name)
        raise SystemExit(1)
# 窗口形状唯一实现：漫画「前一话 .. +ahead」的循环必须在 json_cache 里，
# 不再各写一遍（0.7.15 融合前 comic_open 自己有一段）。
if "for k = -1, ahead" not in jc or "if idx >= 1 then out[#out + 1] = idx end" not in jc:
    print("FAIL: 漫画窗口循环未落在 json_cache.window")
    raise SystemExit(1)
print("OK")
PY
out=$?
[ "$out" -eq 0 ] || fail "调用方窗口配置契约失败"

case_finish
