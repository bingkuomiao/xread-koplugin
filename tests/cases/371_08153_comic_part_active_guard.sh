#!/bin/bash
# TC-371 0.8.153 漫画 trim 清理 .part 不误删活跃预取临时包
# 真机根因：comic_prefetch 子进程写 current_<idx>.cbz.part 时，comic_trim 调用
#   ComicCache.cleanParts 无差别删除该书全部 *.cbz.part，子进程随即 Write error，
#   父进程 packOk(tmp) 失败输出 part_invalid，目录显示未缓存（如 87/91 话）。
# 契约：cleanParts 必须跳过 _comic_job/_comic_open_fork 正在写的 .part，只按年龄清陈旧 .part。
CASE_ID="371_08153_comic_part_active_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-371 0.8.153 漫画 trim 清理 .part 保护活跃临时包"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
cc = C.read_text("cache/comic_cache", plugin)
co = C.read_text("feature/cache/comic_open", plugin)
cp = C.read_text("feature/cache/comic_open_prefetch", plugin)
checks = [
    ("活跃 .part 收集", "local function activeParts(shared)" in cc),
    ("预取 job 保护", ('shared.tasks:get("_comic_job")' in cc
        or 'shared.tasks.get, shared.tasks, "_comic_job"' in cc) and "job.part" in cc),
    ("开书 fork 保护", ('shared.tasks:get("_comic_open_fork")' in cc
        or 'shared.tasks.get, shared.tasks, "_comic_open_fork"' in cc)
        and 'tostring(fork.path) .. ".part"' in cc),
    ("清理年龄阈值", "PART_MIN_AGE = 300" in cc and "now - mt >= age_limit" in cc),
    ("活跃 part 跳过", "if not active[path] and (now - mt >= age_limit) then" in cc),
    ("trim 传入任务表", "P.ComicCache.cleanParts(P.BOOK_DIR, stem, P.SHARED)" in co),
    ("预取 chunk 仍触发 trim", "api.scheduleTrim(self, book, target)" in cp and "job.pid, job.part = pid, path .. \".part\"" in cp),
]
for name, ok in checks:
    assert ok, "缺少契约：" + name
print("08153_comic_part_guard_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.153 漫画 .part 并发保护静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_371_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local CC = require("xread.cache.comic_cache")
local lfs = require("libs/libkoreader-lfs")
local dir = os.getenv("XREAD_PART_DIR")
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function exists(p) return lfs.attributes(p, "mode") == "file" end
local function mk(idx, age)
    local p = dir .. "/book_" .. idx .. ".cbz.part"
    local f = assert(io.open(p, "wb"))
    f:write("part-" .. idx)
    f:close()
    lfs.touch(p, os.time() - age)
    return p
end
local now = os.time()
local active = { job = nil, fork = nil }
local shared = { tasks = { get = function(_, key)
    if key == "_comic_job" then return active.job end
    if key == "_comic_open_fork" then return active.fork end
    return nil
end } }

-- 活跃预取任务写 91 话；活跃开书 fork 写 92 话；87/88 是陈旧孤儿；70 是刚创建的新临时包。
mk(91, 600); mk(92, 600); mk(87, 600); mk(88, 600); mk(70, 5)
active.job = { part = dir .. "/book_91.cbz.part" }
active.fork = { path = dir .. "/book_92.cbz" }
local n = CC.cleanParts(dir, "book", shared)
eq(n, 2, "默认 300s 年龄阈值下应只清 87/88 两个陈旧 .part")
eq(exists(dir .. "/book_91.cbz.part"), true, "正在预取的 91 话 .part 必须保留")
eq(exists(dir .. "/book_92.cbz.part"), true, "正在开书打包的 92 话 .part 必须保留")
eq(exists(dir .. "/book_70.cbz.part"), true, "刚创建的新 .part 必须保留")
eq(exists(dir .. "/book_87.cbz.part"), false, "陈旧 .part 87 应被清理")
eq(exists(dir .. "/book_88.cbz.part"), false, "陈旧 .part 88 应被清理")

-- 模拟连续预取 89..93：每章子进程写出 active job.part 时反复执行 trim 清理，活跃文件始终不被删。
for i = 89, 93 do
    local p = mk(i, 600)
    active.job = { part = p }
    for _ = 1, 5 do
        CC.cleanParts(dir, "book", shared)
        if not exists(p) then fail("并发 trim 误删活跃预取 part: " .. p) end
    end
end
-- 任务结束（job 清空）后，陈旧 .part 才会被回收。
active.job, active.fork = nil, nil
CC.cleanParts(dir, "book", shared)
for i = 89, 93 do
    if exists(dir .. "/book_" .. i .. ".cbz.part") then fail("任务结束后陈旧 part 未回收: " .. i) end
end
-- 保留 70 话新文件，避免测试清理误伤。
if not exists(dir .. "/book_70.cbz.part") then fail("未过年龄阈值的 70 话 part 不应被删") end
io.write("TC371 UNIT PASS\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_part_XXXX)
KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_PART_DIR="$TMPDIR_TEST" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/371_unit.log" 2>&1
rc=$?
rm -f "$TMPLUA"; rm -rf "$TMPDIR_TEST"
cat "$RUN_DIR/371_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "TC-371 漫画 .part 活跃保护单测失败（见 371_unit.log）"
grep -q "TC371 UNIT PASS" "$RUN_DIR/371_unit.log" || fail "TC-371 单测未输出 TC371 UNIT PASS"

case_finish
