#!/bin/bash
# TC-406 0.8.186 审查修复第三十二轮：删除本地 EPUB 失败时保留随书封面，成功时才一并清理。
CASE_ID="406_08186_review_fixes_round32"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-406 审查修复第三十二轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
quick = C.read_text("quick/local_books", plugin)
assert "仅在 EPUB 确认删除成功后再删随书封面" in quick, "缺少删除失败保留封面的注释契约"
assert 'if removed then\n                    local cover = localCoverOf(path)' in quick, "封面删除未受 removed 成功条件保护"
assert 'local cover = localCoverOf(path); if cover then Err.safe("misc", "quick.cover.remove"' not in quick, "仍存在无条件删除封面的旧实现"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("quick/local_books", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 quick/local_books: {p.stderr}"
print("review_fixes_round32_static=PASS")
PY
[ "$?" -eq 0 ] || fail "第三十二轮审查修复静态契约未通过"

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
local captured_confirm
package.loaded["xread.panels.message_box"] = {
    confirm = function(opts) captured_confirm = opts; return { fake = true } end,
}
package.loaded["xread.uikit.full_shelf_view"] = {}
package.loaded["xread.core.plog"] = { dlog = function() end }
package.loaded["xread.uikit.repaint"] = {}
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
package.loaded["xread.quick.local_index"] = { listExportedBooks = function() return "", {} end }
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, _what)
        local f = io.open(p, "rb")
        if f then f:close(); return "file" end
        return nil
    end,
}
package.loaded["ui/uimanager"] = { isWidgetShown = function() return false end }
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
    },
}
local LocalBooks = require("xread.quick.local_books")
LocalBooks.setup({ XRead = {}, Ctx = {}, SHARED = SHARED })
local api = assert(SHARED.services.local_books, "local_books api 未注册")

local base = "/tmp/xread_tc406_" .. tostring({}):match("0x%x+")
os.execute("mkdir -p '" .. base .. "'")
local function touch(path)
    local f = assert(io.open(path, "wb")); f:write("x"); f:close()
end
local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

local fail_epub, fail_cover = base .. "/failbook.epub", base .. "/failbook.cover.png"
touch(fail_epub); touch(fail_cover)
local orig_remove = os.remove
os.remove = function(p)
    if p == fail_epub then return nil, "EACCES" end
    return orig_remove(p)
end
captured_confirm = nil
local self_fail = {}
assert(api.confirmDeleteLocalBook(self_fail, fail_epub) ~= nil, "未返回确认框")
assert(captured_confirm and type(captured_confirm.callback) == "function", "确认回调缺失")
captured_confirm.callback(true)
flush_ticks()
os.remove = orig_remove
assert(exists(fail_epub), "失败用例前提错误：EPUB 应保留")
assert(exists(fail_cover), "EPUB 删除失败时误删了随书封面")
local saw_fail = false
for _, c in ipairs(info_calls) do if type(c) == "string" and c == "删除失败" then saw_fail = true end end
assert(saw_fail, "EPUB 删除失败未提示")

local ok_epub, ok_cover = base .. "/okbook.epub", base .. "/okbook.cover.png"
touch(ok_epub); touch(ok_cover)
captured_confirm = nil
local self_ok = {}
assert(api.confirmDeleteLocalBook(self_ok, ok_epub) ~= nil, "未返回确认框")
assert(captured_confirm and type(captured_confirm.callback) == "function", "确认回调缺失")
captured_confirm.callback(true)
flush_ticks()
assert(not exists(ok_epub), "EPUB 删除成功时文件仍存在")
assert(not exists(ok_cover), "EPUB 删除成功时未清理随书封面")
os.remove(fail_epub); os.remove(fail_cover); os.remove(base)
print("review_fixes_round32_cover_guard=PASS")
LUA
[ "$?" -eq 0 ] || fail "第三十二轮本地删除封面保护运行态用例未通过"

case_finish
