#!/bin/bash
# TC-419 0.8.198 连续开关多本书时空闲裁剪任务按书隔离
CASE_ID="419_08198_close_multi_trim_key"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-419 关书/漫画裁剪 Idle key 按书隔离"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
close = C.read_text("quick/close", plugin)
assert 'local trim_key = tostring(trim_book.bookUrl or trim_book.name or "")' in close, "关书清理未按书名/URL 构造隔离 key"
assert 'Idle.schedule("cache.close_trim#" .. trim_key, function()' in close, "关书清理仍使用固定 Idle key"
comic = C.read_text("feature/cache/comic_open", plugin)
m = comic.find('function api.scheduleTrim')
assert m >= 0, "未找到 scheduleTrim"
seg = comic[m:m + 700]
assert 'local trim_key = tostring(book.bookUrl or book.name or "")' in seg, "漫画裁剪未按书名/URL 构造隔离 key"
assert 'Idle.schedule("cache.comic.trim#" .. trim_key, function()' in seg, "漫画裁剪仍使用固定 Idle key"
for mod in ("quick/close", "feature/cache/comic_open"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % C.resolve_path(mod, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {mod}: {p.stderr}"
print("multi_trim_key_static=PASS")
PY
[ "$?" -eq 0 ] || fail "关书/漫画裁剪空闲 key 静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local function stub(name, t) package.loaded[name] = t end
stub("logger", { warn = function() end, info = function() end, err = function() end, dbg = function() end })
stub("gettext", function(s) return s end)
stub("ffi/util", { template = function(s) return s end })
stub("device", { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } })
stub("ui/uimanager", {})
stub("xread.core.autotest", { enabled = function() return false end, log = function() end })
stub("xread.reader.comic_plate", { close = function() end })
stub("xread.panels.message_box", { toast = function() end, confirm = function() return { _miu_closed = false } end })
stub("xread.core.err", { safe = function(_, _, _, _, fn) return fn() end })
stub("xread.uikit.repaint", { close = function() end, commit = function() end })
stub("xread.core.plog", { dlog = function() end, dlogw = function() end })
stub("xread.core.context", {
    current = function(self) return { document = self.document } end,
    clear_ui = function() end,
})
stub("xread.core.util", { resolveReadableIndex = function() return nil end })
stub("xread.quick.common", { guard = function(fn, ...) local ok, a = pcall(fn, ...); if ok then return true, a end; return false, a end })
stub("xread.quick.turn", { DEDUPE_SEC = 5, begin = function() end, finish = function() end })
stub("xread.quick.tail_plan", { endOfBookTailPlan = function() end })
stub("xread.core.timer", { app_scope = function() return { alive = true } end, cancel = function() end, next_tick = function() end })
stub("xread.core.bg_state", { stop = function() end, job = nil })
stub("document/doccache", { clear = function() end })
local idle_map = {}
stub("xread.core.idle", {
    schedule = function(key, fn) idle_map[key] = fn end,
    cancel = function(key) idle_map[key] = nil end,
})

local Close = require("xread.quick.close")
local sessions = {}
local session = {
    get = function(_, k) return sessions[k] end,
    set = function(_, k, v) sessions[k] = v end,
    clear = function() sessions = {} end,
}
local tasks = { get = function() return nil end, set = function() end }
local runtime = {}
runtime.get = function(_, k) return runtime[k] end
runtime.set = function(_, k, v) runtime[k] = v end
local trimmed, touched, comic_sched, gc_count = {}, {}, {}, 0
local services = {
    feedback = { showInfo = function() end },
    reader_footer = { _restoreReaderFooter = function() end },
    book_settings = { uploadProgressOnExit = function() end },
    settings_log = { getSetting = function(_, _, d) return d end },
    comic_open = { scheduleTrim = function(_, b, idx, force)
        comic_sched[#comic_sched + 1] = tostring(b.bookUrl) .. ":" .. tostring(idx) .. ":" .. tostring(force)
    end },
    toolbar_ui = { refreshRemoveAction = function() end },
}
local shared = {
    services = services,
    session = session,
    tasks = tasks,
    runtime = runtime,
    hooks = { has = function() return false end, call = function() end },
}
local cc = {
    touch = function(_, b) touched[#touched + 1] = tostring(b.bookUrl) end,
    trimBook = function(_, b, idx) trimmed[#trimmed + 1] = tostring(b.bookUrl) .. ":" .. tostring(idx) end,
    gcSoon = function() gc_count = gc_count + 1 end,
}
local cov = { trim = function() end }
local XRead = {}
Close.setup({
    XRead = XRead,
    SHARED = shared,
    pageChapterIndex = function() return 0 end,
    bookCacheStem = function(b) return tostring(b.bookUrl or b.name) end,
    fileSize = function() return 0 end,
    disableEndPopup = function() end,
    restoreEndPopup = function() end,
    hotReload = function() end,
    LocalUtil = {},
    Ctx = { ReadingStats = { record = function() end } },
})
services.reader_close._commitReadProgress = function() end
services.reader_close.releaseReadingState = function() return true end

local A = { bookUrl = "uA", name = "第一本" }
local B = { bookUrl = "uB", name = "第二本" }
local self = { chapter_cache = cc, cover_cache = cov, document = { file = "/tmp/a.txt" } }
local function close_book(book, path, idx)
    self.document = { file = path }
    sessions = { txt_path = path, txt_size = 0, book = book, index = idx, chapters = {}, is_comic = true }
    XRead.onCloseDocument(self)
end

close_book(A, "/tmp/a.txt", 3)
assert(idle_map["cache.close_trim#uA"], "关闭 A 后未按书 key 排入清理任务")
close_book(B, "/tmp/b.txt", 7)
assert(idle_map["cache.close_trim#uA"] and idle_map["cache.close_trim#uB"], "连续关闭 A/B 后两本书的清理任务未同时保留")
idle_map["cache.close_trim#uA"]()
idle_map["cache.close_trim#uB"]()
assert(#trimmed == 2 and trimmed[1] == "uA:3" and trimmed[2] == "uB:7", "两本书的章节裁剪未全部执行")
assert(#touched == 2 and gc_count == 2, "两本书的 touch/全局 GC 收口不完整")
assert(#comic_sched == 2 and comic_sched[1]:match("^uA:3:true$") and comic_sched[2]:match("^uB:7:true$"),
    "两本书的关书漫画裁剪未全部排队")
print("close_multi_trim_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "关书多书空闲裁剪运行态用例未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local function stub(name, t) package.loaded[name] = t end
stub("logger", { warn = function() end, info = function() end, err = function() end, dbg = function() end })
stub("gettext", function(s) return s end)
stub("ffi/util", { template = function(s) return s end, gettime = function() return 0, 0 end })
stub("libs/libkoreader-lfs", { attributes = function() return nil end })
stub("xread.core.plog", { dlog = function() end, dlogw = function() end })
stub("xread.core.timer", { app_scope = function() return { alive = true } end, cancel = function() end, fire = function() return "k" end })
stub("xread.core.poll", { every = function() end })
stub("xread.panels.message_box", { toast = function() end })
stub("xread.reader.comic_layout", {})
stub("xread.cache.comic_cache", {})
stub("xread.data.comic_read_index", {})
stub("xread.reader.comic_plate", {})
stub("xread.core.local_util", {})
stub("xread.core.paths", { bookDir = function() return "/tmp/xread-test" end })
stub("xread.reader.reader_footer", {})
stub("xread.feature.cache.pack", { comicPathOf = function() end, markComicBook = function() end, packRange = function() end })
stub("xread.feature.cache.guard", function(fn, ...) local ok, a = pcall(fn, ...); if ok then return true, a end; return false, a end)
stub("xread.feature.cache.comic_open_prefetch", { setup = function() return { install = function() end, trimQueue = function() end } end })
local idle_map = {}
stub("xread.core.idle", {
    schedule = function(key, fn) idle_map[key] = fn end,
    cancel = function(key) idle_map[key] = nil end,
})

local M = require("xread.feature.cache.comic_open")
local shared = { services = {}, session = { get = function() return nil end }, tasks = { get = function() return nil end } }
M.setup({ XRead = {}, SHARED = shared, bookCacheStem = function(b) return tostring(b.bookUrl or b.name) end,
    fileSize = function() return 0 end, readable_error_parts = function() return {} end })
local api = shared.services.comic_open
local calls = {}
api.trimCache = function(_, book, around, force)
    calls[#calls + 1] = tostring(book.bookUrl) .. ":" .. tostring(around) .. ":" .. tostring(force)
end
local A = { bookUrl = "uA", name = "第一本" }
local B = { bookUrl = "uB", name = "第二本" }
api.scheduleTrim({}, A, 1, true)
api.scheduleTrim({}, B, 2, true)
assert(idle_map["cache.comic.trim#uA"] and idle_map["cache.comic.trim#uB"], "连续两本书的漫画裁剪任务未按书隔离")
idle_map["cache.comic.trim#uA"]()
idle_map["cache.comic.trim#uB"]()
assert(#calls == 2 and calls[1] == "uA:1:true" and calls[2] == "uB:2:true", "两本书的漫画裁剪未全部执行")
api.scheduleTrim({}, A, 3, true)
api.scheduleTrim({}, A, 4, false)
assert(idle_map["cache.comic.trim#uA"] ~= nil and idle_map["cache.comic.trim#uB"] ~= nil, "同书重排覆盖了其他书任务")
idle_map["cache.comic.trim#uA"]()
assert(calls[#calls] == "uA:4:false", "同一本书重排应保留最新裁剪参数")
print("comic_multi_trim_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "漫画多书空闲裁剪运行态用例未通过"

case_finish
