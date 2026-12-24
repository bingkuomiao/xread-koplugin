#!/bin/bash
# TC-154 0.6.284：只读信息卡组件 + 死代码清理的回流闸
#
# 约束：
#   1) ui/info_panel.lua 是通用只读信息卡（new/show/set_value/repaint/close），≤200 行；
#   2) 「关于本机」只声明内容，不再自己拼 MenuBuilder / 抓 value_widget 改字；
#   3) 0.6.284 清掉的死函数、死 require 不许回流；
#   4) 非 dev 代码零 os.getenv（环境变量分支只允许留在 dev 验收流程里）。
set -u
CASES_DIR="$(cd "$(dirname "$0")" && pwd)"
# 0.7.0：默认根改成仓库内源码（原来硬编码开发机 /root/work/…，本机根本没有该目录，
# 这批复核用例长期只能靠 XREAD_SRC 手动指定才跑得起来）
ROOT="${XREAD_SRC:-$(cd "$(dirname "$0")/../.." && pwd)/xread.koplugin}"
cd "$ROOT" || { echo "RESULT: FAIL; 源码目录不存在"; exit 0; }

PYTHONPATH="$CASES_DIR/../lib${PYTHONPATH:+:$PYTHONPATH}" python3 - "$ROOT" <<"PY"
import os, re

import sys
root = sys.argv[1]

def read(rel): return __import__("xread_contract").read_text(rel, root)

def lines(rel):
    return read(rel).count("\n") + 1

# 1) 组件本身
p = "xread/panels/info_panel.lua"
assert os.path.exists(os.path.join(root, p)), "缺 ui/info_panel.lua"
src = read(p)
for fn in ("function M.new(spec)", "function InfoPanel:show()",
           "function InfoPanel:set_value(key, text)", "function InfoPanel:repaint()",
           "function InfoPanel:close()", "function InfoPanel:row(key)"):
    assert fn in src, f"info_panel 缺 {fn}"
assert "return M" in src, "info_panel 不是模块"
n = lines(p)
assert n <= 200, f"info_panel {n} 行，超过 200（应只做组装）"
# 版式必须复用既有度量，不许再抄一份行高/字号
assert 'require("xread.panels.panel_metrics")' in src and 'require("xread.panels.menu_builder")' in src, \
    "info_panel 没有复用 panel_metrics / menu_builder"

# 2) 关于本机改为声明式
up = read("xread/menus/update.lua")
about_src = read("xread/menus/update_about.lua")
assert 'require("xread.panels.info_panel")' in up, "关于本机没接 info_panel"
about = about_src[about_src.index("function api._showAboutPanel(self)"):]
assert "MB.card_panel" not in about and "PanelMetrics.new" not in about, "关于本机仍自己拼版式"
assert "value_widget" not in up + about_src, "仍有直接操作 value_widget 的刷新"
assert "panel:set_value(\"server\", label)" in about_src, "后端版本没有走 set_value"
assert "local edge = self._about_panel_edge == true" in about, "贴边标记没接到 edge"
# 行内容仍在（用例 19 依赖 more_row 日志里的这四个名字）
for label in ("插件版本", "后端版本", "固件版本", "检查更新"):
    assert label in about, f"关于本机缺「{label}」行"

# 3) 死代码回流闸
assert "strip_error_prefix" not in read("xread/core/local_util.lua"), "strip_error_prefix 死函数回流"
assert "local function probe(" not in read("xread/reader/reader_toolbar_ui.lua"), "toolbar.probe 死包装回流"
hv = read("xread/home/home_view.lua")
for dead in ('require("xread.core.autotest")', 'require("xread.home.gesture_bridge")',
             'require("xread.uikit.pager")', 'require("xread.uikit.shelf_progress")',
             'local T = require("ffi/util").template'):
    assert dead not in hv, f"home_view 死 require 回流：{dead}"
cards = read("xread/home/cards.lua")
assert "local live_widget" not in cards, "cards 的 live_widget 死变量回流"

# 4) 环境变量分支白名单棘轮：0.6.284 逐条审计过的 23 个开关，
#    每个都还有活路径（诊断 / 验收 / 兜底），但不是「谁都能再加一个」。
ALLOW = {
    "TMPDIR",
    "XREAD_AUTOTEST", "XREAD_AUTOTEST_FLOW", "XREAD_AUTOTEST_ONCE", "XREAD_AUTOTEST_DELAY",
    "XREAD_AUTOTEST_BOOK", "XREAD_AUTOTEST_BOOK_IDX", "XREAD_AUTOTEST_ENTRY",
    "XREAD_AUTOTEST_KIND", "XREAD_AUTOTEST_JUMP", "XREAD_AUTOTEST_BOOT",
    "XREAD_DIAG", "XREAD_PERF", "XREAD_PERF_LOG", "XREAD_STALL_MS", "XREAD_STALL_WATCH",
    "XREAD_REPAINT_MODE", "XREAD_MEM_TIER",
    "XREAD_COVER_ASYNC", "XREAD_SHELF_CACHE", "XREAD_FOOTER_GUARD", "XREAD_NO_TOC_SCAN",
    "XREAD_NO_PREFETCH", "XREAD_NO_UPDATER", "XREAD_UPDATER_URL", "XREAD_PANEL_LEGACY",
    "XREAD_WALLPAPER_URL",
}
used = set()
for dirpath, _dirs, files in os.walk(os.path.join(root, "xread")):
    for f in files:
        if f.endswith(".lua"):
            used |= set(re.findall(r'os\.getenv\("([A-Z_0-9]+)"\)', open(os.path.join(dirpath, f), encoding="utf-8").read()))
used |= set(re.findall(r'os\.getenv\("([A-Z_0-9]+)"\)', read("main.lua")))
# 0.6.285：启动验收分发外移到 dev/autotest_boot.lua 后，几个 XREAD_AUTOTEST_* 开关
# 只在那里出现。只补扫这一个文件：开关名字还得在，白名单照旧锁着，只是允许它
# 住在 dev 资产里（dev/ 其余文件是夹具，开关不进白名单）。
if os.path.exists(os.path.join(root, "dev/autotest_boot.lua")):
    used |= set(re.findall(r'os\.getenv\("([A-Z_0-9]+)"\)',
                           read("dev/autotest_boot.lua")))
extra = used - ALLOW
assert not extra, f"出现未登记的环境变量开关：{sorted(extra)}"
missing = ALLOW - used
assert not missing, f"白名单里的开关已无使用，应一并删掉：{sorted(missing)}"

print("p_284=1")
PY
rc=$?
if [ $rc -ne 0 ]; then
    echo "RESULT: FAIL; 0.6.284 信息卡组件 / 死代码契约未通过"
else
    echo "RESULT: PASS"
fi
