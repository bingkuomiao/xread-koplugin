-- xread/net/async_http.lua 非阻塞 HTTP GET（fork 子进程 + 文件轮询）；支持取消在途子进程。
local Safe = require("xread.core.err").scope("asynchttp")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local Subproc = require("xread.core.subproc")
local Async = {}
Async.DEFAULT_TIMEOUT = 20
local MAX_RESP_BYTES = 16 * 1024 * 1024
local function capped_sink(chunks)
    local total, overflow = 0, false
    local function sink(chunk)
        if not chunk then return 1 end
        total = total + #chunk
        if total > MAX_RESP_BYTES then overflow = true; return nil, "response too large" end
        chunks[#chunks + 1] = chunk
        return 1
    end
    return sink, function() return overflow end
end
local LC
function Async.set_lifecycle(lc) LC = lc end
local function childFetch(path, url, tt)
    local ok, err_id, err_text = Safe.safe(function()
        local Net = require("xread.net.api")
        local chunks = {}
        local sink, over = capped_sink(chunks)
        local ok_req, code, _, req_err = Net.request({
            url = url, method = "GET", headers = { ["Accept"] = "application/json" },
            sink = sink,
        }, tt)
        if over() then
            Subproc.write(path, "ERR 响应超过上限")
            return
        end
        if not ok_req then
            Subproc.write(path, "ERR " .. tostring(req_err or "网络错误"):gsub("[\r\n]+", " "))
            return
        end
        Subproc.write(path, "OK\n" .. tostring(tonumber(code) or 0) .. "\n" .. table.concat(chunks))
    end)
    if not ok then Subproc.write(path, "ERR " .. tostring(err_text or err_id):gsub("[\r\n]+", " ")) end
end

function Async.cancel(req)
    if not req or type(req._cancel) ~= "function" then return end
    req._cancel()
end
function Async.get(url, opts, callback)
    opts = opts or {}
    local timeout = tonumber(opts.timeout) or Async.DEFAULT_TIMEOUT
    local scope = LC and LC.require(opts.scope, "async_http.get") or opts.scope
    local done, req, entry, watch_stop = false, {}, nil, nil
    if (LC and not scope) or (scope and not scope.alive) then
        req.cancelled, done = true, true
        return req
    end
    local function detach_lifecycle()
        if entry then
            local e = entry
            entry = nil
            e.done = true
            e.fn = nil
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(e) end
        end
        if watch_stop then
            local s = watch_stop
            watch_stop = nil
            s()
        end
    end
    local function next_tick(fn)
        if LC and scope then return LC.next_tick(fn, scope) end
        return Safe.next_tick(fn, scope)
    end
    local function finish(err, code, body)
        if done then return end
        done = true
        detach_lifecycle()
        if Async._active == req then Async._active = nil end
        if req.cancelled or (scope and not scope.alive) then return end
        if not callback then return end
        if LC and scope then callback = LC.bind(scope, callback) end
        local ok_cb, e = Safe.safe(callback, err, code, body)
        if not ok_cb then logger.warn("xread async_http callback error:", tostring(e)) end
    end
    req._cancel = function()
        if done then return end
        req.cancelled = true
        done = true
        detach_lifecycle()
        if Async._active == req then Async._active = nil end
    end
    if type(url) ~= "string" or url == "" then
        next_tick(function() finish("地址为空") end)
        return req
    end
    local ok_ffi, ffiutil = Safe.probe(require, "ffi/util")
    if not ok_ffi or type(ffiutil) ~= "table" or type(ffiutil.runInSubProcess) ~= "function" then
        local t = math.min(timeout, 3)
        local ok_req, code_or_err, body
        Safe.safe(function()
            local Net = require("xread.net.api")
            local chunks = {}
            local sink, over = capped_sink(chunks)
            local okr, code, _, req_err = Net.request({
                url = url, method = "GET", headers = { ["Accept"] = "application/json" },
                sink = sink,
            }, t)
            if over() then ok_req, code_or_err = false, "响应超过上限"
            elseif okr then ok_req, code_or_err, body = true, code, table.concat(chunks)
            else ok_req, code_or_err = false, tostring(req_err or "网络错误") end
        end)
        if ok_req then next_tick(function() finish(nil, code_or_err, body or "") end)
        else next_tick(function() finish(tostring(code_or_err or "连接超时")) end) end
        return req
    end
    local path = Subproc.tmpPath("http")
    local pid = Subproc.start{
        path = path, log_tag = "async_http",
        child = function() childFetch(path, url, timeout) end,
    }
    if not pid then
        next_tick(function() finish("无法启动请求进程") end)
        return req
    end
    req.pid, req.path, Async._active = pid, path, req
    req._cancel = function()
        if done then return end
        req.cancelled = true
        done = true
        detach_lifecycle()
        if Async._active == req then Async._active = nil end
        Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
        Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
        Safe.safe(function() os.remove(path) end)
    end
    if scope then
        if LC and type(LC.add_cleanup) == "function" then
            entry = LC.add_cleanup(scope, function() Async.cancel(req) end)
        else
            entry = { done = false, scope = scope, fn = function() Async.cancel(req) end }
            scope._cleanups = scope._cleanups or {}
            scope._cleanups[#scope._cleanups + 1] = entry
        end
    end
    watch_stop = Subproc.watch(pid, {
        path = path, interval = .15, first = .1, timeout = timeout + 2, scope = scope,
        exit_reason = "请求进程无响应", timeout_reason = "连接超时",
        on_result = function(text)
            if text:sub(1, 2) == "OK" then
                local code, body = text:match("OK\n(%d+)\n(.*)")
                finish(nil, tonumber(code) or 0, body or "")
            else finish((text:gsub("^ERR%s*", ""))) end
        end,
        on_fail = function(reason) finish(reason) end,
    })
    return req
end
return Async