#!/bin/bash
# TC-353 流程审查 P1~P3 修复契约
# ① 漫画关书裁剪必须使用清空 is_comic 之前保存的 closing_comic；
# ② 首次开书失败走 _abortOpenAttempt 恢复首页心跳/封面重试，阅读中换章失败只收尾不关 book scope；
# ③ 漫画并流等待超时必须终止并回收遗留子进程、清 _comic_open_fork、隔离 .part，并转异步 quick 兜底。
CASE_ID="353_review_p123_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-353 流程审查 P1~P3 修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])

def rd(key):
    return C.read_text(key, plugin)

cl = rd("quick/close")
assert "local trim_comic = closing_comic" in cl, "漫画关书裁剪未使用清空前的 closing_comic"
assert 'local trim_comic = SHARED.session:get("is_comic") and true or false' not in cl, \
    "漫画关书裁剪仍读取已被清空的 is_comic"

ob = rd("session/open_book")
assert "api._abortOpenAttempt = function(self) if self._opening_book then api._cancelOpenBook(self) else api._finishOpenAttempt(self) end end" in ob, \
    "缺少开书失败统一收尾 _abortOpenAttempt"
assert "api._abortOpenAttempt" in ob[ob.index("api._finishOpenAttempt"):], "首次开书失败未区分恢复首页链路"

oc = rd("session/open_chapter")
assert oc.count("SHARED.services.open_book._abortOpenAttempt(self)") == 3, "开章失败路径未全部走 _abortOpenAttempt"
assert oc.count("SHARED.services.open_book._finishOpenAttempt(self)") == 1, "开章成功路径应保留 _finishOpenAttempt"

pf = rd("session/prefetch")
assert "ob._abortOpenAttempt(self)" in pf, "预取打开异常未恢复开书收尾"

co = rd("feature/cache/comic_open")
seg = co[co.index("join_inflight"):co.index("startAsyncPack(opts, false)")]
branch = seg[seg.index("if (not still) or (os.time() - join_started > 90)"):]
branch = branch[:branch.index("return false")]
assert "ffiutil.terminateSubProcess(inflight.pid" in branch, "并流超时未终止仍存活的打包子进程"
assert "LocalUtil.reapSubProcessAsync(inflight.pid" in branch, "并流超时未回收子进程"
assert "SHARED.tasks:set(\"comic_prefetch\", \"_comic_open_fork\", nil)" in branch, "并流失败未清理 _comic_open_fork"
assert "part_isolated" in branch, "并流失败未隔离 .part 临时文件"
assert "startAsyncPack(quickPackOpts(), true)" in branch, "并流超时未转异步 quick 兜底"
assert "fallbackSync(true)" not in branch, "并流超时仍直接主线程同步兜底"
print("review_p123_contracts=PASS")
PY

case_finish