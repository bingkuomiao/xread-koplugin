#!/bin/bash
# TC-391 0.8.171 审查修复第十八轮：书架无缓存网络打开绑定来源视图 scope，离页后取消后台任务且不再渲染/报错
CASE_ID="391_08171_review_fixes_round18"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-391 审查修复第十八轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
bv = C.read_text("book/bookshelf_view", plugin)

# 1) 无缓存网络打开书架必须捕获当前 home/book 视图 scope 并提供存活守卫。
for token in (
    "local LC = SHARED.services.lifecycle",
    "local view_scope = LC and type(LC.current) == \"function\"",
    "and (LC.current(\"home\") or LC.current(\"book\")) or nil",
    "local function view_alive()",
    "return not view_scope or not LC or type(LC.alive) ~= \"function\" or LC.alive(view_scope)",
    "if not view_alive() then return end",
    "end, view_scope or Timer.app_scope())",
):
    assert token in bv, "缺少书架网络路径视图 scope 收口: " + token

# 2) 守卫必须在 shelf_show_token/auth_epoch 与 renderBooks/reportShelfFailure 之前执行。
assert bv.index("if not view_alive() then return end") < bv.index("if self._shelf_show_token ~= tok then return end")
assert bv.index("if not view_alive() then return end") < bv.index("renderBooks(self, page, want_last, books_f, \"network\", true)")
assert bv.index("if not view_alive() then return end") < bv.index("reportShelfFailure(self, \"network\", err_f or books_f or \"\")")

# 3) 旧缺陷形态不得回归：fetchShelfTask 不得再省略 scope 参数回退到 app scope。
old = "            end\n        end)\n    end\n    function api.openShelf(self)"
assert old not in bv, "书架网络打开仍有无 scope 的 fetchShelfTask 回调"
assert "fetchShelfTask(self, function(ok_f, books_f, err_f)\n            if not view_alive() then return end" in bv

# 4) 修改文件可被 LuaJIT 解析。
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("book/bookshelf_view", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 book/bookshelf_view: {p.stderr}"

print("review_fixes_round18=PASS")
PY
[ "$?" -eq 0 ] || fail "第十八轮审查建议修复静态契约未通过"

echo "PASS: TC-391 static contracts"
