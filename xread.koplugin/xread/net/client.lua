-- xread.koplugin/xread/net/client.lua 网络层：封装 xread-fpk /reader3/* 的接口
-- 逻辑来自已实测通过的 test_network.lua，只依赖 KOReader 自带模块 (socket.http / ltn12 / dkjson)，无需额外安装 

local Safe = require("xread.core.err").scope("client")
local ltn12 = require("ltn12")
local logger = require("logger")
local Net = require("xread.net.api")
local XUtil = require("xread.core.util")
local Perf = require("xread.core.perf")

local json = require("xread.core.json")
if json.reason ~= "builtin" then
    logger.warn("xread [diag] json 实现=" .. tostring(json.reason))
end

local Client = {}
Client.__index = Client

Client.DEFAULT_TIMEOUT = 8

local function urlencode(str)
    if not str then return "" end
    str = tostring(str):gsub("\r\n", "\n"):gsub("\n", "\r\n")
    return (str:gsub("([^%w%-_%.~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

local function codePointToChar(cp)
    cp = tonumber(cp)
    if not cp or cp ~= cp then return "" end
    cp = math.floor(cp)
    if cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
        return ""
    end
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(
            0xC0 + math.floor(cp / 0x40),
            0x80 + (cp % 0x40))
    elseif cp < 0x10000 then
        return string.char(
            0xE0 + math.floor(cp / 0x1000),
            0x80 + (math.floor(cp / 0x40) % 0x40),
            0x80 + (cp % 0x40))
    end
    return string.char(
        0xF0 + math.floor(cp / 0x40000),
        0x80 + (math.floor(cp / 0x1000) % 0x40),
        0x80 + (math.floor(cp / 0x40) % 0x40),
        0x80 + (cp % 0x40))
end

local function htmlToText(s)
    if type(s) ~= "string" then return tostring(s or "") end
    local text = s

    text = text:gsub("<%s*script[^>]*>.-<%s*/%s*script%s*>", "")
    text = text:gsub("<%s*style[^>]*>.-<%s*/%s*style%s*>", "")
    text = text:gsub("<%s*script[^>]*>.*$", "")
    text = text:gsub("<%s*style[^>]*>.*$", "")

    local img_count = 0
    text = text:gsub("<img[^>]-src=[\"']([^\"']+)[\"'][^>]-/?>", function(src)
        img_count = img_count + 1
        return "\n[图 " .. img_count .. "]\n"
    end)
    text = text:gsub("<%s*br%s*/?%s*>", "\n")
    text = text:gsub("</%s*p%s*>", "\n")
    text = text:gsub("<%s*p[^>]*>", "\n")
    text = text:gsub("</%s*div%s*>", "\n")
    text = text:gsub("<%s*div[^>]*>", "\n")
    text = text:gsub("</%s*(h%d?|li|tr|table)[^>]*>", "\n")
    text = text:gsub("<[^>]+>", "")
    local entities = {
        nbsp = " ", amp = "&", lt = "<", gt = ">", quot = "\"", apos = "'",
        hellip = "…", mdash = "—", ndash = "–", ldquo = "“", rdquo = "”",
        lsquo = "‘", rsquo = "’", middot = "·",
    }
    text = text:gsub("&([%a][%a%d]*);", function(name)
        return entities[name] or ("&" .. name .. ";")
    end)
    text = text:gsub("&#(%d+);", function(n) return codePointToChar(tonumber(n)) end)
    text = text:gsub("&#[xX](%x+);", function(n) return codePointToChar(tonumber(n, 16)) end)
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("\n[ \t]*\n[ \t]*\n+", "\n\n")
    text = text:gsub("^[ \t\n]+", ""):gsub("[ \t\n]+$", "")
    return text
end

function Client:toText(html)
    return htmlToText(html)
end

function Client:syncSettings(get_setting, opts)
    if type(get_setting) ~= "function" then return self end
    opts = opts or {}
    if opts.detach then self.auth_sink = nil end
    local u = tostring(get_setting("username", "") or "")
    local p = tostring(get_setting("password", "") or "")
    local addr = tostring(get_setting("address", "") or "")
    local cid = tostring(get_setting("client_id", "") or "")
    if cid ~= "" then self.clientId = cid end
    if addr ~= "" then self.address = addr end
    if u ~= "" then self.username = u end
    if p ~= "" then self.password = p end
    if opts.login ~= false and not self.accessToken and u ~= "" and p ~= "" then
        self:login(u, p)
    end
    return self
end

function Client:new(address)
    return setmetatable({
        address = address or "http://127.0.0.1:7777",
        accessToken = nil,
        secureKey = nil,
        userNS = nil,
        username = nil,
        password = nil,
        bookshelf_revision = nil,
        bookshelf_updated_at = nil,
        clientId = nil,
    }, self)
end

function Client:getClientId()
    if not self.clientId or self.clientId == "" then
        self.clientId = "xread-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
    end
    return self.clientId
end

function Client:health(opts)
    opts = opts or {}
    local t = tonumber(opts.timeout) or 2.5
    local ok_res, res = Safe.safe(function()
        return self:httpGet(self.address .. "/health", { timeout = t })
    end)
    if ok_res and type(res) == "table" and res.isSuccess ~= nil then
        return res
    end
    return self:httpGet(self.address .. "/reader3/health", { timeout = t })
end

function Client:_persistAuth()
    if type(self.auth_sink) == "function" then
        Safe.safe(self.auth_sink, self)
    end
end

function Client:login(username, password)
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

function Client:apiUrl(router, params)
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

function Client:_authHeaders(extra)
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

function Client:_captureShelfMeta(data, headers)
    local rev = parse_rev(header_get(headers, "x-bookshelf-revision"))
        or parse_rev(header_get(headers, "etag"))
    if not rev and type(data) == "table" then rev = parse_rev(data.revision) end
    if rev then self.bookshelf_revision = rev end
    if type(data) == "table" and tonumber(data.updatedAt) then
        self.bookshelf_updated_at = tonumber(data.updatedAt)
    end
    return rev
end

function Client:_ensureShelfRev()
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

function Client:_rawGet(url, timeout, extra_headers)
    local chunks = {}
    local ok, code, headers, err = Net.request({
        url = url, sink = ltn12.sink.table(chunks),
        headers = self:_authHeaders(extra_headers),
    }, timeout)
    local body = table.concat(chunks)
    if not ok then return false, nil, nil, (err and tostring(err) or body) end
    local data, dec_err
    if body and body ~= "" then
        local ok_json_decode, decoded = Safe.probe(json.decode, body)
        if ok_json_decode then data = sanitizeJson(decoded) else dec_err = tostring(decoded) end
    end
    if data == nil and tonumber(code) == 200 then
        logger.warn(string.format("xread [diag] 200 非 JSON 正文 len=%d head=%s dec_err=%s",
            #body, tostring(body):sub(1, 60):gsub("[\r\n]", " "), tostring(dec_err)))
    end
    return true, code, data, body, headers
end

function Client:_rawPost(url, obj, timeout, extra_headers)
    local payload = json.encode(obj)
    local chunks = {}
    local headers = self:_authHeaders({
        ["Content-Type"] = "application/json; charset=utf-8",
        ["Content-Length"] = tostring(#payload),
    })
    if type(extra_headers) == "table" then
        for k, v in pairs(extra_headers) do headers[k] = v end
    end
    local ok, code, resp_headers, err = Net.request({
        url = url, method = "POST",
        source = ltn12.source.string(payload),
        headers = headers,
        sink = ltn12.sink.table(chunks),
    }, timeout)
    local body = table.concat(chunks)
    if not ok then return false, nil, nil, (err and tostring(err) or body) end
    local data
    if body and body ~= "" then
        local ok_json_decode, decoded = Safe.probe(json.decode, body)
        if ok_json_decode then data = sanitizeJson(decoded) end
    end
    return true, code, data, body, resp_headers
end

function Client:_reauthorize()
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

local function clean_url(url)
    local u = tostring(url or "")
    if u == "" then return u end
    u = u:gsub("#/+", "/"):gsub("#", "")
    u = u:gsub("^(%a[%w+.-]*://)/+", "%1")
    local q = u:find("?", 1, true)
    if q then
        return (u:sub(1, q - 1):gsub("([^:])//+", "%1/")) .. u:sub(q)
    end
    return (u:gsub("([^:])//+", "%1/"))
end
Client.clean_url = clean_url

function Client:_request(method, url, obj, opts)
    opts = opts or {}
    url = clean_url(url)
    local timeout = tonumber(opts.timeout) or Client.DEFAULT_TIMEOUT
    local function once(t)
        if method == "GET" then
            return self:_rawGet(url, t, opts.headers)
        end
        return self:_rawPost(url, obj, t, opts.headers)
    end
    local ok, code, data, raw, headers = once(timeout)
    if ok and isAuthFailure(code, data) and not opts._no_auth_retry then
        if self:_reauthorize() then
            ok, code, data, raw, headers = once(timeout)   -- 只重试一次
        end
    end
    return ok, code, data, raw, headers
end

function Client:httpGet(url, opts)
    local ok, code, data, raw = self:_request("GET", url, nil, opts)
    local path = tostring(url):match("^[^?]*" ) or tostring(url)
    if not ok then
        error("HTTP GET 失败: 网络错误 " .. tostring(raw or "无返回（超时或连接被拒）") .. " @" .. path, 0)
    end
    assert(tonumber(code) == 200, "HTTP GET 失败: " .. tostring(code) .. " @" .. path)
    assert(data, "JSON 解析失败 @" .. path)
    return data
end

function Client:httpPost(url, obj, opts)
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

function Client:getBookshelf(_refresh, opts)
    opts = opts or {}
    Perf.begin("net_bookshelf")
    local path = "/reader3/getBookshelf"
    local ok, code, res, raw, headers = self:_request("GET",
        self:apiUrl("getBookshelf"), nil, { timeout = tonumber(opts.timeout) or 12 })
    Perf.finish("net_bookshelf")
    if not ok then
        error("HTTP GET 失败: 网络错误 " .. tostring(raw or "无返回（超时或连接被拒）")
            .. " @" .. self.address .. path, 0)
    end
    if tonumber(code) ~= 200 then
        error(write_err(code, res, raw) .. " @" .. path, 0)
    end
    assert(type(res) == "table" and res.isSuccess ~= false,
        "获取书架失败: " .. tostring(type(res) == "table" and res.errorMsg or "响应异常"))
    local data = res.data
    self:_captureShelfMeta(data, headers)
    if type(data) == "table" and type(data.books) == "table" then return data.books end
    return data or {}
end

function Client:_writeJson(path, payload, opts)
    opts = opts or {}
    local url = self:apiUrl(path)
    local ok, code, res, raw, headers = self:_request("POST", url, payload, {
        timeout = opts.timeout, headers = opts.headers,
    })
    if ok and type(res) == "table" then self:_captureShelfMeta(res.data, headers) end
    return ok, code, res, raw, headers
end

function Client:_shelfWrite(path, build, opts)
    opts = opts or {}
    local retries = tonumber(opts.retries) or 2
    local last
    for i = 0, retries do
        local rev = self:_ensureShelfRev()
        local headers = {}
        if rev ~= nil then
            headers["If-Match"] = string.format('"bookshelf-rev-%d"', rev)
        end
        local body = type(build) == "function" and build(rev) or build
        local ok, code, res, raw, rh = self:_writeJson(path, body, { headers = headers, timeout = opts.timeout })
        if not ok then
            last = "网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/" .. path
            break
        end
        local data = type(res) == "table" and res.data or nil
        self:_captureShelfMeta(data, rh)
        if tonumber(code) == 200 and type(res) == "table" and res.isSuccess ~= false then
            return res
        end
        if tonumber(code) == 409 and i < retries then
            if type(data) == "table" then self:_captureShelfMeta(data, rh) end
            if opts.on_conflict then Safe.safe(opts.on_conflict, data, res) end
            last = "BOOKSHELF_CONFLICT"
        else
            last = write_err(code, res, raw) .. " @/reader3/" .. path
            break
        end
    end
    error(last or "书架写入失败", 0)
end

function Client:saveBooks(books, opts)
    local res = self:_shelfWrite("saveBooks", function() return books end, opts or {})
    if type(res.data) == "table" and type(res.data.books) == "table" then return res.data.books end
    return res.data or true
end

function Client:batchBooks(books, mode, opts)
    opts = opts or {}
    local m = mode or opts.mode or "upsert"
    local res = self:_shelfWrite("bookshelf/books/batch", function(rev)
        return { mode = m, expectedRevision = rev, clientId = self:getClientId(), books = books }
    end, opts)
    return res.data or {}
end

function Client:reorderBooks(bookUrls, opts)
    local res = self:_shelfWrite("bookshelf/order", function(rev)
        return { bookUrls = bookUrls, expectedRevision = rev }
    end, opts or {})
    return res.data or {}
end

function Client:getBookInfo(book, opts)
    opts = opts or {}
    if type(book) ~= "table" then return nil end
    local res = self:httpGet(self:apiUrl("getBookInfo", {
        url = book.bookUrl,
        bookSourceUrl = book.origin,
    }), { timeout = tonumber(opts.timeout) or 12, retry = true })
    local data = type(res) == "table" and (res.data or res) or nil
    if type(data) ~= "table" then return nil end
    return data
end

function Client:getChapterList(book, opts)
    opts = opts or {}
    local refresh = opts.refresh
    if refresh == nil then refresh = 0 end
    local timeout = tonumber(opts.timeout) or (refresh == 1 and 30 or 12)
    local params = { refresh = refresh, url = book.bookUrl }
    local ok_res, res, res_text = Safe.safe(function()
        return self:httpGet(self:apiUrl("getChapterList", params), { timeout = timeout })
    end)
    if not ok_res then
        ok_res, res, res_text = Safe.safe(function()
            return self:httpPost(self:apiUrl("getChapterList"), {
                refresh = refresh, url = book.bookUrl,
            }, { retry = true, timeout = timeout })
        end)
    end
    if not ok_res then
        error("获取《" .. tostring(book.name or "?") .. "》目录失败："
            .. tostring(res_text or res), 0)
    end
    assert(res.isSuccess, "获取目录失败: " .. tostring(res.errorMsg))
    return res.data or {}
end

function Client:getBookContent(chapter, book)
    if type(chapter) ~= "table" then return nil end
    Perf.begin("net_content")
    local res = self:httpPost(self:apiUrl("getBookContent"), {
        chapterUrl = chapter.url or chapter.chapterUrl,
        bookUrl = book and book.bookUrl or nil,
        bookSourceUrl = book and book.origin or nil,
        refresh = 0,
    }, { retry = true, timeout = 12 })
    Perf.finish("net_content")
    assert(res.isSuccess, "获取正文失败: " .. tostring(res.errorMsg))
    return htmlToText(res.data or "")
end

function Client:getBookContentRaw(chapter, book, opts)
    if type(chapter) ~= "table" then return nil end
    opts = opts or {}
    local res = self:httpPost(self:apiUrl("getBookContent"), {
        chapterUrl = chapter.url or chapter.chapterUrl,
        bookUrl = book and book.bookUrl or nil,
        bookSourceUrl = book and book.origin or nil,
        refresh = 0,
    }, { retry = opts.retry ~= false, timeout = tonumber(opts.timeout) or 15 })
    assert(res.isSuccess, "获取正文失败: " .. tostring(res.errorMsg))
    return res.data or ""
end

function Client:extractImageUrls(html)
    local urls = {}
    if type(html) ~= "string" then return urls end
    local seen = {}
    local function push(u)
        if type(u) ~= "string" then return end
        u = u:gsub("^%s+", ""):gsub("%s+$", "")
        if u == "" or u:sub(1, 5) == "data:" then return end
        if u:lower() == "javascript:void(0)" or u == "#" then return end
        if seen[u] then return end
        seen[u] = true
        urls[#urls + 1] = u
    end
    local function scan_tag(tag)
        local value = function(name)
            local pat = "[%s\"']" .. name .. "%s*=%s*[\"']([^\"']+)[\"']"
            return tag:match(pat) or tag:match("^%s*" .. name .. "%s*=%s*[\"']([^\"']+)[\"']")
        end
        for _, name in ipairs({
            "[Dd][Aa][Tt][Aa]%-[Oo][Rr][Ii][Gg][Ii][Nn][Aa][Ll]",
            "[Dd][Aa][Tt][Aa]%-[Ss][Rr][Cc]",
            "[Dd][Aa][Tt][Aa]%-[Ee][Cc][Hh][Oo]",
            "[Dd][Aa][Tt][Aa]%-[Uu][Rr][Ll]",
            "[Oo][Rr][Ii][Gg][Ii][Nn][Aa][Ll]",
            "[Ss][Rr][Cc][Ss][Ee][Tt]",
            "[Ss][Rr][Cc]",
        }) do
            local u = value(name)
            if u then
                if name:lower():find("srcset", 1, true) then u = u:match("^%s*([^,]+)") end
                push(u)
            end
        end
    end
    for tag in html:gmatch("<%s*[Ii][Mm][Gg][^>]*>") do scan_tag(tag) end
    for tag in html:gmatch("<%s*[Ss][Oo][Uu][Rr][Cc][Ee][^>]*>") do scan_tag(tag) end
    for u in html:gmatch("[Uu][Rr][Ll]%s*%(%s*[\"']?([^\"')]+)[\"']?%s*%)") do
        if u:match("%.[Jj][Pp][Ee]?[Gg]$") or u:match("%.[Pp][Nn][Gg]$")
            or u:match("%.[Ww][Ee][Bb][Pp]$") or u:match("%.[Gg][Ii][Ff]$") then
            push(u)
        end
    end
    return urls
end

function Client:saveBookProgress(book, index, opts)
    opts = opts or {}
    local event_at = tonumber(opts.clientUpdatedAt) or XUtil.nowMs()
    event_at = XUtil.normTime(event_at)
    if event_at <= 0 then event_at = XUtil.nowMs() end
    local cid = opts.clientId or self:getClientId()
    local position = opts.position or (type(book) == "table" and book.durChapterPos) or nil
    local payload = {
        bookUrl = book.bookUrl, index = index,
        clientUpdatedAt = event_at,
        clientId = cid, source = opts.source or "reader",
    }
    if position ~= nil then payload.position = tonumber(position) or 0 end
    if book.durChapterTitle then payload.durChapterTitle = book.durChapterTitle end
    local ok, code, res, raw, headers = self:_writeJson("saveBookProgress", payload, { timeout = 5 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/saveBookProgress", 0)
    end
    if tonumber(code) ~= 200 then error(write_err(code, res, raw) .. " @/reader3/saveBookProgress", 0) end
    if type(res) ~= "table" or res.isSuccess == false then
        error("保存进度失败: " .. tostring(type(res) == "table" and res.errorMsg or "响应异常"), 0)
    end
    self:_captureShelfMeta(res.data, headers)
    local data = res.data
    if type(data) == "table" and data.accepted == false and type(data.progress) == "table" then
        local p = data.progress
        if tonumber(p.durChapterIndex) then book.durChapterIndex = tonumber(p.durChapterIndex) end
        if tonumber(p.durChapterPos) then book.durChapterPos = tonumber(p.durChapterPos) end
        if tonumber(p.durChapterTime) then book.durChapterTime = XUtil.normTime(p.durChapterTime) end
        if p.durChapterTitle then book.durChapterTitle = p.durChapterTitle end
        if p.progressClientId then book.progressClientId = p.progressClientId end
        if self.on_progress_stale then Safe.safe(self.on_progress_stale, book, p) end
    end
    return res
end

function Client:saveProgressBatch(items, opts)
    opts = opts or {}
    local cid = opts.clientId or self:getClientId()
    local list = {}
    for _, it in ipairs(items or {}) do
        local at = tonumber(it.clientUpdatedAt) or tonumber(it.durChapterTime) or XUtil.nowMs()
        at = XUtil.normTime(at)
        if at <= 0 then at = XUtil.nowMs() end
        local row = {
            bookUrl = it.bookUrl or it.url,
            index = tonumber(it.index or it.durChapterIndex) or 0,
            clientUpdatedAt = at,
            clientId = it.clientId or cid,
            source = it.source or opts.source or "sync",
        }
        if it.position ~= nil or it.durChapterPos ~= nil then
            row.position = tonumber(it.position or it.durChapterPos) or 0
        end
        if it.durChapterTitle then row.durChapterTitle = it.durChapterTitle end
        list[#list + 1] = row
    end
    local ok, code, res, raw, headers = self:_writeJson("bookshelf/progress/batch",
        { clientId = cid, items = list }, { timeout = opts.timeout or 10 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/bookshelf/progress/batch", 0)
    end
    if tonumber(code) ~= 200 then
        error(write_err(code, res, raw) .. " @/reader3/bookshelf/progress/batch", 0)
    end
    if type(res) ~= "table" or res.isSuccess == false then
        error("批量保存进度失败: " .. tostring(type(res) == "table" and res.errorMsg or "响应异常"), 0)
    end
    self:_captureShelfMeta(res.data, headers)
    return res.data or {}
end

function Client:getServerVersion()
    local last_err
    local ok, res, res_text = Safe.safe(function()
        return self:httpGet(self:apiUrl("getVersionUpdate"), { timeout = 4 })
    end)
    if ok and type(res) == "table" then
        local d = res.data
        local v = (type(d) == "table" and (d.currentVersion or d.version))
            or res.currentVersion or res.version
        if v and tostring(v) ~= "" then return tostring(v) end
        last_err = tostring(res.errorMsg or "接口未返回版本号")
    else
        last_err = tostring(res_text or res)
    end
    local ok_h, hres = Safe.safe(function() return self:health({ timeout = 3 }) end)
    if ok_h and type(hres) == "table" then
        local d = hres.data
        local v = (type(d) == "table" and (d.version or d.currentVersion or d.serverVersion))
            or hres.version
        if v and tostring(v) ~= "" then return tostring(v) end
    end
    return nil, last_err
end

function Client:getShelfBookWithCacheInfo(opts)
    opts = opts or {}
    local res = self:httpGet(self:apiUrl("getShelfBookWithCacheInfo"),
        { timeout = tonumber(opts.timeout) or 8 })
    if type(res) ~= "table" or not res.isSuccess then
        local why = type(res) == "table" and tostring(res.errorMsg or "") or ""
        if why == "" then why = "鉴权失败或后端返回异常" end
        error("获取书架缓存信息失败: " .. why, 0)
    end
    local data = res.data
    if type(data) ~= "table" then return {} end
    if data.bookUrl or data.name then return { data } end
    return data
end

function Client:cachedChapterCountOf(books, book)
    if type(books) ~= "table" or not book then return nil end
    local want = tostring(book.bookUrl or "")
    for _i, b in ipairs(books) do
        if want ~= "" and tostring(b.bookUrl or "") == want then
            return tonumber(b.cachedChapterCount)
        end
    end
    return nil
end

function Client:getBookSources()
    local res = self:httpGet(self:apiUrl("getBookSources"), { timeout = 8 })
    assert(res.isSuccess, "获取书源失败: " .. tostring(res.errorMsg))
    return res.data or {}
end

function Client:searchBook(key, sourceUrl, timeout)
    local ok_res, res = Safe.safe(function()
        return self:httpPost(self:apiUrl("searchBook"), {
            key = key,
            bookSourceUrl = sourceUrl,
        }, { retry = true, timeout = timeout })
    end)
    if not ok_res or not res.isSuccess then return {} end
    return res.data or {}
end

function Client:saveBook(book)
    local wc = book.wordCount
    if wc == nil then wc = "" else wc = tostring(wc) end
    local ok, code, res, raw, headers = self:_writeJson("saveBook", {
        name = book.name,
        author = book.author,
        bookUrl = book.bookUrl,
        origin = book.origin,
        tocUrl = book.tocUrl or book.bookUrl,
        coverUrl = book.coverUrl,
        intro = book.intro,
        kind = book.kind,
        group = book.group,
        wordCount = wc,
    }, { timeout = 8 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/saveBook", 0)
    end
    if tonumber(code) ~= 200 then error(write_err(code, res, raw) .. " @/reader3/saveBook", 0) end
    self:_captureShelfMeta(type(res) == "table" and res.data or nil, headers)
    if type(res) ~= "table" or res.isSuccess ~= true then return false end
    if type(res.data) == "table" then return res.data end
    return true
end

function Client:setBookSource(old_url, new_url, source_url)
    local ok, code, res, raw, headers = self:_writeJson("setBookSource", {
        bookUrl = tostring(old_url or ""),
        newUrl = tostring(new_url or ""),
        bookSourceUrl = tostring(source_url or ""),
    }, { timeout = 12 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/setBookSource", 0)
    end
    if tonumber(code) ~= 200 then error(write_err(code, res, raw) .. " @/reader3/setBookSource", 0) end
    self:_captureShelfMeta(type(res) == "table" and res.data or nil, headers)
    if type(res) ~= "table" or res.isSuccess ~= true then
        error("切换书源失败: " .. tostring(type(res) == "table" and res.errorMsg or ""), 0)
    end
    return res.data or true
end

function Client:deleteBook(book)
    local ok, code, res, raw, headers = self:_writeJson("deleteBook", {
        bookUrl = tostring(book.bookUrl or ""),
        origin = tostring(book.origin or ""),
        bookSourceUrl = tostring(book.origin or ""),
        cleanupCache = "true",
    }, { timeout = 10 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/deleteBook", 0)
    end
    if tonumber(code) ~= 200 then error(write_err(code, res, raw) .. " @/reader3/deleteBook", 0) end
    self:_captureShelfMeta(type(res) == "table" and res.data or nil, headers)
    return type(res) == "table" and res.isSuccess == true
end

function Client:deleteBooks(books)
    local list = {}
    for _, b in ipairs(books or {}) do
        if type(b) == "table" then
            list[#list + 1] = {
                bookUrl = tostring(b.bookUrl or ""),
                origin = tostring(b.origin or ""),
                bookSourceUrl = tostring(b.origin or ""),
            }
        end
    end
    local ok, code, res, raw, headers = self:_writeJson("deleteBooks", list, { timeout = 12 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/deleteBooks", 0)
    end
    if tonumber(code) ~= 200 then error(write_err(code, res, raw) .. " @/reader3/deleteBooks", 0) end
    self:_captureShelfMeta(type(res) == "table" and res.data or nil, headers)
    if type(res) == "table" and type(res.data) == "table" then
        return tonumber(res.data.deleted) or true
    end
    return type(res) == "table" and res.isSuccess == true
end

function Client:deleteBookCache(book)
    local res = self:httpPost(self:apiUrl("deleteBookCache"), {
        bookUrl = book.bookUrl,
    }, { timeout = 10 })
    return res
end

local MAX_IMAGE_BYTES = 12 * 1024 * 1024

function Client:downloadImage(url, max_bytes, referer, timeout)
    if type(url) == "string" and url:sub(1, 2) == "//" then url = "https:" .. url end
    local limit = tonumber(max_bytes) or MAX_IMAGE_BYTES
    local chunks, total, overflow = {}, 0, false
    local sink = function(chunk, err)
        if not chunk then return 1 end          -- 流结束
        total = total + #chunk
        if total > limit then
            overflow = true
            return nil, "image too large"       -- 非 nil 的第一个值会让 http 中断
        end
        chunks[#chunks + 1] = chunk
        return 1
    end
    local ref = referer
    if not ref and type(url) == "string" then
        ref = url:match("^(https?://[^/]+)")
    end
    local ok, code = Net.request({
        url = url,
        sink = sink,
        headers = {
            ["User-Agent"] = "Mozilla/5.0",
            ["Referer"] = ref or "",
        },
    }, tonumber(timeout) or 12)
    if not ok then return nil, "网络错误" end
    if overflow then return nil, "图片超过 " .. tostring(math.floor(limit / 1024)) .. "KB 上限" end
    if tonumber(code) ~= 200 then return nil, "HTTP " .. tostring(code) end
    local data = table.concat(chunks)
    if #data < 100 then return nil, "图片过小" end
    return data
end

function Client:cacheBookSSE(book, opts, on_progress)
    opts = opts or {}
    local params = {
        url = book.bookUrl,
        bookUrl = book.bookUrl,
        count = tostring(opts.count or 0),
        concurrentCount = tostring(opts.concurrentCount or 8),
        refresh = tostring(opts.refresh or 0),
    }
    local url = self:apiUrl("cacheBookSSE", params)
    local buffer = ""
    local chunk_sink = function(chunk, err)
        if not chunk then
            if buffer ~= "" then self:_parseSSEChunk(buffer, on_progress) end
            return true
        end
        buffer = buffer .. chunk
        while true do
            local s, e = buffer:find("\r?\n\r?\n")
            if not s then break end
            local event = buffer:sub(1, s - 1)
            buffer = buffer:sub(e + 1)
            self:_parseSSEChunk(event, on_progress)
        end
        return true
    end
    local ok, code = Net.request({
        url = url, method = "GET",
        sink = chunk_sink,
        headers = { ["Accept"] = "text/event-stream", ["Connection"] = "keep-alive" },
    }, opts.timeout)
    if not ok then
        error("预缓存请求网络错误", 0)
    end
    assert(tonumber(code) == 200, "预缓存请求失败: " .. tostring(code))
end

function Client:_parseSSEChunk(event, on_progress)
    if not on_progress or not event then return end
    local is_end = false
    local data_line = nil
    for line in event:gmatch("[^\r\n]+") do
        if line:sub(1, 6) == "event:" then
            local name = line:sub(7):gsub("^%s+", ""):gsub("%s+$", ""):lower()
            if name == "end" or name == "done" or name == "complete" or name == "finished" then
                is_end = true
            end
        elseif line:sub(1, 5) == "data:" then
            data_line = line:sub(6):gsub("^%s+", "")
        end
    end
    if data_line then
        local ok, info = Safe.probe(json.decode, data_line)
        if ok and type(info) == "table" then
            info.isEnd = info.isEnd == true or is_end
            on_progress(info)
        end
    end
end

return Client
