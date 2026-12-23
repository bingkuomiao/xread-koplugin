#!/bin/bash
# TC-262 0.8.24 架构收敛第十三批：XRead 瘦身（172→168）、死方法清理、panels→uikit 棘轮收紧
CASE_ID="262_0824_arch_batch13"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-262 0.8.24 架构收敛第十三批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

# 1) 书内偏好 getter/setter 不再挂在 XRead 上；面板与 feature 各自内联同口径读取
book_panel = read("xread/panels/book_settings_panel.lua")
book_feat = read("xread/feature/feature_book_settings.lua")
for name in ("paraIndentEnabled", "fontBoldEnabled", "zhMode", "syncOnExitEnabled",
             "saveZhConvertSetting", "applyZhConvert"):
    assert f"function XRead:{name}(" not in book_feat and f"function XRead:{name}(" not in book_panel, f"{name} 仍是 XRead 方法"
for pat in ("self:paraIndentEnabled()", "self:fontBoldEnabled()", "self:zhMode()",
            "self:syncOnExitEnabled()", "self:saveZhConvertSetting("):
    assert pat not in book_panel and pat not in book_feat, f"残留旧方法调用 {pat}"
assert "local function paraIndentOn(p)" in book_panel, "面板未内联段落缩进读取"
assert "local function fontBoldOn(p)" in book_panel, "面板未内联加粗读取"
assert "local function zhMode(p)" in book_panel and "local function setZhMode(p, key)" in book_panel, "面板未内联简繁读取/写入"
assert "local function syncExitOn(p)" in book_panel, "面板未内联退出同步读取"
assert "local function paraIndentEnabled(p)" in book_feat and "local function fontBoldEnabled(p)" in book_feat, "feature 未内联偏好读取"
assert "local function zhMode(p)" in book_feat and "local function syncOnExitEnabled(p)" in book_feat, "feature 未内联简繁/退出同步读取"
assert "applyZhConvert" not in book_feat, "死方法 applyZhConvert 未删除"

# 2) 工具栏内部回调下沉为模块局部函数，不再占用 XRead 方法位
rt = read("xread/reader/reader_toolbar_ui.lua")
assert "local function buildMiuiToolbarOptions(self, book, chapters, index, font_size)" in rt, "buildMiuiToolbarOptions 未下沉"
assert "local function openReaderToc(self)" in rt, "openReaderToc 未下沉"
assert "function onReaderTapZone(self, ges, act)" in rt and "function onReaderFooterGuard(self, ges)" in rt, "点按/页脚回调未下沉"
for name in ("buildMiuiToolbarOptions", "openReaderToc", "onReaderTapZone", "onReaderFooterGuard"):
    assert f"function XRead:{name}(" not in rt, f"{name} 仍是 XRead 方法"
    assert not re.search(r"self:" + re.escape(name) + r"\s*\(", rt), f"{name} 仍有 self: 悬空调用"

# 3) 死方法 / 死导出 / 未使用依赖清理
assert "function XRead:debugLogEnabled(" not in read("xread/core/settings_log.lua"), "debugLogEnabled 未删除"
assert "function XRead:memGuardTick(" not in read("main.lua"), "memGuardTick 未删除"
assert "guard_tick" not in read("xread/feature/feature_mem_guard.lua"), "guard_tick 死导出未删除"
assert 'local Repaint = require("xread.uikit.repaint")' not in read("xread/panels/progress_toast.lua"), "progress_toast 未使用 require 未删除"

# 4) 棘轮与矩阵同步收紧
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58, "58 依赖边棘轮未收紧到 675"
assert 'BASELINE["xread_methods_max"]' in t58, "58 XRead 方法棘轮未收紧到 159"
t243 = (root / "tests/cases/243_0800_architecture_bounds.sh").read_text(encoding="utf-8")
assert '"panels_to_uikit_max"' in t243, "243 panels→uikit 棘轮未收紧到 19"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/core/settings_log.lua", "xread/panels/progress_toast.lua",
            "xread/panels/book_settings_panel.lua", "xread/feature/feature_book_settings.lua",
            "xread/feature/feature_mem_guard.lua", "xread/reader/reader_toolbar_ui.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch13_0824=1 xread_methods<=168 edges<=676 panels_uikit<=19")
PY
[ "$?" -eq 0 ] || fail "0.8.24 架构收敛第十三批契约未通过"

case_finish