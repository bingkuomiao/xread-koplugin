#!/bin/bash
# TC-44 截断包必须计入「可读缓存」（0.6.204 补）
# 背景：第三个放大器。用户设了 comic_open_budget=15 / comic_pages_limit=10（低于默认
#   30/20），包必判 truncated → 不写 .done → 工具栏按「完整包」统计永远 0/N →
#   用户以为没缓存，反复点「缓存」，离开后 _comicExtendIfNeeded 又整话重下。
# 修法：countCachedAhead 认 `packOk and (hasDone or readMan ~= nil)`。
# 步骤：慢图源（12 张，页数上限 3）→ 冷开 → 包里只有 3 张图、无 .done、有 .man
# 断言：cached_ahead=1（旧写法是 0）、verdict=PASS、夹具只收到 3 张图、无 fail
CASE_ID="44_comic_trunc_count"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-44 截断包计入可读缓存"

PORT=7792
export XREAD_COMIC_PORT=$PORT XREAD_COMIC_PAGES=12 XREAD_SLOW_MS=600
comic_src_start $PORT || { case_finish; exit 1; }

export XREAD_COMIC_SRC="http://127.0.0.1:$PORT"
export XREAD_COMIC_MODE=trunc
emu_start "open" "comic_slow_unit"
emu_wait_mark "mode=open done" 180
emu_wait_mark "comic_slow_unit opened wait=" 150
emu_settle 3
assert_no_fatal

line=$(grep -m1 'comic_slow_unit opened ' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 comic_slow_unit opened 标记（截断包没打开）"
else
    log "  $line"
    echo "$line" | grep -q 'verdict=PASS' || fail "截断包没能打开（verdict != PASS）"
    ahead=$(echo "$line" | sed -n 's/.*cached_ahead=\([0-9]*\).*/\1/p')
    [ -n "$ahead" ] || fail "标记里取不到 cached_ahead="
    if [ -n "$ahead" ]; then
        # 包只有 3 张图（没 .done），旧写法这里算 0
        [ "$ahead" -ge 1 ] || fail "截断包没被计入可读缓存（cached_ahead=${ahead}，应 ≥1）"
    fi
fi

grep -q 'comic_open.*fail index=' "$EMU_LOG" && fail "出现 comic_open fail（截断包不应算失败）"

imgs=$(comic_src_field img)
[ -n "$imgs" ] || imgs=0
[ "$imgs" -eq 3 ] || fail "夹具收到 ${imgs} 次图片请求（pages_limit=3 应只下 3 张）"
log "  夹具 stats: $(comic_src_stat)"

comic_src_stop
case_finish
emu_stop
