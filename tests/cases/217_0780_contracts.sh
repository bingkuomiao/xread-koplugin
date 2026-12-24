#!/bin/bash
# TC-217 0.7.80 契约：关于本机关闭统一、检查更新单弹窗无残影、壁纸同步按钮字号
# ① 关于本机切检查更新不再用 defer，走与地址/账号/我的网络一致的 Repaint.close(dialog)。
# ② 检查更新全流程复用同一 MessageBox/Card；confirmUpdate 不再另起 MessageBox.confirm。
# ③ Card setContent 重建后同步 _xread_refresh_region；Overlay 接手 defer 时补整屏脏。
# ④ 插件管理「同步」按钮字号 17（与左侧标签 cfont 17 bold 一致）且尺寸收紧。
# ⑤ 版本号推进到 0.7.80。
CASE_ID="217_0780_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-217 0.7.80 关于本机关闭与检查更新残影修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

up = read("menus/update")
about_src = read("menus/update_about")
about = about_src[about_src.index("function api._showAboutPanel(self)"):]
close_and = about[about.index("local function close_and(fn)"):about.index("local Panel = InfoPanel.new")]
assert 'Repaint.close(dialog, "defer")' not in close_and, "关于本机仍用 defer 关闭（会产生两层弹窗/残影）"
assert "Repaint.close(dialog)" in close_and, "关于本机未走正常 Repaint.close(dialog)"

bootm = read("menus/test")
boot = bootm[bootm.index("function MenuEntries.showTestManage(self)"):]
btn = boot[boot.index("local wall_btn = SegButton:new"):boot.index("row = MB.ctl_row" if "row = MB.ctl_row" in boot else "rows[#rows + 1] = MB.card({ MB.ctl_row")]
assert 'height = seg_h' in btn, "同步按钮高度未对齐测试管理页 SegButton"
assert "scaleBySize(120)" in btn, "同步按钮宽度未对齐测试管理页 SegButton(120)"
assert 'local SegButton = SettingRows.segButton(face_seg)' in bootm and 'face_seg = Font:getFace("cfont", 17)' in bootm, "同步按钮字体未对齐测试管理页(cfont 17，0.8.11 字号放大)"
assert "MB.ctl_row(wall_label, wall_btn)" in boot, "同步按钮行未复用测试管理页 MB.ctl_row"

chk = up[up.index("function api.checkForUpdateInteractive(self)"):up.index("function api.confirmUpdate")]
assert "box:setContent{" in chk, "检查更新结果未原地复用同一张卡片"
conf = up[up.index("function api.confirmUpdate"):up.index("function api.applyUpdateFlow")]
assert "MessageBox.confirm{" not in up, "检查更新仍可能另起 MessageBox.confirm 第二张弹窗"
assert "box:setContent{" in conf, "升级确认未复用检查更新卡片"
assert "MessageBox.show{" in conf, "升级确认兜底未统一走 MessageBox.show"
assert "candidate = self._update_check_box" in conf, "未接管仍在屏的检查更新卡片"

card = read("uikit/dialog_card")
rebuild = card[card.index("function Card:_redrawAfterRebuild"):card.index("function Card:setContent")]
assert "self._xread_refresh_region = self._card_rect" in rebuild, \
    "setContent 重建后未同步关闭刷新区域（关窗残留根因）"

overlay = read("uikit/overlay")
assert "resumed_deferred = Repaint.resume_deferred() == true" in overlay, "Overlay 未记录 defer 接手状态"
assert 'if resumed_deferred and show_dimen ~= nil then' in overlay and 'old_region' in overlay \
    and 'Repaint.transition_mode()' in overlay, \
    "Overlay 接手 defer 后未按旧∪新面板矩形 + transition_mode 刷新（0.7.90 防整屏反相）"

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/update.lua", "xread/uikit/dialog_card.lua",
            "xread/uikit/overlay.lua", "xread/panels/info_panel.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0780_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.80 契约未通过"

case_finish
