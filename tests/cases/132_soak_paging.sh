#!/bin/bash
# TC-132 长稳：同进程连续翻页 + 内存趋势（0.6.259 建，0.6.260 脱网）
# 背景：页脚/文字层每翻一页都要重建，历史上有过「翻几百页后 Lua 堆不回落」的隐患，
#       而逐例用例都是「开一页→断言→退出」，天然看不到累积泄漏。
# 0.6.260：原来靠 bookKey 开 NAS 上的在线书，NAS 一抖就是 net_ok=false n=-1 全盘失败；
#          现在改用 lib/novel_fixture_src.py 起的本地夹具书（127.0.0.1，40 章，无外网）。
CASE_ID="132_soak_paging"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-132 长稳翻页与内存趋势（本地夹具书脱网）"

export XREAD_AUTOTEST_BOOK="${TC132_BOOK:-长稳夹具书}"
export XREAD_SOAK_ROUNDS="${TC132_ROUNDS:-12}"
export XREAD_SOAK_TURNS="${TC132_TURNS:-10}"
export EMU_TIMEOUT="${EMU_TIMEOUT:-420}"

novel_src_start 7791
seed_address "http://127.0.0.1:7791" "fixture" "fixture"

emu_start "open" "soak"
emu_wait_mark "flow=soak done" 330
emu_settle 2
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
vals = []
for l in open(sys.argv[1], errors="ignore"):
    m = re.search(r"soak (?:tick|end) round=(\d+) step=(\d+) lua_kb=(\d+) lua_after_gc=(\d+) rss_kb=(\d+)", l)
    if m:
        vals.append(tuple(int(x) for x in m.groups()))
print("  soak samples=%d" % len(vals))
if len(vals) < 6:
    print("FAIL: 采样不足（<6）"); sys.exit(1)
lua = [v[3] for v in vals]
rss = [v[4] for v in vals]
head = sum(lua[:3]) / 3.0
tail = sum(lua[-3:]) / 3.0
hr = sum(rss[:3]) / 3.0
tr = sum(rss[-3:]) / 3.0
print("  lua_after_gc head=%.0fKB tail=%.0fKB drift=%+.0fKB" % (head, tail, tail - head))
print("  rss          head=%.0fKB tail=%.0fKB drift=%+.0fKB" % (hr, tr, tr - hr))
ok = (tail - head) < 256 and (tr - hr) < 8192
print("  soak_verdict=" + ("PASS" if ok else "FAIL"))
sys.exit(0 if ok else 1)
PY
[ "$?" -eq 0 ] || fail "长稳内存趋势不合格或采样不足"

case_finish
emu_stop
novel_src_stop
settings_restore
