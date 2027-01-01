#!/bin/bash
# TC-420 0.8.199 导出书名截断不切分 UTF-8 字符
CASE_ID="420_08199_safe_filename_utf8_truncate"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-420 导出文件名 UTF-8 安全截断"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
util = C.read_text("core/util", plugin)
assert "local function utf8_prefix(s, max_bytes)" in util, "缺少 UTF-8 安全前缀截断 helper"
m = util.find("function M.safeFileName(name)")
assert m >= 0, "未找到 safeFileName"
seg = util[m:m + 240]
assert "utf8_prefix(s, 80)" in seg, "safeFileName 截断未走 UTF-8 字符边界"
assert "s:sub(1, 80)" not in seg, "safeFileName 仍按裸字节截断"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("core/util", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 core/util: {p.stderr}"
print("safe_filename_static=PASS")
PY
[ "$?" -eq 0 ] || fail "文件名 UTF-8 截断静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path
local U = require("xread.core.util")
local function valid_utf8(s)
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len, min2, max2
        if b < 0x80 then len = 1
        elseif b >= 0xC2 and b <= 0xDF then len, min2, max2 = 2, 0x80, 0xBF
        elseif b >= 0xE0 and b <= 0xEF then len, min2, max2 = 3, 0x80, 0xBF
        elseif b >= 0xF0 and b <= 0xF4 then len, min2, max2 = 4, 0x80, 0xBF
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
local cn = string.rep("书", 27)            -- 81 字节，第 80 字节落在第 27 个汉字内
local got = U.safeFileName(cn)
assert(#got == 78 and got == string.rep("书", 26), "长中文书名应退到完整字符边界（26 字/78 字节）")
assert(valid_utf8(got), "截断结果出现非法 UTF-8 字节序列")
local mixed = "a" .. cn                    -- 82 字节，第 80 字节落在第 20 个汉字内
local got2 = U.safeFileName(mixed)
assert(got2 == "a" .. string.rep("书", 26) and #got2 == 79 and valid_utf8(got2), "混合书名截断破坏字符边界")
local emoji = "a" .. string.rep("😀", 20)  -- 81 字节，第 80 字节落在最后一个四字节字符内
local got3 = U.safeFileName(emoji)
assert(got3 == "a" .. string.rep("😀", 19) and #got3 == 77 and valid_utf8(got3), "四字节字符截断破坏字符边界")
assert(U.safeFileName(string.rep("a", 85)) == string.rep("a", 80), "ASCII 截断长度回归")
assert(U.safeFileName("a/b:c*?") == "a_b_c__", "非法字符替换回归")
assert(U.safeFileName(string.rep("书", 20)) == string.rep("书", 20), "未超长书名不应被截断")
print("safe_filename_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "文件名 UTF-8 截断运行态用例未通过"

case_finish
