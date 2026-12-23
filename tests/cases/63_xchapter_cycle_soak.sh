#!/bin/bash
# TC-63 长数组：跨话循环 + 内存水位（0.6.260 新增）
# 同进程反复跳下一章（switchDocument 生产路径），用于抓跨话几十次后的堆/句柄泄漏。
# 判定同 135：GC 后堆增量 <512KB、RSS 增量 <8MB，且拟合斜率外推到全程也 <512KB。
# 0.6.289：原来只看「首两样本均值 / 末两样本均值」差 <256KB，GC 时机一点抖动就会
# 在 ±300KB 上误判（实测样本在 13.6~14.3MB 带内来回、无单调趋势）。改成同时看
# 端点差和最小二乘斜率，真实泄漏（每轮稳定上涨）仍会被抓住。
# 0.8.42：16 轮采样里堆呈 ~5 轮一次的锯齿（GC / 缓存回落），旧端点差会被首尾相位
# 放大（0.8.42 实测首轮低谷 14926KB、末轮高峰 15870KB，误报 +730KB）。改为：
# 按 round 去重、忽略最后一轮重复的 end 采样；同时比较前后半段的最小值 / 最大值
# 漂移（对锯齿相位不敏感，仍能抓住每轮稳定上涨或半程突跳的真实泄漏）与回归斜率。
CASE_ID="63_xchapter_cycle_soak"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-63 长数组：跨话循环与内存水位"

export XREAD_AUTOTEST_BOOK="${TC136_BOOK:-长稳夹具书}"
export XREAD_CYCLE_ROUNDS="${TC136_ROUNDS:-16}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-600}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "xchapter_cycle"
emu_wait_mark "flow=xchapter_cycle done" 540 || true
emu_settle 2

python3 - "$EMU_LOG" <<'PY'
import re, sys
vals = []
for l in open(sys.argv[1], errors="ignore"):
    m = re.search(r"cycle (?:tick|end) kind=xchapter round=(\d+) lua_kb=(\d+) lua_after_gc=(\d+) rss_kb=(\d+)", l)
    if m:
        vals.append(tuple(int(x) for x in m.groups()))
print("  xchapter_cycle samples=%d" % len(vals))
by_round = {}
for v in vals:
    by_round.setdefault(v[0], v)   # 同一 round 的 end 采样与 tick 重复，取先到的 tick
vals = [by_round[k] for k in sorted(by_round)]
for v in vals:
    print("    round=%d lua_after_gc=%dKB rss=%dKB" % (v[0], v[2], v[3]))
if len(vals) < 4:
    print("FAIL: 采样不足（<4）"); sys.exit(1)
lua = [v[2] for v in vals]
rss = [v[3] for v in vals]
def dedup(a):
    out = []
    for x in a:
        if not out or out[-1] != x:
            out.append(x)
    return out
lua_d = dedup(lua)
rss_d = dedup(rss)
if len(lua_d) < 4:
    lua_d, rss_d = lua, rss
if len(rss_d) < 4:
    rss_d = rss
hr = sum(rss_d[:2]) / 2.0
tr = sum(rss_d[-2:]) / 2.0
n = len(lua_d)
half = n // 2
fmin, fmax = min(lua_d[:half]), max(lua_d[:half])
smin, smax = min(lua_d[half:]), max(lua_d[half:])
min_drift, max_drift = smin - fmin, smax - fmax
xs = list(range(n))
mx = sum(xs) / float(n)
my = sum(lua_d) / float(n)
den = sum((x - mx) ** 2 for x in xs) or 1.0
slope = sum((x - mx) * (y - my) for x, y in zip(xs, lua_d)) / den
trend = slope * (n - 1)
print("  lua_after_gc rounds=%d half_min=%d->%d drift=%+dKB half_max=%d->%d drift=%+dKB slope=%.1fKB/round trend=%+.0fKB"
      % (n, fmin, smin, min_drift, fmax, smax, max_drift, slope, trend))
print("  rss          head=%.0fKB tail=%.0fKB drift=%+.0fKB" % (hr, tr, tr - hr))
ok = (min_drift < 512 and max_drift < 512 and trend < 512 and (tr - hr) < 8192)
print("  cycle_verdict=" + ("PASS" if ok else "FAIL"))
sys.exit(0 if ok else 1)
PY
[ "$?" -eq 0 ] || fail "跨话循环内存趋势不合格或采样不足"

case_finish
emu_stop
novel_src_stop
settings_restore
