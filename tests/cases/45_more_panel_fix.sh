#!/bin/bash
# TC-45 正文菜单章节名左对齐 / 目录作者行去冒号 / 「更多」面板点击链路
#
#   1) 正文工具栏章节名左对齐（源码：_chapter_row 里 halign = "left"）
#   2) 目录页作者行不带冒号（源码：无「作者：」）
#   3) 连点「更多」只留一层面板（日志 more_panel_reuse）
#   4) 「更多 → 系统管理」真的打开 KOReader 菜单（日志 more_row_tap + header_title menu_ok）
#   5) 连点首页标题不会叠出两层菜单（menu_container 判据，日志 header_title menu_ok）
#
# 截图人工复核：45_more.png（面板）、45_sysmenu.png（系统菜单）、45_title.png（标题双击后仍是单层菜单）
CASE_ID="45_more_panel_fix"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-45 章节名左对齐 / 作者去冒号 / 更多面板链路"

# --- 源码级断言（不依赖模拟器）---
grep -q 'alignment = "left", halign = "left", bold = true' \
    "$PLUGIN_SRC/xread/miui/reader_toolbar.lua" \
    && log "  OK: 正文菜单章节名左对齐" \
    || fail "正文工具栏章节名没有改成左对齐"

if grep -q '_("作者：")' "$PLUGIN_SRC/xread/catalog_view.lua"; then
    fail "目录页作者行仍带冒号（作者：）"
else
    grep -q '_("作者 ")' "$PLUGIN_SRC/xread/catalog_view.lua" \
        && log "  OK: 目录作者行无冒号" \
        || fail "目录作者行文案未按预期改为「作者 」"
fi

# --- 会话 A：同一 tick 连开两次「更多」只留一层 + 系统管理能打开菜单 ---
# 用 flow=more_double 在同一个 tick 里连调两次 showMorePanel()，
# 这正是卡顿后事件排队的效果（手动连点 ≡ 时第二次落在遮罩上，只会关闭面板）。
emu_start "home" "more_double"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=more_double done" 60
sleep 2
assert_log_contains "more_panel_reuse" "连开两次「更多」复用了同一层（没有叠两张面板）"
SYS=$(grep -a "more_row text=系统管理" "$EMU_LOG" | tail -1)
if [ -z "$SYS" ]; then
    fail "面板里没有找到「系统管理」行"
else
    sx=$(echo "$SYS" | sed 's/.* x=\([0-9]*\).*/\1/')
    sy=$(echo "$SYS" | sed 's/.* y=\([0-9]*\).*/\1/')
    log "  系统管理 -> $sx,$sy"
    emu_tap "$sx" "$sy"
    emu_wait_mark "header_title menu_ok" 30
    assert_log_contains "more_row_tap tag=系统管理" "「系统管理」这一行确实收到了点击"
    assert_log_contains "header_title menu_ok" "系统菜单真的弹出来了"
fi
emu_settle 4
emu_shot
cp "$SHOT" "$EMU_LOG_DIR/45_sysmenu.png" 2>/dev/null
assert_no_fatal
emu_stop

# --- 会话 B：连点首页标题，不应叠出两层菜单 ---
emu_start "home"
emu_wait_mark "mode=home done" 180
emu_settle 6
emu_tap 60 45            # 左上角标题「阅读X」
sleep 2
emu_tap 60 45            # 连点：已经开着就不要再开一层
sleep 4
assert_log_contains "header_title menu_ok" "点标题打开了系统菜单"
MENU_OK=$(grep -ac "header_title menu_ok" "$EMU_LOG")
log "  menu_ok 次数: $MENU_OK（连点只应成功一次）"
if [ "$MENU_OK" -ne 1 ]; then
    fail "连点标题打开了 $MENU_OK 次菜单（应为 1，否则会叠层）"
fi
emu_settle 4
emu_shot
cp "$SHOT" "$EMU_LOG_DIR/45_title.png" 2>/dev/null
assert_no_fatal
emu_stop

case_finish
