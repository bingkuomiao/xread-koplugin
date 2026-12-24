#!/bin/bash
# TC-50 运行时依赖与诊断状态守卫（0.6.210 补丁）
# 1) 使用 Perf.* 的模块必须显式 require("xread.core.perf") 或由 ctx 注入（0.6.240 放宽），避免 0.6.210 首页封面队列
#    在真实入口触发 “attempt to index global 'Perf' (a nil value)”。
# 2) 测试管理状态区必须是可换行 TextBoxWidget，且高度至少 3 行，完整路径不再右侧截断。
CASE_ID="50_runtime_require_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-50 运行时依赖与诊断状态守卫"
cd "$PLUGIN_SRC" || { fail "无法进入 $PLUGIN_SRC"; case_finish; exit 0; }

missing=$(python3 - <<'PY'
import glob
for f in glob.glob("xread/**/*.lua", recursive=True):
    s = open(f, encoding="utf-8").read()
    if "Perf." not in s:
        continue
    # 两种合法来源：模块自己 require("xread.core.perf")，或由 ctx 注入（Perf = ctx.Perf）
    if "xread.core.perf" in s or "Perf = ctx.Perf" in s or "ctx.Perf" in s or "Perf = deps.Perf" in s or "deps.Perf" in s:
        continue
    # 0.6.288：session/ 下的模块统一从 session.deps 取依赖（D.Perf = require("xread.core.perf")），
    # 只要同时出现 D.Perf 与 xread.session.deps 就视为显式注入，不再要求自己 require。
    if "D.Perf" in s and "xread.session.deps" in s:
        continue
    print(f)
PY
)
[ -z "$missing" ] || fail "以下模块使用 Perf.* 但未 require xread.core.perf: $missing"

grep -q 'status_tw = TextBoxWidget:new' "$(xread_src menus/test)" \
    || fail "测试管理状态行不是可换行的 TextBoxWidget"
grep -q 'local status_h = Screen:scaleBySize' "$(xread_src menus/test)" \
    && fail "测试管理状态区仍用固定高度，会出现空白行或裁切"

# 0.6.209/206 拆分遗留的 nil upvalue：地址保存后首页刷新、地址/连通性提示。
grep -q 'local HOME_REBUILD_MIN_INTERVAL = 0.6' "$(xread_src feature/feature_home)" \
    || fail "feature_home 缺少 HOME_REBUILD_MIN_INTERVAL（保存地址后刷新会崩）"
grep -q 'M.display_address = display_address' "$(xread_src net/backend)" \
    || fail "backend 未导出 display_address"
grep -Eq 'local (function )?display_address' "$(xread_src main)" \
    || fail "main 缺少 display_address 转发（测试连接会崩）"
grep -q 'display_address = LocalUtil.display_address' "$(xread_src main)" \
    || grep -q 'local function display_address' "$(xread_src main)" \
    || fail "main 的 display_address 未绑定到 LocalUtil（216 拆分后可能为 nil）"

# 状态行高度必须跟文本行数走，不能固定预留造成空白行。
grep -q 'status_box.dimen.h = sz.h' "$(xread_src menus/test)" \
    || fail "测试管理状态行未按实际文本高度收缩（会出现空白行）"
grep -q 'box:resetLayout()' "$(xread_src menus/test)" \
    || fail "状态行变高/变矮后未重排 VerticalGroup"

# 首页设置页 pairs(PAGE_MODES) 的 nil upvalue。
grep -q 'M.PAGE_MODES = PAGE_MODES' "$(xread_src reader/reader_toolbar_ui)" \
    || fail "reader_toolbar_ui 未导出 PAGE_MODES"
grep -q 'PAGE_MODES = require("xread.reader.reader_toolbar_ui").PAGE_MODES' "$(xread_src main)" \
    || fail "main 未把 PAGE_MODES 正确传给 feature_menus"

case_finish
