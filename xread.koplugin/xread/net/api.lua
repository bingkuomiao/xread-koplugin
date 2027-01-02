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
    local sink, over = capped_sink(chunks)
    local ok, code, headers, err = Api.request({
        url = url,
        method = "GET",
        headers = opts.headers,
        sink = sink,
    }, opts.timeout or Api.DEFAULT_TIMEOUT)
    local body = table.concat(chunks)
    if over() then return false, nil, body, "响应超过上限" end
    if not ok then return false, nil, body, tostring(err or body or "网络错误") end
    return true, tonumber(code) or 0, body, headers
end
--- POST 字符串到字符串。
--- @param opts table { headers=table, timeout=number }
function Api.post(url, body, opts)
    opts = opts or {}
    body = tostring(body or "")
    local chunks = {}
    local sink, over = capped_sink(chunks)
    local ok, code, headers, err = Api.request({
        url = url,
        method = "POST",
        source = ltn12.source.string(body),
        headers = opts.headers,
        sink = sink,
    }, opts.timeout or Api.DEFAULT_TIMEOUT)
    local out = table.concat(chunks)
    if over() then return false, nil, out, "响应超过上限" end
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
function Api.setupClientHelpers(deps)
    local Safe, json, Net = deps.Safe, deps.json, Api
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
    text = text:gsub("&([#%a%d]+);", function(ent)
        local dec = ent:match("^#(%d+)$")
        if dec then return codePointToChar(tonumber(dec)) end
        local hex = ent:match("^#[xX](%x+)$")
        if hex then return codePointToChar(tonumber(hex, 16)) end
        return entities[ent] or ("&" .. ent .. ";")
    end)
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("\n[ \t]*\n[ \t]*\n+", "\n\n")
    text = text:gsub("^[ \t\n]+", ""):gsub("[ \t\n]+$", "")
    return text
end
local function extractImageUrls(html)
    local urls = {}
    if type(html) ~= "string" then return urls end
    local seen = {}
    local function decode_attr(u)
        u = u:gsub("&#[xX](%x+);", function(h) return codePointToChar(tonumber(h, 16)) end)
        u = u:gsub("&#(%d+);", function(n) return codePointToChar(tonumber(n)) end)
        return (u:gsub("&quot;", '"'):gsub("&lt;", "<"):gsub("&gt;", ">")
            :gsub("&nbsp;", " "):gsub("&amp;", "&"))
    end
    local function push(u)
        if type(u) ~= "string" then return false end
        u = decode_attr(u):gsub("^%s+", ""):gsub("%s+$", "")
        if u == "" or u:sub(1, 5) == "data:" then return false end
        if u:lower() == "javascript:void(0)" or u == "#" then return false end
        if seen[u] then return true end
        seen[u] = true
        urls[#urls + 1] = u
        return true
    end
    local function scan_tag(tag)
        local value = function(name)
            local pat = "[%s\"']" .. name .. "%s*=%s*[\"']([^\"']+)[\"']"
            return tag:match(pat) or tag:match("^%s*" .. name .. "%s*=%s*[\"']([^\"']+)[\"']")
        end
        -- 单个标签只取优先级最高的可用地址：懒加载真实图优先，命中后不再把占位 src 也收入；
        -- data: 等无效值由 push 跳过并回退下一属性；srcset 只取第一个候选并去掉倍率/宽度描述。
        for _, item in ipairs({
            { "[Dd][Aa][Tt][Aa]%-[Oo][Rr][Ii][Gg][Ii][Nn][Aa][Ll]", "data-original" },
            { "[Dd][Aa][Tt][Aa]%-[Ss][Rr][Cc]", "data-src" },
            { "[Dd][Aa][Tt][Aa]%-[Ee][Cc][Hh][Oo]", "data-echo" },
            { "[Dd][Aa][Tt][Aa]%-[Uu][Rr][Ll]", "data-url" },
            { "[Oo][Rr][Ii][Gg][Ii][Nn][Aa][Ll]", "original" },
            { "[Ss][Rr][Cc][Ss][Ee][Tt]", "srcset" },
            { "[Ss][Rr][Cc]", "src" },
        }) do
            local u = value(item[1])
            if u then
                if item[2] == "srcset" then u = u:match("^%s*([^%s,]+)") end
                if push(u) then break end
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
local MAX_IMAGE_BYTES = 12 * 1024 * 1024
local function image_url_encode(s)
    return (tostring(s or ""):gsub("([^%w%-_%.~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end
local function backend_base(client)
    if type(client) ~= "table" then return "" end
    return (tostring(client.address or ""):gsub("/+$", ""))
end
local function resolve_image_url(client, url)
    if type(url) ~= "string" then return url, false end
    url = url:gsub("^%s+", ""):gsub("%s+$", "")
    local base = backend_base(client)
    if url:sub(1, 2) == "//" then
        -- 协议相对地址沿用后端协议；HTTP 后端不能擅自升级 HTTPS。
        local scheme = base:lower():sub(1, 7) == "http://" and "http:" or "https:"
        url = scheme .. url
    end
    local lower = url:lower()
    if lower:sub(1, 7) == "http://" or lower:sub(1, 8) == "https://" then
        if base ~= "" then
            local bl = base:lower()
            if lower == bl or lower:sub(1, #bl + 1) == bl .. "/" then
                return url, true
            end
        end
        return url, false
    end
    if base == "" then return url, false end
    if url:sub(1, 1) == "/" then return base .. url, true end
    return base .. "/" .. url, true
end
local function auth_image_request(client, headers, url)
    if type(client) ~= "table" then return headers, url end
    if type(client.accessToken) == "string" and client.accessToken ~= "" then
        headers["Authorization"] = client.accessToken
        if not url:find("accessToken=", 1, true) then
            local sep = url:find("?", 1, true) and "&" or "?"
            url = url .. sep .. "accessToken=" .. image_url_encode(client.accessToken)
        end
    end
    if type(client.secureKey) == "string" and client.secureKey ~= "" then
        headers["X-Secure-Key"] = client.secureKey
    end
    if type(client.userNS) == "string" and client.userNS ~= "" then
        headers["X-User-NS"] = client.userNS
    end
    return headers, url
end
local function imageMagicOk(data)
    local head = tostring(data or ""):sub(1, 12)
    return head:sub(1, 2) == "\255\216"
        or head:sub(1, 8) == "\137PNG\r\n\26\n"
        or head:sub(1, 6) == "GIF87a" or head:sub(1, 6) == "GIF89a"
        or (head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP")
        or head:sub(1, 2) == "BM"
end
local function downloadImage(client, url, max_bytes, referer, timeout)
    local target, backend = resolve_image_url(client, url)
    url = target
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
    local headers = {
        ["User-Agent"] = "Mozilla/5.0",
        ["Referer"] = ref or "",
    }
    if backend then
        headers, url = auth_image_request(client, headers, url)
    end
    local ok, code = Net.request({
        url = url,
        sink = sink,
        headers = headers,
    }, tonumber(timeout) or 12)
    if overflow then return nil, "图片超过 " .. tostring(math.floor(limit / 1024)) .. "KB 上限" end
    if not ok then return nil, "网络错误" end
    if tonumber(code) ~= 200 then return nil, "HTTP " .. tostring(code) end
    local data = table.concat(chunks)
    if #data < 100 then return nil, "图片过小" end
    if data:sub(1, 64):match("^%s*<") then return nil, "非图片内容" end
    if not imageMagicOk(data) then return nil, "非图片内容" end
    return data
end
local function cacheBookSSE(client, book, opts, on_progress)
    opts = opts or {}
    local params = {
        url = book.bookUrl,
        bookUrl = book.bookUrl,
        count = tostring(opts.count or 0),
        concurrentCount = tostring(opts.concurrentCount or 8),
        refresh = tostring(opts.refresh or 0),
    }
    local url = client:apiUrl("cacheBookSSE", params)
    local buffer = ""
    local total, overflow = 0, false
    local chunk_sink = function(chunk, err)
        if not chunk then
            if buffer ~= "" then client:_parseSSEChunk(buffer, on_progress) end
            return true
        end
        total = total + #chunk
        if total > 32 * 1024 * 1024 then
            overflow = true
            return nil, "response too large"
        end
        buffer = buffer .. chunk
        if #buffer > 1024 * 1024 and not buffer:find("\r?\n\r?\n") then
            overflow = true
            return nil, "event too large"
        end
        while true do
            local s, e = buffer:find("\r?\n\r?\n")
            if not s then break end
            local event = buffer:sub(1, s - 1)
            buffer = buffer:sub(e + 1)
            client:_parseSSEChunk(event, on_progress)
        end
        return true
    end
    local ok, code = Net.request({
        url = url, method = "GET",
        sink = chunk_sink,
        headers = { ["Accept"] = "text/event-stream", ["Connection"] = "keep-alive" },
    }, opts.timeout)
    if overflow then
        error("预缓存响应超过上限", 0)
    end
    if not ok then
        error("预缓存请求网络错误", 0)
    end
    assert(tonumber(code) == 200, "预缓存请求失败: " .. tostring(code))
end
local function parseSSEChunk(client, event, on_progress)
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
    return {
        htmlToText = htmlToText,
        extractImageUrls = extractImageUrls,
        downloadImage = downloadImage,
        cacheBookSSE = cacheBookSSE,
        parseSSEChunk = parseSSEChunk,
    }
end
return Api
