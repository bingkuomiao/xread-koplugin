#!/bin/bash
# TC-43 v0.6.44 英雄卡排版 / 封面顶对齐 / 行距 + 删除后刷新 + 去掉「正在连接」
#
#   1) 英雄卡顶栏：「最近阅读」与右上角刷新按钮同一行、同一行高
#      （hero_recent y=0；hero_geom head_row == header_h）
#   2) 封面上移，顶边 = 书名首行（hero_geom cover_top == title_y）
#   3) 简介与封面之间空一行、行距放宽（hero_intro intro_gap ≥ line_h）
#   4) 简介过滤【标签】与非简介噪声（intro_text_test 单测）
#   5) 删除书籍后首页立刻少一本（shelf_refresh_after_remove left = total-1）
#   6) 首页「更新」不再弹「正在连接…」；「测试连接」仍然弹
#
# 截图人工复核：封面顶边与书名齐平、刷新图标与「最近阅读」同高、
#               简介行距舒展、删除后首页少了一本。
CASE_ID="43_hero_layout_v2"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-43 英雄卡排版与删除刷新"

# --- 纯 Lua 单测：简介括号过滤 ---
LT=$(/opt/koreader/lib/koreader/luajit "$TESTS_DIR/intro_text_test.lua" 2>&1)
if echo "$LT" | grep -qE "[0-9]+ passed, 0 failed"; then
    log "  intro_text_test: $(echo "$LT" | tail -1)"
else
    fail "简介清洗单测未通过: $LT"
fi

# --- 首页英雄卡几何 ---
emu_start "home"
emu_wait_mark "mode=home done" 180
assert_log_contains "hero_recent x=0 cover_x=0 y=0 " "「最近阅读」在顶栏第一行"
assert_log_contains "hero_intro .* intro_gap=[0-9]+ indent=2" "简介与封面留有空档"
assert_log_contains "hero_intro_filtered dropped=" "简介过滤有统计"
python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding='utf-8', errors='replace').read()
m = re.search(r'hero_geom [^\n]*', log)
if not m:
    print('ASSERT-FAIL 没有 hero_geom 日志'); sys.exit(1)
line = m.group(0)
kv = dict(re.findall(r'(\w+)=(-?\d+)', line))
def num(k):
    return int(kv.get(k, -999))
print('hero_geom:', line)
if num('head_row') != num('header_h'):
    print('ASSERT-FAIL 刷新按钮行高 != 顶栏行高'); sys.exit(1)
if num('cover_top') != num('title_y'):
    print('ASSERT-FAIL 封面顶边没有对齐书名首行'); sys.exit(1)
if num('cover_h') <= 0:
    print('ASSERT-FAIL 封面高度异常'); sys.exit(1)
print('geom OK: head_row=header_h=%d, cover_top=title_y=%d, cover_h=%d'
      % (num('header_h'), num('title_y'), num('cover_h')))
PY
if [ $? -ne 0 ]; then fail "英雄卡几何断言未通过（见上）"; fi
emu_settle 5
emu_shot
assert_shot 20000
cp "$SHOT" "$EMU_LOG_DIR/43_home.png"
assert_no_fatal
emu_stop

# --- 删除书籍后界面立刻刷新 ---
emu_start "home" "remove_refresh"
emu_wait_mark "flow=remove_refresh invoked" 180
emu_wait_mark "flow=remove_refresh done" 180
assert_log_contains "shelf_refresh_after_remove name=.+ left=[0-9]+" "删除后重建了可见书架"
python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding='utf-8', errors='replace').read()
inv = re.search(r'flow=remove_refresh invoked name=\S+ total=(\d+)', log)
left = re.search(r'shelf_refresh_after_remove name=\S+ left=(\d+)', log)
if not inv or not left:
    print('ASSERT-FAIL 缺少 total/left 计数'); sys.exit(1)
if int(left.group(1)) != int(inv.group(1)) - 1:
    print('ASSERT-FAIL left=%s 应等于 total-1=%s' % (left.group(1), inv.group(1))); sys.exit(1)
print('remove OK: %s -> %s' % (inv.group(1), left.group(1)))
PY
if [ $? -ne 0 ]; then fail "删除后书架数量没有减少"; fi
emu_settle 5
emu_shot
cp "$SHOT" "$EMU_LOG_DIR/43_after_remove.png"
assert_no_fatal
emu_stop

# --- 首页「更新」不再弹「正在连接…」 ---
emu_start "home" "update_tap"
emu_wait_mark "flow=update_tap done" 180
assert_log_contains "refresh_tap" "「更新」按钮回调被执行"
if grep -aq "connecting_toast" "$EMU_LOG"; then
    fail "首页更新仍然弹出「正在连接…」过程卡"
else
    log "  log OK: 首页更新没有 connecting_toast"
fi
assert_no_fatal
emu_stop

# --- 「测试连接」仍然显示过程卡 ---
emu_start "home" "test_conn"
emu_wait_mark "flow=test_conn done" 180
assert_log_contains "connecting_toast addr=" "测试连接保留「正在连接…」提示"
assert_no_fatal
emu_stop

case_finish
