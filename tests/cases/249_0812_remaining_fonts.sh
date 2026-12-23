#!/bin/bash
# TC-249 0.8.21：同类页字号补齐（设置/地址管理/账号表单/阅读记录）
CASE_ID="249_0812_remaining_fonts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-249 0.8.21 同类页字号补齐"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

settings = read("xread/menus/settings.lua")
for needle in (
    'local face_title = Font:getFace("cfont", 24)',
    'local face_group = Font:getFace("cfont", 17)',
    'local face_row = Font:getFace("cfont", 19)',
    'local face_value = Font:getFace("cfont", 18)',
    'local face_hint = Font:getFace("smallinfofont", 14)',
    'local face_desc = Font:getFace("cfont", 15)',
):
    assert needle in settings, "设置页字号未放大: %s" % needle

server = read("xread/menus/server.lua")
for needle in (
    'local face_title = Font:getFace("cfont", 24)',
    'local face_row = Font:getFace("cfont", 19)',
    'local face_hint = Font:getFace("smallinfofont", 14)',
    'local row_h = Screen:scaleBySize(48)',
):
    assert needle in server, "书架管理字号未放大: %s" % needle

form = read("xread/panels/form_panel.lua")
for needle in (
    'face_title = Font:getFace("cfont", 24)',
    'face_row = Font:getFace("cfont", 19)',
    'face_hint = Font:getFace("smallinfofont", 14)',
):
    assert needle in form, "表单面板字号未放大: %s" % needle

stats = read("xread/book/reading_stats.lua")
for needle in (
    'face = Font:getFace("tfont", scaled(19))',
    'face = Font:getFace("cfont", scaled(14))',
    'face = Font:getFace("tfont", scaled(26))',
    'face = Font:getFace("cfont", scaled(12))',
    'face = Font:getFace("cfont", scaled(13))',
):
    assert needle in stats, "阅读记录字号未放大: %s" % needle

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/settings.lua", "xread/menus/server.lua",
            "xread/panels/form_panel.lua", "xread/book/reading_stats.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0812_remaining_fonts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 同类页字号契约未通过"

case_finish