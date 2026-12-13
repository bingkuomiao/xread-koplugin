#!/bin/bash
# TC-151 弱网（TCP 连上但后端不回包）下逐个点击插件按钮
# 背景：弱网比断网更阴险——连接能建立，请求永远等不到响应。若某条路径同步等它，
#      按钮按下后整屏冻住十几秒，用户会以为插件崩了。
# 判据：14 个按钮动作全部返回、无抛错、单次同步耗时 < 400ms；请求确实发出去了
#      （日志里应看到后端地址被访问），但 UI 不等它。
CASE_ID="160_weaknet_buttons"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-151 弱网逐按钮点击可靠性"

PORT=7799
pkill -f "blackhole_src.py --port $PORT" 2>/dev/null
python3 "$TESTS_DIR/lib/blackhole_src.py" --port "$PORT" >/tmp/xw_blackhole.log 2>&1 &
BH_PID=$!
sleep 1
if ! kill -0 "$BH_PID" 2>/dev/null; then
    fail "弱网夹具没起来（端口 $PORT）"
fi

export XREAD_OFFLINE_MODE=slow
export XREAD_OFFLINE_PORT=$PORT
emu_start "home" "offline_buttons"
emu_wait_mark "flow=offline_buttons" 300
assert_no_fatal

LINE=$(grep -F "offline_buttons mode=slow" "$EMU_LOG" | tail -1)
if [ -z "$LINE" ]; then
    fail "没有收到 offline_buttons 汇总行"
else
    log "  $LINE"
    N=$(printf '%s' "$LINE" | sed -n 's/.* n=\([0-9]*\).*/\1/p')
    MAX=$(printf '%s' "$LINE" | sed -n 's/.* max_ms=\([0-9]*\).*/\1/p')
    FAILS=$(printf '%s' "$LINE" | sed -n 's/.* fails=\([0-9]*\).*/\1/p')
    [ "${N:-0}" -ge 14 ] || fail "按钮动作只跑了 ${N:-0} 个（应 ≥14）"
    [ "${FAILS:-1}" -eq 0 ] || fail "有 ${FAILS} 个按钮动作抛错"
    [ "${MAX:-9999}" -lt 400 ] || fail "单个按钮同步耗时 ${MAX}ms ≥ 400ms（弱网把界面冻住了）"
fi

# 弱网下应看到请求确实打到了吊死端口（否则「不卡」是因为根本没发请求）
if grep -q "ACCEPT" /tmp/xw_blackhole.log 2>/dev/null; then
    log "  弱网夹具确认收到连接（$(grep -c ACCEPT /tmp/xw_blackhole.log) 次）"
else
    fail "弱网夹具没有收到任何连接，弱网场景未真正生效"
fi

case_finish
emu_stop
pkill -f "blackhole_src.py --port $PORT" 2>/dev/null
