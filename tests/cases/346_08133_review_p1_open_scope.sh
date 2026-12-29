#!/bin/bash
# TC-346 0.8.133：P1 #8 开书 scope 收口
# ① _cancelOpenBook 关闭 book scope，登录失败/探活失败/取消开书不再遗留旧 scope；
# ② 切换另一本书关闭旧 book scope 时先取消旧登录，避免 _login_running/pending 阻塞新开书。
CASE_ID="346_08133_review_p1_open_scope"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-346 0.8.133 P1 #8 开书 scope 收口"

python3 - "$PLUGIN_SRC" <<'PY'
import sys, subprocess
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

ob = read("session/open_book")
cancel = ob[ob.index("api._cancelOpenBook = function(self)"):ob.index("api._finishOpenAttempt")]
assert "local L = D.Lifecycle" in cancel and 'L.close_key("book", "cancel_open")' in cancel, \
    "_cancelOpenBook 未关闭 book scope"
assert cancel.index("self._opening_book_key = nil") < cancel.index('L.close_key("book", "cancel_open")'), \
    "取消开书标志清理顺序被破坏"
branch = ob[ob.index("if self._opening_book then"):ob.index("api._settlePreviousBook(self, book)")]
assert 'L.close_key("book", "open_book_replace")' in branch, "切换书未关闭旧 book scope"
assert "SHARED.services.backend.cancelLogin(self)" in branch, "切换书未取消旧登录"
assert branch.index('L.close_key("book", "open_book_replace")') < branch.index("SHARED.services.backend.cancelLogin(self)"), \
    "切换书应先关旧 scope 再取消旧登录"
assert "api._cancelOpenBook = function(self)\n    self._opening_book = false\n    self._opening_book_key = nil" in ob, \
    "既有取消开书契约被破坏"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path("session/open_book", root)],
                   capture_output=True, text=True)
assert p.returncode == 0, "语法错误 session/open_book: %s" % p.stderr
print("08133_p1_8_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.133 P1 #8 静态契约未通过"

LTMP="$(mktemp /tmp/xread_p1_8_open_scope.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path="./?.lua;"..package.path
local L = require("xread.core.lifecycle")
local function safe(fn, ...) local ok, res = pcall(fn, ...); if ok then return res end return nil end
local Err = { scope=function() return { safe=safe } end, probe=function(_, _, fn, ...) return safe(fn, ...) end, safe_text=function() return "", true end }
local SHARED = { session={ get=function() return nil end, set=function() end }, services={} }
local D = {
    Err=Err, Autotest={ enabled=function() return false end, log=function() end, logf=function() end },
    Plog={ dlog=function() end, dlogw=function() end }, Perf={ begin=function() end, mark=function() end, now_ms=function() return 0 end },
    _=function(s) return s end, T=function(s) return s end,
    ffiutil={ runInSubProcess=function() end, isSubProcessDone=function() return true end, terminateSubProcess=function() end },
    ProgressToast={ close_if=function() end, show=function() end, close=function() end },
    Paths={ bookDir=function() return "/tmp" end }, ComicPlate={ close=function() end }, Repaint={},
    SHARED=SHARED, isComic=function() return false end, autotest_now=function() return 0 end,
    wallClock={}, now_ms=function() return 0 end, bookCacheStem=function() return "b" end,
    Lifecycle=L, Poll={ every=function() end },
}
package.loaded["xread.session.deps"] = D
package.loaded["xread.core.timer"] = { key_for=function(_, k) return k end, after=function() end, cancel=function() end, next_tick=function() end, app_scope=function() return L.app() end }
package.loaded["xread.panels.message_box"] = { show=function() end, close=function() end, confirm=function() end }
package.loaded["xread.core.subproc"] = { available=function() return false end, tmpPath=function() return "/tmp/x" end, writeAtomic=function() end, start=function() end, watch=function() end, read=function() end }
package.loaded["gettext"] = function(s) return s end

local OB = require("xread.session.open_book")
OB.setup{ XRead={} }
local api = SHARED.services.open_book
local app = L.open("app", "app")
local book = L.open("book", "book")
local closed = false
L.add_cleanup(book, function() closed = true end)
local restarted = false
SHARED.services.home_ticker = { startHomeTicker=function() restarted = true end }
SHARED.services.cover = { _startCoverRetryLoop=function() end }
local self = {
    _opening_book=true, _opening_book_key="u1", _open_cloud_gate={},
    _open_chapter_inflight="x", _prefetch_chapter_key="k", _prefetch_chapter_at=123,
    _home_view={ _miu_closed=false, updateBook=function() end },
}
api._cancelOpenBook(self)
assert(not L.alive(book), "取消开书未关闭 book scope")
assert(closed == true, "book scope cleanup 未执行")
assert(self._opening_book == false and self._opening_book_key == nil and self._open_cloud_gate == nil, "取消后开书标志未清")
assert(self._open_chapter_inflight == nil and self._prefetch_chapter_key == nil and self._prefetch_chapter_at == 0, "取消后换章/预取标志未清")
assert(restarted == true, "取消后未恢复首页 ticker")
L.close_key("app", "close")
print("p1_open_cancel_scope_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "P1 #8 开书 scope 单元测试未通过"

case_finish