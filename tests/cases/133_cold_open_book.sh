#!/bin/bash
# TC-133 冷启动开书耗时（0.6.260 新增）
# 场景：进程刚起 → 首页 → 点书 → 首屏出来。这条链路上有登录、书架、目录、正文、
#       文档拼装、阅读器 show，任何一段慢了用户都感知成「点书没反应」。
# 口径：插件自己打的 opentime 标记（autotest_now 毫秒）：
#       entry → chapters_ready → html_written → reader_shown，
#       reader_shown - entry 就是「点下去到首屏」的墙钟。
# 判定：3 次采样取中位 ≤3500ms，任一 ≤6000ms（与 config 的 reader_open 预算同量级）。
CASE_ID="133_cold_open_book"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-133 冷启动开书耗时"

export XREAD_AUTOTEST_ENTRY="home"
export XREAD_AUTOTEST_BOOK="${TC133_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-240}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

samples=()
for i in 1 2 3; do
    emu_start "opentime"
    emu_wait_mark "opentime: reader_shown=" 180
    emu_settle 2
    t0=$(sed -n 's/.*opentime: entry=.* t0=\([0-9.]*\)$/\1/p' "$EMU_LOG" | tail -1)
    t1=$(sed -n 's/.*opentime: reader_shown=\([0-9.]*\)$/\1/p' "$EMU_LOG" | tail -1)
    ch=$(grep -c 'opentime: chapters_ready=' "$EMU_LOG")
    hw=$(grep -c 'opentime: html_written=' "$EMU_LOG")
    echo "sample$i: t0=$t0 reader_shown=$t1 chapters_ready=$ch html_written=$hw" | tee -a "$CASE_LOG"
    [ -n "$t0" ] && [ -n "$t1" ] || fail "第 $i 次未采到 opentime 标记"
    [ "$ch" -ge 1 ] || fail "第 $i 次没有 chapters_ready 标记"
    [ "$hw" -ge 1 ] || fail "第 $i 次没有 html_written 标记"
    if [ -n "$t0" ] && [ -n "$t1" ]; then
        # autotest_now 是带小数的秒，换算成毫秒
        samples+=("$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.0f", (b - a) * 1000 }')")
    fi
    assert_no_fatal
    emu_stop
    sleep 2
done

if [ "${#samples[@]}" -ge 3 ]; then
    med=$(printf '%s\n' "${samples[@]}" | sort -n | sed -n '2p')
    echo "cold_open samples=${samples[*]}ms median=${med}ms" | tee -a "$CASE_LOG"
    awk -v m="$med" 'BEGIN { exit (m <= 3500) ? 0 : 1 }' || fail "冷启动开书中位 ${med}ms > 3500ms"
    for v in "${samples[@]}"; do
        awk -v m="$v" 'BEGIN { exit (m <= 6000) ? 0 : 1 }' || fail "冷启动开书单次 ${v}ms > 6000ms"
    done
else
    fail "有效采样不足 3 次"
fi

case_finish
novel_src_stop
settings_restore
