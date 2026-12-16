-- xread.koplugin/xread/net/client.lua 网络层：封装 xread-fpk /reader3/* 的接口
-- 逻辑来自已实测通过的 test_network.lua，只依赖 KOReader 自带模块 (socket.http / ltn12 / dkjson)，无需额外安装 
-- 超时：所有请求都走 xread/http_client，单请求可指定超时且结束后必定恢复全局值。
-- 绝不再写 `http.TIMEOUT = 12`（会把 KOReader 自己的 OPDS/同步/词典一并改掉）。

local Safe = require("xread.core.err").scope("client")
local ltn12 = require("ltn12")
local logger = require("logger")
local Net = require("xread.net.api")
local XUtil = require("xread.core.util")
local Perf = require("xread.core.perf")

-- 0.6.259：JSON 统一走 xread/core/json.lua（内置 json 缺 decode 时自动回退 dkjson）。
local json = require("xread.core.json")
if json.reason ~= "builtin" then
    logger.warn("xread [diag] json 实现=" .. tostring(json.reason))
end

local Client = {}
Client.__index = Client

-- 全部请求的默认超时（秒）。 之前不传 timeout 的请求会沿用 KOReader 全局 TIMEOUT（常见 12~60s），
-- 地址填错时整机 UI 会被同步 socket 冻住几十秒，且用户看不到任何反馈。 这里统一收紧到 8s，配合 main.lua 的后端快速探测（2.5s）使用。
Client.DEFAULT_TIMEOUT = 8

--- URL 编码（query/表单参数用）
local function urlencode(str)
    if not str then return "" end
    str = tostring(str):gsub("\r\n", "\n"):gsub("\n", "\r\n")
    return (str:gsub("([^%w%-_%.~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

--- 安全地把码点转成 UTF-8 字符
-- 关键：**不能**用 utf8.char。utf8 是 Lua 5.3+ 的标准库，KOReader 跑在 LuaJIT
-- （Lua 5.1 语义）上根本没有这个全局表，调用会抛 "attempt to index global 'utf8'"
-- 并连带整章正文失败。这里用纯字节运算自己编码，5.1 / LuaJIT / 5.4 全通用。 非法码点（代理区、超出 Unicode 上限、负数）直接丢弃，宁缺不乱码。
-- @return string UTF-8 字节串（非法时返回 ""）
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

--- HTML 正文 -> 纯文本
-- 后端返回的是网页 HTML（<div class="con"><p>...</p>...），需转成可阅读的纯文本。
-- 处理：剔脚本/样式块、img 保留占位、块级标签转换行、去标签、解实体、合并空行。
local function htmlToText(s)
    if type(s) ~= "string" then return tostring(s or "") end
    local text = s

    -- ① 先整块剔掉 script/style 的内容。 只靠后面对 "<[^>]+>" 去标签是不够的：标签内的 CSS/JS 文本会原样留在正文里，
    -- 表现为章节开头突然出现一段 ".con{...}" 或 "var a=..."。
    text = text:gsub("<%s*script[^>]*>.-<%s*/%s*script%s*>", "")
    text = text:gsub("<%s*style[^>]*>.-<%s*/%s*style%s*>", "")
    -- 无闭合的残块：从 <script 一直吃到文末，宁可丢内容也不显示源码
    text = text:gsub("<%s*script[^>]*>.*$", "")
    text = text:gsub("<%s*style[^>]*>.*$", "")

    -- ② 漫画图片：转成占位提示（KOReader TXT 不显示图片）
    local img_count = 0
    text = text:gsub("<img[^>]-src=[\"']([^\"']+)[\"'][^>]-/?>", function(src)
        img_count = img_count + 1
        return "\n[图 " .. img_count .. "]\n"
    end)
    -- ③ 块级标签转换行
    text = text:gsub("<%s*br%s*/?%s*>", "\n")
    text = text:gsub("</%s*p%s*>", "\n")
    text = text:gsub("<%s*p[^>]*>", "\n")
    text = text:gsub("</%s*div%s*>", "\n")
    text = text:gsub("<%s*div[^>]*>", "\n")
    text = text:gsub("</%s*(h%d?|li|tr|table)[^>]*>", "\n")
    -- ④ 去掉其余所有标签
    text = text:gsub("<[^>]+>", "")
    -- ⑤ 解 HTML 实体（命名实体 -> 字符；数字实体 -> UTF-8 字符）
    local entities = {
        nbsp = " ", amp = "&", lt = "<", gt = ">", quot = "\"", apos = "'",
        hellip = "…", mdash = "—", ndash = "–", ldquo = "“", rdquo = "”",
        lsquo = "‘", rsquo = "’", middot = "·",
    }
    text = text:gsub("&([%a][%a%d]*);", function(name)
        return entities[name] or ("&" .. name .. ";")
    end)
    -- 十进制实体 &#20013; = "中"。历史写法 string.char(n % 256) 会把中文变成 "-"。
    text = text:gsub("&#(%d+);", function(n) return codePointToChar(tonumber(n)) end)
    -- 十六进制实体 &#x4E2D;
    text = text:gsub("&#[xX](%x+);", function(n) return codePointToChar(tonumber(n, 16)) end)
    -- ⑥ 合并 >=3 的连续换行为 2 个，去掉行首行尾空白，去全角空格缩进
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("\n[ \t]*\n[ \t]*\n+", "\n\n")
    text = text:gsub("^[ \t\n]+", ""):gsub("[ \t\n]+$", "")
    return text
end

-- 供插件在“先探一章判断漫画”时复用，避免同一章请求两次
function Client:toText(html)
    return htmlToText(html)
end

--- 子进程/后台任务里把客户端地址与账号同步成当前设置；detach=true 时禁掉写回。
function Client:syncSettings(get_setting, opts)
    if type(get_setting) ~= "function" then return self end
    opts = opts or {}
    if opts.detach then self.auth_sink = nil end
    local u = tostring(get_setting("username", "") or "")
    local p = tostring(get_setting("password", "") or "")
    local addr = tostring(get_setting("address", "") or "")
    if addr ~= "" then self.address = addr end
    if u ~= "" then self.username = u end
    if p ~= "" then self.password = p end
    if opts.login ~= false and not self.accessToken and u ~= "" and p ~= "" then
        self:login(u, p)
    end
    return self
end

--- 构造客户端
-- @param address 后端根地址，如 "http://192.168.31.51:7777"
function Client:new(address)
    return setmetatable({
        address = address or "http://127.0.0.1:7777",
        accessToken = nil,
        secureKey = nil,
        userNS = nil,
        username = nil,
        password = nil,
    }, self)
end

--- 检查后端连通性
-- 新后端把 health 放在根路径 /health；旧后端在 /reader3/health。 先试根路径，失败再回退到 /reader3/health，二者都兼容。
-- 超时给短（2.5s）：这条路径是「测试连接」和自检用的，用户等不起。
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

--- 鉴权参数落盘回调（0.6.106 token 持久化）
-- client 本身不持有 settings（它是纯网络层，autotest 里也会独立 new 一个）， 所以由 main.lua 把「写回设置」的函数注入进来；没注入时是空操作，
-- 这样独立 new 的 client（如自动更新验收）不会污染真实设置文件。
function Client:_persistAuth()
    if type(self.auth_sink) == "function" then
        Safe.safe(self.auth_sink, self)
    end
end

--- 登录，成功后自动保存鉴权参数（封面本地资源接口需要）
function Client:login(username, password)
    self.username, self.password = username, password
    Perf.begin("net_login")
    local res = self:httpPost(self.address .. "/reader3/login", {
        isLogin = true, username = username, password = password, code = "",
    }, { timeout = 8 })
    Perf.finish("net_login")
    assert(res.isSuccess, "登录失败: " .. tostring(res.errorMsg))
    -- 0.6.139：有的后端在「密码错误」时也返回 isSuccess=true，只是 data 里不带 accessToken。以前这种响应会被当成登录成功，于是改错密码后毫无提示
    -- （真机反馈「改错密码没有提示，改错账号反而有」）。没有令牌一律按失败处理。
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

--- 统一 URL 拼接（对应前端 url() 函数逻辑）
-- 注意：token 仍放在 query 上（老版本后端只认这个），同时 _authHeaders 会把
-- Authorization / X-Secure-Key / X-User-NS 一并带上（新版本契约）。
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

--- 鉴权头（接口文档 1.0.48.205+ 的官方约定：裸 token / secureKey / userNS）
-- 新后端三种都认；老后端忽略未知头，所以无条件加上是安全的。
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

--- 递归清洗 LuaJSON 解码结果：JSON null 会被解码成 function 哨兵值，
--- 直接用 tostring 会显示 "function: 0x..."，这里统一转成 nil。
local sanitizeJson = XUtil.sanitizeJson

--- 鉴权失败判定
-- 后端两种表现都要认：HTTP 401/403，以及 HTTP 200 但 isSuccess=false 且提示里带
-- token/登录/未授权（部分版本的 reader3 走后者）。
local function isAuthFailure(code, data)
    code = tonumber(code)
    if code == 401 or code == 403 then return true end
    local msg = type(data) == "table" and tostring(data.errorMsg or "") or ""
    local lower = msg:lower()
    -- 0.6.106：实测部分后端在 token 失效时返回的是 HTTP 400 + NEED_LOGIN， 而不是 401。原来的判定只认 401/403 和 200+关键词，认不出这个组合，
    -- 导致自愈不触发、整个会话所有接口都失败（书架空/目录空）。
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

--- 底层 GET：返回 ok, code, data(已清洗), raw_body
function Client:_rawGet(url, timeout)
    local chunks = {}
    local ok, code, _, err = Net.request({
        url = url, sink = ltn12.sink.table(chunks),
        headers = self:_authHeaders(),
    }, timeout)
    local body = table.concat(chunks)
    if not ok then return false, nil, nil, (err and tostring(err) or body) end
    local data, dec_err
    if body and body ~= "" then
        local ok_json_decode, decoded = Safe.probe(json.decode, body)
        if ok_json_decode then data = sanitizeJson(decoded) else dec_err = tostring(decoded) end
    end
    -- 200 但正文不是 JSON：多半是网关/代理插了一页 HTML，或后端空响应。
    -- 这里留一条可回查的现场，否则上层只会看到「JSON 解析失败」不知缘由。
    if data == nil and tonumber(code) == 200 then
        logger.warn(string.format("xread [diag] 200 非 JSON 正文 len=%d head=%s dec_err=%s",
            #body, tostring(body):sub(1, 60):gsub("[\r\n]", " "), tostring(dec_err)))
    end
    return true, code, data, body
end

--- 底层 POST(JSON body)：返回 ok, code, data(已清洗), raw_body
function Client:_rawPost(url, obj, timeout)
    local payload = json.encode(obj)
    local chunks = {}
    local ok, code, _, err = Net.request({
        url = url, method = "POST",
        source = ltn12.source.string(payload),
        headers = self:_authHeaders({
            ["Content-Type"] = "application/json; charset=utf-8",
            ["Content-Length"] = tostring(#payload),
        }),
        sink = ltn12.sink.table(chunks),
    }, timeout)
    local body = table.concat(chunks)
    if not ok then return false, nil, nil, (err and tostring(err) or body) end
    local data
    if body and body ~= "" then
        local ok_json_decode, decoded = Safe.probe(json.decode, body)
        if ok_json_decode then data = sanitizeJson(decoded) end
    end
    return true, code, data, body
end

--- token 失效后自愈：用已保存的账号重登一次
-- 用 _reauthorizing 标志挡住 login 内部 httpPost 的递归重登，防止死循环。
-- @return true 表示已拿到新 token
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
        -- 自愈拿到的新 token 也要写回设置，否则下次启动又用旧的失效 token
        self:_persistAuth()
    end)
    self._reauthorizing = false
    if not ok then self.accessToken = nil end
    return ok
end

--- 0.7.13：请求地址收口。
--- 地址栏允许直接粘贴 Web UI 链接（http://host:7777/#/），而 "#/" 是前端路由。
--- 调用方拼成 http://host:7777/#/ + /reader3/getChapterList 后，HTTP 里 # 之后整段
--- 都是 fragment 不发给服务端 → 服务端只收到 /，所有接口一律失败（真机表现为
--- 「换了新地址还是全部接口网络错误」）。这里在唯一漏斗上修：
---   1) "#/" 直接折成 "/"（不是把 # 之后整段丢掉——正文路由就挂在它后面）
---   2) 去掉残余 "#"（fragment 本来就不会发给服务端）
---   3) scheme 之后的重复斜杠压成一个（address 尾部带 / 时会拼出 //reader3/）
--- 注意 query 必须保留：?v= 与 accessToken= 都在 query 上。
local function clean_url(url)
    local u = tostring(url or "")
    if u == "" then return u end
    u = u:gsub("#/+", "/"):gsub("#", "")
    u = u:gsub("^(%a[%w+.-]*://)/+", "%1")
    -- 0.7.18（P2）：只压 path 段的重复斜杠，query 原样保留（参数值里出现 // 不能被改）。
    local q = u:find("?", 1, true)
    if q then
        return (u:sub(1, q - 1):gsub("([^:])//+", "%1/")) .. u:sub(q)
    end
    return (u:gsub("([^:])//+", "%1/"))
end
Client.clean_url = clean_url

--- 发起请求并在鉴权失败时自愈重试一次
-- @param opts { timeout=number, _no_auth_retry=boolean, _retried=boolean }
-- @return ok, code, data, raw
function Client:_request(method, url, obj, opts)
    opts = opts or {}
    url = clean_url(url)
    local timeout = tonumber(opts.timeout) or Client.DEFAULT_TIMEOUT
    local function once(t)
        if method == "GET" then
            return self:_rawGet(url, t)
        end
        return self:_rawPost(url, obj, t)
    end
    local ok, code, data, raw = once(timeout)
    if ok and isAuthFailure(code, data) and not opts._no_auth_retry then
        if self:_reauthorize() then
            ok, code, data, raw = once(timeout)   -- 只重试一次
        end
    end
    return ok, code, data, raw
end

--- GET 请求 -> table
-- @param opts 可选 { timeout=秒 }
function Client:httpGet(url, opts)
    local ok, code, data, raw = self:_request("GET", url, nil, opts)
    -- 报错只带路径不带 query：token 挂在 query 上，不能进日志/弹窗
    local path = tostring(url):match("^[^?]*" ) or tostring(url)
    if not ok then
        -- 0.7.19：raw 为空时原来打「网络错误 nil」，用户只看到个 nil。
        error("HTTP GET 失败: 网络错误 " .. tostring(raw or "无返回（超时或连接被拒）") .. " @" .. path, 0)
    end
    assert(tonumber(code) == 200, "HTTP GET 失败: " .. tostring(code) .. " @" .. path)
    assert(data, "JSON 解析失败 @" .. path)
    return data
end

--- POST 请求(JSON body) -> table
-- 非 200 时尽量解析后端 errorMsg，给出简洁错误（不回显 URL/token） @param opts 可选 { timeout=秒, retry=boolean }
--   retry=true 只用于**幂等**接口（读目录/读正文/搜索）。saveBook / deleteBook /
--   saveBookProgress 这类写操作绝不能重试，否则服务器会执行两次。
function Client:httpPost(url, obj, opts)
    if opts == true then opts = { retry = true } end        -- 兼容旧的布尔第三参
    opts = opts or {}
    local ok, code, data, raw = self:_request("POST", url, obj, opts)
    if not ok then
        -- 0.6.265（#11）：raw 为空原来打出「网络错误：nil」，补路径与占位说明。
        local ppath = tostring(url):match("^[^?]*") or tostring(url)
        error("网络错误：" .. tostring(raw or data or "无返回（超时或连接被拒）")
            .. " @" .. ppath, 0)
    end
    code = tonumber(code)
    if code ~= 200 then
        -- 5xx 且调用方声明幂等：重试一次（_retried 防无限递归）
        -- （code 理论上不会是 nil，但 (code or 0) 兜底，避免 nil 比较抛错）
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

--- 获取书架
-- 接口文档 1.0.48.205+ 把这个接口定成「唯一、干净、无副作用」的书架读接口： 入参为空、返回顺序即书架物理顺序（新书在前），展示字段由后端统一清洗。
-- 因此不再带 refresh 参数（新后端会忽略；老后端也只会多扫一次书源，纯浪费）。 旧调用点里的 getBookshelf(true) 保留形参，只是不再影响请求。
function Client:getBookshelf(_refresh, opts)
    opts = opts or {}
    Perf.begin("net_bookshelf")
    local res = self:httpGet(self:apiUrl("getBookshelf"),
        { timeout = tonumber(opts.timeout) or 12 })
    Perf.finish("net_bookshelf")
    assert(res.isSuccess, "获取书架失败: " .. tostring(res.errorMsg))
    return res.data or {}
end

--- 取书源详情（getBookInfo）。只用来补简介：书架里 intro 为空的书（有的书源
--- 抓取时没写简介），详情接口有时能给出；仍为空就交给 book_intro 走章节兜底。
--- 幂等读接口，允许 5xx 重试一次。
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

--- 获取某本书的目录（幂等读接口，允许 5xx 重试一次）
-- @param opts 可选 { refresh=1|0, timeout=秒 } refresh=0 吃后端已有缓存（点书秒开用这个，实测漫画源 0.2~1.2s）；
--   refresh=1 让后端重新从书源抓目录（**很慢**：实测漫画 21s+）， 只在后台子进程里做，绝不能在点书/开首页这种交互路径上阻塞。
-- v0.6.44 起默认改成 0：接口文档 v216 起后端自己缓存目录， 原来默认 1 等于每次点书都强制重抓一遍，漫画 21s 直接撞上 8s 超时，
-- 用户看到的就是「打开漫画 / 点更新 → 失败：连接超时」。
function Client:getChapterList(book, opts)
    opts = opts or {}
    local refresh = opts.refresh
    if refresh == nil then refresh = 0 end
    local timeout = tonumber(opts.timeout) or (refresh == 1 and 30 or 12)
    local params = { refresh = refresh, url = book.bookUrl }
    -- 文档给的是 GET（实测 0.2s，比 POST 快 5 倍）；旧后端只认 POST 时回退一次。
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
        -- 0.6.259：原样带出失败原因（timeout / NEED_LOGIN / 连接被重置），
        -- 不能是 E 号——用户和日志都要能看出到底哪一步没通。
        error("获取《" .. tostring(book.name or "?") .. "》目录失败："
            .. tostring(res_text or res), 0)
    end
    assert(res.isSuccess, "获取目录失败: " .. tostring(res.errorMsg))
    return res.data or {}
end

--- 获取某一章正文（HTML -> 纯文本）
-- v0.6.44：按接口文档 v214 传 bookUrl —— 服务端正文缓存 key = md5(book_url)， 不传就只能靠「按章节反查书架」猜，反查不到时缓存一律不命中，
-- 每次开书都要后端重新联网抓，慢到超时（漫画尤其明显）。
function Client:getBookContent(chapter, book)
    -- 0.6.260：目录还没就绪 / 索引越界时调用方会传 nil，原来直接 chapter.url 崩成
    -- EM0001 弹窗（11/12/13 三条用例都是这个）。这里当「取不到」返回 nil，由调用方走兜底。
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

--- 获取某一章的原始 HTML（漫画需提取图片 URL）
-- opts.retry / opts.timeout 可覆盖：开章同步兜底用「不重试 + 10s」，避免最坏 30s 卡 UI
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

--- 从 HTML 中提取所有图片 URL
-- 漫画站的懒加载属性没有统一标准：src / data-src / data-original / data-echo /
-- data-url / original / srcset / <source>，还有直接写在 CSS background 和裸文本里的。
-- 只认 src 会把漫画判定成一堆 data:image/gif 占位图，从而走错小说分支。
function Client:extractImageUrls(html)
    local urls = {}
    if type(html) ~= "string" then return urls end
    local seen = {}
    local function push(u)
        if type(u) ~= "string" then return end
        u = u:gsub("^%s+", ""):gsub("%s+$", "")
        -- 跳过 data URI、空串、纯占位符
        if u == "" or u:sub(1, 5) == "data:" then return end
        if u:lower() == "javascript:void(0)" or u == "#" then return end
        if seen[u] then return end
        seen[u] = true
        urls[#urls + 1] = u
    end
    -- 一个标签里按「真实图优先、占位图兜底」的顺序扫所有可能的属性。
    -- 大小写不敏感（[Aa] 这种写法），属性名两侧允许空白与单双引号。
    local function scan_tag(tag)
        local value = function(name)
            local pat = "[%s\"']" .. name .. "%s*=%s*[\"']([^\"']+)[\"']"
            return tag:match(pat) or tag:match("^%s*" .. name .. "%s*=%s*[\"']([^\"']+)[\"']")
        end
        -- 真实图属性优先；src 放最后，避免 data: 占位抢在前面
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
                -- srcset="a.jpg 1x, b.jpg 2x"：只取第一段
                if name:lower():find("srcset", 1, true) then u = u:match("^%s*([^,]+)") end
                push(u)
            end
        end
    end
    for tag in html:gmatch("<%s*[Ii][Mm][Gg][^>]*>") do scan_tag(tag) end
    for tag in html:gmatch("<%s*[Ss][Oo][Uu][Rr][Cc][Ee][^>]*>") do scan_tag(tag) end
    -- 有些漫画源把图写进 CSS：background-image:url('...') / style="url(...)"
    for u in html:gmatch("[Uu][Rr][Ll]%s*%(%s*[\"']?([^\"')]+)[\"']?%s*%)") do
        if u:match("%.[Jj][Pp][Ee]?[Gg]$") or u:match("%.[Pp][Nn][Gg]$")
            or u:match("%.[Ww][Ee][Bb][Pp]$") or u:match("%.[Gg][Ii][Ff]$") then
            push(u)
        end
    end
    return urls
end

--- 保存阅读进度（写操作，不重试）
-- 接口文档 4.4 的字段是 bookUrl / durChapterIndex，老后端认 url / index；
-- 两套一起发（后端忽略未知字段），换后端也不会静默丢进度。
function Client:saveBookProgress(book, index)
    local res = self:httpPost(self:apiUrl("saveBookProgress"), {
        url = book.bookUrl, index = index,
        bookUrl = book.bookUrl, durChapterIndex = index,
        name = book.name, author = book.author,
    }, { timeout = 5 })
    return res
end

--- 获取后端版本（getVersionUpdate 的 currentVersion；失败返回 nil + 原因，不影响调用方）
-- 0.6.179：原来 2.5s 超时 + 只认 res.data.currentVersion，真机「关于本机」经常直接显示
-- 「后端版本：未知」且没有任何原因：本地 LAN 后端忙一秒、或者换了后端字段名，都算失败。
-- 现在：①超时放到 4s；②兼容 data.version / 顶层 currentVersion；③接口失败再退一步读
-- /health 里的版本字段（很多后端 health 会带 version）；④把最后一次失败原因返回给界面。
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
        -- 0.7.19：失败原因取原文（第三个返回值），只取第二个是 E 号
        last_err = tostring(res_text or res)
    end
    -- 兜底：/health 一般不需要 token，能拿到说明「连得上但版本接口没给」
    local ok_h, hres = Safe.safe(function() return self:health({ timeout = 3 }) end)
    if ok_h and type(hres) == "table" then
        local d = hres.data
        local v = (type(d) == "table" and (d.version or d.currentVersion or d.serverVersion))
            or hres.version
        if v and tostring(v) ~= "" then return tostring(v) end
    end
    return nil, last_err
end

--- 带缓存信息的书架（接口文档 3.2）
-- ⚠️ 契约变更：1.0.48.205 起**无入参**，返回整个书架数组，每本书多一个 cachedChapterCount 字段（服务端已缓存章节数）；旧版本传 url 只返回单本。
-- 另外它会在后台触发目录预取（延迟 15s、限流 8 本），比 getBookshelf 重， 所以只有真的要显示「服务器已缓存 N 章」时才调它。
-- @return Book[]（每项带 cachedChapterCount）
function Client:getShelfBookWithCacheInfo(opts)
    opts = opts or {}
    local res = self:httpGet(self:apiUrl("getShelfBookWithCacheInfo"),
        { timeout = tonumber(opts.timeout) or 8 })
    if type(res) ~= "table" or not res.isSuccess then
        -- 0.7.19：res 是 table 时取 errorMsg；缺失时给兜底句，不再打「nil」
        local why = type(res) == "table" and tostring(res.errorMsg or "") or ""
        if why == "" then why = "鉴权失败或后端返回异常" end
        error("获取书架缓存信息失败: " .. why, 0)
    end
    local data = res.data
    if type(data) ~= "table" then return {} end
    -- 兼容旧后端（传 url 时返回单个 Book 对象）
    if data.bookUrl or data.name then return { data } end
    return data
end

--- 从 getShelfBookWithCacheInfo 的结果里取某本书的服务器缓存章节数
-- @return number|nil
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

--- 获取全部书源（legado 格式列表：bookSourceName/bookSourceUrl/bookSourceType/enabled...）
function Client:getBookSources()
    local res = self:httpGet(self:apiUrl("getBookSources"), { timeout = 8 })
    assert(res.isSuccess, "获取书源失败: " .. tostring(res.errorMsg))
    return res.data or {}
end

--- 在指定书源搜索书籍（失败/无结果返回空表，不抛错，便于轮询换源）
-- @param timeout 可选，单次搜索超时秒数（多源轮询时给短超时）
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

--- 保存书籍到服务器书架（换源后更新 bookUrl/origin；搜书加入书架）
-- 契约变更（1.0.48.205+）：新书由后端插到书架**最前面**（insert(0)），已存在的书 更新时保持原位；展示字段由后端清洗。所以本地缓存不能再假设「新书在末尾」，
-- 保存后要拉一次 getBookshelf 重排（调用方已经这么做）。 @return 保存后的 Book（失败返回 false）
function Client:saveBook(book)
    -- wordCount 在后端是 **string**：传数字会 422
    -- （Failed to deserialize ... wordCount: invalid type: integer, expected a string）， 表现就是「换源/加入书架」静默失败。
    local wc = book.wordCount
    if wc == nil then wc = "" else wc = tostring(wc) end
    local res = self:httpPost(self:apiUrl("saveBook"), {
        name = book.name,
        author = book.author,
        bookUrl = book.bookUrl,
        origin = book.origin,
        tocUrl = book.tocUrl or book.bookUrl,
        coverUrl = book.coverUrl,
        intro = book.intro,
        kind = book.kind,
        wordCount = wc,
    }, { timeout = 8 })
    if res.isSuccess ~= true then return false end
    if type(res.data) == "table" then return res.data end
    return true
end

--- 从书架移除书籍（reader3 deleteBook；cleanupCache=true 同时清服务器缓存）
-- 0.6.186（O1）：后端要求 bookSourceUrl 才能定位书源，只发 bookUrl 时返回
-- 400「bookSource or bookSourceUrl required」，删除直接失败。saveBook / getBookContent 两处一直是带 origin 的，这里补齐同一口径。
function Client:deleteBook(book)
    local res = self:httpPost(self:apiUrl("deleteBook"), {
        bookUrl = tostring(book.bookUrl or ""),
        bookSourceUrl = tostring(book.origin or ""),
        cleanupCache = "true",
    }, { timeout = 10 })
    return res.isSuccess == true
end

--- 删除某本书的正文缓存（count 全部）
function Client:deleteBookCache(book)
    local res = self:httpPost(self:apiUrl("deleteBookCache"), {
        bookUrl = book.bookUrl,
    }, { timeout = 10 })
    return res
end

--- 图片单张最大字节数（默认 12MB）：超过就中断，避免异常响应把内存打满
local MAX_IMAGE_BYTES = 12 * 1024 * 1024

--- 下载图片到内存（返回 string 或 nil, err）
-- 用自定义 sink 做两件事：限制累计大小、超限立刻中断传输。 @param timeout 单张超时秒数（默认 12；漫画 CDN 正常 0.15s 一张，
--   20s 的旧值只会让一张卡住的图把整页拖死）
function Client:downloadImage(url, max_bytes, referer, timeout)
    -- 协议相对 URL（//oss.mkzcdn.com/xxx.jpg）在 socket.http 里没有 scheme 会失败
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
    -- 漫画站普遍校验 Referer：不带就返回 403 或一张 1x1 防盗图，
    -- 表现为「图片加载不出来」。用书源域名作 Referer 最通用。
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

----------------------------------------------------------------------
--- 整本预缓存：调用 GET /reader3/cacheBookSSE，消费 SSE 流
--- 后端逐章并发缓存到服务器磁盘（storage/<用户>/<书>/<章MD5>.txt）
--- @param book        书籍对象（需 bookUrl）
--- @param opts        { count=0(全部), concurrentCount=8, refresh=0, timeout=秒 }
--- @param on_progress function(info)  每收到一条 data 事件回调
---                    info = { cachedCount=, successCount=, failedCount=, isEnd=bool }
--- 注意：这是长连接，调用方必须放到子进程/协程里跑，不要占 UI 线程（见 main.lua）。
----------------------------------------------------------------------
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
    -- SSE 事件以空行(\n\n)分隔；每次收到数据块就尝试解析完整事件
    local chunk_sink = function(chunk, err)
        if not chunk then
            -- 流结束，处理残留 buffer
            if buffer ~= "" then self:_parseSSEChunk(buffer, on_progress) end
            return true
        end
        buffer = buffer .. chunk
        -- 反复切出以 \n\n 分隔的完整事件
        while true do
            local s, e = buffer:find("\r?\n\r?\n")
            if not s then break end
            local event = buffer:sub(1, s - 1)
            buffer = buffer:sub(e + 1)
            self:_parseSSEChunk(event, on_progress)
        end
        return true
    end
    -- 长连接：默认不设总超时（timeout=nil 表示沿用当前全局值），
    -- 由调用方的子进程/可取消进度控制生命周期。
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

--- 解析单条 SSE 事件文本 -> 回调
function Client:_parseSSEChunk(event, on_progress)
    if not on_progress or not event then return end
    local is_end = false
    local data_line = nil
    for line in event:gmatch("[^\r\n]+") do
        if line:sub(1, 6) == "event:" then
            -- 事件名必须整体比较。原来用 sub(7):match("end") 是子串匹配，
            -- "event: pending" / "event: append" 都会被误判成结束。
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
            -- 后端在 data 里自带 isEnd 时以它为准，event 名只作为补充信号
            info.isEnd = info.isEnd == true or is_end
            on_progress(info)
        end
    end
end

return Client
