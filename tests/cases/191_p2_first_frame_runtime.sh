#!/bin/bash
# TC-191 0.7.23 端到端首帧埋点运行时验收（性能分析 P2）
# 背景：0.7.20 落了 first_frame 埋点，但 188 只做了静态契约；既有运行时用例都走
#       autotest open=openAtChapter，绕开 openBook，日志里从未真正出现过 first_frame 行。
#       本用例用 opentime 入口（真实 openBook → 云同步 → 开章 → 上屏）开 XREAD_PERF=1，
#       分别验「已缓存」「未缓存」两条开书路径。
# 验收：
#   ① 每条路径恰好收口 1 次 [XREAD_PERF] first_frame，字段齐全；
#   ② open_book 段计时存在，first_frame ms ≥ open_book ms（端点在上屏之后）；
#   ③ 已缓存路径 cached_first=true sync_on_open=true comic=false cloud_ms 为数值；
#   ④ 未缓存路径 cached_first=false，prefetch_ms 为数值且非负。
CASE_ID="191_p2_first_frame_runtime"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-191 首帧埋点运行时验收"

export XREAD_AUTOTEST_ENTRY="home"
export XREAD_AUTOTEST_BOOK="${TC133_BOOK:-长稳夹具书}"
export XREAD_PERF=1
export EMU_TIMEOUT="${EMU_TIMEOUT:-240}"

# 0.7.57：批量扫描已读过的当前章/后续章必须在拼装阶段复用，避免缓存章重复整文件读盘。
grep -q 'local batch_texts = {}' "$PLUGIN_SRC/xread/session/open_chapter.lua" || fail "缺少章节批量文本复用表"
grep -F -q 'batch_texts[index] or self.chapter_cache:get' "$PLUGIN_SRC/xread/session/open_chapter.lua" || fail "当前章未复用批量扫描结果"
grep -q 'batch_texts\[i\] or self.chapter_cache:get' "$PLUGIN_SRC/xread/session/open_chapter.lua" || fail "后续章未复用批量扫描结果"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

wait_first_frame() {
    local i
    for i in $(seq 1 60); do
        grep -qF '[XREAD_PERF] first_frame' "$EMU_LOG" 2>/dev/null && return 0
        sleep 0.5
    done
    return 1
}

check_sample() {
    local tag="$1" want_cached="$2"
    local line n ob ff k
    line=$(grep -F '[XREAD_PERF] first_frame' "$EMU_LOG" | tail -1)
    log "  $tag: $line"
    [ -n "$line" ] || fail "$tag: 没有 first_frame 行"
    n=$(grep -cF '[XREAD_PERF] first_frame' "$EMU_LOG")
    [ "$n" -eq 1 ] || fail "$tag: first_frame 收口 ${n} 次（单次开书应恰好 1 次）"
    echo "$line" | grep -qE 'first_frame ms=[0-9]+\.[0-9]' || fail "$tag: first_frame 行缺 ms"
    for k in cached_first= sync_on_open= comic= cloud_ms= prefetch_ms=; do
        echo "$line" | grep -q "$k" || fail "$tag: first_frame 行缺字段 $k"
    done
    echo "$line" | grep -q "cached_first=${want_cached}" || fail "$tag: cached_first 不是 ${want_cached}"
    echo "$line" | grep -q 'sync_on_open=true' || fail "$tag: sync_on_open 不是 true"
    echo "$line" | grep -q 'comic=false' || fail "$tag: comic 不是 false"
    echo "$line" | grep -qE 'cloud_ms=[0-9]+' || fail "$tag: cloud_ms 不是数值"
    ob=$(grep -F '[XREAD_PERF] open_book ms=' "$EMU_LOG" | tail -1 | sed -E 's/.*open_book ms=([0-9.]+).*/\1/')
    [ -n "$ob" ] || fail "$tag: 没有 open_book 段计时行"
    ff=$(echo "$line" | sed -E 's/.*first_frame ms=([0-9.]+).*/\1/')
    awk -v a="$ff" -v b="$ob" 'BEGIN { exit ((a + 0) >= (b + 0)) ? 0 : 1 }' \
        || fail "$tag: first_frame ${ff}ms < open_book ${ob}ms（端点位置不对）"
}

open_once() {
    emu_start "opentime"
    emu_wait_mark "opentime: reader_shown=" 180
    wait_first_frame || fail "30s 内没等到 first_frame 收口"
    emu_settle 2
}

# ---- 阶段 1：未缓存 + 已缓存 各一次（先清章节缓存，保证 cached_first 可判定）----
rm -rf /root/.config/koreader/xread/books/chapters /root/.config/koreader/xread_books/chapters

open_once
assert_no_fatal
check_sample "uncached" false
ffp=$(grep -F '[XREAD_PERF] first_frame' "$EMU_LOG" | tail -1 | sed -E 's/.*prefetch_ms=(-?[0-9]+).*/\1/')
[ -n "$ffp" ] && [ "$ffp" -ge 0 ] || fail "uncached: prefetch_ms=${ffp:-空} 应为非负数值"
emu_stop
sleep 2

open_once
assert_no_fatal
check_sample "cached" true
grep -qF 'openbook_quick cached_skip_login=1' "$EMU_LOG" || fail "cached: 未跳过主线程 ensureLogin"
emu_stop

case_finish
novel_src_stop
settings_restore