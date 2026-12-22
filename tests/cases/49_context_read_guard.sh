#!/bin/bash
# TC-49 Context 读取统一守卫（0.6.210 / A2）
# 断言：生产代码 self.ui 读取点 ≤30；六套高频模块统一走 Context.current(self)。
CASE_ID="49_context_read_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-49 Context 读取统一守卫"
cd "$PLUGIN_SRC" || { fail "无法进入 $PLUGIN_SRC"; case_finish; exit 0; }

grep -q 'function M.current(owner)' xread/core/context.lua || fail "Context 缺少 current(owner) 统一读取入口"

# 0.7.0：模块按层归位，这里改成显式相对路径，别再拼 xread/$f.lua
for f in reader/reader_toolbar_ui panels/book_settings_panel feature/feature_home \
         feature/feature_book_settings menus/update; do
    grep -q 'Context.current(self)' "xread/$f.lua" || fail "$f.lua 未使用 Context.current(self)"
done
grep -rq 'Context.current(self)' xread/quick/*.lua || fail "xread/quick/* 未使用 Context.current(self)"

# 统计口径：生产代码（排除自动测试 flow 与 context.lua 自身说明注释）。
count=$(grep -rho 'self\.ui' xread --include='*.lua' \
    | wc -l)
prod=$(grep -rn 'self\.ui' xread --include='*.lua' \
    | grep -v 'autotest' | grep -v 'xread/core/context.lua' | wc -l)
log "  self.ui total=$count prod_reads=$prod (target prod<=30)"
[ "$prod" -le 30 ] || fail "生产代码 self.ui 读取点仍有 $prod 处（需 ≤30）"

case_finish
