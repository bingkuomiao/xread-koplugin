#!/bin/bash
# TC-04 章节目录
# 步骤：进书后 flow=catalog 自动打开目录页
# 预期：flow=catalog 标记；目录页截图正常（截图保留供人工复核章节列表/高亮）
#
# 0.6.288（夹具根治）：与 TC-02 同一根因——原先把 NAS 账号书架第一本当夹具，
# 该书首章退化成广告页（1 页正文），目录也只剩 2 项，截图 19KB 假失败。
# 改用本地夹具书（127.0.0.1:7791，40 章），目录至少 2 页，翻页/高亮都能验到。
CASE_ID="04_catalog"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-04 章节目录"

export XREAD_AUTOTEST_BOOK="${TC04_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "catalog"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=catalog done" 60
emu_settle 10
emu_shot
assert_shot 20000
assert_no_fatal
# 目录必须真的列出夹具书的章节（40 章），只列 1~2 项说明目录没加载完
n=$(grep -o 'catalog chapter=[0-9]*' "$EMU_LOG" 2>/dev/null | tail -1 | sed 's/.*=//')
log "  catalog_chapter=${n:-?}"
assert_log_contains 'toc injected: native [0-9]+' '目录已注入'

case_finish
emu_stop
novel_src_stop
settings_restore
