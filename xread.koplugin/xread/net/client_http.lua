-- xread.koplugin/xread/net/client_http.lua
-- 0.8.55 架构第四十一批：网络认证、传输与请求封装（setup 注入，零内部 require）。
local ltn12 = require("ltn12"); local logger = require("logger")
local M = {}; function M.setup(deps)
    local Safe, Perf, XUtil, json, Net = deps.Safe, deps.Perf, deps.XUtil, deps.json, deps.Net
    local methods = {}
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
local function urlencode(str)
    if not str then return "" end
    str = tostring(str):gsub("\r\n", "\n"):gsub("\n", "\r\n")
    return (str:gsub("([^%w%-_%.~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end
local function replace_access_token(url, token)
    if not url or not token or token == "" then return url end
    return (url:gsub("([?&]accessToken=)[^&#]*", function(prefix)
        return prefix .. urlencode(token)
    end, 1))
end
function methods._persistAuth(self)
    if type(self.auth_sink) == "function" then
        Safe.safe(self.auth_sink, self)
    end
end
function methods.login(self, username, password)
    self.username, self.password = username, password
    Perf.begin("net_login")
    local res = self:httpPost(self.address .. "/reader3/login", {
        isLogin = true, username = username, password = password, code = "",
    }, { timeout = 8 })
    Perf.finish("net_login")
    assert(res.isSuccess, "登录失败: " .. tostring(res.errorMsg))
    local token = res.data and res.data.accessToken
    assert(type(token) == "string" and token ~= "",
        "登录失败: " .. (tostring(res.errorMsg or "") ~= ""
            and tostring(res.errorMsg) or "服务器未返回访问令牌"))
    self.accessToken = res.data and res.data.accessToken
    self.secureKey = res.data and res.data.secureKey
    self.userNS = res.data and res.data.userNS
    self:_persistAuth()
    return res
end
function methods.apiUrl(self, router, params)
    local url = self.address .. "/reader3/" .. router .. "?v=" .. os.time()
    if self.accessToken then
        url = url .. "&accessToken=" .. urlencode(self.accessToken)
    end
    if params then
        for k, v in pairs(params) do
            if v ~= nil then
                url = url .. "&" .. k .. "=" .. urlencode(v)
            end
        end
    end
    return url
end
function methods._authHeaders(self, extra)
    local h = {
        ["Accept"] = "application/json",
    }
    if self.accessToken and self.accessToken ~= "" then
        h["Authorization"] = tostring(self.accessToken)
    end
    if self.secureKey and self.secureKey ~= "" then
        h["X-Secure-Key"] = tostring(self.secureKey)
    end
    if self.userNS and tostring(self.userNS) ~= "" then
        h["X-User-NS"] = tostring(self.userNS)
    end
    if extra then
        for k, v in pairs(extra) do h[k] = v end
    end
    return h
end
local sanitizeJson = XUtil.sanitizeJson
local function header_get(h, name)
    if type(h) ~= "table" then return nil end
    local v = h[name]
    if v ~= nil then return v end
    name = name:lower()
    for k, val in pairs(h) do
        if tostring(k):lower() == name then return val end
    end
    return nil
end
local function parse_rev(v)
    if type(v) == "number" then return math.floor(v) end
    local s = tostring(v or "")
    return tonumber(s) or tonumber(s:match("bookshelf%-rev%-(%d+)"))
end
local function write_err(code, res, raw)
    local msg = type(res) == "table" and res.errorMsg or nil
    if not msg or msg == "" then msg = raw end
    if not msg or msg == "" then msg = "请求失败" end
    return "后端返回 " .. tostring(code or "?") .. "：" .. tostring(msg)
end
function methods._captureShelfMeta(self, data, headers)
    local rev = parse_rev(header_get(headers, "x-bookshelf-revision"))
        or parse_rev(header_get(headers, "etag"))
    if not rev and type(data) == "table" then rev = parse_rev(data.revision) end
    if rev then self.bookshelf_revision = rev end
    if type(data) == "table" and tonumber(data.updatedAt) then
        self.bookshelf_updated_at = tonumber(data.updatedAt)
    end
    return rev
end
function methods._ensureShelfRev(self)
    if self.bookshelf_revision ~= nil then return self.bookshelf_revision end
    local ok = Safe.safe(function() self:getBookshelf() end)
    if not ok then return nil end
    return self.bookshelf_revision
end
local function isAuthFailure(code, data)
    code = tonumber(code)
    if code == 401 or code == 403 then return true end
    local msg = type(data) == "table" and tostring(data.errorMsg or "") or ""
    local lower = msg:lower()
    if code == 400 and (msg:find("NEED_LOGIN", 1, true)
            or lower:find("need_login", 1, true)
            or lower:find("needlogin", 1, true)) then
        return true
    end
    if code == 200 and type(data) == "table" and data.isSuccess == false then
        if lower:find("token", 1, true) or msg:find("登录", 1, true)
            or msg:find("未授权", 1, true) or lower:find("unauthorized", 1, true)
            or lower:find("need_login", 1, true) or lower:find("needlogin", 1, true) then
            return true
        end
    end
    return false
end
function methods._rawGet(self, url, timeout, extra_headers)
    local chunks = {}
    local sink, over = capped_sink(chunks)
    local ok, code, headers, err = Net.request({
        url = url, sink = sink,
        headers = self:_authHeaders(extra_headers),
    }, timeout)
    local body = table.concat(chunks)
    if over() then return false, nil, nil, "响应超过上限" end
    if not ok then return false, nil, nil, (err and tostring(err) or body) end
    local data, dec_err
    if body and body ~= "" then
        local ok_json_decode, decoded = Safe.probe(json.decode, body)
        if ok_json_decode then data = sanitizeJson(decoded) else dec_err = tostring(decoded) end
    end
    if data == nil and tonumber(code) == 200 then
        logger.warn(string.format("xread [diag] 200 非 JSON 正文 len=%d head=%s dec_err=%s",
            #body, XUtil.utf8_prefix(tostring(body), 60):gsub("[\r\n]", " "), tostring(dec_err)))
    end
    return true, code, data, body, headers
end
function methods._rawPost(self, url, obj, timeout, extra_headers)
    local payload = json.encode(obj)
    local chunks = {}
    local headers = self:_authHeaders({
        ["Content-Type"] = "application/json; charset=utf-8",
        ["Content-Length"] = tostring(#payload),
    })
    if type(extra_headers) == "table" then
        for k, v in pairs(extra_headers) do headers[k] = v end
    end
    local sink, over = capped_sink(chunks)
    local ok, code, resp_headers, err = Net.request({
        url = url, method = "POST",
        source = ltn12.source.string(payload),
        headers = headers,
        sink = sink,
    }, timeout)
    local body = table.concat(chunks)
    if over() then return false, nil, nil, "响应超过上限" end
    if not ok then return false, nil, nil, (err and tostring(err) or body) end
    local data
    if body and body ~= "" then
        local ok_json_decode, decoded = Safe.probe(json.decode, body)
        if ok_json_decode then data = sanitizeJson(decoded) end
    end
    return true, code, data, body, resp_headers
end
function methods._reauthorize(self)
    if self._reauthorizing then return false end
    if self.username == nil or self.password == nil then return false end
    self._reauthorizing = true
    local ok = Safe.safe(function()
        local res = self:httpPost(self.address .. "/reader3/login", {
            isLogin = true, username = self.username, password = self.password, code = "",
        }, { _no_auth_retry = true, timeout = 8 })
        assert(res and res.isSuccess, "重登失败")
        self.accessToken = res.data and res.data.accessToken
        self.secureKey = res.data and res.data.secureKey
        self.userNS = res.data and res.data.userNS
        self:_persistAuth()
    end)
    self._reauthorizing = false
    if not ok then self.accessToken = nil end
    return ok
end
function methods._request(self, method, url, obj, opts)
    opts = opts or {}
    url = self.clean_url(url)
    local timeout = tonumber(opts.timeout) or self.DEFAULT_TIMEOUT
    local function once(t)
        if method == "GET" then
            return self:_rawGet(url, t, opts.headers)
        end
        return self:_rawPost(url, obj, t, opts.headers)
    end
    local ok, code, data, raw, headers = once(timeout)
    if ok and isAuthFailure(code, data) and not opts._no_auth_retry then
        if self:_reauthorize() then
            url = replace_access_token(url, self.accessToken)
            ok, code, data, raw, headers = once(timeout)   -- 只重试一次
        end
    end
    return ok, code, data, raw, headers
end
function methods.httpGet(self, url, opts)
    local ok, code, data, raw = self:_request("GET", url, nil, opts)
    local path = tostring(url):match("^[^?]*" ) or tostring(url)
    if not ok then
        error("HTTP GET 失败: 网络错误 " .. tostring(raw or "无返回（超时或连接被拒）") .. " @" .. path, 0)
    end
    assert(tonumber(code) == 200, "HTTP GET 失败: " .. tostring(code) .. " @" .. path)
    assert(data, "JSON 解析失败 @" .. path)
    return data
end
function methods.httpPost(self, url, obj, opts)
    if opts == true then opts = { retry = true } end        -- 兼容旧的布尔第三参
    opts = opts or {}
    local ok, code, data, raw = self:_request("POST", url, obj, opts)
    if not ok then
        local ppath = tostring(url):match("^[^?]*") or tostring(url)
        error("网络错误：" .. tostring(raw or data or "无返回（超时或连接被拒）")
            .. " @" .. ppath, 0)
    end
    code = tonumber(code)
    if code ~= 200 then
        if opts.retry and (code or 0) >= 500 and not opts._retried then
            return self:httpPost(url, obj, {
                retry = true, _retried = true, timeout = opts.timeout,
            })
        end
        local msg = type(data) == "table" and data.errorMsg or nil
        if not msg or msg == "" then msg = tostring(code) end
        error("后端返回 " .. tostring(code) .. "：" .. tostring(msg), 0)
    end
    if type(data) ~= "table" then
        error("后端响应不是合法 JSON", 0)
    end
    return data
end
    return { methods = methods, write_err = write_err, DEFAULT_TIMEOUT = 8 }
end
return M
