#!/bin/bash
# TC-403 0.8.183 审查修复第二十九轮：401 自动重登成功后刷新请求 URL 中的 accessToken 查询参数，
# 避免重试请求仍携带旧 token 导致自动重登后依旧鉴权失败。
CASE_ID="403_08183_review_fixes_round29"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-403 审查修复第二十九轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
ch = C.read_text("net/client_http", plugin)
assert "local function replace_access_token(url, token)" in ch, "缺少 URL accessToken 刷新函数"
assert '"([?&]accessToken=)[^&#]*"' in ch, "URL token 匹配模式不正确"
assert "return prefix .. urlencode(token)" in ch, "URL token 刷新未重新编码 token"
retry = ch[ch.index("if self:_reauthorize() then"):ch.index("return ok, code, data, raw, headers")]
assert "url = replace_access_token(url, self.accessToken)" in retry, "重登成功后重试前未刷新 URL token"
assert retry.index("replace_access_token") < retry.index("once(timeout)"), "URL token 刷新时机晚于重试请求"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("net/client_http", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 net/client_http: {p.stderr}"
print("review_fixes_round29_static=PASS")
PY
[ "$?" -eq 0 ] || fail "第二十九轮审查修复静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path
package.loaded["logger"] = { info = function() end, warn = function() end, dbg = function() end, err = function() end }
package.loaded["ltn12"] = { source = { string = function(s) return s end } }

local requests = {}
local get_count = 0
local Net = {
    request = function(req, timeout)
        requests[#requests + 1] = {
            url = req.url, method = req.method or "GET", headers = req.headers, timeout = timeout,
        }
        if req.url:find("/reader3/login", 1, true) then
            req.sink('{"case":"login"}')
            return true, 200, {}, nil
        end
        get_count = get_count + 1
        if get_count == 1 then
            req.sink('{"case":"expired"}')
            return true, 401, {}, nil
        end
        req.sink('{"case":"shelf"}')
        return true, 200, {}, nil
    end,
}
local json = {
    encode = function() return "{}" end,
    decode = function(body)
        if body == '{"case":"login"}' then
            return { isSuccess = true, data = { accessToken = "new token+/=", secureKey = "sk-new", userNS = "ns-new" } }
        end
        if body == '{"case":"shelf"}' then
            return { isSuccess = true, data = { books = {} } }
        end
        if body == '{"case":"expired"}' then
            return { isSuccess = false, errorMsg = "token expired" }
        end
        error("unexpected body: " .. tostring(body))
    end,
}
local Safe = {
    safe = function(fn, ...)
        local ok, err = pcall(fn, ...)
        return ok, err
    end,
    probe = function(fn, ...)
        local r = { pcall(fn, ...) }
        if r[1] then return true, r[2] end
        return false, r[2]
    end,
}
local deps = {
    Safe = Safe,
    Perf = { begin = function() end, finish = function() end },
    XUtil = { sanitizeJson = function(v) return v end },
    json = json,
    Net = Net,
}
local Mod = require("xread.net.client_http").setup(deps)
local persisted
local self = setmetatable({
    address = "http://example.test",
    username = "user", password = "pw",
    accessToken = "old+token", secureKey = "sk-old", userNS = "ns-old",
    DEFAULT_TIMEOUT = 8,
    auth_sink = function(s) persisted = s.accessToken end,
    clean_url = function(u) return u end,
}, { __index = Mod.methods })

local url = self:apiUrl("bookshelf", { page = 1 })
assert(url:find("accessToken=old%2Btoken", 1, true), "初始 URL 未携带旧 token")
local ok, code, data = self:_request("GET", url, nil, { timeout = 3 })
assert(ok == true and code == 200 and data and data.isSuccess == true, "重登后重试请求未成功")
assert(#requests == 3, "请求次数异常: " .. tostring(#requests))
assert(requests[1].method == "GET" and requests[1].url == url, "首请求异常")
assert(requests[1].headers.Authorization == "old+token", "首请求未带旧 token 头")
assert(requests[2].method == "POST" and requests[2].url:find("/reader3/login", 1, true), "未触发重登 POST")
local retry_url = requests[3].url
assert(requests[3].method == "GET" and requests[3].timeout == 3, "重试请求方法/超时异常")
assert(retry_url:find("accessToken=new%20token%2B%2F%3D", 1, true), "重试 URL 未刷新为新 token: " .. tostring(retry_url))
assert(retry_url:find("&page=1", 1, true), "重试 URL 丢失原查询参数: " .. tostring(retry_url))
assert(not retry_url:find("old%2Btoken", 1, true), "重试 URL 仍携带旧 token: " .. tostring(retry_url))
assert(requests[3].headers.Authorization == "new token+/=", "重试请求头未更新 Authorization")
assert(requests[3].headers["X-Secure-Key"] == "sk-new", "重试请求头未更新 Secure-Key")
assert(requests[3].headers["X-User-NS"] == "ns-new", "重试请求头未更新 User-NS")
assert(persisted == "new token+/=", "重登后未持久化新 token")
print("review_fixes_round29_reauth_url=PASS")
LUA
[ "$?" -eq 0 ] || fail "第二十九轮重登 URL token 刷新运行态用例未通过"

case_finish
