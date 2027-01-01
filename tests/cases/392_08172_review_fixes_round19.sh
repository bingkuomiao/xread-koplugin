#!/bin/bash
# TC-392 0.8.172 审查建议修复第十九轮：书架无缓存网络打开绑定当前视图 scope，离页后不再弹旧书架或失败提示
CASE_ID="392_08172_review_fixes_round19"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-392 审查建议修复第十九轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
bs = C.read_text("book/bookshelf_view", plugin)

for token in (
    'local view_scope = LC and type(LC.current) == "function"',
    'and (LC.current("home") or LC.current("book")) or nil',
    'local task_scope = view_scope or app_scope',
    'cleanup_entry = LC.add_cleanup(task_scope, function()',
    'end, task_scope)',
    'end, { scope = task_scope or Timer.app_scope() })',
):
    assert token in bs, "openShelf 视图 scope 收口缺失: " + token
assert 'cleanup_entry = LC.add_cleanup(app_scope, function()' not in bs, "openShelf 仍注册到 app scope"
assert 'end, app_scope)' not in bs, "fetchShelfTask 仍传 app scope"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("book/bookshelf_view", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 book/bookshelf_view: {p.stderr}"

print("review_fixes_round19=PASS")
PY
[ "$?" -eq 0 ] || fail "第十九轮审查建议修复静态契约未通过"

echo "PASS: TC-392 static contracts"
