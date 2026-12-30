#!/bin/bash
# TC-353 流程审查 P1~P3 修复契约
# ① 漫画关书裁剪必须使用清空 is_comic 之前保存的 closing_comic；
# ② 首次开书失败走 _abortOpenAttempt 恢复首页心跳/封面重试，阅读中换章失败只收尾不关 book scope；
# ③ 漫画并流等待超时必须终止并回收遗留子进程、清 _comic_open_fork、隔离 .part，并转异步 quick 兜底。
CASE_ID="353_review_p123_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-353 流程审查 P1~P3 修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])

def rd(key):
    return C.read_text(key, plugin)

cl = rd("quick/close")
assert "local trim_comic = closing_comic" in cl, "漫画关书裁剪未使用清空前的 closing_comic"
assert 'local trim_comic = SHARED.session:get("is_comic") and true or false' not in cl, \
    "漫画关书裁剪仍读取已被清空的 is_comic"

ob = rd("session/open_book")
assert "api._abortOpenAttempt = function(self) if self._opening_book then api._cancelOpenBook(self) else api._finishOpenAttempt(self) end end" in ob, \
    "缺少开书失败统一收尾 _abortOpenAttempt"
assert "api._abortOpenAttempt" in ob[ob.index("api._finishOpenAttempt"):], "首次开书失败未区分恢复首页链路"

oc = rd("session/open_chapter")
assert oc.count("SHARED.services.open_book._abortOpenAttempt(self)") == 3, "开章失败路径未全部走 _abortOpenAttempt"
assert oc.count("SHARED.services.open_book._finishOpenAttempt(self)") == 1, "开章成功路径应保留 _finishOpenAttempt"

pf = rd("session/prefetch")
assert "ob._abortOpenAttempt(self)" in pf, "预取打开异常未恢复开书收尾"

co = rd("feature/cache/comic_open")
seg = co[co.index("join_inflight"):co.index("startAsyncPack(opts, false)")]
branch = seg[seg.index("if (not still) or (os.time() - join_started > 90)"):]
branch = branch[:branch.index("return false")]
assert "ffiutil.terminateSubProcess(inflight.pid" in branch, "并流超时未终止仍存活的打包子进程"
assert "LocalUtil.reapSubProcessAsync(inflight.pid" in branch, "并流超时未回收子进程"
assert "SHARED.tasks:set(\"comic_prefetch\", \"_comic_open_fork\", nil)" in branch, "并流失败未清理 _comic_open_fork"
assert "part_isolated" in branch, "并流失败未隔离 .part 临时文件"
assert "startAsyncPack(quickPackOpts(), true)" in branch, "并流超时未转异步 quick 兜底"
assert "fallbackSync(true)" not in branch, "并流超时仍直接主线程同步兜底"
print("review_p123_contracts=PASS")
PY

LTMP="$(mktemp /tmp/xread_review_p123.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
local function noop() end
local scope = { alive = true }
local function safe_impl(fn, ...)
    local ok, a, b = pcall(fn, ...)
    if ok then return a, b end
    return nil, a
end
package.loaded["xread.core.err"] = {
    scope = function()
        return {
            safe = safe_impl,
            probe = function(fn, ...)
                local ok, a, b = pcall(fn, ...)
                if ok then return true, a, b end
                return false, nil, a
            end,
        }
    end,
}
package.loaded["xread.core.timer"] = {
    next_tick = function(fn) fn() end, after = noop, cancel = noop, fire = noop,
    app_scope = function() return scope end,
}
package.loaded["xread.panels.message_box"] = { toast = noop, show = noop, close = noop }
package.loaded["xread.core.subproc"] = { watch = noop }
local close_keys, closed_toasts = {}, {}
local function callable_table()
    return setmetatable({}, { __index = function() return noop end })
end
local SHARED = {
    services = {
        home_ticker = { startHomeTicker = noop },
        cover = { _startCoverRetryLoop = noop },
    },
    hooks = callable_table(),
    tasks = { get = noop, set = noop },
    session = { get = noop, set = noop },
    runtime = { get = noop, set = noop },
}
local D = {
    Err = { scope = function() return package.loaded["xread.core.err"].scope() end },
    Autotest = { enabled = function() return false end, log = noop },
    Plog = { dlog = noop, dlogw = noop, dlogd = noop, tlog = noop },
    Perf = { now_ms = function() return 0 end },
    _ = function(s) return s end,
    T = function(s) return s end,
    ffiutil = { runInSubProcess = noop },
    ProgressToast = {
        close_if = function(key) closed_toasts[#closed_toasts + 1] = key end,
        close = noop,
    },
    Paths = { bookDir = function() return "." end },
    ComicPlate = { close = noop },
    Repaint = { close = noop },
    SHARED = SHARED,
    isComic = function() return false end,
    autotest_now = function() return 0 end,
    wallClock = function() return 0 end,
    now_ms = function() return 0 end,
    Lifecycle = {
        close_key = function(key, why) close_keys[#close_keys + 1] = key .. ":" .. why end,
        current = function() return scope end,
        acquire = function() return scope end,
        bind = function(_, fn) return fn end,
    },
}
package.loaded["xread.session.deps"] = D
local M = require("xread.session.open_book")
M.setup({ XRead = {}, Paths = D.Paths, SHARED = SHARED, Lifecycle = D.Lifecycle })
local api = SHARED.services.open_book
assert(type(api) == "table" and type(api._abortOpenAttempt) == "function", "缺少 _abortOpenAttempt")
-- 1) 首次开书途中失败：取消本次开书并恢复首页链路
local plugin = { _opening_book = true, _home_view = { _miu_closed = true } }
api._abortOpenAttempt(plugin)
assert(plugin._opening_book == false, "开书失败后 _opening_book 未清")
assert(#close_keys == 1 and close_keys[1] == "book:cancel_open",
    "首次开书失败未取消 book scope 恢复首页链路")
-- 2) 阅读中换章失败（_opening_book=false）：只收尾，不关 book scope
local before = #closed_toasts
local plugin2 = { _opening_book = false, _home_view = { _miu_closed = true } }
api._abortOpenAttempt(plugin2)
assert(#close_keys == 1, "阅读中换章失败不应关闭 book scope")
assert(#closed_toasts == before + 2, "换章失败未收尾开书/换章提示")
assert(closed_toasts[#closed_toasts - 1] == "open_book" and closed_toasts[#closed_toasts] == "chapter_switch",
    "收尾关闭的提示 key 不正确")
print("review_p123_abort_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "开书失败统一收尾单测未通过"

case_finish