#!/bin/bash
# TC-211 0.7.72 真机反馈契约
# ① 升级/设置弹窗结构重建（setContent/hideButtons）用 panel_mode 清底；高频 setText 保持 ui；
# ② 弹窗上屏/关闭沿用 Card 的 panel_mode；
# ③ 0.7.73 起 Kindle 锁屏/霍尔传感器支持已完全回退，插件不再引用相关开关。
CASE_ID="211_0772_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-211 0.7.72 升级弹窗清底与霍尔传感器回退契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

card = read("xread/uikit/dialog_card.lua")
assert "self._xread_refresh_mode = Repaint.panel_mode()" in card, "Card 未记录 panel_mode"
assert 'Repaint.setDirty("all", mode or "ui", rect)' in card, "Card 重建未支持可配置模式"
set_content = card[card.index("function Card:setContent"):card.index("function Card:setText")]
assert "Repaint.panel_mode()" in set_content, "setContent 未用 panel_mode 清底"
hide_btn = card[card.index("function Card:hideButtons"):card.index("function Card:_tapAt")]
assert "Repaint.panel_mode()" in hide_btn, "hideButtons 未用 panel_mode 清底"
set_text = card[card.index("function Card:setText"):card.index("function Card:buttonCenter")]
assert 'Repaint.panel_mode()' in set_text and '"ui"' in set_text, "setText 未按高度变化切换清底模式"

mb = read("xread/panels/message_box.lua")
assert "show_mode = box._xread_refresh_mode" in mb, "MessageBox 上屏未沿用 Card 模式"
assert "repaint_mode = box._xread_refresh_mode" in mb, "MessageBox 清底未沿用 Card 模式"
assert mb.count("repaint_mode = box._xread_refresh_mode") == 2, "toast 通道未沿用 Card 模式"
pt = read("xread/panels/progress_toast.lua")
assert "show_mode = card._xread_refresh_mode" in pt, "ProgressToast 上屏未沿用 Card 模式"
assert "repaint_mode = card._xread_refresh_mode" in pt, "ProgressToast 清底未沿用 Card 模式"

main = read("main.lua")
for token in ("ensureKindleCoverEvents", "kindle_cover", "kindle_hall_effect_sensor_enabled",
              "onToggleHallSensor", "hasHallSensor"):
    assert token not in main, "main.lua 仍残留 Kindle 锁屏/霍尔代码: %s" % token

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/uikit/dialog_card.lua", "xread/panels/message_box.lua",
            "xread/panels/progress_toast.lua", "main.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0772_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.72 契约未通过"

case_finish
