-- xread.koplugin/xread/feature/cache/comic_open.lua
local Plog = require("xread.core.plog")
local Timer = require("xread.core.timer")
local Idle = require("xread.core.idle")
local UIManager = require("ui/uimanager")
local Poll = require("xread.core.poll")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local T = require("ffi/util").template
local ffiutil = require("ffi/util")
local MessageBox = require("xread.panels.message_box")
local ComicLayout = require("xread.reader.comic_layout")
local ComicCache = require("xread.cache.comic_cache")
local ComicReadIndex = require("xread.data.comic_read_index")
local ComicPlate = require("xread.reader.comic_plate")
local LocalUtil = require("xread.core.local_util")
local Paths = require("xread.core.paths")
local Footer = require("xread.reader.reader_footer")
local Archiver = require("ffi/archiver")
local Pack = require("xread.feature.cache.pack")
local guard = require("xread.feature.cache.guard")
local comicPathOf, markComicBook, packComicRange = Pack.comicPathOf, Pack.markComicBook, Pack.packRange
local TRIM_GAP, TRIM_SLOW, TRIM_COOL = 1.5, 0.6, 30
local trim_gate = { key = nil, at = 0, around = nil, pending = false, cool_until = 0 }
local function now_s()
    local ok, sec, usec = guard(function() return ffiutil.gettime() end)
    if ok and sec then
        return (tonumber(sec) or 0) + (tonumber(usec) or 0) / 1000000
    end
    return os.time()
end
local function buildLayout(path, start_index)
    local okm, man = guard(function() return ComicCache.readMan(path) end)
    if okm and type(man) == "table" and tonumber(man.chs) == 1
        and tonumber(man.index) == tonumber(start_index) and man.pages > 0
        and ComicCache.zipPages(path) == man.pages then
        Plog.dlogd("comic_open", "layout_fastpath pages=%d", man.pages)
        return { { chapter = start_index, pages = man.pages,
            start_page = 1, end_page = man.pages } }
    end
    return ComicLayout.build(path)
end
local function order_by_near(order, anchor)
    table.sort(order, function(a, b)
        local da, db = math.abs(a - anchor), math.abs(b - anchor)
        if da ~= db then return da < db end
        return a < b
    end)
    return order
end
local function reading_window(reading, ahead)
    return ComicCache.readingWindow(reading, ahead)
end
local function prune_comic_order(job, anchor, ahead, ranges)
    local keep = {}
    for k = -1, ahead do
        local idx = anchor + k
        if idx >= 1 then keep[idx] = true end
    end
    for _r, range in ipairs(ranges or {}) do
        for i = range[1], range[2] do
            if i >= 1 then keep[i] = true end
        end
    end
    local kept = {}
    for _i, idx in ipairs(job.order) do
        if keep[idx] then kept[#kept + 1] = idx end
    end
    local dropped = #job.order - #kept
    job.order = kept
    for idx in pairs(job.queue) do
        if not keep[idx] then job.queue[idx] = nil end
    end
    return keep, dropped
end
local function trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)
    local keep, dropped = prune_comic_order(job, anchor, ahead, ranges)
    if dropped <= 0 then return 0 end
    local cur = SHARED.comic_visual
    if job.pid and cur and cur.key == job.key and not keep[tonumber(cur.index)] then
        guard(ffiutil.terminateSubProcess, job.pid)
        guard(LocalUtil.reapSubProcessAsync, job.pid, 1)
        if job.part then
            guard(os.remove, job.part)
            guard(os.remove, job.part .. ".txt")
        end
        job.pid, job.part = nil, nil
        SHARED.comic_visual = nil
    end
    Plog.dlog("comic_prefetch", "trim anchor=%d dropped=%d queued=%d",
        anchor, dropped, #job.order)
    return dropped
end
local function trim_queue(SHARED, job, ahead, anchor, ranges)
    if not job or job.cancelled then return end
    trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)
end
local function extend_global_protect(protect, path_of, ahead, read_idx, fallback_idx)
    local function idx_of(v)
        if type(v) == "table" then return tonumber(v.index) end
        return tonumber(v)
    end
    local seen = {}
    for _i, p in ipairs(protect) do seen[p] = true end
    local stems = {}
    for stem in pairs(read_idx) do stems[#stems + 1] = stem end
    for stem in pairs(fallback_idx) do
        if not idx_of(read_idx[stem]) then stems[#stems + 1] = stem end
    end
    for _i, stem in ipairs(stems) do
        local idx = idx_of(read_idx[stem]) or idx_of(fallback_idx[stem])
        if idx then
            for _k, w in ipairs(reading_window(idx, ahead)) do
                local p = path_of(stem, w)
                if not seen[p] then seen[p] = true protect[#protect + 1] = p end
            end
        end
    end
    return protect
end
local function book_protect(P, C)
    local book = C.book
    local reading = C.reading
    local window = reading_window(reading, C.ahead)
    local protect = {}
    local around_in_window = false
    for _i, idx in ipairs(window) do
        protect[#protect + 1] = P.path_of(book, idx)
        if C.around and tonumber(C.around) == idx then around_in_window = true end
    end
    local pin = C.around and (not reading or around_in_window) and tonumber(C.around) or nil
    if pin then protect[#protect + 1] = P.path_of(book, pin) end
    return protect, pin, window
end
local function compute_trim(P, C)
    local book, around = C.book, C.around
    local stem = P.stem_of(book)
    P.ComicCache.cleanParts(P.BOOK_DIR, stem)
    local _protect, pin, window = book_protect(P, C)
    local d1, f1, o1 = P.ComicCache.trimBook(P.BOOK_DIR, stem,
        pin, C.spill_keep, C.quota_mb, window)
    if (o1 or 0) > 0 then
        Plog.dlog("comic_trim", "over around=%s pin=%s over=%d spill=%d quota_mb=%d",
            tostring(around), tostring(pin), o1, C.spill_keep, C.quota_mb)
    end
    return d1 or 0, f1 or 0
end
local function compute_global_trim(P, C)
    local protect = book_protect(P, {
        book = C.book, around = C.around,
        reading = tonumber(P.SHARED.index), ahead = C.ahead,
    })
    extend_global_protect(protect,
        function(s, idx) return P.BOOK_DIR .. "/" .. s .. "_" .. idx .. ".cbz" end,
        C.ahead, P.ReadIndex.indices(P.BOOK_DIR), P.ComicCache.recentIndexByStem(P.BOOK_DIR))
    local d2, f2 = P.ComicCache.trimGlobal(P.BOOK_DIR, C.quota_mb, protect)
    return d2 or 0, f2 or 0
end
local function schedule_global_trim(P, C, book, around)
    Idle.schedule("cache.comic.global", function()
        local ok, d2, f2 = guard(function()
            return compute_global_trim(P, { book = book, around = around,
                quota_mb = C.quota_mb, ahead = C.ahead })
        end)
        if ok and (d2 or 0) > 0 then
            Plog.dlog("comic_trim", "global del=%d freed=%d", d2, f2 or 0)
        end
    end, { quiet = 2, max_wait = 20 })
end
local function trim_opts(self)
    return {
        spill_keep = tonumber(SHARED.services.settings_log.getSetting(self, "comic_keep_issues", 3)) or 3,
        quota_mb = tonumber(SHARED.services.settings_log.getSetting(self, "comic_cache_mb", 128)) or 128,
        ahead = math.max(0, tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "2")) or 2),
    }
end
local function trim_comic_cache(P, C)
    local book, around, force = C.book, C.around, C.force == true
    local reading = C.reading_fixed and tonumber(C.reading) or tonumber(P.SHARED.index)
    local stem = P.stem_of(book)
    if reading then
        guard(function() P.ReadIndex.set(P.BOOK_DIR, stem, reading) end)
    end
    local now, gate = now_s(), P.gate
    local verdict = P.ComicCache.trimGate(gate, stem, now, force, TRIM_GAP)
    if verdict == "defer" then
        gate.around = around
        if not gate.pending then
            gate.pending = true
            local reading_at = reading
            Timer.fire("cache.comic", TRIM_GAP, function()
                local a = gate.around
                gate.pending, gate.key = false, nil
                guard(function() trim_comic_cache(P, { book = book, around = a,
                    reading = reading_at, reading_fixed = true,
                    spill_keep = C.spill_keep, quota_mb = C.quota_mb, ahead = C.ahead }) end)
            end)
        end
        return 0, 0
    end
    if verdict == "cool" then return 0, 0 end
    local ok, del, freed = guard(function()
        return compute_trim(P, { book = book, around = around, reading = reading,
            spill_keep = C.spill_keep, quota_mb = C.quota_mb, ahead = C.ahead })
    end)
    if not ok then return 0, 0 end
    gate.key, gate.at = stem, now_s()
    local cost = gate.at - now
    if cost > TRIM_SLOW then
        gate.cool_until = gate.at + TRIM_COOL
        Plog.dlog("comic_trim", "slow cost=%.2fs cool=%ds", cost, math.floor(TRIM_COOL))
    end
    schedule_global_trim(P, C, book, around)
    return del or 0, freed or 0
end
local M, api = {}, {}
local function install_comic_prefetch(XRead, SHARED)
local function cancelComicPrefetch(reason)
    local job = SHARED._comic_job
    if not job then return end
    SHARED._comic_job = nil
    job.cancelled = true
    if job.pid then
        local pid = job.pid
        guard(ffiutil.terminateSubProcess, pid)
        local tries = 0
        local function reap()
            tries = tries + 1
            local ok, done = guard(ffiutil.isSubProcessDone, pid)
            if ok and done then return end
            if tries > 10 then guard(ffiutil.terminateSubProcess, pid) return end
            Timer.fire("cache.comic", 0.4, reap)
        end
        reap()
    end
    if job.part then
        guard(os.remove, job.part)
        guard(os.remove, job.part .. ".txt")
    end
    Plog.dlog("comic_prefetch", "cancel reason=%s", tostring(reason))
end
SHARED.cancelComicPrefetch = cancelComicPrefetch
function api.prefetchChapters(self, book, chapters, from_index, count)
    count = tonumber(count) or 1
    if count < 1 or type(chapters) ~= "table" then return end
    from_index = tonumber(from_index) or 1
    local last = math.min(from_index + count - 1, #chapters)
    if from_index > last then return end
    local key = tostring(book.bookUrl or book.name or "")
    local job = SHARED._comic_job
    if job and (job.cancelled or job.key ~= key) then
        cancelComicPrefetch("replace")
        job = nil
    end
    if not job then
        job = { key = key, book = book, chapters = chapters, queue = {}, order = {},
            cancelled = false, pid = nil, part = nil, worker_alive = false }
        SHARED._comic_job = job
    end
    for i = from_index, last do
        if not job.queue[i] then
            job.queue[i] = true
            job.order[#job.order + 1] = i
        end
    end
    order_by_near(job.order, from_index)
    if job.worker_alive then
        Plog.dlogd("comic_prefetch", "merge %d..%d queued=%d anchor=%d",
            from_index, last, #job.order, from_index)
        return
    end
    job.worker_alive = true
    Plog.dlog("comic_prefetch", "begin %d..%d book=%s queued=%d",
        from_index, last, tostring(book.name), #job.order)
    local function finish()
        job.worker_alive = false
        SHARED.comic_visual = nil
        if SHARED._comic_job == job then SHARED._comic_job = nil end
        Plog.dlog("comic_prefetch", "done")
    end
    local function nextTarget()
        while #job.order > 0 do
            local i = table.remove(job.order, 1)
            job.queue[i] = nil
            local p = comicPathOf(book, i)
            if ComicCache.packOk(p) and ComicCache.hasDone(p) then
                Plog.dlogd("comic_prefetch", "skip i=%d reason=cached", i)
            else
                return i, p
            end
        end
        return nil
    end
    local pump
    pump = function()
        if job.cancelled or SHARED._comic_job ~= job then finish() return end
        if SHARED.book and tostring(SHARED.book.bookUrl or SHARED.book.name or "") ~= key then
            Plog.dlogd("comic_prefetch", "stop reason=book_changed")
            cancelComicPrefetch("book_changed")
            return
        end
        local target, path = nextTarget()
        if target then
            SHARED.comic_visual = { key = key, index = target }
        end
        if not target then finish() return end
        local ch = chapters[target]
        if not ch then pump() return end
        local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
            local Archiver = require("ffi/archiver")
            local tmp = path .. ".part"
            guard(os.remove, tmp)
            local arc = Archiver.Writer:new{}
            if not arc:open(tmp, "zip") then return end
            arc:setZipCompression("store")
            local ok_html, html = guard(function() return self.client:getBookContentRaw(ch, book) end)
            if not ok_html then return end
            local urls = self.client:extractImageUrls(html)
            local mtime = os.time()
            local okn, fail = 0, 0
            local par = type(Pack.parallelImages) == "function"
                and tonumber(Pack.parallelImages()) or tonumber(Pack.PARALLEL_IMAGES) or 1
            if #urls >= 2 and par > 1 and type(Pack.fetchImageBatch) == "function" then
                Pack.fetchImageBatch(self.client, book, urls, 1, #urls, ffiutil, {
                    max_parallel = par,
                    on_result = function(j, data)
                        if data then
                            okn = okn + 1
                            arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                        else
                            fail = fail + 1
                        end
                    end,
                })
            else
                for j = 1, #urls do
                    local data = self.client:downloadImage(urls[j], nil, book.origin, 10)
                    if data then
                        okn = okn + 1
                        arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                    else
                        fail = fail + 1
                    end
                end
            end
            arc:close()
            local f = io.open(path .. ".part.txt", "w")
            if f then
                f:write(string.format("ok=%d fail=%d expect=%d", okn, fail, #urls))
                f:close()
            end
        end, false)
        if not (ok_fork and type(pid) == "number") then
            Plog.dlogw("comic_prefetch", "fork_failed i=%d", target)
            finish()
            return
        end
        job.pid, job.part = pid, path .. ".part"
        Poll.every(0.5, function()
            if job.cancelled or SHARED._comic_job ~= job then return false end
            if not ffiutil.isSubProcessDone(pid, false) then return true end
            job.pid = nil
            local tmp = path .. ".part"
            local okn, fail, expect = 0, 0, 0
            local f = io.open(path .. ".part.txt", "r")
            if f then
                local s = f:read("*a") or ""
                f:close()
                okn = tonumber(s:match("ok=(%d+)") or 0) or 0
                fail = tonumber(s:match("fail=(%d+)") or 0) or 0
                expect = tonumber(s:match("expect=(%d+)") or 0) or 0
            end
            guard(os.remove, path .. ".part.txt")
            if ComicCache.packOk(tmp) then
                if lfs.attributes(path, "mode") == "file" then guard(os.remove, path) end
                if os.rename(tmp, path) then
                    if fail == 0 and okn > 0 then
                        ComicCache.markDone(path, okn)
                    else
                        ComicCache.clearDone(path)
                    end
                    ComicCache.writeMan(path, {
                        book = book.bookUrl or book.name,
                        chapter = ch and (ch.url or ch.chapterUrl) or "",
                        pages = okn,
                        total = expect,
                        complete = (fail == 0 and expect > 0 and okn >= expect),
                    })
                    Plog.dlog("comic_prefetch", "chunk i=%d bytes=%d ok=%d fail=%d",
                        target, lfs.attributes(path, "size") or 0, okn, fail)
                    guard(function() api.trimCache(self, book, target) end)
                    if SHARED.catalog_cache_notify then guard(SHARED.catalog_cache_notify) end
                else
                    guard(os.remove, tmp)
                    Plog.dlogw("comic_prefetch", "rename_failed i=%d", target)
                end
            else
                guard(os.remove, tmp)
                Plog.dlogw("comic_prefetch", "part_invalid i=%d", target)
            end
            job.part = nil
            pump()
            return false
        end)
    end
    pump()
end
end
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    api = SHARED.services.comic_open or api; SHARED.services.comic_open = api
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local readable_error_parts = env.readable_error_parts
    install_comic_prefetch(XRead, SHARED)
    function api.trimCache(self, book, around, force)
        if type(book) ~= "table" then return 0, 0 end
        local P = { ComicCache = ComicCache, ReadIndex = ComicReadIndex,
            stem_of = bookCacheStem, path_of = comicPathOf, BOOK_DIR = BOOK_DIR,
            SHARED = SHARED, gate = trim_gate }
        local C = trim_opts(self)
        C.book, C.around, C.force = book, around, force
        local del, freed = trim_comic_cache(P, C)
        if (del or 0) > 0 then
            Plog.dlog("comic_trim", "book=%s around=%s del=%d freed=%d",
                tostring(book.name), tostring(around), del, freed)
        end
        return del, freed
    end
    function api.extendIfNeeded(self, book, chapters, index, attempt)
        attempt = tonumber(attempt) or 0
        if attempt > 5 then return end
        if type(book) ~= "table" or type(chapters) ~= "table" then return end
        local path = comicPathOf(book, index)
        if not ComicCache.packOk(path) then return end
        if ComicCache.hasDone(path) then return end
        local cur = tonumber(SHARED.index) or tonumber(SHARED.doc_first) or 0
        if cur == tonumber(index) then
            Timer.fire("cache.comic", 30, function()
                api.extendIfNeeded(self, book, chapters, index, attempt + 1)
            end)
            return
        end
        Plog.dlog("comic_extend", "rebuild index=%d attempt=%d", index, attempt)
        api.prefetchChapters(self, book, chapters, index, 1)
    end
    function api.downloadAndOpen(self, book, chapters, start_index, after_open)
        start_index = tonumber(start_index) or 1
        if start_index < 1 then start_index = 1 end
        if type(chapters) ~= "table" or #chapters == 0 then return end
        if start_index > #chapters then start_index = #chapters end
        local _ch = chapters[start_index]
        local _ct = _ch and (_ch.title or _ch.name)
        local _ch_label = tostring((_ct ~= nil and _ct ~= "") and _ct or start_index)
        local function waitToast()
            if ComicPlate.is_active() then
                Plog.dlog("comic_open", "toast_skip plate=1 index=%d", start_index)
                return
            end
            guard(function() MessageBox.toast(T(_("正在取 %1…"), _ch_label), 2.5) end)
        end
        local _plate_book_key = tostring(book.bookUrl or book.name or "")
        local _plate_prev = tonumber(SHARED.index)
        if type(after_open) == "function" then
            local _base_after_open = after_open
            after_open = function()
                guard(function() ComicPlate.close("doc_ready") end)
                return _base_after_open()
            end
        else
            after_open = function()
                guard(function() ComicPlate.close("doc_ready") end)
            end
        end
        local batch = tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "2")) or 2
        if batch < 1 then batch = 1 end
        local budget = tonumber(SHARED.services.settings_log.getSetting(self, "comic_open_budget", "30")) or 30
        local pages_limit = tonumber(SHARED.services.settings_log.getSetting(self, "comic_pages_limit", "20")) or 20
        local path = comicPathOf(book, start_index)
        local total = #chapters
        Plog.dlog("comic_open", "begin index=%d label=%s total=%d batch=%d budget=%ds limit=%d local=%s",
            start_index, _ch_label, total, batch, budget, pages_limit,
            tostring(lfs.attributes(path, "mode") == "file"))
        local open_ctx = {
            gen = tonumber(self._open_generation) or 0,
            path = tostring(path or ""),
            key = tostring(book.bookUrl or book.name or ""),
            index = start_index,
        }
        self._comic_open_ctx = open_ctx
        local function still_current()
            return self._comic_open_ctx == open_ctx
                and (tonumber(self._open_generation) or 0) == open_ctx.gen
        end
        local function drop_stale(where, why)
            guard(function() ComicPlate.close("stale") end)
            if self._comic_open_ctx == open_ctx then self._comic_open_ctx = nil end
            Plog.dlog("comic_open", "stale_drop where=%s index=%d reason=%s",
                tostring(where), start_index, tostring(why or "left"))
        end
        local function openIt()
            if not still_current() then
                drop_stale("open", "left_before_open")
                return
            end
            local layout = buildLayout(path, start_index)
            if not layout then
                Plog.dlogw("comic_open", "layout_failed path=%s", tostring(path))
            end
            do
                local pland = self._comic_prime_land
                self._comic_prime_land = nil
                if pland and type(SHARED.primeComicSidecar) == "function" then
                    guard(function() SHARED.primeComicSidecar(path, start_index, pland) end)
                end
            end
            SHARED.book, SHARED.chapters, SHARED.index = book, chapters, start_index
            SHARED.is_comic = true
            SHARED.comic_layout = layout
            markComicBook(book)
            guard(function()
                ComicReadIndex.set(Paths.bookDir(), bookCacheStem(book), start_index)
            end)
            local first_ch, last_ch = start_index, start_index
            if layout then
                first_ch, last_ch = ComicLayout.chapterRange(layout)
                SHARED.doc_first, SHARED.doc_last = first_ch, last_ch
            else
                SHARED.doc_first, SHARED.doc_last = start_index, start_index
            end
            SHARED.txt_path, SHARED.txt_size = path, fileSize(path)
            SHARED.file_last = last_ch
            Plog.dlog("comic_open", "layout=%s bytes=%d doc=%d..%d",
                ComicLayout.describe(layout), tonumber(SHARED.txt_size) or 0, first_ch, last_ch)
            Timer.fire("cache.comic", 0.5, function()
                local book_url = book.bookUrl or book.name
                local zero = math.max(0, start_index - 1)
                local client, meta_cache = self.client, self.meta_cache
                local forked = SHARED.services.feedback.spawnNetTask(self, function()
                    guard(function() client:saveBookProgress(book, zero) end)
                    guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
                end)
                if not forked then
                    Plog.dlogw("sync_comic_report", "skip reason=no_fork index=%d", start_index)
                    guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
                end
            end)
            api.prefetchChapters(self, book, chapters, last_ch + 1, batch)
            local prev_to = math.min(1, start_index - 1)
            if prev_to >= 1 then
                api.prefetchChapters(self, book, chapters,
                    math.max(1, start_index - prev_to), prev_to)
            end
            do
                local ranges = { { last_ch + 1, math.min(last_ch + batch, #chapters) } }
                if prev_to >= 1 then
                    ranges[#ranges + 1] = { math.max(1, start_index - prev_to), start_index - 1 }
                end
                trim_queue(SHARED, SHARED._comic_job, math.max(0, batch), start_index, ranges)
            end
            api.extendIfNeeded(self, book, chapters, start_index, 0)
            if not ComicCache.packOk(path) then
                Plog.dlogw("comic_open", "bad_pack index=%d", start_index)
                guard(os.remove, path)
                ComicCache.clearDone(path)
                ComicCache.clearMan(path)
                guard(function() ComicPlate.close("pack_failed") end)
                guard(function()
                    MessageBox.toast(T(_("这一话的文件不完整，已重新排队下载")), 2.5)
                end)
                return
            end
            SHARED.services.open_html.open(self, path, after_open)
            if type(Footer.scheduleComicFooterPaint) == "function" then
                guard(function() Footer.scheduleComicFooterPaint(self, "comic_open") end)
            end
        end
        if ComicCache.packOk(path) then
            local cur_ch = chapters[start_index]
            local ok_id, why = ComicCache.identityOk(path, book.bookUrl or book.name,
                (cur_ch and (cur_ch.url or cur_ch.chapterUrl)) or "")
            if ok_id then
                Plog.dlog("comic_open", "hit=local skip_download id=%s", tostring(why))
                openIt()
                return
            end
            Plog.dlogw("comic_open", "identity_mismatch index=%d why=%s", start_index, tostring(why))
            guard(os.remove, path)
            ComicCache.clearDone(path)
            ComicCache.clearMan(path)
        end
        local _doc = tostring(SHARED.txt_path or "")
        local _doc_stem = _doc:match("([^/\\]+)_%d+%.cbz$")
        local _stem = tostring(bookCacheStem(book) or "")
        local _plate_wanted = (_doc == "")
            or (_doc_stem ~= nil and _doc_stem == _stem and _doc ~= path)
        Plog.dlog("comic_plate", "gate wanted=%s prev=%s doc=%s path=%s",
            tostring(_plate_wanted), tostring(_plate_prev),
            tostring(_doc:match("[^/\\]+$")), tostring(path:match("[^/\\]+$")))
        if _plate_wanted then
            local _pch = chapters[start_index]
            local _ptitle = tostring((_pch and (_pch.title or _pch.name)) or start_index)
            guard(function()
                ComicPlate.show{
                    key = _plate_book_key .. "#" .. tostring(start_index),
                    title = T(_("正在加载 %1"), _ptitle),
                    sub = tostring(book.name or ""),
                    on_tap = function() SHARED.services.toolbar_ui._plateTapOpenMenu(self) end,
                }
            end)
            Plog.dlog("comic_plate", "show index=%d from=%s", start_index, tostring(_plate_prev))
        end
        if lfs.attributes(path, "mode") == "file" then
            guard(os.remove, path)
            ComicCache.clearDone(path)
            Plog.dlogw("comic_open", "drop_broken_pack path=%s", tostring(path))
        end
        local opts = { path = path, first = start_index, last = start_index,
            budget = budget, pages_limit = pages_limit }
        local function fallbackSync(quick)
            if not still_current() then
                drop_stale("fallback", "left_before_fallback")
                return
            end
            local o = opts
            if quick then
                o = {
                    path = path, first = start_index, last = start_index,
                    budget = math.min(budget or 12, 12),
                    pages_limit = ((pages_limit or 0) > 0) and pages_limit or 6,
                }
            end
            local images, chs, err = packComicRange(self, book, chapters, o)
            if not images or images == 0 then
                local body, hint = readable_error_parts(tostring(err or ""))
                Plog.dlogw("comic_open", "fail index=%d err=%s", start_index, tostring(err))
                if not still_current() then
                    drop_stale("fallback_error", "left_during_fallback")
                    return
                end
                if body == _("没有下载到任何图片") or body == "" then
                    body = _("当前话没有下载到图片")
                end
                guard(function() ComicPlate.close("pack_failed") end)
                SHARED.services.feedback.showInfo(self, { title = _("漫画加载失败"), msg = body, note = hint })
                return
            end
            if not still_current() then
                drop_stale("fallback_open", "left_after_fallback")
                return
            end
            Plog.dlog("comic_open", "%s index=%d images=%d chapters=%d bytes=%d",
                quick and "emergency_open" or "downloaded",
                start_index, images, chs, tonumber(lfs.attributes(path, "size")) or 0)
            openIt()
        end
        local function quickPackOpts()
            return {
                path = path, first = start_index, last = start_index,
                budget = math.min(budget or 12, 12),
                pages_limit = ((pages_limit or 0) > 0) and pages_limit or 6,
            }
        end
        local function startAsyncPack(pack_opts, fallback_quick)
            if not still_current() then
                drop_stale("async_start", "left_before_pack")
                return
            end
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
                packComicRange(self, book, chapters, pack_opts)
            end, false)
            if not (ok_fork and type(pid) == "number") then
                Plog.dlogw("comic_open", "async fork_failed index=%d", start_index)
                fallbackSync(fallback_quick)
                return
            end
            Plog.dlog("comic_open", "async fork pid=%s index=%d quick=%s",
                tostring(pid), start_index, tostring(fallback_quick and true or false))
            waitToast()
            local started = os.time()
            SHARED._comic_open_fork = { path = path, pid = pid, started = started }
            Poll.every(0.4, function()
                if not still_current() then
                    drop_stale("poll_pack", "left_while_packing")
                    return false
                end
                if ComicCache.packOk(path) then
                    Plog.dlog("comic_open", "async done index=%d bytes=%d wait=%ds quick=%s",
                        start_index, tonumber(lfs.attributes(path, "size")) or 0,
                        os.time() - started, tostring(fallback_quick and true or false))
                    if SHARED._comic_open_fork and SHARED._comic_open_fork.pid == pid then
                        SHARED._comic_open_fork = nil
                    end
                    openIt()
                    return false
                end
                local alive = not ffiutil.isSubProcessDone(pid, false)
                if (not alive) or (os.time() - started > 90) then
                    Plog.dlogw("comic_open", "async failed index=%d alive=%s wait=%ds",
                        start_index, tostring(alive), os.time() - started)
                    if SHARED._comic_open_fork and SHARED._comic_open_fork.pid == pid then
                        SHARED._comic_open_fork = nil
                    end
                    if alive then
                        guard(function() ffiutil.terminateSubProcess(pid, false) end)
                        guard(function() LocalUtil.reapSubProcessAsync(pid, 1) end)
                        Plog.dlogw("comic_open", "fallback_kill pid=%s index=%d", tostring(pid), start_index)
                    end
                    local part = path .. ".part"
                    if lfs.attributes(part, "mode") == "file" then
                        local stale = part .. ".stale"
                        guard(os.remove, stale)
                        if guard(os.rename, part, stale) then
                            Plog.dlogw("comic_open", "part_isolated path=%s", stale)
                        end
                    end
                    fallbackSync(true)
                    return false
                end
                return true
            end)
        end
        local pref_key = tostring(book.bookUrl or book.name or "")
        local cjob = SHARED._comic_job
        if cjob and not cjob.cancelled and cjob.key == pref_key then
            Plog.dlog("comic_open", "wait_prefetch index=%d pid=%s",
                start_index, tostring(cjob.pid))
            api.prefetchChapters(self, book, chapters, start_index, 1)
            local ahead = math.max(0, tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "2")) or 2)
            trim_queue(SHARED, cjob, ahead, start_index, { { start_index, start_index } })
            local visual = SHARED.comic_visual
            local downloading_target = (cjob.pid ~= nil and visual ~= nil
                and visual.key == pref_key) and tonumber(visual.index) or nil
            if downloading_target ~= nil and downloading_target ~= start_index then
                Plog.dlogw("comic_open", "prefetch_skip_wait index=%d busy=%d wait=0s",
                    start_index, downloading_target)
                SHARED.cancelComicPrefetch("open_priority")
                startAsyncPack(quickPackOpts(), true)
                waitToast()
                return
            end
            local started = os.time()
            local wait_cap = math.min(8, math.max(4, tonumber(budget) or 8))
            Poll.every(0.4, function()
                if not still_current() then
                    drop_stale("poll_prefetch", "left_while_waiting")
                    return false
                end
                if ComicCache.packOk(path) then
                    Plog.dlog("comic_open", "prefetch_done index=%d wait=%ds",
                        start_index, os.time() - started)
                    openIt()
                    return false
                end
                local job_alive = (SHARED._comic_job == cjob) and not cjob.cancelled
                local waited = os.time() - started
                if (not job_alive) or waited > wait_cap then
                    Plog.dlogw("comic_open", "prefetch_cut index=%d wait=%ds alive=%s cap=%ds",
                        start_index, waited, tostring(job_alive), wait_cap)
                    SHARED.cancelComicPrefetch("open_priority")
                    startAsyncPack(quickPackOpts(), true)
                    return false
                end
                return true
            end)
            waitToast()
            return
        end
        do
            local inflight = SHARED._comic_open_fork
            if inflight and inflight.path == path and inflight.pid then
                local alive = true
                guard(function() alive = not ffiutil.isSubProcessDone(inflight.pid, false) end)
                if alive then
                    local join_started = inflight.started or os.time()
                    Plog.dlog("comic_open", "join_inflight index=%d pid=%s",
                        start_index, tostring(inflight.pid))
                    Poll.every(0.4, function()
                        if not still_current() then
                            drop_stale("poll_join", "left_while_joining")
                            return false
                        end
                        if ComicCache.packOk(path) then
                            Plog.dlog("comic_open", "join_done index=%d wait=%ds",
                                start_index, os.time() - join_started)
                            openIt()
                            return false
                        end
                        local still = true
                        guard(function() still = not ffiutil.isSubProcessDone(inflight.pid, false) end)
                        if (not still) or (os.time() - join_started > 90) then
                            Plog.dlogw("comic_open", "join_failed index=%d wait=%ds",
                                start_index, os.time() - join_started)
                            fallbackSync(true)
                            return false
                        end
                        return true
                    end)
                    waitToast()
                    return
                end
            end
        end
        startAsyncPack(opts, false)
    end
end
return M
