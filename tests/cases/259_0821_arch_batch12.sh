#!/bin/bash
# TC-259 0.8.21 架构收敛第十二批：quick→book 清零（组合根经 Ctx 注入 BookExport/ReadingStats）
CASE_ID="259_0821_arch_batch12"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-259 0.8.21 架构收敛第十二批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

# 1) quick 层不得再静态依赖 book 层
quick = sorted((plugin / "xread/quick").glob("*.lua"))
for p in quick:
    text = p.read_text(encoding="utf-8")
    for lineno, line in enumerate(text.splitlines(), 1):
        code = line.split("--", 1)[0]
        assert 'require("xread.book.' not in code, f"{p.name}:{lineno} 仍有 quick→book 反向边"

# 2) 组合根经 Ctx 注入 BookExport / ReadingStats，且保持顶层装配面不扩张
main = read("main.lua")
assert 'local ReadingStats = require("xread.book.reading_stats")' in main, "组合根未加载 ReadingStats"
assert "BookExport = BookExport, ReadingStats = ReadingStats" in main, "Ctx 未注入 BookExport/ReadingStats"
host = read("xread/core/plugin_host.lua")
m = re.search(r'name = "feature_quick_actions".*?deps = \{([^}]*)\}', host, re.S)
assert m and '"Ctx"' in m.group(1), "feature_quick_actions 依赖声明缺 Ctx"

# 3) quick 各模块改为从 env.Ctx 取依赖；local_index 提供 init
qa = read("xread/feature/feature_quick_actions.lua")
assert 'require("xread.quick.local_index").init(env)' in qa, "feature_quick_actions 未初始化 local_index"
idx = read("xread/quick/local_index.lua")
assert "function M.init(env)" in idx and "env.Ctx and env.Ctx.BookExport" in idx, "local_index 未从 Ctx 接 BookExport"
lb = read("xread/quick/local_books.lua")
assert 'require("xread.book' not in lb and "env.Ctx and env.Ctx.BookExport" in lb, "local_books 未从 Ctx 接 BookExport"
close = read("xread/quick/close.lua")
assert 'require("xread.book' not in close and "env.Ctx and env.Ctx.ReadingStats" in close, "close 未从 Ctx 接 ReadingStats"
ops = read("xread/quick/reading_ops.lua")
assert 'require("xread.book' not in ops and "env.Ctx and env.Ctx.ReadingStats" in ops, "reading_ops 未从 Ctx 接 ReadingStats"

# 4) reader_page 位置文案改用 core.chapter_no 纯函数，不再依赖 book.catalog_view
rp = read("xread/quick/reader_page.lua")
assert 'require("xread.core.chapter_no")' in rp and '"xread.book.catalog_view"' not in rp, "reader_page 未切到 core.chapter_no"
assert "local function posLabel(" in rp and "CatalogView.posLabel" not in rp, "reader_page 仍调用 CatalogView.posLabel"

# 5) 矩阵 / 棘轮同步收紧
t243 = (root / "tests/cases/243_0800_architecture_bounds.sh").read_text(encoding="utf-8")
assert '"quick":   {"core", "data", "panels", "uikit", "reader", "quick"}' in t243, "243 矩阵未移除 quick→book 允许项"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58, "58 依赖边棘轮未收紧到 675"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/core/plugin_host.lua", "xread/feature/feature_quick_actions.lua",
            "xread/quick/local_index.lua", "xread/quick/local_books.lua",
            "xread/quick/close.lua", "xread/quick/reading_ops.lua", "xread/quick/reader_page.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch12_0821=1 quick_to_book=0")
PY
[ "$?" -eq 0 ] || fail "0.8.21 架构收敛第十二批契约未通过"

case_finish