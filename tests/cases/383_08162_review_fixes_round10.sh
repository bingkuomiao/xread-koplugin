#!/bin/bash
# TC-383 0.8.162 审查建议修复第十轮：更新检查/关于本机/缓存清理作用域关闭状态回收
CASE_ID="383_08162_review_fixes_round10"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-383 审查建议修复第十轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 检查更新：app scope cleanup 复位 _update_checking、尝试代次、取消锁定时器并关闭检查弹窗
up = read("menus/update")
assert 'local attempt, lock_key, cleanup_entry = self._update_check_attempt, nil, nil' in up
assert 'local function detach_cleanup()' in up
assert 'cleanup_entry = LC.add_cleanup(app_scope, function()' in up
assert 'self._update_check_attempt = attempt + 1' in up
assert 'if box_alive() then guard(function() box:close() end) end' in up
assert 'if cancelled or self._update_check_attempt ~= attempt then return end' in up
assert 'runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest, app_scope)' in up

# 2) 关于本机：面板 loading/fetch/面板在 app scope 关闭时统一回收，cancelAboutFetch 摘除 cleanup
ua = read("menus/update_about")
assert 'local LC, app_scope = SHARED.services.lifecycle, Timer.app_scope()' in ua
assert 'self._about_cleanup_entry = LC.add_cleanup(app_scope, function()' in ua
assert 'self._about_cleanup_entry = nil; UpdateJobs.cancelAboutFetch(self)' in ua
assert 'local panel = self._about_panel; self._about_panel, self._about_server_row = nil, nil' in ua
assert 'if not panel.dialog._miu_closed and UIManager:isWidgetShown(panel.dialog) then guard(function() Repaint.close(panel.dialog) end) end' in ua
uj = read("menus/update_jobs")
assert 'local ce = self._about_cleanup_entry; self._about_cleanup_entry = nil' in uj
assert 'if ce and LC and type(LC.remove_cleanup) == "function" then D.guard(function() LC.remove_cleanup(ce) end) end' in uj
assert 'self._about_panel_loading = false' in uj

# 3) 缓存清理：app scope cleanup 取消后台任务并关闭进度提示，finish 摘除 cleanup
ca = read("menus/cache")
assert 'local task, finished, cleanup_entry = nil, false, nil' in ca
assert 'local scope, LC = Timer.app_scope(), SHARED.services.lifecycle' in ca
assert 'cleanup_entry = LC.add_cleanup(scope, function()' in ca
assert 'if task and type(task.cancel) == "function" then Safe.safe(task.cancel) end' in ca
assert '{ timeout = 60, rollout = "cache", scope = scope }' in ca
assert 'end, nil, scope)' in ca

print("review_fixes_round10=PASS")
PY
[ "$?" -eq 0 ] || fail "第十轮审查建议修复静态契约未通过"

echo "PASS: TC-383 static contracts"
