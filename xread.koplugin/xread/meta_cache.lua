-- xread.koplugin/xread/meta_cache.lua
-- 轻量元数据缓存：书架列表 / 章节目录，落到本地 JSON。
-- 目的：进书架、开书不再每次都等网络；缓存命中秒开，后台再静默刷新。
-- 所有读写都有 pcall 保护，坏缓存直接视为未命中，绝不影响主流程。

local DataStorage = require("datastorage")
local util        = require("util")
local XUtil = require("xread.util")
local Perf = require("xread.perf")

local json
pcall(function() json = require("json") end)
if not json then pcall(function() json = require("dkjson") end) end

local MetaCache = {}
MetaCache.__index = MetaCache

local hash = XUtil.hash

-- 文件 mtime（一次 stat）。用来判断内存里的书架副本是否还新鲜：
-- 比每次进首页都解一遍 shelf.json（65 本书 ≈ 13KB JSON）便宜太多。
local function fileMtime(path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs then
        local a = lfs.attributes(path, "modification")
        if a then return tonumber(a) end
    end
    return nil
end

local function readJson(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    if type(s) ~= "string" or #s < 2 then return nil end
    local ok, data = pcall(function() return json.decode(s) end)
    if ok and type(data) == "table" then return data end
    return nil
end

-- ---------- 目录缓存摘要旁路 ----------
-- 判断「目录缓存还新不新」只需要 time / total / 条数 三个数，完全没必要把
-- 整个章节数组解成 Lua 表：实测 2698 章 427KB 一本书解一次 38ms、临时多占
-- 4MB 堆；首页一次预取 4 本 = 90ms + 8MB 分配，真机上就是明显的 GC 抖动。
-- 于是每次写 chapters_xxx.json 时顺手写一个十几字节的 .hdr，
-- 新鲜度检查走它，只有真要章节内容（开书）时才解 JSON。
local function hdrPath(path)
    return path .. ".hdr"
end

local function readHdr(path)
    local f = io.open(hdrPath(path), "r")
    if not f then return nil end
    local s = f:read("*l")
    f:close()
    if type(s) ~= "string" then return nil end
    local t, total, n = s:match("^(%-?%d+)\t(%-?%d+)\t(%d+)")
    if not t then return nil end
    return { time = tonumber(t) or 0, total = tonumber(total) or 0, n = tonumber(n) or 0 }
end

-- 0.6.148（D9）：目录 JSON / .hdr 原来是「直接写目标文件」。
-- 目录预取在子进程里写、开书时父进程也可能写，并发下就会有人读到半截 JSON
-- （解码失败 → 当未命中 → 白跑一次网络）或半行 .hdr（新鲜度判断用错数）。
-- 改成「先写本进程独占的 .tmp，再 rename 覆盖」：rename 是原子的，
-- 要么读到旧的完整文件，要么读到新的完整文件。
local _uniq_base, _uniq_seq

local function uniqSuffix()
    if not _uniq_base then
        _uniq_base = tostring(os.time())
        pcall(function()
            -- os.tmpname 的名字带进程信息，fork 出来的父子进程不会撞车
            local t = os.tmpname()
            pcall(os.remove, t)
            local s = tostring(t):gsub("[^%w]", "")
            if #s >= 6 then _uniq_base = s:sub(-6) end
        end)
    end
    _uniq_seq = (_uniq_seq or 0) + 1
    return _uniq_base .. "-" .. tostring(_uniq_seq)
end

local function atomicWrite(path, s)
    local tmp = path .. "." .. uniqSuffix() .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return nil end
    local okw = f:write(s)
    f:close()
    if not okw then
        pcall(os.remove, tmp)
        return nil
    end
    local okr = os.rename(tmp, path)
    if not okr then
        pcall(os.remove, tmp)
        -- 个别文件系统不支持 rename 覆盖：退化为直接写（至少不丢缓存）
        local f2 = io.open(path, "w")
        if not f2 then return nil end
        local ok2 = f2:write(s)
        f2:close()
        if not ok2 then return nil end
    end
    return path
end

local function writeHdr(path, time, total, n)
    atomicWrite(hdrPath(path),
        string.format("%d\t%d\t%d\n", tonumber(time) or 0, tonumber(total) or 0, tonumber(n) or 0))
    return true
end

local function writeJson(path, data)
    local ok, s = pcall(function() return json.encode(data) end)
    if not ok or type(s) ~= "string" then return nil end
    return atomicWrite(path, s)
end

function MetaCache:new(root)
    local dir = root or (DataStorage:getDataDir() .. "/xread_books/meta")
    util.makePath(dir)
    -- _shelf_memo 只存「当前书架」这一份（约几十 KB），不是无上限缓存；
    -- 有了它，首页→书架→首页 的来回切换不再重复读盘+解 JSON。
    return setmetatable({ dir = dir, _shelf_memo = nil }, self)
end

function MetaCache:shelfPath()
    return self.dir .. "/shelf.json"
end

-- 读书架缓存。max_age 秒；返回 nil 表示未命中/过期。
-- 先查内存副本（mtime 未变就直接返回），变了才读盘。
function MetaCache:getShelf(max_age)
    local path = self:shelfPath()
    local mt = fileMtime(path)
    local memo = self._shelf_memo
    if not (memo and mt and memo.mtime == mt) then
        local d = readJson(path)
        if not d or type(d.books) ~= "table" or #d.books == 0 then
            self._shelf_memo = nil
            return nil
        end
        memo = {
            mtime = mt or 0,
            time = tonumber(d.time) or 0,
            books = d.books,
        }
        self._shelf_memo = memo
    end
    if type(memo.books) ~= "table" or #memo.books == 0 then return nil end
    if max_age and os.time() - (memo.time or 0) > max_age then return nil end
    return memo.books
end

function MetaCache:putShelf(books)
    if type(books) ~= "table" or #books == 0 then return nil end
    self._shelf_memo = nil
    return writeJson(self:shelfPath(), { time = os.time(), books = books })
end

-- 清掉书架缓存（下次读取走网络），用于「更新」按钮与进度同步后强制刷新
function MetaCache:clearShelf()
    self._shelf_memo = nil
    pcall(os.remove, self:shelfPath())
end

-- 开书/手动同步后把最新章进度写进缓存里的对应书条目，
-- 让首页「最近阅读」卡片实时反映刚读的书（不用等缓存过期）
-- when_ts：本次进度的时间戳（默认当前时间）。同步时用它和服务器端的
-- durChapterTime 比较，避免把几周前的旧本地进度推上去覆盖其它设备的新进度。
function MetaCache:updateShelfProgress(book_url, dur_index, when_ts)
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local changed = false
    local hit_pos = nil
    for _i, b in ipairs(d.books) do
        if tostring(b.bookUrl or "") == tostring(book_url or "") then
            b.durChapterIndex = tonumber(dur_index) or b.durChapterIndex
            b.durChapterTime = tonumber(when_ts) or os.time()
            changed = true
            hit_pos = _i
            break
        end
    end
    if changed then
        -- 0.6.119：刚打开/刚读的书排到书架第一位。
        -- 首页与书架都直接用 getShelf() 的原始数组顺序渲染（不按 durChapterTime 排序），
        -- 只改进度/时间不重排 → 真机表现为「读完退出，书架顺序没变，刚读的书不在第一」。
        -- 这里把命中的书移到 d.books[1]，其余保持相对顺序。
        if hit_pos and hit_pos > 1 then
            local hit = table.remove(d.books, hit_pos)
            table.insert(d.books, 1, hit)
        end
        d.time = os.time()
        self._shelf_memo = nil
        return writeJson(self:shelfPath(), d)
    end
    return nil
end

--- 从书架缓存里摘掉一本书（删除书籍后立刻调用）。
-- 只改缓存文件、不碰网络：列表在内存里少一行，界面重建后就不会再画出这本书。
-- 不依赖 putShelf 的原因：删除时若拉不到最新书架（离线/超时），
-- 旧缓存里的这本会一直留在首页和书架里，看起来像「删了没反应」。
-- @return 剩余书本数（没有缓存时返回 nil）
function MetaCache:removeShelfBook(book_or_url)
    local want = type(book_or_url) == "table"
        and tostring(book_or_url.bookUrl or book_or_url.name or "")
        or tostring(book_or_url or "")
    if want == "" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local kept, removed = {}, 0
    for _i, b in ipairs(d.books) do
        local key = tostring(b.bookUrl or b.name or "")
        if key == want then
            removed = removed + 1
        else
            kept[#kept + 1] = b
        end
    end
    if removed == 0 then return #kept end
    d.books = kept
    d.time = os.time()
    self._shelf_memo = nil
    if #kept > 0 then
        writeJson(self:shelfPath(), d)
    else
        pcall(os.remove, self:shelfPath())
    end
    return #kept
end

--- 冷启动预热：把书架缓存读进内存，首次进首页不再付读盘+解码成本
function MetaCache:warm()
    pcall(function() self:getShelf(nil) end)
end

function MetaCache:chaptersPath(book)
    local id = book.bookUrl or book.name or "book"
    -- 0.6.151（D19）：目录缓存文件也升到 64 位指纹，与 chapter_cache/BOOK_DIR 同一口径。
    -- 32 位撞了会把「A 书的目录」喂给 B 书 —— 表现是章名/章数全错，比缺缓存严重得多。
    local key = XUtil.hash64(id)
    local path = self.dir .. "/chapters_" .. key .. ".json"
    -- 旧 8 位文件懒迁移，避免升级后所有书都要重拉目录
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok_lfs and lfs and not lfs.attributes(path, "mode") then
        local legacy = self.dir .. "/chapters_" .. hash(id) .. ".json"
        if legacy ~= path and lfs.attributes(legacy, "mode") == "file" then
            pcall(os.rename, legacy, path)
        end
    end
    return path
end

-- 读目录缓存。total 变化时（后端目录有更新）自动失效。
function MetaCache:getChapters(book, max_age)
    Perf.begin("meta_chapters")
    local path = self:chaptersPath(book)
    local total = tonumber(book.totalChapterNum or 0)
    -- 摘要先判「注定失效」：目录已更新或超龄时直接返回 nil，
    -- 省掉这次注定要被丢掉的全量解码。
    local hdr = readHdr(path)
    if hdr then
        local stale = (total > 0 and hdr.total > 0 and total ~= hdr.total)
            or (max_age and os.time() - hdr.time > max_age)
            or hdr.n <= 0
        if stale then
            Perf.finish("meta_chapters", "hdr_stale chapters=" .. tostring(hdr.n))
            return nil
        end
    end
    local d = readJson(path)
    local kb = 0
    pcall(function()
        local ok_lfs, lfs_mod = pcall(require, "libs/libkoreader-lfs")
        if ok_lfs and lfs_mod then kb = math.floor((lfs_mod.attributes(path, "size") or 0) / 1024) end
    end)
    Perf.finish("meta_chapters", "file_kb=" .. tostring(kb) .. " chapters=" .. tostring(d and d.chapters and #d.chapters or 0))
    if not d or type(d.chapters) ~= "table" or #d.chapters == 0 then return nil end
    local cached_total = tonumber(d.total or 0)
    if total > 0 and cached_total > 0 and total ~= cached_total then return nil end
    if max_age and os.time() - (tonumber(d.time) or 0) > max_age then return nil end
    -- 老缓存没有摘要文件：顺手补一份，下次走快路径
    if not hdr then writeHdr(path, d.time, cached_total, #d.chapters) end
    return d.chapters
end

--- 只判「目录缓存是否新鲜」，不返回章节内容、不解 JSON。
-- 首页/书架的预取只需要知道「要不要去后台补」，用它可以把
-- 每本书的判断成本从 tens of ms 降到一次 open+read 十几字节。
function MetaCache:hasFreshChapters(book, max_age)
    local path = self:chaptersPath(book)
    local total = tonumber(book.totalChapterNum or 0)
    -- 摘要和正文是两个文件：正文被删/写坏而摘要还在时不能当成命中
    if not fileMtime(path) then return false end
    local hdr = readHdr(path)
    if not hdr then
        -- 没有摘要（老缓存/从没抓过）：解一次补齐摘要，之后走快路径
        local d = readJson(path)
        if not d or type(d.chapters) ~= "table" or #d.chapters == 0 then return false end
        hdr = { time = tonumber(d.time) or 0, total = tonumber(d.total) or 0, n = #d.chapters }
        writeHdr(path, hdr.time, hdr.total, hdr.n)
    end
    if hdr.n <= 0 then return false end
    if total > 0 and hdr.total > 0 and total ~= hdr.total then return false end
    if max_age and os.time() - hdr.time > max_age then return false end
    return true
end

--- 删掉一本书的目录缓存（正文 + 摘要）。只删 JSON 会把摘要留在盘上，
-- 下次 hasFreshChapters 会误判成「还有新鲜目录」。
function MetaCache:removeChapters(book)
    local path = self:chaptersPath(book)
    pcall(os.remove, path)
    pcall(os.remove, hdrPath(path))
end

function MetaCache:putChapters(book, chapters)
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    local path = self:chaptersPath(book)
    local t, total = os.time(), tonumber(book.totalChapterNum or 0)
    local ok = writeJson(path, {
        time = t,
        total = total,
        chapters = chapters,
    })
    if ok then writeHdr(path, t, total, #chapters) end
    return ok
end

return MetaCache
