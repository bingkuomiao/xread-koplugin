#!/bin/bash
# TC-42 漫画冷开：耗时可解释、只起一个 fork（0.6.204 补；0.7.25 加并发耗时上限；0.7.26 自适应 3 路）
# 背景：漫画一话 12 张图串行约 12~22s 物理下限，但过去实测能到 45~82s。三个放大器之一
#   是「开书守卫固定 8s 复位」——下载窗口 15~36s 时守卫早已放开，用户看不到反馈再点
#   一次就会起第二个 fork 写同一个 .part。这一例先把「正常冷开」钉住：只一个 fork、
#   只下一遍图、时长落在物理区间内。TC-39 再测「下载中又点一次」。
# 0.7.25：图片下载改 2 路并发（12 张×1s 理论 6s，实测 opened wait=8s）；
# 0.7.26：普通机型自适应 3 路滚动池（理论 4s），低内存档仍 2 路；上限仍 11s，
#   串行回归会直接失败；夹具仍须恰好收到 12 次请求。
# 步骤：起慢图源（12 张 × 1.0s）→ mode=open 进阅读器 → flow=comic_slow_unit(mode=open)
# 断言：verdict=PASS、wait ≤ 11s、`async fork` 恰好 1 条、layout 已建、夹具只收到 12 张图
CASE_ID="42_comic_open_slow"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-42 漫画冷开耗时与单 fork"

PORT=7790
export XREAD_COMIC_PORT=$PORT XREAD_COMIC_PAGES=12 XREAD_SLOW_MS=1000
comic_src_start $PORT || { case_finish; exit 1; }

export XREAD_COMIC_SRC="http://127.0.0.1:$PORT"
export XREAD_COMIC_MODE=open
emu_start "open" "comic_slow_unit"
emu_wait_mark "mode=open done" 180
emu_wait_mark "comic_slow_unit opened wait=" 150
emu_settle 4
emu_shot
assert_no_fatal

line=$(grep -m1 'comic_slow_unit opened ' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 comic_slow_unit opened 标记（flow 未执行或漫画没打开）"
else
    log "  $line"
    echo "$line" | grep -q 'verdict=PASS' || fail "漫画没有打开成功（verdict != PASS）"
    wait_s=$(echo "$line" | sed -n 's/.*wait=\([0-9]*\)s.*/\1/p')
    if [ -n "$wait_s" ]; then
        awk -v w="$wait_s" 'BEGIN{ if (w+0 > 11) exit 1 }' \
            || fail "冷开 ${wait_s}s > 11s（0.7.26 自适应并发预期约 4~6s，>11s 说明退回了串行或发生重试）"
    else
        fail "标记里取不到 wait= 秒数"
    fi
fi

forks=$(grep -c 'comic_open.*async fork' "$EMU_LOG" 2>/dev/null || echo 0)
[ "$forks" -eq 1 ] || fail "冷开起了 ${forks} 个下载 fork（应恰好 1 个；>1 就是守卫提前放开后重复 fork）"

grep -q '\[comic_open\] layout=' "$EMU_LOG" || fail "没有 layout 日志（包没建起来或打开失败）"
grep -q 'comic_open\] layout_fastpath' "$EMU_LOG" || fail "新包开漫画未走布局清单快路径（layout_fastpath）"
grep -q 'fetch_image_batch' "$PLUGIN_SRC/xread/feature/cache/pack.lua" || fail "当前话打包未走并发下载（pack.lua 缺 fetch_image_batch）"
grep -q 'Pack.fetchImageBatch' "$PLUGIN_SRC/xread/feature/cache/comic_open_prefetch.lua" || fail "后续话预取未走并发下载（comic_open_prefetch.lua 缺 Pack.fetchImageBatch）"
grep -q 'comic_open.*fail index=' "$EMU_LOG" && fail "出现 comic_open fail（下载/写包失败）"
grep -q '无法写入漫画文件' "$EMU_LOG" && fail "出现「无法写入漫画文件」（两个 fork 抢同一个 .part 的典型症状）"

# 0.6.223：漫画开书后页脚必须真的补画一次（CBZ 不触发 PageUpdate）。
grep -q '\[footer_paint\] schedule reason=comic_open' "$EMU_LOG" || fail "漫画开书后没有页脚补画调度"
grep -q '\[footer_paint\] force reason=comic_open@1.3' "$EMU_LOG" || fail "第一拍页脚补画没有执行"
# 0.7.21（P1）：settle 拍（2.6s）改为条件触发——页脚内容签名没变就 skip 不再重画，
# 避免 e-ink 首帧落地后再白闪一次。此处接受 force（内容变了）或 skip（内容未变）两种落地。
grep -qE '\[footer_paint\] (force|skip) reason=comic_open@2\.6' "$EMU_LOG" || fail "settle 拍页脚补画既没执行也没跳过"

# 夹具侧独立证据：下过几张图。12 张说明只下了一遍；24 张就是下了两遍。
imgs=$(comic_src_field img)
[ -n "$imgs" ] || imgs=0
[ "$imgs" -eq 12 ] || fail "夹具收到 ${imgs} 次图片请求（应 12 次 = 一话只下一遍）"
log "  夹具 stats: $(comic_src_stat)"

comic_src_stop
case_finish
emu_stop
