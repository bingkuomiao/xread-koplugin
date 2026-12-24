#!/bin/bash
# TC-193 0.7.24 P0-a/P0-b 代码契约静态校验
# 覆盖：
#   P0-a 开书首章预取按 force 起跑；云端改章取消旧目标章预取并改预取云端章；
#   P0-b 缓存命中时挂首帧前云端判定闸门：不阻塞先开本地章，云端更靠后由回调
#        在首帧前接管（prepaint_takeover），非更靠后只记一行日志；超时有日志。
CASE_ID="193_p0_open_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-193 P0-a/P0-b 代码契约"

REPO="${XREAD_REPO:-$(cd "$(dirname "$0")/../.." && pwd)}"
ob="$REPO/xread.koplugin/xread/session/open_book.lua"
pf="$REPO/xread.koplugin/xread/session/prefetch.lua"
fo="$REPO/xread.koplugin/xread/feature/feature_open_html.lua"

fail_cnt=0
check() {
    if ! eval "$1"; then
        log "  FAIL: $2"
        fail_cnt=$((fail_cnt + 1))
    fi
}

# ---- P0-a ----
check "grep -qF 'SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, start, true)' '$ob'" \
    "开书首章预取未用 force=true"
check "! grep -qF 'explicit ~= nil)' '$ob'" \
    "旧 explicit ~= nil 预取判断残留"
check "grep -qF 'SHARED.hooks.cancelPrefetchCurrent(book, _old_start, \"cloud_newer\")' '$ob'" \
    "云端改章未取消旧章预取"
check "grep -qF 'SHARED.hooks.cancelPrefetchCurrent = cancelPrefetchCurrent' '$pf'" \
    "prefetch 缺少 cancelPrefetchCurrent 注册"
check "grep -qF 'ffiutil.terminateSubProcess(task.pid)' '$pf'" \
    "取消预取未 terminate 子进程"
check "grep -qF 'reapSubProcessAsync(task.pid, 1)' '$pf'" \
    "取消预取未异步回收子进程"
check "grep -qF 'prefetch_cur\", \"cancel index=%s reason=%s' '$pf'" \
    "取消预取缺少日志"

# ---- P0-b ----
check "grep -qF '_open_cloud_gate = {' '$ob'" \
    "openBook 未创建首帧前闸门"
check "grep -qF 'deadline = now_ms() + CLOUD_WAIT_MS' '$ob'" \
    "闸门未设 CLOUD_WAIT_MS 截止"
check "grep -qF 'gate.opened_local = true' '$ob'" \
    "闸门路径未先开本地章"
check "grep -qF 'prepaint_takeover local=%d cloud=%d' '$ob'" \
    "缺少首帧前接管日志"
check "grep -qF 'if cloud ~= nil and cloud > gate.start then' '$ob'" \
    "接管条件未限定云端更靠后"
check "grep -qF 'self._open_cloud_gate = nil' '$ob'" \
    "闸门清理缺失"
check "grep -qF 'local gate = self._open_cloud_gate' '$fo'" \
    "feature_open_html 未检查闸门"
check "grep -qF 'Timer.fire(\"open_html\", 0.05, function() guard(resumeAndThen) end)' '$fo'" \
    "feature_open_html 未轮询等待云端结论"
check "grep -qF 'prepaint_wait_timeout local=%d' '$fo'" \
    "feature_open_html 缺超时日志"
check "grep -qF 'gate.active = false' '$fo'" \
    "feature_open_html 未释放闸门"

if [ "$fail_cnt" -gt 0 ]; then
    fail "P0 契约校验失败 ${fail_cnt} 项"
fi
log "  P0 契约全部通过"

case_finish