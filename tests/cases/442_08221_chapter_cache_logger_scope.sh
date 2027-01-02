#!/bin/bash
# TC-442 0.8.221 章节缓存 TTL 清理诊断日志 logger 作用域修复回归
# 背景：cache/chapter_cache.lua 的 gcByAge 在 Safe.safe 内直接调用 logger.info，
# 但文件顶部未 require("logger")；KOReader 不提供全局 logger，调用抛 nil 错误被
# Safe.safe 吞掉，导致 TTL 清理书籍数/释放字节数的诊断日志始终缺失。
CASE_ID="442_08221_chapter_cache_logger_scope"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-442 章节缓存 TTL 清理诊断日志 logger 作用域修复"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
cc = C.read_text("cache/chapter_cache", plugin)
assert 'local logger = require("logger")' in cc, "chapter_cache 未显式 require logger"
assert cc.find('local logger = require("logger")') < cc.find('function ChapterCache:gcByAge'), "logger 声明必须位于 gcByAge 之前"
assert 'logger.info("xread chapter cache ttl purge books="' in cc, "缺少 TTL 清理诊断日志契约"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("cache/chapter_cache", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 cache/chapter_cache: {p.stderr}"
print("chapter_cache_logger_static=PASS")
PY
[ "$?" -eq 0 ] || fail "章节缓存 logger 作用域静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path

local info_calls, warn_calls = {}, {}
package.loaded["logger"] = {
    info = function(...) info_calls[#info_calls + 1] = table.concat({...}, " ") end,
    warn = function(...) warn_calls[#warn_calls + 1] = table.concat({...}, " ") end,
}
package.loaded["xread.core.err"] = {
    scope = function()
        local function safe(fn, ...)
            if type(fn) ~= "function" then return false, "not a function" end
            local r = { pcall(fn, ...) }
            return unpack(r, 1, #r)
        end
        return {
            safe = safe,
            probe = function(fn, ...) return pcall(fn, ...) end,
        }
    end,
}
package.loaded["xread.core.paths"] = { bookDir = function() return "/tmp/xread_tc442" end }
package.loaded["util"] = {}
package.loaded["xread.core.util"] = {}
package.loaded["xread.core.idle"] = { schedule = function() end }
package.loaded["libs/libkoreader-lfs"] = {}
local gc_calls = {}
package.loaded["xread.data.json_cache"] = {
    uniq_suffix = function() return "u" end,
    window = function() return {} end,
    plan_evict = function() return {} end,
    gc_by_age = function(root, max_age, keep, now, sizer)
        gc_calls[#gc_calls + 1] = { root = root, max_age = max_age, keep = keep, now = now, sizer = type(sizer) }
        return 321, 2
    end,
}

local ChapterCache = require("xread.cache.chapter_cache")
local fake = { root = "/tmp/xread_tc442", _dir_cache = { a = "b" } }
local freed, books = ChapterCache.gcByAge(fake, 3600, "keepdir", 1700000000)
assert(freed == 321 and books == 2, "gcByAge 返回值异常")
assert(#gc_calls == 1 and gc_calls[1].max_age == 3600 and gc_calls[1].keep == "keepdir"
       and gc_calls[1].now == 1700000000 and gc_calls[1].sizer == "function", "gc_by_age 参数转发异常")
assert(next(fake._dir_cache) == nil, "清理后未清空 _dir_cache")
assert(#warn_calls == 0, "TTL 清理不应触发告警日志")
assert(#info_calls == 1, "TTL 清理诊断日志未输出: " .. tostring(#info_calls))
assert(info_calls[1]:find("xread chapter cache ttl purge books=2 freed=321", 1, true) ~= nil,
       "TTL 清理诊断日志内容不符: " .. tostring(info_calls[1]))

-- books=0 时不应输出清理日志，也不应重置 _dir_cache
info_calls, gc_calls = {}, {}
package.loaded["xread.data.json_cache"].gc_by_age = function() return 0, 0 end
local fake2 = { root = "/tmp/xread_tc442", _dir_cache = { keep = "yes" } }
local f2, b2 = ChapterCache.gcByAge(fake2, 3600, nil, nil)
assert(f2 == 0 and b2 == 0, "无清理返回值异常")
assert(fake2._dir_cache.keep == "yes", "无清理不应重置 _dir_cache")
assert(#info_calls == 0, "无清理时不应输出 TTL 清理日志")
print("chapter_cache_logger_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "章节缓存 logger 作用域运行态用例未通过"

case_finish
