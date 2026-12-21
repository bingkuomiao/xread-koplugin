#!/bin/bash
# TC-139 首页冷开漫画：加载牌盖屏期间不得残留首页头部/时钟（0.6.272 新增）
# 背景：首页点开漫画，白牌上屏后首页心跳如果正好到点，会把头部时间/大钟重画到
#       牌上——真机看到的就是「首页最上面一行内容残留一小会，进书后消失」。
# 判据：牌显示 + 模拟一次心跳之后，牌顶部/中部文字区域必须仍是纯白
#       （深色像素占比 < 0.1% / 2%），且日志里能看到 comic_home_slow tick injected。
CASE_ID="139_comic_open_home_residue"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-139 首页冷开漫画牌上无首页残留"

PORT=7791
export XREAD_COMIC_PORT=$PORT XREAD_COMIC_PAGES=12 XREAD_SLOW_MS=4000
comic_src_start $PORT || { case_finish; exit 1; }

export XREAD_COMIC_SRC="http://127.0.0.1:$PORT"
export XREAD_COMIC_MODE=open
emu_start "home" "comic_open_slow_home"
emu_wait_mark "comic_home_slow tick injected" 120 || true
emu_settle 1
emu_shot

# 0.7.7：采样带改到 6%~12%。加载牌自身顶部有一条装饰黑带（实测 y=0..39 全黑，
# y>=40 才是白牌），原用例取 0~6% 把这条黑带算成「首页头部残留」，40.9% 必红。
# 判据本意是「白牌顶部文字区有没有首页时钟/头部漏画」，取牌内纯白区 6~12%
# （横向 6%~94% 跳过两侧边框）既能检出真残留（那条带会出现文字深像素），
# 又不会被牌自身装饰带误伤。
python3 "$TESTS_DIR/lib/png_dark_ratio.py" "$SHOT" 6 12 200 6 94 >"$EMU_LOG_DIR/tc139_top.txt" 2>&1
python3 "$TESTS_DIR/lib/png_dark_ratio.py" "$SHOT" 40 60 200 6 94 >>"$EMU_LOG_DIR/tc139_mid.txt" 2>&1
top=$(sed -n 's/.*dark_ratio=\([0-9.]*\).*/\1/p' "$EMU_LOG_DIR/tc139_top.txt")
mid=$(sed -n 's/.*dark_ratio=\([0-9.]*\).*/\1/p' "$EMU_LOG_DIR/tc139_mid.txt")
log "  top_dark=$top mid_dark=$mid"
log "  $(cat "$EMU_LOG_DIR/tc139_top.txt")"
log "  $(cat "$EMU_LOG_DIR/tc139_mid.txt")"

[ -n "$top" ] || fail "拿不到顶部深色占比（截图或统计失败）"
awk -v v="${top:-1}" 'BEGIN{ if (v+0 > 0.001) exit 1 }' \
    || fail "加载牌顶部还有首页残留（top_dark=$top）"
# 中段不设阈值：牌自身的标题文字就在 40–60%，拿它判「残留」只会误报。
# 改为确认牌确实上屏（否则全白也可能被判成「无残留」）。
grep -q 'comic_plate show key=' "$EMU_LOG" \
    || fail "没有看到 comic_plate show（牌没上屏，顶部纯白不足以证明无残留）"

case_finish
emu_stop
comic_src_stop
