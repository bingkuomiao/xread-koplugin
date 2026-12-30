#!/bin/bash
# TC-356 0.8.138：首页 Wi-Fi 恢复弹窗（正文保持无动作）/ 首页品牌字号与 logo 同步缩小 / 夜间章节切换硬件 FULL 全刷
CASE_ID="356_home_wifi_brand_chapter_full"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-356 0.8.138 首页 Wi-Fi/品牌缩小/章节全刷契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

version = read("_meta").split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in version.split(".")) >= (0, 8, 138), f"版本号低于 0.8.138：{version}"

# 1) Wi-Fi：首页弹窗，正文无动作
home = read("home/home_screen")
assert "on_wifi = function() env.Ctx.WifiInfo.show() end" in home, "首页 Wi-Fi 图标未恢复网络信息弹窗"
qp = read("reader/quick_panel")
assert "wifi_callback = function() end" in qp and "WifiInfo.show()" not in qp, "正文顶栏 Wi-Fi 应保持无动作"

# 2) 首页顶栏最左品牌按钮：文字统一使用 tip.label（与顶栏其他按钮一致），logo 跟随同一字面缩小
layout = read("home/layout")
assert 'local label_face=Tokens.tf("tip.label")' in layout, "首页顶栏缺少统一 label 字号"
assert "local title_face=label_face" in layout, "首页品牌文字未跟随顶栏其他按钮字号"
assert 'local title_face=Tokens.tf("tip.title")' not in layout, "首页品牌仍使用更大的 tip.title 字号"
assert "HeaderSpec.logo_size(m.header_h,title_face)" in layout, "首页 logo 未随品牌字面同步计算"
assert "TextWidget:new{text=title_prefix,face=title_face,bold=true}" in layout, "首页「阅读」文字未使用统一字号"
rtc = read("uikit/reader_toolbar_content")
assert 'HeaderSpec.brand_width(height, Tokens.tf("tip.label"))' in rtc, "正文首页首格宽度未跟随首页新品牌字面"
assert 'HeaderSpec.brand_width(height, Tokens.tf("tip.title"))' not in rtc, "正文首格仍按旧品牌大字号撑宽"

# 3) 夜间文字：同章局部非闪 GC16，章节切换/跳转走 mode=full（UPDATE_MODE_FULL 硬件全刷）
rp = read("uikit/repaint")
assert "return night_call_full(orig, self, nil, dither)" in rp, "章节切换未走整屏 full 硬件全刷"
assert "night text full" in rp, "章节切换缺少硬件 full 日志"
assert 'night_call_base(orig, self, "ui", nil, dither)' not in rp, "章节切换仍残留整屏 ui 非闪清底"
assert 'if mode == "full" or mode == "partial" or mode == "flashui" or mode == "flashpartial" then mode = "ui"' in rp, \
    "同章翻页未继续降级为局部非闪 GC16 ui"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("home/home_screen", "home/layout", "uikit/reader_toolbar_content", "uikit/repaint"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print("08138_home_wifi_brand_chapter_full=1")
PY
[ "$?" -eq 0 ] || fail "0.8.138 首页 Wi-Fi/品牌缩小/章节全刷契约未通过"

case_finish