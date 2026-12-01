-- xread.koplugin/xread/chapter_cache.lua
-- 每章正文的本地分片缓存：<data>/xread_books/chapters/<书名-hash>/00037.txt
-- 作用：第二次打开同一本书时可以直接拼 TXT 秒开，不必再等网络。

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

local function safeName(s)
    s = tostring(s or "book"):gsub("[%/\\:%*%?\"<>|]", "_")
    if #s > 60 then s = s:sub(1, 60) end
    return s
end

-- 简单 DJB2 散列，避免同名不同书互相覆盖
local hash = XUtil.hash

-- dirFor 缓存上限：超过就整体清空，避免长时间运行后无限增长
local DIR_CACHE_MAX = 500

function ChapterCache:new(root)
    local dir = root or (DataStorage:getDataDir() .. "/xread_books/chapters")
    util.makePath(dir)
    return setmetatable({ root = dir, _dir_cache = {} }, self)
end

--- 书籍缓存目录
-- 原来每次都重算 safeName + 逐字节 hash。目录页逐章 has() 会把它调成几百次，
-- 这里按「书标识」缓存结果，重复调用直接命中。
function ChapterCache:dirFor(book)
    local id = tostring(book.bookUrl or book.name or "book")
    local cache = self._dir_cache
    if cache and cache[id] then return cache[id] end
    local key = safeName(book.name or book.bookUrl) .. "-" .. hash(book.bookUrl or book.name)
    local dir = self.root .. "/" .. key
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

--- 只查文件存在性，不读正文
-- 用 lfs.attributes 而不是 io.open：省掉一次 open/close 系统调用，
-- 目录页对 3000 章逐章判断时差别明显（S7 的工具栏卡顿根因就在这里）。
function ChapterCache:has(book, index)
    local path = self:pathFor(book, index)
    if not path then return false end
    if lfs.attributes(path, "mode") == "file" then
        return true
    end
    -- 兜底：lfs 不可用时退回 open 探测
    local f = io.open(path, "r")
    if not f then return false end
    f:close()
    return true
end

function ChapterCache:get(book, index)
    local path = self:pathFor(book, index)
    local f = io.open(path, "r")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    if not data or data == "" then return nil end
    -- 0.6.139：「[图 1][图 2]…」是漫画被误当文本的产物，不是正文。
    -- 命中这类脏缓存就地删除，让调用方重新走网络并重新判漫画
    -- （老用户机器上已经躺着的坏缓存靠这里自愈，不需要手动清缓存）。
    if XUtil.is_comic_placeholder(data) then
        pcall(os.remove, path)
        return nil
    end
    return data
end

--- 原子写入：先写 .tmp 再 rename 覆盖
-- 原实现直接写目标文件：写一半被杀/断电，就会留下半截正文，
-- 而缓存没有校验机制，下次会把这半截当成整章读进来，且永远不会自愈。
function ChapterCache:put(book, index, text)
    if not text or text == "" then return nil end
    -- 0.6.139：漫画的「正文」是一串 [图 N] 占位，绝不能进文本缓存 ——
    -- 写进去就等于把这本书钉死成「小说」，之后每次打开都跳过漫画判定。
    if XUtil.is_comic_placeholder(text) then
        return nil
    end
    util.makePath(self:dirFor(book))
    local path = self:pathFor(book, index)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return nil end
    local okw = f:write(text)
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
    local okw2 = f2:write(text)
    f2:close()
    if not okw2 then
        os.remove(path)
        return nil
    end
    if _onPut then pcall(_onPut, book, index) end
    return path
end

--- 删除整本书的章节缓存目录（删书时调用）
function ChapterCache:remove(book)
    local dir = self:dirFor(book)
    pcall(function()
        local ok_util = pcall(require, "ffi/util")
        if ok_util then
            require("ffi/util").purgeDir(dir)
            return
        end
        os.remove(dir)
    end)
    if self._dir_cache then self._dir_cache[tostring(book.bookUrl or book.name or "book")] = nil end
end

return ChapterCache
