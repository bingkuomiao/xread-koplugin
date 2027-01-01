#!/bin/bash
# TC-421 0.8.200 书籍简介截断不切分 UTF-8 字符
CASE_ID="421_08200_book_intro_utf8_truncate"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-421 书籍简介 UTF-8 安全截断"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
bi = C.read_text("book/book_intro", plugin)
assert "MiuiUtil.utf8_len(cleaned) > M.MAX_CHARS" in bi, "简介截断未按 UTF-8 字符数判断"
assert 'MiuiUtil.utf8_truncate(cleaned, M.MAX_CHARS, "")' in bi, "简介截断未走 UTF-8 安全截断 helper"
assert "cleaned:sub(1, M.MAX_CHARS)" not in bi, "简介仍按裸字节截断"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("book/book_intro", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 book/book_intro: {p.stderr}"
print("book_intro_static=PASS")
PY
[ "$?" -eq 0 ] || fail "简介 UTF-8 截断静态契约未通过"

UNIT=/tmp/xread_book_intro_utf8_unit
rm -rf "$UNIT"; mkdir -p "$UNIT/xread/core" "$UNIT/xread/book" "$UNIT/libs"
cat > "$UNIT/gettext.lua" <<'EOF'
return function(s) return s end
EOF
cat > "$UNIT/$(xread_rel core/err)" <<'EOF'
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
cat > "$UNIT/xread/core/subproc.lua" <<'EOF'
return { available = function() return false end }
EOF
cat > "$UNIT/logger.lua" <<'EOF'
return { info = function() end }
EOF
cat > "$UNIT/libs/libkoreader-lfs.lua" <<'EOF'
return {}
EOF
ln -sfn "$PLUGIN_SRC/xread/uikit" "$UNIT/xread/uikit"
ln -sfn "$PLUGIN_SRC/xread/book/book_intro.lua" "$UNIT/xread/book/book_intro.lua"
cat > "$UNIT/run.lua" <<'LUA'
local BookIntro = require("xread.book.book_intro")
local U = require("xread.uikit.util")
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
-- 200 个汉字共 600 字节：旧逻辑按 400 字节会提前截到约 133 字并可能切坏字符。
local mid = string.rep("书", 200)
local got_mid = BookIntro.clean(mid)
assert(got_mid == mid and U.utf8_len(got_mid) == 200 and valid_utf8(got_mid),
       "未超过 400 字的中文简介不应被字节长度提前截断")
-- 450 个汉字：保留完整 400 字 + 省略号，且结果必须是合法 UTF-8。
local long = string.rep("书", 450)
local got_long = BookIntro.clean(long)
assert(U.utf8_len(got_long) == 401 and got_long == string.rep("书", 400) .. "…",
       "超长中文简介应按 400 字截断并在完整字符边界追加省略号")
assert(valid_utf8(got_long), "长中文简介截断结果出现非法 UTF-8 字节序列")
-- 截断位置在空格处时先去掉尾随空格，再追加省略号。
local spaced = string.rep("书", 399) .. " " .. "尾"
local got_spaced = BookIntro.clean(spaced)
assert(got_spaced == string.rep("书", 399) .. "…" and valid_utf8(got_spaced),
       "截断到尾部空白时应清理空白后再追加省略号")
-- 四字节字符边界。
local emoji = string.rep("😀", 405)
local got_emoji = BookIntro.clean(emoji)
assert(U.utf8_len(got_emoji) == 401 and got_emoji == string.rep("😀", 400) .. "…",
       "四字节字符简介截断应保持完整字符")
assert(valid_utf8(got_emoji), "四字节字符简介截断结果出现非法 UTF-8 字节序列")
-- 空串与去标签回归。
assert(BookIntro.clean("") == "", "空简介应保持为空")
assert(BookIntro.clean("<p>这是一段&nbsp;简介</p>") == "这是一段 简介", "简介清洗回归")
print("book_intro_runtime=PASS")
LUA
( cd "$UNIT" && /opt/koreader/lib/koreader/luajit -e 'package.path="/tmp/xread_book_intro_utf8_unit/?.lua;/tmp/xread_book_intro_utf8_unit/?/init.lua;"..package.path' run.lua ) >"$RUN_DIR/421_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/421_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "简介 UTF-8 截断运行态用例未通过（见 421_unit.log）"
grep -q "book_intro_runtime=PASS" "$RUN_DIR/421_unit.log" || fail "简介截断运行态未输出 PASS"

case_finish
