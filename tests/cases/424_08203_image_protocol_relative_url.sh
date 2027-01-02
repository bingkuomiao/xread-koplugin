#!/bin/bash
# TC-424 0.8.203 图片协议相对 URL 沿用后端协议
# 缺陷：resolve_image_url 对 //host/path 固定拼 https:，HTTP 后端（局域网/自建 reader3）
#   返回的封面或漫画图片若使用协议相对地址会被强制升级 HTTPS，导致 TLS 连接失败。
# 契约：协议相对地址按后端地址协议补全；同源后端继续注入鉴权，外部图片不泄漏鉴权。
CASE_ID="424_08203_image_protocol_relative_url"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-424 0.8.203 图片协议相对 URL 沿用后端协议"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
na = C.read_text("net/api", plugin)
for needle, msg in [
    ('local scheme = base:lower():sub(1, 7) == "http://" and "http:" or "https:"',
     "协议相对地址未按后端协议选择 scheme"),
    ("url = scheme .. url", "协议相对地址未补全协议"),
]:
    assert needle in na, msg
print("08203_image_protocol_relative_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.203 协议相对图片 URL 静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_424_XXXX.lua)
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
local function fetch(client, url)
    captured = nil
    local data, err = helpers.downloadImage(client, url, nil, nil, 10)
    assert(type(data) == "string" and #data == #IMG, "图片下载失败: " .. tostring(url) .. " / " .. tostring(err))
    assert(captured and captured.req, "未发起图片请求")
    return captured.req
end

local http_client = {
    address = "http://192.168.31.51:7777/",
    accessToken = "tok+en/==",
    secureKey = "sk-1",
    userNS = "ns-1",
}

-- 1. HTTP 后端 + 同源协议相对地址：沿用 http，且作为同源后端注入鉴权
local req = fetch(http_client, "//192.168.31.51:7777/reader3/bookSourceProxy?url=x")
assert(req.url == "http://192.168.31.51:7777/reader3/bookSourceProxy?url=x&accessToken=tok%2Ben%2F%3D%3D",
    "HTTP 后端同源协议相对图片地址错误: " .. tostring(req.url))
assert(req.headers["Authorization"] == "tok+en/==", "同源协议相对图片缺少 Authorization")
assert(req.headers["X-Secure-Key"] == "sk-1", "同源协议相对图片缺少 X-Secure-Key")
assert(req.headers["X-User-NS"] == "ns-1", "同源协议相对图片缺少 X-User-NS")

-- 2. HTTP 后端 + 外部协议相对地址：沿用 http，但不泄漏后端鉴权
req = fetch(http_client, "//cdn.example.com/cover.jpg")
assert(req.url == "http://cdn.example.com/cover.jpg", "HTTP 后端外部协议相对图片地址错误: " .. tostring(req.url))
assert(req.headers["Authorization"] == nil, "外部协议相对图片泄漏 Authorization")
assert(req.headers["X-Secure-Key"] == nil, "外部协议相对图片泄漏 X-Secure-Key")
assert(req.headers["X-User-NS"] == nil, "外部协议相对图片泄漏 X-User-NS")
assert(not req.url:find("accessToken=", 1, true), "外部协议相对图片泄漏 accessToken")

-- 3. HTTPS 后端：协议相对地址保持 https；同源同样注入鉴权
local https_client = {
    address = "https://reader.example.com/",
    accessToken = "tok",
}
req = fetch(https_client, "//cdn.example.com/page.jpg")
assert(req.url == "https://cdn.example.com/page.jpg", "HTTPS 后端外部协议相对图片地址错误: " .. tostring(req.url))
assert(req.headers["Authorization"] == nil, "HTTPS 外部协议相对图片泄漏 Authorization")
req = fetch(https_client, "//reader.example.com/api/image.jpg")
assert(req.url == "https://reader.example.com/api/image.jpg?accessToken=tok",
    "HTTPS 后端同源协议相对图片地址错误: " .. tostring(req.url))
assert(req.headers["Authorization"] == "tok", "HTTPS 同源协议相对图片缺少 Authorization")

-- 4. 无后端地址时保持默认 https
req = fetch({}, "//cdn.example.com/default.jpg")
assert(req.url == "https://cdn.example.com/default.jpg", "无后端时协议相对地址默认协议错误: " .. tostring(req.url))

-- 5. 既有相对路径回归：仍拼接 HTTP 后端基址并带鉴权
req = fetch(http_client, "/reader3/bookSourceProxy?url=x")
assert(req.url == "http://192.168.31.51:7777/reader3/bookSourceProxy?url=x&accessToken=tok%2Ben%2F%3D%3D",
    "HTTP 后端相对路径回归失败: " .. tostring(req.url))

io.write("TC424 UNIT PASS\n")
LUA

KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/424_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/424_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-424 协议相对图片 URL 单测未通过（见 424_unit.log）"
grep -q "TC424 UNIT PASS" "$RUN_DIR/424_unit.log" || fail "TC-424 单测未输出 TC424 UNIT PASS"

case_finish
