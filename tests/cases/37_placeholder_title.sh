#!/bin/bash
# TC-37 占位页「双标题」守卫（0.6.203）
# 背景：正文取不到时，占位分支把章节标题又写进正文（cached_first = "　　" .. 标题），
#       而 chapterBlock 已经用 <h2> 画了标题 → 屏上出现两行「第 313 章 …」（截图 3）。
# 修法（0.6.203）：占位正文只放「怎么办」的提示；序章类占位改成「本章暂无内容」。
# 断言（纯 Lua 桩件，不起模拟器）：
#   1. 源码里不许再出现「占位正文拼标题」的写法
#   2. 提示行不许再单独拼一次（原来 hint + cached_first 会让提示重复）
#   3. 占位正文必须非空（否则 contig_end 不推进，会退回「正文获取失败」弹窗）
#   4. 语义复算：<h2>标题</h2> + 占位正文，标题只能出现一次
CASE_ID="37_placeholder_title"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-37 占位页双标题守卫"

LJ="/opt/koreader/lib/koreader/luajit"
CHECK="$TESTS_DIR/lib/placeholder_title_check.lua"

if [ ! -f "$CHECK" ]; then
    fail "缺少 $CHECK"
else
    out=$("$LJ" "$CHECK" "$PLUGIN_SRC/main.lua" "$PLUGIN_SRC/xread/session/open_chapter.lua" 2>&1)
    rc=$?
    printf '%s\n' "$out" | tee -a "$CASE_LOG" | sed 's/^/    /'
    echo "$out" | grep -q 'verdict=PASS' || fail "placeholder_title_check verdict != PASS"
    [ "$rc" -eq 0 ] || fail "placeholder_title_check 退出码 $rc"
fi

log "  TC-37 完成"
case_finish
