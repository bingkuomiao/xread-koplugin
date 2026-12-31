#!/bin/bash
# TC-385 0.8.164 审查建议修复第十二轮：首页骨架/简介补全/连通测试作用域回收
CASE_ID="385_08164_review_fixes_round12"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-385 审查建议修复第十二轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 首页骨架：home scope 在 0.15s 定时器前关闭时也要复位 pending 并关闭骨架，避免卡死/永久跳过
hs = read("home/home_screen")
assert 'local function clear_skeleton_pending()' in hs
assert 'skel_cleanup = LC.add_cleanup(lscope, function()' in hs
assert 'self._home_skeleton_pending = false' in hs
assert 'Safe.safe(function() skel:close() end)' in hs
assert 'clear_skeleton_pending()\n                    skel:close()' in hs

# 2) 简介补全：离开首页/子进程失败时释放 TRIED，返回首页仍可重试；成功结果保持本会话只试一次
bi = read("book/book_intro")
assert 'local settled, cleanup_entry = false, nil' in bi
assert 'cleanup_entry = LC.add_cleanup(scope, function()' in bi
assert 'if not settled then TRIED[key] = nil end' in bi
assert 'on_fail = function()' in bi
assert 'settled = true\n            detach_cleanup()' in bi

# 3) 连通测试：关闭测试管理弹窗时作废在飞回调，避免迟到结果写已关闭控件
mt = read("menus/test")
assert 'LC.add_cleanup(dialog_scope, function()' in mt
assert 'test_gen = test_gen + 1' in mt
assert 'test_running = false' in mt

print("review_fixes_round12=PASS")
PY
[ "$?" -eq 0 ] || fail "第十二轮审查建议修复静态契约未通过"

echo "PASS: TC-385 static contracts"
