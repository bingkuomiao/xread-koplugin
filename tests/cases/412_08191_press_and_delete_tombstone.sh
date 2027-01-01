#!/bin/bash
# TC-412 0.8.191 三段式弹窗按压帧恢复 + 删除后旧书架快照不得回填 + 长按已删旧卡片可自愈刷新
CASE_ID="412_08191_press_and_delete_tombstone"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-412 弹窗按压反馈与删除墓碑防回填"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(k): return C.read_text(k, plugin)

uc = read("uikit/ui_common")
mc = read("cache/meta_cache")
rm = read("feature/cache/remove")
co = read("feature/cache/cache_ops")

# 1) 三段式弹窗底部按钮：按下时先同步画出黑底白字按压帧
pressed = uc[uc.index("function CardButton:setPressed"):uc.index("function CardButton:onTap")]
assert "Repaint.setDirty(host, \"ui\", rect)" in pressed, "按压态未标脏"
assert "if pressed and runtime and runtime.UIManager then" in pressed and "runtime.UIManager:forceRePaint()" in pressed, "按下时未同步绘制黑底白字按压帧"
assert "按压态只标脏不抢刷" not in uc, "旧的只标脏不刷屏注释仍在"

# 2) 删除墓碑：删除开始即登记，mergeShelf / putShelf 统一过滤，失败/重新打开时清除
assert "local SHELF_DELETED_TTL = 600" in mc, "缺少删除墓碑有效窗口"
assert "function MetaCache:markShelfDeleted(book_or_url)" in mc, "缺少 markShelfDeleted"
assert "function MetaCache:clearShelfDeleted(book_or_url)" in mc, "缺少 clearShelfDeleted"
assert "function MetaCache:filterDeletedShelf(books)" in mc, "缺少 filterDeletedShelf"
mg = mc[mc.index("function MetaCache:mergeShelf"):mc.index("function MetaCache:warm")]
assert mg.lstrip().startswith("function MetaCache:mergeShelf") and "remote_books = self:filterDeletedShelf(remote_books)" in mg, "mergeShelf 未过滤远端旧快照里的已删书"
assert "local_books = self:filterDeletedShelf(local_books)" in mg, "mergeShelf 未过滤本地旧快照里的已删书"
ps = mc[mc.index("function MetaCache:putShelf"):mc.index("function MetaCache:orderDirty")]
assert "books = self:filterDeletedShelf(books)" in ps, "putShelf 未过滤已删书，迟到快照可直接回填"
assert "self.meta_cache:markShelfDeleted(book)" in rm, "_doRemoveBook 删除开始未登记墓碑"
assert rm.index("self.meta_cache:markShelfDeleted(book)") < rm.index("self.meta_cache:removeShelfBook(book)"), "墓碑应早于本地移除登记"
assert "self.meta_cache:clearShelfDeleted(book)" in rm, "删除失败/清状态/重新上架未清除墓碑"
ob = read("session/open_book")
assert "clearBookRemovedState" in ob, "重新打开书籍未清除墓碑"

# 3) 旧界面卡片长按已删书不能静默无反应：不发重复请求，但刷新书架移除残留卡片
cf = co[co.index("function api.removeBookFlow(self, book)"):co.index("local Backend = SHARED.services.backend", co.index("function api.removeBookFlow(self, book)"))]
assert "co._refreshShelvesAfterRemove(self, book, books)" in cf, "长按已删除旧卡片未刷新书架自愈"

for key in ("uikit/ui_common", "cache/meta_cache", "feature/cache/remove", "feature/cache/cache_ops"):
    lj = "/opt/koreader/lib/koreader/luajit"
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {key}: {p.stderr}"
print("press_delete_tombstone_static=PASS")
PY
[ "$?" -eq 0 ] || fail "弹窗按压态与删除墓碑静态契约未通过"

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
package.loaded["ui/uimanager"] = { _window_stack = {}, isWidgetShown = function() return false end, close = function() end }

local confirm_calls, last_confirm_cfg = 0, nil
local MessageBox = {
    confirm = function(cfg)
        confirm_calls = confirm_calls + 1
        last_confirm_cfg = cfg
        return { _miu_closed = false }
    end,
}
package.loaded["xread.panels.message_box"] = MessageBox

local Remove = require("xread.feature.cache.remove")
local CacheOps = require("xread.feature.cache.cache_ops")

local function key(b) return tostring(b.bookUrl or b.name or "") end

local function new_env()
    local shared = { services = { cache_ops = {}, home = {}, shelf = {} }, runtime = {}, _rt = {} }
    shared.runtime.set = function(_, k, v) shared._rt[k] = v end
    shared.runtime.get = function(_, k) return shared._rt[k] end
    shared.services.home.rebuild_calls = 0
    shared.services.home.rebuildHomeNow = function() shared.services.home.rebuild_calls = shared.services.home.rebuild_calls + 1 end
    shared.services.home.refreshHomeIfOpen = function() shared.services.home.rebuild_calls = shared.services.home.rebuild_calls + 1 end
    shared.services.home.showHome = function() end
    shared.services.home.showEmptyHome = function() end
    shared.services.shelf.refresh_calls = 0
    shared.services.shelf.refreshMiuiShelfGrid = function() shared.services.shelf.refresh_calls = shared.services.shelf.refresh_calls + 1 end
    shared.services.feedback = { showInfo = function() end }
    shared.services.toolbar_ui = { refreshRemoveAction = function() end }
    shared.services.settings_log = {
        getSetting = function(_, k, d) if k == "last_book_url" then return shared._last_book_url or d end return d end,
        saveSetting = function(_, k, v) if k == "last_book_url" then shared._last_book_url = v end end,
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

local function make_meta(books)
    local tombstones = {}
    local meta = { books = books }
    local function filter(list)
        if type(list) ~= "table" then return list end
        local out, changed = {}, false
        for _, b in ipairs(list) do
            if tombstones[key(b)] then changed = true else out[#out + 1] = b end
        end
        return changed and out or list
    end
    meta.getShelf = function() return meta.books end
    meta.putShelf = function(_, list)
        list = filter(list)
        if #list == 0 then return nil end
        meta.books = list
        return true
    end
    meta.removeShelfBook = function(_, book)
        local out = {}
        for _, b in ipairs(meta.books or {}) do if key(b) ~= key(book) then out[#out + 1] = b end end
        meta.books = out
    end
    meta.markShelfDeleted = function(_, book) tombstones[key(book)] = os.time() end
    meta.clearShelfDeleted = function(_, book) tombstones[key(book)] = nil end
    meta.filterDeletedShelf = function(_, list) return filter(list) end
    meta.mergeShelf = function(_, remote, local_b)
        remote, local_b = filter(remote), filter(local_b)
        if type(remote) ~= "table" or #remote == 0 then return local_b end
        local seen, out = {}, {}
        for _, b in ipairs(remote) do if not seen[key(b)] then seen[key(b)] = true; out[#out + 1] = b end end
        return out
    end
    meta.removeChapters = function() end
    return meta, tombstones
end

local A = { bookUrl = "u1", name = "回到唐末当皇帝" }
local B = { bookUrl = "u2", name = "重生大唐之五子夺嫡" }

-- 1) 删除开始即立墓碑：在途期间迟到的旧书架快照（含已删书）不得回填本地缓存或书架
do
    confirm_calls = 0
    local shared, env = new_env()
    local home = { _miu_closed = false }
    package.loaded["ui/uimanager"]._window_stack = { { widget = home } }
    local meta, tombstones = make_meta({ A, B })
    local self = { meta_cache = meta, chapter_cache = { remove = function() end },
        cover_cache = { removeBook = function() end }, _shelf_page = 1, _home_shelf_page = 1, _home_view = home }
    env.XRead._doRemoveBook(self, A)
    assert(tombstones["u1"] ~= nil, "删除开始未立即登记墓碑")
    assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "删除开始未移除本地书架")

    -- 模拟后台 getBookshelf 在删除完成前取到旧快照 {A,B}，并通过 putShelf 直接回填
    meta:putShelf({ A, B })
    assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "迟到旧快照把已删书回填进了本地书架")
    local merged = meta:mergeShelf({ A, B }, { A, B })
    assert(#merged == 1 and merged[1].bookUrl == "u2", "mergeShelf 未过滤旧快照中的已删书")

    shared._login_cb(true)
    shared._task_cb(true, { del_ok = true, shelf = { A, B } }, nil) -- 服务端返回仍带旧书的快照
    assert(type(idle_fn) == "function", "删除成功未调度本地刷新")
    idle_fn()
    assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "删除成功后的旧 shelf 快照又把已删书恢复")
    assert(shared.services.cache_ops.isBookDeleted(self, A) == true, "删除成功后未保持已删除状态")

    -- 旧卡片仍残留时再次长按：不重复弹框、不发请求，但触发可见书架/首页刷新把旧卡片清掉
    local before_home, before_shelf, before_task = shared.services.home.rebuild_calls, shared.services.shelf.refresh_calls, shared._task_calls
    shared.services.cache_ops.removeBookFlow(self, A)
    assert(confirm_calls == 0, "已删除旧卡片长按又弹确认框")
    assert(shared._task_calls == before_task, "已删除旧卡片长按又发了删除请求")
    assert(shared.services.home.rebuild_calls > before_home or shared.services.shelf.refresh_calls > before_shelf,
        "已删除旧卡片长按静默无反应，未刷新书架/首页")
end

-- 2) 删除失败：清除墓碑并把书恢复回本地书架，之后允许重新删除
do
    confirm_calls = 0
    local shared, env = new_env()
    local home = { _miu_closed = false }
    package.loaded["ui/uimanager"]._window_stack = { { widget = home } }
    local meta, tombstones = make_meta({ A, B })
    local self = { meta_cache = meta, chapter_cache = { remove = function() end },
        cover_cache = { removeBook = function() end }, _shelf_page = 1, _home_shelf_page = 1, _home_view = home }
    env.XRead._doRemoveBook(self, A)
    shared._login_cb(true)
    shared._task_cb(false, nil, "timeout")
    assert(tombstones["u1"] == nil, "删除失败后仍保留墓碑")
    assert(#meta.books == 2 and meta.books[1].bookUrl == "u1", "删除失败后未恢复书架")
    assert(shared.services.cache_ops.isBookDeleted(self, A) == false, "删除失败后仍被判已删除")
    -- 手动清除墓碑后 mergeShelf 可再次接收该书
    assert(#meta:mergeShelf({ A, B }, { A, B }) == 2, "清除墓碑后仍无法重新合并该书")
end

-- 3) 显式重新打开已删书：清除墓碑，后续合并/上架不再被过滤
do
    local shared = new_env()
    local meta, tombstones = make_meta({ B })
    local self = { meta_cache = meta }
    meta:markShelfDeleted(A)
    shared.services.cache_ops._deleted_books["u1"] = true
    assert(#meta:mergeShelf({ A, B }, { B }) == 1, "墓碑未过滤")
    shared.services.cache_ops.clearBookRemovedState(self, A)
    assert(tombstones["u1"] == nil, "clearBookRemovedState 未清墓碑")
    assert(#meta:mergeShelf({ A, B }, { B }) == 2, "清理墓碑后仍过滤该书")
end

print("press_delete_tombstone_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "弹窗按压态与删除墓碑运行态用例未通过"

case_finish
