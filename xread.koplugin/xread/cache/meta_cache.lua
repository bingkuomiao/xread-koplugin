-- xread.koplugin/xread/cache/meta_cache.lua
-- 轻量元数据缓存：书架列表 / 章节目录，落到本地 JSON。
-- 目的：进书架、开书不再每次都等网络；缓存命中秒开，后台再静默刷新。
-- 所有读写都有 pcall 保护，坏缓存直接视为未命中，绝不影响主流程。

local Safe = require("xread.core.err").scope("metacache")
local DataStorage = require("datastorage")
local util        = require("util")
local XUtil = require("xread.core.util")
local Perf = require("xread.core.perf")
-- 0.7.19：进度落盘时把「标题口径章号」一起写进书架条目，供首页 hero 卡冷启动
-- （peekChapters 本会话未解码目录时为 nil）直接读，消除下标口径差 5 话的问题。
local ChapterNo = require("xread.core.chapter_no")

local MetaCache = {}
MetaCache.__index = MetaCache

local hash = XUtil.hash
local JC = require("xread.data.json_cache")

-- 文件落盘/新旧判断统一走 data/json_cache；本模块只保留书架/目录的业务语义。
local fileMtime = JC.mtime
local readJson = JC.read_json
local writeJson = JC.write_json
local hdrPath = JC.hdr_path
local readHdr = JC.read_hdr
local writeHdr = JC.write_hdr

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
    Safe.probe(os.remove, self:shelfPath())
end

-- 开书/手动同步后把最新章进度写进缓存里的对应书条目，
-- 让首页「最近阅读」卡片实时反映刚读的书（不用等缓存过期）
-- when_ts：本次进度的时间戳（默认当前时间）。同步时用它和服务器端的
-- durChapterTime 比较，避免把几周前的旧本地进度推上去覆盖其它设备的新进度。
function MetaCache:updateShelfProgress(book_url, dur_index, when_ts, chapters)
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local changed = false
    local hit_pos = nil
    local zero = tonumber(dur_index)
    for _i, b in ipairs(d.books) do
        if tostring(b.bookUrl or "") == tostring(book_url or "") then
            b.durChapterIndex = zero or b.durChapterIndex
            b.durChapterTime = XUtil.normTime(when_ts or XUtil.nowMs())
            -- 0.7.19：把「标题口径章号」随进度一起落盘。dur_index 是 0-based，
            -- 换算与取数收在 ChapterNo.posFromDur（纯函数不抛错）；只写正数章号，
            -- 避免无编号书/异常目录把正确值冲成 0。
            if zero and type(chapters) == "table" and #chapters > 0 then
                local no, tot = ChapterNo.posFromDur(chapters, zero,
                    tonumber(b.totalChapterNum) or 0)
                if no and no > 0 then
                    b.durChapterNo = no
                    b.durChapterNoAt = zero  -- hero 侧校验：章号必须属于当前 dur
                end
                if tot and tot > 0 then b.chapterTotalNo = tot end
            end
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

--- 服务端进度胜出（stale_progress）时，用返回快照覆盖本地书架条目。
function MetaCache:applyServerProgress(book_url, p)
    if type(p) ~= "table" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local want = tostring(book_url or "")
    for i, b in ipairs(d.books) do
        if tostring(b.bookUrl or b.name or "") == want then
            if tonumber(p.durChapterIndex) then b.durChapterIndex = tonumber(p.durChapterIndex) end
            if tonumber(p.durChapterPos) then b.durChapterPos = tonumber(p.durChapterPos) end
            if tonumber(p.durChapterTime) then b.durChapterTime = XUtil.normTime(p.durChapterTime) end
            if p.durChapterTitle then b.durChapterTitle = p.durChapterTitle end
            if p.progressClientId then b.progressClientId = p.progressClientId end
            if i > 1 then table.insert(d.books, 1, table.remove(d.books, i)) end
            d.time = os.time()
            self._shelf_memo = nil
            return writeJson(self:shelfPath(), d)
        end
    end
    return nil
end

function MetaCache:replaceShelfBook(old_url, nb)
    if type(nb) ~= "table" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local want = tostring(old_url or "")
    for _i, b in ipairs(d.books) do
        if tostring(b.bookUrl or "") == want then
            for _, k in ipairs({ "bookUrl", "origin", "name", "author", "tocUrl", "coverUrl", "intro", "kind" }) do
                if nb[k] ~= nil and nb[k] ~= "" then b[k] = nb[k] end
            end
            d.time = os.time()
            self._shelf_memo = nil
            return writeJson(self:shelfPath(), d)
        end
    end
    return nil
end

--- 从书架缓存里摘掉一本书（删除书籍后立刻调用）。
-- 只改缓存文件、不碰网络：列表在内存里少一行，界面重建后就不会再画出这本书。
-- 不依赖 putShelf 的原因：删除时若拉不到最新书架（离线/超时），
-- 旧缓存里的这本会一直留在首页和书架里，看起来像「删了没反应」。
-- @return 剩余书本数（没有缓存时返回 nil）
--- 把补到的简介写回本地书架缓存（不动顺序、不动进度）。
--- 首页/书架下次直接命中，不必再联网抓一次。
function MetaCache:updateShelfIntro(book_url, intro)
    intro = tostring(intro or "")
    if intro == "" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local changed = false
    for _i, b in ipairs(d.books) do
        if tostring(b.bookUrl or "") == tostring(book_url or "") then
            if tostring(b.intro or "") ~= intro then
                b.intro = intro
                changed = true
            end
            break
        end
    end
    if not changed then return nil end
    d.time = os.time()
    self._shelf_memo = nil
    return writeJson(self:shelfPath(), d)
end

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
        Safe.probe(os.remove, self:shelfPath())
    end
    return #kept
end

--- 0.6.190（Q3）：把后端书架并进本地书架，而不是整体覆盖。
-- 0.6.192：后端新增的书改为**插到最前**（用户要求：新书追加到开头）。
-- 为什么：putShelf 直接写后端列表会把本地两件事冲掉 ——
--   ① updateShelfProgress 刚把「刚读的书」移到第一位，刷新后顺序被打回后端顺序；
--   ② 本地记的 durChapterIndex/durChapterTime 比后端新（刚读到第 300 章、还没上报完），
--      刷新后进度被旧值覆盖，看起来像「刷新把进度弄丢了」。
-- 规则：
--   · 后端新增的书按后端顺序插到最前（刚在后端加入的书，用户希望一眼看到）；
--   · 本地顺序优先（其余仍存在的书按本地位置排，刚读的书继续在前）；
--   · 后端已不存在的书（别处删了）从本地移除；
--   · 进度字段取「时间较新」的那一份（本地更新就留本地）。
-- @param remote_books 后端返回的书架
-- @param local_books  本地书架（调用方已读到的即可，过期也能用）
-- @return 合并后的列表（调用方负责 putShelf 落盘）
function MetaCache:mergeShelf(remote_books, local_books)
    if type(remote_books) ~= "table" or #remote_books == 0 then
        return local_books
    end
    local local_books_ = type(local_books) == "table" and local_books or {}
    if #local_books_ == 0 then return remote_books end

    local function key(b)
        if type(b) ~= "table" then return nil end
        local u = b.bookUrl or b.name
        return u and tostring(u) or nil
    end
    -- 后端按 key 建索引（同一本书可能因源切换换了 bookUrl，用 name+author 兜底）
    local remote_by_key, remote_by_name = {}, {}
    for _i, b in ipairs(remote_books) do
        local k = key(b)
        if k then remote_by_key[k] = b end
        local n = b.name and (tostring(b.name) .. "|" .. tostring(b.author or "")) or nil
        if n then remote_by_name[n] = b end
    end
    local function find_remote(b)
        local k = key(b)
        local hit = k and remote_by_key[k] or nil
        if hit then return hit end
        local n = b.name and (tostring(b.name) .. "|" .. tostring(b.author or "")) or nil
        return n and remote_by_name[n] or nil
    end
    -- 进度取较新的一份
    local function merge_progress(local_b, remote_b)
        local li = tonumber(local_b.durChapterIndex)
        local lt = XUtil.normTime(local_b.durChapterTime)
        local ri = tonumber(remote_b.durChapterIndex)
        local rt = XUtil.normTime(remote_b.durChapterTime)
        if li ~= nil and (ri == nil or lt > rt or (lt == rt and li > ri)) then
            remote_b.durChapterIndex = li
            remote_b.durChapterTime = lt
            remote_b.progressClientId = local_b.progressClientId or remote_b.progressClientId
            -- 0.7.19：本地进度较新时，标题口径章号一并带过去，否则刷新书架会把
            -- 刚落盘的章号字段冲掉（remote_b 是后端条目，没有这些字段）。
            remote_b.durChapterNo = local_b.durChapterNo
            remote_b.durChapterNoAt = local_b.durChapterNoAt
            remote_b.chapterTotalNo = local_b.chapterTotalNo
        end
        return remote_b
    end

    -- 本地按 key / name 建索引，用来判断「后端这本书在不在本地」
    local local_by_key, local_by_name = {}, {}
    for _i, lb in ipairs(local_books_) do
        local k = key(lb)
        if k then local_by_key[k] = true end
        local n = lb.name and (tostring(lb.name) .. "|" .. tostring(lb.author or "")) or nil
        if n then local_by_name[n] = true end
    end
    local function known_locally(rb)
        local k = key(rb)
        if k and local_by_key[k] then return true end
        local n = rb.name and (tostring(rb.name) .. "|" .. tostring(rb.author or "")) or nil
        return n and local_by_name[n] or false
    end

    local out = {}
    -- ① 后端新增（本地没有的）按后端顺序插到最前
    local fresh_keys = {}
    for _i, rb in ipairs(remote_books) do
        if not known_locally(rb) then
            out[#out + 1] = rb
            local k = key(rb)
            if k then fresh_keys[k] = true end
        end
    end
    -- ② 其余按本地顺序（进度取较新）
    for _i, lb in ipairs(local_books_) do
        local rb = find_remote(lb)
        if rb then
            local k = key(rb)
            -- 上面已经当「新书」放进去了就不再重复（key 换了但 name 命中的边界情况）
            if not (k and fresh_keys[k]) then
                out[#out + 1] = merge_progress(lb, rb)
            end
        end
    end
    return out
end

--- 冷启动预热：把书架缓存读进内存，首次进首页不再付读盘+解码成本
function MetaCache:warm()
    Safe.safe(function() self:getShelf(nil) end)
end

function MetaCache:chaptersPath(book)
    local id = book.bookUrl or book.name or "book"
    -- 0.6.151（D19）：目录缓存文件也升到 64 位指纹，与 chapter_cache/BOOK_DIR 同一口径。
    -- 32 位撞了会把「A 书的目录」喂给 B 书 —— 表现是章名/章数全错，比缺缓存严重得多。
    local key = XUtil.hash64(id)
    local path = self.dir .. "/chapters_" .. key .. ".json"
    if not (self._path_seen and self._path_seen[path]) then
        self._path_seen = self._path_seen or {}
        self._path_seen[path] = true
        local ok_lfs, lfs = Safe.probe(require, "libs/libkoreader-lfs")
        if ok_lfs and lfs and not lfs.attributes(path, "mode") then
            local legacy = self.dir .. "/chapters_" .. hash(id) .. ".json"
            if legacy ~= path and lfs.attributes(legacy, "mode") == "file" then
                Safe.probe(os.rename, legacy, path)
            end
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
    Safe.safe(function()
        local ok_lfs, lfs_mod = Safe.probe(require, "libs/libkoreader-lfs")
        if ok_lfs and lfs_mod then kb = math.floor((lfs_mod.attributes(path, "size") or 0) / 1024) end
    end)
    Perf.finish("meta_chapters", "file_kb=" .. tostring(kb) .. " chapters=" .. tostring(d and d.chapters and #d.chapters or 0))
    if not d or type(d.chapters) ~= "table" or #d.chapters == 0 then return nil end
    local cached_total = tonumber(d.total or 0)
    if total > 0 and cached_total > 0 and total ~= cached_total then return nil end
    if max_age and os.time() - (tonumber(d.time) or 0) > max_age then return nil end
    -- 老缓存没有摘要文件：顺手补一份，下次走快路径
    if not hdr then writeHdr(path, d.time, cached_total, #d.chapters) end
    self:_memoChapters(path, d.chapters, cached_total)
    return d.chapters
end

--- 只返回本会话已解过的目录，不读盘（首页「最新章节」用，0.6.289）。
function MetaCache:peekChapters(book)
    local path = self:chaptersPath(book)
    local chapters = path and (self._chapters_memo or {})[path]
    local total = tonumber(book.totalChapterNum or 0)
    local cached = (self._chapters_memo_total or {})[path] or 0
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    if total > 0 and cached > 0 and total ~= cached then return nil end
    return chapters
end

--- 内存快照登记（与目录正文同寿命，随 putChapters/getChapters 更新）。
function MetaCache:_memoChapters(path, chapters, total)
    self._chapters_memo = self._chapters_memo or {}
    self._chapters_memo_total = self._chapters_memo_total or {}
    self._chapters_memo[path] = chapters
    self._chapters_memo_total[path] = total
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
    Safe.probe(os.remove, path)
    Safe.probe(os.remove, hdrPath(path))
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
    if ok then
        writeHdr(path, t, total, #chapters)
        self:_memoChapters(path, chapters, total)
    end
    return ok
end

--- 最近阅读的唯一选取规则（0.6.278）。
--- 首页 hero、首页「刷新」、「目录预取目标」原来各写一遍同样的比较，只靠注释互相对齐；
--- 三份一旦漂移，就会出现「首页卡片那本」和「刷新后那本」不是同一本。
--- 规则：最后一次阅读时间（durChapterTime）大者优先；时间相同比章节号；
---   本会话/持久化的最后打开书（last_url）只要还在列表里，直接优先。
--- @param books 书架列表
--- @param last_url 最后打开书的 bookUrl，可空
--- @param opts.only_started 只看有进度的书（目录预取要的是「正在读的那本」）
--- @return book 或 nil
function MetaCache:pickRecent(books, last_url, opts)
    if type(books) ~= "table" then return nil end
    opts = opts or {}
    local best
    for _i, b in ipairs(books) do
        if type(b) == "table" then
            local started = (tonumber(b.durChapterIndex) or 0) > 0
            if (not opts.only_started) or started then
                if not best then
                    best = b
                else
                    local bt = XUtil.normTime(b.durChapterTime)
                    local ht = XUtil.normTime(best.durChapterTime)
                    if bt > ht or (bt == ht
                        and (tonumber(b.durChapterIndex) or 0) > (tonumber(best.durChapterIndex) or 0)) then
                        best = b
                    end
                end
            end
        end
    end
    if best and last_url and tostring(last_url) ~= "" then
        local want = tostring(last_url)
        for _i, b in ipairs(books) do
            if type(b) == "table" and tostring(b.bookUrl or "") == want then return b end
        end
    end
    return best
end

return MetaCache
