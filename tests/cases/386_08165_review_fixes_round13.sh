#!/bin/bash
# TC-386 0.8.165 审查建议修复第十三轮：首页刷新回调跨 scope 收口（最近阅读/更新失败/冷启动书架）
CASE_ID="386_08165_review_fixes_round13"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-386 审查建议修复第十三轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

fh = read("feature/feature_home")

# 1) 最近阅读刷新：离开首页（left_scope）不再弹失败 toast；失败提示绑定首页 scope 且仅在首页仍存活时显示
assert 'local home_scope = LC and type(LC.current) == "function" and LC.current("home") or nil' in fh
assert 'if not ok and books == "left_scope" then return end' in fh
assert 'if not MiuiHome.is_shown() or not live_home(self) then return end' in fh
assert 'end, home_scope or Timer.app_scope())' in fh

# 2) 首页「更新」失败提示：next_tick 绑定首页 scope，并在弹窗前确认首页仍存活，避免离开首页后弹窗遗留到其他界面
assert 'if not live_home(self) then return end\n                                    SHARED.services.backend.showBackendIssue(self, {' in fh
assert 'end, lscope or Timer.app_scope())' in fh

hs = read("home/home_screen")

# 3) 首页冷启动拉书架：home scope 关闭触发 left_scope 时直接收口，不弹「首页加载失败」到其他界面
assert 'if not ok and res == "left_scope" then return end' in hs

print("review_fixes_round13=PASS")
PY
[ "$?" -eq 0 ] || fail "第十三轮审查建议修复静态契约未通过"

echo "PASS: TC-386 static contracts"
