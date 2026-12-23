#!/bin/bash
# TC-176 常开卡顿看门狗（0.7.16）
# 背景：0.7.14 的诊断包里，用户说「测试过程卡顿」的那段时间只剩 78 秒空白 ——
#   XREAD_PERF 的 stall 采样只在环境变量打开时跑，用户不会为报障去开它；
#   而「导出前才有日志」说明真正需要的是一条常开、极便宜、只在卡住时写一行的探针。
# 0.7.16：core/perf.lua 新增 stall_watch（1s 一拍，不看 XREAD_PERF）：
#   判定 = 间隔超出标称 ≥200ms 且空档内没有重绘（e-ink full 刷新本就 300~500ms，
#   算「该慢」）且 gap < 10s（待机/睡醒不算）；明细最多一行/3s、500 行封顶，
#   每 60s 有新卡顿补一行 stall_summary。
# 断言：① stall_rule 打表（阈值/边界/重绘/待机/非法值）；② 按需开启不看 XREAD_PERF 以外的常规路径；
#       ③ 先 initLogTap 再装（落盘靠它）；④ 限流与封顶常量；⑤ 日志格式与前缀。
CASE_ID="176_stall_watchdog"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-176 常开卡顿看门狗"

TMPLUA=$(mktemp /tmp/xread_stall_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
-- perf 的自调度走 core/timer，timer 在加载时要 ui/uimanager；这里只测纯判定，给个哑桩。
package.loaded["ui/uimanager"] = { scheduleIn = function() end, unschedule = function() end }
local Perf = require("xread.core.perf")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

-- ① 标称 1s、阈值 200ms：不足阈值一律不记
eq(Perf.stall_rule(1000, 0, false), nil, "刚好 1s 不算卡顿")
eq(Perf.stall_rule(1150, 150, false), nil, "150ms 低于 200ms 阈值")
eq(Perf.stall_rule(1199, 199, false), nil, "199ms 仍是阈值下")
eq(Perf.stall_rule(1200, 200, false), "stall", "200ms 正好到阈值要记")
eq(Perf.stall_rule(2600, 1600, false), "stall", "1.6s 阻塞必须记")
eq(Perf.stall_rule(980, -20, false), nil, "负 over（拍子提前）不算")

-- ② e-ink 物理刷新：空档内有 setDirty 就归为 paint，不写明细但也不报 stall
eq(Perf.stall_rule(1450, 450, true), "paint", "有重绘的 450ms 属于该慢")
eq(Perf.stall_rule(1450, 450, false), "stall", "同一间隔无重绘才是卡顿")

-- ③ 待机/睡醒/外部抓屏：gap 大于 10s 直接丢，即使没重绘
eq(Perf.stall_rule(12000, 11000, false), "sleep", "12s 空档按待机处理")
eq(Perf.stall_rule(10000, 9000, false), "sleep", "10s 正好到待机线")
eq(Perf.stall_rule(9999, 8999, false), "stall", "9.999s 仍算卡顿")

-- ④ 阈值可配（单测/自测用），非法值回落到默认
eq(Perf.stall_rule(1100, 100, false, { limit_ms = 50 }), "stall", "limit_ms 可下调配")
eq(Perf.stall_rule(1100, 100, false, { sleep_ms = 800 }), "sleep", "sleep_ms 可下调配")
eq(Perf.stall_rule(nil, nil, false), nil, "缺参按 0 处理，不报错")

-- ⑤ 统计口：初始为 0 且可读（诊断包里 stall_summary 用它）
local n, max, total = Perf.stall_summary()
eq(n, 0, "初始卡顿计数应为 0")
eq(max, 0, "初始最大阻塞应为 0")
eq(total, 0, "初始累计阻塞应为 0")

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "卡顿判定单测失败：$(echo "$out" | tail -5)"
fi
log "  stall_rule 阈值/边界/重绘/待机/可配 PASS"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys
from pathlib import Path
root = Path(sys.argv[1])
perf = __import__("xread_contract").resolve_path("xread/core/perf.lua", root).read_text(encoding="utf-8")
main = __import__("xread_contract").resolve_path("main.lua", root).read_text(encoding="utf-8")

def check(cond, msg):
    if not cond:
        print("FAIL: " + msg)
        sys.exit(1)

# 0.7.110 省电：默认不装周期心跳；XREAD_STALL_WATCH=1 / XREAD_PERF=1 / opts.force 才启用
body = perf.split("function M.stall_watch(opts)", 1)[1].split("\nend\n", 1)[0]
check('XREAD_STALL_WATCH' in body, "stall_watch 缺少 XREAD_STALL_WATCH 按需开关")
check("enabled()" in body, "stall_watch 未在 XREAD_PERF=1 时启用")
check("opts.force == true" in body, "stall_watch 缺少显式 force 入口")
check("return false" in body, "stall_watch 未在默认关闭时提前返回")
check("installPaintCounter()" in body, "stall_watch 未装重绘计数（无法区分「该慢」与卡顿）")
check("Timer.after(STALL_KEY, tick, tick_fn)" in body, "stall_watch 未自调度下一拍（只会跑一次）")
check("UIManager:scheduleIn" not in body, "stall_watch 用了裸 scheduleIn（R5 硬规则：走 core/timer）")

# 时序：先 initLogTap（分流器决定落不落盘），再装看门狗
i_tap = main.index("SHARED.services.settings_log.initLogTap(self)")
i_watch = main.index("Perf.stall_watch()")
check 	(i_tap < i_watch, "stall_watch 早于 initLogTap（此时 logger 分流器还没装，写不进文件）")

# 限流/封顶/汇总周期：三个常量必须就位，且都真的被用到
check("STALL_GAP_S, STALL_CAP, STALL_SUM_S = 3, 500, 60" in perf,
      "限流常量未就位（一行/3s、500 行封顶、60s 汇总）")
check("(t - last_write) < STALL_GAP_S" in perf, "明细限流未实际生效")
check("s.n > cap" in perf, "会话封顶未实际生效")
check("stall_summary n=%d max=%.0fms total=%.0fms" in perf, "缺少 60s 汇总行格式")
check("STALL_SUM_S" in body, "汇总周期未接进 tick")
# 阈值可被 XREAD_STALL_MS 覆盖：验收时设 1 就能在快机器上确认记录链路（否则凑不出 ≥200ms）
check('os.getenv("XREAD_STALL_MS")' in body, "阈值缺少 XREAD_STALL_MS 覆盖（无法在模拟器上验收记录链路）")

# 落盘契约：前缀必须是 "xread "（settings_log 只接管它），级别用 warn（警告档也写）
check('"xread " .. string.format' in perf, "日志行未带 xread 前缀（分流器不会落盘）")
check("stall over=%.0fms gap=%.0fms phase=%s" in perf, "明细行格式缺 over/gap/phase")
# 明细行走 say()（warn），安装确认行走 note()（info）—— 两者用途不同，分开钉。
say_body = body.split("local function say(fmt, ...)", 1)[1].split("\n    end", 1)[0]
check("logger.warn" in say_body and "logger.info" not in say_body,
      "卡顿明细应走 warn（rank 1，警告档也写），不能走 info（警告档会丢）")
note_body = body.split("local function note(fmt, ...)", 1)[1].split("\n    end", 1)[0]
check("logger.info" in note_body, "安装确认行应走 info（它不是降级事实，不该挤进警告档）")

# phase 常开：卡顿行要能说清「卡在哪一步」，Perf.phase 不能再被 env 闸住
phase = perf.split("function M.phase(name)", 1)[1].split("\nend", 1)[0]
check("enabled()" not in phase, "Perf.phase 仍受 XREAD_PERF 限制（线上 stall 行只会是 phase=-）")
print("OK")
PY
[ $? -eq 0 ] || fail "静态契约检查失败"

log "  常开/时序/限流/落盘契约 PASS"
case_finish
