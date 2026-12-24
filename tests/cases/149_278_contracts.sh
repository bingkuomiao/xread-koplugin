#!/bin/bash
# TC-149 0.6.278：最近阅读规则唯一实现 + 连接状态文案唯一出口、setBase 不再反推
CASE_ID="149_278_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-149 0.6.278 选书规则与状态文案收口"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 278), f"版本号低于 0.6.278：{ver}"

# ---------- ① 选书规则只有一份实现 ----------
mc = read("xread/cache/meta_cache.lua")
assert "function MetaCache:pickRecent(books, last_url, opts)" in mc, "meta_cache 缺 pickRecent"
assert "only_started" in mc, "pickRecent 不支持 only_started 过滤"
# 0.6.287：_prefetchRecentChapters 随预取族搬进 xread/session/prefetch.lua
for rel in ("xread/home/home_screen.lua", "xread/feature/feature_home.lua", "xread/session/prefetch.lua"):
    t = read(rel)
    assert "pickRecent" in t, f"{rel} 未改用 pickRecent"
    assert "local bt = tonumber(b.durChapterTime) or 0" not in t, f"{rel} 仍在自己比 durChapterTime"
    assert "local ht = tonumber(hero_book.durChapterTime) or 0" not in t, f"{rel} 仍在自己比 durChapterTime"
assert read("xread/session/prefetch.lua").count("{ only_started = true }") == 1, "预取目标没有按「有进度」过滤"

# ---------- ② 连接状态：文案唯一出口，setBase 不再按文案反推 ----------
st = read("xread/core/activity_status.lua")
assert "function M.statusText(ready)" in st, "缺 statusText"
assert "function M.statusPending()" in st, "缺 statusPending"
assert 'text == _("已连接")' not in st, "setBase 仍在用显示文案反推联通性"
assert "missing_ready" in st, "漏传 ready 时没有诊断日志"
for rel in ("xread/home/home_ticker.lua", "xread/reader/reader_toolbar_ui.lua"):
    t = read(rel)
    assert "ActivityStatus.statusText(" in t, f"{rel} 没有走 statusText"
for rel in ("main.lua", "xread/home/home_ticker.lua", "xread/reader/reader_toolbar_ui.lua"):
    t = read(rel)
    assert '_("已连接")' not in t and '_("已断开")' not in t, f"{rel} 仍在自拼连接状态文案"

print("contracts_278=1")
PY
[ "$?" -eq 0 ] || fail "0.6.278 静态契约未通过"

EMU_TIMEOUT=340 emu_start "home" "recent_pick_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=recent_pick_unit done" 150
emu_settle 3
assert_no_fatal
line=$(grep -m1 'flow=recent_pick_unit done' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 recent_pick_unit 标记"
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "选书规则自判不是 PASS"
echo "$line" | grep -q 'time=u://c' || fail "时间优先/同时间比章节号不对"

case_finish
