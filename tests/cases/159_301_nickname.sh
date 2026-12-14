#!/bin/bash
# TC-159 0.6.301：昵称支持超长（首页/阅读菜单折行）且设置处上限 10 汉字 / 20 英文字符
CASE_ID="159_301_nickname"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-159 0.6.301 昵称长度上限与折行契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    return (root / rel).read_text(encoding="utf-8")

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 301), f"版本号低于 0.6.301：{ver}"

util = read("xread/xreadui/util.lua")
assert 'require("gettext")' in util, "util.lua 没有引入 gettext，限制文案会取到 nil"
assert "NICKNAME_MAX_WIDTH = 20" in util, "缺少 20 单位上限常量"
assert "function U.display_width" in util, "缺少 display_width 宽度判据"
assert "function U.nickname_width_ok" in util, "缺少 nickname_width_ok"
assert "function U.nickname_limit_text" in util, "缺少 nickname_limit_text 提示文案"

form = read("xread/ui/form_panel.lua")
assert "if opts.validate and not opts.validate(v) then" in form, \
    "editField 没有在确定时校验（不合法应保留弹窗）"
assert "validate = field.validate" in form, "字段表单没有把 validate 透传给 editField"
assert "invalid_text" in form, "字段表单没有透传 invalid_text"

settings = read("xread/menus/settings.lua")
assert 'local MU = require("xread.xreadui.util")' in settings, "设置页没有引用宽度判据"
assert "validate = extra.validate" in settings, "设置页 editText 没有透传 validate"
assert "validate = MU.nickname_width_ok" in settings, "设置页昵称行没有加长度校验"

account = read("xread/menus/account.lua")
assert 'local MU = require("xread.xreadui.util")' in account, "账号管理没有引用宽度判据"
i = account.index('key = "nickname"')
seg = account[i:i + 400]
assert "validate = MU.nickname_width_ok" in seg, "账号管理昵称字段没有加长度校验"

toolbar = read("xread/xreadui/reader_toolbar.lua")
ok_nick = toolbar.count('nickname_label or "", enabled = true, text_align = "center", bold = true, multiline = true')
all_nick = toolbar.count('nickname_label or "", enabled = true')
assert ok_nick == 2 and ok_nick == all_nick, \
    f"阅读工具栏昵称条目没有全部开启 multiline（{ok_nick}/{all_nick}）"

layout = read("xread/home/layout.lua")
assert "and .32 or .22" in layout, "首页昵称宽度上限没有按长短分档放宽"
assert "account_natural" in layout, "首页没有取昵称自然宽度"

print("contracts_301=1")
PY
[ "$?" -eq 0 ] || fail "0.6.301 昵称静态契约未通过"

# 运行时：宽度判据边界（10 汉字=20 单位 OK，11 汉字不良；20 英文字符 OK，21 不良）
UNIT=/tmp/xread_nick_unit
rm -rf "$UNIT"; mkdir -p "$UNIT/xread/core"
cat > "$UNIT/gettext.lua" <<'EOF'
return function(s) return s end
EOF
# util.lua 现在 require("xread.core.err")，桩跟着落到 core/
cat > "$UNIT/xread/core/err.lua" <<'EOF'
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
ln -sfn "$PLUGIN_SRC/xread/xreadui" "$UNIT/xread/xreadui"
cat > "$UNIT/run.lua" <<'EOF'
local U = require("xread.xreadui.util")
local function eq(got, want, name)
    if got ~= want then print("UNIT FAIL " .. name .. " got=" .. tostring(got) .. " want=" .. tostring(want)); os.exit(1) end
    print("UNIT OK " .. name)
end
eq(U.display_width("十个汉字十个汉字嗨呀"), 20, "10cjk=20")
eq(U.display_width("abcdefghijklmnopqrst"), 20, "20ascii=20")
eq(U.nickname_width_ok("十个汉字十个汉字嗨呀"), true, "10cjk_ok")
eq(U.nickname_width_ok("十个汉字十个汉字嗨呀啊"), false, "11cjk_reject")
eq(U.nickname_width_ok("abcdefghijklmnopqrst"), true, "20ascii_ok")
eq(U.nickname_width_ok("abcdefghijklmnopqrstu"), false, "21ascii_reject")
eq(U.nickname_width_ok("abc十个汉字"), true, "mixed_ok")
eq(U.display_width("\239\191\189"), 2, "replacement_char_wide")
print("UNIT PASS")
EOF
( cd "$UNIT" && /opt/koreader/lib/koreader/luajit -e 'package.path="/tmp/xread_nick_unit/?.lua;/tmp/xread_nick_unit/?/init.lua;"..package.path' run.lua ) >"$RUN_DIR/159_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/159_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "昵称宽度判据单元未通过（见 159_unit.log）"
grep -q "UNIT PASS" "$RUN_DIR/159_unit.log" || fail "单元未输出 UNIT PASS"

case_finish
