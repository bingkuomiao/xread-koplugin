#!/bin/bash
# TC-423 0.8.202 简介兜底清洗按 UTF-8 字符边界截断
CASE_ID="423_08202_intro_text_utf8_truncate"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-423 简介兜底清洗 UTF-8 安全截断"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
intro = C.read_text("uikit/intro_text", plugin)
assert "local function utf8_prefix(s, max_bytes)" in intro, "uikit/intro_text 缺少局部 UTF-8 安全前缀截断 helper"
assert "utf8_prefix(trim((v:gsub" in intro and ", 120)" in intro, "简介兜底截断未走 UTF-8 字符边界"
assert ":sub(1, 120)" not in intro, "简介兜底清洗仍按裸字节截断"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("uikit/intro_text", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 uikit/intro_text: {p.stderr}"
print("intro_text_static=PASS")
PY
[ "$?" -eq 0 ] || fail "简介兜底 UTF-8 截断静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local Intro = require("xread.uikit.intro_text").setup{ trim = trim }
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
-- 整行被判定为噪声时退回原文兜底；"作者:" 7 字节 + 汉字，第 120 字节落在汉字内部。
local cn_raw = "作者:" .. string.rep("书", 50)
local got, dropped = Intro.intro_text(cn_raw)
assert(got == "作者:" .. string.rep("书", 37), "中文简介兜底应回退到完整字符边界，避免多截一个损坏汉字")
assert(#got == 118 and valid_utf8(got) and dropped >= 1, "中文简介兜底结果非法或截断长度错误")
-- 四字节 emoji：7 + 28*4 = 119 字节，下一个 emoji 放不下时不应只截半个字符。
local emoji_raw = "作者:" .. string.rep("😀", 40)
local got_emoji = Intro.intro_text(emoji_raw)
assert(got_emoji == "作者:" .. string.rep("😀", 28), "四字节字符简介兜底应回退到完整字符边界")
assert(#got_emoji == 119 and valid_utf8(got_emoji), "emoji 简介兜底结果非法")
-- ASCII 120 字节边界回归：保持原有截断长度与内容。
local ascii_raw = "作者:" .. string.rep("a", 200)
local got_ascii = Intro.intro_text(ascii_raw)
assert(got_ascii == ascii_raw:sub(1, 120) and #got_ascii == 120 and valid_utf8(got_ascii), "ASCII 简介兜底行为应保持不变")
-- 短噪声原文兜底：未超 120 字节时原样保留。
local short_raw = "作者:短简介"
local got_short = Intro.intro_text(short_raw)
assert(got_short == short_raw, "短简介兜底不应改动原文")
print("intro_text_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "简介兜底 UTF-8 截断运行态用例未通过"

case_finish
