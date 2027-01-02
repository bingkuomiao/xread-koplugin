#!/bin/bash
# TC-441 0.8.220 章节正文 HTML 实体单次解码回归
# 背景：net/api.lua 的 htmlToText 先解命名实体（含 &amp; -> &），随后再跑数字/十六进制
# 实体解码；转义后的字面实体（如 &amp;#60;、&amp;#x3C;）会先解 &amp; 变成 &#60;/&#x3C;
# 再被后续数字实体规则二次解码为 <，章节正文里的字面实体文本被破坏。
CASE_ID="441_08220_chapter_html_entity_single_pass"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-441 章节正文 HTML 实体单次解码"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
api = C.read_text("net/api", plugin)
start = api.find("local function htmlToText(s)")
end = api.find("local function extractImageUrls(html)")
assert start >= 0 and end > start, "未找到 htmlToText 函数切片"
body = api[start:end]
assert 'text = text:gsub("&([#%a%d]+);", function(ent)' in body, "htmlToText 未使用单次实体匹配模式"
assert 'text = text:gsub("&([%a][%a%d]*);"' not in body, "htmlToText 仍先跑命名实体 gsub 造成二次解码"
assert 'text = text:gsub("&#(%d+);"' not in body, "htmlToText 仍保留旧的十进制实体链式解码"
assert 'text = text:gsub("&#[xX](%x+);"' not in body, "htmlToText 仍保留旧的十六进制实体链式解码"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("net/api", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 net/api: {p.stderr}"
print("chapter_html_entity_static=PASS")
PY
[ "$?" -eq 0 ] || fail "章节正文 HTML 实体单次解码静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_html_entity_441_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local Api = require("xread.net.api")
local helpers = Api.setupClientHelpers({
    Safe = { probe = function(fn, ...) local ok, v = pcall(fn, ...); return ok, v end },
    json = { decode = function() return nil end },
})
local function expect(label, html, want)
    local got = helpers.htmlToText(html)
    assert(got == want, string.format("%s 不符: got=%q want=%q", label, got, want))
end
-- 1) &amp;#60; 等转义字面实体只能解一次，不能先解 &amp; 再被数字实体规则二次解码
expect("escaped decimal entities", "&amp;#60;b&amp;#62;", "&#60;b&#62;")
expect("escaped hex entities", "&amp;#x3C;b&amp;#x3E;", "&#x3C;b&#x3E;")
expect("escaped ampersand entity", "&amp;#38;", "&#38;")
expect("escaped literal lt", "&amp;lt;b&amp;gt;", "&lt;b&gt;")
expect("escaped nbsp entity text", "&amp;nbsp;", "&nbsp;")
expect("triple escaped entity", "&amp;amp;#60;", "&amp;#60;")
-- 2) 正常实体与数字/十六进制实体仍应解码
expect("normal entities", "1 &lt; 2 &amp;&amp; 3 &gt; 2 &quot;x&quot; &apos;y&apos;", '1 < 2 && 3 > 2 "x" \'y\'')
expect("named punctuation", "a&nbsp;&hellip;&mdash;&ndash;&ldquo;b&rdquo;", "a …—–“b”")
expect("char decimals", "&#20013;&#x6587;", "中文")
expect("numeric amp not rescanned", "&#38;#60;", "&#60;")
-- 3) 未知/非法实体保持原文，标签与图片占位格式保持
expect("unknown entity kept", "&foo; &#xZZ; &#;", "&foo; &#xZZ; &#;")
expect("tags and image placeholder", "<p>甲<br/>乙</p><div><img src=\"a.jpg\"></div>",
       "甲\n乙\n\n[图 1]")
print("chapter_html_entity_runtime=PASS")
LUA
PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit "$TMPLUA"
rc=$?
rm -f "$TMPLUA"
[ "$rc" -eq 0 ] || fail "章节正文 HTML 实体单次解码运行态用例未通过"

case_finish
