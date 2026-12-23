#!/bin/bash
# TC-232 0.7.95：检查更新单弹窗固定尺寸 + 升级进度刷新降速
# 背景：
#   1) 检查更新从「正在检查」→「已是最新」→「新版本确认」时 note 有无/按钮变化导致
#      卡片高度与居中落点变化，真机连拍出现旧帧重影；
#   2) 升级进度弹窗 150ms 刷新一次，墨水屏来不及清底只能看到残影。
# 验收：
#   1) 检查更新三阶段共用同一张 Card，卡片宽/高/落点完全一致（无 note 阶段预留 note 高度）；
#   2) 升级进度写盘/读盘上屏/同步回退节流统一放慢到 1000ms，并跳过重复进度签名。
CASE_ID="232_0795_update_dialog_fixed_progress"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-232 0.7.95 检查更新固定尺寸与升级进度降速"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

card = read("xread/uikit/dialog_card.lua")
assert "reserve_note = false" in card, "Card 缺少 reserve_note 固定说明行高度选项"
assert "elseif note_reserve > 0 then" in card and "math.floor(note_reserve / 2)" in card, "Card 无 note 预留空白未上下均分，主文案不垂直居中"

mbox = read("xread/panels/message_box.lua")
assert "reserve_note = opts.reserve_note == true" in mbox, "MessageBox 未透传 reserve_note"

up = read("xread/menus/update.lua")
jobs = read("xread/menus/update_jobs.lua")
assert "local UPDATE_PROGRESS_INTERVAL_MS = 1000" in jobs, "升级进度节流未放慢到 1000ms"
assert up.count("reserve_note = true") >= 3, "检查更新/结果/确认三阶段未统一启用固定 note 预留"
seg = jobs[jobs.index("function api.childApplyUpdate"):]
assert "UPDATE_PROGRESS_INTERVAL_MS" in seg, "升级子进程/读盘上屏未使用统一节流间隔"
assert "last_sig" in seg and "sig ~= last_sig" in seg, "升级进度未跳过重复签名"
assert "150" not in seg, "升级进度仍残留 150ms 高频刷新"
flow = up[up.index("function api.applyUpdateFlow"):] + jobs[jobs.index("function api.runUpdateInstallAsync"):]
assert "UPDATE_PROGRESS_INTERVAL_MS" in flow and "last_text" in flow, "同步回退升级进度未降速/去重"
print("static_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.95 检查更新固定尺寸/进度降速静态契约未通过"

emu_start "home" "update_dialog_fixed"
emu_wait_mark "flow=update_dialog_fixed done" 150
emu_settle 2
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.findall(
    r"update_fixed loading=(-?\d+) result=(-?\d+) confirm=(-?\d+) "
    r"w=(-?\d+)/(-?\d+)/(-?\d+) y=(\S+)/(\S+)/(\S+) reuse=(\w+)/(\w+)", log)
if not m:
    print("FAIL missing update_fixed line"); sys.exit(1)
loading, result, confirm, w1, w2, w3, y1, y2, y3, reuse1, reuse2 = m[-1]
print("update_fixed:", m[-1])
if not (int(loading) > 0 and loading == result == confirm):
    print(f"FAIL card height changed: loading={loading} result={result} confirm={confirm}"); sys.exit(1)
if not (int(w1) > 0 and w1 == w2 == w3):
    print(f"FAIL card width changed: {w1}/{w2}/{w3}"); sys.exit(1)
if not (y1 == y2 == y3):
    print(f"FAIL card position changed: {y1}/{y2}/{y3}"); sys.exit(1)
if reuse1 != "true" or reuse2 != "true":
    print(f"FAIL card not reused: {reuse1}/{reuse2}"); sys.exit(1)
print("verdict=PASS")
PY
[ "$?" -eq 0 ] || fail "检查更新三阶段固定尺寸运行验收未通过"

case_finish
emu_stop