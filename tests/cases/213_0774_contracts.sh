#!/bin/bash
# TC-213 0.7.74 真机反馈契约
# ① 「我的网络」/InfoPanel 点 ✕ 必须真正关闭面板：
#    0.7.66 用 MessageBox(DialogCard) 的 ✕ 会 close；0.7.70 改走 InfoPanel(Modal) 后，
#    ✕ 是 CloseButton，其 onTap 调回调后 return true 吞掉 tap，Modal 全屏 onTap
#    (request_close) 收不到；wifi spec 无 on_close，面板滞留吞掉所有点击 → 卡死只能重启。
#    0.7.79 起统一为 FormPanel 式业务自关：InfoPanel 把 dialog 传给 on_close(dialog)，
#    业务层自行 Repaint.close(dialog)；组件层不再兜底。Modal 层通用兜底保留。
# ② 版本号推进到 0.7.79。
CASE_ID="213_0774_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-213 0.7.74 InfoPanel 点✕卡死修复与版本号契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

info = read("xread/panels/info_panel.lua")

# 根因前提：CloseButton 的 onTap 调 callback 后 return true 吞掉 tap
uc = read("xread/uikit/ui_common.lua")
cbtn = uc[uc.index("function CloseButton:onTap()"):]
assert "self.callback()" in cbtn and "return true" in cbtn, "CloseButton 未吞掉 tap（根因前提变化）"

# 0.7.79：关闭方式统一为业务自关，组件层不再兜底
show = info[info.index("function InfoPanel:show()"):info.index("function InfoPanel:row(")]
assert "self.dialog = nil" in show, "on_close 未清 dialog 引用"
assert "if on_close then on_close(dialog) end" in show, "业务 on_close 未以 dialog 为参数调用"
assert "UIManager:isWidgetShown(dialog)" not in show, "InfoPanel 组件层仍残留兜底"
assert "if on_close then on_close() end" not in show, "旧无参 on_close 调用未移除"

wifi = read("xread/panels/wifi_info.lua")
assert "on_close = function(d)" in wifi and "Repaint.close(d)" in wifi, \
    "我的网络未按业务自关模式传 on_close"

# 回归：原地改字仍用 panel_mode + 区域（本轮连闪修复不被回退）
assert "Repaint.setDirty(d, Repaint.panel_mode(), rect)" in info, "InfoPanel 原地改字回归了整屏 ui"

# 版本号
meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

# 语法
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/panels/info_panel.lua", "xread/uikit/ui_common.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0774_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.74 契约未通过"

case_finish
