#!/usr/bin/env python3
# 归一化 xread 设置：只强制与本轮验收相关的基线键，其余（address/token/last_book_url 等）原样保留。
import re, sys, os

BASE = {
    "comic_open_budget": '"60"',
    "comic_pages_limit": '"10"',
    "comic_chapters": '"3"',
    "max_chapters": '"3"',
    "cache_depth": '"50"',
    "font_size": '"19"',
    "page_mode": '"default"',
    "footer": "1",
    "shelf_layout": '"4x4"',
    "log_level": '"debug"',
}

path = sys.argv[1] if len(sys.argv) > 1 else "/root/.config/koreader/settings/xread.lua"
if not os.path.exists(path):
    print("no settings file, skip")
    sys.exit(0)

txt = open(path, encoding="utf-8").read()
changed = []
for k, v in BASE.items():
    pat = re.compile(r'^(\s*)\["' + re.escape(k) + r'"\]\s*=\s*.*?,?\s*$', re.M)
    if pat.search(txt):
        new = pat.sub(lambda m: '%s["%s"] = %s,' % (m.group(1), k, v), txt, count=1)
        if new != txt:
            changed.append(k)
        txt = new
    else:
        idx = txt.rstrip().rfind("}")
        if idx > 0:
            txt = txt[:idx].rstrip() + '\n    ["%s"] = %s,\n}\n' % (k, v)
            changed.append(k + "(+new)")

open(path, "w", encoding="utf-8").write(txt)
print("seeded:", ",".join(changed) if changed else "already-baseline")