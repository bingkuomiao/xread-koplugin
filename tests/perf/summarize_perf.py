#!/usr/bin/env python3
# 汇总 XREAD_PERF 采样：按 (场景, 指标) 统计 n / 均值 / 最小 / 最大，输出 CSV 与 markdown。
import os, re, sys, csv
from collections import defaultdict

OUT = sys.argv[1]
perf_re = re.compile(r"\[XREAD_PERF\] (\w+) ms=([0-9.]+) mem_kb=([0-9.]+) ui=([0-9]+) full=([0-9]+) partial=([0-9]+) flush=([0-9]+)(.*)")
bench_re = re.compile(r"\[XREAD_AUTOTEST\] bench (\w+) n=([0-9]+) ms_avg=([0-9.]+) ms_total=([0-9.]+) mem_kb=([0-9.]+)")
mark_re = re.compile(r"\[XREAD_PERF\] (\w+) t=([0-9.]+) mem_kb=([0-9.]+)")
stall_re = re.compile(r"\[XREAD_PERF\] stall ms=([0-9]+) mem_kb=([0-9.]+)")

rows = []          # (scenario, metric, ms, mem_kb, ui, full, partial)
bench = []         # (scenario, metric, n, avg)
marks, stalls = [], []

for name in sorted(os.listdir(OUT)):
    if not name.endswith(".stdout.log"):
        continue
    scen = re.sub(r"_r\d+\.stdout\.log$", "", name)
    for line in open(os.path.join(OUT, name), errors="ignore"):
        m = perf_re.search(line)
        if m:
            rows.append((scen, m.group(1), float(m.group(2)), float(m.group(3)),
                         int(m.group(4)), int(m.group(5)), int(m.group(6))))
            continue
        b = bench_re.search(line)
        if b:
            bench.append((scen, b.group(1), int(b.group(2)), float(b.group(3)), float(b.group(5))))
            continue
        s = stall_re.search(line)
        if s:
            stalls.append((scen, int(s.group(1))))
            continue
        mk = mark_re.search(line)
        if mk:
            marks.append((scen, mk.group(1), float(mk.group(2))))

# CSV：一条采样一行
with open(os.path.join(OUT, "perf_raw.csv"), "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["scenario", "metric", "ms", "mem_kb", "ui", "full", "partial"])
    for r in rows:
        w.writerow(r)

agg = defaultdict(list)
for scen, metric, ms, mem, ui, full, partial in rows:
    agg[(scen, metric)].append((ms, mem, ui, full, partial))

with open(os.path.join(OUT, "perf_summary.csv"), "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["scenario", "metric", "n", "avg_ms", "min_ms", "max_ms", "mem_kb", "ui", "full", "partial"])
    for (scen, metric), vals in sorted(agg.items()):
        n = len(vals)
        ms = [v[0] for v in vals]
        w.writerow([scen, metric, n, f"{sum(ms)/n:.1f}", f"{min(ms):.1f}", f"{max(ms):.1f}",
                    f"{vals[-1][1]:.0f}", vals[-1][2], vals[-1][3], vals[-1][4]])

def table(title, header, data):
    out = [f"\n## {title}\n", "| " + " | ".join(header) + " |", "|" + "|".join(["---"] * len(header)) + "|"]
    for d in data:
        out.append("| " + " | ".join(str(x) for x in d) + " |")
    return "\n".join(out) + "\n"

md = ["# xread.koplugin 性能采样汇总\n", f"采样目录：`{OUT}`\n"]

mrows = []
for (scen, metric), vals in sorted(agg.items()):
    n = len(vals); ms = [v[0] for v in vals]
    mrows.append([scen, metric, n, f"{sum(ms)/n:.1f}", f"{min(ms):.1f}", f"{max(ms):.1f}",
                  int(vals[-1][1]), vals[-1][2], vals[-1][3], vals[-1][4]])
md.append(table("阶段耗时（ms）", ["场景", "指标", "n", "均值", "最小", "最大", "mem_kb", "ui", "full", "partial"], mrows))

brows = [[s, m, n, f"{a:.2f}", int(mem)] for s, m, n, a, mem in bench]
md.append(table("微基准（纯 Lua，CPU 时间）", ["场景", "基准项", "n", "ms/次", "mem_kb"], brows))
if stalls:
    md.append(table("主线程卡顿（>300ms）", ["场景", "间隔ms"], stalls))

open(os.path.join(OUT, "SUMMARY.md"), "w").write("\n".join(md))
print(f"perf rows={len(rows)} bench={len(bench)} stalls={len(stalls)} -> {OUT}/SUMMARY.md")
