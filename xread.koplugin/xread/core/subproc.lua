local Err = require("xread.core.err")
local Poll = require("xread.core.poll")
local logger = require("logger")
local ffiutil = require("ffi/util")
local M = {}
local seq = 0
local LC
function M.set_lifecycle(lc) LC = lc end
local function resolve(scope, tag)
    if LC then return LC.require(scope, tag or "subproc") end
    if scope and scope.alive then return scope end
    if scope == nil then return nil end
end
local function bind_cb(scope, fn)
    if LC and type(fn) == "function" then return LC.bind(scope, fn) end
    return fn
end
local function nowSec()
    local ok, socket = Err.probe("misc", "subproc.clock", require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.time()
end
function M.available()
    return type(ffiutil) == "table"
        and type(ffiutil.runInSubProcess) == "function"
        and type(ffiutil.isSubProcessDone) == "function"
end
function M.tmpPath(prefix, ext)
    seq = seq + 1
    local dir = os.getenv("TMPDIR")
    if not dir or dir == "" then dir = "/tmp" end
    return string.format("%s/xread_%s_%d_%d.%s", dir, tostring(prefix or "tmp"),
        os.time(), seq, tostring(ext or "txt"))
end
function M.read(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a") or ""
    f:close()
    return text
end
function M.write(path, text)
    seq = seq + 1
    local tmp = string.format("%s.tmp.%d.%d", tostring(path), os.time(), seq)
    local f = io.open(tmp, "w")
    if not f then return false end
    local ok = f:write(tostring(text or ""))
    local okc = f:close()
    if not ok or not okc or os.rename(tmp, path) == nil then
        os.remove(tmp)
        return false
    end
    return true
end
function M.writeAtomic(path, text)
    return M.write(path, text)
end
function M.start(opts)
    if not M.available() then return nil, "unavailable" end
    local ok, pid = Err.safe("misc", "subproc.fork", nil, ffiutil.runInSubProcess, function()
        M.in_child = true
        opts.child(opts.path)
    end, false)
    if not ok or type(pid) ~= "number" then
        logger.warn("[XRead][Subproc] fork failed", tostring(opts.log_tag or ""), tostring(pid))
        return nil, "fork failed"
    end
    return pid
end
local function detach_entry(scope, entry)
    if not entry then return end
    entry.done = true
    if LC and type(LC.remove_cleanup) == "function" then
        LC.remove_cleanup(entry)
    elseif scope and type(scope._cleanups) == "table" then
        for i = #scope._cleanups, 1, -1 do
            if scope._cleanups[i] == entry then table.remove(scope._cleanups, i) end
        end
        entry.scope = nil
    end
end
local function remove_paths(path, extra_paths)
    if path then Err.probe("misc", "subproc.remove_path", os.remove, path) end
    if type(extra_paths) == "table" then
        for _i, p in ipairs(extra_paths) do
            if p then Err.probe("misc", "subproc.remove_extra", os.remove, p) end
        end
    end
end
local function bind_cleanup(scope, pid, path, extra_paths)
    scope = resolve(scope)
    if LC and (not scope or not scope.alive) then
        Err.probe("misc", "subproc.orphan_kill", ffiutil.terminateSubProcess, pid)
        Err.probe("misc", "subproc.orphan_reap", function() ffiutil.isSubProcessDone(pid, true) end)
        remove_paths(path, extra_paths)
        return nil
    end
    if not scope or not scope.alive then return nil end
    local entry = { done = false, scope = scope, fn = function()
        Err.probe("misc", "subproc.scope_kill", ffiutil.terminateSubProcess, pid)
        Err.probe("misc", "subproc.scope_reap", function() ffiutil.isSubProcessDone(pid, true) end)
        remove_paths(path, extra_paths)
    end }
    scope._cleanups = scope._cleanups or {}
    scope._cleanups[#scope._cleanups + 1] = entry
    return entry
end
function M.track(pid, path, scope)
    if type(pid) ~= "number" then return nil end
    scope = resolve(scope, "subproc.track")
    return bind_cleanup(scope, pid, path)
end
function M.watchPid(pid, opts)
    opts = opts or {}
    local scope = resolve(opts.scope, "subproc.watchPid")
    if (LC and not scope) or (scope and not scope.alive) then
        bind_cleanup(scope, pid, opts.path, opts.extra_paths)
        return
    end
    local entry = bind_cleanup(scope, pid, opts.path, opts.extra_paths)
    local on_done = bind_cb(scope, opts.on_done)
    local interval = tonumber(opts.interval) or 0.5
    local max_tries, tries = tonumber(opts.max_tries) or 20, 0
    local stop_poll
    local function finish()
        detach_entry(scope, entry)
        entry = nil
        if stop_poll then local s = stop_poll; stop_poll = nil; s() end
        return false
    end
    stop_poll = Poll.every(interval, function()
        tries = tries + 1
        local done = false
        Err.probe("net", "net.poll", function() done = ffiutil.isSubProcessDone(pid, false) end)
        if done or tries >= max_tries then
            if done then Err.probe("net", "net.reap", function() ffiutil.isSubProcessDone(pid, true) end)
            else
                Err.probe("net", "net.kill", ffiutil.terminateSubProcess, pid)
                Err.probe("net", "net.reap2", function() ffiutil.isSubProcessDone(pid, true) end)
            end
            finish()
            if type(on_done) == "function" then Err.safe("net", "net.done", nil, on_done) end
            return false
        end
        return true
    end, opts.first or interval, scope)
    return finish
end
function M.client_task(plugin, tag, fn, on_done, opts)
    opts = opts or {}
    if type(fn) ~= "function" then return nil, "no task" end
    if not M.available() then return nil, "unavailable" end
    local Json = package.loaded["xread.core.json"] or require("xread.core." .. "json")
    local path = opts.path or M.tmpPath("cjob", "json")
    local prog_path = opts.progress_path or (path .. ".prog")
    local scope = resolve(opts.scope, "subproc.client_task")
    if LC and not scope then scope = LC.current("app") or LC.app() end
    local cc, JsonRef, SubprocRef = plugin and plugin.client, Json, M
    if type(cc) ~= "table" then return nil, "no client" end
    local task = { cancelled = false, finished = false, path = path }
    local child_clone = function(src)
        local copy = {}
        for k, v in pairs(src) do
            if k ~= "auth_sink" and k ~= "on_progress_stale" and k ~= "_reauthorizing" then copy[k] = v end
        end
        if getmetatable(src) then setmetatable(copy, getmetatable(src)) end
        return copy
    end
    local pid, ferr = M.start{
        path = path, log_tag = tag, child = function()
            local client = child_clone(cc)
            local progress = function(done, total, label)
                local text = JsonRef.encode({ done = tonumber(done) or 0,
                    total = tonumber(total) or 0, label = tostring(label or "") })
                local tmp = prog_path .. ".tmp"
                local f = io.open(tmp, "w")
                if not f then return end
                local okw = f:write(text)
                local okc = f:close()
                if not (okw and okc and os.rename(tmp, prog_path)) then
                    Err.probe("misc", "cjob.pw", os.remove, tmp)
                end
            end
            local ok, data, err = Err.safe_text("net", "cjob.fn", nil, fn, client, progress)
            local payload
            if ok then payload = { ok = data ~= nil, data = data,
                err = (data == nil and err ~= nil) and tostring(err) or nil }
            else payload = { ok = false, err = tostring(data) } end
            local ok_enc, text = Err.safe_text("net", "cjob.enc", nil, JsonRef.encode, payload)
            SubprocRef.writeAtomic(path, ok_enc and text or '{"ok":false,"err":"encode failed"}')
        end,
    }
    if not pid then
        M.writeAtomic(path, Json.encode({ ok = false, err = tostring(ferr or "fork failed") }))
        return nil, ferr
    end
    task.pid = pid
    local last_prog = ""
    local function cleanup()
        Err.probe("misc", "cjob.rm", os.remove, path)
        Err.probe("misc", "cjob.rmp", os.remove, prog_path)
        Err.probe("misc", "cjob.rmpt", os.remove, prog_path .. ".tmp")
    end
    local function finish(ok, data, err)
        if task.finished then return end
        task.finished = true
        cleanup()
        if type(on_done) == "function" then Err.safe("net", "cjob.done", nil, on_done, ok, data, err) end
    end
    task.cancel = function()
        if task.finished or task.cancelled then return end
        task.cancelled = true
        Err.probe("misc", "cjob.kill", ffiutil.terminateSubProcess, pid)
        Err.probe("misc", "cjob.reap", function() ffiutil.isSubProcessDone(pid, true) end)
        finish(false, nil, opts.cancel_reason or "已取消")
    end
    task.abort = task.cancel
    M.watch(pid, {
        scope = scope, path = path, extra_paths = { prog_path, prog_path .. ".tmp" },
        timeout = opts.timeout or 30, interval = opts.interval or 0.15,
        on_poll = function()
            if task.cancelled or task.finished then return false end
            local text = M.read(prog_path)
            if text and text ~= last_prog then
                last_prog = text
                local okj, prog = Err.probe("net", "cjob.progress", Json.decode, text)
                if okj and type(prog) == "table" and type(opts.on_progress) == "function" then
                    Err.safe("net", "cjob.progress", nil, opts.on_progress,
                        tonumber(prog.done) or 0, tonumber(prog.total) or 0,
                        tostring(prog.label or ""))
                end
            end
            return true
        end,
        on_result = function(text)
            local okj, payload = Err.probe("net", "cjob.result", Json.decode, text)
            if not okj or type(payload) ~= "table" then
                finish(false, nil, "结果解析失败")
            else
                finish(payload.ok == true, payload.data, payload.err)
            end
        end,
        on_fail = function(reason, kind)
            if task.cancelled then finish(false, nil, "已取消")
            elseif kind == "timeout" then finish(false, nil, opts.timeout_reason or "超时")
            else finish(false, nil, reason or "子进程失败") end
        end,
    })
    return task
end
function M.watch(pid, opts)
    opts = opts or {}
    local scope = resolve(opts.scope, "subproc.watch")
    if (LC and not scope) or (scope and not scope.alive) then
        bind_cleanup(scope, pid, opts.path, opts.extra_paths)
        return
    end
    local entry = bind_cleanup(scope, pid, opts.path, opts.extra_paths)
    local on_poll = bind_cb(scope, opts.on_poll)
    local on_result = bind_cb(scope, opts.on_result)
    local on_fail = bind_cb(scope, opts.on_fail)
    local interval = tonumber(opts.interval) or 0.15
    local timeout = tonumber(opts.timeout) or 25
    local t0 = nowSec()
    local stop_poll
    local function cancel_watch(need_reap)
        detach_entry(scope, entry)
        entry = nil
        if stop_poll then local s = stop_poll; stop_poll = nil; s() end
        if need_reap then
            Err.probe("misc", "subproc.stop_kill", ffiutil.terminateSubProcess, pid)
            Err.probe("misc", "subproc.stop_reap", function() ffiutil.isSubProcessDone(pid, true) end)
            if opts.path then Err.probe("misc", "subproc.stop_remove", os.remove, opts.path) end
        end
        return false
    end
    local function finish_poll() return cancel_watch(false) end
    stop_poll = Poll.every(interval, function()
        if on_poll then
            local okp, cont = Err.safe("misc", "subproc.on_poll", nil, on_poll)
            if not okp or cont == false then return cancel_watch(true) end
        end
        local text = M.read(opts.path)
        if text ~= nil then
            Err.probe("misc", "subproc.remove", os.remove, opts.path)
            Err.probe("misc", "subproc.reap", function() ffiutil.isSubProcessDone(pid, true) end)
            finish_poll()
            if on_result then on_result(text) end
            return false
        end
        local alive = true
        Err.probe("misc", "subproc.alive", function() alive = not ffiutil.isSubProcessDone(pid, false) end)
        if not alive then
            Err.probe("misc", "subproc.reap3", function() ffiutil.isSubProcessDone(pid, true) end)
            Err.probe("misc", "subproc.remove", os.remove, opts.path)
            finish_poll()
            if on_fail then on_fail(opts.exit_reason or "进程无响应", "exit") end
            return false
        end
        if nowSec() - t0 > timeout then
            Err.probe("misc", "subproc.kill", ffiutil.terminateSubProcess, pid)
            Err.probe("misc", "subproc.reap2", function() ffiutil.isSubProcessDone(pid, true) end)
            Err.probe("misc", "subproc.remove", os.remove, opts.path)
            finish_poll()
            if on_fail then on_fail(opts.timeout_reason or "连接超时", "timeout") end
            return false
        end
        return true
    end, opts.first or interval, scope)
    return cancel_watch
end
return M
-- xread/core/subproc.lua — 子进程任务公共骨架：临时文件、结果读写、fork 与结果轮询。
-- 供更新检查/安装、诊断导出、后端探活、异步 HTTP、简介补全与云端进度等场景共用，
-- 避免每处重复实现 tmpPath / writeResult / isSubProcessDone / 超时清理。
--- track(pid, path, scope)：把直接 fork 的子进程登记到生命周期 scope；关闭时终止/回收/清临时文件。
-- 只等待 pid 退出的轻量轮询：供不写结果文件的后台任务复用；超时 kill 并回调 on_done。
