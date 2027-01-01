#!/bin/bash
# TC-398 0.8.178 审查修复第二十四轮：页脚章内页码估算兜底对 toc 做类型保护，避免 toc 为空时 #toc 崩溃
CASE_ID="398_08178_review_fixes_round24"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-398 审查修复第二十四轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY2'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
cl = C.read_text("quick/comic_landing", plugin)

assert 'local span = doc_span or (type(toc) == "table" and #toc > 0 and #toc) or 1' in cl, "页码估算兜底未对 toc 做类型保护"
assert 'doc_span or (#toc' not in cl, "仍存在直接对可能为 nil 的 toc 取长度"

start = cl.index('ReaderFooter.textGeneratorMap.page_progress = function(footer)')
end = cl.index('ReaderFooter.textGeneratorMap.book_chapter = function(footer)')
body = cl[start:end]
idx = body.index('local span = doc_span or (type(toc) == "table" and #toc > 0 and #toc) or 1')
tail = body[idx:]
assert 'return logpick("estimate", string.format("%d / %d", in_ch, avg))' in tail, "估算兜底输出丢失"
assert 'return logpick("raw", string.format("%d / %d", pageno, pages))' in tail, "原始页码兜底输出丢失"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("quick/comic_landing", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 quick/comic_landing: {p.stderr}"
print("review_fixes_round24=PASS")
PY2
[ "$?" -eq 0 ] || fail "第二十四轮审查修复静态契约未通过"

echo "PASS: TC-398 footer page progress nil toc guard"
