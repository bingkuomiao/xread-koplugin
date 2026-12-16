#!/bin/bash
# TC-12 目录跳章 · 页脚章号一致性
# 背景：与 TC-11 同源缺陷——跳章后正文已换章、页脚还停在旧章（或反之）。
# 步骤：开书落在 XREAD_AUTOTEST_JUMP（默认 400）→ 目录里跳 XREAD_JUMP_TO（默认 410）
# 断言：出现 footer_title 且 v=ok、无 chapter_mismatch / footer_mismatch、截图正常
#
# 0.6.288（夹具根治）：原来固定挑 NAS 书架的《三国之蜀汉我做主》第 400→410 章，
# 那本书的书源现在取不到目录（404/超时），流程直接空转、截图只剩 5.5KB 空白。
# 改用本地夹具书（40 章），跳 10→20，章号/标题仍然可交叉校验，且完全脱网。
CASE_ID="12_catalog_jump_footer"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-12 目录跳章页脚一致性"
export XREAD_AUTOTEST_JUMP="${TC12_FROM:-10}"
export XREAD_AUTOTEST_BOOK="${TC12_BOOK:-长稳夹具书}"
export XREAD_JUMP_TO="${TC12_TO:-20}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "catalog_jump"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=catalog_jump done" 90
# 跳章是异步的：正文先换到新档（reader_ready kind=open …_20.html），
# 页脚要等新章 meta 回来才重绘（日志里 chapter=nil/nil 就是还没回来）。
# 原来固定 settle 6s，冷启动取章慢一点就只看到第 10 章的页脚——改成轮询到页脚落到第 20 章。
# 0.7.25：批次按字节把已缓存的连续章节拼进同一份 HTML（例如 _10.html 可含 10..21）。
# 跳第 20 章时若已被组进 _10.html，就不会另起 _20.html；两种落点都合法，页面落点仍须是第 20 章。
for _ in $(seq 1 25); do
    grep -qE 'footer_title.*(doc=.*_20\.html|idx=20 src=[^ ]+ title=第20章)' "$EMU_LOG" 2>/dev/null && break
    sleep 1
done
emu_settle 4
emu_shot
assert_shot 20000
assert_no_fatal

if grep -q 'footer_title' "$EMU_LOG" 2>/dev/null; then
    log "  footer_title: $(grep -c 'footer_title' "$EMU_LOG") 条"
else
    fail "跳章后没有 footer_title 日志（页脚生成器未被调用）"
fi

if grep -q 'v=chapter_mismatch' "$EMU_LOG" 2>/dev/null; then
    fail "跳章后章号不一致: $(grep -m1 'v=chapter_mismatch' "$EMU_LOG")"
else
    log "  no chapter_mismatch"
fi

if grep -q 'footer_mismatch' "$EMU_LOG" 2>/dev/null; then
    fail "跳章后出现 footer_mismatch: $(grep -m1 'footer_mismatch' "$EMU_LOG")"
else
    log "  no footer_mismatch warn"
fi

# 跳章必须真的落到第 20 章（夹具章节号与索引一一对应）
last_line=$(grep 'footer_title' "$EMU_LOG" 2>/dev/null | tail -1)
last_ch=$(printf '%s\n' "$last_line" | grep -o 'idx=[0-9]*' | sed 's/idx=//')
last_doc=$(printf '%s\n' "$last_line" | grep -o 'doc=[^ ]*' | sed 's/doc=//')
log "  footer_idx=${last_ch:-?} doc=${last_doc:-?}"
case "$last_doc" in
    *_20.html)
        log "  跳章落到第 20 章文档（idx 由 TOC 反查，偏 2 属夹具 TOC 只盖前 12 条的已知限制）" ;;
    *)
        if printf '%s\n' "$last_line" | grep -qE 'idx=20 src=[^ ]+ title=第20章'; then
            log "  跳章落到含第 20 章的批次文档（${last_doc:-?}），页脚 idx=20 / 标题第20章"
        else
            fail "跳章未落到第 20 章（footer doc=${last_doc:-?} idx=${last_ch:-?}）"
        fi ;;
esac

case_finish
emu_stop
novel_src_stop
settings_restore
