#!/bin/bash
# TC-105 漫画跳章不等后台整话预取（0.6.223 → 0.7.19 P0-c）
# 现场：第20话 wait_prefetch pid=1935 一直不结束，用户看到「跳章失败」。
# 本用例用 2s/张的慢图源，让后台预取第2话明显慢于 quick 包；
# 0.6.223 行为：跳章等待 8s 后触发 prefetch_cut、取消 worker、quick 包打开（前 8s 空等）。
# 0.7.19 P0-c：worker 正在下的是「别的话」时，不再干等 8s，立即 prefetch_skip_wait（wait=0s）
#   取消 worker + 起 quick 包，把 14~16s 压到 ~6s。断言从 prefetch_cut 改为 prefetch_skip_wait。
CASE_ID="105_comic_prefetch_runtime"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-105 漫画预取等待运行时"

PORT=7791
export XREAD_COMIC_PORT=$PORT XREAD_COMIC_PAGES=6 XREAD_SLOW_MS=2000
comic_src_start $PORT || { case_finish; exit 1; }

export XREAD_COMIC_SRC="http://127.0.0.1:$PORT"
export XREAD_COMIC_MODE=open
emu_start "open" "comic_prefetch_cut"
emu_wait_mark "mode=open done" 180
emu_wait_mark "comic_prefetch_cut ended" 150
emu_settle 3
assert_no_fatal

line=$(grep -m1 'comic_prefetch_cut ended' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 comic_prefetch_cut ended 标记"
log "  $line"

grep -q 'comic_open.*wait_prefetch index=1' "$EMU_LOG" || fail "没有进入预取等待分支（用例前置未复现）"
# P0-c：正在下的是「别的话」（visual=2），应立即跳过空等，而不是 8s 后 prefetch_cut
grep -q 'comic_open.*prefetch_skip_wait index=1 busy=2 wait=0s' "$EMU_LOG" \
    || fail "没有立即跳过预取空等（prefetch_skip_wait）——P0-c 未生效，仍在 8s 空等"
grep -q 'comic_open.*prefetch_cut index=1' "$EMU_LOG" \
    && fail "仍出现 8s 空等后的 prefetch_cut（P0-c 应已消除这种空等）"
grep -q 'comic_prefetch.*cancel reason=open_priority' "$EMU_LOG" || fail "跳过空等后没有取消后台 worker"
grep -q 'comic_open.*async fork.*quick=true.*index=1\|comic_open.*async fork pid=.*index=1.*quick=true' "$EMU_LOG" \
    || fail "没有 quick 异步包兜底"
grep -q 'comic_open.*async done index=1' "$EMU_LOG" || fail "quick 包没有落盘打开"
done_n=$(grep -c 'comic_open.*async done index=1' "$EMU_LOG" 2>/dev/null || echo 0)
[ "$done_n" -ge 2 ] || fail "async done index=1 只出现 ${done_n} 次（应 ≥2：首开 + quick 重开）"
grep -q 'prefetch_timeout' "$EMU_LOG" && fail "仍出现旧版 90s prefetch_timeout"

log "  夹具 stats: $(comic_src_stat)"
comic_src_stop
case_finish
emu_stop
