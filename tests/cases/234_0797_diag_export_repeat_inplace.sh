#!/bin/bash
# TC-234 0.7.97：重复导出不重开测试管理面板（后端日志文件原地更新）
CASE_ID="234_0797_diag_export_repeat_inplace"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-234 0.7.97 重复导出不重开面板"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

test = read("xread/menus/test.lua")
for token in (
    'local need_reopen = panel_open and not backend_box and new_url ~= ""',
    "if backend_tw and new_url ~= backend_url_shown then",
    "setText(backend_tw, table.concat(wrapFixedLines(",
    '_("后端日志文件：") .. new_url, 2), "\\n"))',
    "dialog = dialog,",
    "backend = backend_tw, backend_box = backend_box,",
):
    assert token in test, "test.lua 缺少重复导出原地更新契约: %s" % token
assert "tostring(self._test_backend_url or \"\") ~= backend_url_shown" not in test, \
    "仍保留「URL 变化就关闭重开」旧判定"
assert "local function wrapFixedLines(text, max_lines)" not in test, \
    "wrapFixedLines 仍是后置 local，finish 闭包会取到 nil"
print("0797_static=1")
PY
[ "$?" -eq 0 ] || fail "0.7.97 导出原位更新静态契约未通过"

out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/xread/menus/test.lua]]); print(fn and 'OK' or e)" 2>&1)
[ "$out" = "OK" ] || fail "test.lua 语法错误: $out"

emu_start "home" "diag_export_repeat_inplace"
emu_wait_mark "flow=diag_export_repeat done" 150
emu_settle 1
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.findall(
    r"diag_export_repeat same_dialog=(\w+) old_shown=(\w+) text_changed=(\w+) has_zip=(\w+) verdict=(\w+)", log)
if not m:
    print("FAIL missing diag_export_repeat verdict"); sys.exit(1)
same, shown, changed, has_zip, verdict = m[-1]
print("diag_export_repeat:", m[-1])
if not (same == "true" and shown == "true" and changed == "true" and has_zip == "true" and verdict == "true"):
    for line in log.splitlines():
        if "diag_export_repeat" in line:
            print("  ", line.strip())
    print("FAIL repeat export reopened panel or did not update backend url in place")
    sys.exit(1)
print("verdict=PASS")
PY
[ "$?" -eq 0 ] || fail "重复导出不重开面板运行验收未通过"

case_finish
emu_stop