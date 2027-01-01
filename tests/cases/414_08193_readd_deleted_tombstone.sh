#!/bin/bash
# TC-414 0.8.193 删除后短时间内重新加入同一本书必须清除墓碑/删除状态
CASE_ID="414_08193_readd_deleted_tombstone"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-414 重新加入已删除书籍清除墓碑"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(k): return C.read_text(k, plugin)

fh = read("feature/feature_home")
add = fh[fh.index("local function addSearchResultToShelf"):fh.index("api.searchAndAddBook = function")]
assert "local cache_ops = SHARED.services.cache_ops" in add, "重新上架未取 cache_ops"
assert "cache_ops.clearBookRemovedState(self, r)" in add, "重新上架成功后未清除删除墓碑/删除标记"
assert "type(cache_ops.clearBookRemovedState) == \"function\"" in add, "重新上架未兼容缺少清状态入口的环境"
assert add.index("if not ok_save then") < add.index("clearBookRemovedState(self, r)"), \
    "仅保存成功后在刷新书架前清墓碑"
assert "self.meta_cache:clearShelf()" not in add, \
    "加入书架后不得先清空本地书架缓存，避免拉取失败/离页丢失整架缓存"

p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("feature/feature_home", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/feature_home: {p.stderr}"
print("readd_tombstone_static=PASS")
PY
[ "$?" -eq 0 ] || fail "重新加入已删除书籍静态契约未通过"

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
local fetch_books = nil
package.loaded["xread.feature.home_sync"] = {
    setup = function()
        return {
            scheduleSilentOrderSync = noop, loginAsync = noop, syncProgressFromHome = noop,
            fetchShelfAsync = function(_, cb) cb(true, fetch_books) end,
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

local R = { bookUrl = "u1", name = "旧书", author = "作者" }
local B = { bookUrl = "u2", name = "另一本", author = "作者" }
local tombstones = { ["u1"] = os.time() }
local cleared, put_shelf_calls = 0, 0
local meta = { books = { B } }
function meta:getShelf() return self.books end
function meta:clearShelf() self.books = {} end
function meta:putShelf(books)
    put_shelf_calls = put_shelf_calls + 1
    local out = {}
    for _, b in ipairs(books or {}) do
        if not tombstones[tostring(b.bookUrl or b.name or "")] then out[#out + 1] = b end
    end
    self.books = out
    return #out > 0 and true or nil
end
function meta:mergeShelf(remote, local_books)
    local seen, out = {}, {}
    for _, list in ipairs({ remote or {}, local_books or {} }) do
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
shared.services.home.searchAndAddBook(self)
assert(dialog and dialog.buttons and dialog.buttons[1] and dialog.buttons[1][2], "未构造搜索弹窗")
dialog.buttons[1][2].callback()
assert(type(search_items) == "table" and #search_items == 1, "未展示搜索结果")
fetch_books = { R, B }
search_items[1].callback()
assert(cleared == 1, "加入书架成功后未调用 clearBookRemovedState 清除删除墓碑")
assert(tombstones["u1"] == nil, "重新加入后删除墓碑仍在")
assert(put_shelf_calls >= 1, "加入后未刷新本地书架")
assert(#meta.books == 2, "重新加入的已删书仍被墓碑过滤，无法回到书架")
print("readd_tombstone_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "重新加入已删除书籍运行态用例未通过"

case_finish
