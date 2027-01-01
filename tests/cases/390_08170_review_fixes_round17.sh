#!/bin/bash
# TC-390 0.8.170 审查修复第十七轮：确认移除书籍后登录等待绑定 app scope，离页不取消/不丢本地书架，失败提示绑定来源视图
CASE_ID="390_08170_review_fixes_round17"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-390 审查修复第十七轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
rm = C.read_text("feature/cache/remove", plugin)

# 1) 确认删除后，登录等待必须绑定 app scope，首页/正文 scope 关闭后仍继续执行或回滚。
for token in (
    "local origin_scope = LC and type(LC.current) == \"function\"",
    "and (LC.current(\"home\") or LC.current(\"book\")) or nil",
    "local function origin_alive()",
    "end, { scope = app_scope, on_cancel = function() restore_once() end })",
):
    assert token in rm, "缺少删除流程 scope 收口: " + token

# 2) 旧缺陷形态不得回归：ensureLoginAsync 不传 scope 会在离开首页时被静默取消等待方，本地书架不回滚也不执行删除。
assert "SHARED.services.backend.ensureLoginAsync(self, function(ok_login, err_login)" in rm
assert "end, { scope = app_scope, on_cancel = function() restore_once() end })" in rm

# 3) 删除失败提示只在来源视图仍存活时展示，离页后仍回滚本地书架但不弹旧提示。
for token in (
    "if not ok_login then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo",
    "if origin_alive() then SHARED.services.feedback.showInfo(self, { title = _(\"删除失败\"), msg = err or _(\"连接超时\") }) end",
    "if not data.del_ok then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo(self, _(\"删除失败\")) end return end",
    "if not ok_task and task_err ~= \"unavailable\" then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo(self, _(\"删除失败\")) end end",
):
    assert token in rm, "缺少失败提示视图守卫: " + token
for bad in (
    "restore_once(); SHARED.services.feedback.showInfo(self, { title = _(\"删除失败\"), msg = err_login",
    "restore_once(); SHARED.services.feedback.showInfo(self, { title = _(\"删除失败\"), msg = err or _(\"连接超时\") })",
    "restore_once(); SHARED.services.feedback.showInfo(self, _(\"删除失败\"))",
):
    assert bad not in rm, "仍存在未绑定视图存活的失败提示: " + bad

# 4) 修改文件可被 LuaJIT 解析。
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("feature/cache/remove", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/cache/remove: {p.stderr}"

print("review_fixes_round17=PASS")
PY
[ "$?" -eq 0 ] || fail "第十七轮审查建议修复静态契约未通过"

echo "PASS: TC-390 static contracts"
