#!/bin/bash
# TC-418 0.8.197 删除后重新上架须撤销在途本地缓存清理
CASE_ID="418_08197_readd_cancel_remove_cleanup"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-418 重新上架撤销删除缓存清理"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
rm = C.read_text("feature/cache/remove", plugin)
m = re.search(r'api\.clearBookRemovedState = function.*?\n    end\n', rm, re.S)
assert m, "未找到 clearBookRemovedState"
assert 'Idle.cancel("cache.remove_local#" .. k)' in m.group(0), "重新上架清除删除状态时未撤销在途本地缓存清理"
sched = rm.find('Idle.schedule("cache.remove_local#" .. key, function()')
cleanup = rm.find('self.chapter_cache:remove(book)', sched)
guard = rm.find('if api._deleted_books[key] ~= true then return end', sched, cleanup)
assert sched >= 0 and cleanup > sched and guard > sched, "删除清理回调缺少删除状态守卫或位置错误"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("feature/cache/remove", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/cache/remove: {p.stderr}"
print("readd_cancel_cleanup_static=PASS")
PY
[ "$?" -eq 0 ] || fail "重新上架撤销删除清理静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template = function(s, ...) return s end }
package.loaded["xread.core.autotest"] = { enabled = function() return false end, logf = function() end, log = function() end, flush = function() end }
package.loaded["xread.feature.cache.guard"] = function(fn, ...) local ok, a = pcall(fn, ...); if ok then return true, a end; return false, a end
package.loaded["xread.core.timer"] = { app_scope = function() return { alive = true } end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["xread.core.plog"] = { dlog = function() end, dlogw = function() end }
package.loaded["ui/widget/menu"] = {}
package.loaded["ui/trapper"] = {}
package.loaded["device"] = { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
package.loaded["xread.panels.progress_toast"] = { close = function() end, close_if = function() end, show = function() end }
package.loaded["xread.core.paths"] = { bookDir = function() return "/tmp/xread-test" end }
package.loaded["xread.core.local_util"] = {}
local idle_fns = {}
package.loaded["xread.core.idle"] = {
    schedule = function(key, fn) idle_fns[#idle_fns + 1] = { key = key, fn = fn } end,
    cancel = function(key)
        for i = #idle_fns, 1, -1 do
            if idle_fns[i].key == key then table.remove(idle_fns, i) end
        end
    end,
}

local UIManager = { _window_stack = {}, closed = 0 }
UIManager.isWidgetShown = function(_, w)
    for _, e in ipairs(UIManager._window_stack) do if e.widget == w then return true end end
    return false
end
UIManager.close = function(_, w)
    UIManager.closed = UIManager.closed + 1
    for i = #UIManager._window_stack, 1, -1 do
        if UIManager._window_stack[i].widget == w then table.remove(UIManager._window_stack, i) end
    end
end
package.loaded["ui/uimanager"] = UIManager
package.loaded["xread.panels.message_box"] = { confirm = function() return { _miu_closed = false } end }

local Remove = require("xread.feature.cache.remove")
local CacheOps = require("xread.feature.cache.cache_ops")

local shared = { services = { cache_ops = {}, home = {}, shelf = {} }, runtime = {}, _rt = {}, session = nil }
shared.runtime.set = function(_, k, v) shared._rt[k] = v end
shared.runtime.get = function(_, k) return shared._rt[k] end
shared.services.home.rebuildHomeNow = function() end
shared.services.home.refreshHomeIfOpen = function() end
shared.services.home.showHome = function() end
shared.services.home.showEmptyHome = function() end
shared.services.shelf.refreshMiuiShelfGrid = function() end
shared.services.feedback = { showInfo = function() end }
shared.services.toolbar_ui = { refreshRemoveAction = function() end }
shared.services.settings_log = {
    getSetting = function(_, _, default) return default end,
    saveSetting = function() end,
}
shared._login_cb, shared._task_cb = nil, nil
shared.services.backend = {
    currentAuthEpoch = function() return 1 end,
    isAuthEpoch = function(_, e) return e == 1 end,
    refreshConnStatus = function() end,
    ensureLoginAsync = function(_, cb) shared._login_cb = cb; return true end,
    clientTask = function(_, name, fn, cb) shared._task_cb = cb; return true end,
}
local chapter_removed, meta_removed, files_removed, cover_removed = {}, {}, {}, {}
local env = {
    XRead = {}, SHARED = shared,
    removeBookCacheFiles = function(book) files_removed[#files_removed + 1] = tostring(book.bookUrl or book.name) end,
    bookCacheStem = function() return "cache" end,
    readable_error = function(s) return tostring(s) end,
    reapSubProcess = function() end,
}
Remove.setup(env)
CacheOps.setup(env)

local A = { bookUrl = "u1", name = "第一本" }
local B = { bookUrl = "u2", name = "第二本" }
local meta = { books = { A, B } }
meta.getShelf = function() return meta.books end
meta.putShelf = function(_, list) meta.books = list end
meta.removeShelfBook = function(_, book)
    local out = {}
    for _, b in ipairs(meta.books or {}) do
        if tostring(b.bookUrl or b.name) ~= tostring(book.bookUrl or book.name) then out[#out + 1] = b end
    end
    meta.books = out
end
meta.removeChapters = function(_, book) meta_removed[#meta_removed + 1] = tostring(book.bookUrl or book.name) end
meta.mergeShelf = function(_, fresh) return fresh end
local home = { _miu_closed = false }
UIManager._window_stack = { { widget = home } }
local self = {
    meta_cache = meta,
    chapter_cache = { remove = function(_, book) chapter_removed[#chapter_removed + 1] = tostring(book.bookUrl or book.name) end },
    cover_cache = { removeBook = function(_, book) cover_removed[#cover_removed + 1] = tostring(book.bookUrl or book.name) end },
    _shelf_page = 1, _home_shelf_page = 1, _home_view = home,
}

local function finish_delete(shelf)
    shared._login_cb(true)
    shared._task_cb(true, { del_ok = true, shelf = shelf }, nil)
end

-- 删除 A 成功后，在空闲清理执行前重新上架 A：清理任务必须被撤销，且迟到回调不再删缓存。
env.XRead._doRemoveBook(self, A)
finish_delete({ B })
assert(#idle_fns == 1 and idle_fns[1].key == "cache.remove_local#u1", "删除 A 后未按书 key 排入清理任务")
local late_fn = idle_fns[1].fn
shared.services.cache_ops.clearBookRemovedState(self, A)
assert(#idle_fns == 0, "重新上架 A 后未撤销在途清理任务")
late_fn()
assert(#chapter_removed == 0 and #meta_removed == 0 and #files_removed == 0 and #cover_removed == 0,
    "重新上架后迟到清理仍删除了 A 的本地缓存")

-- 未重新上架的书仍正常执行清理，守卫不得影响正常删除路径。
env.XRead._doRemoveBook(self, B)
finish_delete({})
assert(#idle_fns == 1 and idle_fns[1].key == "cache.remove_local#u2", "删除 B 后未排入清理任务")
idle_fns[1].fn()
assert(#chapter_removed == 1 and #meta_removed == 1 and #files_removed == 1 and #cover_removed == 1,
    "正常删除路径的本地缓存清理被执行错误拦截")
print("readd_cancel_cleanup_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "重新上架撤销删除清理运行态用例未通过"

case_finish
