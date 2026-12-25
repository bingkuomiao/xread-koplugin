#!/bin/bash
# TC-317 0.8.83：正文设置页完整显示且不出现滚动条（含漫画「书籍类型」分组最坏高度）。
CASE_ID="317_0883_reader_settings_panel_fit"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-317 正文设置页完整显示且无滚动条"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"
bsp = read("panels/book_settings_panel")
for token in (
    "math.max(Screen:scaleBySize(40), L.row_h - Screen:scaleBySize(2))",
    "gap_top = Screen:scaleBySize(10), gap_bottom = Screen:scaleBySize(4)",
    "no_scrollbar = true",
):
    assert token in bsp, "正文设置紧凑布局契约缺失: %s" % token
mb = read("panels/menu_builder")
assert "(fullscreen or opts.no_scrollbar) and no_bar_scroll" in mb, "card_panel 未支持无滚动条模式"
assert "_show_v_scrollbar = not fullscreen and not opts.no_scrollbar" in mb, "普通卡片仍会显示滚动条"
flows = __import__("xread_contract").read_text("dev/autotest_flows.lua", plugin)
assert 'flow == "book_settings_comic"' in flows, "缺少漫画正文设置页验证流程"
for rel in ("panels/book_settings_panel", "panels/menu_builder"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0883_settings_panel_fit_static=1")
PY
[ "$?" -eq 0 ] || fail "正文设置页无滚动条静态契约未通过"

emu_start "open" "book_settings_comic"
emu_wait_mark "flow=book_settings_comic done" 120
sleep 1
assert_no_fatal
line=$(grep -m1 'book_settings_comic panel_h=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "未产出正文设置页高度诊断"
log "  $line"
echo "$line" | grep -q 'scroll=false' || fail "正文设置页仍被滚动容器包裹或可滚动"
echo "$line" | grep -q 'vbar=false' || fail "正文设置页出现纵向滚动条"
panel_h=$(echo "$line" | sed -n 's/.*panel_h=\([0-9][0-9]*\).*/\1/p')
screen_h=$(echo "$line" | sed -n 's/.*screen_h=\([0-9][0-9]*\).*/\1/p')
[ -n "$panel_h" ] && [ -n "$screen_h" ] || fail "无法解析面板/屏幕高度: $line"
[ "$panel_h" -le "$screen_h" ] || fail "正文设置页高度超出屏幕: panel_h=$panel_h screen_h=$screen_h"
grep -q 'type_label=true has_indent=false novel=true comic=true active_novel=false active_comic=true' "$EMU_LOG" \
    || fail "漫画设置页书籍类型分段或段落缩进隐藏异常"
emu_stop

case_finish