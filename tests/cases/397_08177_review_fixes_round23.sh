#!/bin/bash
# TC-397 0.8.177 审查修复第二十三轮：目录加载任务句柄判断与重试期间 cleanup 生命周期收口
CASE_ID="397_08177_review_fixes_round23"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-397 审查修复第二十三轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY2'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
shelf_ui = C.read_text("host/shelf_ui", plugin)

assert 'local task, task_err = SHARED.services.backend.clientTask(self, "shelf.catalog"' in shelf_ui, "目录任务未正确捕获 clientTask 返回的 task 句柄"
assert 'if not task and task_err ~= "unavailable" then' in shelf_ui, "目录任务启动失败未按 task/task_err 区分 unavailable"
assert 'ok_task' not in shelf_ui, "目录加载仍残留错误的 ok_task 布尔解构"

start = shelf_ui.index('function api.showBookCatalog')
nxt = shelf_ui.find('function api.', start + 10)
end = nxt if nxt != -1 else len(shelf_ui)
body = shelf_ui[start:end]
assert 'function(ok, list, err)\n                    if cancelled then return end\n                    close_catalog_toast()' not in body, "目录回调无条件关闭 toast/摘除 cleanup"
assert 'if ok and type(list) == "table" and #list > 0 then\n                        close_catalog_toast()' in body, "目录成功分支未关闭 toast 并摘除 cleanup"
assert 'else\n                        close_catalog_toast()' in body, "目录最终失败分支未关闭 toast 并摘除 cleanup"
retry = body[body.index('elseif attempt < 1 and not unavailable then'):body.index('else\n                        close_catalog_toast()')]
assert 'close_catalog_toast' not in retry, "重试分支提前关闭 toast/摘除 cleanup"
assert 'if not cancelled then load_catalog() end' in retry, "重试回调缺少 cancelled 守卫"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("host/shelf_ui", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 host/shelf_ui: {p.stderr}"
print("review_fixes_round23=PASS")
PY2
[ "$?" -eq 0 ] || fail "第二十三轮审查修复静态契约未通过"

echo "PASS: TC-397 catalog task handle and retry cleanup"
