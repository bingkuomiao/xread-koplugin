-- xread.koplugin/xread/net/client.lua 网络层：封装 xread-fpk /reader3/* 的接口
-- 逻辑来自已实测通过的 test_network.lua，只依赖 KOReader 自带模块 (socket.http / ltn12 / dkjson)，无需额外安装 
local Safe = require("xread.core.err").scope("client")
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
Client.request = Net.request
local Http = require("xread.net.client_http").setup{ Safe = Safe, Perf = Perf, XUtil = XUtil, json = json, Net = Net }
Client.DEFAULT_TIMEOUT = Http.DEFAULT_TIMEOUT
for name, fn in pairs(Http.methods) do Client[name] = fn end
local write_err = Http.write_err
local ClientHelpers = type(Net.setupClientHelpers) == "function"
    and Net.setupClientHelpers{ Safe = Safe, json = json } or {}
function Client:toText(html)
    return ClientHelpers.htmlToText(html)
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
local function is_absent_shelf_msg(msg)
    msg = tostring(msg or "")
    return msg:find("书架书籍不存在", 1, true) ~= nil
        or msg:find("书籍未加入书架", 1, true) ~= nil
        or msg:find("书籍不存在", 1, true) ~= nil
end
local function expand_chapter_vars(list, book)
    if type(list) ~= "table" then return list end
    local vars, lower = {}, {}
    local function scan(u)
        for k, v in tostring(u or ""):gmatch("[?&]([%w_%-%.]+)=([^&#]+)") do
            v = v:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
            if vars[k] == nil then vars[k] = v end
            local lk = k:lower()
            if lower[lk] == nil then lower[lk] = v end
        end
    end
    scan(book and book.bookUrl); scan(book and book.tocUrl); scan(book and book.origin)
    for _i, ch in ipairs(list) do
        if type(ch) == "table" then
            for _, key in ipairs({ "url", "chapterUrl" }) do
                local u = ch[key]
                if type(u) == "string" and u:find("@get:", 1, true) then
                    ch[key] = u:gsub("@get:{(.-)}", function(k)
                        local v = lower[k:lower()] or vars[k]
                        if v == nil or v == "" then return "@get:{" .. k .. "}" end
                        return v
                    end)
                end
            end
        end
    end
    return list
end
function Client:getChapterList(book, opts)
    opts = opts or {}
    local refresh = opts.refresh
    if refresh == nil then refresh = 0 end
    local timeout = tonumber(opts.timeout) or (refresh == 1 and 30 or 12)
    local params = { refresh = refresh, url = book.bookUrl, bookSourceUrl = book.origin }
    local ok_res, res, res_text = Safe.safe(function()
        return self:httpGet(self:apiUrl("getChapterList", params), { timeout = timeout })
    end)
    if not ok_res then
        ok_res, res, res_text = Safe.safe(function()
            return self:httpPost(self:apiUrl("getChapterList"), {
                refresh = refresh, url = book.bookUrl, bookSourceUrl = book.origin,
            }, { retry = true, timeout = timeout })
        end)
    end
    if not ok_res then
        error("获取《" .. tostring(book.name or "?") .. "》目录失败："
            .. tostring(res_text or res), 0)
    end
    assert(res.isSuccess, "获取目录失败: " .. tostring(res.errorMsg))
    return expand_chapter_vars(res.data or {}, book)
end
function Client:getBookContent(chapter, book)
    if type(chapter) ~= "table" then return nil end
    Perf.begin("net_content")
    local res = self:httpPost(self:apiUrl("getBookContent"), {
        chapterUrl = XUtil.chapterUrl(chapter),
        bookUrl = book and book.bookUrl or nil,
        bookSourceUrl = book and book.origin or nil,
        refresh = 0,
    }, { retry = true, timeout = 12 })
    Perf.finish("net_content")
    assert(res.isSuccess, "获取正文失败: " .. tostring(res.errorMsg))
    return ClientHelpers.htmlToText(res.data or "")
end
function Client:getBookContentRaw(chapter, book, opts)
    if type(chapter) ~= "table" then return nil end
    opts = opts or {}
    local res = self:httpPost(self:apiUrl("getBookContent"), {
        chapterUrl = XUtil.chapterUrl(chapter),
        bookUrl = book and book.bookUrl or nil,
        bookSourceUrl = book and book.origin or nil,
        refresh = 0,
    }, { retry = opts.retry ~= false, timeout = tonumber(opts.timeout) or 15 })
    assert(res.isSuccess, "获取正文失败: " .. tostring(res.errorMsg))
    return res.data or ""
end
function Client:extractImageUrls(html)
    return ClientHelpers.extractImageUrls(html)
end
function Client:saveBookProgress(book, index, opts)
    opts = opts or {}
    local event_at = tonumber(opts.clientUpdatedAt) or XUtil.nowMs()
    event_at = XUtil.normTime(event_at)
    if event_at <= 0 then event_at = XUtil.nowMs() end
    local cid = opts.clientId or self:getClientId()
    local position = opts.position or (type(book) == "table" and (tonumber(book.durChapterIndex) == nil or tonumber(book.durChapterIndex) == tonumber(index)) and book.durChapterPos) or nil
    local payload = {
        bookUrl = book.bookUrl, index = index,
        clientUpdatedAt = event_at,
        clientId = cid, source = opts.source or "reader",
    }
    if position ~= nil then payload.position = tonumber(position) or 0 end
    if book.durChapterTitle and (tonumber(book.durChapterIndex) == nil or tonumber(book.durChapterIndex) == tonumber(index)) then payload.durChapterTitle = book.durChapterTitle end
    local ok, code, res, raw, headers = self:_writeJson("saveBookProgress", payload, { timeout = 5 })
    if not ok then
        error("网络错误：" .. tostring(raw or "无返回（超时或连接被拒）") .. " @/reader3/saveBookProgress", 0)
    end
    if tonumber(code) ~= 200 then
        local msg = type(res) == "table" and res.errorMsg or nil
        if is_absent_shelf_msg(msg) or is_absent_shelf_msg(raw) then
            return { isSuccess = true, accepted = false, deleted = true }
        end
        error(write_err(code, res, raw) .. " @/reader3/saveBookProgress", 0)
    end
    if type(res) ~= "table" or res.isSuccess == false then
        if type(res) == "table" and is_absent_shelf_msg(res.errorMsg) then
            return { isSuccess = true, accepted = false, deleted = true }
        end
        error("保存进度失败: " .. tostring(type(res) == "table" and res.errorMsg or "响应异常"), 0)
    end
    self:_captureShelfMeta(res.data, headers)
    local data = res.data
    if type(data) == "table" and data.accepted == false and type(data.progress) == "table" then
        local p = data.progress
        local prev_idx = tonumber(book.durChapterIndex)
        local p_idx = tonumber(p.durChapterIndex)
        local chapter_changed = p_idx and p_idx ~= prev_idx
        if p_idx then book.durChapterIndex = p_idx end
        local p_pos = tonumber(p.durChapterPos)
        if p_pos then
            book.durChapterPos = p_pos
        elseif chapter_changed then
            book.durChapterPos = 0
        end
        if tonumber(p.durChapterTime) then book.durChapterTime = XUtil.normTime(p.durChapterTime) end
        if chapter_changed then
            book.durChapterTitle = nil
            book.durChapterNo, book.durChapterNoAt = nil, nil
        end
        local p_title = p.durChapterTitle and tostring(p.durChapterTitle) or ""
        if p_title ~= "" then book.durChapterTitle = p.durChapterTitle end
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
    if tonumber(code) ~= 200 then
        local msg = type(res) == "table" and res.errorMsg or nil
        if is_absent_shelf_msg(msg) or is_absent_shelf_msg(raw) then
            logger.info("xread deleteBook idempotent absent code=" .. tostring(code) .. " book=" .. tostring(book.name or ""))
            return true
        end
        error(write_err(code, res, raw) .. " @/reader3/deleteBook", 0)
    end
    self:_captureShelfMeta(type(res) == "table" and res.data or nil, headers)
    if type(res) == "table" and res.isSuccess == true then return res.data or true end
    if type(res) == "table" and is_absent_shelf_msg(res.errorMsg) then return true end
    error("删除失败: " .. tostring(type(res) == "table" and res.errorMsg or "响应异常") .. " @/reader3/deleteBook", 0)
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
function Client:downloadImage(url, max_bytes, referer, timeout)
    return ClientHelpers.downloadImage(self, url, max_bytes, referer, timeout)
end
function Client:cacheBookSSE(book, opts, on_progress)
    return ClientHelpers.cacheBookSSE(self, book, opts, on_progress)
end
function Client:_parseSSEChunk(event, on_progress)
    return ClientHelpers.parseSSEChunk(self, event, on_progress)
end
return Client
