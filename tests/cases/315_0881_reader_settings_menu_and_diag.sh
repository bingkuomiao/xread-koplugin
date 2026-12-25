#!/bin/bash
# TC-315 0.8.81：正文设置页分组/去提示、正文点系统管理不退出阅读、诊断日志两处告警/竞态修复
CASE_ID="315_0881_reader_settings_menu_and_diag"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-315 0.8.81 正文设置布局与系统管理直达"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

bsp = read("panels/book_settings_panel")
i_page, i_sync, i_catalog, i_font = (bsp.index('groupTitle(_("%s"))' % t)
                                     for t in ("页面管理", "同步管理", "目录管理", "字体管理"))
assert i_page < i_sync < i_catalog < i_font, "正文设置页分组顺序应为 页面管理 → 同步管理 → 目录管理 → 字体管理"
assert "改动即时生效并自动保存" not in bsp and "点右上角 ✕ 或弹窗外区域关闭。" not in bsp, \
    "正文设置页底部提示文字未移除"
assert 'TextWidget' not in bsp and 'VerticalSpan' not in bsp, "正文设置页残留底部提示依赖"

fh = read("feature/feature_home")
assert "local function reader_alive(ui)" in fh, "缺少活动 ReaderUI 菜单判定"
assert 'find("readermenu", 1, true)' in fh and "Context.in_stack(ui)" in fh, "reader_alive 未校验菜单身份与窗口栈"
assert "and not (reader_alive(Context.current(self)) or reader_alive(SHARED.runtime:get(\"ui\"))) then" in fh, \
    "正文内点击系统管理仍可能调用 FileManager:showFiles 退出阅读"
i_guard = fh.index("reader_alive(SHARED.runtime:get(\"ui\"))")
i_show = fh.index("FileManager:showFiles()", i_guard)
assert i_guard < i_show, "FileManager:showFiles 仍在 ReaderUI 活动判定之前"

ml = read("main")
assert 'Safe.probe(require, "dev.autotest_boot")' in ml, "autotest boot 未改为静默 probe"
assert 'Err.safe("misc", "autotest.boot.load"' not in ml, "release 包缺 dev.autotest_boot 仍会写 EX 错误"
assert 'module \'dev.autotest_boot\' not found' in ml, "缺少缺失模块静默判断"

fo = read("feature/feature_open_html")
for header, indent in (
    ("local function resumeAndThen()", "        "),
    ("local function waitReaderShown()", "        "),
    ("        local function doOpen()", "            "),
):
    assert header + "\n" + indent + "if open_gen ~= self._open_gen then return end" in fo, \
        "过期开书代次守卫缺失: %s" % header
assert "Timer.next_tick(function()\n        if open_gen ~= self._open_gen then return end" in fo, \
    "延迟开书任务缺过期代次守卫"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("panels/book_settings_panel", "feature/feature_home", "feature/feature_open_html", "main", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0881_reader_settings_menu_and_diag=1")
PY
[ "$?" -eq 0 ] || fail "0.8.81 正文设置/系统管理/诊断修复静态契约未通过"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
flows = (Path(sys.argv[1]) / "dev" / "autotest_flows.lua").read_text(encoding="utf-8")
assert 'flow == "reader_system_menu_keep"' in flows, "缺少正文系统管理直达运行流程"
print("reader_system_menu_keep_flow=1")
PY
[ "$?" -eq 0 ] || fail "缺少正文系统管理直达运行流程"

emu_start "open" "reader_system_menu_keep"
emu_wait_mark "flow=reader_system_menu_keep result " 120
assert_no_fatal
line=$(grep -m1 'flow=reader_system_menu_keep result ' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "正文系统管理直达流程未产出结果"
log "  $line"
echo "$line" | grep -q 'reader=true' || fail "点系统管理后退出了正文"
echo "$line" | grep -q 'menu=true' || fail "未打开系统菜单"
echo "$line" | grep -q 'menu_in_stack=true' || fail "系统菜单未入窗口栈"
grep -q '^\[XREAD_AUTOTEST\] flow=reader_system_menu_keep before=true' "$EMU_LOG" || fail "流程未在 ReaderUI 中启动"
emu_stop

case_finish