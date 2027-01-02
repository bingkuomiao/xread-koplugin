#!/bin/bash
# TC-426 0.8.205 登录失败前缀清洗支持全角冒号且不破坏 UTF-8
# 缺陷：net/backend.lua 的 strip_error_prefix 使用 [:：] 字符类；Lua 模式按字节处理，
#   “：”的三字节被当成三个单字节选项，只匹配并删除首字节 EF，残留 BC 9A 非法字节。
# 契约：半角/全角冒号均按完整 UTF-8 序列删除，结果合法且其余文本原样保留。
CASE_ID="426_08205_backend_error_colon_utf8"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-426 登录失败前缀全角冒号清洗"

TMPLUA=$(mktemp /tmp/xread_426_XXXX.lua)
PLUGIN_SRC="$PLUGIN_SRC" TMPLUA="$TMPLUA" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
src = C.read_text("net/backend", plugin)
assert "local function strip_error_prefix(text)" in src, "缺少登录失败前缀清洗函数"
assert "[:：]" not in src, "前缀清洗仍使用跨字节字符类 [:：]"
assert 'gsub("^%s*登录失败%s*:%s*", "")' in src, "缺少半角冒号前缀清洗"
assert 'gsub("^%s*登录失败%s*：%s*", "")' in src, "缺少全角冒号前缀清洗"
assert 'local s = tostring(text or "")' not in src, "旧的逐字节清洗残留"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("net/backend", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 net/backend: {p.stderr}"

m = re.search(r"^local function strip_error_prefix\(text\).*?^end\n", src, re.M | re.S)
assert m, "无法提取 strip_error_prefix 实现"
lua = """__FN__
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
local function expect(inp, want, label)
    local got = strip_error_prefix(inp)
    assert(got == want, label .. " 清洗结果不符: " .. tostring(got))
    assert(valid_utf8(got), label .. " 清洗结果含非法 UTF-8")
end
expect("登录失败：用户名或密码错误", "用户名或密码错误", "全角冒号")
expect("登录失败: 用户名或密码错误", "用户名或密码错误", "半角冒号")
expect("  登录失败： 密码错误", "密码错误", "前后空白")
expect("登录失败：", "", "空前缀")
expect("登录失败: ", "", "半角空前缀")
expect("用户名或密码错误", "用户名或密码错误", "无前缀")
expect("登录失败：登录失败：重复前缀", "登录失败：重复前缀", "仅剥离一层前缀")
print("TC426 UNIT PASS")
""".replace("__FN__", m.group(0).rstrip("\n"))
Path(os.environ["TMPLUA"]).write_text(lua, encoding="utf-8")
print("backend_error_colon_static=PASS")
PY
[ "$?" -eq 0 ] || { rm -f "$TMPLUA"; fail "登录失败前缀全角冒号静态契约未通过"; }

KOREADER_DIR=/opt/koreader /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/426_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/426_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-426 登录失败前缀清洗单测未通过（见 426_unit.log）"
grep -q "TC426 UNIT PASS" "$RUN_DIR/426_unit.log" || fail "TC-426 单测未输出 TC426 UNIT PASS"

case_finish
