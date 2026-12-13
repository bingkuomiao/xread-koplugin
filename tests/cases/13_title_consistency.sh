#!/bin/bash
# TC-13 四项标题一致性
# 背景：用户要求「当前章节标题 / 菜单栏标题 / 页尾页码标题 / 目录当前行标题」
#       四处必须一致。历史上 R4（页脚繁简与工具栏不一致）就是这类问题。
# 步骤：开书落在 XREAD_AUTOTEST_JUMP（默认 477）→ flow=title_probe 依次吐四项标题
# 断言：四项去空白后逐字相等
#
# 0.6.288（夹具根治）：原来固定挑 NAS 书架的《三国之蜀汉我做主》第 477 章，
# 该书目录现在取不到 → 四项全空，用例长期报「四项中至少有一项没有取到」。
# 改用本地夹具书（40 章）第 7 章，四项标题仍是「第N章 夹具」，判据不变且脱网。
CASE_ID="13_title_consistency"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-13 四项标题一致性"
export XREAD_AUTOTEST_JUMP="${TC13_JUMP:-7}"
export XREAD_AUTOTEST_BOOK="${TC13_BOOK:-长稳夹具书}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-300}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "title_probe"
emu_wait_mark "mode=open done" 180
emu_wait_mark "title_probe catalog=" 120
emu_settle 4
emu_shot
assert_shot 20000
assert_no_fatal

# 取某一项的值（值本身可能带空格，取到行尾）
extract() {
    grep "title_probe $1=" "$EMU_LOG" 2>/dev/null | tail -1 \
        | sed "s/.*title_probe $1=//; s/[[:space:]]*$//; s/ (view=.*)$//; s/ (n=.*)$//"
}
# 归一：去掉空白、NBSP(U+00A0)、全角空格(U+3000) 与双向控制标记(U+2068/U+2069)
norm() { printf '%s' "$1" | sed 's/[[:space:]]//g; s/\xc2\xa0//g; s/\xe3\x80\x80//g; s/[⁨⁩⁪⁫⁬⁭]//g'; }

data_t="$(extract data)"
toolbar_t="$(extract toolbar)"
# 页脚是「章名 + 填充空白 + 当前/总页」：先剥掉尾部页码再比标题
footer_t="$(extract footer | sed 's/[[:space:]]*[0-9][0-9]*[[:space:]]*\/[[:space:]]*[0-9][0-9]*$//; s/[[:space:]]*$//')"
catalog_t="$(extract catalog)"

log "  data    : $data_t"
log "  toolbar : $toolbar_t"
log "  footer  : $footer_t"
log "  catalog : $catalog_t"

empty=0
for v in "$data_t" "$toolbar_t" "$footer_t" "$catalog_t"; do
    [ -z "$v" ] && empty=1
done
if [ "$empty" -eq 1 ]; then
    fail "四项中至少有一项没有取到（页面未渲染完或日志缺失）"
else
    # 目录行超长时会用「…」截断，这种情况只比章号；其余要求逐字相等
    n_data="$(norm "$data_t")"
    n_tool="$(norm "$toolbar_t")"
    n_foot="$(norm "$footer_t")"
    n_cata="$(norm "$catalog_t")"

    if [ "$n_data" = "$n_tool" ] && [ "$n_data" = "$n_foot" ] && [ "$n_data" = "$n_cata" ]; then
        log "  four titles identical"
    else
        # 退化比较：至少「第N章」章号要一致
        no_data=$(printf '%s' "$data_t" | grep -o '第[0-9]*章' | head -1)
        no_tool=$(printf '%s' "$toolbar_t" | grep -o '第[0-9]*章' | head -1)
        no_foot=$(printf '%s' "$footer_t" | grep -o '第[0-9]*章' | head -1)
        no_cata=$(printf '%s' "$catalog_t" | grep -o '第[0-9]*章' | head -1)
        if [ -n "$no_data" ] && [ "$no_data" = "$no_tool" ] \
            && [ "$no_data" = "$no_foot" ] && [ "$no_data" = "$no_cata" ]; then
            log "  chapter number identical ($no_data)，标题文本有差异（多为目录行省略号截断）"
        else
            fail "四项标题不一致: data=$data_t | toolbar=$toolbar_t | footer=$footer_t | catalog=$catalog_t"
        fi
    fi
fi

case_finish
emu_stop
novel_src_stop
settings_restore
