#!/bin/bash
# TC-195 漫画布局缓存（0.7.27）
# 同一 CBZ 重复构建布局时不重复解析 zip；文件 inode/mtime/size 变化自动失效；
# 返回副本，调用方修改不污染缓存；clearCache 后重新扫描；缺失文件返回 nil。
CASE_ID="195_comic_layout_cache"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-195 漫画布局缓存"

TMPLUA=$(mktemp /tmp/xread_clcache_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }

local opens = 0
local function entries_for(path)
    if path:find("single", 1, true) then
        return { "0003_0001.jpg", "0003_0002.jpg", "0005_0001.jpg" }
    end
    return { "0001_0001.jpg" }
end
package.loaded["ffi/archiver"] = {
    Reader = { new = function()
        return {
            open = function(self, path)
                local f = io.open(path, "rb")
                if not f then return false end
                f:close()
                opens = opens + 1; self.path = path; return true
            end,
            iterate = function(self)
                local list = entries_for(self.path)
                local i = 0
                return function()
                    i = i + 1
                    if not list[i] then return nil end
                    return { mode = "file", path = list[i] }
                end
            end,
            close = function() end,
        }
    end },
}

local Layout = require("xread.reader.comic_layout")
local lfs = require("libs/libkoreader-lfs")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

local dir = os.getenv("XREAD_CLCACHE_DIR")
lfs.mkdir(dir)
local path = dir .. "/single.cbz"
local function write_file(n)
    local f = io.open(path, "wb")
    f:write(string.rep("x", n))
    f:close()
end

write_file(10)
local a = Layout.build(path)
eq(opens, 1, "首次构建应扫描一次 zip")
eq(type(a), "table", "应返回布局")
eq(#a, 2, "应识别出两话")
eq(a[1].chapter, 3, "第一话章号应为 3")
eq(a[1].pages, 2, "第一话应有 2 页")
eq(a[2].chapter, 5, "第二话章号应为 5")
eq(a[2].start_page, 3, "第二话起始页应为 3")

local b = Layout.build(path)
eq(opens, 1, "未修改文件第二次构建应命中缓存")
eq(b[1].pages, 2, "缓存结果应一致")
b[1].pages = 99
local c = Layout.build(path)
eq(c[1].pages, 2, "缓存应返回副本，不能被调用方修改污染")

write_file(20)
lfs.touch(path, os.time() + 5)
local d = Layout.build(path)
eq(opens, 2, "文件大小/mtime 变化后缓存应失效并重新扫描")
eq(d[1].pages, 2, "重新扫描结果应正确")

Layout.clearCache()
Layout.build(path)
eq(opens, 3, "clearCache 后应重新扫描")
eq(Layout.build(dir .. "/none.cbz"), nil, "缺失文件应返回 nil")
io.write("OK\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_clcache_XXXX)
out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_CLCACHE_DIR="$TMPDIR_TEST" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
rm -rf "$TMPDIR_TEST"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "漫画布局缓存单测失败：$(echo "$out" | tail -8)"
fi
log "  缓存命中 / 损坏自动失效 / 返回副本 / 清缓存重建 PASS"

case_finish