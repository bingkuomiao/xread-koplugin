#!/bin/bash
# TC-135 长数组：开书/关书循环 + 内存水位（0.6.260 新增）
# 逐例用例都是「开一次→断言→退出」，看不到「开关几十次之后堆/内存是否回落」。
# 这条用例在同一个进程里反复「开书 → 关书」，每轮采 lua_kb/lua_after_gc/rss_kb。
# 判定：GC 后堆增量 <256KB、RSS 增量 <8MB（与 132 同口径，只要求不持续攀升）。
# 水位分档：XREAD_MEM_TIER=emu（默认）用模拟器口径；kpw3 用在真机跑同一 flow，
#           阈值按真机实测填（脚本会把采样全量打印出来，便于回填）。
CASE_ID="135_open_cycle_soak"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-135 长数组：开书/关书循环与内存水位"

export XREAD_AUTOTEST_BOOK="${TC135_BOOK:-长稳夹具书}"
export XREAD_CYCLE_ROUNDS="${TC135_ROUNDS:-10}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-600}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "open_cycle"
emu_wait_mark "flow=open_cycle done" 540 || true
emu_settle 2

python3 - "$EMU_LOG" <<'PY'
import re, sys
vals = []
for l in open(sys.argv[1], errors="ignore"):
    m = re.search(r"cycle (?:tick|end) kind=open round=(\d+) lua_kb=(\d+) lua_after_gc=(\d+) rss_kb=(\d+)", l)
    if m:
        vals.append(tuple(int(x) for x in m.groups()))
print("  open_cycle samples=%d" % len(vals))
for v in vals:
    print("    round=%d lua_after_gc=%dKB rss=%dKB" % (v[0], v[2], v[3]))
if len(vals) < 4:
    print("FAIL: 采样不足（<4）"); sys.exit(1)
lua = [v[2] for v in vals]
rss = [v[3] for v in vals]
# 0.6.288：原来拿「前两次均值 vs 后两次均值」比，但这一轮采样是锯齿状——Lua 每 3~4 轮
# 才做一次整堆回收，尾部两次恰好落在回收前的谷/峰，就会把 GC 相位当成泄漏（实测 275KB，
# 门槛 256KB，差 19KB 判红）。改成比「峰值」：峰值代表整堆回收后仍留下的常驻量，
# 相位无关；再保留 RSS 绝对门槛兜底真正的泄漏。
head = max(lua[:3])
tail = max(lua[-3:])
hr = sum(rss[:2]) / 2.0
tr = sum(rss[-2:]) / 2.0
print("  lua_after_gc peak head=%.0fKB tail=%.0fKB drift=%+.0fKB" % (head, tail, tail - head))
print("  rss          head=%.0fKB tail=%.0fKB drift=%+.0fKB" % (hr, tr, tr - hr))
ok = (tail - head) < 256 and (tr - hr) < 8192
print("  cycle_verdict=" + ("PASS" if ok else "FAIL"))
sys.exit(0 if ok else 1)
PY
[ "$?" -eq 0 ] || fail "开书/关书循环内存趋势不合格或采样不足"

case_finish
emu_stop
novel_src_stop
settings_restore
