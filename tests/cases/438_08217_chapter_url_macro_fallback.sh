#!/bin/bash
# TC-438 0.8.217 章节 URL @get 宏兼容 chapterUrl 字段回归
# 背景：expand_chapter_vars 只展开 ch.url，XUtil.chapterUrl 却兼容 chapterUrl 回退，
# 后端仅返回 chapterUrl 或同时返回两字段时，chapterUrl 中的 @get 宏不会被展开。
CASE_ID="438_08217_chapter_url_macro_fallback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-438 章节 URL @get 宏兼容 chapterUrl 字段"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
client = plugin / "xread/net/client.lua"
text = client.read_text(encoding="utf-8")
assert "local function expand_chapter_vars(list, book)" in text, "缺少 expand_chapter_vars"
assert 'for _, key in ipairs({ "url", "chapterUrl" })' in text, "章节宏展开未同时覆盖 url 与 chapterUrl 字段"
assert 'ch[key] = u:gsub("@get:{(.-)}"' in text, "章节宏展开未写回当前字段"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % client], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 net/client.lua: {p.stderr}"
print("chapter_url_fallback_static=PASS")
PY
[ "$?" -eq 0 ] || fail "章节 URL 宏回退字段静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["xread.core.err"] = { scope = function() return {
    safe = function(fn, ...)
        local r = { pcall(fn, ...) }
        if r[1] then return true, r[2] end
        return false, r[2]
    end,
    probe = function(fn, ...) local r = { pcall(fn, ...) }; return r[1], r[2] end,
    next_tick = function() end,
} end }
package.loaded["xread.net.api"] = {
    request = function() end,
    setupClientHelpers = function() return {
        htmlToText = function(x) return x end,
        downloadImage = function() end,
        cacheBookSSE = function() end,
        parseSSEChunk = function() end,
    } end,
}
package.loaded["xread.core.util"] = {
    chapterUrl = function(c)
        if type(c) ~= "table" then return nil end
        local u = c.url
        if type(u) ~= "string" or u == "" then u = c.chapterUrl end
        return (type(u) == "string" and u ~= "") and u or nil
    end,
    nowMs = function() return 1 end,
    normTime = function(v) return v or 0 end,
}
package.loaded["xread.core.perf"] = { begin = function() end, finish = function() end }
package.loaded["xread.core.json"] = { reason = "builtin" }
package.loaded["xread.net.client_http"] = { setup = function() return {
    DEFAULT_TIMEOUT = 12, methods = {}, write_err = function() return "" end,
} end }

local Client = require("xread.net.client")
local c = Client:new("http://127.0.0.1:7777")
c.apiUrl = function(self, path, params) return "http://127.0.0.1:7777/reader3/" .. tostring(path) end
local called_url = nil
c.httpGet = function(self, url, opts)
    called_url = url
    return { isSuccess = true, data = {
        { url = "https://a.test/get?id=@get:{id}&site=@get:{site}" },
        { chapterUrl = "https://b.test/get?token=@get:{token}&id=@get:{ID}" },
        { url = "https://c.test/get?x=@get:{missing}" },
        { url = "literal-url", chapterUrl = "https://d.test/get?token=@get:{TOKEN}" },
        { chapterUrl = "https://e.test/@get:{missing}", extra = "keep" },
    } }
end
c.httpPost = function() error("unexpected httpPost fallback") end

local book = {
    bookUrl = "https://source.test/book?token=abc%2Fdef&site=Demo&id=42",
    origin = "https://source.test",
    tocUrl = "",
}
local list = assert(c:getChapterList(book, { timeout = 3 }))
assert(type(called_url) == "string" and called_url:find("getChapterList", 1, true), "未调用 httpGet 目录接口")
assert(list[1].url == "https://a.test/get?id=42&site=Demo", "url 字段 @get 宏未展开: " .. tostring(list[1].url))
assert(list[2].chapterUrl == "https://b.test/get?token=abc/def&id=42", "仅 chapterUrl 字段时宏未展开: " .. tostring(list[2].chapterUrl))
assert(list[3].url == "https://c.test/get?x=@get:{missing}", "未识别宏应原样保留")
assert(list[4].url == "literal-url", "无宏的 url 不应被改写")
assert(list[4].chapterUrl == "https://d.test/get?token=abc/def", "两字段并存时 chapterUrl 宏也应展开")
assert(list[5].chapterUrl == "https://e.test/@get:{missing}" and list[5].extra == "keep", "chapterUrl 缺失参数应保留且不破坏其他字段")
print("chapter_url_fallback_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "章节 URL 宏回退字段运行态用例未通过"

case_finish
