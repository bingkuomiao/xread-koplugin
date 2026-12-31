-- xread.koplugin/xread/cache/cover_cache.lua 封面缓存：经后端统一接口取图 -> 指定尺寸缩略图 PNG，落到本地缓存目录。 统一接口（本地/网络书通用）：GET /reader3/cover?path=<原值>&accessToken=<token>&secureKey=<key> path 直接放 customCoverUrl || coverUrl 原值，无需区分本地/网络书： · 网络书：http(s) 封面 URL（后端不读鉴权参数，未登录也能取） · 本地 EPUB 内嵌封面：/reader3/localEpubAsset?bookUrl=<编码>&path=<编码>（需有效 token） 缓存 key 带尺寸，界面改版后不会误用旧的小图。
local Safe = require("xread.core.err").scope("covercache")
local ffi = require("ffi")
local md5 = require("ffi/sha2").md5
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local JC = require("xread.data.json_cache")
local CoverIndex = {}
CoverIndex.__index = CoverIndex
function CoverIndex.new(dir)
    return setmetatable({ dir = dir, map = nil, sig = nil }, CoverIndex)
end
function CoverIndex:invalidate()
    self.map = nil
    self.sig = nil
end
function CoverIndex:_ensure()
    local sig = 0
    local ok_m, mtime = Safe.probe(lfs.attributes, self.dir, "modification")
    if ok_m then sig = tonumber(mtime) or 0 end
    if self.map and self.sig == sig then return self.map end
    local map = {}
    local ok, iter, obj = Safe.probe(lfs.dir, self.dir)
    if ok then
        for name in iter, obj do
            if type(name) == "string" then
                local fp = name:match("^(%x%x%x%x%x%x%x%x)%-%x+%.png$")
                if fp and not map[fp] then map[fp] = name end
            end
        end
    end
    self.map, self.sig = map, sig
    return map
end
function CoverIndex:path_for(fp)
    if not fp or fp == "" then return nil end
    local name = self:_ensure()[fp]
    if not name then return nil end
    local path = self.dir .. "/" .. name
    local f = io.open(path, "rb")
    if f then f:close() return path end
    -- 文件被外部清掉：丢弃旧索引重扫一次
    self:invalidate()
    name = self:_ensure()[fp]
    if not name then return nil end
    path = self.dir .. "/" .. name
    f = io.open(path, "rb")
    if not f then return nil end
    f:close()
    return path
end
local CoverCache = {}
CoverCache.__index = CoverCache
-- - @param client_getter function|nil 延迟返回已登录 client（封面鉴权参数 / 401 重登）
function CoverCache:new(cache_dir, base_url, client_getter, request)
    util.makePath(cache_dir)
    local o = setmetatable({
        dir = cache_dir, base_url = base_url, client_getter = client_getter, request = request,
        cover_index = CoverIndex.new(cache_dir),
    }, self)
    return o
end
function CoverCache:keyFor(book, max_w, max_h)
    local seed = tostring(book.bookUrl or "") .. "|"
        .. tostring(book.coverUrl or "") .. "|"
        .. tostring(book.customCoverUrl or "") .. "|"
        .. tostring(max_w or 0) .. "x" .. tostring(max_h or 0)
    return md5(seed)
end
-- - 这本书有没有可取的封面源。 - 网络书的封面在 coverUrl，本地书的封面几乎都只写在 customCoverUrl 上 - （后端对 local-txt/local-epub 不返回 coverUrl）。以前各处只判 coverUrl， - 本地书的封面就永远进不了下载队列，只能显示占位色块。
function CoverCache:sourceFor(book)
    if type(book) ~= "table" then return nil end
    local v = book.customCoverUrl
    if type(v) == "string" and v ~= "" then return v end
    v = book.coverUrl
    if type(v) == "string" and v ~= "" then return v end
    return nil
end
-- - 书籍指纹（DJB2）：让文件名带上「哪本书」这一维，删书时可按前缀批量清理。 只用 md5(seed) 当文件名时，删书根本找不到这些文件，covers/*.png 永久残留。
local function bookFingerprint(book)
    local url = tostring(book.bookUrl or "")
    local h = 5381
    for i = 1, #url do
        h = (h * 33 + url:byte(i)) % 4294967296
    end
    return string.format("%08x", h)
end
function CoverCache:fileNameFor(book, max_w, max_h)
    return bookFingerprint(book) .. "-" .. self:keyFor(book, max_w, max_h) .. ".png"
end
function CoverCache:pathFor(book, max_w, max_h)
    local path = self.dir .. "/" .. self:fileNameFor(book, max_w, max_h)
    local f = io.open(path, "rb")
    if f then
        local head = f:read(4)
        f:close()
        if head and head:sub(1, 4) == "\137PNG" then return path end
    end
    return nil
end
-- - 这本书已经缓存过的任意尺寸封面（不要求尺寸匹配）。 本地书架要复用「我的书架」的封面，但它只知道书名、不知道当初按哪个尺寸取的图； 按指纹前缀扫一遍比自己再下一次图便宜得多（离线时也只有这条能成）。
function CoverCache:anyPathFor(book)
    if not book or not book.bookUrl then return nil end
    return self.cover_index:path_for(bookFingerprint(book))
end
-- - 取这本书能用的封面路径：先精确尺寸，再退回任意尺寸。 0.6.274：书架页/首页/后台重试各用各的尺寸算键，任何一处尺寸变化都会让 pathFor 落空 → 明明本地有图却显示占位、下次又重下一遍（用户看到的 「封面反复加载」）。尺寸不匹配时拿旧尺寸的图拉伸显示，也比重下便宜得多。
function CoverCache:bestPathFor(book, max_w, max_h)
    local path = self:pathFor(book, max_w, max_h)
    if path then return path end
    return self:anyPathFor(book)
end
-- - 封面缓存占用：{ bytes =, files = }（0.6.280） 以前封面缓存没有任何上限：删书会清，但「下载过又没删」的书会一直留着， 每本书每个尺寸一张 PNG，翻几轮改版就悄悄占满几百 MB，而容量面板上只显示 章节分片和漫画包两项，用户看不出磁盘去哪了。
function CoverCache:stats()
    -- 0.7.5：单层文件遍历统一走 data/json_cache（原来这里手写一遍 lfs.dir）；0.8.5 计入 BB8 旁路。
    local p, r = JC.flat_stats(self.dir, "%.png$"), JC.flat_stats(self.dir, "%.bb8$")
    return { bytes = p.bytes + r.bytes, files = p.files + r.files }
end
-- - 按最久未用回收封面缓存，压到 max_mb 以内（0.6.280）。 可以随便删：pathFor 每次都会校验 PNG 头，删掉的封面下次用到时自动重下， 最坏情况是首页多一次下载，不会出现「索引说有、读出来是坏图」。 @param max_mb 上限（MB） @param protect_prefix 文件名前缀，命中的不删（当前打开那本书的指纹） @return 删除文件数, 释放字节数
function CoverCache:trim(max_mb, protect_prefix)
    max_mb = tonumber(max_mb) or 0
    if max_mb <= 0 then return 0, 0 end
    local ok, iter, obj = Safe.probe(lfs.dir, self.dir)
    if not ok then return 0, 0 end
    local limit = max_mb * 1024 * 1024
    local total, entries, raws = 0, {}, {}
    for name in iter, obj do
        if type(name) == "string" and name:match("%.png$") then
            local path = self.dir .. "/" .. name
            local ok_a, size = Safe.probe(lfs.attributes, path, "size")
            local ok_m, mtime = Safe.probe(lfs.attributes, path, "modification")
            size = (ok_a and tonumber(size)) or 0
            mtime = (ok_m and tonumber(mtime)) or 0
            total = total + size
            local protected = protect_prefix and name:sub(1, #protect_prefix) == protect_prefix
            if not protected then
                entries[#entries + 1] = { name = name, path = path, size = size, mtime = mtime }
            end
        elseif type(name) == "string" then
            local base = name:match("^(.-%.png)%.%d+x%d+%.bb8$")
            if base then
                local rpath = self.dir .. "/" .. name
                local ok_s, rsize = Safe.probe(lfs.attributes, rpath, "size")
                rsize = (ok_s and tonumber(rsize)) or 0
                total = total + rsize
                raws[base] = raws[base] or {}
                raws[base][#raws[base] + 1] = { path = rpath, size = rsize }
            end
        end
    end
    if total <= limit then return 0, 0 end
    table.sort(entries, function(a, b) return a.mtime < b.mtime end)
    local removed, freed = 0, 0
    for _i, e in ipairs(entries) do
        if total - freed <= limit then break end
        local ok_rm = Safe.probe(os.remove, e.path)
        if ok_rm then
            removed = removed + 1
            freed = freed + e.size
            for _j, r in ipairs(raws[e.name] or {}) do
                if Safe.probe(os.remove, r.path) then freed = freed + r.size end
            end
        end
    end
    if removed > 0 then self.cover_index:invalidate() end
    return removed, freed
end
-- - 删除某本书的全部封面缓存（所有尺寸变体） 文件名为 <指纹>-<md5>.png，按前缀扫一遍即可。
function CoverCache:removeBook(book)
    if not book or not book.bookUrl then return 0 end
    local prefix = bookFingerprint(book) .. "-"
    local ok, iter, obj = Safe.probe(lfs.dir, self.dir)
    if not ok then return 0 end
    local targets = {}
    for name in iter, obj do
        if name:sub(1, #prefix) == prefix and (name:match("%.png$") or name:match("%.bb8$")) then
            targets[#targets + 1] = self.dir .. "/" .. name
        end
    end
    for _, p in ipairs(targets) do Safe.probe(os.remove, p) end
    if #targets > 0 then self.cover_index:invalidate() end
    return #targets
end
local MAX_COVER_BYTES = 12 * 1024 * 1024
local function fetch(url, request)
    if not request then return nil, "no request" end
    local chunks, total, overflow = {}, 0, false
    local sink = function(chunk)
        if not chunk then return 1 end
        total = total + #chunk
        if total > MAX_COVER_BYTES then
            overflow = true
            return nil, "cover too large"
        end
        chunks[#chunks + 1] = chunk
        return 1
    end
    -- 封面走懒加载队列，一张卡太久会拖累翻页交互：单张 8s；超时由 http_client 统一管理（结束后必定恢复全局值，原来手写 saved/restore 抛错会永久改 TIMEOUT）。 带 Referer 绕过部分站点的防盗链
    local referer = url:match("^(%w+://[^/]+)")
    local ok, code = request({
        url = url,
        sink = sink,
        headers = {
            ["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
            -- 后端已在 get_cover 命中/下载后把 AVIF/HEIC 转成 JPEG 并回写缓存； 这里只声明 KOReader 真正能解的格式，不再主动索要 AVIF。
            ["Accept"] = "image/jpeg,image/png,image/webp,image/gif,image/*;q=0.8",
            ["Referer"] = referer,   -- 必须是 key-value，否则 luasocket 不会发送该头
        },
    }, 8)
    if overflow then return nil, "image too large" end
    if not ok then return nil, "network error" end
    if tonumber(code) ~= 200 then
        -- 把响应体一并带回：后端鉴权失败返回的是 400 + {"errorMsg":"NEED_LOGIN"}， 光看状态码没法区分「token 过期」和「本地 EPUB 地址本来就无效」。
        return nil, "HTTP " .. tostring(code), table.concat(chunks)
    end
    local data = table.concat(chunks)
    if #data < 100 then return nil, "too small" end
    -- 魔数校验：后端偶发把 HTML 错误页/损坏数据当封面返回， 直接交给 MuPDF 解码会抛 "unknown image file format" 未捕获异常。
    local head = data:sub(1, 12)
    local is_image = head:sub(1, 8) == "\137PNG\r\n\26\n"        -- PNG
        or head:sub(1, 3) == "\255\216\255"                      -- JPEG
        or head:sub(1, 4) == "GIF8"                              -- GIF
        or (head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP") -- WebP
        or head:sub(1, 2) == "BM"                                -- BMP
    if not is_image then return nil, "not an image" end
    return data
end
-- - 居中裁剪填满，保持比例不变形。
function CoverCache:storeFromData(book, data, max_w, max_h)
    max_w = max_w or 160
    max_h = max_h or 220
    local RenderImage = require("ui/renderimage")
    local Blitbuffer = require("ffi/blitbuffer")
    local key = self:keyFor(book, max_w, max_h)
    local tmp = self.dir .. "/.src_" .. key
    local dst = self.dir .. "/" .. self:fileNameFor(book, max_w, max_h)
    local bb8_rel = "." .. tostring(max_w) .. "x" .. tostring(max_h) .. ".bb8"
    local f = io.open(tmp, "wb")
    if not f then return nil, "cannot write temp" end
    local wok = f:write(data); local cok = f:close()
    if not (wok and cok) then os.remove(tmp); return nil, "cannot write temp" end
    local ok, result, result_text = Safe.safe(function()
        local source = RenderImage:renderImageFile(tmp, false)
        assert(source, "decode failed")
        local sw, sh = source:getWidth(), source:getHeight()
        assert(sw > 0 and sh > 0, "bad dims")
        local factor = math.max(max_w / sw, max_h / sh)
        local cw = math.max(max_w, math.ceil(sw * factor))
        local ch = math.max(max_h, math.ceil(sh * factor))
        local filled = RenderImage:scaleBlitBuffer(source, cw, ch, true)
        local out = Blitbuffer.new(max_w, max_h, Blitbuffer.TYPE_BB8) -- 0.8.1: 灰度 PNG，体积约减 3 倍、解码更快
        local ox = math.floor((cw - max_w) / 2)
        local oy = math.floor((ch - max_h) / 2)
        out:blitFrom(filled, 0, 0, ox, oy, max_w, max_h)
        -- 必须和 pathFor() 用同一套命名，否则写进去的文件永远查不到。
        -- 先写同目录临时文件再原子替换，避免写一半破坏已有封面。
        local png_tmp = dst .. ".tmp"
        local bb8_path = dst .. bb8_rel
        local bb8_tmp = bb8_path .. ".tmp"
        Safe.probe(os.remove, png_tmp)
        Safe.probe(os.remove, bb8_tmp)
        out:writePNG(png_tmp)
        local ok_sz, png_size = Safe.probe(lfs.attributes, png_tmp, "size")
        assert(ok_sz and tonumber(png_size) and tonumber(png_size) > 0, "png write failed")
        local bb8_ok = false
        local rf = io.open(bb8_tmp, "wb")
        if rf then
            local wok = rf:write(ffi.string(out.data, max_w * max_h))
            local cok = rf:close()
            bb8_ok = wok ~= nil and cok
        end
        if os.rename(png_tmp, dst) == nil then
            os.remove(png_tmp)
            os.remove(bb8_tmp)
            error("rename png failed")
        end
        if not (bb8_ok and os.rename(bb8_tmp, bb8_path)) then
            os.remove(bb8_tmp)
            os.remove(bb8_path)
        end
        filled:free(); out:free(); source:free()
        return dst
    end)
    Safe.probe(os.remove, dst .. ".tmp")
    Safe.probe(os.remove, dst .. bb8_rel .. ".tmp")
    if ok and result then self.cover_index:invalidate() end
    os.remove(tmp)
    if ok and result then return result end
    -- 0.7.19：失败原因取原文（第三个返回值），不要写回 E 号
    return nil, tostring(result_text or result)
end
-- URL encode（后端 cover 代理要求 path 参数）
local function urlencode(s)
    s = tostring(s or "")
    local out = s:gsub("[^%w_%.%~%-]", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
    return out
end
-- - 构造统一封面接口 URL：后端 getCoverUrl 零判断，所有封面都带鉴权参数。 - 远程 URL 后端根本不读鉴权参数（无效/过期 token 不影响），本地书则必须有有效 token。
function CoverCache:coverApiUrl(source)
    local client = self.client_getter and self.client_getter()
    -- 地址以 client 为准：用户在设置里改 IP/端口后 client.address 会立刻更新， 而 CoverCache 是插件 init 时建的，base_url 是那一刻的快照—— 只看 base_url 会导致换地址后封面继续往旧地址请求。
    local base = (client and client.address and client.address ~= "" and client.address)
        or self.base_url
    if not base or base == "" then return nil, "no base url" end
    local url = base .. "/reader3/cover?path=" .. urlencode(source)
    if client then
        if client.accessToken then
            url = url .. "&accessToken=" .. urlencode(client.accessToken)
        end
        if client.secureKey then
            url = url .. "&secureKey=" .. urlencode(client.secureKey)
        end
        if client.userNS then
            url = url .. "&userNS=" .. urlencode(client.userNS)
        end
    end
    return url
end
-- - 统一封面接口取图；鉴权失败（401 / 400 NEED_LOGIN）时重登一次并重试。 后端对本地书取封面要求有效 token，未登录时返回 400 NEED_LOGIN 而不是 401， 只判 401 的话 token 过期后本地书封面会永久取不到，必须重新登录才恢复。
function CoverCache:fetchViaProxy(url, _retried)
    local api_url, err = self:coverApiUrl(url)
    if not api_url then return nil, err end
    local data, ferr, body = fetch(api_url, self.request)
    local needs_login = ferr == "HTTP 401" or ferr == "HTTP 403"
        or (ferr == "HTTP 400" and tostring(body or ""):find("NEED_LOGIN", 1, true) ~= nil)
    if not data and needs_login then
        if not _retried then
            local client = self.client_getter and self.client_getter(); local ok_login = client and client.username and client.password and Safe.safe(function() return client:login(client.username, client.password) end)
            if ok_login then return self:fetchViaProxy(url, true) end
        end
        return nil, "NEED_LOGIN"
    end
    return data, ferr
end
-- KOReader 能解码的图片格式预检：后端 cover 代理可能返回 AVIF（不支持）， 直接判失败，避免写缓存与无谓解码。
local function isSupportedImage(data)
    if not data or #data < 12 then return false end
    local b = data:byte(1) or 0
    local b2 = data:byte(2) or 0
    if b == 0xFF and b2 == 0xD8 then return true end          -- JPEG
    if b == 0x89 and data:sub(2, 4) == "PNG" then return true end
    if data:sub(1, 3) == "GIF" then return true end           -- GIF
    if data:sub(1, 2) == "BM" then return true end            -- BMP
    if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then return true end
    return false
end
-- 正在下载的封面 key：两套封面队列（prepareCovers 与封面重试循环）会同时 请求同一张图，重复请求白耗流量，两路同时 writePNG 还可能写出坏图。
local inflight = {}
-- - 网络抓取（不含解码）：返回原始图片字节。 只碰 socket，不碰 RenderImage/Blitbuffer，可在 fork 子进程里跑。 供「异步封面队列」把最慢的网络段挪出 UI 线程。
function CoverCache:fetchRaw(book, url)
    -- WebUI 同款优先级：用户自定义封面 > 调用方给的封面 > 书源封面。 调用点传的是 book.coverUrl，这里让 customCoverUrl 优先， 否则本地书匹配到的网络封面（写进 customCoverUrl）会被内嵌封面路径盖掉。
    local source = book.customCoverUrl or url or book.coverUrl
    if not source or source == "" then return nil, "no url" end
    -- 统一走后端 /reader3/cover：本地书由后端鉴权读包内封面，网络书由后端代理抓取并缓存。
    local data, ferr = self:fetchViaProxy(source)
    -- 网络书兜底：后端代理不可用时直连原 URL（本地相对路径无法直连）。
    if not data and source:sub(1, 4):lower() == "http" then
        data, ferr = fetch(source, self.request)
    end
    if not data then return nil, ferr end
    if not isSupportedImage(data) then return nil, "unsupported image format" end
    return data
end
-- - 原始字节临时文件路径（子进程写、主线程读，父子共享文件系统）
function CoverCache:rawTempPath(book, max_w, max_h)
    return self.dir .. "/.raw_" .. self:keyFor(book, max_w, max_h)
end
-- - 子进程抓取失败时把原因写在旁边：主线程只看到「没文件」的话， - 就没法区分「AVIF 永远解不了」还是「这次网络抖了一下」。
function CoverCache:rawErrPath(book, max_w, max_h)
    return self.dir .. "/.rawerr_" .. self:keyFor(book, max_w, max_h)
end
function CoverCache:writeRawError(book, err, max_w, max_h)
    local p = self:rawErrPath(book, max_w, max_h)
    local tmp = p .. ".tmp"
    local f = io.open(tmp, "w")
    local okw = f and f:write(tostring(err or ""))
    local okc = f and f:close()
    if not (okw and okc and os.rename(tmp, p)) then Safe.probe(os.remove, tmp) end
end
function CoverCache:readRawError(book, max_w, max_h)
    local p = self:rawErrPath(book, max_w, max_h)
    local f = io.open(p, "r")
    if not f then Safe.probe(os.remove, p .. ".tmp") return nil end
    local s = f:read("*a")
    f:close()
    Safe.probe(os.remove, p)
    Safe.probe(os.remove, p .. ".tmp")
    return s
end
-- 失败负缓存：后端对部分书源原样透传 AVIF（KOReader 没有 libavif，永远解不了）、 或书源本身 404。这类书此前每 2 分钟重试一次，一本 170KB 的图反复拉， 低端机上是纯浪费。按失败原因分两档：确定性失败（格式不支持 / 404）30 分钟 不再试；临时失败（超时、断网）3 分钟后重试。
local FAIL_TTL_HARD = 30 * 60
local FAIL_TTL_SOFT = 3 * 60
local failed_until = {}
function CoverCache:clearAllFailed() failed_until = {} end
local function isHardFail(err)
    local s = tostring(err or "")
    return s:find("unsupported image format", 1, true) ~= nil
        or s:find("not an image", 1, true) ~= nil
        or s:find("image too large", 1, true) ~= nil
        or s:find("HTTP 404", 1, true) ~= nil
        or (s:find("HTTP 400", 1, true) ~= nil and s:find("NEED_LOGIN", 1, true) == nil)
        or s:find("no url", 1, true) ~= nil
end
function CoverCache:recentlyFailed(book, max_w, max_h)
    local key = self:keyFor(book, max_w, max_h)
    local until_t = failed_until[key]
    if not until_t then return false end
    if os.time() >= until_t then
        failed_until[key] = nil
        return false
    end
    return true
end
function CoverCache:markFailed(book, max_w, max_h, err)
    local ttl = isHardFail(err) and FAIL_TTL_HARD or FAIL_TTL_SOFT
    failed_until[self:keyFor(book, max_w, max_h)] = os.time() + ttl
end
function CoverCache:clearFailed(book, max_w, max_h)
    failed_until[self:keyFor(book, max_w, max_h)] = nil
end
function CoverCache:fetchAndStore(book, url, max_w, max_h)
    local existing = self:pathFor(book, max_w, max_h)
    if existing then return existing end
    if self:recentlyFailed(book, max_w, max_h) then return nil, "recently failed" end
    local key = self:keyFor(book, max_w, max_h)
    if inflight[key] then return nil, "inflight" end
    inflight[key] = true
    local ok, path, err = Safe.safe(function()
        local data, ferr = self:fetchRaw(book, url)
        if not data then return nil, ferr end
        return self:storeFromData(book, data, max_w, max_h)
    end)
    inflight[key] = nil
    if not ok then
        self:markFailed(book, max_w, max_h, tostring(path))
        return nil, tostring(path)
    end
    if not path then self:markFailed(book, max_w, max_h, err) end
    return path, err
end
return CoverCache
