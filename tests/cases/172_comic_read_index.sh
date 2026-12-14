#!/bin/bash
# TC-172 漫画本地话号文件读写与兜底（0.7.10 方案B）
# 方案B 的全局保护依赖一份轻量本地话号 <BOOK_DIR>/xread_comic_read.json：
# 关书与开书落点各写一次，trimGlobal 用它算每本书的最近窗口。
# 断言：① 缺失/坏文件按空表处理，不抛异常；② set/get/indices 正常往返；
#       ③ 非法 stem/index 被拒绝；④ 坏 JSON 文件不影响读取；⑤ 原子写无临时残留。
CASE_ID="172_comic_read_index"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-172 漫画本地话号文件读写与兜底"

TMPLUA=$(mktemp /tmp/xread_cri_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local RI = require("xread.core.comic_read_index")
local lfs = require("libs/libkoreader-lfs")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function exists(p) return lfs.attributes(p, "mode") == "file" end

local dir = os.getenv("XREAD_CRI_DIR")
lfs.mkdir(dir)

-- ① 缺失：get 返回 nil，indices 为空表，不抛异常。
eq(RI.get(dir, "s1"), nil, "缺失文件时 get 应返回 nil")
eq(next(RI.indices(dir)), nil, "缺失文件时 indices 应为空")

-- ② set/get/indices 往返，多书并存。
eq(RI.set(dir, "s1", 8), true, "set s1=8 应成功")
eq(RI.get(dir, "s1"), 8, "get s1 应回到 8")
eq(RI.set(dir, "s2", 20), true, "set s2=20 应成功")
local all = RI.indices(dir)
eq(all.s1, 8, "indices.s1 应为 8")
eq(all.s2, 20, "indices.s2 应为 20")

-- ③ 同书更新：index 被覆盖，ts 是 Unix 秒（> 1e9）。
eq(RI.set(dir, "s1", 9), true, "更新 s1=9 应成功")
eq(RI.get(dir, "s1"), 9, "get s1 应为更新后的 9")
local f = io.open(RI.path(dir), "r")
local raw = f and f:read("*a") or ""
if f then f:close() end
eq(raw:find("s1", 1, true) ~= nil, true, "落盘 JSON 应含 stem s1")
eq(raw:find("ts", 1, true) ~= nil, true, "落盘 JSON 应含时间戳 ts")

-- ④ 非法输入被拒绝，不污染已有记录。
eq(RI.set(dir, "", 5), false, "空 stem 应被拒绝")
eq(RI.set(dir, "s3", 0), false, "index=0 应被拒绝")
eq(RI.set(dir, "s3", nil), false, "index=nil 应被拒绝")
eq(RI.get(dir, "s1"), 9, "非法写入不应改动已有 s1")
eq(RI.get(dir, "s3"), nil, "非法 stem 不应产生记录")

-- ⑤ 坏 JSON 文件：read 按空表处理，不崩；set 能重建。
local bf = io.open(RI.path(dir), "w")
bf:write("{ this is not json ")
bf:close()
eq(RI.get(dir, "s1"), nil, "坏文件时 get 应返回 nil")
eq(next(RI.indices(dir)), nil, "坏文件时 indices 应为空")
eq(RI.set(dir, "s4", 5), true, "坏文件后 set 应能重建")
eq(RI.get(dir, "s4"), 5, "重建后 get s4 应为 5")

-- ⑥ 原子写：成功写入后不应残留 .tmp。
for name in lfs.dir(dir) do
    if name:sub(-4) == ".tmp" then fail("原子写残留临时文件：" .. name) end
end
eq(exists(RI.path(dir)), true, "话号文件应存在")

io.write("OK\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_cri_XXXX)
out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_CRI_DIR="$TMPDIR_TEST" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
rm -rf "$TMPDIR_TEST"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "本地话号文件单测失败：$(echo "$out" | tail -8)"
fi
log "  读写往返 / 非法拒绝 / 坏文件兜底 / 原子写 PASS"

case_finish
