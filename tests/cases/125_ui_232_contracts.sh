#!/bin/bash
# TC-125 0.6.232 结构契约（拆模块 / 布局收口 / 菜单去重）
CASE_ID="125_ui_232_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-125 0.6.232 结构契约"

PLUG="$DEPLOY"
ver=$(sed -n 's/.*version *= *"\([0-9.]*\)".*/\1/p' "$PLUG/_meta.lua" 2>/dev/null | head -1)
log "  version=$ver"

check_file() {
    [ -f "$PLUG/$1" ] || fail "缺少 $1"
}
check_file xread/feature/feature_open_html.lua
check_file xread/feature/feature_mem_guard.lua
check_file xread/cache/chapter_state.lua
check_file xread/panels/layout.lua
check_file xread/panels/menu_panel.lua
check_file xread/menus/prelude.lua

# 1) main.lua 行数上限 3000，且已不再内联 _openHtmlSeamless 的 200+ 行实现
lines=$(grep -c '' "$PLUG/main.lua")
[ "$lines" -le 3000 ] || fail "main.lua 行数 $lines 超过 3000"
# 0.6.287：委托改成「懒加载取模块」的形式（原写法漏了 require，OpenHtml 一直是 nil）
grep -q 'return openHtmlModule().open(Mod232.ctx, self, path, after_open)' "$PLUG/main.lua" \
    || fail "main.lua 里没有 _openHtmlSeamless 的委托调用"
if grep -q 'footer_gate_gen' "$PLUG/main.lua"; then
    fail "main.lua 里仍留着 _openHtmlSeamless 的实现片段（footer_gate_gen）"
fi

# 2) layout：4 个布局实现 + 唯一 clamp
for fn in catalog quick stats shelf; do
    grep -q "function M.$fn(" "$PLUG/xread/panels/layout.lua" || fail "layout.lua 缺 M.$fn"
done
# 0.8.4：clamp 唯一实现下沉到 xread/core/metrics.lua（纯函数叶子），其余模块只委托
grep -q 'function M.clamp(' "$PLUG/xread/core/metrics.lua" || fail "metrics.lua 缺 M.clamp"
grep -q 'M.clamp = Metrics.clamp' "$PLUG/xread/panels/layout.lua" || fail "layout 未委托 metrics.clamp"
n=$(grep -rln 'if v < a then v = a end' "$PLUG/xread" 2>/dev/null | grep -v 'xread/core/metrics.lua' | wc -l)
[ "$n" -eq 0 ] || fail "clamp 内联实现仍有 $n 处"
! grep -q 'M.clamp' "$PLUG/xread/uikit/ui_kit.lua" || fail "ui_kit 又出现 clamp 入口（0.6.277 已删）"
grep -q 'require("xread.core.metrics").clamp' "$PLUG/xread/uikit/ui_scale.lua" || fail "ui_scale 未委托 core.metrics.clamp"

# 3) 菜单：头部收敛 + cache/test 重复窗口 ≤5
for f in cache test; do
    grep -q 'require("xread.menus.prelude")' "$PLUG/xread/menus/$f.lua" || fail "$f.lua 未用 prelude"
    grep -q 'menu_panel").widgets()' "$PLUG/xread/menus/$f.lua" || fail "$f.lua 未用 menu_panel.widgets"
done
dup=$(python3 /tmp/dup_prod.py "$PLUG" 2>/dev/null | sed -n 's/.*cache<->test = \([0-9]*\).*/\1/p')
if [ -n "$dup" ]; then
    [ "$dup" -le 5 ] || fail "cache↔test 重复窗口 $dup > 5"
else
    log "  (跳过重复窗口计数：/tmp/dup_prod.py 不可用)"
fi

# 4) 版本号
# 0.7.0：原来按 0.6.2[3-5]x 的正则卡版本，升到 0.7.0 就必然失败。
# 改成数值比较「≥ 0.6.232」，以后升次版本号不用再回来改这一行。
awk -v v="$ver" 'BEGIN{split(v,a,"."); exit !(a[2]>6 || (a[2]==6 && a[3]>=232))}' \
    || fail "版本号未推进到 0.6.232+（当前 $ver）"

case_finish
