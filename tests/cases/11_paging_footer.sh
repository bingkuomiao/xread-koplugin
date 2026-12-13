#!/bin/bash
# TC-11 连续翻页 · 页脚章号一致性
# 背景：0.6.168~0.6.180 的「页尾章号错位 / 跳章错章」在回归里长期漏检，
#       因为既有 10 个用例只验「能不能打开、界面在不在」，从不翻页。
# 步骤：跳章 XREAD_AUTOTEST_JUMP → 连翻 N 页（默认 13）→ 截图
# 断言：footer_title 行数够、全部 v=ok、无 footer_mismatch、无致命错误
#
# 0.6.288（夹具根治）：原来用 NAS 书架的《三国之蜀汉我做主》第 60 章，
# 该书目录现在取回为空 → 跳章落空，停在书架首本的广告页（pages=1），
# 连翻 13 次也翻不动，页脚只出 1 条，用例长期红。
# 改用本地夹具书（40 章、每章多页正文），跳第 20 章，判据不变且脱网。
CASE_ID="11_paging_footer"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-11 连续翻页页脚一致性"
export XREAD_AUTOTEST_JUMP="${TC11_JUMP:-20}"
export XREAD_AUTOTEST_BOOK="${TC11_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"
TURNS="${TC11_TURNS:-13}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" ""
emu_wait_mark "mode=open done" 180
emu_settle 6

for _ in $(seq 1 "$TURNS"); do
    emu_tap 500 1200
    sleep 0.8
done
emu_settle 5
emu_shot
assert_shot 20000
assert_no_fatal

# 0) 必须真的落在夹具书中段章（防止又回到「跳章落空、停在首页」）
if grep -q 'chapter=1/1' "$EMU_LOG" 2>/dev/null; then
    fail "仍停在只有 1 页的章（跳章落空或开了广告页）"
else
    log "  chapter: $(grep -o 'chapter=[0-9]*/[0-9]*' "$EMU_LOG" | tail -1)"
fi

# 1) 页脚生成器确实在翻页中被调用（每页一条，去重后也不该少于一半）
n_ft=$(grep -c 'footer_title' "$EMU_LOG" 2>/dev/null || true)
n_ft=${n_ft:-0}
if [ "$n_ft" -lt $((TURNS / 2)) ]; then
    fail "footer_title 仅 ${n_ft} 条（期望 ≥$((TURNS / 2)) 条），翻页可能没真正发生"
else
    log "  footer_title: ${n_ft} 条"
fi

# 2) 任一页出现「正文/目录章号不一致」即失败
if grep -q 'v=chapter_mismatch' "$EMU_LOG" 2>/dev/null; then
    fail "出现章节号不一致: $(grep -m1 'v=chapter_mismatch' "$EMU_LOG")"
else
    log "  no chapter_mismatch"
fi

# 3) 警告级的 footer_mismatch 同样算失败
if grep -q 'footer_mismatch' "$EMU_LOG" 2>/dev/null; then
    fail "出现 footer_mismatch 告警: $(grep -m1 'footer_mismatch' "$EMU_LOG")"
else
    log "  no footer_mismatch warn"
fi

# 4) TOC 缺章名时不判失败，但必须记数：历史漏检有一部分就是
#    「ttoc 为空 → 比对直接跳过 → v=ok」造成的假阴性。
n_notoc=$(grep 'footer_title' "$EMU_LOG" 2>/dev/null | grep -c 'ttoc= ' || true)
log "  footer_title 中 ttoc 为空的条数: ${n_notoc:-0}（不计失败，用于识别假阴性）"

case_finish
emu_stop
novel_src_stop
settings_restore
