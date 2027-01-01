#!/bin/bash
# TC-407 0.8.187 审查修复第三十三轮：整书下载进度回调按 Err.safe 返回契约解包，修复取消失效与 UI 异常未降级。
CASE_ID="407_08187_review_fixes_round33"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-407 审查修复第三十三轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
dl = C.read_text("feature/cache/download", plugin)
assert 'local ok_ui, box = Err.safe("cache", "export.update"' in dl, "进度回调未按 Err.safe 的 ok,value 契约解包"
assert "local ui_res = { Err.safe(\"cache\", \"export.update\"" not in dl, "仍存在错误包装 Err.safe 返回值的旧实现"
assert "if not ok_ui then" in dl and "elseif type(box) == \"table\" and box.go == false then" in dl, "取消或 UI 异常分支缺失"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("feature/cache/download", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/cache/download: {p.stderr}"
print("review_fixes_round33_static=PASS")
PY
[ "$?" -eq 0 ] || fail "第三十三轮审查修复静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. plugin_src .. "/?/init.lua;" .. package.path

local base = "/tmp/xread_tc407_" .. tostring({}):match("0x%x+")
assert(os.execute("mkdir -p '" .. base .. "'") == 0 or true)

local update_mode = "abort"
local update_calls, yield_calls, toast_calls, show_calls, reap_calls = 0, 0, {}, {}, {}
local alive_checks = 0

package.loaded["xread.core.autotest"] = { enabled = function() return false end, log = function() end, logf = function() end, flush = function() end }
package.loaded["xread.core.trace"] = {}
local warn_logs = {}
package.loaded["logger"] = { warn = function(...) warn_logs[#warn_logs + 1] = tostring(({...})[1]) end, info = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = {
    template = function(s, ...)
        local args = { ... }
        return (tostring(s):gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
    runInSubProcess = function() return 4242 end,
    isSubProcessDone = function()
        alive_checks = alive_checks + 1
        return alive_checks >= 3
    end,
}
package.loaded["ui/trapper"] = { wrap = function(_, fn) return fn() end, clear = function() end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["xread.feature.cache.guard"] = function(fn, ...)
    local r = { pcall(fn, ...) }
    return unpack(r, 1, #r)
end
package.loaded["xread.core.paths"] = { bookDir = function() return base end }
package.loaded["xread.core.util"] = {
    chapterUrl = function(ch) return tostring(ch and (ch.url or ch.chapterUrl or ch.title) or "") end,
    humanSize = function() return "1 KB" end,
}
package.loaded["xread.book.book_export"] = {
    exportPath = function(_, book) return base .. "/" .. tostring(book and book.name or "book") .. ".epub" end,
}
local ProgressToast = {
    hint = function(s) return s end,
    show = function() end,
    close = function() end,
    update = function()
        update_calls = update_calls + 1
        if update_mode == "error" then error("toast update boom") end
        return false
    end,
    yield_slice = function() yield_calls = yield_calls + 1 end,
}
package.loaded["xread.panels.progress_toast"] = ProgressToast
local confirm_opts
package.loaded["xread.panels.message_box"] = {
    confirm = function(opts) confirm_opts = opts; return { fake = true } end,
    toast = function(msg) toast_calls[#toast_calls + 1] = msg end,
    show = function() end,
}

local SHARED = { services = {
    feedback = { showInfo = function(_, o) show_calls[#show_calls + 1] = o end },
    subproc = { track = function() end },
    lifecycle = { task = function() return nil end, app = function() return {} end },
} }
local Download = require("xread.feature.cache.download")
Download.setup({
    XRead = {}, SHARED = SHARED,
    bookCacheStem = function() return "tc407stem" end,
    fileSize = function() return 100 end,
    readable_error = function(s) return tostring(s or "") end,
    reapSubProcess = function(pid, kill) reap_calls[#reap_calls + 1] = { pid = pid, kill = kill } end,
})
local api = assert(SHARED.services.cache_ops, "cache_ops 未注册")
local function reset(mode)
    update_mode, update_calls, yield_calls = mode, 0, 0
    toast_calls, show_calls, reap_calls = {}, {}, {}
    alive_checks = 0
    confirm_opts = nil
end
local function fake_self()
    return {
        meta_cache = { getChapters = function() return { { title = "一", url = "u1" } } end },
        chapter_cache = { get = function() end, put = function() end },
        client = {},
    }
end

-- 取消路径：ProgressToast.update 返回 false 必须立即中止并提示「已取消下载」。
reset("abort")
api.downloadBookToDevice(fake_self(), { name = "取消测试书" })
assert(confirm_opts and type(confirm_opts.callback) == "function", "下载确认框缺失")
confirm_opts.callback(true)
assert(#reap_calls == 1 and reap_calls[1].kill == true, "取消失败：子进程未按中止回收")
local saw_cancel = false
for _, msg in ipairs(toast_calls) do if msg == "已取消下载" then saw_cancel = true end end
assert(saw_cancel, "取消失败：未提示已取消下载")
assert(#show_calls == 0, "取消后不应再弹出下载失败提示")

-- UI 异常路径：Err.safe 返回 false,err_id,text，必须置 ui_dead，避免每轮重复抛错阻塞让出时间片。
reset("error")
api.downloadBookToDevice(fake_self(), { name = "异常测试书" })
assert(confirm_opts and type(confirm_opts.callback) == "function", "第二次下载确认框缺失")
confirm_opts.callback(true)
assert(update_calls == 1, "UI 异常后仍重复调用 ProgressToast.update: " .. tostring(update_calls))
assert(yield_calls >= 1, "UI 异常后未降级为 yield_slice 等待子进程")
assert(#show_calls == 1 and type(show_calls[1]) == "table" and show_calls[1].title == "下载失败", "子进程无结果时缺少下载失败提示")
os.execute("rm -rf '" .. base .. "'")
print("review_fixes_round33_download_abort=PASS")
LUA
[ "$?" -eq 0 ] || fail "第三十三轮整书下载进度回调运行态用例未通过"

case_finish
