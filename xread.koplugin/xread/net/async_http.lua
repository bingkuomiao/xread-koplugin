-- xread/net/async_http.lua 非阻塞 HTTP GET（fork 子进程 + 文件轮询），用于「一次请求可能慢到十几秒」的场景。  为什么需要它：
--   后端的 /reader3/getVersionUpdate 在「更新缓存为空」时会同步去 GitHub 查最新版，
--   外网不通时后端要等自己的 REQUEST_TIMEOUT_SECS（默认 15s）才返回，
--   实测 15.6s 才拿到 currentVersion。这个请求如果跑在 UI 线程上，整机就冻 15 秒； 而主线程给 2.5s/4s 超时又会把本来拿得到的版本判成「未知」。 
-- 做法与 backend_probe 一致：fork 子进程用 xread/http_client 发请求（子进程里
-- socket 超时是独立副本，不污染主线程），结果写到临时文件，主线程每 150ms 轮询。 - 子进程只碰 socket / 文件，绝不碰 UI；
--   - 没有 ffi/util（runInSubProcess 不可用）时退化成一次短超时同步请求， 宁可给「连接超时」也不冻结 UI。 
-- 结果文件格式：第一行 "OK" / "ERR <原因>"；OK 时第二行是 HTTP 状态码，其余是响应体。

local Safe = require("xread.core.err").scope("asynchttp")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local Poll = require("xread.core.poll")
local ltn12 = require("ltn12")

local Async = {}

Async.DEFAULT_TIMEOUT = 20

local seq = 0

local function tmpPath()
    seq = seq + 1
    local dir = os.getenv("TMPDIR")
    if not dir or dir == "" then dir = "/tmp" end
    return string.format("%s/xread_http_%d_%d.txt", dir, os.time(), seq)
end

local function writeResult(path, text)
    local f = io.open(path, "w")
    if f then
        f:write(text)
        f:close()
    end
end

-- 子进程里执行：只碰 socket / 文件
local function childFetch(path, url, tt)
    local ok, err_id, err_text = Safe.safe(function()
        local Net = require("xread.net.api")
        local chunks = {}
        local ok_req, code = Net.request({
            url = url,
            method = "GET",
            headers = { ["Accept"] = "application/json" },
            sink = ltn12.sink.table(chunks),
        }, tt)
        if not ok_req then error(tostring(code), 0) end
        writeResult(path, "OK\n" .. tostring(tonumber(code) or 0) .. "\n" .. table.concat(chunks))
    end)
    if not ok then
        -- 0.7.19：与 backend_probe 同一坑——第二个返回值是 E 号，第三个才是人话。
        -- 旧写法把 E 号写进结果文件，「关于本机 → 后端版本」就会显示「未获取到（EX0001）」。
        writeResult(path, "ERR " .. tostring(err_text or err_id):gsub("[\r\n]+", " "))
    end
end

--- 发起一次非阻塞 GET
-- @param url string 完整地址（含 token 等 query） @param opts table { timeout=秒 } 默认 20
-- @param callback function(err, code, body) err 非 nil 表示网络层失败；在主线程调用
function Async.get(url, opts, callback)
    opts = opts or {}
    local timeout = tonumber(opts.timeout) or Async.DEFAULT_TIMEOUT
    local done = false

    local function finish(err, code, body)
        if done then return end
        done = true
        if not callback then return end
        local ok_cb, e = Safe.safe(callback, err, code, body)
        if not ok_cb then logger.warn("xread async_http callback error:", tostring(e)) end
    end

    if type(url) ~= "string" or url == "" then
        UIManager:nextTick(function() finish("地址为空") end)
        return
    end

    local ok_ffi, ffiutil = Safe.probe(require, "ffi/util")
    if not ok_ffi or type(ffiutil) ~= "table" or type(ffiutil.runInSubProcess) ~= "function" then
        -- 退化：一次短超时同步请求（最多 3s），保证有结论
        local t = math.min(timeout, 3)
        local ok_req, code_or_err, body
        Safe.safe(function()
            local Net = require("xread.net.api")
            local chunks = {}
            local okr, code = Net.request({
                url = url, method = "GET",
                headers = { ["Accept"] = "application/json" },
                sink = ltn12.sink.table(chunks),
            }, t)
            if okr then
                ok_req, code_or_err, body = true, code, table.concat(chunks)
            else
                ok_req, code_or_err = false, tostring(code)
            end
        end)
        if ok_req then
            UIManager:nextTick(function() finish(nil, code_or_err, body or "") end)
        else
            UIManager:nextTick(function() finish(tostring(code_or_err or "连接超时")) end)
        end
        return
    end

    local path = tmpPath()
    local ok_run, pid = Safe.safe(ffiutil.runInSubProcess, function() childFetch(path, url, timeout) end)
    if not ok_run or type(pid) ~= "number" then
        logger.warn("xread async_http fork failed:", tostring(pid))
        UIManager:nextTick(function() finish("无法启动请求进程") end)
        return
    end

    local ok_socket, socket = Safe.probe(require, "socket")
    local function nowSec()
        if ok_socket and socket and socket.gettime then return socket.gettime() end
        return os.time()
    end
    local t0 = nowSec()
    local deadline = timeout + 2

    Poll.every(0.15, function()
        if done then return false end
        local f = io.open(path, "r")
        if f then
            local text = f:read("*a") or ""
            f:close()
            Safe.probe(os.remove, path)
            Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
            if text:sub(1, 2) == "OK" then
                local code, body = text:match("OK\n(%d+)\n(.*)")
                finish(nil, tonumber(code) or 0, body or "")
            else
                finish((text:gsub("^ERR%s*", "")))
            end
            return false
        end
        local alive = true
        Safe.safe(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
        if not alive then
            Safe.probe(os.remove, path)
            finish("请求进程无响应")
            return false
        end
        if nowSec() - t0 > deadline then
            Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
            Safe.safe(function() ffiutil.isSubProcessDone(pid, false) end)
            Safe.probe(os.remove, path)
            finish("连接超时")
            return false
        end
        return true
    end, 0.1)
end

return Async
