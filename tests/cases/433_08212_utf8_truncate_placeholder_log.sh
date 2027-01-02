#!/bin/bash
# TC-433 0.8.212 占位判定与 HTTP 诊断日志 UTF-8 安全截断
# 缺陷：
# 1) core/util.is_comic_placeholder 对超过 60000 字节的正文直接用 text:sub(1, 60000)
#    裸字节截断，边界落在「[图 N]」标记中间时少计一个占位标记，同时可能把多字节字符切开；
#    两个图片占位且大段空白的漫画正文会被误判为非占位。
# 2) net/client_http._rawGet 在 200 非 JSON 诊断日志里用 tostring(body):sub(1, 60)
#    裸字节截断中文响应正文，日志 head 可能输出非法 UTF-8。
# 契约：core/util 导出 utf8_prefix 供复用；is_comic_placeholder 截断优先延伸到 60000 后
#    64 字节内的换行，否则按 UTF-8 字符边界截断；client_http 日志走 XUtil.utf8_prefix。
CASE_ID="433_08212_utf8_truncate_placeholder_log"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-433 占位判定与 HTTP 诊断日志 UTF-8 截断"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
util = C.read_text("core/util", plugin)
http = C.read_text("net/client_http", plugin)
assert "M.utf8_prefix = utf8_prefix" in util, "core/util 未导出 utf8_prefix"
assert "text:sub(1, 60000)" not in util, "is_comic_placeholder 仍按裸字节截断"
assert 's:find("\\n", 60000, true)' in util, "is_comic_placeholder 截断未尝试延伸到完整换行"
assert "utf8_prefix(s, 60000)" in util, "is_comic_placeholder 未回退 UTF-8 安全截断"
assert 'tostring(body):sub(1, 60)' not in http, "client_http 日志仍按裸字节截断响应正文"
assert "XUtil.utf8_prefix(tostring(body), 60)" in http, "client_http 日志未复用 XUtil.utf8_prefix"
for key in ("core/util", "net/client_http"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {key}: {p.stderr}"
print("truncate_static=PASS")
PY
[ "$?" -eq 0 ] || fail "UTF-8 截断静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_utf8_truncate_433_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local logged = {}
package.loaded["logger"] = {
    warn = function(msg) logged[#logged + 1] = tostring(msg) end,
    info = function() end, err = function() end, dbg = function() end,
}
package.loaded["gettext"] = function(s) return s end
local function valid_utf8(s)
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len
        if b < 0x80 then len = 1
        elseif b >= 0xC2 and b <= 0xDF then len = 2
        elseif b >= 0xE0 and b <= 0xEF then len = 3
        elseif b >= 0xF0 and b <= 0xF4 then len = 4
        else return false end
        if i + len - 1 > n then return false end
        for j = i + 1, i + len - 1 do
            local c = s:byte(j)
            if c < 0x80 or c > 0xBF then return false end
        end
        i = i + len
    end
    return true
end
local U = require("xread.core.util")
assert(type(U.utf8_prefix) == "function", "core/util 未导出 utf8_prefix")
-- utf8_prefix：ASCII 边界与中文/四字节字符边界
assert(U.utf8_prefix("abcdef", 3) == "abc", "ASCII 前缀截断")
local mixed = "a" .. string.rep("错", 30)
local cut = U.utf8_prefix(mixed, 60)
assert(valid_utf8(cut) and cut == "a" .. string.rep("错", 19), "中文前缀截断应退到完整字符")
local emoji = "a" .. string.rep("😀", 20)
local ecut = U.utf8_prefix(emoji, 60)
assert(valid_utf8(ecut), "四字节字符前缀截断破坏 UTF-8 边界")
-- 旧缺陷复现：第二个 [图 2] 标记跨越 60000 字节边界，旧 sub(1,60000) 少计一个标记
local boundary = "[图 1]\n" .. string.rep(" ", 59991) .. "[图 2]\n"
assert(#boundary > 60000, "边界用例长度应超过 60000")
local prefix = boundary:sub(1, 60000)
local old_n = 0
prefix:gsub("%[图%s*%d+%]", function() old_n = old_n + 1 end)
assert(old_n == 1, "旧截断行为应只看到 1 个完整占位（用于确认边界位置）")
assert(U.is_comic_placeholder(boundary) == true, "跨边界占位标记应完整计数并判为漫画占位")
-- 回归：普通长正文/插图长小说不误判；空值安全
assert(U.is_comic_placeholder("[图 1]\n[图 2]\n" .. string.rep("正文", 1000)) == false,
    "带长正文的图文章节不应判为漫画占位")
assert(U.is_comic_placeholder(string.rep("书", 30000)) == false, "无换行长中文正文不应判为漫画占位")
assert(U.is_comic_placeholder("") == false and U.is_comic_placeholder(nil) == false, "空值应返回 false")
-- HTTP 200 非 JSON 诊断日志：中文响应头不能按字节切出非法 UTF-8
local safe = {
    safe = function(fn, ...) local ok, r = pcall(fn, ...); if ok then return true, r end; return false, r end,
    probe = function(fn, ...) local ok, r = pcall(fn, ...); return ok, r end,
}
local body = "a" .. string.rep("错", 30)
local Http = require("xread.net.client_http").setup{
    Safe = safe,
    Perf = { begin = function() end, finish = function() end },
    XUtil = U,
    json = { decode = function() error("bad json") end },
    Net = { request = function(req) req.sink(body); return true, 200, {}, "" end },
}
local ok, code, data, raw = Http.methods._rawGet(
    { _authHeaders = function() return {} end }, "http://127.0.0.1/test", 1, nil)
assert(ok == true and code == 200 and data == nil and raw == body, "_rawGet 基础行为回归")
local line = logged[#logged]
assert(line and line:find("200 非 JSON 正文", 1, true), "未输出 200 非 JSON 诊断日志")
assert(valid_utf8(line), "诊断日志 head 仍含非法 UTF-8 字节")
assert(line:find("a" .. string.rep("错", 19) .. " dec_err=", 1, true), "诊断日志 head 未按 60 字节完整字符截断")
io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && PLUGIN_SRC="$PLUGIN_SRC" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "UTF-8 截断运行校验失败：$(echo "$out" | tail -4)"
fi
log "  占位判定跨边界标记 + HTTP 诊断日志 UTF-8 截断 PASS"

case_finish