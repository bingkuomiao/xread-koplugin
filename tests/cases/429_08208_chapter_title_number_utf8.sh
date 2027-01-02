#!/bin/bash
# TC-429 0.8.208 切章等待提示章节号识别不误用 Lua 字节类
# 旧实现 title_text:match("^第[0-9一二...]+[话章节回卷]") 中中文数字与单位都是字节类，
# 单位集合的首字节 E5/E7/E8 会误命中「天/周/季/轮/中」等任意同首字节汉字。
# 现统一走 uikit.util.hasChapterNumber（逐 UTF-8 字符解析，与 arabicChapterNo 同口径）。
CASE_ID="429_08208_chapter_title_number_utf8"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-429 切章标题章节号 UTF-8 识别"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
oc = C.read_text("session/open_chapter", plugin)
assert "MiuiUtil.hasChapterNumber(title_text)" in oc, "open_chapter 未走 UTF-8 安全的章节号识别"
assert ':match("^第[0-9一二三四五六七八九十百千万零〇两]+[话章节回卷]")' not in oc, "open_chapter 仍保留非 ASCII 字节字符类"
ut = C.read_text("uikit/util", plugin)
assert "function U.hasChapterNumber(s)" in ut, "uikit/util 缺少 hasChapterNumber"
assert "local function ch_parse_prefix(s)" in ut, "uikit/util 缺少共享前缀解析"
assert ':match("^第[' not in ut, "uikit/util 仍存在非 ASCII 字节字符类章节匹配"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("session/open_chapter", "uikit/util"):
    p = C.resolve_path(rel, plugin)
    r = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % p], capture_output=True, text=True)
    assert r.returncode == 0, f"语法错误 {rel}: {r.stderr}"
lines = len(ut.splitlines())
assert lines <= 600, f"uikit/util 行数 {lines} 超过上限 600"
print("chapter_title_static=PASS")
PY
[ "$?" -eq 0 ] || fail "章节号识别静态契约未通过"

UNIT=/tmp/xread_chapter_title_number_unit
rm -rf "$UNIT"; mkdir -p "$UNIT/xread/core" "$UNIT/libs"
cat > "$UNIT/gettext.lua" <<'EOF'
return function(s) return s end
EOF
cat > "$UNIT/xread/core/err.lua" <<'EOF'
local M = {}
function M.scope()
    return { safe = function(f, ...)
        local ok, a, b = pcall(f, ...)
        if ok then return true, a, b end
        return false, a, b
    end,
             probe = function(f, ...) return pcall(f, ...) end }
end
return M
EOF
cat > "$UNIT/libs/libkoreader-lfs.lua" <<'EOF'
return {}
EOF
ln -sfn "$PLUGIN_SRC/xread/uikit" "$UNIT/xread/uikit"
cat > "$UNIT/run.lua" <<'LUA'
local U = require("xread.uikit.util")
local function eq(a, b, msg)
    if a ~= b then error(msg .. "（实际 " .. tostring(a) .. "，期望 " .. tostring(b) .. "）") end
end
-- 合法章节前缀：半角/中文/全角数字与全部单位都应识别
for _, s in ipairs({ "第1章 标题", "第12章", "第十二章 标题", "第一百二十一章 归途",
                     "第１２３话 标题", "第三百三十四话 交流会", "第1节", "第2回", "第3卷", "第4部", "第5篇" }) do
    eq(U.hasChapterNumber(s), true, "合法章号未识别: " .. s)
end
-- 旧字节类的首字节误命中：这些不是章节号单位
for _, s in ipairs({ "第1天", "第2周", "第3季", "第4轮", "第1中章", "第1章外传", "第一章外传" }) do
    if s == "第1章外传" or s == "第一章外传" then
        eq(U.hasChapterNumber(s), true, "带后缀的合法章号应识别: " .. s)
    else
        eq(U.hasChapterNumber(s), false, "非章节单位被误判: " .. s)
    end
end
for _, s in ipairs({ "序章", "停更通知", "第章", "第零章", "第1次", "第1期", "", 123 }) do
    eq(U.hasChapterNumber(s), false, "无章号标题误判: " .. tostring(s))
end
-- arabicChapterNo 行为保持不变
eq(U.arabicChapterNo("第一百二十一章 归途"), "第121章 归途", "中文数字归一化回归")
eq(U.arabicChapterNo("第１２３话 标题"), "第123话 标题", "全角数字归一化回归")
eq(U.arabicChapterNo("第12章 标题"), "第12章 标题", "已是阿拉伯数字保持")
eq(U.arabicChapterNo("第1天"), "第1天", "非章节标题原样返回")
eq(U.arabicChapterNo(123), "123", "非字符串入参原样返回")
print("chapter_title_runtime=PASS")
LUA
( cd "$UNIT" && /opt/koreader/lib/koreader/luajit -e 'package.path="/tmp/xread_chapter_title_number_unit/?.lua;/tmp/xread_chapter_title_number_unit/?/init.lua;"..package.path' run.lua ) >"$RUN_DIR/429_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/429_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "章节号识别运行态用例未通过（见 429_unit.log）"
grep -q "chapter_title_runtime=PASS" "$RUN_DIR/429_unit.log" || fail "章节号识别运行态未输出 PASS"

case_finish
