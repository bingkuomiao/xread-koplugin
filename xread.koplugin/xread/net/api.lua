-- xread/net/api.lua
-- 网络访问唯一入口（0.6.212 / A4）。
--
-- 背景：client / async_http / backend_probe / updater / cover_cache / diag 各自
-- require xread/http_client 或 socket，超时、返回值和错误文案各写一遍。底层
-- http_client 只保证「临时超时 + 必定恢复」，上层仍应只认一张请求契约。
--
-- 本模块只做三件事：
--   1) request：把 socket.http 风格的 request 表交给 http_client，并保留 mock 能力
--      （每次调用才 require http_client，不缓存模块表）；
--   2) get/post：常用方法收口，返回 ok, code, body, err/headers；
--   3) tcp_probe：探活用的同步 TCP connect，只允许子进程调用（不碰 UI）。
-- 不接管重试、鉴权、JSON 解析；这些仍归 client / updater 的业务层。
local ltn12 = require("ltn12")

local Api = {}

Api.DEFAULT_TIMEOUT = 12

local function http_client()
    -- 动态取，保证测试替换 package.loaded["xread.net.http_client"] 后立即生效。
    return require("xread.net.http_client")
end

--- 发起任意 socket.http 请求。
--- @return ok(boolean), code(number|nil), headers(table|nil), err(string|nil)
function Api.request(req, timeout)
    return http_client().request(req, timeout)
end

--- GET 到字符串。
--- @param opts table { headers=table, timeout=number }
--- @return ok, code, body, err_or_headers
function Api.get(url, opts)
    opts = opts or {}
    local chunks = {}
    local ok, code, headers, err = Api.request({
        url = url,
        method = "GET",
        headers = opts.headers,
        sink = ltn12.sink.table(chunks),
    }, opts.timeout or Api.DEFAULT_TIMEOUT)
    local body = table.concat(chunks)
    if not ok then return false, nil, body, tostring(err or body or "网络错误") end
    return true, tonumber(code) or 0, body, headers
end

--- POST 字符串到字符串。
--- @param opts table { headers=table, timeout=number }
function Api.post(url, body, opts)
    opts = opts or {}
    body = tostring(body or "")
    local chunks = {}
    local ok, code, headers, err = Api.request({
        url = url,
        method = "POST",
        source = ltn12.source.string(body),
        headers = opts.headers,
        sink = ltn12.sink.table(chunks),
    }, opts.timeout or Api.DEFAULT_TIMEOUT)
    local out = table.concat(chunks)
    if not ok then return false, nil, out, tostring(err or out or "网络错误") end
    return true, tonumber(code) or 0, out, headers
end

local function map_socket_err(err)
    local msg = tostring(err or "connect failed")
    if msg:find("timeout", 1, true) then return "连接超时" end
    if msg:find("refused", 1, true) then return "连接被拒绝" end
    if msg:find("unreachable", 1, true) then return "主机不可达" end
    if msg:find("name or service", 1, true) or msg:find("host not found", 1, true) then
        return "无法解析主机名"
    end
    -- 0.7.19：WSL1/部分内核在目标端口没有监听时给的是 ENOTCONN
    -- （Transport endpoint is not connected），既不是 refused 也不是 timeout，
    -- 之前会把这句英文原样甩到状态行。文案要带可读原因，别回退成 errno 原文。
    if msg:find("not connected", 1, true) then
        return "端口不通（服务未启动或无响应）"
    end
    return msg
end

--- 同步 TCP 探活。只允许在 fork 子进程里调用：主线程调用会阻塞 UI。
--- @return ok(boolean), err(string|nil)
function Api.tcp_probe(host, port, timeout)
    local socket = require("socket")
    if type(socket) ~= "table" then
        return false, "无法加载 socket"
    end
    local tcp = socket.tcp()
    if not tcp then return false, "无法创建 socket" end
    tcp:settimeout(tonumber(timeout) or 2.5)
    local okc, err = tcp:connect(host, port)
    tcp:close()
    if not okc then return false, map_socket_err(err) end
    return true
end

return Api
