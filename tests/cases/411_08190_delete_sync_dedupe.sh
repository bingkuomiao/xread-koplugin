#!/bin/bash
# TC-411 0.8.190 删除书籍全入口同步 + 去重 + 正文删除按钮禁用
CASE_ID="411_08190_delete_sync_dedupe"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-411 删除书籍同步与防重复删除"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(k): return C.read_text(k, plugin)

rm = read("feature/cache/remove")
co = read("feature/cache/cache_ops")
qp = read("reader/quick_panel")
tb = read("uikit/reader_toolbar")
tbc = read("uikit/reader_toolbar_content")
tbui = read("reader/reader_toolbar_ui")
close = read("quick/close")
shelf_ui = read("host/shelf_ui")
open_book = read("session/open_book")

# 1) 统一删除入口 + 按书 in-flight / 已删除标记防重复弹框与重复 cache.remove
for token in ("api._remove_inflight = api._remove_inflight or {}",
              "api._deleted_books = api._deleted_books or {}",
              "api.isBookRemoving = function(self, book)",
              "api.isBookDeleted = function(self, book)",
              "api.clearBookRemovedState = function(self, book)",
              "if key == \"\" or api._remove_inflight[key] then return end",
              "api._remove_inflight[key] = true",
              "api._deleted_books[key] = true",
              "remove_dedupe"):
    assert token in rm, "remove.lua 缺少防重复删除关键逻辑: " + token
assert "if api.isBookDeleted(self, book)" in rm and "if api.isBookRemoving(self, book)" in rm, "删除入口未拦截已删/删除中的同一本书"
assert "if api.isBookDeleted(self, book) then" in rm, "_doRemoveBook 未拦截已删除书籍"
cf = co[co.index("function api.removeBookFlow(self, book)"):co.index("local Backend = SHARED.services.backend", co.index("function api.removeBookFlow(self, book)"))]
assert "co.isBookDeleted(self, book)" in cf and "co.isBookRemoving(self, book)" in cf, "removeBookFlow 未在弹确认框前拦截重复删除"
assert cf.index("co.isBookDeleted") < cf.index("_confirmRemoveBook(self, book)"), "removeBookFlow 防重检查应在弹确认框之前"
assert "clearBookRemovedState" in open_book, "重新打开同书未清理删除标记"

# 2) 删除成功后同步刷新：正文打开时不弹新窗口盖住 Reader；空书架/空首页走空态；书架/首页均及时更新
assert "if self._opening_book or open_path then" in rm, "正文打开时删除仍可能关闭书架/弹出首页盖到 Reader"
assert "showEmptyHome" in rm, "删除最后一本后未刷新为空首页"
assert "wasShelfEmptiedByRemove" in close and "return api.closeBookToHome(self, true)" in close, "删除最后一本后返回书架未转空首页"
assert "empty_shelf" in close and "showEmptyHome" in close, "返回首页未处理删除后空书架"
assert "refreshHomeInPlace(self, home, self._home_shelf_page or 1)" in shelf_ui, "书架返回首页未刷新旧快照"
assert "refreshMiuiShelfGrid(self, books, self._shelf_page or 1)" in rm, "书架在顶删除后未原位刷新书架"

# 3) 正文删除按钮：删除中/已删除时 enabled=false 置灰不可点，状态变化后刷新/重建工具栏动作
assert "isBookDeleted" in qp and "isBookRemoving" in qp and "enabled = not remove_disabled" in qp, "工具栏删除按钮未按删除状态置为不可用"
assert "local opts = buildMiuiToolbarOptions(self, book, chapters, index, font_size)" in tbui, "工具栏每次呼出应按最新删除状态重建动作"
assert "entry.enabled ~= false" in tbc, "工具栏动作渲染未支持 enabled=false 置灰/禁用"
assert "ui_api.refreshRemoveAction = function(self, book)" in tbui, "缺少删除状态变化后的工具栏刷新入口"
assert "ui.refreshRemoveAction(self, book)" in rm, "删除开始/成功/失败恢复未通知工具栏刷新删除按钮"
assert "ui_api.showMiuiToolbar(self)" in tbui[tbui.index("ui_api.refreshRemoveAction = function"):], "refreshRemoveAction 未重开工具栏以应用删除按钮禁用态"

for key in ("feature/cache/remove", "feature/cache/cache_ops", "reader/quick_panel", "uikit/reader_toolbar",
            "reader/reader_toolbar_ui", "quick/close", "host/shelf_ui", "session/open_book"):
    lj = "/opt/koreader/lib/koreader/luajit"
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {key}: {p.stderr}"
print("delete_sync_dedupe_static=PASS")
PY
[ "$?" -eq 0 ] || fail "删除书籍流程静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template = function(s, ...) return s end }
package.loaded["xread.core.autotest"] = { enabled = function() return false end, logf = function() end, log = function() end, flush = function() end }
package.loaded["xread.feature.cache.guard"] = function(fn, ...) local ok, a = pcall(fn, ...); if ok then return true, a end; return false, a end
package.loaded["xread.core.timer"] = { app_scope = function() return {} end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["xread.core.plog"] = { dlog = function() end, dlogw = function() end }
package.loaded["ui/widget/menu"] = {}
package.loaded["ui/trapper"] = {}
package.loaded["device"] = { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
package.loaded["xread.panels.progress_toast"] = { close = function() end, close_if = function() end, show = function() end }
package.loaded["xread.core.paths"] = { bookDir = function() return "/tmp/xread-test" end }
package.loaded["xread.core.local_util"] = {}
local idle_fn
package.loaded["xread.core.idle"] = { schedule = function(_, fn) idle_fn = fn end }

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

local confirm_calls, last_confirm_cfg = 0, nil
local MessageBox = {
    confirm = function(cfg)
        confirm_calls = confirm_calls + 1
        last_confirm_cfg = cfg
        local box = { _miu_closed = false, _confirm_cfg = cfg }
        UIManager._window_stack[#UIManager._window_stack + 1] = { widget = box }
        return box
    end,
}
package.loaded["xread.panels.message_box"] = MessageBox

local Remove = require("xread.feature.cache.remove")
local CacheOps = require("xread.feature.cache.cache_ops")

local function new_env(opts)
    opts = opts or {}
    local shared = { services = { cache_ops = {}, home = {}, shelf = {} }, runtime = {}, _rt = {}, session = opts.session }
    shared.runtime.set = function(_, k, v) shared._rt[k] = v end
    shared.runtime.get = function(_, k) return shared._rt[k] end
    shared.services.home.rebuild_calls = 0
    shared.services.home.rebuildHomeNow = function() shared.services.home.rebuild_calls = shared.services.home.rebuild_calls + 1 end
    shared.services.home.refreshHomeIfOpen = function() shared.services.home.rebuild_calls = shared.services.home.rebuild_calls + 1 end
    shared.services.home.showHome = function() shared.services.home.show_home_calls = (shared.services.home.show_home_calls or 0) + 1 end
    shared.services.home.showEmptyHome = function() shared.services.home.empty_home_calls = (shared.services.home.empty_home_calls or 0) + 1 end
    shared.services.shelf.refresh_calls = 0
    shared.services.shelf.refreshMiuiShelfGrid = function() shared.services.shelf.refresh_calls = shared.services.shelf.refresh_calls + 1 end
    shared.services.feedback = { showInfo = function() end }
    shared.services.toolbar_ui = { refresh_remove_calls = 0, refreshRemoveAction = function() shared.services.toolbar_ui.refresh_remove_calls = shared.services.toolbar_ui.refresh_remove_calls + 1 end }
    shared._saved_last = nil
    shared.services.settings_log = {
        getSetting = function(_, key, default) if key == "last_book_url" then return shared._last_book_url or default end return default end,
        saveSetting = function(_, key, value) if key == "last_book_url" then shared._last_book_url = value; shared._saved_last = value end end,
    }
    shared._login_cb, shared._task_cb, shared._task_calls = nil, nil, 0
    shared.services.backend = {
        currentAuthEpoch = function() return 1 end,
        isAuthEpoch = function(_, e) return e == 1 end,
        refreshConnStatus = function() end,
        ensureLoginAsync = function(_, cb) shared._login_cb = cb; return true end,
        clientTask = function(_, name, fn, cb) shared._task_calls = shared._task_calls + 1; shared._task_name = name; shared._task_cb = cb; return true end,
    }
    local env = { XRead = {}, SHARED = shared, removeBookCacheFiles = function() end,
        bookCacheStem = function() return "cache" end, readable_error = function(s) return tostring(s) end,
        reapSubProcess = function() end }
    Remove.setup(env)
    CacheOps.setup(env)
    return shared, env
end

local function make_self(shared, books, opts)
    opts = opts or {}
    local meta = { books = books }
    meta.getShelf = function() return meta.books end
    meta.putShelf = function(_, list) meta.books = list end
    meta.removeShelfBook = function(_, book)
        local out = {}
        for _, b in ipairs(meta.books or {}) do
            if tostring(b.bookUrl or b.name) ~= tostring(book.bookUrl or book.name) then out[#out + 1] = b end
        end
        meta.books = out
    end
    meta.removeChapters = function() end
    meta.mergeShelf = function(_, fresh) return fresh end
    local self = {
        meta_cache = meta,
        chapter_cache = { remove = function() end },
        cover_cache = { removeBook = function() end },
        _shelf_page = 1, _home_shelf_page = 1,
        _home_view = opts.home, _shelf_view = opts.shelf,
    }
    if opts.reading then self._opening_book = true end
    return self, meta
end

local A = { bookUrl = "u1", name = "十二生肖" }
local B = { bookUrl = "u2", name = "另一本" }

-- 1) 正常删除：确认框一次、请求一次；删除中/已删后重复触发不再弹框/不再请求；成功后清 last_book_url 并通知工具栏
do
    local shared, env = new_env()
    local home = { _miu_closed = false }
    UIManager._window_stack = { { widget = home } }
    local self, meta = make_self(shared, { A, B }, { home = home })
    shared._last_book_url = "u1"
    self._last_open_book_url = "u1"
    shared.services.cache_ops.removeBookFlow(self, A)
    assert(confirm_calls == 1, "首次删除未弹确认框")
    UIManager._window_stack = {}
    last_confirm_cfg.callback(true)
    assert(shared._task_calls == 0, "未登录成功前不应发 cache.remove")
    assert(shared.services.cache_ops.isBookRemoving(self, A) == true, "删除中未设置 in-flight 标记")
    shared._login_cb(true)
    assert(shared._task_calls == 1 and shared._task_name == "cache.remove", "登录成功后应只发一次 cache.remove")

    -- 删除中重复点击/重复确认：仍然只弹一次、只发一次
    shared.services.cache_ops.removeBookFlow(self, A)
    env.XRead._doRemoveBook(self, A)
    shared.services.cache_ops._confirmRemoveBook(self, A)
    assert(confirm_calls == 1, "删除中重复触发又弹了确认框")
    assert(shared._task_calls == 1, "删除中重复触发又发了 cache.remove")

    local before_tb = shared.services.toolbar_ui.refresh_remove_calls
    shared._task_cb(true, { del_ok = true, shelf = { B } }, nil)
    assert(shared.services.cache_ops.isBookRemoving(self, A) == nil or shared.services.cache_ops.isBookRemoving(self, A) == false, "删除成功未释放 in-flight")
    assert(shared.services.cache_ops.isBookDeleted(self, A) == true, "删除成功未设置已删除标记")
    assert(shared._saved_last == "", "删除成功后未清理 last_book_url，返回首页会反复判过期")
    assert(shared.services.toolbar_ui.refresh_remove_calls > before_tb, "删除成功未通知正文工具栏刷新删除按钮")
    assert(type(idle_fn) == "function", "删除成功未调度本地缓存清理/刷新")

    -- 成功后再次触发删除：不再弹框、不再请求
    shared.services.cache_ops.removeBookFlow(self, A)
    shared.services.cache_ops._confirmRemoveBook(self, A)
    env.XRead._doRemoveBook(self, A)
    assert(confirm_calls == 1, "已删除书籍再次触发仍弹确认框")
    assert(shared._task_calls == 1, "已删除书籍再次触发仍发 cache.remove")

    -- 本地缓存清理/刷新执行：删除项不在书架，首页/书架数据一致
    idle_fn()
    assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "删除后本地书架仍包含已删书")
    assert(shared.services.home.rebuild_calls >= 1,
        "首页可见时删除未刷新首页 hero/书架 rebuild=" .. tostring(shared.services.home.rebuild_calls)
        .. " shelf=" .. tostring(shared.services.shelf.refresh_calls)
        .. " empty=" .. tostring(shared.services.home.empty_home_calls))

    -- 书重新出现在书架（重新上架/换号恢复）时删除标记自动清除，之后可再次删除
    meta.books = { A, B }
    assert(shared.services.cache_ops.isBookDeleted(self, A) == false, "书重新上架后仍被标记已删除")
    assert(shared.services.cache_ops._deleted_books["u1"] == nil, "书重新上架后未清删除标记")
end

-- 2) 删除失败：恢复本地书架、释放 in-flight、通知工具栏恢复按钮，并允许再次删除
do
    confirm_calls = 0
    local shared, env = new_env()
    local home = { _miu_closed = false }
    UIManager._window_stack = { { widget = home } }
    local self, meta = make_self(shared, { A, B }, { home = home })
    local before_tb = shared.services.toolbar_ui.refresh_remove_calls
    env.XRead._doRemoveBook(self, A)
    shared._login_cb(true)
    assert(shared._task_calls == 1, "失败用例首次请求数不对")
    shared._task_cb(false, nil, "timeout")
    assert(shared.services.cache_ops.isBookRemoving(self, A) ~= true, "删除失败未释放 in-flight")
    assert(shared.services.cache_ops.isBookDeleted(self, A) == false, "删除失败不应留下已删除标记")
    assert(#meta.books == 2 and meta.books[1].bookUrl == "u1", "删除失败未恢复本地书架")
    assert(shared.services.toolbar_ui.refresh_remove_calls > before_tb, "删除失败未恢复工具栏删除按钮")
    shared.services.cache_ops.removeBookFlow(self, A)
    assert(confirm_calls == 1, "删除失败后再次删除被错误拦截")
    UIManager._window_stack = {}
    last_confirm_cfg.callback(true)
    shared._login_cb(true)
    assert(shared._task_calls == 2, "删除失败后再次删除未重新发送请求")
end

-- 3) 正文仍打开时删除：不关闭书架/不弹出新首页盖住 Reader，仅更新缓存与标记，等关闭正文返回时刷新
do
    local shared, env = new_env()
    local home, shelf = { _miu_closed = false }, { _miu_closed = false }
    UIManager._window_stack = { { widget = home }, { widget = shelf }, { widget = { reader = true } } }
    local self = make_self(shared, { A, B }, { home = home, shelf = shelf, reading = true })
    env.XRead._doRemoveBook(self, A)
    shared._login_cb(true)
    shared._task_cb(true, { del_ok = true, shelf = { B } }, nil)
    idle_fn()
    assert(shared.services.shelf.refresh_calls == 0, "正文打开时删除不应刷新被压住的书架")
    assert(shared.services.home.rebuild_calls == 0, "正文打开时删除不应重建被压住的首页")
    assert((shared.services.home.empty_home_calls or 0) == 0, "正文打开时删除不应弹出空首页")

    -- 即使 self 不是打开书的实例，只要 session 仍有 open_path 也不能弹窗
    local shared2, env2 = new_env({ session = { get = function(_, k) if k == "open_path" then return "/book/path" end end } })
    local home2 = { _miu_closed = false }
    UIManager._window_stack = { { widget = home2 } }
    local self2 = make_self(shared2, { A, B }, { home = home2 })
    env2.XRead._doRemoveBook(self2, A)
    shared2._login_cb(true)
    shared2._task_cb(true, { del_ok = true, shelf = {} }, nil)
    idle_fn()
    assert(shared2.services.home.rebuild_calls == 0 and (shared2.services.home.empty_home_calls or 0) == 0, "session.open_path 存在时删除仍弹出首页")
end

-- 4) 删除最后一本：首页在顶/书架在顶都切到空首页；书架在顶时先关闭旧书架
do
    local shared, env = new_env()
    local home = { _miu_closed = false }
    UIManager._window_stack = { { widget = home } }
    local self = make_self(shared, { B }, { home = home })
    shared.services.cache_ops._refreshShelvesAfterRemove(self, A, {})
    assert((shared.services.home.empty_home_calls or 0) == 1, "首页可见删除最后一本未刷新为空首页")
    assert(shared.services.home.rebuild_calls == 0, "空书架不应走非空首页重建")

    local shared2, env2 = new_env()
    local home2, shelf2 = { _miu_closed = false }, { _miu_closed = false }
    UIManager._window_stack = { { widget = home2 }, { widget = shelf2 } }
    UIManager.closed = 0
    local self2 = make_self(shared2, { B }, { home = home2, shelf = shelf2 })
    shared2.services.cache_ops._refreshShelvesAfterRemove(self2, A, {})
    assert(UIManager.closed == 1, "书架在顶删除最后一本未关闭旧书架")
    assert((shared2.services.home.empty_home_calls or 0) == 1, "书架删除最后一本未切到空首页")
end

print("delete_sync_dedupe_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "删除书籍流程运行态用例未通过"

case_finish
