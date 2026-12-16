#!/bin/bash
# TC-201 0.7.39 检查更新单弹窗 + 三段式按钮样式统一
# 背景：
#   1) 点「检查更新」过去先弹进度卡、再关掉重开结果卡，用户看到两次弹窗；
#   2) 三段式弹窗按钮按下反色：单按钮铺满整行黑条过长；按钮行贴着上方横线、
#      下方却留卡片 padding，反色块看起来不垂直居中。
# 验收：
#   1) 检查更新过程卡与结果/确认卡复用同一个 Card（setContent 原地更新）；
#   2) 单按钮宽度 ≤ 内容区一半且水平居中；按钮行上下留白相等；
#   3) 双按钮仍等分整行，确认卡原地切换出「忽略/升级」。
CASE_ID="201_dialog_polish"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-201 检查更新单弹窗与按钮样式统一"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

dialog = read("xread/ui/dialog_card.lua")
assert "function Card:setContent(opts)" in dialog, "Card 缺少原地 setContent 接口"
assert "box:setContent" in read("xread/menus/update.lua"), "检查更新未原地更新卡片"
assert "math.floor(inner_w / 2)" in dialog, "单按钮未限制为内容区一半宽度"
segment = dialog[dialog.index("-- 槽位③ actions"):dialog.index("local content_h = content:getSize().h")]
assert "local action_gap = self.pad" in segment, "按钮行缺少与卡片 padding 对称的上方留白"
assert "self._btn_row_x = math.max(0, math.floor((inner_w - row_w) / 2))" in segment, \
    "按钮行未按实际宽度水平居中"

update = read("xread/menus/update.lua")
seg = update[update.index("function XRead:checkForUpdateInteractive"):update.index("function XRead:confirmUpdate")]
assert "ProgressToast.show" not in seg, "检查更新仍先弹独立进度卡"
assert "MessageBox.show{" in seg, "检查更新过程卡未走统一 MessageBox"
assert "box:setContent{" in seg, "检查更新结果卡未原地 setContent"
assert "function XRead:confirmUpdate(existing_box)" in update, "confirmUpdate 未支持复用已有卡片"
assert "can_reuse" in update and "existing_box" in update, "确认卡未复用检查更新卡片"
print("static_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.39 弹窗静态契约未通过"

emu_start "home" "dialog_btn_polish"
emu_wait_mark "flow=dialog_btn_polish done" 150
emu_settle 2
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
def one(pattern, label):
    m = re.findall(pattern, log)
    if not m:
        print("FAIL missing", label); sys.exit(1)
    return m[-1]

single = one(r"dialog_polish single (.*)", "single line")
kv = dict(re.findall(r"(\w+)=(-?\d+|\w+)", single))
print("single:", single)
if kv.get("reuse") != "true":
    print("FAIL single card not reused"); sys.exit(1)
inner_w, btn_w = int(kv["inner_w"]), int(kv["btn_w"])
gap, pad = int(kv["gap"]), int(kv["pad"])
if inner_w <= 0 or btn_w > (inner_w // 2) + 1:
    print(f"FAIL single button too wide: btn_w={btn_w} inner_w={inner_w}"); sys.exit(1)
if int(kv["row_x"]) != (inner_w - btn_w) // 2:
    print(f"FAIL single button not centered: row_x={kv['row_x']}"); sys.exit(1)
if int(kv["center_diff"]) > 2:
    print(f"FAIL single button screen center diff={kv['center_diff']}"); sys.exit(1)
if gap != pad or int(kv["bottom_gap"]) != pad:
    print(f"FAIL button bar not vertically symmetric: gap={gap} bottom={kv['bottom_gap']} pad={pad}"); sys.exit(1)

double = one(r"dialog_polish double (.*)", "double line")
dkv = dict(re.findall(r"(\w+)=(-?\d+|\w+)", double))
print("double:", double)
inner2, w1, w2 = int(dkv["inner_w"]), int(dkv["w1"]), int(dkv["w2"])
if w1 + w2 != inner2 or abs(w1 - w2) > 1 or int(dkv["row_x"]) != 0:
    print(f"FAIL double buttons not equal-width full row: w1={w1} w2={w2} inner={inner2} row_x={dkv['row_x']}"); sys.exit(1)
if int(dkv["gap"]) != int(dkv["pad"]):
    print("FAIL double button bar gap asymmetry"); sys.exit(1)

confirm = one(r"dialog_polish confirm (.*)", "confirm line")
ckv = dict(re.findall(r"(\w+)=(\S+)", confirm))
print("confirm:", confirm)
if ckv.get("reuse") != "true":
    print("FAIL confirm card not reused"); sys.exit(1)
if ckv.get("btns") != "2:忽略|升级":
    print(f"FAIL confirm buttons wrong: {ckv.get('btns')}"); sys.exit(1)
print("verdict=PASS")
PY
[ "$?" -eq 0 ] || fail "对话框按钮样式/单弹窗运行验收未通过"

case_finish
emu_stop