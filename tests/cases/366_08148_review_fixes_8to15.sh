#!/bin/bash
# TC-366 0.8.148 审查问题 8-15 修复契约（登录等待方 scope 隔离 / 目录预取退避落盘 / 探活代次 / 封面重试不误杀 / 服务端进度派生章号 / 时间工具统一）
CASE_ID="366_08148_review_fixes_8to15"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-366 0.8.148 审查问题 8-15 修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 8) 并发登录：每个等待方独立 scope 清理/取消回调，底层登录任务使用独立任务 scope
bk = read("net/backend")
assert "local function ensure_login_async(api, ctx, self, on_done, opts)" in bk, "缺少异步登录合并实现"
for token in (
    'LC.task("backend.login." .. tostring(login_seq), app_scope)',
    "waiter.cleanup = LC.add_cleanup(caller_scope, function()",
    'Safe.safe(waiter.on_cancel, "scope_cancelled")',
    "{ scope = login_scope, timeout = opts.timeout, on_scope_cancel = cancel_pending }",
    "cleanup_login_waiters(ctx.SHARED, self, list, false, true, \"cancelled\")",
):
    assert token in bk, "并发登录等待方隔离缺少: " + token
assert "self._login_cancel = opts.on_cancel" not in bk, "登录取消回调仍被首个/后续调用方覆盖"
ob = read("session/open_book")
ob_branch = ob[ob.index("if self._opening_book then"):ob.index("api._settlePreviousBook(self, book)")]
assert 'L.close_key("book", "open_book_replace")' in ob_branch and \
       "cancelLogin(self)" not in ob_branch, "切换书仍全局取消共享登录，应只关闭旧等待方 scope"

# 9) bg_cache fork 退避回写父进程：失败标记落盘，父进程回收子进程时读取并更新共享退避
bg = read("session/bg_cache")
for token in (
    'local fail_marker = BOOK_DIR .. "/meta/.bgdir_fail_" .. D.XUtil.hash64(backoff_key)',
    "LocalUtil.writeAtomicFile(fail_marker, tostring(until_ts))",
    "if until_ts > os.time() then backoff[backoff_key] = until_ts end",
):
    assert token in bg, "目录预取退避父进程回写缺少: " + token
assert "backoff[backoff_key] = os.time() + 300" not in bg, "仍只在 fork 子进程内写退避表，父进程不可见"

# 10) withBackend 探活回调校验地址与连接代次，连接提示只关闭本次弹框
wseg = bk[bk.index("function api.withBackend"):bk.index("function api._backendUsable")]
for token in (
    "local seq = tonumber(self._conn_seq) or 0",
    "connecting_box = showConnectingToast(self, addr)",
    "if api.backendAddress(self) ~= addr or (tonumber(self._conn_seq) or 0) ~= seq then",
    "if connecting_box then hideConnectingToast(self, connecting_box) end",
):
    assert token in wseg, "withBackend 探活代次/提示框收口缺少: " + token
toast_seg = bk[bk.index("local function showConnectingToast"):bk.index("local function hideConnectingToast")]
assert "local prev = self._connecting_box" in toast_seg, "新连接提示未先关闭旧提示框，重叠探活会遗留孤儿弹框"

# 11) 停止封面重试只取消重试定时器，不误杀普通封面队列/在途下载
cp = read("cache/cover_pipeline")
stop = cp[cp.index("function api._stopCoverRetryLoop"):]
assert 'Timer.cancel_contains("cover.")' not in stop, "停止封面重试仍按前缀误杀普通封面定时器"
assert 'Timer.cancel(Timer.key_for(self, "cover.round"))' in stop and \
       'Timer.cancel(Timer.key_for(self, "cover.next"))' in stop, "封面重试未只取消自身 timer key"
assert "terminateSubProcess" not in stop and "self._cover_pids = {}" not in stop, \
    "停止封面重试仍在杀普通在途封面子进程"

# 12) applyServerProgress 同步派生章号字段，避免 Hero/书架章节号滞后或错配
mc = read("cache/meta_cache")
ap = mc[mc.index("function MetaCache:applyServerProgress"):mc.index("function MetaCache:replaceShelfBook")]
for token in (
    "ChapterNo.posFromDur(chapters, zero",
    "b.durChapterNo, b.durChapterNoAt = no, zero",
    "b.durChapterNo, b.durChapterNoAt = nil, nil",
    "b.durChapterNoAt = tonumber(p.durChapterNoAt) or dur",
):
    assert token in ap, "服务端进度派生章号字段缺少: " + token

# 13/14 已在 0.8.147 修复：保留回归断言，确认后续改动未回退
fbs = read("feature/feature_book_settings")
assert "LocalUtil.writeAtomicFile(txt_path, table.concat(parts))" in fbs, "简繁重写原子写回退"
dl = read("feature/cache/download")
assert "ffiutil.isSubProcessDone(pid, false)" in dl and \
       "if not alive then child_exited = true; break end" in dl, "下载导出子进程退出检测回退"

# 15) 时间工具统一：秒/毫秒入口在 util；Hero/home_sync 不再各自换算或直调 os.date
ut = read("core/util")
for token in (
    "function M.toMillis(v)",
    "function M.toSeconds(v)",
    "function M.formatReadingTime(v, now_sec, today_prefix)",
    "function M.normTime(v)",
):
    assert token in ut, "统一时间工具缺少: " + token
lu = read("core/local_util")
for token in ("M.toMillis = XUtil.toMillis", "M.toSeconds = XUtil.toSeconds",
              "M.nowMs = XUtil.nowMs", "M.formatReadingTime = XUtil.formatReadingTime"):
    assert token in lu, "LocalUtil 未透传统一时间工具: " + token
hs = read("feature/home_sync")
assert "local function norm_time(v) return LocalUtil.toMillis(v) end" in hs, "home_sync 仍在自行换算时间"
assert "local function now_ms() return LocalUtil.nowMs() end" in hs, "home_sync 仍在自行拼毫秒 now"
fh = read("feature/feature_home")
assert "LocalUtil = env.LocalUtil" in fh, "feature_home 未向 home_sync 注入 LocalUtil"
ph = read("core/plugin_host")
assert '"XRead", "SHARED", "BackendProbe", "Ctx", "LocalUtil"' in ph, "feature_home 装配缺 LocalUtil"
hi = read("home/hero_info")
assert "LocalUtil.formatReadingTime(read_time, os.time(), _(\"今天 \"))" in hi and "os.date(" not in hi, \
    "Hero 仍直调 os.date 或未走统一格式化"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("net/backend", "session/bg_cache", "cache/cover_pipeline", "cache/meta_cache",
            "core/util", "core/local_util", "home/hero_info", "feature/home_sync",
            "feature/feature_home", "core/plugin_host"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)

print("08148_review_fixes_8to15_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.148 审查问题 8-15 修复静态契约未通过"

LUA_TEST="/tmp/xread_08148_time_unit_test.lua"
cat > "$LUA_TEST" <<'LUA'
package.path="./?.lua;"..package.path
local X = require("xread.core.util")
assert(X.toMillis(1760000000) == 1760000000000, "秒→毫秒换算错误")
assert(X.toMillis(1760000000123) == 1760000000123, "毫秒不应二次放大")
assert(X.toMillis(0) == 0 and X.toMillis(-5) == -5, "0/负时间戳应原样保留")
assert(X.toSeconds(1760000000) == 1760000000, "秒→秒被误缩放")
assert(X.toSeconds(1760000000123) == 1760000000, "毫秒→秒未取整")
assert(X.toSeconds(0) == 0, "0 秒应保持 0")
assert(X.formatReadingTime(0) == "", "无阅读时间应返回空串")
local now = os.time()
local t = os.date("*t", now)
local today10 = os.time({ year=t.year, month=t.month, day=t.day, hour=10, min=30, sec=0 })
assert(X.formatReadingTime(today10 * 1000, now, "今天 ") == "今天 10:30", "今天 HH:MM 格式化错误")
local prev = os.time({ year=t.year, month=t.month, day=t.day - 1, hour=9, min=5, sec=0 })
assert(X.formatReadingTime(prev * 1000, now, "今天 ") == os.date("%m月%d日 ", prev) .. "09:05",
    "跨日 MM月DD日 HH:MM 格式化错误")
print("08148_time_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LUA_TEST" ) || fail "0.8.148 时间工具纯 Lua 单测未通过"
rm -f "$LUA_TEST"

case_finish
