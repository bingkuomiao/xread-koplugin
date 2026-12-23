#!/bin/bash
# TC-288 0.8.51：目录四态高对比配色（在读/聚焦/正在下/已缓存/普通，昼夜反色后底板与状态均拉开）
CASE_ID="288_0850_catalog_colors"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-288 0.8.51 目录四态高对比配色"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
cv = read("xread/book/catalog_view.lua")
row = read("xread/book/catalog_row.lua")

states = {
    "current": ("COLOR_GRAY_5", "COLOR_WHITE", "COLOR_BLACK"),
    "focus": ("COLOR_GRAY_9", "COLOR_BLACK", "COLOR_GRAY_3"),
    "active": ("COLOR_GRAY_7", "COLOR_BLACK", "COLOR_GRAY_2"),
    "cached": ("COLOR_GRAY_B", "COLOR_BLACK", "COLOR_GRAY_7"),
    "normal": ("COLOR_WHITE", "COLOR_BLACK", "COLOR_GRAY_9"),
}
for name, (bg, fg, border) in states.items():
    token = "return Blitbuffer.%s, Blitbuffer.%s, Blitbuffer.%s" % (bg, fg, border)
    assert token in row, "目录 %s 态配色缺失: %s" % (name, token)

assert "bordersize = 1, color = border, radius = scaled(6)" in row, "目录项未统一描边"
assert "self.frame.background = Blitbuffer.COLOR_GRAY_9" in row, "聚焦态背景未切换"
assert "self.frame.color = Blitbuffer.COLOR_GRAY_3" in row, "聚焦态边框未切换"
seg = cv[cv.index("local right = FrameContainer:new{"):]
seg = seg[:seg.index("local footer_bar = Pager.footer")]
assert "background = Blitbuffer.COLOR_GRAY_D" in seg, "目录右侧底板被意外改动"

# 亮度差校验：源色在夜晚整屏反色后差值不变
vals = {
    "panel": 0xDD,
    "current": 0x55, "focus": 0x99, "active": 0x77, "cached": 0xBB, "normal": 0xFF,
}
for name in ("current", "focus", "active", "cached", "normal"):
    assert abs(vals[name] - vals["panel"]) >= 30, "%s 底色与底板色差不足" % name
ordered = [vals["current"], vals["active"], vals["focus"], vals["cached"], vals["normal"]]
for a, b in zip(ordered, ordered[1:]):
    assert b - a >= 34, "目录状态底色梯度不足: %d" % (b - a)
borders = {"current": 0x00, "focus": 0x33, "active": 0x22, "cached": 0x77, "normal": 0x99}
for name, b in borders.items():
    assert abs(b - vals[name]) >= 60, "%s 边框与自身底色差不足" % name
    assert abs(b - vals["panel"]) >= 60, "%s 边框与底板色差不足" % name

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/book/catalog_view.lua", "xread/book/catalog_row.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("catalog_colors_0850=1 states=5 borders=1 panel=0xDD")
PY
[ "$?" -eq 0 ] || fail "0.8.51 目录四态高对比配色契约未通过"

case_finish
