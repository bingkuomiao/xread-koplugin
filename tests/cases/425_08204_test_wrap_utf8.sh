#!/bin/bash
# TC-425 0.8.204 测试管理后端日志路径按完整 UTF-8 字符换行与截断
# 缺陷：menus/test.lua 的 wrapFixedLines 按字节逐个切分文本，并在超行数时按字节删尾，
#   后端地址路径含中文/emoji 时会在多字节字符内部断开，生成非法 UTF-8 文本传给 TextBoxWidget。
# 契约：换行与末行省略截断均以完整 UTF-8 字符为单位，ASCII 宽度与换行行为保持不变。
CASE_ID="425_08204_test_wrap_utf8"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-425 维护管理路径换行 UTF-8 安全"

TMPLUA=$(mktemp /tmp/xread_425_XXXX.lua)
PLUGIN_SRC="$PLUGIN_SRC" TMPLUA="$TMPLUA" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
src = C.read_text("menus/test", plugin)
assert "local function utf8_chunks(s)" in src, "menus/test 缺少局部 UTF-8 字符切分 helper"
assert "for _, ch in ipairs(utf8_chunks(txt)) do" in src, "wrapFixedLines 未按完整字符逐个换行"
assert "for i = 1, #txt do" not in src and "txt:sub(i, i)" not in src, "wrapFixedLines 仍按字节切分文本"
assert "last:sub(1, #last - 1)" not in src, "末行截断仍按裸字节删除"
assert 'local chars = utf8_chunks(parts[max_lines] or "")' in src, "末行截断未使用 UTF-8 字符列表"
assert 'parts[max_lines] = table.concat(chars) .. "…"' in src, "末行省略结果拼接不符合契约"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("menus/test", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 menus/test: {p.stderr}"

m = re.search(r"^local function utf8_chunks\(s\).*?^end\n", src, re.M | re.S)
assert m, "无法提取 utf8_chunks 实现"
ws = src.index("wrapFixedLines = function(text, max_lines)")
we = src.index("\n        end\n", ws) + len("\n        end\n")
wrap = src[ws:we]
lua = f'''
local inner_w = 10
local function width_of_hint(str) return #str end
{m.group(0)}
{wrap}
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
local function check(parts, max_lines)
    assert(type(parts) == "table" and #parts >= 1 and #parts <= max_lines, "行数不符合预期")
    for _, line in ipairs(parts) do
        assert(valid_utf8(line), "换行结果出现非法 UTF-8 片段")
        assert(#line <= 10, "单行超过给定宽度: " .. #line)
    end
end
-- 1. 中文+路径：每行在完整字符边界断开，超 2 行时末行安全加省略号
local p = wrapFixedLines("后端日志文件：/路径/中文/测试", 2)
check(p, 2)
assert(p[1] == "后端日", "中文首行未按完整字符边界换行: " .. tostring(p[1]))
assert(p[2]:sub(-3) == "…", "超行数末行应带省略号")
-- 2. 四字节 emoji 不拆成半个字符
p = wrapFixedLines(string.rep("😀", 5), 2)
check(p, 2)
assert(p[1] == "😀😀", "emoji 首行应为两个完整字符")
assert(p[2]:sub(-3) == "…", "emoji 超行数末行应带省略号")
-- 3. ASCII 路径换行/截断保持原有字节宽度语义
p = wrapFixedLines("/var/log/xread/backend.log", 2)
check(p, 2)
assert(p[1] == "/var/log/x", "ASCII 首行回归失败: " .. tostring(p[1]))
assert(p[2]:sub(-3) == "…", "ASCII 超行数末行应带省略号")
-- 4. 未超宽短文本原样保留
p = wrapFixedLines("中文测", 2)
check(p, 2)
assert(#p == 1 and p[1] == "中文测", "宽度内中文不应被改写")
p = wrapFixedLines("/tmp/log", 2)
check(p, 2)
assert(#p == 1 and p[1] == "/tmp/log", "宽度内 ASCII 不应被改写")
print("TC425 UNIT PASS")
'''
Path(os.environ["TMPLUA"]).write_text(lua, encoding="utf-8")
print("test_wrap_utf8_static=PASS")
PY
[ "$?" -eq 0 ] || { rm -f "$TMPLUA"; fail "维护管理路径换行 UTF-8 静态契约未通过"; }

KOREADER_DIR=/opt/koreader /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/425_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/425_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-425 维护管理路径换行单测未通过（见 425_unit.log）"
grep -q "TC425 UNIT PASS" "$RUN_DIR/425_unit.log" || fail "TC-425 单测未输出 TC425 UNIT PASS"

case_finish
