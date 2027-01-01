#!/bin/bash
# TC-393 0.8.173 审查建议修复第二十轮：clientTask 返回值收口、封面重试在途保护与首页无缓存打开防迟到
CASE_ID="393_08173_review_fixes_round20"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-393 审查建议修复第二十轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
cache = C.read_text("menus/cache", plugin)
assert "local ok_task, t = SHARED.services.backend.clientTask" not in cache, "缓存清理仍错误解构 clientTask 返回值"
assert "task = SHARED.services.backend.clientTask(self, \"cache.clear\"" in cache, "缓存清理未保存真实任务句柄"
assert "local new_task, task_err = SHARED.services.backend.clientTask(self, \"cache.clear\"" in cache, "缓存清理任务未捕获启动错误"
assert "if task_err ~= \"unavailable\" then finish(false, 0, task_err or \"无法启动后台任务\") end" in cache, "缓存清理任务失败分支未统一处理 unavailable 契约"

cover = C.read_text("cache/cover_pipeline", plugin)
assert "if ok_task and task then return end" not in cover, "封面重试仍在用错误的双返回值判定任务启动"
assert "local task = SHARED.services.backend.clientTask(self, \"cover.shelf\"" in cover, "封面重试未保存任务句柄"
assert "if task then return end" in cover, "封面重试启动成功后未保持在途标记"

home = C.read_text("feature/feature_home", plugin)
assert "SHARED.services.backend.ensureLoginAsync(self, function(ok) if ok then SHARED.services.home.showHome(self) end end)" not in home, "openHome 仍无代次/离页守卫"
for token in (
    "local open_token = {}",
    "self._home_open_token = open_token",
    "local function still_current()",
    "local function open_after_login(ok)",
    "if ok and still_current() then SHARED.services.home.showHome(self) end",
    "if not still_current() then return end",
    "SHARED.services.backend.ensureLoginAsync(self, open_after_login)",
):
    assert token in home, "openHome 迟到回调守卫缺失: " + token

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("menus/cache", "cache/cover_pipeline", "feature/feature_home"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"

print("review_fixes_round20=PASS")
PY
[ "$?" -eq 0 ] || fail "第二十轮审查建议修复静态契约未通过"

echo "PASS: TC-393 static contracts"
