#!/bin/bash
# TC-437 0.8.216 简介纯文本 HTML 实体单次解码回归
# 背景：plain_text 先解 &amp; 再解 &lt;/&gt;/&quot;/&apos; 与通用实体清理，
# 把转义后的字面实体（如 &amp;lt;）二次解码为 < 或空格，简介文本被破坏。
CASE_ID="437_08216_plain_text_entity_single_pass"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-437 简介纯文本实体单次解码"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
util = plugin / "xread/uikit/util.lua"
text = util.read_text(encoding="utf-8")
assert "function U.plain_text(s)" in text, "缺少 U.plain_text"
assert "\"&(#?%w+);\"" in text, "plain_text 未使用单次实体匹配模式"
assert ":gsub(\"&amp;\", \"&\")" not in text, "plain_text 仍按旧顺序先解 &amp; 造成二次解码"
assert ":gsub(\"&lt;\", \"<\")" not in text, "plain_text 仍链式单独解 &lt;"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % util], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 uikit/util.lua: {p.stderr}"
print("plain_text_entity_static=PASS")
PY
[ "$?" -eq 0 ] || fail "简介实体单次解码静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path
package.loaded["xread.core.err"] = { scope = function() return {
    probe = function(fn, ...) local r = { pcall(fn, ...) }; if r[1] then return true, r[2] end; return false, r[2] end,
    safe = function(fn, ...) local r = { pcall(fn, ...) }; return r[1], r[2], r[3] end,
    next_tick = function() end,
} end }
package.loaded["libs/libkoreader-lfs"] = {}
package.loaded["gettext"] = function(s) return s end
package.loaded["xread.uikit.intro_text"] = { setup = function() return { intro_text = function() return "" end } end }
local U = require("xread.uikit.util")

local cases = {
    { "", "" },
    { "普通简介文字", "普通简介文字" },
    { "<p>第一段</p><br>第二段", "第一段 第二段" },
    { "&lt;p&gt; x &amp; y", "<p> x & y" },
    { "&quot;hello&quot; &apos;x&apos;", "\"hello\" \x27x\x27" },
    { "a &nbsp; b", "a b" },
    { "1 &lt; 2 &amp;&amp; 3 &gt; 2", "1 < 2 && 3 > 2" },
    { "&amp;lt;", "&lt;" },
    { "&amp;gt;", "&gt;" },
    { "&amp;quot;", "&quot;" },
    { "&amp;apos;", "&apos;" },
    { "&amp;amp;", "&amp;" },
    { "&amp;nbsp;", "&nbsp;" },
    { "&amp;#8203;", "&#8203;" },
    { "&lrm;\n正文", "正文" },
    { "a&#8203;b&#x200B;c", "a b c" },
    { "a & ; b", "a b" },
    { "尾部裸 & ", "尾部裸" },
}
for _, c in ipairs(cases) do
    local got = U.plain_text(c[1])
    assert(got == c[2], string.format("plain_text(%q) = %q, want %q", c[1], got, c[2]))
    assert(U.is_valid_utf8(got), "plain_text 输出非法 UTF-8")
end
print("plain_text_entity_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "简介纯文本实体单次解码运行态用例未通过"

case_finish
