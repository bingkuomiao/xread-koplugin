#!/bin/bash
# TC-343 0.8.132：顶栏昵称每行最多 3 汉字宽+超出换行（图标居中），关闭按钮黑底白色按压态
CASE_ID="343_08132_nickname_wrap_close_press"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-343 0.8.132 昵称三字折行与关闭按钮按压态"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

util = read("uikit/util")
assert "NICKNAME_HEADER_CHARS = 3" in util, "顶栏昵称每行应为 3 个汉字宽"
assert "NICKNAME_HEADER_LINES = 2" in util, "顶栏昵称应最多两行"
assert 'NICKNAME_HEADER_SAMPLE = "阅阅阅"' in util, "顶栏昵称样本应为三个汉字"
assert "line_w + char_width > U.NICKNAME_HEADER_WIDTH" in util, "缺少按每行 3 汉字宽的折行判断"
assert 'table.concat(lines, "\\n")' in util, "nickname_header_text 应返回带换行的文本"

layout = read("home/layout")
assert "Ui.textbox(account,w,m.header_h,label_face,{bold=true,alignment=\"center\",halign=\"center\"})" in layout, \
    "首页昵称应改用 TextBoxWidget 折行并居中"
assert "Ui.text(account,w,m.header_h" not in layout, "首页昵称仍为单行 TextWidget"
assert "CenterContainer:new{dimen=Geom:new{w=item.width,h=m.header_h},visual}" in layout, \
    "顶栏各格（含中间图标）失去 CenterContainer 垂直居中"

toolbar = read("uikit/reader_toolbar_content")
assert toolbar.count("nickname = true, face_token = U.NICKNAME_HEADER_FACE, multiline = true") == 2, \
    "正文顶栏两处昵称条目未全部启用 multiline"
assert "return U.nickname_header_text(raw)" in toolbar, "正文昵称未走共用三字折行"
assert 'Ui.align(content, width, height, entry.content_align or "center", "center")' in toolbar, \
    "正文顶栏未对图标+文字整行垂直居中"

refresh = read("home/home_view_refresh")
assert "if spec.ref==\"account\" then display=U.nickname_header_text(display) end" in refresh, \
    "首页昵称增量刷新未同步三字折行规则"

uc = read("uikit/ui_common")
assert "local runtime = nil" in uc and "runtime = { Repaint = Repaint, UIManager = UIManager }" in uc, \
    "ui_common 未复用 setupCardParts 注入运行时（会新增内部依赖边）"
cbtn = uc[uc.index("function CloseButton:init()"):]
assert "function CloseButton:setPressed(pressed)" in cbtn, "CloseButton 缺少按压态切换"
assert "self._glyph_box.background = pressed and Blitbuffer.COLOR_BLACK or nil" in cbtn, \
    "关闭按钮按压时未切换黑底"
assert "self._glyph_tw.fgcolor = pressed and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK" in cbtn, \
    "关闭按钮按压时未切换白色符号"
assert "self:setPressed(true)" in cbtn and "self.callback()" in cbtn and "return true" in cbtn, \
    "CloseButton:onTap 未先进入按压态、调用回调并吞掉 tap"
assert "isWidgetShown(host)" in cbtn, "CloseButton:onTap 未处理回调未关闭时的按压态恢复"
assert "function CloseButton:paintTo(bb, x, y)" in cbtn, "CloseButton 未记录绝对坐标（按压态局部刷新需要）"

lj = "/opt/koreader/lib/koreader/luajit"
import subprocess
for rel in ("uikit/util", "home/layout", "home/home_view_refresh", "uikit/reader_toolbar_content", "uikit/ui_common", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08132_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.132 昵称/关闭按钮静态契约未通过"

XREAD_PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/closebutton_unit_test.lua" \
    >"$RUN_DIR/343_close_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/343_close_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "CloseButton 按压态单测未通过（见 343_close_unit.log）"
grep -q "CLOSE UNIT PASS" "$RUN_DIR/343_close_unit.log" || fail "CloseButton 单测未输出 CLOSE UNIT PASS"

case_finish