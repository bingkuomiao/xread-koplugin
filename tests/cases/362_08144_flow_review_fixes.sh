#!/bin/bash
# TC-362 0.8.144 流程审查修复：取消登录提示 / 章节切换收口 / 整本缓存防重入 / 导出 task 关闭 / 封面轮询超时 / 漫画在途记录清理
CASE_ID="362_08144_flow_review_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-362 0.8.144 代码流程审查修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 账号登录：用户主动取消（已取消登录）不再弹「登录失败」，且失败提示仍在回调等待方之后
bk = read("net/backend")
fin = bk[bk.index("local function finish(ok, data_or_err)"):bk.index("local function cancel_pending")]
assert 'for _i, fn in ipairs(list) do Safe.safe(fn, false, data_or_err) end' in fin, "登录失败未先通知等待方"
assert fin.count('SHARED.services.feedback.showInfo(self, { title = _("登录失败")') == 1, "登录失败提示数量异常"
assert '\n            SHARED.services.feedback.showInfo(self, { title = _("登录失败")' not in fin, \
    "取消登录仍会弹登录失败提示"
show_i = fin.index('SHARED.services.feedback.showInfo(self, { title = _("登录失败")')
if_pos = fin.rfind("if not cancelled then", 0, show_i)
assert if_pos >= 0 and "\n            end" not in fin[if_pos:show_i] and "\n        end" not in fin[if_pos:show_i], \
    "登录失败提示未收进 if not cancelled 分支"
assert fin.index("for _i, fn in ipairs(list) do Safe.safe(fn, false, data_or_err) end") < show_i, \
    "登录失败卡会先于等待卡关闭"

# 2) 章节切换：打开超时立即收口进度卡并在途键，避免同章重试被 dedupe 吞掉
oc = read("session/open_chapter")
for token in (
    "self._chapter_switch_finish = nil",
    "if self._chapter_switch_finish == finish then self._chapter_switch_finish = nil end",
    "self._chapter_switch_finish = finish",
    'ProgressToast.close_if(key)',
):
    assert token in oc, "章节切换收口缺少: " + token
oh = read("feature/feature_open_html")
seg = oh[oh.index("elseif resume_tries > 60 then"):oh.index("else\n            Timer.fire(\"open_html\", 0.05, waitReaderShown, open_scope)")]
for token in ("self._chapter_switch_finish", "if type(f) == \"function\" then f() end"):
    assert token in seg, "打开超时未立即关闭章节切换进度卡/清在途键: " + token

# 3) 整本缓存：同一本书防重入；进度循环异常仍回收子进程、关闭 task scope、释放锁
co = read("feature/cache/cache_ops")
for token in (
    "local active_cache_books = {}",
    "if active_cache_books[stem] then",
    "local progress_ok, progress_err = guard(function()",
    "reapSubProcess(pid, user_aborted or timed_out or not progress_ok)",
    "if not progress_ok then",
    "close_task()",
    "release_book()",
):
    assert token in co, "整本缓存流程缺少: " + token
seg = co[co.index("reapSubProcess(pid, user_aborted"):co.index("if user_aborted then")]
assert "close_task()" in seg and "release_book()" in seg, "缓存进度异常分支未关闭 task/释放锁"

# 4) 整本导出：进度窗口异常分支补 close_task，避免 task scope 泄漏
dl = read("feature/cache/download")
seg = dl[dl.index("if not progress_ok then"):]
seg = seg[:seg.index("Err.safe(\"cache\", \"export.reap\"")]
assert "close_task()" in seg, "导出异常分支未关闭 task scope"

# 5) KPW3 耗电：封面异步子进程轮询加总超时，挂住 20s 后杀子进程并清在途标记
cp = read("cache/cover_pipeline")
for token in (
    "local started = os.time()",
    "os.time() - started >= 20",
    "ffiutil.terminateSubProcess(pid)",
    'cc:markFailed(book, max_w, max_h, "timeout")',
):
    assert token in cp, "封面异步轮询缺少超时收口: " + token

# 6) 漫画打开：上下文切换放弃旧打包进程时同步清掉 _comic_open_fork 在途记录
cm = read("feature/cache/comic_open")
assert 'if inf and inf.pid == pid then SHARED.tasks:set("comic_prefetch", "_comic_open_fork", nil) end' in cm, \
    "漫画打开放弃旧打包进程后未清在途记录"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("net/backend", "session/open_chapter", "feature/feature_open_html",
            "feature/cache/cache_ops", "feature/cache/download",
            "cache/cover_pipeline", "feature/cache/comic_open"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08144_flow_review_contract=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.144 流程审查修复静态契约未通过"

case_finish
