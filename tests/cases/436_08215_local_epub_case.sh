#!/bin/bash
# TC-436 0.8.215 本地书架大写 .EPUB 扩展名展示/封面/删除一致性回归
# 背景：LocalIndex 按不区分大小写扫描 .epub，但 local_books 的标题去后缀、
# 随书封面查找/落盘仍是小写 %.epub$；大写 .EPUB 书会显示成带扩展名的标题、
# 配不到 UPPER.cover.png，并把封面写成 UPPER.EPUB.cover.png。
CASE_ID="436_08215_local_epub_case"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-436 本地书架大写 EPUB 扩展名一致性"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
lb = C.read_text("quick/local_books", plugin)
assert "local function stripEpubExt(path)" in lb, "缺少大小写无关的 EPUB 后缀剥离助手"
assert 'gsub("%.[eE][pP][uU][bB]$", "")' in lb, "stripEpubExt 未覆盖大小写混合扩展名"
assert "local p = stripEpubExt(epub_path) .. \".cover.png\"" in lb, "localCoverOf 未使用 stripEpubExt"
assert "local dest = stripEpubExt(epub_path) .. \".cover.png\"" in lb, "saveLocalCover 目标路径未使用 stripEpubExt"
assert "local title = stripEpubExt(f.name)" in lb, "本地书架展示标题未使用 stripEpubExt"
assert 'gsub("%.epub$", "")' not in lb, "local_books 仍残留只认小写 .epub 后缀的旧写法"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("quick/local_books", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 quick/local_books: {p.stderr}"
print("local_epub_case_static=PASS")
PY
[ "$?" -eq 0 ] || fail "本地书架大写扩展名静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path
package.loaded["xread.core.autotest"] = { enabled = function() return false end, log = function() end, logf = function() end, flush = function() end }
package.loaded["xread.core.context"] = { current = function() return nil end }
package.loaded["xread.core.err"] = {
    safe = function(_, _tag, _code, fn, ...)
        local r = { pcall(fn, ...) }
        if r[1] then return true, unpack(r, 2, #r) end
        return false, r[2]
    end,
}
local confirm_calls, captured_confirm = 0, nil
package.loaded["xread.panels.message_box"] = {
    confirm = function(opts) confirm_calls = confirm_calls + 1; captured_confirm = opts; return { fake = true } end,
    toast = function() end,
}
local shelf_mod = {}
package.loaded["xread.uikit.full_shelf_view"] = shelf_mod
package.loaded["xread.core.plog"] = { dlog = function() end, dlogw = function() end }
package.loaded["xread.uikit.repaint"] = { close = function() end }
local next_ticks = {}
package.loaded["xread.core.timer"] = {
    after = function() end, fire = function() end,
    next_tick = function(fn) next_ticks[#next_ticks + 1] = fn end,
    cancel = function() end,
    app_scope = function() return {} end,
}
local function flush_ticks()
    local pending = next_ticks; next_ticks = {}
    for _, fn in ipairs(pending) do fn() end
end
local filter_name, filter_files = nil, nil
package.loaded["xread.quick.local_index"] = {
    listExportedBooks = function() return filter_name or "", filter_files or {} end,
}
local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, what)
        if exists(p) then
            if what == "mode" then return "file" end
            return 1234
        end
        return nil
    end,
}
local shown_boxes = {}
package.loaded["ui/uimanager"] = { isWidgetShown = function(_, w) return shown_boxes[w] == true end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template = function(s, ...)
    local args = { ... }
    return (tostring(s):gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
end }

local info_calls = {}
local SHARED = {
    session = { get = function() return nil end, set = function() end },
    services = {
        feedback = { showInfo = function(_, o) info_calls[#info_calls + 1] = o end },
        settings_log = { shelfLayoutMode = function() return "4x4" end },
    },
}
local LocalBooks = require("xread.quick.local_books")
local dir = "/tmp/xread_tc435_" .. tostring({}):match("0x%x+")
os.execute("mkdir -p '" .. dir .. "'")
local BookExport = {
    exportDir = function() return dir end,
    baseName = function(_, b) return tostring(b and b.name or "") end,
}
LocalBooks.setup({ XRead = {}, Ctx = { BookExport = BookExport }, SHARED = SHARED })
local api = assert(SHARED.services.local_books, "local_books api 未注册")

local function touch(path, n)
    local f = assert(io.open(path, "wb")); f:write(string.rep("x", n or 1)); f:close()
end
local upper_epub = dir .. "/UPPER.EPUB"
local upper_cover = dir .. "/UPPER.cover.png"
touch(upper_epub, 32)
touch(upper_cover, 128)
filter_name, filter_files = dir, {
    { name = "UPPER.EPUB", path = upper_epub, size = 2048, mtime = 1 },
}
local shown_opts
local fake_view = { _miu_closed = false, updateItems = function() end }
shelf_mod.show = function(opts) shown_opts = opts; return fake_view end
local self = {
    meta_cache = { getShelf = function() return { { name = "UPPER" } } end },
    cover_cache = { anyPathFor = function() return nil end },
}
api.showLocalBooks(self)
assert(shown_opts and shown_opts.books and #shown_opts.books == 1, "本地书架未展示大写 EPUB")
local mbook = shown_opts.books[1]
assert(mbook.title == "UPPER", "大写 .EPUB 展示标题未剥离扩展名，实际=" .. tostring(mbook.title))
assert(mbook.cover_path == upper_cover, "大写 .EPUB 未命中同名 UPPER.cover.png，实际=" .. tostring(mbook.cover_path))

local src_cover = dir .. "/source.png"
touch(src_cover, 128)
local saved_cover
self.cover_cache = { anyPathFor = function() return src_cover end }
os.remove(upper_cover)
assert(api.localShelfBook(self, "UPPER") ~= nil, "去后缀后的 UPPER 未反查到书架条目")
api.saveLocalCover(self, { name = "UPPER" }, upper_epub, function(p) saved_cover = p end)
assert(saved_cover == upper_cover, "大写 .EPUB 封面落盘路径错误，实际=" .. tostring(saved_cover))
assert(not exists(dir .. "/UPPER.EPUB.cover.png"), "仍写出了 UPPER.EPUB.cover.png 双后缀封面")
assert(exists(upper_cover), "大写 .EPUB 封面未落盘到 UPPER.cover.png")

captured_confirm = nil
assert(api.confirmDeleteLocalBook({}, upper_epub) ~= nil, "大写 .EPUB 删除未弹出确认框")
captured_confirm.callback(true)
flush_ticks()
assert(not exists(upper_epub), "大写 .EPUB 确认删除后文件仍存在")
assert(not exists(upper_cover), "大写 .EPUB 确认删除后未清理 UPPER.cover.png")

os.execute("rm -rf '" .. dir .. "'")
print("local_epub_case_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "本地书架大写扩展名运行态用例未通过"

case_finish
