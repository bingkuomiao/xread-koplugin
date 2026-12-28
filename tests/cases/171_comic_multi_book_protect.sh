#!/bin/bash
# TC-171 漫画全局回收：多书窗口保护 + 磁盘包名反推话号兜底（0.7.10 方案B）
# 问题⑤：trimGlobal 原来只 protect 当前书的窗口，多书来回切换时别的书包按 mtime
# 被删，下次进书要重下。方案B：全局回收按「所有书的最近窗口」保护；本地话号
# 文件缺失时用磁盘包名 <stem>_<idx>.cbz 反推每本书最近一话兜底。
# 断言：① recentIndexByStem 从多书包名反推各自最近话；② trimGlobal 带两本书的
#       窗口路径时两本都保住，窗口外散落按 mtime 删；③ 当前书窗口与兜底话号同源。
CASE_ID="171_comic_multi_book_protect"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-171 漫画全局回收多书窗口保护"

TMPLUA=$(mktemp /tmp/xread_cmulti_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local CC = require("xread.cache.comic_cache")
local lfs = require("libs/libkoreader-lfs")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function exists(p) return lfs.attributes(p, "mode") == "file" end

local dir = os.getenv("XREAD_CMULTI_DIR")
lfs.mkdir(dir)
local base = 1800000000
local function mk(stem, index, mtime)
    local p = dir .. "/" .. stem .. "_" .. index .. ".cbz"
    local f = io.open(p, "wb")
    if not f then fail("写不了 " .. p) end
    f:write(string.rep("x", 1200))
    f:write(string.char(80, 75, 5, 6) .. string.rep("\0", 10) .. string.char(1, 0))
    f:close()
    lfs.touch(p, mtime)
    return p
end

-- ① 磁盘包名反推：每本书取「mtime 最新」的那话，跨书互不干扰。
mk("bookA", 3, base + 30)
mk("bookA", 8, base + 80)
mk("bookB", 20, base + 200)
mk("bookB", 19, base + 190)
local recent = CC.recentIndexByStem(dir)
eq(recent.bookA and recent.bookA.index, 8, "bookA 应反推到最近话 8")
eq(recent.bookB and recent.bookB.index, 20, "bookB 应反推到最近话 20")

-- ② 全局回收：两本书窗口路径都在 protect 里，窗口外散落按 mtime 删。
local protect = {}
local function add_window(stem, reading)
    for k = -1, 2 do
        local idx = reading + k
        if idx >= 1 then protect[#protect + 1] = dir .. "/" .. stem .. "_" .. idx .. ".cbz" end
    end
end
add_window("bookA", 8)   -- 7,8,9,10
add_window("bookB", 20)  -- 19,20,21,22
local keepA = mk("bookA", 9, base + 90)
local keepB = mk("bookB", 21, base + 210)
local oldA = mk("bookA", 3, base + 30)
local oldB = mk("bookB", 2, base + 20)
local d, f = CC.trimGlobal(dir, 0.001, protect)
eq(exists(keepA), true, "bookA 窗口话 9 必须保留")
eq(exists(keepB), true, "bookB 窗口话 21 必须保留")
eq(exists(oldA), false, "bookA 窗口外散落话 3 应被回收")
eq(exists(oldB), false, "bookB 窗口外散落话 2 应被回收")

-- ③ 保护窗口总和超额度时，只保当前书 keep_protect，其余受保护窗口按 LRU 让位
for _, idx in ipairs({7, 8, 9, 10}) do mk("bookA", idx, base + 100 + idx) end
for _, idx in ipairs({19, 20, 21, 22}) do mk("bookB", idx, base + 200 + idx) end
local keepB = {}
for _, idx in ipairs({19, 20, 21, 22}) do keepB[#keepB + 1] = dir .. "/bookB_" .. idx .. ".cbz" end
local d3, f3, o3 = CC.trimGlobal(dir, 0.005, protect, keepB)
eq(exists(dir .. "/bookA_9.cbz"), false, "超额度时非当前书受保护窗口应让位")
eq(exists(dir .. "/bookB_21.cbz"), true, "当前书窗口必须保留")
eq(o3, 0, "当前书窗口未超额度时 over 应归零")
eq(d3, 4, "应回收 bookA 四个受保护窗口包")

io.write("OK\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_cmulti_XXXX)
out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_CMULTI_DIR="$TMPDIR_TEST" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
rm -rf "$TMPDIR_TEST"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "多书保护单测失败：$(echo "$out" | tail -5)"
fi
log "  磁盘反推 / 多书窗口保护 PASS"

# ③ 调用侧确实把本地话号与磁盘兜底两路都并入全局 protect
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
s = __import__("xread_contract").resolve_path("feature/cache/comic_open", root).read_text(encoding="utf-8")
checks = {
    "本地话号并入": "P.ReadIndex.indices(P.BOOK_DIR)" in s,
    "磁盘兜底并入": "P.ComicCache.recentIndexByStem(P.BOOK_DIR)" in s,
    "两路传给扩展": "extend_global_protect(protect," in s,
}
for name, ok in checks.items():
    if not ok:
        print("FAIL: " + name)
        raise SystemExit(1)
print("OK")
PY
out=$?
[ "$out" -eq 0 ] || fail "多书保护调用侧契约失败"

case_finish
