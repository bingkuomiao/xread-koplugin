#!/bin/bash
# TC-432 0.8.211 章节号解析不误用 Lua 字节类
# core/chapter_no.lua 的 splitHalf / 中文话号分支原先用 [0-9一二...]+ 字节字符类，
# 会把字节全部落在集合内的普通汉字（中/重/人）当数字的一部分，
# 例如「第一中章 标题」被误拆成「第1章」+「标题」，目录行章节号列被放大且标题被吞字。
# 现改为逐 UTF-8 字符解析数字与单位，并覆盖章/话/全角/中文数字回归。
CASE_ID="432_08211_chapter_no_utf8_class"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-432 章节号解析 UTF-8 整字符"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
src = C.read_text("core/chapter_no", plugin)
assert "local function parse_number(s, start_i, unit, cn_only)" in src, "chapter_no 缺少逐字符数字解析"
assert "local function is_cn_num_char(ch)" in src, "chapter_no 缺少中文数字整字符判定"
assert 's:match("^(第%s*[0-9一二三四五六七八九十百千零〇两万]+%s*章)' not in src, "chapter_no 仍保留非 ASCII 章号字节类"
assert 's:match("第%s*([一二三四五六七八九十百千零〇两万]+)%s*话")' not in src, "chapter_no 仍保留非 ASCII 话号字节类"
lj = "/opt/koreader/lib/koreader/luajit"
p = C.resolve_path("core/chapter_no", plugin)
r = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % p], capture_output=True, text=True)
assert r.returncode == 0, f"chapter_no 语法错误: {r.stderr}"
print("chapter_no_static=PASS")
PY
[ "$?" -eq 0 ] || fail "章节号 UTF-8 静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_chapterno_utf8_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. package.path
local ChapterNo = require("xread.core.chapter_no")
local function eq(a, b, msg)
    if a ~= b then error(msg .. "（实际 " .. tostring(a) .. "，期望 " .. tostring(b) .. "）", 2) end
end
-- 汉字字节误命中：中/重/人等普通汉字不能进入章节号，split 必须保留完整标题
for _, s in ipairs({ "第一中章 标题", "第1中章 标题", "第一重章 标题",
                     "第一中话 内容", "第1中话 内容", "第1天章 标题" }) do
    local no, rest = ChapterNo.split(s)
    eq(no, "", "非章节号前缀被误拆: " .. s)
    eq(rest, s, "标题被章节号解析吞字: " .. s)
    eq(ChapterNo.number(s), nil, "非章节标题误取章号: " .. s)
    eq(ChapterNo.label(s), s, "非章节标题被改写: " .. s)
end
-- 合法章节号回归：阿拉伯/中文/全角数字、章/话与尾随标题
eq(ChapterNo.number("第1章 标题"), 1, "半角章号")
eq(ChapterNo.number("第十二章"), 12, "中文章号")
eq(ChapterNo.number("第四百二十章 建安五年"), 420, "中文大数章号")
eq(ChapterNo.label("第四百二十章 建安五年"), "第420章 建安五年", "中文章号归一化")
eq(ChapterNo.number("第１２３章 标题"), 123, "全角章号")
eq(ChapterNo.label("第１２３章 标题"), "第123章 标题", "全角章号归一化")
eq(ChapterNo.number("第一章外传"), 1, "带外传后缀的章号")
eq(ChapterNo.number("第两百章"), 200, "带万/两口径章号")
eq(ChapterNo.number("第三百三十四话 交流会"), 334, "中文话号")
eq(ChapterNo.number("第334话2 交流会"), 334, "漫画话号尾部字符")
local no, rest = ChapterNo.split("第1章 标题")
eq(no, "第1章", "split 章号"); eq(rest, "标题", "split 标题")
no, rest = ChapterNo.split("第 12 章 标题")
eq(no, "第 12 章", "split 带空格章号保留原写法"); eq(rest, "标题", "split 带空格标题")
no, rest = ChapterNo.split("第１２３章 标题")
eq(no, "第123章", "split 全角转半角"); eq(rest, "标题", "split 全角标题")
no, rest = ChapterNo.split("正文 第一章")
eq(no, "", "非开头章号不拆"); eq(rest, "正文 第一章", "非开头标题保持原文")
for _, s in ipairs({ "第章", "第零章", "第1次", "序章", "停更通知" }) do
    eq(ChapterNo.number(s), nil, "无章号标题误取号: " .. s)
end
io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "章节号 UTF-8 运行校验失败：$(echo "$out" | tail -3)"
fi
log "  章号 UTF-8 整字符解析: 误命中汉字不拆号、合法章/话号回归 PASS"

case_finish
