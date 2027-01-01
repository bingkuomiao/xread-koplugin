#!/bin/bash
# TC-384 0.8.163 审查建议修复第十一轮：目录加载/书架网络打开/移除书籍作用域回收
CASE_ID="384_08163_review_fixes_round11"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-384 审查建议修复第十一轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 目录加载：app scope 关闭时关闭 sticky 进度提示并作废旧回调/重试
su = read("host/shelf_ui")
assert 'local attempt, cancelled, cleanup_entry = 0, false, nil' in su
assert 'cleanup_entry = LC.add_cleanup(app_scope, function()' in su
assert 'cancelled = true' in su
assert 'if cancelled then return end' in su
assert 'close_catalog_toast()' in su
assert 'if not cancelled then load_catalog() end' in su

# 2) 书架无缓存网络打开：app scope 关闭/登录或任务回调丢失时复位 _shelf_net_pending
bs = read("book/bookshelf_view")
assert 'local function fetchShelfTask(self, cb, scope)' in bs
assert 'local finished, cleanup_entry = false, nil' in bs
assert 'cleanup_entry = LC.add_cleanup(task_scope, function()' in bs
assert 'self._shelf_net_pending = nil' in bs
assert 'fetchShelfTask(self, function(ok_f, books_f, err_f)' in bs
assert 'end, task_scope)' in bs

# 3) 移除书籍：作用域关闭或异步失败时恢复本地书架缓存，成功/换号后摘除 cleanup
rm = read("feature/cache/remove")
assert 'local settled, cleanup_entry = false, nil' in rm
assert 'local function restore_once()' in rm
assert 'cleanup_entry = LC.add_cleanup(app_scope, function()' in rm
assert 'restore_once()' in rm
assert 'settled = true; detach_cleanup(); return end' in rm
assert '{ timeout = 20, rollout = "remove", scope = app_scope or require("xread.core.timer").app_scope() }' in rm

print("review_fixes_round11=PASS")
PY
[ "$?" -eq 0 ] || fail "第十一轮审查建议修复静态契约未通过"

echo "PASS: TC-384 static contracts"
