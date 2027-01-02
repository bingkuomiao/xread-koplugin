-- xread.koplugin/xread/cache/meta_cache.lua
-- 轻量元数据缓存：书架/目录落本地 JSON；坏缓存视为未命中，不影响主流程。
local Safe = require("xread.core.err").scope("metacache")
local Paths       = require("xread.core.paths")
local util        = require("util")
local XUtil = require("xread.core.util")
local Perf = require("xread.core.perf")
local ChapterNo = require("xread.core.chapter_no")
local MetaCache = {}
MetaCache.__index = MetaCache
local JC = require("xread.data.json_cache")
local fileFp = JC.fingerprint
local readJson = JC.read_json
local writeJson = JC.write_json
local hdrPath = JC.hdr_path
local readHdr = JC.read_hdr
local writeHdr = JC.write_hdr
function MetaCache:new(root)
    local dir = root or (Paths.bookDir() .. "/meta")
    util.makePath(dir)
    return setmetatable({ dir = dir, _shelf_memo = nil, _shelf_deleted = {} }, self)
end
local SHELF_DELETED_TTL = 600
local function shelf_book_key(book_or_url)
    if type(book_or_url) == "table" then return tostring(book_or_url.bookUrl or book_or_url.name or "") end
    return tostring(book_or_url or "")
end
function MetaCache:markShelfDeleted(book_or_url)
    local key = shelf_book_key(book_or_url)
    if key == "" then return nil end
    self._shelf_deleted = self._shelf_deleted or {}
    self._shelf_deleted[key] = os.time()
    return key
end
function MetaCache:clearShelfDeleted(book_or_url)
    local key = shelf_book_key(book_or_url)
    if key == "" or not self._shelf_deleted then return nil end
    self._shelf_deleted[key] = nil
    return key
end
function MetaCache:filterDeletedShelf(books)
    if type(books) ~= "table" then return books end
    local tombstones = self._shelf_deleted
    if not tombstones then return books end
    local now, out, changed = os.time(), {}, false
    for _i, b in ipairs(books) do
        local key = shelf_book_key(b)
        local at = key ~= "" and tombstones[key] or nil
        if at and now - at > SHELF_DELETED_TTL then
            tombstones[key] = nil
            at = nil
        end
        if at then changed = true else out[#out + 1] = b end
    end
    return changed and out or books
end
function MetaCache:shelfPath()
    return self.dir .. "/shelf.json"
end
function MetaCache:getShelf(max_age)
    local path = self:shelfPath()
    local fp = fileFp(path)
    local memo = self._shelf_memo
    if not (memo and fp and memo.fp == fp) then
        local d = readJson(path)
        if not d or type(d.books) ~= "table" or #d.books == 0 then
            self._shelf_memo = nil
            return nil
        end
        memo = {
            fp = fileFp(path) or fp or "",
            time = tonumber(d.time) or 0,
            books = d.books,
            order_dirty = d.order_dirty == true,
            order_dirty_at = tonumber(d.order_dirty_at) or 0,
        }
        self._shelf_memo = memo
    end
    if type(memo.books) ~= "table" or #memo.books == 0 then return nil end
    if max_age and os.time() - (memo.time or 0) > max_age then return nil end
    return memo.books
end
function MetaCache:putShelf(books, opts)
    books = self:filterDeletedShelf(books)
    if type(books) ~= "table" or #books == 0 then return nil end
    local dirty = opts and opts.order_dirty
    if dirty == nil then dirty = self:orderDirty() end
    local d = { time = os.time(), books = books }
    if dirty then d.order_dirty = true; d.order_dirty_at = self._shelf_memo and self._shelf_memo.order_dirty_at or os.time() end
    self._shelf_memo = nil
    local ok = writeJson(self:shelfPath(), d)
    if ok and opts and opts.order_dirty == true then self:notifyOrderDirty() end
    return ok
end
function MetaCache:orderDirty()
    self:getShelf(nil)
    return self._shelf_memo ~= nil and self._shelf_memo.order_dirty == true
end
function MetaCache:markOrderDirty()
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    d.order_dirty = true
    d.order_dirty_at = os.time()
    self._shelf_memo = nil
    local ok = writeJson(self:shelfPath(), d)
    if ok then self:notifyOrderDirty() end
    return ok
end
function MetaCache:clearOrderDirty()
    local d = readJson(self:shelfPath())
    if not d then return nil end
    d.order_dirty = nil
    d.order_dirty_at = nil
    self._shelf_memo = nil
    return writeJson(self:shelfPath(), d)
end
function MetaCache:notifyOrderDirty()
    if type(self.on_order_dirty) == "function" then Safe.safe(self.on_order_dirty) end
end
function MetaCache:clearShelf()
    self._shelf_memo = nil
    Safe.probe(os.remove, self:shelfPath())
end
function MetaCache:updateShelfProgress(book_url, dur_index, when_ts, chapters)
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local changed = false
    local hit_pos = nil
    local zero = tonumber(dur_index)
    if zero and type(chapters) == "table" and #chapters > 0 then
        zero = math.max(0, math.min(zero, #chapters - 1))
    end
    local want = shelf_book_key(book_url)
    for _i, b in ipairs(d.books) do
        if shelf_book_key(b) == want then
            local prev_idx = tonumber(b.durChapterIndex)
            local chapter_changed = zero and zero ~= prev_idx
            b.durChapterIndex = zero or b.durChapterIndex
            if chapter_changed then
                b.durChapterPos = 0
                b.durChapterTitle = nil
                b.durChapterNo, b.durChapterNoAt = nil, nil
            end
            b.durChapterTime = XUtil.normTime(when_ts or XUtil.nowMs())
            if zero and type(chapters) == "table" and #chapters > 0 then
                local ch = chapters[zero + 1]
                local title = type(ch) == "table" and (ch.title or ch.name) or nil
                title = title and tostring(title) or ""
                if title ~= "" then b.durChapterTitle = title end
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
        local moved = false
        local was_dirty = d.order_dirty == true
        if hit_pos and hit_pos > 1 then
            local hit = table.remove(d.books, hit_pos)
            table.insert(d.books, 1, hit)
            d.order_dirty = true
            d.order_dirty_at = os.time()
            moved = true
        end
        d.time = os.time()
        self._shelf_memo = nil
        local ok = writeJson(self:shelfPath(), d)
        if ok and (moved or was_dirty) then self:notifyOrderDirty() end
        return ok
    end
    return nil
end
-- 打开书即置顶本地书架（不依赖进度更新）：空目录/占位页不会走 updateShelfProgress，
-- 但首页 hero 已显示该书；这里同步书架顺序并标记 dirty，保证 hero 与书架首项一致。
function MetaCache:touchShelfBook(book_or_url)
    local want = type(book_or_url) == "table"
        and tostring(book_or_url.bookUrl or book_or_url.name or "")
        or tostring(book_or_url or "")
    if want == "" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local hit_pos = nil
    for i, b in ipairs(d.books) do
        if type(b) == "table" and tostring(b.bookUrl or b.name or "") == want then
            hit_pos = i
            break
        end
    end
    if not hit_pos then return nil end
    local was_dirty = d.order_dirty == true
    local moved = hit_pos > 1
    if not (moved or was_dirty) then return true end
    if moved then
        table.insert(d.books, 1, table.remove(d.books, hit_pos))
        d.order_dirty = true
        d.order_dirty_at = os.time()
    end
    d.time = os.time()
    self._shelf_memo = nil
    local ok = writeJson(self:shelfPath(), d)
    if ok then self:notifyOrderDirty() end
    return ok
end
function MetaCache:applyServerProgress(book_url, p)
    if type(p) ~= "table" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local want = tostring(book_url or "")
    for i, b in ipairs(d.books) do
        if tostring(b.bookUrl or b.name or "") == want then
            local was_dirty = d.order_dirty == true
            local prev_idx = tonumber(b.durChapterIndex)
            local new_idx = tonumber(p.durChapterIndex)
            local chapter_changed = new_idx and new_idx ~= prev_idx
            if new_idx then b.durChapterIndex = new_idx end
            local p_pos = tonumber(p.durChapterPos)
            if p_pos then
                b.durChapterPos = p_pos
            elseif chapter_changed then
                b.durChapterPos = 0
            end
            if tonumber(p.durChapterTime) then b.durChapterTime = XUtil.normTime(p.durChapterTime) end
            if chapter_changed then
                b.durChapterTitle = nil
                b.durChapterNo, b.durChapterNoAt = nil, nil
            end
            local p_title = p.durChapterTitle and tostring(p.durChapterTitle) or ""
            if p_title ~= "" then b.durChapterTitle = p.durChapterTitle end
            if p.progressClientId then b.progressClientId = p.progressClientId end
            local dur = tonumber(b.durChapterIndex)
            if dur then
                local chapters = nil
                Safe.safe(function() chapters = self:getChapters(b) end)
                if type(chapters) == "table" and #chapters > 0 then
                    local zero = math.max(0, math.min(dur, #chapters - 1))
                    local ch = chapters[zero + 1]
                    local ctitle = type(ch) == "table" and (ch.title or ch.name) or nil
                    ctitle = ctitle and tostring(ctitle) or ""
                    if p_title == "" and (chapter_changed or tostring(b.durChapterTitle or "") == "") and ctitle ~= "" then
                        b.durChapterTitle = ctitle
                    end
                    local no, tot = ChapterNo.posFromDur(chapters, zero,
                        tonumber(p.chapterTotalNo) or tonumber(p.totalChapterNum)
                        or tonumber(b.chapterTotalNo) or tonumber(b.totalChapterNum) or 0)
                    if no and no > 0 then b.durChapterNo, b.durChapterNoAt = no, zero end
                    if tot and tot > 0 then b.chapterTotalNo = tot end
                else
                    if tonumber(p.durChapterNo) and tonumber(p.durChapterNo) > 0 then
                        b.durChapterNo = tonumber(p.durChapterNo)
                        b.durChapterNoAt = tonumber(p.durChapterNoAt) or dur
                    else
                        b.durChapterNo, b.durChapterNoAt = nil, nil
                    end
                    local total_no = tonumber(p.chapterTotalNo) or tonumber(p.totalChapterNum)
                    if total_no and total_no > 0 then b.chapterTotalNo = total_no end
                end
                if tonumber(p.totalChapterNum) then b.totalChapterNum = tonumber(p.totalChapterNum) end
            end
            local moved = i > 1
            if moved then
                table.insert(d.books, 1, table.remove(d.books, i))
                d.order_dirty = true
                d.order_dirty_at = os.time()
            end
            d.time = os.time()
            self._shelf_memo = nil
            local ok = writeJson(self:shelfPath(), d)
            if ok and (moved or was_dirty) then self:notifyOrderDirty() end
            return ok
        end
    end
    return nil
end
function MetaCache:replaceShelfBook(old_url, nb)
    if type(nb) ~= "table" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local want = shelf_book_key(old_url)
    for _i, b in ipairs(d.books) do
        if shelf_book_key(b) == want then
            for _, k in ipairs({ "bookUrl", "origin", "originName", "name", "author", "tocUrl", "coverUrl", "intro", "kind" }) do
                if nb[k] ~= nil and nb[k] ~= "" then b[k] = nb[k] end
            end
            d.time = os.time()
            self._shelf_memo = nil
            return writeJson(self:shelfPath(), d)
        end
    end
    return nil
end
function MetaCache:updateShelfIntro(book_url, intro)
    intro = tostring(intro or "")
    if intro == "" then return nil end
    local d = readJson(self:shelfPath())
    if not d or type(d.books) ~= "table" then return nil end
    local changed = false
    local want = shelf_book_key(book_url)
    for _i, b in ipairs(d.books) do
        if shelf_book_key(b) == want then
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
function MetaCache:mergeShelf(remote_books, local_books)
    remote_books = self:filterDeletedShelf(remote_books)
    local_books = self:filterDeletedShelf(local_books)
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
    local local_by_key, local_by_name = {}, {}
    for _i, lb in ipairs(local_books_) do
        local k = key(lb)
        if k then local_by_key[k] = lb end
        local n = lb.name and (tostring(lb.name) .. "|" .. tostring(lb.author or "")) or nil
        if n then local_by_name[n] = lb end
    end
    local function find_local(rb)
        local k = key(rb)
        local hit = k and local_by_key[k] or nil
        if hit then return hit end
        local n = rb.name and (tostring(rb.name) .. "|" .. tostring(rb.author or "")) or nil
        return n and local_by_name[n] or nil
    end
    local function merge_progress(local_b, remote_b)
        local li = tonumber(local_b.durChapterIndex)
        local lt = XUtil.normTime(local_b.durChapterTime)
        local ri = tonumber(remote_b.durChapterIndex)
        local rt = XUtil.normTime(remote_b.durChapterTime)
        if li ~= nil and (ri == nil or lt > rt or (lt == rt and li > ri)) then
            remote_b.durChapterIndex = li
            remote_b.durChapterTime = lt
            remote_b.progressClientId = local_b.progressClientId or remote_b.progressClientId
            remote_b.durChapterNo = local_b.durChapterNo
            remote_b.durChapterNoAt = local_b.durChapterNoAt
            remote_b.chapterTotalNo = local_b.chapterTotalNo
            if li ~= ri then remote_b.durChapterPos = tonumber(local_b.durChapterPos) or 0
            elseif local_b.durChapterPos ~= nil then remote_b.durChapterPos = tonumber(local_b.durChapterPos) or 0 end
            -- 本地切到新章但缺标题时，必须清掉服务端旧章标题，避免合并后新章号配旧标题
            if li ~= ri and (local_b.durChapterTitle == nil or tostring(local_b.durChapterTitle) == "") then
                remote_b.durChapterTitle = nil
            end
            if local_b.durChapterTitle ~= nil and tostring(local_b.durChapterTitle) ~= "" then remote_b.durChapterTitle = local_b.durChapterTitle end
        end
        return remote_b
    end
    if self:orderDirty() then
        local by_key, out, used = {}, {}, {}
        for _i, rb in ipairs(remote_books) do
            local k = key(rb)
            if k and not by_key[k] then by_key[k] = rb end
        end
        for _i, lb in ipairs(local_books_) do
            local k = key(lb)
            local rb = k and by_key[k] or nil
            if rb and not used[rb] then
                used[rb] = true
                out[#out + 1] = merge_progress(lb, rb)
            end
        end
        for _i, rb in ipairs(remote_books) do
            if type(rb) == "table" and not used[rb] then out[#out + 1] = rb end
        end
        if #out > 0 then return out end
    end
    local out, seen = {}, {}
    for _i, rb in ipairs(remote_books) do
        if type(rb) == "table" then
            local k = key(rb)
            if not (k and seen[k]) then
                if k then seen[k] = true end
                local lb = find_local(rb)
                out[#out + 1] = lb and merge_progress(lb, rb) or rb
            end
        end
    end
    if #out == 0 then return remote_books end
    return out
end
function MetaCache:warm()
    Safe.safe(function() self:getShelf(nil) end)
end
function MetaCache:chaptersPath(book)
    local id = book.bookUrl or book.name or "book"
    local key = XUtil.hash64(id)
    return self.dir .. "/chapters_" .. key .. ".json"
end
function MetaCache:getChapters(book, max_age)
    Perf.begin("meta_chapters")
    local path = self:chaptersPath(book)
    local total = tonumber(book.totalChapterNum or 0)
    local memo = self._chapters_memo and self._chapters_memo[path]
    local memo_meta = memo and (self._chapters_memo_meta or {})[path]
    local memo_fp = memo_meta and memo_meta.fp
    local fp = memo_fp and fileFp(path)
    if type(memo) == "table" and #memo > 0 and memo_fp and fp and fp == memo_fp then
        local memo_total = tonumber((self._chapters_memo_total or {})[path] or 0)
        local memo_time = tonumber(memo_meta.time or 0)
        if not (total > 0 and memo_total > 0 and total ~= memo_total) and not (max_age and os.time() - memo_time > max_age) then
            Perf.finish("meta_chapters", "memo chapters=" .. tostring(#memo))
            return memo
        end
    end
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
    if not hdr then writeHdr(path, d.time, cached_total, #d.chapters) end
    self:_memoChapters(path, d.chapters, cached_total, tonumber(d.time) or 0, fileFp(path))
    return d.chapters
end
function MetaCache:peekChapters(book)
    local path = self:chaptersPath(book)
    local chapters = path and (self._chapters_memo or {})[path]
    local total = tonumber(book.totalChapterNum or 0)
    local cached = (self._chapters_memo_total or {})[path] or 0
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    if total > 0 and cached > 0 and total ~= cached then return nil end
    return chapters
end
function MetaCache:_memoChapters(path, chapters, total, time, fp)
    self._chapters_memo = self._chapters_memo or {}
    self._chapters_memo_total = self._chapters_memo_total or {}
    self._chapters_memo_meta = self._chapters_memo_meta or {}
    self._chapters_memo[path], self._chapters_memo_total[path] = chapters, total
    self._chapters_memo_meta[path] = { time = tonumber(time) or 0, fp = fp or "" }
end
function MetaCache:hasFreshChapters(book, max_age)
    local path = self:chaptersPath(book)
    local total = tonumber(book.totalChapterNum or 0)
    if not fileFp(path) then return false end
    local hdr = readHdr(path)
    if not hdr then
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
function MetaCache:removeChapters(book)
    local path = self:chaptersPath(book)
    Safe.probe(os.remove, path)
    Safe.probe(os.remove, hdrPath(path))
    if self._chapters_memo then self._chapters_memo[path] = nil end
    if self._chapters_memo_total then self._chapters_memo_total[path] = nil end
    if self._chapters_memo_meta then self._chapters_memo_meta[path] = nil end
end
local function cachedContentCount(chapters)
    local n = 0
    if type(chapters) ~= "table" then return n end
    for i = 1, #chapters do
        local ch = chapters[i]
        if type(ch) ~= "table" or ch.isVolume ~= true then n = n + 1 end
    end
    return n
end
function MetaCache:chaptersMismatch(book, chapters, cached_total)
    if type(book) ~= "table" or type(chapters) ~= "table" or #chapters == 0 then return false end
    local total = tonumber(book.totalChapterNum) or 0
    if total > 0 then
        local ct = tonumber(cached_total) or 0
        if ct > 0 and ct ~= total then return true end
        local n = cachedContentCount(chapters)
        if n > 0 and n ~= total then return true end
    end
    local title_total = tonumber(book.chapterTotalNo) or 0
    if title_total > 0 then
        local got = tonumber(ChapterNo.total(chapters, 0)) or 0
        if got > 0 and got ~= title_total then return true end
    end
    return false
end
function MetaCache:dropStaleMismatchedChapters(book, max_age)
    if type(book) ~= "table" or max_age == nil then return false end
    local path = self:chaptersPath(book)
    if not fileFp(path) then return false end
    local hdr = readHdr(path)
    if hdr and tonumber(hdr.time) and os.time() - tonumber(hdr.time) <= max_age then return false end
    local d = readJson(path)
    if type(d) ~= "table" or type(d.chapters) ~= "table" or #d.chapters == 0 then return false end
    local t = (hdr and tonumber(hdr.time)) or tonumber(d.time)
    if not t or os.time() - t <= max_age then return false end
    local cached_total = tonumber(d.total) or 0
    if cached_total <= 0 and hdr then cached_total = tonumber(hdr.total) or 0 end
    if not self:chaptersMismatch(book, d.chapters, cached_total) then return false end
    self:removeChapters(book)
    return true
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
        self:_memoChapters(path, chapters, total, t, fileFp(path))
    end
    return ok
end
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
        local want = shelf_book_key(last_url)
        for _i, b in ipairs(books) do
            if type(b) == "table" and shelf_book_key(b) == want then return b end
        end
    end
    return best
end
return MetaCache
