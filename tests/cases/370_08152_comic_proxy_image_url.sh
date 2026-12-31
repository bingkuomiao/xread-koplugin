#!/bin/bash
# TC-370 0.8.152 漫画封面/内页代理图片相对 URL 与登录鉴权
# 真机根因：后端 getBookContent 返回 <img src="/reader3/bookSourceProxy?..."> 相对地址；
#   downloadImage 直接把相对地址交给 socket.http，未拼接 client.address，也未带
#   accessToken/Authorization/X-Secure-Key/X-User-NS，导致每页瞬间“网络错误”，
#   两次重试后弹出“漫画后台任务超时或不可用”。
# 契约：后端相对/同源图片地址必须补齐后端基址并带鉴权；外部绝对图片不得泄漏鉴权。
CASE_ID="370_08152_comic_proxy_image_url"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-370 0.8.152 漫画代理图片相对 URL 与登录鉴权"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
na = C.read_text("net/api", plugin)
for needle, msg in [
    ("local function resolve_image_url(client, url)", "缺少图片相对 URL 解析"),
    ("local function auth_image_request(client, headers, url)", "缺少后端图片请求鉴权注入"),
    ("local target, backend = resolve_image_url(client, url)", "downloadImage 未接入 URL 解析"),
    ("headers, url = auth_image_request(client, headers, url)", "downloadImage 未按同源后端注入鉴权"),
]:
    assert needle in na, msg
print("08152_comic_proxy_image_url_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.152 漫画代理图片静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_370_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath

local captured
local IMG = "\255\216\255" .. string.rep("x", 240)
package.loaded["xread.net.http_client"] = {
    request = function(req, timeout)
        captured = { req = req, timeout = timeout }
        req.sink(IMG)
        req.sink(nil)
        return true, 200, {}, nil
    end,
}
local Api = require("xread.net.api")
local helpers = Api.setupClientHelpers({
    Safe = { probe = function(fn, ...) local ok, v = pcall(fn, ...); return ok, v end },
    json = { decode = function() return nil end },
})
local client = {
    address = "http://192.168.31.51:7777/",
    accessToken = "tok+en/==",
    secureKey = "sk-1",
    userNS = "ns-1",
}
local rel = "/reader3/bookSourceProxy?bookSourceUrl=https%3A%2F%2Fcomic.mkzcdn.com&url=https%3A%2F%2Foss.mkzcdn.com%2Fpage.jpg"
local data, err = helpers.downloadImage(client, rel, nil, "https://comic.mkzcdn.com", 10)
assert(type(data) == "string" and #data == #IMG, "相对代理图片下载失败: " .. tostring(err))
assert(captured.req.url == "http://192.168.31.51:7777/reader3/bookSourceProxy?bookSourceUrl=https%3A%2F%2Fcomic.mkzcdn.com&url=https%3A%2F%2Foss.mkzcdn.com%2Fpage.jpg&accessToken=tok%2Ben%2F%3D%3D",
    "相对路径未拼到后端地址或 token 编码错误: " .. tostring(captured.req.url))
assert(captured.req.headers["Authorization"] == "tok+en/==", "Authorization 头缺失")
assert(captured.req.headers["X-Secure-Key"] == "sk-1", "X-Secure-Key 头缺失")
assert(captured.req.headers["X-User-NS"] == "ns-1", "X-User-NS 头缺失")
assert(captured.req.headers["Referer"] == "https://comic.mkzcdn.com", "Referer 丢失")
assert(captured.timeout == 10, "下载超时未传入")

local data2, err2 = helpers.downloadImage(client, "http://192.168.31.51:7777/reader3/bookSourceProxy?url=x", nil, nil, 10)
assert(type(data2) == "string", "后端绝对地址下载失败: " .. tostring(err2))
assert(captured.req.url:find("accessToken=tok%2Ben%2F%3D%3D", 1, true), "后端绝对地址未带 token")
assert(captured.req.headers["Authorization"] == "tok+en/==", "后端绝对地址未带 Authorization")

local data3, err3 = helpers.downloadImage(client, "https://oss.mkzcdn.com/comic/page.jpg", nil, nil, 10)
assert(type(data3) == "string", "外部绝对图片下载失败: " .. tostring(err3))
assert(captured.req.url == "https://oss.mkzcdn.com/comic/page.jpg", "外部图片 URL 被篡改")
assert(captured.req.headers["Authorization"] == nil, "外部图片泄漏 Authorization")
assert(captured.req.headers["X-Secure-Key"] == nil, "外部图片泄漏 X-Secure-Key")
assert(captured.req.headers["X-User-NS"] == nil, "外部图片泄漏 X-User-NS")
assert(not captured.req.url:find("accessToken=", 1, true), "外部图片 URL 泄漏 accessToken")

local urls = helpers.extractImageUrls('<img src="/reader3/bookSourceProxy?bookSourceUrl=https%3A%2F%2Fcomic.mkzcdn.com&amp;url=https%3A%2F%2Foss.mkzcdn.com%2Fpage.jpg">')
assert(#urls == 1 and urls[1]:find("^/reader3/bookSourceProxy"), "相对图片地址提取契约变化")
io.write("TC370 UNIT PASS\n")
LUA

KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/370_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/370_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-370 漫画代理图片下载单测未通过（见 370_unit.log）"
grep -q "TC370 UNIT PASS" "$RUN_DIR/370_unit.log" || fail "TC-370 单测未输出 TC370 UNIT PASS"

case_finish
