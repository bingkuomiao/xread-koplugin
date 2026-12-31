#!/bin/bash
# TC-381 0.8.160 审查建议修复第八轮：兜底更新失败恢复、简介补全 fork 失败回退、启动管理弹窗关闭后刷新保护
CASE_ID="381_08160_review_fixes_round8"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-381 审查建议修复第八轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 更新兜底同步分支：安装抛异常时必须走 finish_fail，不能永久卡住 _update_installing
up = read("menus/update")
assert 'local ok_run, run_id, run_text = Err.safe("update", "update.apply.fallback", nil, function()' in up
assert 'if not ok_run then' in up and 'Timer.next_tick(function() finish_fail(reason) end, Timer.app_scope())' in up
assert 'local reason = run_text or run_id' in up

# 2) 简介补全：Subproc.start fork 失败要回滚 TRIED，允许后续重试
bi = read("book/book_intro")
assert 'if not pid then\n        TRIED[key] = nil\n        return false\n    end' in bi

# 3) 开机界面管理：弹窗关闭后刷新回调不得再对旧弹窗标脏
bm = read("menus/boot_manage")
assert 'local function dialogAlive()' in bm
assert 'return dialog and not dialog._miu_closed and UIManager:isWidgetShown(dialog)' in bm
assert 'if dialogAlive() then Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect) end' in bm
assert 'if dialogAlive() then Repaint.setDirty(dialog, Repaint.panel_mode(), Repaint.region_of(pin_row, pin_change_row) or dialog._xread_panel_rect) end' in bm
assert 'if dialog then Repaint.setDirty' not in bm

print("review_fixes_round8=PASS")
PY
[ "$?" -eq 0 ] || fail "第八轮审查建议修复静态契约未通过"

echo "PASS: TC-381 static contracts"
