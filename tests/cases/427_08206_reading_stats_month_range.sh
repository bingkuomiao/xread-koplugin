#!/bin/bash
# TC-427 0.8.206 阅读记录「月」范围与趋势桶口径一致
# 缺陷：reading_stats_data.inRange("Month") 按自然月过滤，而 bucketize("Month")
#   按含今天在内的近 30 天（6×5 天桶）统计；月初/月末总时长、阅读天数与趋势图不一致。
# 契约：Month 范围统一为含今天在内的近 30 天，且与趋势桶包含的日期完全一致；
#   Day/Week/Year 及无上限键行为保持回归不变。
CASE_ID="427_08206_reading_stats_month_range"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-427 阅读记录月统计口径"

TMPLUA=$(mktemp /tmp/xread_427_XXXX.lua)
PLUGIN_SRC="$PLUGIN_SRC" TMPLUA="$TMPLUA" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
src = C.read_text("book/reading_stats_data", plugin)
assert 'local t = os.date("%Y-%m-%d", now - 29 * 86400)' in src, "Month 未按近 30 天窗口过滤"
assert 'key:sub(1, 7) == string.format("%04d-%02d", today.year, today.month)' not in src, "Month 仍按自然月过滤"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("book/reading_stats_data", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 book/reading_stats_data: {p.stderr}"

lua = r'''
local plugin = os.getenv("PLUGIN_SRC")
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path
package.loaded["gettext"] = function(s) return s end
package.loaded["luasettings"] = {}
package.loaded["libs/libkoreader-lfs"] = {}
package.loaded["logger"] = { warn = function() end }
local RS = require("xread.book.reading_stats_data")
local methods = RS.setup({
    Safe = { safe = function(fn, ...) return pcall(fn, ...) end },
    Paths = { bookDir = function() return "/tmp" end },
    BookFilter = { isVideoTitle = function() return false end },
})
local fixed = os.time({ year = 2027, month = 1, day = 2, hour = 12 })
local today = os.date("%Y-%m-%d", fixed)
local k1 = os.date("%Y-%m-%d", fixed - 1 * 86400)
local k6 = os.date("%Y-%m-%d", fixed - 6 * 86400)
local k7 = os.date("%Y-%m-%d", fixed - 7 * 86400)
local k29 = os.date("%Y-%m-%d", fixed - 29 * 86400)
local k30 = os.date("%Y-%m-%d", fixed - 30 * 86400)
assert(methods.inRange(today, "Day", fixed), "Day 今天应命中")
assert(not methods.inRange(k1, "Day", fixed), "Day 昨天不应命中")
assert(methods.inRange(k6, "Week", fixed), "Week 第 7 天应命中")
assert(not methods.inRange(k7, "Week", fixed), "Week 第 8 天不应命中")
assert(methods.inRange(k29, "Month", fixed), "Month 第 30 天应命中")
assert(not methods.inRange(k30, "Month", fixed), "Month 第 31 天不应命中")
assert(methods.inRange("2026-12-20", "Month", fixed), "Month 应包含跨月上月日期")
assert(not methods.inRange("2026-01-02", "Year", fixed), "Year 不应命中往年")
assert(methods.inRange("2027-01-01", "Year", fixed), "Year 应命中本年")

local orig_time = os.time
os.time = function() return fixed end
local days = {}
days[k29] = 10
days[k30] = 20
days[today] = 5
local bars = methods.bucketize(days, "Month")
os.time = orig_time
local sum = 0
for _, b in ipairs(bars) do sum = sum + (tonumber(b.value) or 0) end
local expect = 0
for k, v in pairs(days) do
    if methods.inRange(k, "Month", fixed) then expect = expect + v end
end
assert(sum == expect and sum == 15, "Month 趋势桶总和应与范围过滤一致: " .. tostring(sum))
print("TC427 UNIT PASS")
'''
Path(os.environ["TMPLUA"]).write_text(lua, encoding="utf-8")
print("reading_stats_month_static=PASS")
PY
[ "$?" -eq 0 ] || { rm -f "$TMPLUA"; fail "阅读记录月统计静态契约未通过"; }

PLUGIN_SRC="$PLUGIN_SRC" KOREADER_DIR=/opt/koreader /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/427_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/427_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-427 阅读记录月统计单测未通过（见 427_unit.log）"
grep -q "TC427 UNIT PASS" "$RUN_DIR/427_unit.log" || fail "TC-427 单测未输出 TC427 UNIT PASS"

case_finish
