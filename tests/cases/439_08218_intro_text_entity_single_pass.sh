#!/bin/bash
# TC-439 0.8.218 英雄简介 HTML 实体单次解码回归
# 背景：uikit/intro_text.lua 先去标签，再按顺序解 &nbsp;/&amp;/&lt;/&gt; 等并用通用实体清理，
# 转义后的字面实体（如 &amp;lt;）会先解 &amp; 再被后续 &lt; 规则二次解码为 <，
# &amp;nbsp;/&amp;#8203; 等则被清成空格，简介文本被破坏。
CASE_ID="439_08218_intro_text_entity_single_pass"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-439 英雄简介 HTML 实体单次解码"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
intro = plugin / "xread/uikit/intro_text.lua"
text = intro.read_text(encoding="utf-8")
assert 'gsub("&(#?%w+);", function(e) return entities[e] or " " end)' in text, "intro_text 未使用单次实体匹配模式"
assert ':gsub("&nbsp;", " "):gsub("&amp;", "&")' not in text, "intro_text 仍先解 &nbsp;/&amp; 造成二次解码"
assert ':gsub("&#%d+;", " ")' not in text, "intro_text 仍保留旧的数字实体链式解码"
assert ':gsub("&[#%w]+;", " ")' not in text, "intro_text 仍保留旧的通用实体清理"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % intro], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 uikit/intro_text.lua: {p.stderr}"
print("intro_text_entity_static=PASS")
PY
[ "$?" -eq 0 ] || fail "英雄简介实体单次解码静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local Intro = require("xread.uikit.intro_text").setup{ trim = trim }

local cases = {
    { "&amp;lt;b&amp;gt; 正文 &amp;amp; 结尾", "　　&lt;b&gt; 正文 &amp; 结尾" },
    { "&amp;nbsp;", "　　&nbsp;" },
    { "&amp;#8203;", "　　&#8203;" },
    { "1 &lt; 2 &amp;&amp; 3 &gt; 2", "　　1 < 2 && 3 > 2" },
    { "&quot;hello&quot; &apos;x&apos;", "　　\"hello\" 'x'" },
    { "a &nbsp; b", "　　a b" },
    { "a&#8203;b&#x200B;c", "　　a b c" },
    { "a & ; b", "　　a b" },
}
for _, c in ipairs(cases) do
    local got, dropped = Intro.intro_text(c[1])
    assert(got == c[2], string.format("intro_text(%q) = %q, want %q", c[1], got, c[2]))
    assert(dropped == 0, "正常文本不应被丢弃")
end
print("intro_text_entity_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "英雄简介实体单次解码运行态用例未通过"

case_finish
