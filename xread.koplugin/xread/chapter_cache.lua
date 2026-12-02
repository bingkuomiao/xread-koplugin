-- xread.koplugin/xread/chapter_cache.lua
-- 每章正文的本地分片缓存：<data>/xread_books/chapters/<书名-hash>/00037.txt
-- 作用：第二次打开同一本书时可以直接拼 TXT 秒开，不必再等网络。
--
-- 0.6.142（KPW3 500MB 内存口径）：
--   * 关书不再整本删除，改为「记最近使用 + 裁窗口 + 额度回收」；
--   * 分片首行写章节身份（url 的 hash），读时校验，目录刷新后不会错章秒开；
--   * 全程只落盘、单章粒度读写，不引入内存缓存层；
--     清理动作都是小步执行，绝不在关书这一帧里遍历几千个文件。

local DataStorage = require("datastorage")
local util        = require("util")
local XUtil = require("xread.util")
local lfs         = require("libs/libkoreader-lfs")

local ChapterCache = {}
ChapterCache.__index = ChapterCache

-- 0.6.116：缓存写入通知器。目录页样式要严格跟随缓存，缓存落盘后必须让
-- 打开的目录页立即重算灰底，而不是等 1.5s 轮询（且轮询 idle 80 次后会停）。
-- 用模块级单例回调（进程内唯一），由 XRead 在创建 chapter_cache 后注册。
local _onPut = nil
function ChapterCache.setOnPut(fn) _onPut = fn end

-- 分片首行的章节身份前缀。写成注释行，被误当正文读到时也不会显示出来
-- （get 里始终会剥掉这一行）。
local HEAD = "--xread:ch="

-- 遍历「书目录」：必须跳过 "." 和 ".."。
-- 不跳过的后果是真实且致命的 —— purgeDir(root .. "/.") 会把整个 chapters 根
-- 连所有书一起清掉，而 stats 还会把 "." ".." 当成两本书数进去。
local function eachBookDir(root, fn)
    pcall(function()
        for name in lfs.dir(root) do
            name = tostring(name)
            if name ~= "." and name ~= ".." then
                local dir = root .. "/" .. name
                if lfs.attributes(dir, "mode") == "directory" then
                    fn(dir)
                end
            end
        end
    end)
end

local function safeName(s)
    s = tostring(s or "book"):gsub("[%/\\:%*%?\"<>|]", "_")
    if #s > 60 then s = s:sub(1, 60) end
    return s
end

-- 简单 DJB2 散列，避免同名不同书互相覆盖
local hash = XUtil.hash

-- dirFor 缓存上限：超过就整体清空，避免长时间运行后无限增长
local DIR_CACHE_MAX = 500

-- 有效分片的最小体积：再短一定是写坏的半截文件
local MIN_BYTES = 32

-- 0.6.148（D4）：.tmp 名带上「进程指纹 + 自增序号」。
-- 原来固定叫 <index>.txt.tmp：主线程兜底抓正文与 fork 子进程同时抓同一章时，
-- 两个写者会往同一个 tmp 里互相截断，rename 出去就成了半章。
local _uniq_base, _uniq_seq

local function uniqSuffix()
    if not _uniq_base then
        _uniq_base = tostring(os.time())
        pcall(function()
            local t = os.tmpname()
            pcall(os.remove, t)
            local s = tostring(t):gsub("[^%w]", "")
            if #s >= 6 then _uniq_base = s:sub(-6) end
        end)
    end
    _uniq_seq = (_uniq_seq or 0) + 1
    return _uniq_base .. "-" .. tostring(_uniq_seq)
end

function ChapterCache:new(root)
    local dir = root or (DataStorage:getDataDir() .. "/xread_books/chapters")
    util.makePath(dir)
    return setmetatable({ root = dir, _dir_cache = {}, _gc_scheduled = false }, self)
end

--- 书籍缓存目录
-- 原来每次都重算 safeName + 逐字节 hash。目录页逐章 has() 会把它调成几百次，
-- 这里按「书标识」缓存结果，重复调用直接命中。
function ChapterCache:dirFor(book)
    local id = tostring(book.bookUrl or book.name or "book")
    local cache = self._dir_cache
    if cache and cache[id] then return cache[id] end
    -- 0.6.151（D19）：目录名只认 bookUrl 的 64 位指纹（不再拼书名）。
    -- 好处：① 指纹从 4G 空间扩到 16 位十六进制，撞库基本不可能；
    --       ② 用户在书架里改名（后端 title 变了）不会换目录，旧分片继续可用，
    --          不再出现「改名后整本重下 + 旧目录变孤儿占额度」。
    local key = XUtil.hash64(book.bookUrl or book.name)
    local dir = self.root .. "/" .. key
    -- 一次性迁移旧命名（<书名>-<8位hash>）：目录在就直接 rename，缓存不丢。
    if lfs.attributes(dir, "mode") ~= "directory" then
        local legacy = self.root .. "/" .. safeName(book.name or book.bookUrl)
            .. "-" .. hash(book.bookUrl or book.name)
        if legacy ~= dir and lfs.attributes(legacy, "mode") == "directory" then
            pcall(os.rename, legacy, dir)
        end
    end
    if cache then
        local n = 0
        for _ in pairs(cache) do n = n + 1 end
        if n >= DIR_CACHE_MAX then
            cache = {}
            self._dir_cache = cache
        end
        cache[id] = dir
    end
    return dir
end

function ChapterCache:pathFor(book, index)
    return string.format("%s/%05d.txt", self:dirFor(book), index)
end

--- 判断一章是否「本机已有可用分片」
-- 0.6.148（D10）：has 以前只判存在，于是「写坏的半截文件」在目录页是灰底、
-- 开书时 _openChapterPrefetched 也直接 doOpen，进去才发现要重新联网。
-- 现在 has 与 get 的口径统一：体积必须过 MIN_BYTES；给了 url 再校验首行身份。
-- 目录页逐章判断的老路径不传 url，仍然是「一次 stat + 一次 size」，不加 open。
function ChapterCache:has(book, index, url)
    local path = self:pathFor(book, index)
    -- 一次 lfs.attributes 同时拿 mode 和 size（目录页要判 3000 次，别 stat 两遍）
    local attr = lfs.attributes(path)
    if not attr then
        -- 0.6.151（D14）：拿不到 attributes 就当没有，不再 io.open 兜底。
        -- 兜底的代价是「每一章未命中都要 open 一次」，目录页 3000 章时
        -- 就是 3000 次无效 open（注释写着"只 stat"，实际并没有）。
        -- lfs 不可用属于环境故障，此时任何缓存判断都不可信，直接当未命中。
        return false
    end
    if attr.mode ~= "file" then return false end
    if (tonumber(attr.size) or 0) < MIN_BYTES then return false end
    if url and tostring(url) ~= "" then
        -- 只读首行比对身份；没有首行的老分片按「未知身份」放行。
        -- 这条只在「带 url 的调用方」走（开书/预取），目录页不传 url。
        local f = io.open(path, "r")
        if f then
            local first = f:read("*l")
            f:close()
            if type(first) == "string" and first:sub(1, #HEAD) == HEAD then
                if first:sub(#HEAD + 1) ~= tostring(hash(tostring(url))) then
                    return false
                end
            end
        end
    end
    return true
end

--- 读一章正文。url 可选：给了就校验章节身份，对不上当未命中（并删掉错片）。
function ChapterCache:get(book, index, url)
    local path = self:pathFor(book, index)
    local f = io.open(path, "r")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    if not data or #data < MIN_BYTES then
        pcall(os.remove, path)
        return nil
    end
    local body = data
    if data:sub(1, #HEAD) == HEAD then
        local nl = data:find("\n", 1, true)
        local head = nl and data:sub(#HEAD + 1, nl - 1) or data:sub(#HEAD + 1)
        local expect = (url and tostring(url) ~= "") and tostring(hash(tostring(url))) or nil
        -- 目录刷新后同一序号可能换了章：身份不符必须当未命中，
        -- 否则「秒开」开到的是错章正文，比重新下载更糟。
        -- 注意这里"只返回 nil、不删文件"：这个分片对"另一个 url 的同一序号"
        -- 可能正是有效内容（目录刷新只是重排了序号），删了等于替别人毁缓存。
        -- 调用方拿到 nil 会重新下载并覆盖本序号，脏数据不会长期留着。
        if expect and head ~= expect then
            return nil
        end
        body = nl and data:sub(nl + 1) or ""
    end
    if body == "" then return nil end
    -- 0.6.139：「[图 1][图 2]…」是漫画被误当文本的产物，不是正文。
    -- 命中这类脏缓存就地删除，让调用方重新走网络并重新判漫画
    -- （老用户机器上已经躺着的坏缓存靠这里自愈，不需要手动清缓存）。
    if XUtil.is_comic_placeholder(body) then
        pcall(os.remove, path)
        return nil
    end
    return body
end

--- 原子写入：先写 .tmp 再 rename 覆盖
-- 原实现直接写目标文件：写一半被杀/断电，就会留下半截正文，
-- 而缓存没有校验机制，下次会把这半截当成整章读进来，且永远不会自愈。
function ChapterCache:put(book, index, text, url)
    if not text or text == "" or #text < MIN_BYTES then return nil end
    -- 0.6.139：漫画的「正文」是一串 [图 N] 占位，绝不能进文本缓存 ——
    -- 写进去就等于把这本书钉死成「小说」，之后每次打开都跳过漫画判定。
    if XUtil.is_comic_placeholder(text) then
        return nil
    end
    util.makePath(self:dirFor(book))
    local path = self:pathFor(book, index)
    local payload = text
    if url and tostring(url) ~= "" then
        payload = HEAD .. tostring(hash(tostring(url))) .. "\n" .. text
    end
    local tmp = path .. "." .. uniqSuffix() .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return nil end
    local okw = f:write(payload)
    f:close()
    if not okw then
        os.remove(tmp)
        return nil
    end
    if os.rename(tmp, path) then
        if _onPut then pcall(_onPut, book, index) end
        return path
    end
    -- rename 不可用时（个别文件系统）退化为直接覆盖写
    os.remove(tmp)
    local f2 = io.open(path, "w")
    if not f2 then return nil end
    local okw2 = f2:write(payload)
    f2:close()
    if not okw2 then
        os.remove(path)
        return nil
    end
    if _onPut then pcall(_onPut, book, index) end
    return path
end

--- 删除整本书的章节缓存目录（删书时调用）
--- 0.6.151（D17）：纯 Lua 递归删目录。
--- 原来 fallback 是 `os.remove(dir)`，对**非空目录**永远失败且被 pcall 吞掉，
--- 于是「删书 / 清缓存」在 ffi/util 不可用时静默留一堆残片（额度却当成已释放）。
-- 先删子项再 rmdir；单层目录允许 2 层（章节缓存只有一层文件）。
local function purgeDirDeep(dir)
    local ok_dir = pcall(function()
        for name in lfs.dir(dir) do
            name = tostring(name)
            if name ~= "." and name ~= ".." then
                local p = dir .. "/" .. name
                if lfs.attributes(p, "mode") == "directory" then
                    purgeDirDeep(p)
                else
                    pcall(os.remove, p)
                end
            end
        end
    end)
    if not ok_dir then return false end
    local ok_rm = pcall(function() return lfs.rmdir(dir) end)
    if not ok_rm then ok_rm = pcall(os.remove, dir) end
    -- 目录可能已空但仍存在：再判一次，返回是否真的没了
    return lfs.attributes(dir, "mode") == nil
end

--- 删目录的统一入口：先试 ffi/util.purgeDir（快），失败或没删干净再 Lua 递归。
-- 0.6.151（D17）：删书/额度回收/清缓存三处以前各自 pcall(purgeDir)，
-- ffi/util 不可用时残留的文件被当成「已释放」，额度和占用长期对不上。
local function purgeDirSafe(dir)
    local ok_util = pcall(require, "ffi/util")
    if ok_util then
        pcall(function() require("ffi/util").purgeDir(dir) end)
        if lfs.attributes(dir, "mode") == nil then return true end
    end
    return purgeDirDeep(dir)
end

function ChapterCache:remove(book)
    local dir = self:dirFor(book)
    pcall(function()
        -- 统一走 purgeDirSafe：ffi/util 在就快删，不在（或删不干净）就用 Lua 递归兜底
        purgeDirSafe(dir)
    end)
    if self._dir_cache then self._dir_cache[tostring(book.bookUrl or book.name or "book")] = nil end
end

--- 记录本书最近使用时间（关书时调用）
-- 只碰 mtime，不写数据块；lfs.touch 不可用时退化为写一个几字节的 .used。
function ChapterCache:touch(book)
    local dir = self:dirFor(book)
    local stamp = dir .. "/.used"
    local ok = false
    pcall(function() ok = lfs.touch(stamp) end)
    if ok then return true end
    local f = io.open(stamp, "w")
    if not f then return false end
    f:write(tostring(os.time()))
    f:close()
    return true
end

--- 只保留「上次读到的那一章附近 ±window」的分片，其余删掉。
-- 单次遍历目录，通常只删个位数文件（窗口每关书都维护一次，不会攒成山）。
function ChapterCache:trimBook(book, around, window)
    around = tonumber(around) or 1
    window = tonumber(window) or 0
    if window < 0 then window = 0 end
    local dir = self:dirFor(book)
    local n_removed, n_kept = 0, 0
    pcall(function()
        for name in lfs.dir(dir) do
            name = tostring(name)
            local idx = name:match("^0*([%d]+)%.txt$")
            if idx then
                idx = tonumber(idx)
                if idx and math.abs(idx - around) > window then
                    if os.remove(dir .. "/" .. name) then n_removed = n_removed + 1 end
                else
                    n_kept = n_kept + 1
                end
            elseif name:match("%.txt%..+%.tmp$") then
                -- 0.6.148：中断留下的写临时文件（00037.txt.xxxx-1.tmp）顺手清掉
                pcall(os.remove, dir .. "/" .. name)
            end
        end
    end)
    return n_removed, n_kept
end

--- 单本目录占用（只统计 xx.txt，不含 .used / .tmp）
function ChapterCache:dirBytes(dir)
    local bytes = 0
    pcall(function()
        for name in lfs.dir(dir) do
            if tostring(name):match("^0*[%d]+%.txt$") then
                local attr = lfs.attributes(dir .. "/" .. name)
                if attr and attr.size then bytes = bytes + attr.size end
            end
        end
    end)
    return bytes
end

--- 全部缓存占用（字节 / 分片数 / 本数）
function ChapterCache:stats()
    local bytes, files, books = 0, 0, 0
    eachBookDir(self.root, function(dir)
        books = books + 1
        bytes = bytes + self:dirBytes(dir)
        local n = 0
        pcall(function()
            for f in lfs.dir(dir) do
                if tostring(f):match("^0*[%d]+%.txt$") then n = n + 1 end
            end
        end)
        files = files + n
    end)
    return { bytes = bytes, files = files, books = books }
end

--- 按额度回收：从「最久没读的书」开始整本删除，直到总量 ≤ limit_mb。
-- 只算文件大小、不读正文；在空闲时调用。
function ChapterCache:gc(limit_mb)
    local limit = math.floor((tonumber(limit_mb) or 32) * 1024 * 1024)
    if limit <= 0 then return 0 end
    local entries, total = {}, 0
    eachBookDir(self.root, function(dir)
        local size = self:dirBytes(dir)
        local used = dir .. "/.used"
        local attr = lfs.attributes(used, "modification")
            or lfs.attributes(dir, "modification") or 0
        entries[#entries + 1] = { dir = dir, size = size, used = attr }
        total = total + size
    end)
    if total <= limit then return 0 end
    table.sort(entries, function(a, b) return (a.used or 0) < (b.used or 0) end)
    local freed = 0
    for _i, e in ipairs(entries) do
        if total - freed <= limit then break end
        pcall(function() purgeDirSafe(e.dir) end)
        freed = freed + (e.size or 0)
    end
    if freed > 0 and self._dir_cache then self._dir_cache = {} end
    return freed
end

--- 空闲时回收一次（每进程最多排一次），正在看书就跳过。
function ChapterCache:gcSoon(limit_mb)
    if self._gc_scheduled then return end
    self._gc_scheduled = true
    local ok_um = pcall(require, "ui/uimanager")
    if not ok_um then return end
    local UIManager = require("ui/uimanager")
    local self_cc = self
    UIManager:scheduleIn(8, function()
        local ok_shared = pcall(require, "xread.shared")
        local SHARED = ok_shared and require("xread.shared") or nil
        if SHARED and SHARED.open_path then return end   -- 回到书架再说
        pcall(function() self_cc:gc(limit_mb) end)
        self_cc._gc_scheduled = false
    end)
end

--- 清空所有章节缓存（设置页入口），返回释放的字节数
function ChapterCache:clearAll()
    local freed = 0
    eachBookDir(self.root, function(dir)
        freed = freed + self:dirBytes(dir)
        pcall(function() purgeDirSafe(dir) end)
    end)
    self._dir_cache = {}
    return freed
end

return ChapterCache
