#!/bin/bash
# TC-413 0.8.192 本地阅读·本地书架删除/打开/刷新链路排查回归
# 背景：远端书架 v0.8.189-0.8.191 修复了删除墓碑、重复删除、首页刷新和按压反馈；
# 本地书架走独立文件系统链路，本次补齐排查确认并修复两处缺口：
#   1) 文件已不存在时旧卡片长按不再弹确认后报失败，直接重扫本地书架自愈；
#   2) 确认回调内同步刷新/提示会被 sticky 确认框吞掉，改为下一拍刷新与提示。
CASE_ID="413_08192_local_shelf_parity"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-413 本地书架删除/打开/刷新一致性"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
lb = C.read_text("quick/local_books", plugin)
# 打开链路：每次进本地书架都按文件系统重扫；已有视图原地更新；打开后等阅读器上屏再关本地书架并回首页。
assert "local _dir, files = LocalIndex.listExportedBooks()" in lb, "本地书架未按文件系统重扫"
assert "view:updateBooks(miui_books)" in lb, "已有本地书架视图未原地更新"
assert "closeView(true)" in lb, "本地书打开后未关闭本地书架"
assert 'SHARED.services.reader_close.closeBookToHome(self)' in lb, "本地书关闭未回首页"
# 删除链路：缺失文件自愈 + 下一拍刷新/提示，避免 sticky 确认框吞掉 showInfo。
assert 'if lfs.attributes(path, "mode") ~= "file" then' in lb, "缺失文件未先自愈刷新"
assert 'Plog.dlog("delete_local", "absent refresh %s", path)' in lb, "缺失文件自愈日志缺失"
assert "local still_exists = lfs.attributes(path, \"mode\") == \"file\"" in lb, "删除前未记录文件是否仍在"
assert "Timer.next_tick(function()" in lb, "删除后刷新未延后到下一拍"
assert "if not removed and still_exists then" in lb, "删除失败提示未跳过已不存在文件"
assert "SHARED.services.feedback.showInfo(self, _(\"删除失败\"))" in lb, "删除失败提示缺失"
# 保持原有防误删封面契约。
assert 'if removed then\n                    local cover = localCoverOf(path)' in lb, "封面删除未受 removed 成功条件保护"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("quick/local_books", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 quick/local_books: {p.stderr}"
print("local_shelf_parity_static=PASS")
PY
[ "$?" -eq 0 ] || fail "本地书架一致性静态契约未通过"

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
local confirm_calls = 0
local captured_confirm
package.loaded["xread.panels.message_box"] = {
    confirm = function(opts) confirm_calls = confirm_calls + 1; captured_confirm = opts; return { fake = true } end,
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
    },
}
local LocalBooks = require("xread.quick.local_books")
LocalBooks.setup({ XRead = {}, Ctx = {}, SHARED = SHARED })
local api = assert(SHARED.services.local_books, "local_books api 未注册")
local refresh_calls = 0
api.showLocalBooks = function() refresh_calls = refresh_calls + 1 end

local base = "/tmp/xread_tc413_" .. tostring({}):match("0x%x+")
os.execute("mkdir -p '" .. base .. "'")
local function touch(path)
    local f = assert(io.open(path, "wb")); f:write("x"); f:close()
end
local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end
local function failure_notices()
    local n = 0
    for _, c in ipairs(info_calls) do if c == "删除失败" then n = n + 1 end end
    return n
end

-- 1) 文件已不存在：不弹确认框，直接重扫本地书架自愈。
local absent = base .. "/absent.epub"
assert(api.confirmDeleteLocalBook({}, absent) == nil, "缺失文件仍返回了确认框")
assert(confirm_calls == 0, "缺失文件仍弹了删除确认框")
assert(refresh_calls == 1, "缺失文件未刷新本地书架")
assert(failure_notices() == 0, "缺失文件自愈不应提示删除失败")

-- 2) 取消：不删除、不刷新。
local cancel_epub = base .. "/cancel.epub"
touch(cancel_epub)
captured_confirm = nil
assert(api.confirmDeleteLocalBook({}, cancel_epub) ~= nil, "取消用例未返回确认框")
captured_confirm.callback(false)
flush_ticks()
assert(exists(cancel_epub), "取消后文件被删")
assert(refresh_calls == 1, "取消后不应刷新本地书架")

-- 3) 删除失败：文件与封面保留，确认框关闭后下一拍刷新并提示失败。
local fail_epub, fail_cover = base .. "/failbook.epub", base .. "/failbook.cover.png"
touch(fail_epub); touch(fail_cover)
local orig_remove = os.remove
os.remove = function(p)
    if p == fail_epub then return nil, "EACCES" end
    return orig_remove(p)
end
captured_confirm = nil
local self_fail = {}
assert(api.confirmDeleteLocalBook(self_fail, fail_epub) ~= nil, "失败用例未返回确认框")
captured_confirm.callback(true)
assert(refresh_calls == 1, "确认回调内不应抢在弹窗关闭前刷新")
flush_ticks()
os.remove = orig_remove
assert(exists(fail_epub), "失败用例 EPUB 不应被删")
assert(exists(fail_cover), "EPUB 删除失败时误删了随书封面")
assert(refresh_calls == 2, "删除失败后下一拍未刷新本地书架")
assert(failure_notices() == 1, "删除失败提示未在弹窗关闭后展示")
assert(self_fail._local_delete_box == nil, "删除失败后未清理确认框引用")

-- 4) 删除成功：EPUB 与封面都删除，下一拍刷新且不提示失败。
local ok_epub, ok_cover = base .. "/okbook.epub", base .. "/okbook.cover.png"
touch(ok_epub); touch(ok_cover)
captured_confirm = nil
local self_ok = {}
assert(api.confirmDeleteLocalBook(self_ok, ok_epub) ~= nil, "成功用例未返回确认框")
captured_confirm.callback(true)
flush_ticks()
assert(not exists(ok_epub), "EPUB 删除成功时文件仍存在")
assert(not exists(ok_cover), "EPUB 删除成功时未清理随书封面")
assert(refresh_calls == 3, "删除成功后下一拍未刷新本地书架")
assert(failure_notices() == 1, "删除成功不应再提示删除失败")

-- 5) 确认框仍在屏时同路径/其他长按再次触发：不再叠第二个确认框。
local dup_epub = base .. "/dup.epub"
touch(dup_epub)
local prev_box = { fake = true }
shown_boxes[prev_box] = true
local self_dup = { _local_delete_box = prev_box }
local before_confirm = confirm_calls
assert(api.confirmDeleteLocalBook(self_dup, dup_epub) == nil, "确认框在屏时仍返回新确认框")
assert(confirm_calls == before_confirm, "确认框在屏时重复弹出了确认框")
shown_boxes[prev_box] = nil

os.remove(dup_epub); os.remove(fail_epub); os.remove(fail_cover); os.remove(cancel_epub); os.remove(base)
print("local_shelf_parity_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "本地书架删除/刷新运行态用例未通过"

case_finish
