#!/bin/bash
# TC-415 0.8.194 搜索加入书架成功后不得先清空本地书架缓存
CASE_ID="415_08194_add_shelf_preserve_cache"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-415 搜索加入书架保留既有缓存"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(k): return C.read_text(k, plugin)

fh = read("feature/feature_home")
add = fh[fh.index("local function addSearchResultToShelf"):fh.index("api.searchAndAddBook = function")]
assert "clearBookRemovedState(self, r)" in add, "重新上架成功后未清除删除墓碑/删除标记"
assert "self.meta_cache:clearShelf()" not in add, "加入书架成功后仍先清空本地书架缓存"
assert "if ok_shelf and type(books) == \"table\" and #books > 0 then" in add, \
    "仅在拉回非空书架时合并覆盖缓存"
assert "self.meta_cache:mergeShelf(books, self.meta_cache:getShelf(nil) or {})" in add, \
    "拉回书架需与现有本地缓存合并"

p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("feature/feature_home", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/feature_home: {p.stderr}"
print("add_shelf_preserve_static=PASS")
PY
[ "$?" -eq 0 ] || fail "保留本地书架缓存静态契约未通过"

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
local shown = {}
package.loaded["ui/uimanager"] = {
    isWidgetShown = function() return false end,
    show = function(_, w) shown[#shown + 1] = w end,
    close = noop, nextTick = function(_, fn) fn() end,
}
package.loaded["xread.uikit.layout"] = {}
package.loaded["xread.home.home_view"] = { is_shown = function() return true end }
package.loaded["xread.home.hero_info"] = { build = function() return {} end }
package.loaded["xread.uikit.repaint"] = { close = noop, debounce = noop, cancel = noop, setDirty = noop, commit = noop }
package.loaded["xread.panels.progress_toast"] = {
    show = noop, close_if = noop, update = noop,
    aborted_for = function() return false end, owned_by = function() return false end,
}
package.loaded["xread.core.activity_status"] = { set = noop, clear = noop }
local app_scope, home_scope = {}, {}
package.loaded["xread.core.timer"] = {
    app_scope = function() return app_scope end,
    home_scope = function() return home_scope end,
    next_tick = function(fn) fn() end,
    fire = function(_, _, fn) fn() end,
}
package.loaded["xread.reader.reader_night"] = {}
package.loaded["xread.core.subproc"] = {}
package.loaded["xread.core.poll"] = { every = function() return {} end }
package.loaded["xread.core.json"] = { encode = function() return "{}" end, decode = function() return {} end }
local pending_fetch
package.loaded["xread.feature.home_sync"] = {
    setup = function()
        return {
            scheduleSilentOrderSync = noop, loginAsync = noop, syncProgressFromHome = noop,
            fetchShelfAsync = function(_, cb) pending_fetch = cb end,
        }
    end,
}
package.loaded["xread.home.home_screen"] = { setup = noop }
package.loaded["xread.home.home_ticker"] = { setup = noop }
package.loaded["xread.book.bookshelf_view"] = { setup = noop }

local dialog
package.loaded["ui/widget/inputdialog"] = {
    new = function(_, cfg)
        dialog = {
            buttons = cfg.buttons,
            getInputValue = function() return "唐" end,
            onShowKeyboard = noop,
        }
        return dialog
    end,
}

local R = { bookUrl = "u1", name = "新书", author = "作者" }
local B = { bookUrl = "u2", name = "旧书", author = "作者" }
local tombstones = { ["u1"] = os.time() }
local cleared, clear_shelf_calls = 0, 0
local meta = { books = { B } }
function meta:getShelf() return self.books end
function meta:clearShelf() clear_shelf_calls = clear_shelf_calls + 1; self.books = {} end
function meta:putShelf(books)
    local out = {}
    for _, b in ipairs(books or {}) do
        if not tombstones[tostring(b.bookUrl or b.name or "")] then out[#out + 1] = b end
    end
    self.books = out
    return #out > 0 and true or nil
end
function meta:mergeShelf(remote, local_books)
    remote = remote or {}
    if #remote == 0 then return local_books or {} end
    local seen, out = {}, {}
    for _, list in ipairs({ remote, local_books or {} }) do
        for _, b in ipairs(list) do
            local k = tostring(b.bookUrl or b.name or "")
            if k ~= "" and not seen[k] and not tombstones[k] then
                seen[k] = true; out[#out + 1] = b
            end
        end
    end
    return out
end

local search_items
local shared = {
    services = {
        home = {},
        backend = {
            currentAuthEpoch = function() return 1 end,
            isAuthEpoch = function(_, e) return e == 1 end,
            withBackend = function(_, fn) fn() end,
            ensureLoginAsync = function(_, cb) cb(true) end,
            clientTask = function(_, tag, fn, cb)
                if tag == "home.search" then
                    cb(true, { items = { R } }, nil)
                elseif tag == "home.add" then
                    cb(true, {}, nil)
                end
                return { cancel = noop }
            end,
        },
        feedback = { showInfo = noop },
        menu_entries = {
            showMoreListPanel = function(_, _, items) search_items = items end,
        },
        cover = {}, reader_close = {}, toolbar_ui = {},
        cache_ops = {
            clearBookRemovedState = function(_, book)
                local k = tostring(book.bookUrl or book.name or "")
                tombstones[k] = nil
                cleared = cleared + 1
            end,
        },
    },
    hooks = { register = function() end },
    session = { get = function() return nil end, set = noop },
    runtime = {},
}
local FeatureHome = require("xread.feature.feature_home")
local env = { XRead = {}, SHARED = shared, LocalUtil = {} }
FeatureHome.setup(env)
local self = { meta_cache = meta, _home_view = nil }

local function click_add()
    shared.services.home.searchAndAddBook(self)
    dialog.buttons[1][2].callback()
    assert(type(search_items) == "table" and #search_items == 1, "未展示搜索结果")
    search_items[1].callback()
end

click_add()
assert(cleared == 1, "加入成功后未清墓碑")
assert(clear_shelf_calls == 0, "加入成功后不得调用 clearShelf 清空整架缓存")
assert(type(pending_fetch) == "function", "加入成功后未发起书架拉取")
assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "拉取完成前既有本地书架缓存已被清空")
pending_fetch(false, "连接超时")
assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "书架拉取失败后既有本地缓存丢失")

search_items = nil; pending_fetch = nil
click_add()
assert(type(pending_fetch) == "function", "第二次加入未发起书架拉取")
pending_fetch(true, {})
assert(#meta.books == 1 and meta.books[1].bookUrl == "u2", "书架拉取返回空列表时既有本地缓存丢失")
print("add_shelf_preserve_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "保留本地书架缓存运行态用例未通过"

case_finish
