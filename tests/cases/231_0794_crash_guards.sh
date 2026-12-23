#!/bin/bash
# TC-231 0.7.94：异常退出护栏（GestureBridge 未定义 xSafe / UIManager nil action）
CASE_ID="231_0794_crash_guards"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-231 0.7.94 异常退出护栏"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

for p in root.rglob("*.lua"):
    text = p.read_text(encoding="utf-8", errors="ignore")
    assert "xSafe" not in text, "残留未定义全局 xSafe: %s" % p.relative_to(root)

gb = read("xread/home/gesture_bridge.lua")
assert "local ok_action, consumed = Safe.safe(function()" in gb, \
    "GestureBridge.dispatch 仍未走局部 Safe.safe"
assert "local ok_base, consumed = Safe.safe(function()" in gb, \
    "GestureBridge.handle 仍未走局部 Safe.safe"

qg = read("xread/core/queue_guard.lua")
assert "_xread_schedule_guarded" in qg and "not callable(action)" in qg, \
    "UIManager 调度护栏缺少非法 action 拦截"
main = read("main.lua")
assert 'require("xread.core.queue_guard")' in main and "QueueGuard.setup()" in main, \
    "插件初始化未安装 UIManager 调度护栏"
meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

for rel in ("xread/home/gesture_bridge.lua", "xread/core/queue_guard.lua", "main.lua"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("crash_guards_static=1")
PY
[ "$?" -eq 0 ] || fail "0.7.94 崩溃护栏静态契约未通过"

emu_start "home" "crash_guard_unit"
emu_wait_mark "flow=crash_guard_unit done" 60
emu_settle 1
assert_no_fatal
grep -q 'queue_guard_drop=true' "$EMU_LOG" || fail "nil action 未被安全丢弃"
grep -q 'queue_guard_valid=1' "$EMU_LOG" || fail "合法延时任务被误伤"
grep -q 'gesture_bridge_dispatch=true' "$EMU_LOG" || fail "GestureBridge.dispatch 回调未正常执行"
grep -q 'gesture_bridge_handle=true' "$EMU_LOG" || fail "GestureBridge.handle 指针分支未正常执行"

case_finish
emu_stop