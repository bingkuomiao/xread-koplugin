#!/bin/bash
# TC-46 正文「刷新」真的重载 / 首页「同步」有反馈 / 英雄卡简介字号对齐
#
#   1) 正文菜单「刷新」= 全屏重绘 + 热重载当前 html 章节（日志 reader_refresh reload=1）
#      —— 旧版只 setDirty，用户点了看不出任何变化
#   2) 首页「同步」跑完有可见结果（日志 sync_home pushed=N，提示「已同步 N 本 / 进度已是最新」）
#      —— no_push 模式只比不写，测试不改真实进度
#   3) 英雄卡简介与下方「阅读进度 N%」同字号（源码：face = progress_label_face）
#
# 截图人工复核：46_refresh.png（刷新后的正文）、46_sync.png（同步后的首页）
CASE_ID="46_refresh_sync_intro"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-46 刷新重载 / 同步反馈 / 简介字号"

# --- 源码级断言 ---
grep -q 'self:refreshCurrentChapter()' "$PLUGIN_SRC/main.lua" \
    && log "  OK: 正文菜单「刷新」接到 refreshCurrentChapter" \
    || fail "正文菜单「刷新」没有接到 refreshCurrentChapter"

grep -q 'ProgressToast.show(T(_("正在切换书源' "$PLUGIN_SRC/xread/feature_quick_actions.lua" \
    && log "  OK: 切换书源有进度提示" \
    || fail "切换书源没有进度提示（40s 无反馈会被当成没作用）"

grep -q 'face = progress_label_face,' "$PLUGIN_SRC/xread/miui/home_view.lua" \
    && log "  OK: 简介复用进度行字号" \
    || fail "简介没有复用 progress_label_face"

# --- 会话 A：正文里点「刷新」，断言真的热重载了 html ---
emu_start "open" "panel"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=panel done" 60
emu_settle 6
emu_tap 400 560          # device_actions 第二格：刷新
emu_wait_mark "reader_refresh reload=1" 40
assert_log_contains "reader_refresh reload=1" "刷新重载了当前 html 章节"
emu_settle 3
emu_shot
cp "$SHOT" "$EMU_LOG_DIR/46_refresh.png" 2>/dev/null
assert_no_fatal
emu_stop

# --- 会话 B：首页点「同步」，断言有结果反馈 ---
emu_start "home" "home_sync"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=home_sync done" 60
emu_wait_mark "sync_home pushed=" 90
assert_log_contains "sync_home pushed=" "首页同步跑完并给出结果"
emu_settle 4
emu_shot
cp "$SHOT" "$EMU_LOG_DIR/46_sync.png" 2>/dev/null
assert_no_fatal
emu_stop

case_finish
