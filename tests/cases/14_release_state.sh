#!/bin/bash
# TC-14 阅读状态释放语义（O4）
# 背景：回首页/关书时目录（最多 3000 章的 Lua 表）必须释放，但换章窗口不能误清；
#       releaseReadingState 的 force 分支此前没有验收用例，改动容易回归。
# 步骤：首页 mode=home + flow=release_state_unit（插件内造反状态后调两次）
# 断言：noforce=false、force=true、cleared=true、gen_bumped=true、books_keep=true、verdict=PASS
# 0.6.193：cleared 扩到全字段（doc_first/_chrome/_end_turn），并新增「换章标志一起清」
CASE_ID="14_release_state"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-14 阅读状态释放语义"

emu_start "home" "release_state_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "release_state_unit" 90
emu_settle 4
emu_shot
assert_shot 20000
assert_no_fatal

line=$(grep -m1 'release_state_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 release_state_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'noforce=false' || fail "无 force 时应当拒绝释放（期望 noforce=false）"
    echo "$line" | grep -q 'force=true'    || fail "force 时应当放行（期望 force=true）"
    echo "$line" | grep -q 'cleared=true'  || fail "force 后阅读态未清空（期望 cleared=true）"
    echo "$line" | grep -q 'gen_bumped=true' || fail "换章兜底代次没有失效（期望 gen_bumped=true）"
    echo "$line" | grep -q 'books_keep=true' || fail "书架数据被误清（期望 books_keep=true）"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
