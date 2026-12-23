#!/bin/bash
# TC-247 0.8.10：正文中部呼出区 1/5→1/4（0.8.35）、首开 settle 输入帧防护、设置直达不露正文
CASE_ID="247_0810_reader_menu_direct"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-247 0.8.10 正文工具栏与设置直达"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号未推进"

ui = read("xread/reader/reader_toolbar_ui.lua")
assert "{ x = 0, y = 3/8, w = 1, h = 1/4, act = 0 }" in ui, "中部呼出区未调整为 1/4"
assert "{ x = 0, y = 2/5, w = 1, h = 1/5, act = 0 }" not in ui, "仍残留 1/5 中部呼出区"
assert "{ x = 0, y = 2/5, w = 1, h = 1/3, act = 0 }" not in ui, "仍残留 1/3 中部呼出区"
assert 'label = _("设置"), direct = true' in ui, "设置入口未走 direct 直达"
assert 'label = _("字号"), value = fontLabel(), direct = true' in ui, "字号入口未走 direct 直达"
assert 'label = _("行距"), value = spacingLabel(), direct = true' in ui, "行距入口未走 direct 直达"
assert 'Repaint.cancel("reader.switch.settle1")' not in ui, "仍依赖工具栏单点取消 settle"

rp = read("xread/uikit/repaint.lua")
assert "input_frame" in rp and "st.frame ~= nil and input_frame() ~= st.frame" in rp, "full_if_changed 缺少输入帧变化防护"

tb = read("xread/uikit/reader_toolbar.lua")
assert '_xread_skip_transition = true' in tb, "Toolbar 直达链路缺少跳过 after_close 标记"
assert 'DialogTransition.cancel_pending(); Repaint.cancel_paint("dialog.restore")' in tb, "直达链路未清理挂起的旧画面恢复"

fh = read("xread/feature/feature_home.lua")
assert "if home and top and top ~= home then" in fh, "首页菜单关闭延迟全刷缺少前台遮挡防护"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/reader/reader_toolbar_ui.lua", "xread/uikit/reader_toolbar.lua",
            "xread/uikit/repaint.lua", "xread/feature/feature_home.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0810_reader_menu_direct=1")
PY
[ "$?" -eq 0 ] || fail "0.8.10 正文工具栏与设置直达静态契约未通过"

case_finish