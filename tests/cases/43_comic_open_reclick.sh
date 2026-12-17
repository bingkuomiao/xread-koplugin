#!/bin/bash
# TC-43 漫画下载中再点一次：不许起第二个 fork（0.6.204 补）
# 背景：这是「16 秒变 45~82 秒」的主因。首话下包较慢，用户等不到反馈就在下载中途
#   再点一次；旧版两条 fork 同时写同一个 .part，互相删对方文件 → rename 失败 →
#   这一话整包白下（真机日志：fork 744 / fork 749 → fail err=无法写入漫画文件），
#   然后才走 12s 应急包，白等 45s+17s。
# 修法：downloadComicAndOpen 里 join_inflight —— 同一话已有 fork 在写就只是等待。
# 步骤：慢图源（12 张 × 1.0s）→ mode=open → flow=comic_slow_unit(mode=reclick)
#       轮询到下载 fork 在途后再调一次 downloadComicAndOpen（跳过 0.6s 双击去重，等价于用户再点）
# 断言：`async fork` 恰好 1、出现 join_inflight + join_done、无「无法写入漫画文件」、
#       夹具只收到 12 张图（不是 24）、总等待 < 60s、最终仍成功打开
CASE_ID="43_comic_open_reclick"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-43 漫画下载中二次点击"

PORT=7793
export XREAD_COMIC_PORT=$PORT XREAD_COMIC_PAGES=12 XREAD_SLOW_MS=1000
comic_src_start $PORT || { case_finish; exit 1; }

export XREAD_COMIC_SRC="http://127.0.0.1:$PORT"
export XREAD_COMIC_MODE=reclick
emu_start "open" "comic_slow_unit"
emu_wait_mark "mode=open done" 180
emu_wait_mark "comic_slow_unit opened wait=" 180
emu_settle 4
emu_shot
assert_no_fatal

grep -q 'comic_slow_unit tap2' "$EMU_LOG" || fail "下载在途时的二次点击没有发生（flow 时序没走到）"

line=$(grep -m1 'comic_slow_unit opened ' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 comic_slow_unit opened 标记（漫画最终没打开）"
else
    log "  $line"
    echo "$line" | grep -q 'verdict=PASS' || fail "二次点击后最终没能打开（verdict != PASS）"
    wait_s=$(echo "$line" | sed -n 's/.*wait=\([0-9]*\)s.*/\1/p')
    if [ -n "$wait_s" ]; then
        awk -v w="$wait_s" 'BEGIN{ if (w+0 > 60) exit 1 }' \
            || fail "总等待 ${wait_s}s > 60s（复用同一次下载应在 15s 上下完成）"
    fi
fi

forks=$(grep -c 'comic_open.*async fork' "$EMU_LOG" 2>/dev/null || echo 0)
[ "$forks" -eq 1 ] || fail "起了 ${forks} 个下载 fork（应恰好 1 个；>1 就是第二次点击另起了一个）"

grep -q 'comic_open.*join_inflight' "$EMU_LOG" || fail "没有 join_inflight 日志（二次点击没有走「复用同一次下载」分支）"
# join_done 只由「加入者」的轮询打印；包落盘时原 fork 的 pollPack 常常先看到（两者都是
# 0.4s 轮询），于是只有 async done、没有 join_done。所以这里不把 join_done 当硬断言，
# 真正要钉住的是「只有 1 个 fork、只下 12 张图、没有 rename 失败」。若加入者超时兜底
# 重下，夹具的 img 计数会翻倍，下面那条会抓到。
grep -q '无法写入漫画文件' "$EMU_LOG" && fail "出现「无法写入漫画文件」"
grep -q 'comic_open.*fail index=' "$EMU_LOG" && fail "出现 comic_open fail（下载/写包失败）"

imgs=$(comic_src_field img)
[ -n "$imgs" ] || imgs=0
[ "$imgs" -eq 12 ] || fail "夹具收到 ${imgs} 次图片请求（应 12 次；24 次就是同一话被下了两遍）"
log "  夹具 stats: $(comic_src_stat)"

comic_src_stop
case_finish
emu_stop
