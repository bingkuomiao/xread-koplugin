#!/bin/bash
# TC-387 0.8.166 审查修复第十四轮：本地书架打开目标文档校验/连点代次收口
CASE_ID="387_08166_review_fixes_round14"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-387 审查修复第十四轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
lb = C.read_text("quick/local_books", plugin)

# 1) _whenReaderPainted 轮询重试必须继续携带 expected：否则第二拍起 expected=nil，
#    换文档尚未完成时会把旧文档误判为 ready，提前触发 after_open 关书架露出首页。
assert 'local same_doc = (expected == nil) or (inst and inst.document and inst.document.file == expected)' in lb
assert '_whenReaderPainted(self, callback, tries + 1, expected)' in lb
assert '_whenReaderPainted(self, callback, tries + 1)' not in lb

# 2) 本地书打开加代次：连点第二本后旧 doOpen 不再切换文档，旧延迟回调不再关闭书架/触发 after_open。
assert 'local open_gen = (self._local_open_gen or 0) + 1' in lb
assert 'local function still_current() return self._local_open_gen == open_gen end' in lb
assert 'local function deliver_after_open()\n            if after_open and still_current() then after_open() end\n        end' in lb
assert 'local function doOpen()\n            if not still_current() then return end' in lb
assert lb.count('_whenReaderPainted(self, deliver_after_open, 0, path)') == 2
assert 'Timer.next_tick(deliver_after_open, Timer.app_scope())' in lb

print("review_fixes_round14=PASS")
PY
[ "$?" -eq 0 ] || fail "第十四轮审查建议修复静态契约未通过"

echo "PASS: TC-387 static contracts"
