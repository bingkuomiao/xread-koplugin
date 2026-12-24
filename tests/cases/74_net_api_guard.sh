#!/bin/bash
# TC-74 网络入口收敛（0.6.212 / A4）
# 断言：只有 xread/net/api.lua 允许触达 xread/http_client；业务模块统一走 Net。
# 同时用 mock http_client 验证 Net.get/Net.post 的返回值契约与动态替换能力。
CASE_ID="74_net_api_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-74 网络入口收敛"

[ -f "$(xread_src net/api)" ] || fail "缺少 net/api"

python3 - "$PLUGIN_SRC" <<'PY'
import sys, re
from pathlib import Path
root = Path(sys.argv[1])
bad = []
for p in root.rglob("*.lua"):
    rel = __import__("xread_contract").normalize_key(p.relative_to(root).as_posix())
    if rel in ("net/http_client", "net/api"):
        continue
    text = p.read_text(encoding="utf-8")
    if re.search(r'require\(["\']xread[/.]http_client["\']\)', text):
        bad.append(f"{rel}: 直接 require http_client")
    if "HttpClient.request" in text:
        bad.append(f"{rel}: 直接调 HttpClient.request")
# socket.http 只允许在 http_client 里出现（net/api 通过它转发）
for p in root.rglob("*.lua"):
    rel = __import__("xread_contract").normalize_key(p.relative_to(root).as_posix())
    if rel == "net/http_client":
        continue
    for line in p.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if s.startswith("--"):
            continue
        if 'require("socket.http")' in s:
            bad.append(f"{rel}: 直接 require socket.http")
if bad:
    print("FAIL: " + "; ".join(bad))
    sys.exit(1)
print("net_api_guard=1")
PY
[ "$?" -eq 0 ] || fail "网络入口仍有旁路"

cd "$KOREADER_DIR/lib/koreader" || fail "无法进入 KOReader 目录"
./luajit - "$PLUGIN_SRC" <<'LUA'
local root = arg[1]
package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. "/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local calls = {}
package.loaded["xread.net.http_client"] = {
    request = function(req, timeout)
        calls[#calls + 1] = { method = req.method or "GET", url = req.url, timeout = timeout }
        if req.sink then req.sink("BODY") end
        return true, 200, {}, nil
    end,
}
local Net = require("xread.net.api")
local ok, code, body = Net.get("http://example.test/a", { timeout = 3 })
assert(ok == true and code == 200 and body == "BODY", "Net.get 契约失败")
assert(calls[1].method == "GET" and calls[1].timeout == 3, "Net.get 方法/超时未透传")

local ok2, code2, body2 = Net.post("http://example.test/b", "{}", { timeout = 5 })
assert(ok2 == true and code2 == 200 and body2 == "BODY", "Net.post 契约失败")
assert(calls[2].method == "POST" and calls[2].timeout == 5, "Net.post 方法/超时未透传")

package.loaded["xread.net.http_client"] = {
    request = function() return false, nil, nil, "socket timeout" end,
}
local ok3, _, _, err = Net.get("http://example.test/c")
assert(ok3 == false and tostring(err):find("socket timeout", 1, true), "Net.get 错误未透传")
print("net_api_behavior=1")
LUA
[ "$?" -eq 0 ] || fail "Net API 行为契约失败"

case_finish
