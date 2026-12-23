#!/bin/bash
# TC-164 分页箭头「‹ ›」禁用态不出灰底（0.6.296/0.6.297）
# 回归背景：0.6.291 给首页按钮排补了纸白底、并有用例 159 守住；但分页箭头走的是
# pager → Prims.button(kind="ghost") → States 的 disabled 分支，原来无条件补
# surface_alt 底色，于是左下角多出一块 244 的灰方块（159 看不见这条路径）。
CASE_ID="164_pager_ghost_paper"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-164 分页箭头禁用态不着灰底"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

st = __import__("xread_contract").resolve_path("xread/uikit/states.lua", root).read_text(encoding="utf-8")
start = st.index('elseif state == "disabled" then')
block = st[start:start + 400]
assert 'if kind ~= "ghost" then bg_role = bg_role or "surface_alt" end' in block, \
    "ghost 禁用态又补上 surface_alt 底色（左下角灰方块复现）"
assert "ghost" in block, "disabled 分支没区分 ghost"

# 箭头必须仍是 ghost（改回 secondary 就又会有底）
pg = __import__("xread_contract").resolve_path("xread/uikit/pager.lua", root).read_text(encoding="utf-8")
assert 'kind = "ghost"' in pg, "分页箭头不再是 ghost kind"
assert "Prims.button(glyph, arrow_w, height" in pg, "分页箭头没走 Prims.button"

# 0.6.291 的按钮排纸白底不许回归（159 守的是这条）
cr = __import__("xread_contract").resolve_path("xread/home/cards.lua", root).read_text(encoding="utf-8")
start = cr.index("local function action_bar(")
body = cr[start:start + 1200]
assert "0.6.291" in body and "background = Blitbuffer.COLOR_WHITE" in body, \
    "action_bar 的纸白底丢了（159 会挂）"
PY

if [ $? -ne 0 ]; then fail "分页箭头底色契约不满足"; fi
log "  ghost 禁用不补底 + action_bar 纸白底仍在 PASS"

case_finish
