#!/bin/bash
# TC-404 0.8.184 审查修复第三十轮：地址拆分支持方括号 IPv6，保存/回显不再把合法 IPv6 地址误判为空。
CASE_ID="404_08184_review_fixes_round30"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-404 审查修复第三十轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
sv = C.read_text("menus/server", plugin)
assert "local raw = tostring(hostport or \"\")" in sv, "地址拆分缺少 IPv6 原文变量"
assert 'raw:match("^(%[[^%]]+%]):(%d+)$")' in sv, "未解析带端口的方括号 IPv6"
assert 'raw:match("^(%[[^%]]+%])$")' in sv, "未解析无端口的方括号 IPv6"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("menus/server", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 menus/server: {p.stderr}"
print("review_fixes_round30_static=PASS")
PY
[ "$?" -eq 0 ] || fail "第三十轮审查修复静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path
package.loaded["ui/uimanager"] = {}
package.loaded["ui/widget/menu"] = {}
package.loaded["device"] = { screen = {} }
package.loaded["util"] = {}
package.loaded["logger"] = { info = function() end, warn = function() end, dbg = function() end, err = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template = function(s, ...)
    local args = { ... }
    return (tostring(s):gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
end }
package.loaded["xread.panels.message_box"] = {}
package.loaded["xread.uikit.repaint"] = {}
package.loaded["xread.core.err"] = {
    scope = function()
        return {
            safe = function(fn, ...)
                local r = { pcall(fn, ...) }
                if r[1] then return true, unpack(r, 2, #r) end
                return false, r[2]
            end,
            probe = function(fn, ...) return pcall(fn, ...) end,
        }
    end,
}

local Server = require("xread.menus.server")
local h, p, path = Server.split_address("http://[2001:db8::1]:7777/api/#/ignored")
assert(h == "[2001:db8::1]", "带端口 IPv6 host 错误: " .. tostring(h))
assert(p == "7777", "带端口 IPv6 port 错误: " .. tostring(p))
assert(path == "api", "带端口 IPv6 path 错误: " .. tostring(path))
h, p, path = Server.split_address("https://[::1]/reader")
assert(h == "[::1]", "无端口 IPv6 host 错误: " .. tostring(h))
assert(p == "", "无端口 IPv6 port 错误: " .. tostring(p))
assert(path == "reader", "无端口 IPv6 path 错误: " .. tostring(path))
h, p, path = Server.split_address("http://127.0.0.1:8080/")
assert(h == "127.0.0.1" and p == "8080" and path == "", "IPv4 地址回归失败")

local settings = { address = "https://example.com:8443/old", username = "u", password = "p" }
local saved, synced, shown_error
local SHARED = { services = {
    settings_log = {
        getSetting = function(_, key, default) return settings[key] or default end,
        saveSetting = function(_, key, value) settings[key] = value; if key == "address" then saved = value end end,
    },
    feedback = { showInfo = function(_, o) shown_error = o and o.msg end },
    backend = { _syncCredentials = function() synced = true end },
} }
local M = Server.setup({
    XRead = {},
    readable_error = tostring,
    display_address = function(s) return s end,
    SHARED = SHARED,
    PAGE_MODES = {},
})
local self = { client = { address = settings.address }, _settings_draft = { address = settings.address } }
assert(SHARED.services.server.applyServerAddress(self, "[2001:db8::1]", "7777") == true,
    "IPv6 地址保存被拒绝: " .. tostring(shown_error))
assert(saved == "https://[2001:db8::1]:7777", "IPv6 保存结果错误: " .. tostring(saved))
assert(self._settings_draft.address == saved, "地址草稿未同步")
assert(synced == true, "地址变更未触发凭证同步")
local host, port = SHARED.services.server.serverAddressParts({})
assert(host == "[2001:db8::1]" and port == "7777", "IPv6 回显拆分错误: " .. tostring(host) .. ":" .. tostring(port))

synced = false
assert(SHARED.services.server.applyServerAddress({ client = { address = saved } }, "http://[2001:db8::1]:7777/api", "9999") == true,
    "完整 IPv6 URL 保存被拒绝: " .. tostring(shown_error))
assert(saved == "http://[2001:db8::1]:7777/api", "完整 IPv6 URL 保存结果错误: " .. tostring(saved))
host, port = SHARED.services.server.serverAddressParts({})
assert(host == "[2001:db8::1]/api" and port == "7777", "带路径 IPv6 回显错误: " .. tostring(host) .. ":" .. tostring(port))
print("review_fixes_round30_ipv6=PASS")
LUA
[ "$?" -eq 0 ] || fail "第三十轮 IPv6 地址解析运行态用例未通过"

case_finish
