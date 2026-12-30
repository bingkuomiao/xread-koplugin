#!/bin/bash
# TC-358 0.8.140 维护管理「退出」改走 KOReader 原生 Exit 事件链，恢复 Kindle 状态栏
CASE_ID="358_08140_exit_native_event"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-358 维护管理退出走原生 Exit 事件链"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

t = read("menus/test")
assert 'local Event = require("ui/event")' in t, "维护管理未引入 ui/event"
assert 'UIManager:broadcastEvent(Event:new("Exit"))' in t, "退出按钮未广播原生 Exit 事件"
assert 'UIManager:quit()' not in t, "退出按钮仍直接调用 UIManager:quit，绕过 onExit/状态栏恢复"

m = read("main")
start = m.index("function XRead:onExit()")
block = m[start:m.index("\nend", start) + 4]
assert 'Lifecycle.close_all("exit")' in block, "XRead:onExit 未收口生命周期"
assert "showKindleStatusBar" in block, "XRead:onExit 未恢复 Kindle 状态栏"
assert "xread.menus.autosleep" in block and "show_kindle_statusbar" in block, "XRead:onExit 缺少 autosleep 兜底恢复"

flow = (plugin / "dev/autotest_home_flow.lua").read_text()
assert 'ev.handler == "onExit"' in flow, "验收 flow 未观测 Exit 事件"
assert "has_ui=%s s=%d r=%d e=%d q=%d" in flow, "验收 flow 未区分 Exit 事件与 quit 直调"
print("exit_native_event_contract=PASS")
PY
[ "$?" -eq 0 ] || fail "维护管理退出 Exit 事件链契约未通过"

case_finish