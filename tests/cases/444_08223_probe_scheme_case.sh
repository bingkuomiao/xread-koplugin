#!/bin/bash
# TC-444 0.8.223 BackendProbe.parse scheme 大小写无关默认端口修复
# 背景：net/backend_probe.lua 的 Probe.parse 取默认端口时直接比较 scheme == "https"，
# 而解析正则允许任意大小写 scheme（HTTPS://、Https://）。按 RFC 3986 scheme 大小写无关，
# 大写或混合大小写 HTTPS 地址会被误按 80 端口探测，导致后端探活失败。
# 断言：scheme 归一化为小写；HTTPS/Https 默认 443，HTTP 默认 80；显式端口、路径、
# IPv6、无 scheme 与空地址行为保持不变；语法检查通过。
CASE_ID="444_08223_probe_scheme_case"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-444 0.8.223 Probe.parse scheme 大小写无关端口"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
bp = C.read_text("net/backend_probe", plugin)
assert "if scheme then scheme = scheme:lower() end" in bp, "Probe.parse 未归一化 scheme 大小写"
assert 'local default_port = (scheme == "https") and 443 or 80' in bp, "默认端口仍依赖未归一化 scheme"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("net/backend_probe", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 net/backend_probe: {p.stderr}"
print("probe_scheme_case_static=PASS")
PY
[ "$?" -eq 0 ] || fail "Probe.parse scheme 大小写静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["ui/uimanager"] = {}
package.loaded["xread.core.subproc"] = {}
package.loaded["xread.core.err"] = { scope = function() return {} end }
local Probe = require("xread.net.backend_probe")
local cases = {
    { "HTTPS://example.com", "example.com", 443 },
    { "Https://example.com", "example.com", 443 },
    { "HTTPS://example.com:8443/path?q=1", "example.com", 8443 },
    { "HTTP://example.com", "example.com", 80 },
    { "https://example.com/", "example.com", 443 },
    { "http://1.2.3.4:7777", "1.2.3.4", 7777 },
    { "  https://example.com  ", "example.com", 443 },
    { "HTTPS://[2001:db8::1]", "2001:db8::1", 443 },
    { "HTTPS://[2001:db8::1]:9443/x", "2001:db8::1", 9443 },
    { "example.com", "example.com", 80 },
    { "", nil, 80 },
}
for _, c in ipairs(cases) do
    local host, port = Probe.parse(c[1])
    if host ~= c[2] or port ~= c[3] then
        io.write(string.format("FAIL: parse(%q)=%s,%s want %s,%s\n",
            c[1], tostring(host), tostring(port), tostring(c[2]), tostring(c[3])))
        os.exit(1)
    end
end
print("probe_scheme_case_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "Probe.parse scheme 大小写运行态用例未通过"

case_finish
