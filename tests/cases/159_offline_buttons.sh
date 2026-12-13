#!/bin/bash
# TC-150 无网（后端不可达）下逐个点击插件按钮
# 背景：现场断网时，首页更新/同步/统计/缓存等按钮都会去摸后端；若某处是同步等待，
#      按下去就会整屏卡住，甚至因为异常把插件打崩。
# 判据：14 个按钮动作全部返回、无抛错、单次同步耗时 < 400ms，全程无致命错误。
CASE_ID="159_offline_buttons"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-150 无网逐按钮点击可靠性"

export XREAD_OFFLINE_MODE=dead
export XREAD_OFFLINE_PORT=1
emu_start "home" "offline_buttons"
emu_wait_mark "flow=offline_buttons" 300
assert_no_fatal

LINE=$(grep -F "offline_buttons mode=dead" "$EMU_LOG" | tail -1)
if [ -z "$LINE" ]; then
    fail "没有收到 offline_buttons 汇总行"
else
    log "  $LINE"
    N=$(printf '%s' "$LINE" | sed -n 's/.* n=\([0-9]*\).*/\1/p')
    MAX=$(printf '%s' "$LINE" | sed -n 's/.* max_ms=\([0-9]*\).*/\1/p')
    FAILS=$(printf '%s' "$LINE" | sed -n 's/.* fails=\([0-9]*\).*/\1/p')
    [ "${N:-0}" -ge 14 ] || fail "按钮动作只跑了 ${N:-0} 个（应 ≥14）"
    [ "${FAILS:-1}" -eq 0 ] || fail "有 ${FAILS} 个按钮动作抛错"
    [ "${MAX:-9999}" -lt 400 ] || fail "单个按钮同步耗时 ${MAX}ms ≥ 400ms（按下即卡）"
fi

# 逐条动作都要有结果，避免「静默没执行」
for name in refresh search sync night_on night_off settings local_stats weread_stats shelf_title quick_panel more_panel reader_menu account server_manage; do
    grep -qF "offline_btn mode=dead name=$name" "$EMU_LOG" || fail "动作未执行: $name"
done

case_finish
emu_stop
