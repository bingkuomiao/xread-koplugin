#!/bin/bash
# TC-399 0.8.179 审查修复第二十五轮：首页心跳重启后旧探活回调不得修改健康状态或覆盖新定时器
CASE_ID="399_08179_review_fixes_round25"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-399 审查修复第二十五轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY2'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
ht = C.read_text("home/home_ticker", plugin)

assert "local ticker_gen = (tonumber(self._home_ticker_gen) or 0) + 1" in ht, "首页心跳未记录启动代次"
assert "self._home_ticker_gen = (tonumber(self._home_ticker_gen) or 0) + 1" in ht, "stopHomeTicker 未推进代次"
arm = ht.index("arm = function(delay)")
assert ht.index("if self._home_ticker_gen ~= ticker_gen then return end", arm) < ht.index("if live_home() ~= view", arm), "arm 未先校验心跳代次"
tick = ht.index("tick = function()")
assert ht.index("if self._home_ticker_gen ~= ticker_gen then return end", tick) < ht.index("if live_home() ~= view", tick), "tick 未先校验心跳代次"
probe = ht.index("local function on_probe(ok, why)")
assert ht.index("if self._home_ticker_gen ~= ticker_gen then return end", probe) < ht.index("self._conn_seq", probe), "on_probe 未先校验心跳代次"
stop = ht.index("api.stopHomeTicker = function(self)")
assert "self._home_ticker_gen = (tonumber(self._home_ticker_gen) or 0) + 1" in ht[stop:stop+220], "stopHomeTicker 未在取消定时器前推进代次"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("home/home_ticker", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 home/home_ticker: {p.stderr}"
print("review_fixes_round25_static=PASS")
PY2
[ "$?" -eq 0 ] || fail "第二十五轮审查修复静态契约未通过"

TTMP="$(mktemp /tmp/xread_ticker_stale.XXXXXX.lua)"
trap 'rm -f "$TTMP"' EXIT
cat >"$TTMP" <<'LUA'
package.path="./?.lua;./?/init.lua;"..package.path
local scheduled, sched_count = {}, 0
package.loaded["gettext"] = function(s) return s end
package.loaded["logger"] = { warn=function() end, info=function() end, dbg=function() end }
package.loaded["xread.core.err"] = { scope=function() return { safe=function(fn, ...) return pcall(fn, ...) end } end }
package.loaded["xread.core.timer"] = {
    key_for=function(_, tag) return tag end,
    after=function(key, delay, fn, scope)
        sched_count = sched_count + 1
        scheduled[key] = fn
        return key
    end,
    cancel=function(key) scheduled[key] = nil end,
}
package.loaded["xread.core.activity_status"] = {
    statusText=function() return "已连接" end,
    statusLocalOff=function() return "未联网" end,
    setBase=function() end,
    device_status=function() return { battery_text = "" } end,
}
package.loaded["xread.home.home_date"] = { format=function() return "date" end }
package.loaded["xread.home.home_ticker"] = nil
local probe_cb
local SHARED = {
    session={ get=function() return nil end },
    services={
        backend={
            _backendUsable=function() return true end,
            backendAddress=function() return "http://127.0.0.1:7777" end,
            clearBackendDown=function() end,
            markBackendDown=function() end,
            notifyBackendSoftDownOnce=function() end,
        },
        feedback={ uiHasOverlay=function() return false end },
        lifecycle={ acquire=function() return { alive=true } end, bind=function(_, fn) return fn end },
    },
}
local view = { opts={}, updateHeader=function() end, updateDashboard=function() end }
SHARED.services.home = { liveView=function() return view end }
local BackendProbe = { is_local_net_error=function() return false end,
    check=function(addr, timeout, cb, scope) probe_cb = cb end }
require("xread.home.home_ticker").setup({ SHARED=SHARED, BackendProbe=BackendProbe })
local api = SHARED.services.home_ticker
local plugin = { _home_view=view }
api.startHomeTicker(plugin, view)
assert(sched_count == 1 and type(scheduled.tick) == "function", "initial timer")
scheduled.tick()
assert(type(probe_cb) == "function", "probe callback not captured")
assert(sched_count == 2, "tick did not rearm")
api.startHomeTicker(plugin, view)
assert(sched_count == 3, "restart did not schedule")
local new_tick = scheduled.tick
probe_cb(true, "")
assert(plugin._health_ok == nil, "stale probe mutated health state")
assert(sched_count == 3, "stale probe rearmed timer")
assert(scheduled.tick == new_tick, "stale probe replaced current timer")
print("stale_probe_guard=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$TTMP" ) || fail "首页心跳旧探活回调防护运行态测试未通过"

case_finish
