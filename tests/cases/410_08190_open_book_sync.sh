#!/bin/bash
# TC-410 0.8.190 打开书籍后返回首页/书架及时同步（首页 Hero、首页书架、书架页）
CASE_ID="410_08190_open_book_sync"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-410 打开书籍流程返回同步"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(k): return C.read_text(k, plugin)

main = read("main")
open_book = read("session/open_book")
home_screen = read("home/home_screen")
hero = read("home/hero_info")
shelf_ui = read("host/shelf_ui")
close = read("quick/close")

# 1) 跨实例共享最近打开书 URL，避免 ReaderUI/FM/首页各自持有旧值覆盖已更新的 last_book_url
assert "_last_open_book_url = true" in main, "RUNTIME_FIELDS 未共享 _last_open_book_url，跨实例复用首页可能拿旧书判定"
assert "api.openBook = function(self, book, opts)" in open_book, "缺少统一 openBook 入口"
assert "clearBookRemovedState" in open_book, "重新打开书籍时未清理删除防重标记"
assert "self._last_open_book_url = tostring((book and book.bookUrl) or \"\")" in open_book, "openBook 未更新最近打开书"
assert "self.meta_cache:touchShelfBook" in open_book, "openBook 未置顶本地书架"

# 2) 三个开书入口统一走 openBook，不在入口各写一套刷新逻辑
assert "SHARED.services.open_book.openBook(self, hero_book)" in hero, "首页 Hero 卡片开书未走统一 openBook"
assert "SHARED.services.open_book.openBook(self, mbook._xread_book)" in home_screen, "首页书架开书未走统一 openBook"
assert "SHARED.services.open_book.openBook(self, mbook._xread_book)" in shelf_ui, "书架页（任意页）开书未走统一 openBook"
assert "SHARED.services.cache_ops.removeBookFlow(self, mbook._xread_book)" in shelf_ui, "书架页长按删除未走统一删除入口"
assert "on_hold_book" in home_screen and "removeBookFlow" in home_screen, "首页 Hero/书架长按删除未走统一删除入口"

# 3) 返回首页/书架：首页复用路径按最新数据判定过期并原位刷新 Hero+书架；书架重新读取本地缓存并保留原页码
assert "isHomeStale(self, home_before)" in close and "refreshHomeInPlace(self, view, self._home_shelf_page or 1)" in close, "正文返回首页未按快照过期刷新 Hero/书架"
assert "wasShelfEmptiedByRemove" in close and "showEmptyHome" in close, "删除最后一本后返回首页未走空态"
assert "openShelf" in close and "self._shelf_page = 1" not in close, "返回书架应复用缓存且不得把书架页码重置到第 1 页"
assert "isHomeStale(self, home)" in shelf_ui and "refreshHomeInPlace(self, home, self._home_shelf_page or 1)" in shelf_ui, "书架返回首页未刷新过期首页"

# 4) isHomeStale 补齐 Hero 被删、书架清空、总数变化等漏判
seg = home_screen[home_screen.index("api.isHomeStale = function"):home_screen.index("api.refreshHomeInPlace = function")]
assert "return hero0_url ~= \"\" or #snaps > 0" in seg, "书架清空时 isHomeStale 仍可能判为未过期"
assert "if not cur_hero then return true end" in seg, "Hero 对应书籍被删时 isHomeStale 未判过期"
assert "if shelf_total ~= nil and shelf_total ~= #books then return true end" in seg, "书架总数变化时 isHomeStale 未判过期"
assert "cur_hero and snap_hero and _progress_sig(cur_hero) ~= _progress_sig(snap_hero)" in seg, "同书进度变化未判过期"

for key in ("main", "session/open_book", "home/home_screen", "quick/close", "host/shelf_ui"):
    lj = "/opt/koreader/lib/koreader/luajit"
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {key}: {p.stderr}"
print("open_book_flow_static=PASS")
PY
[ "$?" -eq 0 ] || fail "打开书籍流程静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ui/uimanager"] = { _window_stack = {}, isWidgetShown = function() return false end }
package.loaded["xread.core.timer"] = {}
package.loaded["xread.core.plog"] = { dlog = function() end, dlogw = function() end }
package.loaded["xread.data.book_filter"] = { filterReadable = function(b) return b end }
package.loaded["xread.uikit.layout"] = {}
package.loaded["xread.book.reading_stats"] = {}
package.loaded["xread.home.home_date"] = {}
package.loaded["xread.core.activity_status"] = { set_home_updater = function() end }
package.loaded["xread.home.home_view"] = { update_header = function() end, current = function() return nil end }
package.loaded["xread.uikit.book_map"] = {}
package.loaded["xread.core.perf"] = {}
package.loaded["xread.core.err"] = {
    scope = function()
        return { safe = function(fn, ...)
            local ok, a = pcall(fn, ...)
            if ok then return true, a end
            return false, a
        end }
    end,
}

local Home = require("xread.home.home_screen")
local last_setting = ""
local shared = {
    services = {
        home = {},
        settings_log = { getSetting = function() return last_setting end },
    },
    runtime = { get = function() return nil end, set = function() end },
}
Home.setup({ SHARED = shared })
local api = shared.services.home

local function book(url, ch)
    return { bookUrl = url, name = url, durChapterIndex = ch or 1, durChapterTime = 0, durChapterNo = 0,
        totalChapterNum = 10 }
end
local function entry(url, ch)
    return { bookId = url, _xread_book = book(url, ch) }
end
local function make_self(books, last_url)
    last_setting = last_url or ""
    return { meta_cache = { getShelf = function() return books end }, _last_open_book_url = last_url }
end

local A, B = book("u1", 1), book("u2", 1)
local snap_view = {
    opts = {
        hero = entry("u1", 1),
        shelf_books = { entry("u1", 1), entry("u2", 1) },
        shelf_total = 2, shelf_page = 1, shelf_columns = 2, shelf_home_rows = 1,
    },
}

-- 1) 快照与本地书架一致：不误报过期
assert(api.isHomeStale(make_self({ A, B }, "u1"), snap_view) == false, "一致快照不应判过期")

-- 2) 打开另一本书后 last_url 变化（Hero 需切换到最近打开书）
assert(api.isHomeStale(make_self({ B, A }, "u2"), snap_view) == true, "打开首页书架另一本后返回首页未判过期")

-- 3) 原位刷新后的新快照（Hero=B、书架 B,A）应稳定，不再反复刷新
local refreshed_view = {
    opts = {
        hero = entry("u2", 1),
        shelf_books = { entry("u2", 1), entry("u1", 1) },
        shelf_total = 2, shelf_page = 1, shelf_columns = 2, shelf_home_rows = 1,
    },
}
assert(api.isHomeStale(make_self({ B, A }, "u2"), refreshed_view) == false, "刷新后的首页仍被判过期")

-- 4) 从书架其他页打开后置顶，首页书架顺序/总数变化需过期
assert(api.isHomeStale(make_self({ B, A }, "u1"), refreshed_view) == true, "书架顺序变化未判过期")

-- 5) 同一 Hero 书进度变化需过期
assert(api.isHomeStale(make_self({ book("u1", 3), B }, "u1"), snap_view) == true, "Hero 同书进度变化未判过期")

-- 6) Hero 被删除（其余书架仍在）
assert(api.isHomeStale(make_self({ B }, ""), snap_view) == true, "Hero 书被删未判过期")

-- 7) 书架被清空（删除最后一本）
assert(api.isHomeStale(make_self({}, ""), snap_view) == true, "书架清空后旧首页快照未判过期")
local blank_view = { opts = { hero = nil, shelf_books = {}, shelf_total = 0, shelf_page = 1, shelf_columns = 2, shelf_home_rows = 1 } }
assert(api.isHomeStale(make_self({}, ""), blank_view) == false, "空首页空书架不应反复刷新")

-- 8) 首页书架子页未显示的书被删，但 shelf_total 变化也必须过期
local one_snap = {
    opts = { hero = entry("u1", 1), shelf_books = { entry("u1", 1) }, shelf_total = 2,
        shelf_page = 1, shelf_columns = 1, shelf_home_rows = 1 },
}
assert(api.isHomeStale(make_self({ A }, ""), one_snap) == true, "书架总数变化未判过期")

-- 9) 关闭的旧首页一律过期
snap_view._miu_closed = true
assert(api.isHomeStale(make_self({ A, B }, "u1"), snap_view) == true, "已关闭首页未判过期")
snap_view._miu_closed = nil

print("open_book_flow_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "打开书籍流程运行态用例未通过"

case_finish
