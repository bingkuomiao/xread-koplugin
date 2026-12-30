#!/bin/bash
# TC-363 0.8.145 流程复查：搜索失败不再叠「没有找到」空态弹窗 / 加入书架后台任务启动失败及时收口
CASE_ID="363_08145_flow_review_round2"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-363 0.8.145 代码流程复查修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

fh = read("feature/feature_home")

# 1) 搜索失败路径必须提前 return：只弹「搜索失败」，不能再排 next_tick 弹「没有找到」空态
seg = fh[fh.index("function(ok_s, data, err)"):fh.index("local items = {}")]
fail_start = seg.index("if not ok_s then")
fail_end = seg.index("finish_search()", seg.index("if err == \"已取消\""))
fail_block = seg[fail_start:fail_end + len("finish_search()") + 80]
assert "if err == \"已取消\" then finish_search() else finish_search(T(_(\"搜索失败：%1\")" in seg, \
    "搜索失败分支缺少明确失败提示"
assert "return" in seg[fail_start:seg.index("local found =")], "搜索失败分支未提前 return，仍会弹「没有找到」空态弹窗"
assert seg.index("return") < seg.index("local found ="), "搜索失败分支顺序错误"
assert "local found = type(data) == \"t\" and" not in seg
assert "local found = type(data) == \"table\" and data.items or {}" in seg, "成功空结果分支被破坏"

# 2) 搜索结果「加入书架」：clientTask 启动失败（fork 失败/被禁用）要关闭进度卡并提示失败
add_seg = fh[fh.index("local function finish_add(ok_save, _data, save_err)"):fh.index("SHARED.services.menu_entries.showMoreListPanel(self, _(\"搜索结果\")")]
for token in (
    "Safe.safe(function() ProgressToast.close_if(\"home_add\") end)",
    "加入书架失败",
    "local new_task, add_err = SHARED.services.backend.clientTask(self, \"home.add\"",
    "end, finish_add, { timeout = 20, scope = home_scope or Timer.app_scope() })",
    "if not task_add and add_err ~= \"unavailable\" then finish_add(false, nil, add_err or \"无法启动后台任务\") end",
):
    assert token in add_seg, "加入书架流程缺少: " + token
assert "self.meta_cache:mergeShelf(books, self.meta_cache:getShelf(nil) or {})" in add_seg, \
    "加入书架成功后书架合并丢失本地缓存"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("feature/feature_home", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, "语法错误 feature_home: %s" % p.stderr
print("08145_flow_review_contract=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.145 流程复查修复静态契约未通过"

case_finish
