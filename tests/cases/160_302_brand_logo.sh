#!/bin/bash
# TC-160 0.6.302：首页品牌标记「阅读X」的尾部 X 换成后端 bingkuomiao/xread 的官方 logo
# 断言：
#  1) 资源 resources/icons/xread/brand-x.png 存在，正方形、带 alpha、字形占满画布（不留大留白，
#     否则按字号等比缩放后视觉上会比「阅读」小一圈）；
#  2) layout 只在「末尾是 X 且前面还有字」时替换，其他标题仍走纯文本渲染（防误伤自定义名）；
#  3) logo 边长由中文字面/标题行高推导，不写死像素（响应字号与屏幕密度）；
#  4) 资源缺失时回退到文字，不出现 more.svg 之类无关图标。
CASE_ID="160_302_brand_logo"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-160 0.6.302 首页品牌 logo"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 302), f"版本号低于 0.6.302：{ver}"

registry = read("xread/uikit/icon_registry.lua")
assert "function Registry.asset" in registry, "icon_registry 缺少 Registry.asset（非 svg 资源取名入口）"
i = registry.index("function Registry.asset")
seg = registry[i:i + 400]
assert 'lfs.attributes(path, "mode") == "file"' in seg, "Registry.asset 没有校验文件存在"

layout = read("xread/home/layout.lua")
assert 'IconRegistry.asset("brand-x.png")' in layout, "首页标题没有接官方 logo 资源"
assert 'title_text:match("^(.-)X(.*)$")' in layout, "首页标题没有按末尾 X 切分"
assert 'title_prefix~="" and title_suffix==""' in layout, \
    "首页标题替换条件不严（应只在「前面有字 + 末尾是 X」时替换）"
assert "title_logo_size" in layout, "首页没有推导 logo 边长"
assert "HeaderSpec.logo_size(" in layout, "首页 logo 边长没有走 HeaderSpec 共用规格"
assert "if title_logo_size<=0 then" in layout, "缺少 logo 不可用时的纯文本回退分支"

# 0.7.6 顶栏布局共用化：边长推导搬到 xread/uikit/header_spec.lua，
# 断言跟到新位置，避免实现再搬家时假红。
spec = read("xread/uikit/header_spec.lua")
assert "function M.logo_size" in spec, "header_spec 缺少 logo_size 入口"
assert 'M.measure("阅", title_face, true)' in spec, "logo 边长没有跟随中文字面大小"
assert "height * .95" in spec, "logo 边长没有用标题行高封顶"
assert "glyph_w * 1.06" in spec, "logo 边长没有按「阅」字宽 1.06 取（会明显小于汉字）"
assert "function M.brand_width" in spec, "header_spec 缺少 brand_width（首格撑宽要共用）"
assert "Ui.icon(\"brand-x\"" in layout, "首页没有按图标链渲染 logo"

# 资源体检
from PIL import Image
p = root / "resources/icons/xread/brand-x.png"
assert p.is_file(), f"缺少 logo 资源：{p}"
im = Image.open(p)
assert im.mode == "RGBA", f"logo 必须是带 alpha 的 PNG，实际 {im.mode}"
w, h = im.size
assert w == h, f"logo 应为正方形画布（当前 {w}x{h}），否则被拉伸变形"
alpha = im.split()[3]
bb = alpha.point(lambda v: 255 if v > 8 else 0).getbbox()
assert bb, "logo 全透明"
bw, bh = bb[2] - bb[0], bb[3] - bb[1]
assert max(bw, bh) >= 0.9 * w, f"logo 字形只占画布 {bw}x{bh}/{w}，留白过大（视觉会偏小）"
assert alpha.getextrema()[0] < 8, "logo 没有真正透明的背景"
print("contracts_302=1", f"asset={w}x{h}", f"glyph={bw}x{bh}")
PY
[ "$?" -eq 0 ] || fail "0.6.302 品牌 logo 静态契约未通过"

# 夜间反色契约：logo 走 is_icon 图标链（ImageWidget 对 is_icon 不二次反色，
# 由屏幕夜间反色统一处理），不能改成普通图片，否则夜间会留白块/黑块。
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
seg = __import__("xread_contract").resolve_path("xread/uikit/icon_registry.lua", root).read_text(encoding="utf-8")
i = seg.index("local function image_widget")
body = seg[i:i + 700]
assert "is_icon = true" in body, "图标链没有 is_icon（夜间会二次反色或抖动）"
print("icon_chain=ok")
PY
[ "$?" -eq 0 ] || fail "图标链夜间契约未通过"

case_finish
