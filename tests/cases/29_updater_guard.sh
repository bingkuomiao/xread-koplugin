#!/bin/bash
# TC-29 升级器版本裁决与装包防线（0.6.198）
# 背景：xread/menus/updater.lua（765 行）是唯一会替换用户已装插件的模块，回归长期空白。
#       用例在 /tmp 沙箱里造三种包，绝不动真实插件目录：
#         旧包（0.0.1）                  → 必须拒绝（「不高于本地」）
#         包名 0.6.100 / 包内 0.6.199    → 必须拒绝（「不符」，防放错包）
#         含 ../../ 穿越条目的包         → 安装可以成功，但穿越文件绝不能落到 /tmp 根
# 步骤：py 造包 → XREAD_UPDATER_ROOT/OLD/GOOD/TRAV 传给首页 flow=updater_guard_unit
# 断言：newer1=true newer2=false newer3=true old_rej=true name_rej=true trav_ok=true escaped=false verdict=PASS
CASE_ID="29_updater_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-29 升级器版本裁决与装包防线"

ROOT=/tmp/xr_updater_root
PKGS=/tmp/xr_updater_pkgs
rm -rf "$ROOT" "$PKGS"
mkdir -p "$ROOT" "$PKGS"
rm -f /tmp/xr_updater_evil.lua
cat > "$ROOT/$(xread_rel _meta)" <<'EOF'
return { fullname = "unit", version = "0.0.1" }
EOF

python3 - <<'PY'
import zipfile
import xread_contract as C

def mk(path, ver, extra=()):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("xread.koplugin/" + C.MODULES["_meta"],
                   'return { fullname = "unit", version = "%s" }\n' % ver)
        for name, body in extra:
            z.writestr(name, body)

mk("/tmp/xr_updater_pkgs/old.zip", "0.0.1")
mk("/tmp/xr_updater_pkgs/good.zip", "0.6.199",
   [("xread.koplugin/" + C.MODULES["core/context"], "return {}\n")])
mk("/tmp/xr_updater_pkgs/trav.zip", "0.6.199",
   [("xread.koplugin/../../xr_updater_evil.lua", "pwn\n")])
print("pkgs ready")
PY

export XREAD_UPDATER_ROOT="$ROOT/"
export XREAD_UPDATER_OLD="$PKGS/old.zip"
export XREAD_UPDATER_GOOD="$PKGS/good.zip"
export XREAD_UPDATER_TRAV="$PKGS/trav.zip"

emu_start "home" "updater_guard_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "updater_guard_unit" 150
emu_settle 3
assert_no_fatal

line=$(grep -m1 'updater_guard_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 updater_guard_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'newer1=true'  || fail "0.6.199 > 0.6.198 判错"
    echo "$line" | grep -q 'newer2=false' || fail "0.6.198 > 0.6.199 判错（反向比较没拦住）"
    echo "$line" | grep -q 'newer3=true'  || fail "0.6.10 > 0.6.9 判错（多位数按字典序比了）"
    echo "$line" | grep -q 'old_rej=true' || fail "旧版本包没有被拒绝"
    echo "$line" | grep -q 'name_rej=true' || fail "包名与包内版本不符没有被拒绝"
    echo "$line" | grep -q 'trav_ok=true' || fail "带穿越条目的包安装本身失败（应只跳过该条目）"
    echo "$line" | grep -q 'escaped=false' || fail "包内 ../ 条目写出了沙箱目录（路径穿越未被拦住）"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

if [ -f /tmp/xr_updater_evil.lua ]; then
    fail "穿越文件真的落在了 /tmp/xr_updater_evil.lua"
fi

# 0.6.259 静态：装包被拒的原因必须是原文（「不高于本地」「与包内版本不符」）。
# pcall 收口成 guard 后，guard 的第二个返回值变成 E 号；若再 error(那个值)，
# 用户装错包时只会看到 "ED0007"，看不出为什么被拒。这两处必须走 guardText。
UPD="$(xread_src menus/updater)"
UPD_PKG="$(xread_src menus/updater_package)"
UPD_ALL=$(cat "$UPD" "$UPD_PKG")
grep -q 'okall, changed, skipped = guard(function()' <<<"$UPD_ALL" \
    && fail "装包失败原因又退回 E 号（应走 guardText 取原文）"
grep -q 'guardText(function()' <<<"$UPD_ALL" || fail "updater 缺少 guardText 原文出口"
grep -q 'function Err.safe_text' "$(xread_src core/err)" || fail "err.lua 缺少 safe_text"

case_finish
emu_stop
