#!/bin/bash
# TC-213 0.7.74 真机反馈契约
# ① 「我的网络」/InfoPanel 点 ✕ 必须真正关闭面板：
#    0.7.66 用 MessageBox(DialogCard) 的 ✕ 会 close；0.7.70 改走 InfoPanel(Modal) 后，
#    ✕ 是 CloseButton，其 onTap 调回调后 return true 吞掉 tap，Modal 全屏 onTap
#    (request_close) 收不到；wifi spec 无 on_close，面板滞留吞掉所有点击 → 卡死只能重启。
#    修复：InfoPanel 的 on_close 回调在业务回调后，若 widget 仍在屏则兜底 Repaint.close。
# ② 版本号推进到 0.7.74。
CASE_ID="213_0774_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-213 0.7.74 InfoPanel 点✕卡死修复与版本号契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    return (root / rel).read_text(encoding="utf-8")

info = read("xread/ui/info_panel.lua")

# 根因前提：CloseButton 的 onTap 调 callback 后 return true 吞掉 tap
uc = read("xread/ui/ui_common.lua")
cbtn = uc[uc.index("function CloseButton:onTap()"):]
assert "self.callback()" in cbtn and "return true" in cbtn, "CloseButton 未吞掉 tap（根因前提变化）"

# 修复：on_close 回调在业务回调后兜底真正关闭 widget
show = info[info.index("function InfoPanel:show()"):info.index("function InfoPanel:row(")]
assert "self.dialog = nil" in show, "on_close 未清 dialog 引用"
assert "if on_close then on_close() end" in show, "业务 on_close 未调用"
assert "UIManager:isWidgetShown(dialog)" in show, "InfoPanel 未检查 dialog 是否仍在屏"
assert "Repaint.close(dialog)" in show, "InfoPanel 的 on_close 未兜底关闭面板"
assert show.index("if on_close then on_close() end") < show.index("UIManager:isWidgetShown(dialog)"), \
    "兜底关闭必须在业务回调之后（业务已关则跳过，不重复 close）"

# 回归：原地改字仍用 panel_mode + 区域（本轮连闪修复不被回退）
assert "Repaint.setDirty(d, Repaint.panel_mode(), rect)" in info, "InfoPanel 原地改字回归了整屏 ui"

# 版本号
meta = read("_meta.lua")
assert 'version = "0.7.76"' in meta, "版本号未推进到 0.7.76"

# 语法
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/ui/info_panel.lua", "xread/ui/ui_common.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0774_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.74 契约未通过"

case_finish
