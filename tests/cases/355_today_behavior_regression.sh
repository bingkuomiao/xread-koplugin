#!/bin/bash
# TC-355 2026-12-30 改动行为回归：章节 URL 统一解析/缓存身份 + 测试连接异步 health 收尾
# ① XUtil.chapterUrl / isVolumeNode 语义：优先非空 url，空串回落 chapterUrl，空串视为无；
# ② ChapterCache 在仅 chapterUrl 或 url="" 时按实际章节身份校验：命中/错章/无头分片/正文回读；
# ③ api.testConnection：health 只进后台任务；成功后更新状态；旧任务取消/旧回调丢弃；
#    子进程非 0/错误详情/空原因/任务启动失败/空地址单次提示均走正确收尾。
CASE_ID="355_today_behavior_regression"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-355 今日改动行为回归（章节 url 缓存 / 测试连接异步）"

TMPD="$(mktemp -d /tmp/xread_today_behavior.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
LTMP="$(mktemp /tmp/xread_today_behavior.XXXXXX.lua)"
trap 'rm -rf "$TMPD" "$LTMP"' EXIT

cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path

-- ============ 1) XUtil.chapterUrl / isVolumeNode ============
local XUtil = require("xread.core.util")
assert(XUtil.chapterUrl({ url = "http://a/1", chapterUrl = "http://a/1-c" }) == "http://a/1",
    "有 url 时应优先 url")
assert(XUtil.chapterUrl({ url = "", chapterUrl = "http://a/2-c" }) == "http://a/2-c",
    "url 为空串时应回落到 chapterUrl")
assert(XUtil.chapterUrl({ chapterUrl = "http://a/3-c" }) == "http://a/3-c",
    "只有 chapterUrl 时应返回 chapterUrl")
assert(XUtil.chapterUrl({ url = "", chapterUrl = "" }) == nil, "空串应视为无章节 URL")
assert(XUtil.chapterUrl("not-a-table") == nil, "非表章节应返回 nil")
assert(XUtil.isVolumeNode({ isVolume = true, title = "第1卷" }) == true, "卷标题节点应判为卷")
assert(XUtil.isVolumeNode({ isVolume = true, chapterUrl = "http://a/9-c" }) == false,
    "带 chapterUrl 的节点不应被卷标记误伤")

-- ============ 2) ChapterCache 仅 chapterUrl / url="" 身份校验 ============
local function safe_call(fn, ...)
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return nil, a
end
local function safe_probe(fn, ...)
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return false
end
package.loaded["xread.core.err"] = {
    scope = function() return { safe = safe_call, probe = safe_probe } end,
}
package.loaded["xread.core.paths"] = { bookDir = function() return os.getenv("XREAD_TMPDIR") end }
package.loaded["xread.core.util"] = XUtil
package.loaded["xread.core.idle"] = { schedule = function(fn) fn() end }
package.loaded["util"] = {
    makePath = function(dir)
        local ok = os.execute("mkdir -p '" .. tostring(dir) .. "'")
        return ok
    end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path)
        local f = io.open(path, "r")
        if not f then return nil end
        local size = f:seek("end")
        f:close()
        return { mode = "file", size = size }
    end,
}
package.loaded["xread.data.json_cache"] = {
    uniq_suffix = function() return tostring(math.random(100000)) end,
    purge = function() end,
    window = function() return {} end,
    plan_evict = function() return {} end,
    dir_bytes = function() return 0 end,
}
package.loaded["xread.cache.chapter_cache"] = nil
local ChapterCache = require("xread.cache.chapter_cache")
local cache = ChapterCache:new(os.getenv("XREAD_TMPDIR"))
local book = { bookUrl = "local-txt:today-behavior", name = "行为回归书" }
local body = string.rep("今天修改代码的行为回归正文。", 8)
local url = "http://example.test/chapter/7"
assert(cache:put(book, 7, body, url), "ChapterCache.put 失败")
assert(cache:has(book, 7, XUtil.chapterUrl({ chapterUrl = url })) == true,
    "只有 chapterUrl 时缓存身份校验未命中")
assert(cache:has(book, 7, XUtil.chapterUrl({ url = "", chapterUrl = url })) == true,
    "url 空串回落 chapterUrl 后缓存身份校验未命中")
assert(cache:has(book, 7, XUtil.chapterUrl({ url = "http://example.test/chapter/8" })) == false,
    "不同章节 url 不应命中")
assert(cache:get(book, 7, XUtil.chapterUrl({ chapterUrl = url })) == body,
    "带 chapterUrl 的 get 未返回正文")
assert(cache:get(book, 7, XUtil.chapterUrl({ url = "http://example.test/chapter/8" })) == nil,
    "错章 get 应返回 nil")
-- 无头旧分片：带 url 视为未命中，不带 url 的目录判定保留
local dir = cache:dirFor(book)
local f = assert(io.open(dir .. "/00008.txt", "w"))
f:write(body)
f:close()
assert(cache:has(book, 8, XUtil.chapterUrl({ chapterUrl = "http://example.test/chapter/9" })) == false,
    "无头分片带 url 时不应判为缓存命中")
assert(cache:has(book, 8) == true, "无头分片不带 url 的目录判定应保持可用")
assert(cache:get(book, 8, XUtil.chapterUrl({ chapterUrl = "http://example.test/chapter/9" })) == nil,
    "无头分片带 url 的 get 应返回 nil")

-- ============ 3) api.testConnection 异步 health 收尾 ============
local show_info, reports, cleared, marked, pushed = 0, {}, 0, nil, nil
local address = "http://192.0.2.10:7777"
local now = 1000
local with_backend_calls, last_backend_opts = 0, nil
local tasks = {}
local SHARED
package.loaded["xread.core.err"] = {
    scope = function()
        return {
            safe = function(fn, ...)
                local ok, a, b, c = pcall(fn, ...)
                if ok then return a, b, c end
                return nil, a
            end,
            probe = function(fn, ...)
                local ok, a = pcall(fn, ...)
                if ok then return true, a end
                return false, nil, a
            end,
        }
    end,
}
package.loaded["logger"] = { info = function() end, warn = function() end }
package.loaded["xread.core.plog"] = { dlog = function() end, dlogw = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)]) end))
    end,
}
package.loaded["ui/uimanager"] = {}
package.loaded["ui/trapper"] = {}
package.loaded["xread.core.autotest"] = { enabled = function() return false end, log = function() end }
package.loaded["xread.net.backend_probe"] = { check = function() return false, "unused" end }
package.loaded["xread.core.timer"] = {
    after = function() end, fire = function() end, cancel = function() end,
    next_tick = function(fn) fn() end, app_scope = function() return {} end,
}
local Backend = require("xread.net.backend")
SHARED = {
    services = {
        settings_log = {
            getSetting = function(_self, key, default)
                if key == "address" then return address end
                return default
            end,
        },
        feedback = {
            showInfo = function() show_info = show_info + 1 end,
        },
    },
    runtime = {},
}
local M = Backend
M.setup({
    XRead = {},
    SHARED = SHARED,
    MessageBox = {},
    readable_error = function(s) return tostring(s or "") end,
    readable_error_parts = function(s) return tostring(s or ""), nil end,
    ActivityStatus = { statusText = function() return "已连接" end, setBase = function() end },
    now_ms = function() return now end,
    BackendProbe = { check = function() return false, "unused" end },
})
local api = SHARED.services.backend
assert(type(api) == "table" and type(api.testConnection) == "function", "backend 模块未初始化")
api.backendAddress = function(_self)
    return tostring(address or ""):gsub("%s", ""):gsub("/+$", "")
end
api.withBackend = function(self, fn, opts)
    with_backend_calls = with_backend_calls + 1
    last_backend_opts = opts
    if api.backendAddress(self) == "" then return false end
    fn()
    return true
end
api.clientTask = function(_self, tag, fn, on_done, opts)
    local task = { tag = tag, fn = fn, on_done = on_done, opts = opts, cancelled = false }
    task.cancel = function() task.cancelled = true end
    tasks[#tasks + 1] = task
    return task
end
api.clearBackendDown = function() cleared = cleared + 1 end
api.markBackendDown = function(_self, reason) marked = reason end
api.pushConnStatus = function(_self, ok) pushed = ok end
local main_health_called = 0
local self = {
    _home_view = { _miu_closed = true }, _opening_book = false,
    client = { health = function() main_health_called = main_health_called + 1; error("health 不得在主线程调用") end },
}
local function reset_reports()
    reports = {}
    self._health_ok = nil
    cleared, marked, pushed = 0, nil, nil
    show_info = 0
    now = 1000
end
local function start_test(quiet)
    reset_reports()
    api.testConnection(self, {
        quiet = quiet,
        on_result = function(ok, short, full, note)
            reports[#reports + 1] = { ok = ok, short = short, full = full, note = note }
        end,
    })
    return tasks[#tasks]
end

-- 3.1 首次测试：只创建后台任务，不在主线程同步 health
local t1 = start_test(true)
assert(t1 and t1.tag == "backend.health", "testConnection 未创建 backend.health 后台任务")
assert(t1.opts and t1.opts.timeout == 4.5, "测试连接整体超时未设为 4.5s")
assert(with_backend_calls == 1 and last_backend_opts and last_backend_opts.quiet == true,
    "withBackend 未以 quiet=true 静默，失败时会重复弹窗")
assert(main_health_called == 0, "测试连接在主线程调用了 client:health")
assert(#reports == 0 and show_info == 0, "任务未回调前不应先报结论")
-- 子进程侧 health 参数与结果整理
local child_opts
local ok_child, payload = pcall(t1.fn, {
    health = function(_, opts)
        child_opts = opts
        return { isSuccess = true, errorMsg = "" }
    end,
})
assert(ok_child and type(payload) == "table" and payload.isSuccess == true,
    "子进程 health 成功结果未整理为 { isSuccess = true }")
assert(child_opts and child_opts.timeout == 3, "子进程 health 超时未设为 3s")
now = 1042
t1.on_done(true, payload)
assert(#reports == 1 and reports[1].ok == true, "健康检查成功未回调 on_result(true)")
assert(self._health_ok == true, "成功后未置 _health_ok")
assert(cleared == 1, "成功后未清后端不可用标记")
assert(reports[1].short:find("42 ms", 1, true), "成功提示未携带耗时: " .. tostring(reports[1].short))

-- 3.2 旧任务取消 + 旧回调丢弃 + 新任务失败转具体原因
reset_reports()
local function on_result_pair(ok, short, full, note)
    reports[#reports + 1] = { ok = ok, short = short, full = full, note = note }
end
api.testConnection(self, { quiet = true, on_result = on_result_pair })
local ta = tasks[#tasks]
api.testConnection(self, { quiet = true, on_result = on_result_pair })
local tb = tasks[#tasks]
assert(ta.cancelled == true, "开启新测试时未取消旧后台任务")
ta.on_done(true, payload)
assert(#reports == 0, "旧任务回调覆盖了新一次测试")
tb.on_done(false, nil, "连接被拒绝")
assert(#reports == 1 and reports[1].ok == false, "失败未回调 on_result(false)")
assert(marked == "连接被拒绝", "失败未记录后端不可用原因")
assert(pushed == false, "失败未推送连接状态 false")
assert(reports[1].note == "连接被拒绝", "失败详情未保留具体原因")

-- 3.3 子进程返回 errorMsg / 空原因兜底
local t3 = start_test(true)
t3.on_done(true, { isSuccess = false, errorMsg = "HTTP 500" })
assert(reports[#reports].note == "HTTP 500", "health 返回 errorMsg 未作为失败原因")
local t4 = start_test(true)
t4.on_done(false, nil, "")
assert(reports[#reports].note == "后端无响应", "无错误详情时未回落「后端无响应」")

-- 3.4 clientTask 启动失败直接收尾
local old_task_count = #tasks
api.clientTask = function()
    return nil, "启动检测失败"
end
local t5 = start_test(true)
assert(#tasks == old_task_count, "启动失败不应生成任务")
assert(#reports == 1 and reports[1].ok == false and reports[1].note == "启动检测失败",
    "后台任务启动失败未直接走失败收尾")
api.clientTask = function(_self, tag, fn, on_done, opts)
    local task = { tag = tag, fn = fn, on_done = on_done, opts = opts, cancelled = false }
    task.cancel = function() task.cancelled = true end
    tasks[#tasks + 1] = task
    return task
end

-- 3.5 空地址：静默 withBackend 短路后只提示一次
address = ""
local before_empty_tasks = #tasks
start_test(false)
assert(with_backend_calls > 0, "空地址未经过 withBackend 守卫")
assert(#reports == 1 and reports[1].ok == false and reports[1].full == "还没有设置后端地址",
    "空地址结论不正确")
assert(show_info == 1, "空地址提示次数应为 1（实际 " .. tostring(show_info) .. "）")
assert(#tasks == before_empty_tasks, "空地址不应启动后台任务")

print("today_behavior_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && XREAD_TMPDIR="$TMPD" /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "今日改动行为回归单测未通过"

case_finish