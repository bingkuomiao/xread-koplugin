#!/bin/bash
# TC-351 0.8.136 开书预取在途去重不再早退卡死「正在打开」
# 背景：open_book 未缓存开书先启动 _prefetchCurrentContent，随后 _openChapterPrefetched
#       命中同一本书同一章的存活预取任务时直接 return，既没有轮询预取完成，也没有
#       6s 超时占位兜底，ProgressToast 永远停在「正在打开」。漫画首次识别前也共用
#       该路径，同样会在去重分支早退被卡住。
# 验收：
#   ① 静态契约：去重分支不再直接 return，只清理 done 任务；isComic 判断仍位于预取等待前。
#   ② 纯 Lua 单测：小说预取在途时进入 Poll 等待且保留任务，超时后走占位 doOpen 并保留任务。
#   ③ 纯 Lua 单测：漫画在途预取任务存在时仍直接 doOpen，不再被去重早退挡住。
#   ④ 纯 Lua 单测：已退出但未标记 done 的旧任务会被清掉并重新发起预取。
#   ⑤ 漫画独立打开链路保持 4~8s 预取等待上限与 90s 异步打包上限，失败关闭加载牌。
CASE_ID="351_08136_open_prefetch_dedupe"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-351 开书预取去重早退修复"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])

def rd(key):
    return C.read_text(key, plugin)

pf = rd("session/prefetch")
assert 'Plog.dlog("open_chapter", "dedupe prefetch key=%s", _pf_key)\n            return' not in pf, \
    "预取去重分支仍然直接 return（开书会停在正在打开）"
assert "else\n            _tasks[_pf_key] = nil\n        end" in pf, \
    "去重分支未按进程存活状态清理旧任务"
assert "if _tasks and _tasks[_pf_key] and _tasks[_pf_key].done then _tasks[_pf_key] = nil end" in pf, \
    "仍会无条件清掉在途预取任务"
assert "if isComic(book) then" in pf, "缺少漫画直接 open 分支"
assert "tries > 30" in pf and "timeout_placeholder" in pf, "缺少 6s 超时占位兜底"
assert "fallback_placeholder" in pf, "缺少失败占位兜底"
print("prefetch_dedupe_static=1")
PY

LTMP="$(mktemp /tmp/xread_prefetch_dedupe.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path

local done_pids = {}
local poll_fns = {}
local next_pid = 444
local comic_flag = false
local scope = { alive = true }

local function truthy_safe(fn, ...)
    local ok, a, b = pcall(fn, ...)
    return ok, a, b
end

local SHARED = {
    hooks = { register = function() end, call = function() end, has = function() return false end },
    tasks = {
        data = {},
        get = function(self, k) return self.data[k] end,
        set = function(self, _owner, k, v) self.data[k] = v end,
    },
    runtime = {},
    session = { get = function() return nil end, set = function() end },
    services = { book_settings = { syncOnOpenEnabled = function() return false end } },
}

local D = {
    Err = { scope = function() return { safe = truthy_safe, probe = function(fn, ...) local ok, a = pcall(fn, ...); if ok then return true, a end; return false, nil, a end } end },
    Autotest = { enabled = function() return false end, log = function() end, logf = function() end },
    Plog = { dlog = function() end, dlogd = function() end, dlogw = function() end, tlog = function() end },
    Poll = { every = function(_interval, fn) poll_fns[#poll_fns + 1] = fn; return function() end end },
    Trapper = {}, logger = { warn = function() end, info = function() end },
    _ = function(s) return s end, T = function(s) return s end,
    ffiutil = {
        isSubProcessDone = function(pid, _wait) return done_pids[pid] == true end,
        terminateSubProcess = function() end,
        runInSubProcess = function() next_pid = next_pid + 1; return next_pid end,
    },
    XUtil = { chapterUrl = function(c)
        if type(c) ~= "table" then return nil end
        local u = c.url
        if type(u) ~= "string" or u == "" then u = c.chapterUrl end
        return type(u) == "string" and u ~= "" and u or nil
    end }, Paths = { bookDir = function() return "/tmp" end },
    MetaCache = {}, ComicLayout = {}, ProgressToast = { close = function() end },
    SHARED = SHARED,
    xreadTocEntries = function() return {} end,
    looksLikeComic = function() return false end,
    writeComicMark = function() end,
    isComic = function() return comic_flag end,
    readable_error_parts = function(s) return tostring(s), nil end,
    reapSubProcessAsync = function() end,
    wallClock = function() return 0 end,
    Lifecycle = {
        current = function() return scope end,
        alive = function(s) return s and s.alive end,
        add_cleanup = function() return { done = false } end,
        remove_cleanup = function() end,
    },
}
package.loaded["xread.session.deps"] = D
package.loaded["xread.session.prefetch"] = nil
local M = require("xread.session.prefetch")
M.setup({})

local api = SHARED.services.prefetch
assert(type(api) == "table", "prefetch 模块未初始化")
local opens, opened_index = 0, nil
SHARED.services.open_chapter = {
    openAtChapter = function(_self, _book, _chapters, index)
        opens = opens + 1
        opened_index = index
    end,
}
local chapter_cache = {
    has = function() return false end,
    put = function() end,
    get = function() return nil end,
}
local self = {
    chapter_cache = chapter_cache,
    client = {},
    _open_e2e = {},
    _open_generation = 1,
}
local book = { bookUrl = "local-txt:dedupe", name = "不灭剑体" }
local chapters = { { title = "第1章", url = "http://example/1" } }
local key = book.bookUrl .. "#1"

-- 1) 小说：预取在途时不早退，保留任务并进入轮询；超时后占位打开且任务继续存活
local task1 = { key = key, pid = 111, done = false, t = 1 }
SHARED.tasks:set("prefetch", "_prefetch_tasks", { [key] = task1 })
poll_fns = {}
comic_flag = false
opens = 0
api._openChapterPrefetched(self, book, chapters, 1)
assert(#poll_fns >= 1, "预取在途时未注册等待轮询（仍提前 return）")
assert(SHARED.tasks:get("_prefetch_tasks")[key] == task1, "在途预取任务被提前清除")
assert(opens == 0, "预取在途且未超时前不应直接打开")
local open_poll = poll_fns[1]
for _ = 1, 40 do
    if opens > 0 then break end
    assert(open_poll() ~= false or opens > 0, "等待轮询提前退出且未打开")
end
assert(opens == 1 and opened_index == 1, "超时后未走占位 doOpen")
assert(SHARED.tasks:get("_ph_skip_net") == 1, "超时占位未设置 _ph_skip_net")
assert(SHARED.tasks:get("_prefetch_tasks")[key] == task1, "超时占位不应杀掉仍在途的预取任务")

-- 2) 漫画：即使存在同 key 的在途预取任务，也必须直接进入 comic doOpen
local task2 = { key = key, pid = 222, done = false, t = 2 }
SHARED.tasks:set("prefetch", "_prefetch_tasks", { [key] = task2 })
SHARED.tasks:set("prefetch", "_ph_skip_net", nil)
poll_fns = {}
comic_flag = true
opens = 0
api._openChapterPrefetched(self, book, chapters, 1)
assert(opens == 1 and opened_index == 1, "漫画在有在途预取任务时仍被去重早退挡住")
assert(#poll_fns == 0, "漫画已识别却仍进入小说预取等待轮询")

-- 3) 已退出但 done=false 的旧任务会被清理，并重新发起预取
local task3 = { key = key, pid = 333, done = false, t = 3 }
done_pids[333] = true
SHARED.tasks:set("prefetch", "_prefetch_tasks", { [key] = task3 })
poll_fns = {}
comic_flag = false
opens = 0
api._openChapterPrefetched(self, book, chapters, 1)
local new_task = SHARED.tasks:get("_prefetch_tasks")[key]
assert(new_task and new_task ~= task3, "已退出旧任务未清理并重建预取")
assert(new_task.pid == next_pid and not done_pids[new_task.pid], "新预取任务未指向新子进程")
assert(#poll_fns >= 2, "新预取与开书等待未各注册轮询")
print("prefetch_dedupe_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "预取去重开书单测未通过"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])
co = C.read_text("feature/cache/comic_open", plugin)
assert "wait_cap = math.min(8, math.max(4, tonumber(budget) or 8))" in co, "漫画预取等待缺少 4~8s 上限"
assert "os.time() - started > 90" in co and "os.time() - join_started > 90" in co, "漫画异步打包/等待缺少 90s 上限"
assert 'ComicPlate.close("pack_failed")' in co, "漫画加载失败未关闭加载牌"
print("comic_open_timeout_contracts=1")
PY

case_finish