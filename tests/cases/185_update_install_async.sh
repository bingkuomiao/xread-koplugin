#!/bin/bash
# TC-185 更新安装不阻塞 UI（0.7.19）
# 背景：旧 applyUpdateFlow 在 runQuiet 协程里同步下载 + 解包 + 逐文件替换（socket 不让出），
#       大包下载期间 UI 实际冻住、只有进度卡文字在变；失败原因还可能只剩 E 号。
# 验收：applyUpdateFlow 调用 <0.5s 返回；子进程执行安装（结果/进度回主线程）；
#       失败卡给原文且不含 E 号；成功后显示变更/未变更数。
CASE_ID="185_update_install_async"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-185 更新安装异步化"

emu_start "home" "update_install_async"
emu_wait_mark "flow=update_install_async" 120
emu_settle 2
assert_no_fatal

line=$(grep -h 'update_install_fail ' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *ok=true*) : ;;
  *) fail "失败路径未出原因提示（$line）" ;;
esac
case "$line" in
  *has_e=true*) fail "失败卡仍显示错误号（$line）" ;;
esac

line=$(grep -h 'flow=update_install_async ' "$EMU_LOG" 2>/dev/null | tail -1)
log "  $line"
case "$line" in
  *done=true*) : ;;
  *) fail "更新安装未落定（$line）" ;;
esac
case "$line" in
  *running=true*) : ;;
  *) fail "applyUpdateFlow 没有异步返回（$line）" ;;
esac
case "$line" in
  *child=true*) : ;;
  *) fail "安装逻辑没有在子进程执行（$line）" ;;
esac
case "$line" in
  *changed=true*) : ;;
  *) fail "成功提示缺少变更/未变更数（$line）" ;;
esac

# 调用耗时（失败/成功两次）都应远小于假更新本身的 0.4s 耗时
python3 - "$EMU_LOG" <<'PY'
import re, sys
txt = open(sys.argv[1], encoding='utf-8', errors='replace').read()
vals = [float(x) for x in re.findall(r'update_install_(?:fail|async) call_dt2?=([0-9.]+)', txt)]
if not vals:
    print('FAIL: 没有 call_dt 记录')
    sys.exit(1)
if max(vals) > 0.5:
    print(f'FAIL: applyUpdateFlow 调用阻塞主线程: {vals}')
    sys.exit(1)
print('call_dt=' + ','.join(f'{v:.3f}' for v in vals))
PY
[ $? -eq 0 ] || fail "更新安装调用阻塞了 UI"

case_finish
emu_stop
