#!/bin/bash
# TC-84 可取消进度契约（0.6.213）
# 验收：进度卡有取消按钮/abort 入口；整本下载/缓存轮询收到 false 后中断，
#      并 kill 子进程、清理进度文件；不得只关 UI 让后台继续写。
CASE_ID="84_progress_cancel_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-84 可取消进度契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.7.2：cache 域已拆成 feature/cache/*，统一合并读取（见 tests/lib/plugin_text.py）
sys.path.insert(0, str(root.parent / "tests" / "lib"))
from plugin_text import cache_domain
toast = __import__("xread_contract").resolve_path("panels/progress_toast", root).read_text(encoding="utf-8")
cache = cache_domain(root)

assert "function M.abort()" in toast, "缺少外部取消入口 ProgressToast.abort"
assert "toast.aborted = true" in toast, "取消按钮未置 aborted"
assert "close_on_tap = false" in toast[toast.index('text = "取消"') - 40:toast.index('text = "取消"') + 160], "取消按钮点击后提前关卡"
assert "local aborted = last_aborted or (toast ~= nil and toast.aborted == true)" in toast, "update 未检查 last_aborted"
assert "return not aborted" in toast, "update 未把 aborted 回传给调用方"
assert "text = \"取消\"" in toast, "进度卡没有取消按钮"

for marker in ("go_on == false", "user_aborted = true", "reapSubProcess(pid, user_aborted", "已取消下载", "已取消缓存"):
    assert marker in cache, f"缺少取消收口: {marker}"
assert cache.count("user_aborted = true") >= 2, "下载/缓存应各有一处取消"
assert cache.count("reapSubProcess(pid, user_aborted") >= 2, "取消后应各回收一次子进程"
print("progress_cancel_contract=1")
PY
[ "$?" -eq 0 ] || fail "可取消进度契约未通过"

case_finish
