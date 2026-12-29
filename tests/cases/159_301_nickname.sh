#!/bin/bash
# TC-159 0.6.301：昵称宽度上限与顶栏截断契约（0.8.127 放宽为 6 汉字 / 12 英数字符）
CASE_ID="159_301_nickname"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-159 0.6.301 昵称长度上限与折行契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 301), f"版本号低于 0.6.301：{ver}"

util = read("uikit/util")
assert 'require("gettext")' in util, "util.lua 没有引入 gettext，限制文案会取到 nil"
assert "NICKNAME_MAX_WIDTH = 12" in util, "缺少 12 单位（6 汉字）上限常量（0.8.127 放宽）"
assert "function U.display_width" in util, "缺少 display_width 宽度判据"
assert "function U.nickname_width_ok" in util, "缺少 nickname_width_ok"
assert "function U.nickname_limit_text" in util, "缺少 nickname_limit_text 提示文案"
# 0.8.132：顶栏昵称每行最多占 3 个汉字宽，超出换行（最多两行）
assert "NICKNAME_HEADER_CHARS = 3" in util, "缺少顶栏昵称每行 3 字宽常量（0.8.132）"
assert "NICKNAME_HEADER_LINES = 2" in util, "缺少顶栏昵称最多两行常量（0.8.132）"
assert "function U.nickname_header_text" in util, "缺少顶栏昵称折行函数"
assert 'U.NICKNAME_HEADER_SAMPLE = "阅阅阅"' in util, "顶栏昵称占位样本不是三个汉字"

form = read("panels/form_panel")
assert "if opts.validate and not opts.validate(v) then" in form, \
    "editField 没有在确定时校验（不合法应保留弹窗）"
assert "validate = field.validate" in form, "字段表单没有把 validate 透传给 editField"
assert "invalid_text" in form, "字段表单没有透传 invalid_text"

settings = read("menus/settings")
assert 'local MU = require("xread.uikit.util")' in settings, "设置页没有引用宽度判据"
assert "validate = extra.validate" in settings, "设置页 editText 没有透传 validate"
assert "validate = MU.nickname_width_ok" in settings, "设置页昵称行没有加长度校验"

account = read("menus/account")
assert 'local MU = require("xread.uikit.util")' in account, "账号管理没有引用宽度判据"
i = account.index('key = "nickname"')
seg = account[i:i + 400]
assert "validate = MU.nickname_width_ok" in seg, "账号管理昵称字段没有加长度校验"

toolbar = read("uikit/reader_toolbar") + read("uikit/reader_toolbar_content")
# 0.7.4：昵称改成单行，与首页顶栏共用同一字号与宽度口径
ok_nick = toolbar.count('nickname = true, face_token = U.NICKNAME_HEADER_FACE')
all_nick = toolbar.count('nickname_label or "", enabled = true')
assert ok_nick == 2 and ok_nick == all_nick, \
    f"阅读工具栏昵称条目没有全部走共用规格（{ok_nick}/{all_nick}）"
assert toolbar.count('nickname = true, face_token = U.NICKNAME_HEADER_FACE, multiline = true') == 2, \
    "阅读工具栏昵称条目没有全部启用 multiline（每行 3 字超出需换行）"
assert "status_intrinsic_width(entry, height, width)" in toolbar, \
    "状态行没有把整行宽传给宽度计算，昵称宽度上限无从判断"
assert "if entry.nickname then" in toolbar, "状态行没有对昵称套用共用宽度口径"
# 0.7.66：正文昵称与首页同一份截断与占位口径（固定三字宽）
assert "U.NICKNAME_HEADER_SAMPLE" in toolbar, "正文昵称格宽没有按三字样本量"
assert "U.nickname_header_text(raw)" in toolbar, "正文昵称没有按每行三字折行"

layout = read("home/layout")
assert "U.nickname_cell_width(account_natural,header_w)" in layout, \
    "首页昵称宽度没有走共用口径 U.nickname_cell_width"
assert "and .32 or .22" not in layout, "首页昵称宽度仍在用本地的 22%/32% 分档"
assert "account_natural" in layout, "首页没有取昵称自然宽度"
assert "Ui.textbox(account,w,m.header_h" in layout, "首页昵称不是 TextBoxWidget（无法按三字折行）"
assert "Ui.text(account,w,m.header_h" not in layout, "首页昵称仍是单行 TextWidget（长昵称无法换行）"
# 0.7.66：首页昵称先按三个中文字符截断，格宽按三字样本量（不随昵称长短变化）
assert "U.nickname_header_text(account)" in layout, "首页昵称没有按三字截断"
assert "U.NICKNAME_HEADER_SAMPLE" in layout, "首页昵称格宽没有按三字样本量"

assert "U.NICKNAME_HEADER_FACE" in util and "U.NICKNAME_HEADER_RATIO" in util, \
    "util 缺少顶栏昵称共用规格常量"
assert "function U.nickname_cell_width" in util, "util 缺少 nickname_cell_width"

# 0.7.6：顶栏规格与排布都只留一份；两页各自只描述条目，不再各写一套公式
spec = read("uikit/header_spec")
for fn in ("icon_size", "inner_pad", "icon_gap", "hit_width",
           "top_pad", "row_height", "measure", "logo_size", "brand_width"):
    assert f"function M.{fn}(" in spec, f"header_spec 缺少共用规格 {fn}"
toolbar_src = read("uikit/reader_toolbar") + read("uikit/reader_toolbar_content")
for name, src in (("首页", layout), ("正文", toolbar_src)):
    assert 'require("xread.uikit.header_spec")' in src, f"{name}顶栏没有引用共用规格"
    for fn in ("row_height", "top_pad", "brand_width", "icon_size", "hit_width"):
        assert f"HeaderSpec.{fn}(" in src, f"{name}顶栏没有走共用规格 {fn}"
    assert "UiScale.dp(42, 42, 58)" not in src and "Skin.dp(42, 42, 58)" not in src, \
        f"{name}顶栏还留着本地行高公式（会与另一页分叉）"
arrange = read("uikit/home_header_layout")
assert "function M.arrange(available,items,min_gap,opts)" in arrange, "排布没有收成共用算法"
for opt in ("no_drop", "shrink", "last_fills"):
    assert f"opts.{opt}" in arrange, f"共用排布缺少边界策略 {opt}"
assert "HeaderLayout.arrange(width, items, min_gap, {" in toolbar_src, "正文排布没有走共用算法"
assert "HeaderLayout.arrange(header_w,items,UiScale.dp(8,6,14))" in layout, "首页排布没有走共用算法"

print("contracts_301=1")
PY
[ "$?" -eq 0 ] || fail "0.6.301 昵称静态契约未通过"

# 运行时：宽度判据边界（6 汉字=12 单位 OK，7 汉字不良；12 英文字符 OK，13 不良）
UNIT=/tmp/xread_nick_unit
rm -rf "$UNIT"; mkdir -p "$UNIT/xread/core"
cat > "$UNIT/gettext.lua" <<'EOF'
return function(s) return s end
EOF
# util.lua 现在 require("xread.core.err")，桩跟着落到 core/
cat > "$UNIT/$(xread_rel core/err)" <<'EOF'
local M = {}
function M.scope()
    return { probe = function() return false, nil end,
             safe = function(f, ...) local ok, v = pcall(f, ...) return ok, v end }
end
return M
EOF
mkdir -p "$UNIT/libs"
cat > "$UNIT/libs/libkoreader-lfs.lua" <<'EOF'
return {}
EOF
ln -sfn "$PLUGIN_SRC/xread/uikit" "$UNIT/xread/uikit"
cat > "$UNIT/run.lua" <<'EOF'
local U = require("xread.uikit.util")
local function eq(got, want, name)
    if got ~= want then print("UNIT FAIL " .. name .. " got=" .. tostring(got) .. " want=" .. tostring(want)); os.exit(1) end
    print("UNIT OK " .. name)
end
eq(U.display_width("六个汉字测试"), 12, "6cjk=12")
eq(U.display_width("abcdefghijkl"), 12, "12ascii=12")
eq(U.nickname_width_ok("六个汉字测试"), true, "6cjk_ok")
eq(U.nickname_width_ok("七个汉字测试啊"), false, "7cjk_reject")
eq(U.nickname_width_ok("abcdefghijkl"), true, "12ascii_ok")
eq(U.nickname_width_ok("abcdefghijklm"), false, "13ascii_reject")
eq(U.nickname_width_ok("ab汉字测试"), true, "mixed_ok")
eq(U.display_width("\239\191\189"), 2, "replacement_char_wide")
-- 0.8.132：顶栏昵称每行最多占 3 个汉字宽（6 单位），超出换行，最多两行，不补省略号
eq(U.nickname_header_text("六个汉字测试"), "六个汉\n字测试", "nick_wrap_6cjk")
eq(U.nickname_header_text("七个汉字测试啊"), "七个汉\n字测试", "nick_trim_7cjk")
eq(U.nickname_header_text("abcdefghijklmn"), "abcdef\nghijkl", "nick_wrap_ascii")
eq(U.nickname_header_text("汉字abcdefghij"), "汉字ab\ncdefgh", "nick_wrap_mixed")
eq(U.nickname_header_text("六个汉\n字测试"), "六个汉\n字测试", "nick_wrap_idempotent")
eq(U.nickname_header_text("  "), "", "nick_blank_empty")
-- 0.7.4：顶栏昵称格宽度 = min(自然宽, 内容区 32%)，短昵称不占满、超长才封顶
eq(U.nickname_cell_width(100, 1000), 100, "nick_short_natural")
eq(U.nickname_cell_width(400, 1000), 320, "nick_cap_32pct")
eq(U.nickname_cell_width(0, 0), 1, "nick_min_one")
print("UNIT PASS")
EOF
( cd "$UNIT" && /opt/koreader/lib/koreader/luajit -e 'package.path="/tmp/xread_nick_unit/?.lua;/tmp/xread_nick_unit/?/init.lua;"..package.path' run.lua ) >"$RUN_DIR/159_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/159_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "昵称宽度判据单元未通过（见 159_unit.log）"
grep -q "UNIT PASS" "$RUN_DIR/159_unit.log" || fail "单元未输出 UNIT PASS"

case_finish
