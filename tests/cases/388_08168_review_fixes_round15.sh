#!/bin/bash
# TC-388 0.8.168 审查修复第十五轮：切换书源确认回调 scope / 书架管理弹窗关闭后在途回调收口
CASE_ID="388_08168_review_fixes_round15"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-388 审查修复第十五轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
ro = C.read_text("quick/reading_ops", plugin)
srv = C.read_text("menus/server", plugin)

# 1) 切换书源确认回调必须携带 app scope：LC.next_tick(fn, nil) 会静默丢弃，
#    否则点「切换」只关闭确认框，书源切换永不执行。
needle = "WallClock.next_tick(function() guard(function() doSwitchBookSource(self) end) end, WallClock.app_scope())"
assert needle in ro
assert "doSwitchBookSource(self) end) end)\n" not in ro

# 2) 书架管理弹窗关闭标记/存活判断：关闭、点卡片外、返回按钮、删除成功重建前都走统一收口。
for token in (
    "local dialog_closed = false",
    "local function markClosed()",
    "local function closeDialog()",
    "local function dialog_alive()",
    "return not dialog_closed and home_alive()",
    "if not ok or not dialog_alive() then return end",
    "if not dialog_alive() then return end\n                        closeDialog()\n                        api.showShelfManage(self)",
    "if not dialog_alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end",
    "if not dialog_alive() then return end\n                local Backend = SHARED.services.backend",
    "if not dialog_alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end\n                    local function on_done",
    "if dialog_alive() then Safe.safe(MessageBox.toast",
    "function DialogClass:onClose()\n            Repaint.close(self)   -- 0.6.132：close 自带 full\n            markClosed()",
    "closeDialog()\n            return true",
):
    assert token in srv, "缺少书架管理弹窗关闭收口语义: " + token

# 3) 旧缺陷形态不得回归：弹窗关闭后 on_done/移动分组仍只看 home scope 而重开弹窗或弹分组菜单。
assert "if not ok or not home_alive() then return end\n                    local Backend" not in srv
assert "if not home_alive() or not Backend.isAuthEpoch(self, auth_epoch) then return end\n                        local groups" not in srv

# 4) 修改文件可被 LuaJIT 解析。
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("quick/reading_ops", "menus/server"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"

print("review_fixes_round15=PASS")
PY
[ "$?" -eq 0 ] || fail "第十五轮审查建议修复静态契约未通过"

echo "PASS: TC-388 static contracts"
