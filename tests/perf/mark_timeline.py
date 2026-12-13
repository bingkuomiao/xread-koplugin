#!/usr/bin/env python3
import re, os, sys
D = sys.argv[1]
mark = re.compile(r"\[XREAD_PERF\] (\w+) t=([0-9.]+) mem_kb=([0-9.]+)")
for f in ["home_r1", "home_r2", "shelf_r1", "shelf_r2", "open_r1", "catalog_r1"]:
    p = os.path.join(D, f + ".stdout.log")
    if not os.path.exists(p):
        continue
    print("==", f)
    prev = None
    for line in open(p, errors="ignore"):
        m = mark.search(line)
        if not m:
            continue
        name, t = m.group(1), float(m.group(2))
        if prev:
            print(f"  {name:22s} +{(t-prev)*1000:7.1f}ms  mem={int(float(m.group(3)))}KB")
        else:
            print(f"  {name:22s}  t0")
        prev = t
