#!/bin/bash
# TC-331 0.8.115 真机反馈：三段式弹窗统一尺寸与原地更新（问题1/2已回退）
CASE_ID="331_08115_night_and_dialog_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-331 0.8.115 三段式弹窗契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
C = __import__("xread_contract")
def read(rel): return C.read_text(rel, root)

dc = read("uikit/dialog_card")
for token in (
    "local CARD_H = 216",
    "function Card:_replaceBodyInPlace(new_body, new_body_h)",
    "function Card:_rebuildActionInPlace(action_h)",
    "Repaint.setDirty(self, \"ui\", region)",
    "function Card:setContent(opts)",
):
    assert token in dc, "dialog_card 缺少统一尺寸/原地更新契约: %s" % token
assert dc.count("color = C_LINE") >= 4, "三段式弹窗仍存在未改黑的分割线"
for line in (
    "body[#body + 1] = Divider:new{\n            width = inner_w, height = self.div_h, color = C_LINE,",
    "actions[#actions + 1] = Divider:new{\n        width = action_w, height = self.div_h, color = C_LINE,",
    "local vl = Divider:new{ width = self.div_h, height = action_h, color = C_LINE }",
):
    assert line in dc, "三段式弹窗横向/纵向分割线未显式改黑"
assert "CenterContainer:new{\n            dimen = Geom:new{ w = inner_w, h = math.max(1, body_area_h) }," in dc, \
    "正文未放入固定高度中间槽位做垂直居中"
assert "_rebuildActionInPlace" in dc[dc.index("function Card:setContent"):dc.index("function Card:setText")], \
    "setContent 未原地更新底部按钮"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/dialog_card", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08115_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.115 静态契约未通过"

emu_start "home" "dialog_unified_feedback"
emu_wait_mark "flow=dialog_unified_feedback done" 150
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.findall(r"dialog_unified h=(-?\d+)/(-?\d+)/(-?\d+) w=(-?\d+)/(-?\d+)/(-?\d+) y=(\S+)/(\S+)/(\S+) frame_reuse=(\w+) holder_reuse=(\w+) center=(-?\d+)/(-?\d+)/(-?\d+)", log)
if not m:
    print("FAIL missing dialog_unified line"); sys.exit(1)
h1, h2, h3, w1, w2, w3, y1, y2, y3, fr, hr, c1, c2, c3 = m[-1]
print("dialog_unified:", m[-1])
if not (int(h1) > 0 and h1 == h2 == h3):
    print(f"FAIL dialog heights differ: {h1}/{h2}/{h3}"); sys.exit(1)
if not (int(w1) > 0 and w1 == w2 == w3):
    print(f"FAIL dialog widths differ: {w1}/{w2}/{w3}"); sys.exit(1)
if not (y1 == y2 == y3):
    print(f"FAIL dialog positions differ: {y1}/{y2}/{y3}"); sys.exit(1)
if fr != "true" or hr != "true":
    print(f"FAIL setContent redrew popup frame/holder: frame={fr} holder={hr}"); sys.exit(1)
for c in (c1, c2, c3):
    if not (0 <= int(c) <= 1):
        print(f"FAIL body not vertically centered: center={c1}/{c2}/{c3}"); sys.exit(1)
print("verdict=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.115 三段式弹窗统一尺寸/原地更新运行验收未通过"

case_finish
emu_stop