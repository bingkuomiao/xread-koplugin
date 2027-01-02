-- xread/net/backend_probe.lua 后端可达性快速探测（非阻塞）。  为什么需要它： 菜单/首页里的网络入口（我的首页、我的书架、测试连接、更新、进书……）
-- 都是在 UI 线程上同步发 HTTP 的。地址填错或后端没起时，luasocket 会一直 卡到超时（12s×N 次重试），整机 UI 冻结、点击无响应，而且**没有任何提示**， 用户只能以为「插件坏了」。
-- 做法：fork 子进程做一次 TCP connect（超时 2.5s），结果写到临时文件， 主线程每 120ms 轮询文件。探测期间 UI 完全可交互，失败立刻能提示原因。
-- 探测只用于「快速失败」：探测通过后业务流程照旧在主线程跑（此时后端已确认 可达，通常几百毫秒内返回）。  兼容：ffi/util 不可用（极老的裁剪版）时退化为 2s 的同步探测， 仍然比原来的 12s×N 短，且一定有结论返回。
local Safe = require("xread.core.err").scope("backendprobe")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local Subproc = require("xread.core.subproc")
local Probe = {}
Probe.DEFAULT_TIMEOUT = 2.5
--- 失败原因是否属于本机网络/链路不可达（EHOSTUNREACH / ENETUNREACH）。
--- Kindle 唤醒后 Wi-Fi 尚未就绪、或空闲后联网栈断开时，socket 返回
--- Host/Network is unreachable；这类失败不能当作后端服务异常去冷却 25s。
--- 注意：同网段后端主机关机也可能返回 EHOSTUNREACH，所以调用方只用来区分
--- 「链路类失败」与「服务类失败」，提示文案不要把後端说成故障。
function Probe.is_local_net_error(reason)
    local s = tostring(reason or ""):lower()
    return s:find("主机不可达", 1, true) ~= nil
        or s:find("网络不可达", 1, true) ~= nil
        or s:find("unreachable", 1, true) ~= nil
        or s:find("no route to host", 1, true) ~= nil
        or s:find("ehostunreach", 1, true) ~= nil
        or s:find("enetunreach", 1, true) ~= nil
end
--- 从 "http://1.2.3.4:7777" 之类的地址里取 host / port
-- 支持带 scheme、带路径、带尾斜杠、IPv6 方括号写法。
-- @return host(string|nil), port(number)
function Probe.parse(address)
    local addr = tostring(address or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if addr == "" then return nil, 80 end
    local scheme, rest = addr:match("^(%a[%w+.-]*)://(.+)$")
    if scheme then scheme = scheme:lower() end
    if not rest then rest = addr end
    rest = rest:gsub("[/?#].*$", "")
    local host, port
    host, port = rest:match("^%[([^%]]+)%]:(%d+)$")
    if not host then host = rest:match("^%[([^%]]+)%]$") end
    if not host then host, port = rest:match("^([^:/]+):(%d+)$") end
    if not host then host = rest:match("^([^:/]+)$") end
    if not host or host == "" then return nil, 80 end
    local default_port = (scheme == "https") and 443 or 80
    return host, tonumber(port) or default_port
end
-- 子进程里执行：只碰 socket / 文件，绝不碰 UI。
local function childProbe(path, host, port, timeout)
    local result = "OK"
    local ok, err, err_text = Safe.safe(function()
        local Net = require("xread.net.api")
        local okc, cerr = Net.tcp_probe(host, port, timeout)
        if not okc then error(tostring(cerr or "connect failed"), 0) end
    end)
    if not ok then
        -- 旧写法把 E 号写进结果文件，测试管理页的状态行就只剩「连接失败：EX0004」。
        result = "ERR " .. tostring(err_text or err):gsub("[\r\n]+", " ")
    end
    Subproc.write(path, result)
end
--- 非阻塞探测
-- @param address string 后端地址（http://host:port） @param timeout number 探测超时秒数（默认 2.5）
-- @param callback function(ok:boolean, reason:string) 结果回调（一定在主线程）
function Probe.check(address, timeout, callback, scope)
    timeout = tonumber(timeout) or Probe.DEFAULT_TIMEOUT
    local host, port = Probe.parse(address)
    local done = false
    local function finish(ok, reason)
        if done then return end
        done = true
        if callback then
            local ok_cb, err = Safe.safe(callback, ok, tostring(reason or ""))
            if not ok_cb then logger.warn("xread probe callback error:", tostring(err)) end
        end
    end
    if not host or host == "" then
        Safe.next_tick(function() finish(false, "地址为空") end, scope)
        return
    end
    local ok_ffi, ffiutil = Safe.probe(require, "ffi/util")
    if not ok_ffi or type(ffiutil) ~= "table" or type(ffiutil.runInSubProcess) ~= "function" then
        -- 退化路径：同步探测（2s 上限），保证有结论
        local ok, err, err_text = Safe.safe(function()
            local socket = require("socket")
            local tcp = socket.tcp()
            tcp:settimeout(math.min(timeout, 2))
            local okc, cerr = tcp:connect(host, port)
            Safe.safe(function() tcp:close() end)
            if not okc then error(tostring(cerr or "connect failed")) end
        end)
        finish(ok, ok and "" or tostring(err_text or err))
        return
    end
    local path = Subproc.tmpPath("probe")
    local pid = Subproc.start{
        path = path, log_tag = "probe",
        child = function() childProbe(path, host, port, timeout) end,
    }
    if not pid then
        -- fork 失败：不能退回同步（可能再次冻结），直接给出结论让调用方提示
        Safe.next_tick(function() finish(false, "无法启动探测进程") end, scope)
        return
    end
    Subproc.watch(pid, {
        scope = scope,
        path = path, interval = .12, first = .1, timeout = timeout + 1.2,
        exit_reason = "探测进程无响应", timeout_reason = "连接超时",
        on_result = function(text)
            if text:sub(1, 2) == "OK" then finish(true, "")
            else finish(false, (text:gsub("^ERR%s*", ""))) end
        end,
        on_fail = function(reason) finish(false, reason) end,
    })
end
return Probe
