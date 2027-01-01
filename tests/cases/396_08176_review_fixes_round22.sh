#!/bin/bash
# TC-396 0.8.176 审查修复第二十二轮：clientTask 返回 unavailable 时统一交给下一拍回调，不立即失败或重复弹错
CASE_ID="396_08176_review_fixes_round22"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-396 审查修复第二十二轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])

# 1) 目录加载：unavailable 时不再立即关闭 toast/弹“目录为空”，也不在下一拍回调里多余重试。
shelf_ui = C.read_text("host/shelf_ui", plugin)
for token in (
    'local unavailable = false',
    'local task, task_err = SHARED.services.backend.clientTask(self, "shelf.catalog"',
    'elseif attempt < 1 and not unavailable then',
    'unavailable = task_err == "unavailable"',
    'if not task and task_err ~= "unavailable" then',
):
    assert token in shelf_ui, "书架目录任务未统一 unavailable 回调契约: " + token
assert shelf_ui.index('local unavailable = false') < shelf_ui.index('local task, task_err = SHARED.services.backend.clientTask(self, "shelf.catalog"'), \
    "目录任务 unavailable 标记声明晚于回调定义"

# 2) 删除书籍：unavailable 交给 on_done 统一提示并回滚，不立即走通用失败。
rm = C.read_text("feature/cache/remove", plugin)
for token in (
    'local ok_task, task_err = SHARED.services.backend.clientTask(self, "cache.remove"',
    'if not ok_task and task_err ~= "unavailable" then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo(self, _("删除失败")) end end',
):
    assert token in rm, "删除书籍任务未统一 unavailable 回调契约: " + token

# 3) 切换书源：unavailable 交给 on_done 提示真实原因，启动失败才立即收口。
ro = C.read_text("quick/reading_ops", plugin)
for token in (
    'local switch_task_new, switch_task_err = SHARED.services.backend.clientTask(self, "quick.switch"',
    'switch_task = switch_task_new',
    'if not switch_task and switch_task_err ~= "unavailable" then',
):
    assert token in ro, "切换书源任务未统一 unavailable 回调契约: " + token

# 4) 首页搜索：unavailable 交给 on_done 提示真实原因，不立即显示泛化提示。
fh = C.read_text("feature/feature_home", plugin)
for token in (
    'local search_task, search_task_err = SHARED.services.backend.clientTask(self, "home.search"',
    'if not task and search_task_err ~= "unavailable" then',
    'finish_search(T(_("搜索失败：%1"), tostring(search_task_err or _("请稍后重试"))))',
):
    assert token in fh, "首页搜索任务未统一 unavailable 回调契约: " + token
assert 'if not task then finish_search(_("搜索暂时不可用")) end' not in fh, "首页搜索仍无条件立即失败"

# 5) 清理缓存：unavailable 不立即 finish，避免吞掉下一拍回调。
cache = C.read_text("menus/cache", plugin)
for token in (
    'local new_task, task_err = SHARED.services.backend.clientTask(self, "cache.clear"',
    'if task_err ~= "unavailable" then finish(false, 0, task_err or "无法启动后台任务") end',
):
    assert token in cache, "缓存清理任务未统一 unavailable 回调契约: " + token
assert 'if not task then finish(false, 0, "后台任务不可用") return end' not in cache, "缓存清理仍无条件立即失败"

# 6) 登录与后端探活：unavailable 由回调统一返回“当前环境不支持后台任务”，不立即报泛化启动失败。
backend = C.read_text("net/backend", plugin)
for token in (
    'local task, task_err = api.clientTask(self, "backend.login"',
    'if task_err ~= "unavailable" then',
    'finish(false, tostring(task_err or "登录任务启动失败"))',
    'self._login_cancel = function() close_login_scope() end',
    'elseif ferr ~= "unavailable" and not done then finish_health(false, nil, tostring(ferr or "启动检测失败")) end',
):
    assert token in backend, "后端异步任务未统一 unavailable 回调契约: " + token

# 7) 封面补齐：unavailable 跳过本轮处理，等下一拍 fetchedShelf 统一收口，避免重复 processBooks。
cp = C.read_text("cache/cover_pipeline", plugin)
for token in (
    'local task, task_err = SHARED.services.backend.clientTask(self, "cover.shelf"',
    'if task_err == "unavailable" then return end',
):
    assert token in cp, "封面补齐任务未统一 unavailable 回调契约: " + token

# 8) 修改文件可被 LuaJIT 解析。
lj = "/opt/koreader/lib/koreader/luajit"
for rel in (
    "host/shelf_ui", "feature/cache/remove", "quick/reading_ops",
    "feature/feature_home", "menus/cache", "net/backend", "cache/cover_pipeline",
):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"

print("review_fixes_round22=PASS")
PY
[ "$?" -eq 0 ] || fail "第二十二轮审查修复静态契约未通过"

echo "PASS: TC-396 clientTask unavailable contract"
