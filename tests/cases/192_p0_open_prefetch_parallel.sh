#!/bin/bash
# TC-192 0.7.24 P0-a 开书预取并行运行时验收
# 背景：旧 open_book 在默认开书（无显式 index）时把 force 传成 explicit ~= nil=false，
#       prefetch 看到 sync_on_open 开启就跳过当章预取（skip reason=sync_on_open），
#       要等云同步结论落定、_openChapterPrefetched 再次调用才起跑，和探活/云同步串行。
# 验收：未缓存开书时
#   ① 日志不再出现 prefetch_cur skip ... reason=sync_on_open；
#   ② prefetch_cur begin index=1 在 open_book begin 之后、开章日志之前起跑；
#   ③ first_frame 行仍收口一次（cached_first=false sync_on_open=true）。
CASE_ID="192_p0_open_prefetch_parallel"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-192 开书预取并行（P0-a）"

export XREAD_AUTOTEST_ENTRY="home"
export XREAD_AUTOTEST_BOOK="${TC133_BOOK:-长稳夹具书}"
export XREAD_PERF=1
export EMU_TIMEOUT="${EMU_TIMEOUT:-240}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"
rm -rf /root/.config/koreader/xread/books/chapters /root/.config/koreader/xread_books/chapters

emu_start "opentime"
emu_wait_mark "opentime: reader_shown=" 180

i=0
while [ $i -lt 60 ]; do
    grep -qF '[XREAD_PERF] first_frame' "$EMU_LOG" 2>/dev/null && break
    sleep 0.5
    i=$((i + 1))
done
emu_settle 2
assert_no_fatal

grep -qF '[XREAD_PERF] first_frame' "$EMU_LOG" || fail "30s 内没等到 first_frame 收口"
ff=$(grep -F '[XREAD_PERF] first_frame' "$EMU_LOG" | tail -1)
log "  $ff"
echo "$ff" | grep -q 'cached_first=false' || fail "本用例应走未缓存路径：$ff"
echo "$ff" | grep -q 'sync_on_open=true' || fail "sync_on_open 应为 true：$ff"

if grep -qE '\[prefetch_cur\] skip .*reason=sync_on_open' "$EMU_LOG"; then
    fail "仍出现 prefetch_cur skip reason=sync_on_open（预取被云同步挡掉）"
fi
grep -qF '[prefetch_cur] begin index=1' "$EMU_LOG" || fail "未看到 prefetch_cur begin index=1"
grep -qF '[open_book] begin' "$EMU_LOG" || fail "未看到 open_book begin"

b_ob=$(grep -nF '[open_book] begin' "$EMU_LOG" | head -1 | cut -d: -f1)
b_pf=$(grep -nF '[prefetch_cur] begin index=1' "$EMU_LOG" | head -1 | cut -d: -f1)
[ -n "$b_ob" ] && [ -n "$b_pf" ] && [ "$b_pf" -gt "$b_ob" ] || fail "预取未在 open_book begin 后起跑（ob=${b_ob} pf=${b_pf}）"
sync_line=$(grep -nF '[sync_open]' "$EMU_LOG" | head -1 | cut -d: -f1)
if [ -n "$sync_line" ]; then
    [ "$b_pf" -lt "$sync_line" ] || fail "预取起跑晚于 sync_open 结论（pf=${b_pf} sync=${sync_line}）"
fi

emu_stop
case_finish
novel_src_stop
settings_restore