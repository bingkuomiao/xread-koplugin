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
local Subproc = require("xread.core.subproc")
local ltn12 = require("ltn12")

local Async = {}

Async.DEFAULT_TIMEOUT = 20

-- 子进程里执行：只碰 socket / 文件
local function childFetch(path, url, tt)
    local ok, err_id, err_text = Safe.safe(function()
        local Net = require("xread.net.api")
        local chunks = {}
        local ok_req, code, _, req_err = Net.request({
            url = url,
            method = "GET",
            headers = { ["Accept"] = "application/json" },
            sink = ltn12.sink.table(chunks),
        }, tt)
        if not ok_req then
            -- 0.7.61：Net.request 失败时第二个返回值 code 为 nil，真正原因在第 4 个返回值；
            -- 旧写法只取两个值，把 tostring(nil)="nil" 写进结果文件并抛出 EX0001。
            Subproc.write(path, "ERR " .. tostring(req_err or "网络错误"):gsub("[\r\n]+", " "))
            return
        end
        Subproc.write(path, "OK\n" .. tostring(tonumber(code) or 0) .. "\n" .. table.concat(chunks))
    end)
    if not ok then
        -- 0.7.19：与 backend_probe 同一坑——第二个返回值是 E 号，第三个才是人话。
        -- 旧写法把 E 号写进结果文件，「关于本机 → 后端版本」就会显示「未获取到（EX0001）」。
        Subproc.write(path, "ERR " .. tostring(err_text or err_id):gsub("[\r\n]+", " "))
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
            local okr, code, _, req_err = Net.request({
                url = url, method = "GET",
                headers = { ["Accept"] = "application/json" },
                sink = ltn12.sink.table(chunks),
            }, t)
            if okr then
                ok_req, code_or_err, body = true, code, table.concat(chunks)
            else
                ok_req, code_or_err = false, tostring(req_err or "网络错误")
            end
        end)
        if ok_req then
            UIManager:nextTick(function() finish(nil, code_or_err, body or "") end)
        else
            UIManager:nextTick(function() finish(tostring(code_or_err or "连接超时")) end)
        end
        return
    end

    local path = Subproc.tmpPath("http")
    local pid = Subproc.start{
        path = path, log_tag = "async_http",
        child = function() childFetch(path, url, timeout) end,
    }
    if not pid then
        UIManager:nextTick(function() finish("无法启动请求进程") end)
        return
    end

    Subproc.watch(pid, {
        path = path, interval = .15, first = .1, timeout = timeout + 2,
        exit_reason = "请求进程无响应", timeout_reason = "连接超时",
        on_result = function(text)
            if text:sub(1, 2) == "OK" then
                local code, body = text:match("OK\n(%d+)\n(.*)")
                finish(nil, tonumber(code) or 0, body or "")
            else
                finish((text:gsub("^ERR%s*", "")))
            end
        end,
        on_fail = function(reason) finish(reason) end,
    })
end

return Async