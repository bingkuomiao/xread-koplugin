#!/bin/bash
# TC-201 0.7.48 检查更新单弹窗 + 三段式按钮整段高亮
# 背景：
#   1) 点「检查更新」过去先弹进度卡、再关掉重开结果卡，用户看到两次弹窗；
#   2) 0.7.48 统一要求：三段式弹窗的按钮文字垂直居中，且按下黑底白字区域
#      横向/竖向铺满整个第三段——单按钮铺满整行，双按钮以竖线为界各铺半区。
# 验收：
#   1) 检查更新过程卡与结果/确认卡复用同一个 Card（setContent 原地更新）；
#   2) 单按钮宽度 = 卡片内宽（左右边框之间），上下紧贴横线与底边；
#   3) 双按钮等分整行，文字中心与按钮中心一致（垂直居中）。
CASE_ID="201_dialog_polish"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-201 检查更新单弹窗与按钮样式统一"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

dialog = read("xread/panels/dialog_card.lua")
assert "function Card:setContent(opts)" in dialog, "Card 缺少原地 setContent 接口"
assert "box:setContent" in read("xread/menus/update.lua"), "检查更新未原地更新卡片"
assert "local action_w = self.card_w" in dialog, "按钮未铺满卡片内宽（第三段整行）"
assert "Screen:scaleBySize(ACTION_H)" in dialog, "第三段未使用压低后的目标高度"
assert "bottom_fill" in dialog, "压低第三段后未回填正文区以保持弹窗总高度"
assert "CenterContainer:new{" in dialog and "self._tw" in dialog, "按钮文字未做垂直水平居中"
assert "math.floor(inner_w / 2)" not in dialog, "单按钮仍缩成半宽"
assert "background = nil" in dialog and "paintRoundedRect" in dialog, "三段式弹窗按钮区仍铺满直角白底，未保留下方圆角"
assert "corner_radius = math.max(0, m.radius - m.border)" in dialog, "按钮按下黑底未按卡片圆角裁剪"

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
card_w, btn_w = int(kv["card_w"]), int(kv["btn_w"])
if card_w <= 0 or btn_w != card_w:
    print(f"FAIL single button not full row: btn_w={btn_w} card_w={card_w}"); sys.exit(1)
if int(kv["row_x"]) != 0:
    print(f"FAIL single button row_x={kv['row_x']}"); sys.exit(1)
if int(kv["center_diff"]) > 2:
    print(f"FAIL single button screen center diff={kv['center_diff']}"); sys.exit(1)
if int(kv["top_gap"]) != 0 or int(kv["bottom_gap"]) != 0:
    print(f"FAIL single button not filling third segment: top={kv['top_gap']} bottom={kv['bottom_gap']}"); sys.exit(1)
if int(kv["btn_h"]) != int(kv["action_h"]) or int(kv["action_h"]) <= 0:
    print(f"FAIL single button height: btn_h={kv['btn_h']} action_h={kv['action_h']}"); sys.exit(1)
if int(kv["action_h"]) >= int(kv["base_h"]) + 2 * int(kv["pad"]):
    print(f"FAIL action segment not lowered: action_h={kv['action_h']} base_h={kv['base_h']} pad={kv['pad']}"); sys.exit(1)
if int(kv["action_h"]) != 100:
    print(f"FAIL action segment height not 100px: action_h={kv['action_h']}"); sys.exit(1)
if int(kv["text_dy"]) > 2:
    print(f"FAIL button text not vertically centered: text_dy={kv['text_dy']}"); sys.exit(1)

double = one(r"dialog_polish double (.*)", "double line")
dkv = dict(re.findall(r"(\w+)=(-?\d+|\w+)", double))
print("double:", double)
card2, w1, w2 = int(dkv["card_w"]), int(dkv["w1"]), int(dkv["w2"])
if w1 + w2 != card2 or abs(w1 - w2) > 1 or int(dkv["row_x"]) != 0:
    print(f"FAIL double buttons not equal-width full row: w1={w1} w2={w2} card={card2} row_x={dkv['row_x']}"); sys.exit(1)
if int(dkv["top_gap"]) != 0 or int(dkv["bottom_gap"]) != 0:
    print(f"FAIL double buttons not filling third segment: top={dkv['top_gap']} bottom={dkv['bottom_gap']}"); sys.exit(1)
if int(dkv["half_center_diff"]) > 2:
    print(f"FAIL double button half not centered: diff={dkv['half_center_diff']}"); sys.exit(1)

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