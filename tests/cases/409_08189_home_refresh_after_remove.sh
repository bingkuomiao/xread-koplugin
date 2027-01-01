#!/bin/bash
# TC-409 0.8.189 真机反馈：首页删除书籍后 hero 与书架首本仍显示到翻页才消失（隐藏旧书架劫持首页刷新）。
CASE_ID="409_08189_home_refresh_after_remove"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-409 首页删除后即时刷新"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
rm = C.read_text("feature/cache/remove", plugin)
fh = C.read_text("feature/feature_home", plugin)
hs = C.read_text("home/home_screen", plugin)

assert "local function stack_pos(widget)" in rm, "remove.lua 缺少窗口栈位置判定"
assert "local shelf_pos, home_pos = stack_pos(shelf), stack_pos(home)" in rm, "删除后刷新未按窗口栈判定可见视图"
assert "local use_shelf = shelf and not shelf._miu_closed" in rm, "删除后刷新仍只看书架存活状态"
assert "if shelf and not shelf._miu_closed then" not in rm, "删除后刷新仍无条件优先刷新隐藏书架"
assert "self._home_view = home" in rm and "self._home_refresh_at = 0" in rm, "删除后未刷新存活的首页"

assert "api.shelfCoversHome = function(self)" in hs, "home_screen 缺少书架是否盖住首页判定"
assert 'self._shelf_view or SHARED.runtime:get("shelf_view")' in hs and "UIManager._window_stack" in hs, "shelfCoversHome 未按窗口栈判定层级"
assert fh.count("SHARED.services.home.shelfCoversHome and SHARED.services.home.shelfCoversHome(self)") >= 2, "rebuildHomeNow/refreshHomeIfOpen 未按书架是否盖住首页放行"
assert "if self._shelf_view and not self._shelf_view._miu_closed then return end" not in fh, "首页重建仍被存活但隐藏的书架拦截"

for name, key in (("remove", "feature/cache/remove"), ("feature_home", "feature/feature_home"), ("home_screen", "home/home_screen")):
    lj = "/opt/koreader/lib/koreader/luajit"
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {name}: {p.stderr}"
print("home_refresh_after_remove_static=PASS")
PY
[ "$?" -eq 0 ] || fail "首页删除即时刷新静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["xread.core.autotest"] = { enabled = function() return false end, logf = function() end, log = function() end, flush = function() end }
package.loaded["xread.feature.cache.guard"] = function(fn) return pcall(fn) end
package.loaded["xread.panels.message_box"] = {}
package.loaded["xread.core.idle"] = { schedule = function() end }
package.loaded["xread.core.timer"] = { app_scope = function() return {} end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
local UIManager = { _window_stack = {}, isWidgetShown = function(_, w)
    for _, e in ipairs(UIManager._window_stack) do if e.widget == w then return true end end
    return false
end }
package.loaded["ui/uimanager"] = UIManager

local Remove = require("xread.feature.cache.remove")
local function new_env()
    local shared = { services = { cache_ops = {}, home = {}, shelf = {} }, runtime = { set = function() end, get = function() end } }
    shared.services.home.rebuild_calls = 0
    shared.services.home.rebuildHomeNow = function() shared.services.home.rebuild_calls = shared.services.home.rebuild_calls + 1 end
    shared.services.home.refreshHomeIfOpen = function() shared.services.home.rebuild_calls = shared.services.home.rebuild_calls + 1 end
    shared.services.shelf.refresh_calls = 0
    shared.services.shelf.refreshMiuiShelfGrid = function() shared.services.shelf.refresh_calls = shared.services.shelf.refresh_calls + 1 end
    shared.services.home.showHome = function() end
    local env = { XRead = {}, SHARED = shared, removeBookCacheFiles = function() end }
    Remove.setup(env)
    return shared
end

local function make_self(shared, home, shelf)
    return {
        meta_cache = { getShelf = function() return { { bookUrl = "u2", name = "乙" } } end },
        _home_view = home, _shelf_view = shelf,
        _shelf_page = 1, _home_shelf_page = 1,
    }
end

-- 1) 真机现场：书架曾打开且仍存活在栈里，但回到首页后 home 在 shelf 上方；删书必须刷新首页
do
    local shared = new_env()
    local home, shelf, fm = { _miu_closed = false }, { _miu_closed = false }, { _miu_closed = false }
    UIManager._window_stack = { { widget = fm }, { widget = shelf }, { widget = home } }
    local self = make_self(shared, home, shelf)
    shared.services.cache_ops._refreshShelvesAfterRemove(self, { bookUrl = "u1", name = "甲" }, { { bookUrl = "u2", name = "乙" } })
    assert(shared.services.home.rebuild_calls == 1, "删除后首页未即时重建（被隐藏书架劫持）")
    assert(shared.services.shelf.refresh_calls == 0, "首页在顶时不应只刷新屏幕外书架")
end

-- 2) 书架在顶：只刷新书架，不应重建首页把首页弹到书架上
do
    local shared = new_env()
    local home, shelf = { _miu_closed = false }, { _miu_closed = false }
    UIManager._window_stack = { { widget = home }, { widget = shelf } }
    local self = make_self(shared, home, shelf)
    shared.services.cache_ops._refreshShelvesAfterRemove(self, { bookUrl = "u1", name = "甲" }, { { bookUrl = "u2", name = "乙" } })
    assert(shared.services.shelf.refresh_calls == 1 and shared.services.home.rebuild_calls == 0, "书架在顶时应只刷新书架")
end

-- 3) 书架对象残留但已不在窗口栈：仍以首页为准
do
    local shared = new_env()
    local home, shelf = { _miu_closed = false }, { _miu_closed = false }
    UIManager._window_stack = { { widget = home } }
    local self = make_self(shared, home, shelf)
    shared.services.cache_ops._refreshShelvesAfterRemove(self, { bookUrl = "u1", name = "甲" }, { { bookUrl = "u2", name = "乙" } })
    assert(shared.services.home.rebuild_calls == 1 and shared.services.shelf.refresh_calls == 0, "残留但不可见的书架不应拦截首页刷新")
end

-- 4) 只在书架页：刷新书架
do
    local shared = new_env()
    local shelf = { _miu_closed = false }
    UIManager._window_stack = { { widget = shelf } }
    local self = make_self(shared, nil, shelf)
    shared.services.cache_ops._refreshShelvesAfterRemove(self, { bookUrl = "u1", name = "甲" }, { { bookUrl = "u2", name = "乙" } })
    assert(shared.services.shelf.refresh_calls == 1 and shared.services.home.rebuild_calls == 0, "书架页删除应刷新书架")
end

print("home_refresh_after_remove_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "首页删除即时刷新运行态用例未通过"

case_finish
