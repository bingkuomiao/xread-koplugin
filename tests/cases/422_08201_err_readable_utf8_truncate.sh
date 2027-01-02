#!/bin/bash
# TC-422 0.8.201 错误文案清洗截断不切分 UTF-8 字符
CASE_ID="422_08201_err_readable_utf8_truncate"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-422 错误文案 UTF-8 安全截断"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
util = C.read_text("core/util", plugin)
err = C.read_text("core/err", plugin)
assert "local function utf8_prefix(s, max_bytes)" in err, "core/err 缺少局部 UTF-8 安全前缀截断 helper"
assert "utf8_prefix(s, 90)" in err, "错误文案截断未走 UTF-8 字符边界"
assert "s:sub(1, 90)" not in err, "错误文案仍按裸字节截断"
for key in ("core/util", "core/err"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {key}: {p.stderr}"
print("err_readable_static=PASS")
PY
[ "$?" -eq 0 ] || fail "错误文案 UTF-8 截断静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path
package.loaded["gettext"] = function(s) return s end
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local Err = require("xread.core.err")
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
-- 1 + 40*3 = 121 字节，第 90 字节落在第 30 个汉字内部；旧逻辑会留下半个字符。
local cn = "a" .. string.rep("书", 40)
local got = Err.readable_error(cn)
local expected = "a" .. string.rep("书", 29) .. "…"
assert(got == expected and #got == 88 + 3, "中文错误文案应退到完整字符边界后追加省略号")
assert(valid_utf8(got), "中文错误文案截断结果出现非法 UTF-8 字节序列")
-- 1 + 30*4 = 121 字节，第 90 字节落在第 23 个四字节字符内部。
local emoji = "a" .. string.rep("😀", 30)
local got_emoji = Err.readable_error(emoji)
local expected_emoji = "a" .. string.rep("😀", 22) .. "…"
assert(got_emoji == expected_emoji and valid_utf8(got_emoji), "四字节字符错误文案截断破坏字符边界")
-- ASCII 边界回归：90 字节不截断，91 字节截到 90 字节再追加省略号。
local a90 = string.rep("x", 90)
assert(Err.readable_error(a90) == a90, "90 字节 ASCII 错误文案不应被截断")
local a91 = string.rep("x", 91)
assert(Err.readable_error(a91) == a90 .. "…", "91 字节 ASCII 错误文案应保留 90 字节加省略号")
-- 未超过 90 字节的中文错误文案原样保留。
assert(Err.readable_error("中文错误") == "中文错误", "未超长中文错误文案不应被改动")
print("err_readable_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "错误文案 UTF-8 截断运行态用例未通过"

case_finish
