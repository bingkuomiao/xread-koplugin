#!/bin/bash
# TC-394 0.8.174 审查建议修复第二十一轮：降级环境后台任务回调收口、书架管理分组任务失败处理与缓存面板关闭后停止统计
CASE_ID="394_08174_review_fixes_round21"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-394 审查建议修复第二十一轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
backend = C.read_text("net/backend", plugin)
assert "local task, err = sub.client_task(self, tag, fn, wrapped, opts)" in backend, "clientTask 未捕获子进程模块返回的 task/err"
assert 'if not task and err == "unavailable" and type(on_done) == "function" then' in backend, "子进程不可用降级路径未安排 on_done 回调"
assert "return sub.client_task(self, tag, fn, wrapped, opts)" not in backend, "clientTask 仍直接透传返回值导致降级回调缺失"
assert backend.count('"当前环境不支持后台任务"') >= 2, "降级回调提示语缺失"
assert "return task, err" in backend, "clientTask 未保留原始 task/err 返回值"

server = C.read_text("menus/server", plugin)
assert 'local task, task_err = Backend.clientTask(self, "shelf.manage.groups"' in server, "书架管理分组任务未捕获 task_err"
assert 'if not task then on_done(false, nil, "无法启动后台任务") end' not in server, "分组任务失败仍无条件回调导致不可用环境重复弹错"
assert 'if not task and task_err ~= "unavailable" then on_done(false, nil, task_err or "无法启动后台任务") end' in server, "分组任务失败分支未区分 unavailable 或未透传真实错误"

cache = C.read_text("menus/cache", plugin)
assert "local function refreshUsageAsync()\n            if panel_closed then return nil end" in cache, "缓存面板关闭后 refreshUsageAsync 仍会启动后台统计任务"
assert "usage_seq = usage_seq + 1" in cache, "缓存占用统计序号缺失"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("net/backend", "menus/server", "menus/cache"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"

print("review_fixes_round21=PASS")
PY
[ "$?" -eq 0 ] || fail "第二十一轮审查建议修复静态契约未通过"

echo "PASS: TC-394 static contracts"
