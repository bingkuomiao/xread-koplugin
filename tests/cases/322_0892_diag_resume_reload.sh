#!/bin/bash
# TC-322 0.8.92：v0.8.90 真机诊断日志回溯修复
# ① autosleep.onResume 直读 shared.session.open_path 触发 SHARED 护栏（唤醒报错、首页时钟不恢复）；
# ② hotReload 在 reloadDocument 重建 ReaderUI 后用旧 ui 发 GotoPage，旧 document 已释放。
CASE_ID="322_0892_diag_resume_reload"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-322 0.8.92 诊断日志回溯：唤醒 session 读取与热重载新 ui 定位"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

sleep_lua = read("menus/autosleep")
assert 'shared.session:get("open_path")' in sleep_lua, "autosleep 未通过 session:get 读取 open_path"
assert "shared.session.open_path" not in sleep_lua, "autosleep 仍直读 shared.session.open_path"

util_lua = read("core/local_util")
assert 'SHARED.runtime:get("ui")' in util_lua, "hotReload 未在回调时解析新注册的 ReaderUI"
assert 'if not (current_ui and current_ui.document) then current_ui = ui end' in util_lua, "hotReload 缺少旧 ui 兜底"
assert 'if resume_page > 1 and current_ui and current_ui.document then' in util_lua, "hotReload 未校验新 ui.document"
assert 'current_ui.handleEvent, current_ui, Event:new("GotoPage", resume_page)' in util_lua, "GotoPage 未使用新 ui"
assert 'ui.handleEvent, ui' not in util_lua, "hotReload 仍用旧 ui 发 GotoPage"
assert 'local footer = current_ui and current_ui.view and current_ui.view.footer' in util_lua, "footer 未使用新 ui"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("menus/autosleep", "core/local_util"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0892_diag_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.92 诊断日志回溯静态契约未通过"

LUA_TEST="/tmp/xread_0892_resume_session.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local failures = {}
local fake_err = {}
fake_err.scope = function()
    return {
        safe = function(fn, ...)
            local ok, err = pcall(fn, ...)
            if not ok then failures[#failures + 1] = tostring(err) end
            return ok
        end,
        probe = function(fn, ...)
            local ok, v = pcall(fn, ...)
            if ok then return true, v end
            return false, nil
        end,
    }
end
fake_err.safe = function(_, _, _, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then failures[#failures + 1] = tostring(err) end
    return ok
end
package.preload["xread.core.err"] = function() return fake_err end
package.preload["device"] = function()
    return { isKindle = false, getPowerDevice = function() return nil end, canSuspend = function() return true end }
end
package.preload["ui/uimanager"] = function()
    return { getElapsedTimeSinceBoot = function() return 1 end, event_hook = { register = function() end } }
end
package.preload["xread.core.timer"] = function()
    return { after = function() end, cancel = function() end, app_scope = function() end, fire = function() end }
end
package.preload["xread.core.plog"] = function()
    return { dlog = function() end, dlogw = function() end }
end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["xread.uikit.repaint"] = function()
    return { request_wake_cleanup = function() return true end }
end
package.preload["xread.menus.pinlock"] = function() return {} end

package.path = plugin_root .. "/?.lua;" .. package.path
local AS = require("xread.menus.autosleep")

local state = { open_path = nil }
local session = setmetatable({
    get = function(_, key)
        assert(key == "open_path", "unexpected get: " .. tostring(key))
        return state[key]
    end,
    set = function(_, key, value)
        state[key] = value
    end,
}, {
    __index = function(_, key)
        error("xread: direct field access removed: SHARED.session." .. tostring(key) .. " (use :get/:set)", 2)
    end,
})

local resumed, ticker = 0, 0
local shared = {
    session = session,
    services = {
        lifecycle = { resume = function() resumed = resumed + 1 end },
        settings_log = { getSetting = function() return nil end, saveSetting = function() end },
        home_ticker = { startHomeTicker = function() ticker = ticker + 1 end },
        backend = { clearBackendDown = function() end, refreshConnStatus = function() end },
    },
}
local plugin = { _home_view = { _miu_closed = false } }
AS.setup(plugin, shared)
AS.onResume()

assert(#failures == 0, "onResume 触发护栏错误: " .. tostring(failures[1]))
assert(resumed == 1, "onResume 未恢复生命周期")
assert(ticker == 1, "首页无 open_path 时未恢复首页时钟")

state.open_path = "book.html"
AS.onResume()
assert(#failures == 0, "onResume(open_path) 触发护栏错误: " .. tostring(failures[1]))
assert(ticker == 1, "已打开书时不应启动首页时钟")
print("0892_resume_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.92 唤醒 session 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
