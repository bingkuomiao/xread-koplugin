-- xread.koplugin/xread/cache/chapter_cache.lua 每章正文的本地分片缓存：<data>/xread_books/chapters/<书名-hash>/00037.txt
-- 作用：第二次打开同一本书时可以直接拼 TXT 秒开，不必再等网络。  0.6.142（KPW3 500MB 内存口径）： * 关书不再整本删除，改为「记最近使用 + 裁窗口 + 额度回收」；
--   * 分片首行写章节身份（url 的 hash），读时校验，目录刷新后不会错章秒开； * 全程只落盘、单章粒度读写，不引入内存缓存层；
--     清理动作都是小步执行，绝不在关书这一帧里遍历几千个文件。

local Safe = require("xread.core.err").scope("chaptercache")
local DataStorage = require("datastorage")
local util        = require("util")
local XUtil = require("xread.core.util")
local Idle = require("xread.core.idle")
local lfs         = require("libs/libkoreader-lfs")
local JC          = require("xread.data.json_cache")

local ChapterCache = {}
ChapterCache.__index = ChapterCache
ChapterCache.scheduleIdle = Idle.schedule

-- 0.6.116：缓存写入通知器。目录页样式要严格跟随缓存，缓存落盘后必须让 打开的目录页立即重算灰底，而不是等 1.5s 轮询（且轮询 idle 80 次后会停）。
-- 用模块级单例回调（进程内唯一），由 XRead 在创建 chapter_cache 后注册。
local _onPut = nil
function ChapterCache.setOnPut(fn) _onPut = fn end

--- 0.6.298：fork 出来的子进程在写分片前，先把目录刷新回调摘掉。
-- fork 会把父进程的 _onPut 闭包和 _catalog_view 一起复制过来；目录恰好开着时，
-- 子进程每写一章都会跑一遍「签名 + 刷色」，算的是 fork 副本，纯浪费（还可能在子进程里
-- 新建 TextWidget）。预取进度由主进程 2s 轮询感知，不需要子进程通知。
function ChapterCache.detachNotify() _onPut = nil end

-- 分片首行的章节身份前缀。写成注释行，被误当正文读到时也不会显示出来 （get 里始终会剥掉这一行）。
local HEAD = "--xread:ch="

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

local uniqSuffix = JC.uniq_suffix

function ChapterCache:new(root)
    local dir = root or (DataStorage:getDataDir() .. "/xread_books/chapters")
    util.makePath(dir)
    return setmetatable({ root = dir, _dir_cache = {}, _gc_scheduled = false }, self)
end

-- - 书籍缓存目录 原来每次都重算 safeName + 逐字节 hash。目录页逐章 has() 会把它调成几百次， 这里按「书标识」缓存结果，重复调用直接命中。
function ChapterCache:dirFor(book)
    local id = tostring(book.bookUrl or book.name or "book")
    local cache = self._dir_cache
    if cache and cache[id] then return cache[id] end
    -- 0.6.151（D19）：目录名只认 bookUrl 的 64 位指纹（不再拼书名）。 好处：① 指纹从 4G 空间扩到 16 位十六进制，撞库基本不可能；
    --       ② 用户在书架里改名（后端 title 变了）不会换目录，旧分片继续可用， 不再出现「改名后整本重下 + 旧目录变孤儿占额度」。
    local key = XUtil.hash64(book.bookUrl or book.name)
    local dir = self.root .. "/" .. key
    -- 一次性迁移旧命名（<书名>-<8位hash>）：目录在就直接 rename，缓存不丢。
    if lfs.attributes(dir, "mode") ~= "directory" then
        local legacy = self.root .. "/" .. safeName(book.name or book.bookUrl)
            .. "-" .. hash(book.bookUrl or book.name)
        if legacy ~= dir and lfs.attributes(legacy, "mode") == "directory" then
            Safe.probe(os.rename, legacy, dir)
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
-- 0.6.148（D10）：has 以前只判存在，于是「写坏的半截文件」在目录页是灰底、 开书时 _openChapterPrefetched 也直接 doOpen，进去才发现要重新联网。
-- 现在 has 与 get 的口径统一：体积必须过 MIN_BYTES；给了 url 再校验首行身份。 目录页逐章判断的老路径不传 url，仍然是「一次 stat + 一次 size」，不加 open。
function ChapterCache:has(book, index, url)
    local path = self:pathFor(book, index)
    -- 一次 lfs.attributes 同时拿 mode 和 size（目录页要判 3000 次，别 stat 两遍）
    local attr = lfs.attributes(path)
    if not attr then
        -- 0.6.151（D14）：拿不到 attributes 就当没有，不再 io.open 兜底。 兜底的代价是「每一章未命中都要 open 一次」，目录页 3000 章时
        -- 就是 3000 次无效 open（注释写着"只 stat"，实际并没有）。 lfs 不可用属于环境故障，此时任何缓存判断都不可信，直接当未命中。
        return false
    end
    if attr.mode ~= "file" then return false end
    if (tonumber(attr.size) or 0) < MIN_BYTES then return false end
    if url and tostring(url) ~= "" then
        -- 0.6.297：带 url = 调用方要「这一章」的确切内容，此时无头分片不能再当有效缓存。
        -- 老版本后台预取 worker 漏传 url，写出的分片没有身份头；以前对无头分片「未知身份
        -- 放行」，于是目录重排/换源后同序号的旧片仍判「已缓存」——灰底虚报，而且
        -- countCachedAhead 也走这里，旧的还挡住新的（自己永远不被重写覆盖）。
        -- 现在：无头 → 未命中，交给调用方重新抓一次并覆盖成带头分片；一次升级一次性收敛。
        local f = io.open(path, "r")
        if f then
            local first = f:read("*l")
            f:close()
            if type(first) ~= "string" or first:sub(1, #HEAD) ~= HEAD then
                return false
            end
            if first:sub(#HEAD + 1) ~= tostring(hash(tostring(url))) then
                return false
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
        Safe.probe(os.remove, path)
        return nil
    end
    local body = data
    if data:sub(1, #HEAD) == HEAD then
        local nl = data:find("\n", 1, true)
        local head = nl and data:sub(#HEAD + 1, nl - 1) or data:sub(#HEAD + 1)
        local expect = (url and tostring(url) ~= "") and tostring(hash(tostring(url))) or nil
        -- 目录刷新后同一序号可能换了章：身份不符必须当未命中， 否则「秒开」开到的是错章正文，比重新下载更糟。 注意这里"只返回 nil、不删文件"：这个分片对"另一个 url 的同一序号"
        -- 可能正是有效内容（目录刷新只是重排了序号），删了等于替别人毁缓存。 调用方拿到 nil 会重新下载并覆盖本序号，脏数据不会长期留着。
        if expect and head ~= expect then
            return nil
        end
        body = nl and data:sub(nl + 1) or ""
    end
    if body == "" then return nil end
    -- 0.6.139：「[图 1][图 2]…」是漫画被误当文本的产物，不是正文。 命中这类脏缓存就地删除，让调用方重新走网络并重新判漫画 （老用户机器上已经躺着的坏缓存靠这里自愈，不需要手动清缓存）。
    if XUtil.is_comic_placeholder(body) then
        Safe.probe(os.remove, path)
        return nil
    end
    return body
end

-- - 原子写入：先写 .tmp 再 rename 覆盖 原实现直接写目标文件：写一半被杀/断电，就会留下半截正文， 而缓存没有校验机制，下次会把这半截当成整章读进来，且永远不会自愈。
function ChapterCache:put(book, index, text, url)
    if not text or text == "" or #text < MIN_BYTES then return nil end
    -- 0.6.139：漫画的「正文」是一串 [图 N] 占位，绝不能进文本缓存 —— 写进去就等于把这本书钉死成「小说」，之后每次打开都跳过漫画判定。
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
        if _onPut then Safe.safe(_onPut, book, index) end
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
    if _onPut then Safe.safe(_onPut, book, index) end
    return path
end

--- 删除整本书的章节缓存目录（删书时调用）；实现统一在 data/json_cache。
function ChapterCache.purgeDir(dir)
    return JC.purge(dir)
end

function ChapterCache:remove(book)
    local dir = self:dirFor(book)
    Safe.safe(function()
        -- 统一走 purgeDirSafe：ffi/util 在就快删，不在（或删不干净）就用 Lua 递归兜底
        JC.purge(dir)
    end)
    if self._dir_cache then self._dir_cache[tostring(book.bookUrl or book.name or "book")] = nil end
end

-- - 记录本书最近使用时间（关书时调用） 只碰 mtime，不写数据块；lfs.touch 不可用时退化为写一个几字节的 .used。
function ChapterCache:touch(book)
    local dir = self:dirFor(book)
    local stamp = dir .. "/.used"
    local ok = false
    Safe.safe(function() ok = lfs.touch(stamp) end)
    if ok then return true end
    local f = io.open(stamp, "w")
    if not f then return false end
    f:write(tostring(os.time()))
    f:close()
    return true
end

-- - 只保留「上次读到的那一章附近 ±window」的分片，其余删掉。 单次遍历目录，通常只删个位数文件（窗口每关书都维护一次，不会攒成山）。
-- 0.7.15（缓存融合）：窗口形状取 JC.window（与漫画「前一话..+ahead」共用同一处定义），
-- 淘汰决策取 JC.plan_evict（keep=0 = 窗口外全删；limit=nil = 单书不设字节闸，
-- 字节额度交给 gc 那一层的「整本目录 LRU」）。这里只剩「怎么遍历、怎么删」。
function ChapterCache:trimBook(book, around, window)
    around = tonumber(around) or 1
    window = tonumber(window) or 0
    if window < 0 then window = 0 end
    local dir = self:dirFor(book)
    -- 0.6.265（问题归档 #8）：目录可能刚被裁剪/额度回收线程删掉，lfs.dir 会直接抛
    -- "cannot open .../chapters/xxx: No such file or directory"。这条链路挂在
    -- onClose 同步栈上，一旦抛出，KOReader 会就近回退到文件管理器。先判存在再遍历。
    if lfs.attributes(dir, "mode") ~= "directory" then return 0, 0 end
    local keep, list = {}, {}
    for _i, idx in ipairs(JC.window("chapter", around, { window = window })) do
        keep[idx] = true
    end
    Safe.safe(function()
        for name in lfs.dir(dir) do
            name = tostring(name)
            local idx = name:match("^0*([%d]+)%.txt$")
            if idx then
                list[#list + 1] = { key = tonumber(idx), path = dir .. "/" .. name }
            elseif name:match("%.txt%..+%.tmp$") then
                -- 0.6.148：中断留下的写临时文件（00037.txt.xxxx-1.tmp）顺手清掉
                Safe.probe(os.remove, dir .. "/" .. name)
            end
        end
    end)
    -- 分片不带 size：单书不设字节闸，plan_evict 的额度刀永远不会触发（limit=inf）。
    local drop = JC.plan_evict(list, { protect = keep, keep = 0, limit = math.huge })
    local n_removed = 0
    for _i, it in ipairs(drop) do
        if os.remove(it.path) then n_removed = n_removed + 1 end
    end
    -- 0.7.17：第二返回值是「实际留下的分片数」，必须减去真删成功的数量。原来减的是
    -- 计划数 #drop，删失败的项也算成已删，留下的会被少报。（当前无消费方，属口径修正。）
    return n_removed, #list - n_removed
end

--- 目录占用/统计/回收统一走 data/json_cache；本模块只绑定分片文件模式。
local SHARD_PATTERN = "^0*[%d]+%.txt$"

function ChapterCache:pathBytes(dir)
    return JC.dir_bytes(dir)
end

function ChapterCache:dirBytes(dir)
    return JC.dir_bytes(dir, SHARD_PATTERN)
end

function ChapterCache:stats()
    return JC.stats(self.root, SHARD_PATTERN)
end

function ChapterCache:gc(limit_mb, keep_dir)
    local freed = JC.gc_lru(self.root, limit_mb, keep_dir,
        function(dir) return self:dirBytes(dir) end)
    if freed > 0 then self._dir_cache = {} end
    return freed
end

function ChapterCache:gcByAge(max_age_sec, keep_dir, now)
    local freed, books = JC.gc_by_age(self.root, max_age_sec, keep_dir, now,
        function(dir) return self:dirBytes(dir) end)
    if books > 0 then
        self._dir_cache = {}
        Safe.safe(function()
            logger.info("xread chapter cache ttl purge books=" .. tostring(books)
                .. " freed=" .. tostring(freed))
        end)
    end
    return freed, books
end

--- 空闲时回收一次（每进程最多排一次）。阅读中也回收，只保护当前书（keep_dir）。
-- 0.7.17：排到空闲期（距上次输入 ≥ 2s 或已等满 30s）。原来写死 `Timer.after(8)`：8 秒
-- 只是个延时，用户在翻页/点目录时照样撞上整盘扫描；0.7.15 的 30s 冷却也只是「慢过
-- 一次就别再扫」的被动降频。现在等真没输入（或等满上限，防一直翻页饿死）才扫。
function ChapterCache:gcSoon(limit_mb, keep_dir, ttl_sec)
    if self._gc_scheduled then return end
    self._gc_scheduled = true
    local self_cc = self
    Idle.schedule("chapter_cache.gc", function()
        local ok_shared = Safe.probe(require, "xread.core.shared")
        local SHARED = ok_shared and require("xread.core.shared") or nil
        -- 0.6.159（D27）：不再「阅读中一律跳过」，改为只跳过当前书。
        local guard = keep_dir
        if not guard and SHARED and SHARED.open_path and SHARED.book then
            Safe.safe(function() guard = self_cc:dirFor(SHARED.book) end)
        end
        Safe.safe(function() self_cc:gc(limit_mb, guard) end)
        -- 0.6.187（R10）：容量回收之后再做一次按时间的回收（默认 30 天）。
        Safe.safe(function() self_cc:gcByAge(ttl_sec, guard) end)
        self_cc._gc_scheduled = false
    end, { quiet = 2, max_wait = 30 })
end

--- 清空所有章节缓存（设置页入口），返回释放的字节数
function ChapterCache:clearAll()
    local freed = JC.clear_all(self.root, function(dir) return self:dirBytes(dir) end)
    self._dir_cache = {}
    return freed
end

return ChapterCache
