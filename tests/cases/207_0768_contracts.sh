#!/bin/bash
# TC-207 0.7.68 真机三问题修复契约
# 背景（PW3 真机逐帧核对）：
#   1) 首页/正文点按钮先闪黑屏：弹层 show 前整屏 baseline full、show 后 commit full、
#      关窗固定 full、进度卡关窗再补一次 after full（连闪两下）、卡片高度一变就 full；
#   2) 下载进度弹窗首帧残影：show 用 0/0 建卡后同 tick 被 update 的局部刷新顶掉，
#      且读到旧进程残留的进度文件（首帧 31%）；
#   3) 同一本书被点两次下载：进度卡可点外关闭 + 没有「导出中」互斥，两个导出进程
#      共用 <stem>.exportprog/.exportres 和同一个 .tmp/成品文件互相删覆盖。
# 验收：
#   1) Modal/Overlay 默认不再整屏 full（ui 上屏），Repaint.close 默认 ui，
#      ProgressToast 关窗只刷一次（无 Repaint.after），Card 重建只刷卡片区域；
#   2) 进度卡 dismissable=false 且返回键不可收卡；下载建卡前读真实进度且
#      last_done 以初始进度为起点（不再同 tick 覆盖）；
#   3) 下载单飞锁（active_exports）+ 进度/结果文件名带 task_id、只由拥有者清理。
CASE_ID="207_0768_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-207 0.7.68 刷新收敛与下载单飞锁契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def code(s):
    # 去掉整行注释内容（Lua -- 之后），只看真实代码
    return "\n".join(line.split("--")[0] for line in s.splitlines())

# ---------- 1) 刷新收敛 ----------
modal = read("xread/uikit/modal.lua")
assert "baseline = opts.full_baseline == true" in modal, "Modal 仍默认 show 前整屏 baseline full"
assert "local panel_mode = opts.show_mode or Repaint.panel_mode()" in modal, "Modal 未按 panel_mode 上屏"
assert "d._xread_refresh_mode = panel_mode" in modal, "Modal 未记录面板刷新模式"
assert "show_mode = panel_mode" in modal, "Modal 未用 panel_mode 上屏"
assert "Repaint.after(" not in code(modal), "Modal 关闭仍在补 Repaint.after 整屏 full"

overlay = read("xread/uikit/overlay.lua")
assert "if opts.commit ~= false then Repaint.commit() end" not in overlay, "Overlay show 后仍默认整屏 full commit"
assert "Repaint.resume_deferred()" in overlay, "Overlay 未解冻 defer 关闭（会由 watchdog 补整屏 full）"
assert 'if opts.show_mode == nil then opts.show_mode = opts.repaint_mode or "ui" end' in overlay, "Overlay 未默认 ui 上屏"
assert 'UIManager:show(widget, opts.show_mode, show_dimen)' in overlay, "Overlay show 未走可配置刷新模式"

repaint = read("xread/uikit/repaint.lua")
assert "function M.panel_mode()" in repaint, "Repaint 缺少 panel_mode"
assert "UIManager:close(widget, close_mode, region)" in repaint, "Repaint.close 未走可配置刷新模式"
assert "widget._xread_refresh_mode" in repaint, "Repaint.close 未沿用面板记录模式"
assert "function M.resume_deferred()" in repaint, "Repaint 缺少 resume_deferred"

toast = read("xread/panels/progress_toast.lua")
assert "dismissable = false" in toast, "进度卡仍可点外关闭"
assert "block_back = true" in toast, "进度卡返回键仍可收卡"
assert "Repaint.after(" not in code(toast), "ProgressToast 关窗仍补 Repaint.after（连闪两下）"

card = read("xread/uikit/dialog_card.lua")
redraw = card[card.index("function Card:_redrawAfterRebuild"):card.index("function Card:setContent")]
assert '"full"' not in redraw, "Card 重建仍会用整屏 full"
assert 'Repaint.setDirty("all", mode or "ui", rect)' in code(redraw), "Card 重建未按卡片区域可配置刷新"
assert 'Repaint.setDirty("all", mode or "ui", rect)' in redraw, "Card 重建未按卡片区域可配置刷新"
assert "self._card_rect" in card, "Card 未记录卡片矩形"
assert "old_rect = self._card_rect" in card, "setText/setContent 未带旧矩形（变矮残影）"
assert "if self.block_back then return true end" in card, "Card:onClose 未拦截进度卡返回键"

rt = read("xread/reader/reader_toolbar_ui.lua")
qi = rt.index('channel = "quick_panel"')
qpanel = rt[qi - 300:qi + 400]
assert 'Repaint.setDirty(panel, "full")' not in rt, "正文快捷面板仍显式整屏 full"
assert 'baseline = true' not in qpanel, "正文快捷面板仍 baseline 整屏 full"
assert 'show_mode = "ui"' in qpanel, "正文快捷面板未改 ui 上屏"

# ---------- 2) 下载单飞锁 + 文件隔离 ----------
dl = read("xread/feature/cache/download.lua")
assert "local active_exports = {}" in dl, "缺少下载单飞锁表"
assert "download_dup_guard" in dl, "重复点下载未走互斥分支"
assert "reshowActiveExport" in dl, "重复点下载未重显现有进度卡"
assert '".exportprog." .. task_id' in dl and '".exportres." .. task_id' in dl, "进度/结果文件名未带 task_id"
assert 'stem .. ".exportprog"' not in dl and 'stem .. ".exportres"' not in dl, "仍在使用旧的共享进度/结果文件名"
assert "release_export()" in dl, "导出结束/取消/失败路径未释放单飞锁"
assert "local last_done, last_t = init_done, 0" in dl, "轮询首轮仍以 -1 起点（同 tick 覆盖首帧）"
assert "readProgressFile(prog_file)" in dl, "建卡前未读真实进度文件"
assert "download_start stem=%s task=%s init=%d/%d" in dl, "缺少下载开始验收锚点"

# 语法校验
import subprocess
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/uikit/modal.lua", "xread/uikit/overlay.lua", "xread/uikit/repaint.lua",
            "xread/panels/progress_toast.lua", "xread/uikit/dialog_card.lua",
            "xread/feature/cache/download.lua", "xread/reader/reader_toolbar_ui.lua",
            "xread/home/home_view.lua", "xread/book/book_export.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0768_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.68 契约未通过"

case_finish