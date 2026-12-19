#!/bin/bash
# TC-211 0.7.72 真机反馈契约
# ① 升级/设置弹窗结构重建（setContent/hideButtons）用 panel_mode 清底；高频 setText 保持 ui；
# ② 弹窗上屏/关闭沿用 Card 的 panel_mode；
# ③ 启动一次性关闭 0.7.70 自动开启的 Kindle 霍尔传感器（已迁移后尊重用户手动开启）。
CASE_ID="211_0772_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-211 0.7.72 升级弹窗清底与霍尔传感器回退契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    return (root / rel).read_text(encoding="utf-8")

card = read("xread/ui/dialog_card.lua")
assert "self._xread_refresh_mode = Repaint.panel_mode()" in card, "Card 未记录 panel_mode"
assert 'Repaint.setDirty("all", mode or "ui", rect)' in card, "Card 重建未支持可配置模式"
set_content = card[card.index("function Card:setContent"):card.index("function Card:setText")]
assert "Repaint.panel_mode()" in set_content, "setContent 未用 panel_mode 清底"
hide_btn = card[card.index("function Card:hideButtons"):card.index("function Card:_tapAt")]
assert "Repaint.panel_mode()" in hide_btn, "hideButtons 未用 panel_mode 清底"
set_text = card[card.index("function Card:setText"):card.index("function Card:buttonCenter")]
assert 'self:_redrawAfterRebuild(old_h, old_rect, "ui")' in set_text, "setText 未保持 ui 高频刷新"

mb = read("xread/ui/message_box.lua")
assert "show_mode = box._xread_refresh_mode" in mb, "MessageBox 上屏未沿用 Card 模式"
assert "repaint_mode = box._xread_refresh_mode" in mb, "MessageBox 清底未沿用 Card 模式"
assert mb.count("repaint_mode = box._xread_refresh_mode") == 2, "toast 通道未沿用 Card 模式"
pt = read("xread/ui/progress_toast.lua")
assert "show_mode = card._xread_refresh_mode" in pt, "ProgressToast 上屏未沿用 Card 模式"
assert "repaint_mode = card._xread_refresh_mode" in pt, "ProgressToast 清底未沿用 Card 模式"

main = read("main.lua")
assert "ensureKindleCoverEvents(self.settings)" in main, "未把插件设置传入霍尔回退"
assert "powerd:onToggleHallSensor(false)" in main, "未关闭霍尔传感器"
assert "powerd:onToggleHallSensor(true)" not in main, "仍自动开启霍尔传感器"
assert "kindle_cover_safe_072" in main and "hall sensor disabled_for_safety" in main, "缺少一次性回退标记/诊断日志"

meta = read("_meta.lua")
assert 'version = "0.7.72"' in meta, "版本号未推进到 0.7.72"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/ui/dialog_card.lua", "xread/ui/message_box.lua",
            "xread/ui/progress_toast.lua", "main.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0772_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.72 契约未通过"

case_finish
