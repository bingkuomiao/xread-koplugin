-- xread/core/subproc.lua — 子进程任务公共骨架：临时文件、结果读写、fork 与结果轮询。
-- 供更新检查/安装、诊断导出、后端探活、异步 HTTP、简介补全与云端进度等场景共用，
-- 避免每处重复实现 tmpPath / writeResult / isSubProcessDone / 超时清理。
local Err = require("xread.core.err")
local Poll = require("xread.core.poll")
local logger = require("logger")
local ffiutil = require("ffi/util")

local M = {}
local seq = 0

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
    local f = io.open(path, "w")
    if not f then return false end
    f:write(tostring(text or ""))
    f:close()
    return true
end

function M.writeAtomic(path, text)
    local tmp = path .. ".tmp"
    if not M.write(tmp, text) then return false end
    return os.rename(tmp, path) ~= nil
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

-- 只等待 pid 退出的轻量轮询：供不写结果文件的后台任务复用；超时 kill 并回调 on_done。
function M.watchPid(pid, opts)
    opts = opts or {}
    local interval = tonumber(opts.interval) or 0.5
    local max_tries, tries = tonumber(opts.max_tries) or 20, 0
    Poll.every(interval, function()
        tries = tries + 1
        local done = false
        Err.probe("net", "net.poll", function() done = ffiutil.isSubProcessDone(pid, false) end)
        if done or tries >= max_tries then
            if not done then Err.probe("net", "net.kill", ffiutil.terminateSubProcess, pid) end
            if type(opts.on_done) == "function" then Err.safe("net", "net.done", nil, opts.on_done) end
            return false
        end
        return true
    end, opts.first or interval)
end

function M.watch(pid, opts)
    local interval = tonumber(opts.interval) or 0.15
    local timeout = tonumber(opts.timeout) or 25
    local t0 = nowSec()
    Poll.every(interval, function()
        if opts.on_poll and opts.on_poll() == false then return false end
        local text = M.read(opts.path)
        if text ~= nil then
            Err.probe("misc", "subproc.remove", os.remove, opts.path)
            Err.probe("misc", "subproc.reap", function() ffiutil.isSubProcessDone(pid, true) end)
            opts.on_result(text)
            return false
        end
        local alive = true
        Err.probe("misc", "subproc.alive", function() alive = not ffiutil.isSubProcessDone(pid, false) end)
        if not alive then
            Err.probe("misc", "subproc.remove", os.remove, opts.path)
            if opts.on_fail then opts.on_fail(opts.exit_reason or "进程无响应", "exit") end
            return false
        end
        if nowSec() - t0 > timeout then
            Err.probe("misc", "subproc.kill", ffiutil.terminateSubProcess, pid)
            Err.probe("misc", "subproc.reap2", function() ffiutil.isSubProcessDone(pid, false) end)
            Err.probe("misc", "subproc.remove", os.remove, opts.path)
            if opts.on_fail then opts.on_fail(opts.timeout_reason or "连接超时", "timeout") end
            return false
        end
        return true
    end, opts.first or interval)
end

return M
