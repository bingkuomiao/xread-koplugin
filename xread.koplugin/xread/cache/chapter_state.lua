-- xread.koplugin/xread/cache/chapter_state.lua（0.8.3 由 feature 层迁入 cache 层）
-- 章节缓存状态判定 + 目录灰底刷新（原 main 的 chapterCacheState/_notifyCatalogCache，仅服务目录页着色）。
-- ctx 需要：guard / SHARED / bookCacheStem / isComic（路径走 core/paths）。
local M = { name = "chapter_state" }
local lfs = require("libs/libkoreader-lfs")
-- 0.6.254：两个依赖都改成静态 require —— 目录页逐行判定时不再每次进动态 require 兜底
local ComicCache = require("xread.cache.comic_cache")
local Paths = require("xread.core.paths")
local function chapterUrl(c)
    local u = type(c) == "table" and c.url or nil
    if type(u) ~= "string" or u == "" then u = type(c) == "table" and c.chapterUrl or nil end
    return type(u) == "string" and u ~= "" and u or nil
end
function M.state(self, ctx, book, i, chapters, is_comic)
    local guard, SHARED = ctx.guard, ctx.SHARED
    local bookCacheStem, isComic = ctx.bookCacheStem, ctx.isComic
    local BOOK_DIR = Paths.bookDir()
    local cv = SHARED.session:get("cache_visual")
    if cv and cv.book_url == book.bookUrl and i == cv.active then return "active" end
    -- 0.6.229：漫画是「一话一包」的 .cbz，缓存状态不能看文本分片（原来永远 nil，
    -- 目录里只有「在读」一档，看不出哪些话已经缓存）。这里按包是否存在判 cached，
    -- 预取中的那一话判 active，和小说目录的三档保持一致。
    -- 0.6.298：目录一屏 12 行，同一本书的漫画判定是常量。视图构建期算一次传进来，
    -- 别再逐行 lfs.attributes（小说书不吃 SHARED.session.is_comic 短路，12 行就是 12 次 stat）。
    local comic
    if is_comic ~= nil then
        comic = is_comic and true or false
    else
        comic = isComic(book)
    end
    if comic then
        local bkey = tostring(book.bookUrl or book.name or "")
        local cvis = SHARED.session:get("comic_visual")
        if cvis and cvis.key == bkey and i == cvis.index then return "active" end
        local p = BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. tostring(i) .. ".cbz"
        local ch = chapters and chapters[i]
        local url = chapterUrl(ch) or ""
        local good = ComicCache.packOk(p)
            and (not ComicCache.identityOk or ComicCache.identityOk(p, bkey, url, i))
            and ComicCache.hasDone(p)
        if good then return "cached" end
    end
    -- 已预加载（本地有正文分片）的章节统一高亮，供目录页区分。
    -- 灰底虚报，点进去反而要重新抓。
    -- 代价：带 url 会 io.open 读一次首行，目录页逐行判断时是 N 次 open。
    -- 3000 章的长篇在 KPW3 上会把目录打开拖成秒级，所以只在「章数可控」时校身份；
    -- 超长目录退回只判体积（老行为），灰底仍是参考色，不影响点开的正确性。
    local ch = chapters and chapters[i]
    local url = chapterUrl(ch)
    if chapters and #chapters > 800 then url = nil end
    if self.chapter_cache and self.chapter_cache:has(book, i, url) then return "cached" end
    return nil
end
function M.notify(self, ctx)
    local guard = ctx.guard
    local view = self._catalog_view
    if not view or view._closed then return end
    guard(function()
        local sig = (type(view._cacheSignature) == "function")
            and view:_cacheSignature() or nil
        if sig ~= view._cache_sig then
            view._cache_sig = sig
            view._cache_idle = 0
            if not view:_refreshCacheRows() then
                local cb = view.on_cache_changed
                if cb then cb(view.page) end
            end
        end
    end)
end
return M
