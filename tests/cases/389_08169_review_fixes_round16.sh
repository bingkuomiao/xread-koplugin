#!/bin/bash
# TC-389 0.8.169 审查修复第十六轮：缓存选书/删书异步回调绑定当前视图 scope，离页后不再弹旧书架菜单
CASE_ID="389_08169_review_fixes_round16"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-389 审查修复第十六轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
co = C.read_text("feature/cache/cache_ops", plugin)

# 1) 选书缓存/选书删除都必须在入口捕获当前 home/book scope，并以 alive 守卫探活、登录、拉书架回调。
for token in (
    "local function currentViewScope()",
    "local function scopeAlive(scope, LC)",
    "local scope, LC = currentViewScope()",
    "local function alive() return scopeAlive(scope, LC) end",
    "if not alive() then return end",
    "if not alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end",
    "end, scope, alive)",
    "{ scope = scope }",
    "{ timeout = 15, scope = scope }",
    "if alive and not alive() then return end",
):
    assert token in co, "缺少视图 scope 收口: " + token
assert co.count("local scope, LC = currentViewScope()") == 2
assert co.count("local function alive() return scopeAlive(scope, LC) end") == 2
assert co.count("end, scope, alive)") == 2
assert co.count("{ scope = scope }") == 2

# 2) 旧缺陷形态不得回归：withBackend/ensureLoginAsync 后未检查视图存活直接弹旧书架菜单。
assert "if not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end\n                fetchShelfAsync" not in co
assert "if not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end\n                    fetchShelfAsync" not in co

# 3) 修改文件可被 LuaJIT 解析。
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("feature/cache/cache_ops", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/cache/cache_ops: {p.stderr}"

print("review_fixes_round16=PASS")
PY
[ "$?" -eq 0 ] || fail "第十六轮审查建议修复静态契约未通过"

echo "PASS: TC-389 static contracts"
