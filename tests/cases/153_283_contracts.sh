#!/bin/bash
# TC-153 0.6.283：feature_quick_actions 拆成 xread/quick/*，只留装配层
#
# 约束：
#   1) 装配层 ≤60 行，且 M.setup 只按顺序 install 六个模块；
#   2) 七个 install 模块 + 四个共用件都在，且都是 return M 的模块；
#   3) 单文件不得超过 800 行（拆分的意义在于此）；
#   4) 换章闭环状态机唯一入口在 quick/turn.lua（旧的开环写法不许回流）。
set -u
CASES_DIR="$(cd "$(dirname "$0")" && pwd)"
# 0.7.0：默认根改成仓库内源码（原来硬编码开发机 /root/work/…，本机根本没有该目录，
# 这批复核用例长期只能靠 XREAD_SRC 手动指定才跑得起来）
ROOT="${XREAD_SRC:-$(cd "$(dirname "$0")/../.." && pwd)/xread.koplugin}"
cd "$ROOT" || { echo "RESULT: FAIL; 源码目录不存在"; exit 0; }

PYTHONPATH="$CASES_DIR/../lib${PYTHONPATH:+:$PYTHONPATH}" python3 - "$ROOT" <<"PY"
import os, re, sys

root = sys.argv[1]

def read(rel): return __import__("xread_contract").read_text(rel, root)

agg = read("xread/feature/feature_quick_actions.lua")
lines = agg.count("\n") + 1
assert lines <= 60, f"装配层 {lines} 行，超过 60"
assert "Chapter" not in agg
for mod in ("local_books", "reading_ops", "reader_page", "comic_landing", "footer", "close"):
    assert f'require("xread.quick.{mod}").setup(env)' in agg, f"装配层缺 {mod}"
assert 'require("xread.quick.landing")' in read("xread/quick/reader_page.lua"), \
    "换章桥安装调用不在 reader_page 原位置"
assert "M.endOfBookTailPlan" in agg and "M.listExportedBooks" in agg, "旧导出入口没转发"

mods = ["local_books", "reading_ops", "reader_page", "landing", "comic_landing",
        "footer", "close", "common", "turn", "tail_plan", "local_index"]
for m in mods:
    p = f"xread/quick/{m}.lua"
    assert os.path.exists(os.path.join(root, p)), f"缺 {p}"
    src = read(p)
    assert "return M" in src, f"{p} 不是模块"
    n = src.count("\n") + 1
    assert n <= 800, f"{p} {n} 行，超过 800"

turn = read("xread/quick/turn.lua")
assert "function M.begin(SHARED, reason)" in turn and "function M.finish(SHARED)" in turn, "换章闭环入口不对"
for p in ("xread/quick/reader_page.lua", "xread/quick/landing.lua", "xread/quick/close.lua"):
    assert "_chapter_turning = true" not in read(p), f"{p} 又出现开环直写 _chapter_turning"

# 装配顺序：本地书架 → 阅读操作 → 页事件 → 漫画落点 → 页脚 → 关书
order = [agg.index(f'xread.quick.{m}') for m in
         ("local_books", "reading_ops", "reader_page", "comic_landing", "footer", "close")]
assert order == sorted(order), "装配顺序被打乱"

print("p_283=1")
PY
rc=$?
if [ $rc -ne 0 ]; then
    echo "RESULT: FAIL; 0.6.283 快捷面板拆分契约未通过"
else
    echo "RESULT: PASS"
fi
