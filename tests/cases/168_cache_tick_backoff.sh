#!/bin/bash
# TC-168 灰底轮询按秒降频（0.6.300）
# 旧口径「2s 一拍 × 80 拍」= 160s，静止期也每 2s 唤醒一次主线程。
# 现在：前 20s 保持 2s（跟手），之后 4s，累计静止 160s 自停——总窗口不变、唤醒减半。
CASE_ID="168_cache_tick_backoff"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-168 灰底轮询按秒降频"

TMPLUA=$(mktemp /tmp/xread_cachetick_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. package.path
local T = require("xread.core.cache_states")

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

-- ① 活跃期 2s；静止满 20s 后 4s
eq(T.interval(0), 2.0, "刚变化完应为 2s")
eq(T.interval(19.9), 2.0, "静止 19.9s 仍应为 2s")
eq(T.interval(20), 4.0, "静止满 20s 应降到 4s")
eq(T.interval(100), 4.0, "长时间静止仍应为 4s")
eq(T.interval(nil), 2.0, "idle 缺失时应回退 2s")

-- ② 累计静止 160s 自停（与旧口径 2s×80 同窗口）
eq(T.should_stop(159.9), false, "159.9s 不该停")
eq(T.should_stop(160), true, "160s 应停")

-- ③ 从 0 开始按策略走，总窗口必须落在 160s 附近（不漏拍、不早停）
local idle, ticks = 0, 0
while not T.should_stop(idle) do
    idle = idle + T.interval(idle)
    ticks = ticks + 1
    if ticks > 1000 then fail("轮询停不下来") end
end
if idle < 158 or idle > 162 then
    fail(string.format("自停窗口应为 ~160s，实际 %s（%d 拍）", tostring(idle), ticks))
end
-- 20s 用 2s 拍（10 次）+ 140s 用 4s 拍（35 次）= 45 次；旧口径是 80 次
if ticks < 40 or ticks > 60 then
    fail(string.format("拍数应为 ~45（旧口径 80），实际 %d", ticks))
end

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "轮询策略校验失败：$(echo "$out" | tail -3)"
fi
log "  2s→4s 降频、累计 160s 自停（窗口不变、拍数更少）PASS"

# ④ 目录视图必须走这份策略，不能又留一套硬编码
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
cv = __import__("xread_contract").resolve_path("xread/book/catalog_view.lua", root).read_text(encoding="utf-8") + "\n" + __import__("xread_contract").resolve_path("xread/book/catalog_view_pages.lua", root).read_text(encoding="utf-8")
assert 'require("xread.core.cache_states")' in cv, "catalog_view 没接状态与轮询策略模块"
assert 'require("xread.core.cache_tick")' not in cv, "缓存轮询策略应已并入 cache_states"
assert "CacheTick.interval(self._cache_idle or 0)" in cv, "排下一拍时没走 CacheTick.interval"
assert "CacheTick.should_stop(self._cache_idle)" in cv, "自停判断没走 CacheTick.should_stop"
assert "CACHE_TICK_INTERVAL" not in cv, "还留着旧的 CACHE_TICK_INTERVAL 硬编码"
assert "CACHE_TICK_MAX_IDLE" not in cv, "还留着旧的 CACHE_TICK_MAX_IDLE 硬编码"
assert "self._cache_idle = (self._cache_idle or 0) + interval_this" in cv, \
    "静止时长没按秒累加（数拍会导致降频后窗口缩短）"
PY
# 0.7.17：补门控（同 TC-167，python 断言失败原先只给退出码，不落到 FAIL_REASONS）
[ "$?" -eq 0 ] || fail "灰底轮询降频接线契约失败"

case_finish
