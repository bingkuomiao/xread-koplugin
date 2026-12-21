#!/bin/bash
# TC-122 0.6.230 账号 / 地址表单面板运行态
# 背景：account.lua、server.lua 的卡片骨架整段搬进 xread.panels.form_panel，属于「面板重写」，
# 只做静态契约断言不够——必须真的把面板开起来，确认行数、标题、无 Lua 报错。
CASE_ID="122_account_form_panel"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-122 账号/地址表单面板运行态"

force_day_mode
mkdir -p "$RUN_DIR"

# 1) 账号管理：3 行字段（昵称/账号/密码）
EMU_LOG="$RUN_DIR/122_account.emu.log"
emu_start "home" "account_panel"
emu_wait_mark "flow=account_panel done" 180 || fail "账号面板未在 180s 内打开"
acc_line=$(grep -o 'account_panel dialog=[a-z]* rows=[-0-9]* title=[^ ]*' "$EMU_LOG" | tail -1)
log "  account: ${acc_line:-<none>}"
echo "$acc_line" | grep -q 'dialog=true rows=3' || fail "账号面板未建出 3 行字段：${acc_line:-<none>}"
assert_no_fatal || fail "账号面板出现 Lua 错误"
emu_settle 4
emu_shot
assert_shot 20000
emu_stop
sleep 2

# 2) 地址管理：至少 2 行字段（地址 + 端口/路径类）
EMU_LOG="$RUN_DIR/122_server.emu.log"
emu_start "home" "server_panel"
emu_wait_mark "flow=server_panel done" 180 || fail "地址面板未在 180s 内打开"
srv_line=$(grep -o 'server_panel dialog=[a-z]* rows=[-0-9]*' "$EMU_LOG" | tail -1)
log "  server: ${srv_line:-<none>}"
srv_rows=$(echo "$srv_line" | sed -n 's/.*rows=\([-0-9]*\).*/\1/p')
echo "$srv_line" | grep -q 'dialog=true' || fail "地址面板未打开：${srv_line:-<none>}"
[ -n "$srv_rows" ] && [ "$srv_rows" -ge 2 ] || fail "地址面板字段行不足 2 行：${srv_rows:-?}"
assert_no_fatal || fail "地址面板出现 Lua 错误"
emu_settle 4
emu_shot
assert_shot 20000
emu_stop

log "  VERDICT: PASS"
case_finish