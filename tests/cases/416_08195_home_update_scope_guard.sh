#!/bin/bash
# TC-416 0.8.195 首页更新在用户离页后不得继续拉书架/重建首页
CASE_ID="416_08195_home_update_scope_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-416 首页更新离页收口"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
fh = C.read_text("feature/feature_home", plugin)
start = fh.index("api.buildHomeActions = function")
end = fh.index("api.buildHomeActions", start + 1) if fh.find("api.buildHomeActions", start + 1) != -1 else len(fh)
seg = fh[start:end]
guard = 'if lscope and LC and type(LC.alive) == "function" and not LC.alive(lscope) then done() return end'
assert seg.count(guard) >= 4, "首页更新流程缺少登录回调/书架回调作用域存活守卫"
assert "ensureLoginAsync(self, function(ok_login)\n                        " + guard in seg, "登录回调未先校验首页 scope 存活"
assert "fetchShelfAsync(self, function(ok, books)\n                        " + guard in seg, "书架回调未先校验首页 scope 存活"
assert "Err.safe(\"misc\", \"home.update.cb\", nil, function()\n                            " + guard in seg, "首页更新回调未校验首页 scope 存活"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("feature/feature_home", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/feature_home: {p.stderr}"
print("home_update_scope_static=PASS")
PY
[ "$?" -eq 0 ] || fail "首页更新离页收口静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local function noop() end
package.loaded["logger"] = { warn = noop, info = noop, err = noop, dbg = noop }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template = function(s) return s end }
local function safe_call(fn, ...)
    local res = { pcall(fn, ...) }
    if res[1] then return true, unpack(res, 2, #res) end
    return false, tostring(res[2])
end
local Safe = {
    safe = function(fn, ...) return safe_call(fn, ...) end,
    probe = function(fn, ...) return pcall(fn, ...) end,
}
package.loaded["xread.core.err"] = {
    scope = function() return Safe end,
    safe = function(_, _, _, fn, ...) return safe_call(fn, ...) end,
    next_tick = function(fn) fn() end,
}
package.loaded["xread.core.context"] = {}
package.loaded["xread.panels.message_box"] = { confirm = function() return {} end, toast = noop }
package.loaded["xread.core.autotest"] = { enabled = function() return false end, log = noop, logf = noop, flush = noop }
package.loaded["ui/uimanager"] = { isWidgetShown = function() return false end, show = noop, close = noop, nextTick = function(_, fn) fn() end }
package.loaded["xread.uikit.layout"] = {}
package.loaded["xread.home.home_view"] = { is_shown = function() return true end }
package.loaded["xread.home.hero_info"] = { build = function() return {} end }
package.loaded["xread.uikit.repaint"] = { close = noop, debounce = noop, cancel = noop, setDirty = noop, commit = noop }
package.loaded["xread.panels.progress_toast"] = { show = noop, close_if = noop, update = noop, aborted_for = function() return false end, owned_by = function() return false end }
package.loaded["xread.core.activity_status"] = { set = noop, clear = noop }
local app_scope = { _alive = true }
local lscope
package.loaded["xread.core.timer"] = {
    app_scope = function() return app_scope end,
    home_scope = function() return lscope end,
    next_tick = function(fn) fn() end,
    fire = function(_, _, fn) fn() end,
}
package.loaded["xread.reader.reader_night"] = {}
package.loaded["xread.core.subproc"] = {}
package.loaded["xread.core.poll"] = { every = function() return {} end }
package.loaded["xread.core.json"] = { encode = function() return "{}" end, decode = function() return {} end }
local pending_fetch, fetch_calls = nil, 0
package.loaded["xread.feature.home_sync"] = {
    setup = function()
        return {
            scheduleSilentOrderSync = noop, loginAsync = noop, syncProgressFromHome = noop,
            fetchShelfAsync = function(_, cb) fetch_calls = fetch_calls + 1; pending_fetch = cb end,
        }
    end,
}
package.loaded["xread.home.home_screen"] = { setup = noop }
package.loaded["xread.home.home_ticker"] = { setup = noop }
package.loaded["xread.book.bookshelf_view"] = { setup = noop }

local pending_login, show_calls, put_calls, info_calls = nil, 0, 0, 0
local meta = { books = { { bookUrl = "u-existing", name = "旧书" } } }
function meta:getShelf() return self.books end
function meta:putShelf(books) put_calls = put_calls + 1; self.books = books; return true end
function meta:mergeShelf(remote, local_books) return remote or local_books end

local shared = {
    services = {
        home = {
            showHome = function() show_calls = show_calls + 1 end,
            refreshHomeIfOpen = function() end,
        },
        backend = {
            currentAuthEpoch = function() return 1 end,
            isAuthEpoch = function(_, e) return e == 1 end,
            withBackend = function(_, fn) fn(); return true end,
            ensureLoginAsync = function(_, cb) pending_login = cb end,
            showBackendIssue = function() info_calls = info_calls + 1 end,
        },
        feedback = { showInfo = function() info_calls = info_calls + 1 end },
        lifecycle = {
            current = function(k) if k == "home" then return lscope end end,
            alive = function(s) return s and s.alive == true end,
            add_cleanup = function(scope, fn) return { scope = scope, fn = fn } end,
            remove_cleanup = noop,
        },
        cover = {}, reader_close = {}, toolbar_ui = {},
    },
    hooks = { register = function() end },
    session = { get = function() return nil end, set = noop },
    runtime = { get = function() return nil end, set = noop },
}
local FeatureHome = require("xread.feature.feature_home")
FeatureHome.setup({ XRead = {}, SHARED = shared, LocalUtil = {} })
local self = { meta_cache = meta }
local actions = shared.services.home.buildHomeActions(self)
local update_cb
for _, a in ipairs(actions) do if a.label == "更新" then update_cb = a.callback end end
assert(type(update_cb) == "function", "未找到首页更新按钮回调")

-- 场景 1：离开首页后，迟到登录回调不得再发起书架拉取
lscope = { alive = true }
pending_login = nil
update_cb()
assert(self._home_update_pending == true, "点击更新后未置 pending")
assert(type(pending_login) == "function", "未调用 ensureLoginAsync")
lscope.alive = false
pending_login(true)
assert(fetch_calls == 0, "离页后迟到登录回调仍发起 fetchShelfAsync")
assert(show_calls == 0, "离页后迟到登录回调仍重建首页")
assert(self._home_update_pending == nil, "离页后未清理 _home_update_pending")

-- 场景 2：书架拉取在途时离页，迟到回调不得写缓存或重建首页
lscope = { alive = true }
pending_login, pending_fetch = nil, nil
update_cb()
assert(type(pending_login) == "function", "第二次点击未调用 ensureLoginAsync")
pending_login(true)
assert(fetch_calls == 1 and type(pending_fetch) == "function", "登录成功后未发起书架拉取")
lscope.alive = false
pending_fetch(true, { { bookUrl = "u-new", name = "新书" } })
assert(put_calls == 0, "离页后迟到书架回调仍写入本地书架缓存")
assert(show_calls == 0, "离页后迟到书架回调仍重建首页")
assert(info_calls == 0, "离页后仍弹出更新失败提示")
assert(self._home_update_pending == nil, "离页后未清理更新 pending 状态")
print("home_update_scope_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "首页更新离页收口运行态用例未通过"

case_finish
