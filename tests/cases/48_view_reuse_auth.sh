#!/bin/bash
# TC-48 视图复用 / token 持久化 / 更新检查子进程
#
#   1) 首页与书架在数据指纹和页码都没变时复用现有 view，不再拆掉重建
#   2) 登录 token 持久化：第二次启动不再同步登录
#   3) 失效 token（400 NEED_LOGIN）能自动重登并写回新 token
#   4) 静默更新检查在子进程跑，父进程不冻结

CASE_ID="48_view_reuse_auth"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-48 视图复用 / token / 子进程更新检查"

# --- 源码级断言 ---
grep -q 'function M.booksSignature' "$PLUGIN_SRC/xread/util.lua" \
    && log "  OK: 有书架数据指纹" \
    || fail "缺少 booksSignature"

grep -q '_xread_data_sig == data_sig' "$PLUGIN_SRC/xread/feature_home.lua" \
    && log "  OK: 首页有复用判定" \
    || fail "首页没有复用判定"

grep -q 'shelf_view reused' "$PLUGIN_SRC/main.lua" \
    && log "  OK: 书架有复用标记" \
    || fail "书架没有复用标记"

grep -q 'auth_cache' "$PLUGIN_SRC/main.lua" \
    && log "  OK: token 持久化已接入" \
    || fail "token 持久化未接入"

grep -q 'need_login' "$PLUGIN_SRC/xread/client.lua" \
    && log "  OK: 400 NEED_LOGIN 被识别为鉴权失败" \
    || fail "400 NEED_LOGIN 未纳入鉴权失败"

grep -q 'runInSubProcess' "$PLUGIN_SRC/xread/feature_menus.lua" \
    && log "  OK: 更新检查走子进程" \
    || fail "更新检查仍在 UI 线程"

export XREAD_PERF=1

# --- 会话 A：连续两次进首页，第二次必须走复用快路径 ---
emu_start "open" "home_reenter"
emu_wait_mark "flow=home_reenter done" 180
assert_log_contains "home_build" "首页已构建"
assert_log_contains "reused" "第二次进首页复用了现有 view"
assert_no_fatal
emu_stop

# --- 会话 B：连续两次进书架，第二次必须打印复用标记 ---
emu_start "open" "shelf_reenter"
emu_wait_mark "flow=shelf_reenter done" 180
assert_log_contains "shelf_view reused" "第二次进书架复用了现有 view"
assert_no_fatal
emu_stop

case_finish
