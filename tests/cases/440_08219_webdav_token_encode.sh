#!/bin/bash
# TC-440 0.8.219 审查修复：更新/壁纸 WebDAV 请求 URL 的 accessToken 查询参数编码
# 背景：menus/updater.lua 与 menus/wallpaper_sync.lua 直接把 accessToken 拼进 query，
# 当 token 含 + / = & # 等字符时后端解析会变空格或截断，导致更新列表/下载与壁纸同步 401。
CASE_ID="440_08219_webdav_token_encode"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-440 WebDAV accessToken 查询参数编码"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
up = C.resolve_path("menus/updater", plugin)
wp = C.resolve_path("menus/wallpaper_sync", plugin)
up_txt = C.read_text("menus/updater", plugin)
wp_txt = C.read_text("menus/wallpaper_sync", plugin)

assert "local function encode_token(s)" in up_txt, "updater 缺少 token 编码函数"
assert "string.format(\"%%%02X\", string.byte(c))" in up_txt, "updater 未按字节百分号编码"
assert "encode_token(token)" in up_txt, "updater 未调用 token 编码"
assert "tostring(token)" not in up_txt, "updater 仍直接拼接裸 token"
assert '"&accessToken=" .. encode_token(token)' in up_txt, "updater 文件下载 URL 未编码 token"
assert '/reader3/getWebdavFileList?path=/plugin&accessToken=' in up_txt and "encode_token(token)" in up_txt, "updater 列表 URL 未编码 token"

assert "local function enc_token(s)" in wp_txt, "wallpaper_sync 缺少 token 编码函数"
assert "enc_token(token)" in wp_txt, "wallpaper_sync 未调用 token 编码"
assert "tostring(token)" not in wp_txt, "wallpaper_sync 仍直接拼接裸 token"
assert '/reader3/getWebdavFileList?path=/wallpaper&accessToken=' in wp_txt and "enc_token(token)" in wp_txt, "壁纸列表 URL 未编码 token"
assert '"&accessToken=" .. enc_token(token)' in wp_txt, "壁纸下载 URL 未编码 token"

lj = "/opt/koreader/lib/koreader/luajit"
for path in (up, wp):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % path], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {path}: {p.stderr}"
print("webdav_token_encode_static=PASS")
PY
[ "$?" -eq 0 ] || fail "WebDAV token 编码静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path
package.loaded["logger"] = { info = function() end, warn = function() end, dbg = function() end, err = function() end }
package.loaded["device"] = {}
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/MD5"] = {}
package.loaded["libs/libkoreader-lfs"] = {}
package.loaded["xread.core.json"] = {}
package.loaded["xread.core.paths"] = { wallpaperDir = function() return "/tmp" end }
package.loaded["xread.core.util"] = { sanitizeJson = function() end }
package.loaded["xread.core.err"] = {
    scope = function() return { safe = function(fn, ...) return fn(...) end, text = function() return "" end } end,
    probe = function(_, _, fn, ...) return true, fn(...) end,
}
package.loaded["xread.menus.updater_package"] = { setup = function() end }

local Updater = require("xread.menus.updater")
local Wallpaper = require("xread.menus.wallpaper_sync")

local token = "tok+en/=&x#y"
local enc = "tok%2Ben%2F%3D%26x%23y"
local base = "http://192.168.31.51:7777"

local up = Updater:new{
    client = { address = base, accessToken = token },
    net = {},
}
local file_url = up:fetchUrl("pkg 1.zip", 123)
assert(file_url == base .. "/reader3/getWebdavFile?path=/plugin/pkg%201.zip&accessToken=" .. enc .. "&v=123",
    "updater fetchUrl token 未正确编码或路径被破坏: " .. tostring(file_url))
local list_url = up:fetchListUrl(456)
assert(list_url == base .. "/reader3/getWebdavFileList?path=/plugin&accessToken=" .. enc .. "&v=456",
    "updater fetchListUrl token 未正确编码: " .. tostring(list_url))

local wp = Wallpaper:new{ client = { address = base, accessToken = token }, net = {} }
local wp_list = wp:listUrl(123)
assert(wp_list == base .. "/reader3/getWebdavFileList?path=/wallpaper&accessToken=" .. enc .. "&v=123",
    "wallpaper listUrl token 未正确编码: " .. tostring(wp_list))
local wp_file = wp:fileUrl("a b.png", 789)
assert(wp_file == base .. "/reader3/getWebdavFile?path=/wallpaper/a%20b.png&accessToken=" .. enc .. "&v=789",
    "wallpaper fileUrl token 未正确编码或文件名被破坏: " .. tostring(wp_file))

-- 普通字母数字 token 保持原样，空 token 不得拼出 "nil"
local plain = Updater:new{ client = { address = base, accessToken = "abc123" }, net = {} }
assert(plain:fetchListUrl(1):find("accessToken=abc123&v=1", 1, true), "普通 token 不应被改写")
local empty = Wallpaper:new{ client = { address = base }, net = {} }
assert(empty:listUrl(2):find("accessToken=&v=2", 1, true), "空 token 应输出空值而非 nil")

print("webdav_token_encode_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "WebDAV token 编码运行态用例未通过"

case_finish
