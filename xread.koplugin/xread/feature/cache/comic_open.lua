local Plog = require("xread.core.plog")
local Timer = require("xread.core.timer")
local Idle = require("xread.core.idle")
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
local Pack = require("xread.feature.cache.pack")
local guard = require("xread.feature.cache.guard")
local comicPathOf, markComicBook, packComicRange = Pack.comicPathOf, Pack.markComicBook, Pack.packRange
local TRIM_GAP, TRIM_SLOW, TRIM_COOL = 1.5, 0.6, 30
local OPEN_FEEDBACK_DELAY = 2
local trim_gate = { key = nil, at = 0, around = nil, pending = false, cool_until = 0 }
local function now_s()
    local ok, sec, usec = guard(function() return ffiutil.gettime() end)
    if ok and sec then return (tonumber(sec) or 0) + (tonumber(usec) or 0) / 1000000 end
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
local Prefetch = require("xread.feature.cache.comic_open_prefetch").setup{ Plog = Plog, Timer = Timer, Poll = Poll,
    lfs = lfs, ffiutil = ffiutil, LocalUtil = LocalUtil, ComicCache = ComicCache, Pack = Pack, guard = guard, comicPathOf = comicPathOf }
local function reading_window(reading, ahead)
    return ComicCache.readingWindow(reading, ahead)
end
local function extend_global_protect(protect, path_of, ahead, read_idx, fallback_idx)
    local function idx_of(v) if type(v) == "table" then return tonumber(v.index) end; return tonumber(v) end
    local seen = {}
    for _i, p in ipairs(protect) do seen[p] = true end
    local stems = {}
    for stem in pairs(read_idx) do stems[#stems + 1] = stem end
    for stem in pairs(fallback_idx) do if not idx_of(read_idx[stem]) then stems[#stems + 1] = stem end end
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
    P.ComicCache.cleanParts(P.BOOK_DIR, stem, P.SHARED)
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
    local current = book_protect(P, { book = C.book, around = C.around,
        reading = tonumber(P.SHARED.session:get("index")), ahead = C.ahead })
    local protect = { keep = current }
    for _i, p in ipairs(current) do protect[#protect + 1] = p end
    extend_global_protect(protect,
        function(s, idx) return P.BOOK_DIR .. "/" .. s .. "_" .. idx .. ".cbz" end,
        C.ahead, P.ReadIndex.indices(P.BOOK_DIR), P.ComicCache.recentIndexByStem(P.BOOK_DIR))
    local d2, f2, o2 = P.ComicCache.trimGlobal(P.BOOK_DIR, C.quota_mb, protect)
    if (o2 or 0) > 0 then Plog.dlog("comic_trim", "global over=%d quota_mb=%d", o2, C.quota_mb or 0) end
    return d2 or 0, f2 or 0, o2 or 0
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
local function trim_opts(self, SHARED)
    return {
        spill_keep = tonumber(SHARED.services.settings_log.getSetting(self, "comic_keep_issues", 3)) or 3,
        quota_mb = tonumber(SHARED.services.settings_log.getSetting(self, "comic_cache_mb", 128)) or 128,
        ahead = math.max(0, tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "1")) or 1),
    }
end
local function trim_comic_cache(P, C)
    local book, around, force = C.book, C.around, C.force == true
    local reading = C.reading_fixed and tonumber(C.reading) or tonumber(P.SHARED.session:get("index"))
    local stem = P.stem_of(book)
    if reading then guard(function() P.ReadIndex.set(P.BOOK_DIR, stem, reading) end) end
    local now, gate = now_s(), P.gate
    local verdict = P.ComicCache.trimGate(gate, stem, now, force, TRIM_GAP)
    if verdict == "defer" then
        gate.around = around
        if not gate.pending then
            gate.pending = true
            local reading_at = reading
            local scope = Timer.app_scope() or Timer.book_scope()
            local timer_key = Timer.fire("cache.comic", TRIM_GAP, function()
                local a = gate.around
                gate.pending, gate.key = false, nil
                local cur_book = P.SHARED.session:get("book")
                if cur_book and P.stem_of(cur_book) ~= stem then return end
                guard(function() trim_comic_cache(P, { book = book, around = a,
                    reading = reading_at, reading_fixed = true, spill_keep = C.spill_keep,
                    quota_mb = C.quota_mb, ahead = C.ahead }) end)
            end, scope)
            if not timer_key then gate.pending = false end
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
local trim_queue = Prefetch.trimQueue
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    api = SHARED.services.comic_open or api; SHARED.services.comic_open = api
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local readable_error_parts = env.readable_error_parts
    Prefetch.install(XRead, SHARED, api)
    function api.trimCache(self, book, around, force)
        if type(book) ~= "table" then return 0, 0 end
        local P = { ComicCache = ComicCache, ReadIndex = ComicReadIndex,
            stem_of = bookCacheStem, path_of = comicPathOf, BOOK_DIR = BOOK_DIR,
            SHARED = SHARED, gate = trim_gate }
        local C = trim_opts(self, SHARED)
        C.book, C.around, C.force = book, around, force
        local del, freed = trim_comic_cache(P, C)
        if (del or 0) > 0 then
            Plog.dlog("comic_trim", "book=%s around=%s del=%d freed=%d",
                tostring(book.name), tostring(around), del, freed)
        end
        return del, freed
    end
    function api.scheduleTrim(self, book, around, force)
        if type(book) ~= "table" then return end
        -- 按书隔离空闲裁剪 key：不同书的压缩包裁剪任务不能互相覆盖。
        local trim_key = tostring(book.bookUrl or book.name or "")
        Idle.schedule("cache.comic.trim#" .. trim_key, function() guard(function() api.trimCache(self, book, around, force) end) end, { quiet = 1, max_wait = 6 })
    end
    function api.clearAllCache()
        return ComicCache.clearAll(Paths.bookDir())
    end
    function api.extendIfNeeded(self, book, chapters, index, attempt)
        attempt = tonumber(attempt) or 0
        if attempt > 5 then return end
        if type(book) ~= "table" or type(chapters) ~= "table" then return end
        local path = comicPathOf(book, index)
        if not ComicCache.packOk(path) then return end
        local ch = chapters[index]
        if not ComicCache.identityOk(path, tostring(book.bookUrl or book.name or ""),
            ch and (ch.url or ch.chapterUrl) or "", index) then return end
        if type(ComicCache.packHasData) == "function" and not ComicCache.packHasData(path) then return end
        if ComicCache.hasDone(path) then return end
        local cur = tonumber(SHARED.session:get("index")) or tonumber(SHARED.session:get("doc_first")) or 0
        if cur == tonumber(index) then
            Timer.fire("cache.comic", 30, function()
                api.extendIfNeeded(self, book, chapters, index, attempt + 1)
            end, Timer.book_scope())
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
        local retry_key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(start_index); local rs = self._comic_retry; local retry_count = (type(rs) == "table" and rs.key == retry_key and (os.time() - (tonumber(rs.at) or 0) <= 5)) and (tonumber(rs.n) or 0) or 0
        local _ch = chapters[start_index]
        local _ct = _ch and (_ch.title or _ch.name)
        local _ch_label = tostring((_ct ~= nil and _ct ~= "") and _ct or start_index)
        local _plate_book_key = tostring(book.bookUrl or book.name or "")
        local _plate_prev = tonumber(SHARED.session:get("index"))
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
        local batch = tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "1")) or 1
        if batch < 0 then batch = 0 end
        local budget = tonumber(SHARED.services.settings_log.getSetting(self, "comic_open_budget", "30")) or 30
        local pages_limit = tonumber(SHARED.services.settings_log.getSetting(self, "comic_pages_limit", "20")) or 20
        local path = comicPathOf(book, start_index)
        local total = #chapters
        Plog.dlog("comic_open", "begin index=%d label=%s total=%d batch=%d budget=%ds limit=%d local=%s",
            start_index, _ch_label, total, batch, budget, pages_limit,
            tostring(lfs.attributes(path, "mode") == "file"))
        local LC = SHARED.services and SHARED.services.lifecycle
        local scope = LC and LC.acquire("book", "book")
        local open_ctx = { gen = tonumber(self._open_generation) or 0, path = tostring(path or ""),
            key = tostring(book.bookUrl or book.name or ""), index = start_index, scope = scope }
        self._comic_open_ctx = open_ctx
        self._comic_async_retry = nil
        local function still_current()
            return self._comic_open_ctx == open_ctx and (tonumber(self._open_generation) or 0) == open_ctx.gen
                and (not scope or LC.alive(scope))
        end
        local function waitToast()
            if not still_current() then return end
            Timer.after(Timer.key_for(self, "comic_open.wait_toast"), OPEN_FEEDBACK_DELAY, function()
                if not still_current() then return end
                if ComicPlate.is_active() then Plog.dlog("comic_open", "toast_skip plate=1 index=%d", start_index) return end
                guard(function() MessageBox.toast(T(_("正在取 %1…"), _ch_label), 2.5) end)
            end, open_ctx.scope)
        end
        local function cancelSlowFeedbacks(self)
            guard(function() Timer.cancel(Timer.key_for(self, "comic_open.slow_plate")); Timer.cancel(Timer.key_for(self, "comic_open.wait_toast")) end)
        end
        local function drop_stale(where, why)
            local tag = self._comic_open_ctx == open_ctx and "stale_drop" or "stale_ignore"
            Plog.dlog("comic_open", tag .. " where=%s index=%d reason=%s", tostring(where), start_index, tostring(why or "left"))
            if self._comic_open_ctx ~= open_ctx then return end
            cancelSlowFeedbacks(self); guard(function() ComicPlate.close("stale") end); self._comic_open_ctx = nil
        end
        local function finish_attempt(abort)
            if self._comic_open_ctx ~= open_ctx then return end
            cancelSlowFeedbacks(self)
            self._comic_open_ctx = nil
            local book_key = tostring(book.bookUrl or book.name or ""); local ob = SHARED.services.open_book
            local key = book_key .. "#" .. tostring(start_index)
            local rs2 = self._comic_retry; if type(rs2) == "table" and rs2.key == key then self._comic_retry = nil end
            local done = ob and ((abort and type(ob._abortOpenAttempt) == "function") and ob._abortOpenAttempt or ob._finishOpenAttempt)
            if type(done) == "function" and (self._open_chapter_inflight == key
                or (self._opening_book and tostring(self._opening_book_key or "") == book_key)) then done(self) end
        end
        local function identityGood(path)
            local ok_id, id_why = ComicCache.identityOk(path, tostring(book.bookUrl or book.name or ""),
                _ch and (_ch.url or _ch.chapterUrl) or "", start_index)
            if not ok_id then return false, id_why end
            if type(ComicCache.packHasData) == "function" and not ComicCache.packHasData(path) then
                return false, "empty_images"
            end
            if type(ComicCache.hasDone) == "function" and ComicCache.hasDone(path) then return true, "done" end
            local okm, man = guard(function() return ComicCache.readMan(path) end)
            if okm and type(man) == "table" and tonumber(man.complete) == 1 then return true, "complete" end
            if okm and type(man) == "table" and tonumber(man.partial_ok) == 1 then return true, "partial" end
            return false, okm and "incomplete" or "no_man"
        end
        local function openIt()
            if not still_current() then
                drop_stale("open", "left_before_open")
                return
            end
            cancelSlowFeedbacks(self)
            if not identityGood(path) then                Plog.dlogw("comic_open", "identity_bad_before_open index=%d retry=%d", start_index, retry_count)
                guard(os.remove, path); ComicCache.clearDone(path); ComicCache.clearMan(path)
                guard(function() ComicPlate.close("identity_bad") end)
                local retry = retry_count < 1; if not retry then finish_attempt(true) end
                guard(function() MessageBox.toast(T(retry and _("这一话的文件不完整，已重新排队下载") or _("这一话的文件不完整，请重新打开本话")), 2.5) end)
                if retry then self._comic_retry = { key = retry_key, n = retry_count + 1, at = os.time() }; Timer.next_tick(function()
                    api.downloadAndOpen(self, book, chapters, start_index, after_open)
                end, open_ctx.scope) end
                return
            end
            local layout = buildLayout(path, start_index)
            if not layout then Plog.dlogw("comic_open", "layout_failed path=%s", tostring(path)) end
            do
                local pland = self._comic_prime_land; self._comic_prime_land = nil
                if pland and SHARED.hooks:has("primeComicSidecar") then guard(function() SHARED.hooks:call("primeComicSidecar", path, start_index, pland) end) end
            end
if not ComicCache.packOk(path) then
                Plog.dlogw("comic_open", "bad_pack index=%d retry=%d", start_index, retry_count)
                guard(os.remove, path); ComicCache.clearDone(path); ComicCache.clearMan(path)
                guard(function() ComicPlate.close("pack_failed") end)
                local retry = retry_count < 1; if not retry then finish_attempt(true) end
                guard(function() MessageBox.toast(T(retry and _("这一话的文件不完整，已重新排队下载") or _("这一话的文件不完整，请重新打开本话")), 2.5) end)
                if retry then self._comic_retry = { key = retry_key, n = retry_count + 1, at = os.time() }; Timer.next_tick(function()
                    api.downloadAndOpen(self, book, chapters, start_index, after_open)
                end, open_ctx.scope) end
                return
            end
            SHARED.session:set("book", book); SHARED.session:set("chapters", chapters); SHARED.session:set("index", start_index)
            SHARED.session:set("is_comic", true)
            SHARED.session:set("comic_layout", layout)
            markComicBook(book)
            guard(function() ComicReadIndex.set(Paths.bookDir(), bookCacheStem(book), start_index) end)
            local first_ch, last_ch = start_index, start_index
            if layout then
                first_ch, last_ch = ComicLayout.chapterRange(layout)
SHARED.session:set("doc_first", first_ch); SHARED.session:set("doc_last", last_ch)
            else
SHARED.session:set("doc_first", start_index); SHARED.session:set("doc_last", start_index)
            end
SHARED.session:set("txt_path", path); SHARED.session:set("txt_size", fileSize(path))
            SHARED.session:set("file_last", last_ch)
            Plog.dlog("comic_open", "layout=%s bytes=%d doc=%d..%d", ComicLayout.describe(layout), tonumber(SHARED.session:get("txt_size")) or 0, first_ch, last_ch)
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
            end, open_ctx.scope)
            api.prefetchChapters(self, book, chapters, last_ch + 1, batch)
            local prev_to = math.min(1, start_index - 1)
            if prev_to >= 1 then api.prefetchChapters(self, book, chapters, math.max(1, start_index - prev_to), prev_to) end
            do
                local ranges = { { last_ch + 1, math.min(last_ch + batch, #chapters) } }
                if prev_to >= 1 then
                    ranges[#ranges + 1] = { math.max(1, start_index - prev_to), start_index - 1 }
                end
                trim_queue(SHARED, SHARED.tasks:get("_comic_job"), math.max(0, batch), start_index, ranges)
            end
            api.extendIfNeeded(self, book, chapters, start_index, 0)
            SHARED.services.open_html.open(self, path, after_open)
            finish_attempt()
            if type(Footer.scheduleComicFooterPaint) == "function" then guard(function() Footer.scheduleComicFooterPaint(self, "comic_open") end) end
        end
        if ComicCache.packOk(path) and identityGood(path) then
            Plog.dlog("comic_open", "hit=local skip_download id=ok")
            openIt()
            return
        end
        if ComicCache.packOk(path) then
            Plog.dlogw("comic_open", "identity_mismatch index=%d", start_index)
            guard(os.remove, path)
            ComicCache.clearDone(path)
            ComicCache.clearMan(path)
        end
        local _doc = tostring(SHARED.session:get("txt_path") or "")
        local _doc_stem = _doc:match("([^/\\]+)_%d+%.cbz$")
        local _stem = tostring(bookCacheStem(book) or "")
        local _plate_wanted = (_doc == "")
            or (_doc_stem ~= nil and _doc_stem == _stem and _doc ~= path)
        Plog.dlog("comic_plate", "gate wanted=%s prev=%s doc=%s path=%s",
            tostring(_plate_wanted), tostring(_plate_prev),
            tostring(_doc:match("[^/\\]+$")), tostring(path:match("[^/\\]+$")))
        if _plate_wanted then
            Timer.after(Timer.key_for(self, "comic_open.slow_plate"), OPEN_FEEDBACK_DELAY, function()
                if not still_current() then return end
                local _pch = chapters[start_index]
                local _ptitle = tostring((_pch and (_pch.title or _pch.name)) or start_index)
                guard(function() ComicPlate.show{
                    key = _plate_book_key .. "#" .. tostring(start_index), title = T(_("正在加载 %1"), _ptitle),
                    sub = tostring(book.name or ""), on_tap = function() SHARED.services.toolbar_ui._plateTapOpenMenu(self) end,
                } end)
                Plog.dlog("comic_plate", "show index=%d from=%s", start_index, tostring(_plate_prev))
            end, open_ctx.scope)
        end
        if lfs.attributes(path, "mode") == "file" then
            guard(os.remove, path)
            ComicCache.clearDone(path); ComicCache.clearMan(path)
            Plog.dlogw("comic_open", "drop_broken_pack path=%s", tostring(path))
        end
        local opts = { path = path, first = start_index, last = start_index,
            budget = budget, pages_limit = pages_limit }
        local function failPackAsync(msg)
            if not still_current() then
                drop_stale("fallback_error", "left_during_fallback")
                return
            end
            guard(function() ComicPlate.close("pack_failed") end)
            finish_attempt(true)
            SHARED.services.feedback.showInfo(self, { title = _("漫画加载失败"), msg = msg, note = _("稍后可重新打开本话重试") })
        end
        local startAsyncPack, quickPackOpts
        local function fallbackSync(quick)
            if not still_current() then
                drop_stale("fallback", "left_before_fallback")
                return
            end
            if self._comic_async_retry then
                Plog.dlogw("comic_open", "fallback_give_up index=%d quick=%s", start_index, tostring(quick))
                failPackAsync(_("漫画后台任务超时或不可用，请稍后重试"))
                return
            end
            self._comic_async_retry = true
            Plog.dlog("comic_open", "fallback_async_retry index=%d quick=%s", start_index, tostring(quick))
            local qo = quickPackOpts()
            Timer.next_tick(function()
                if not still_current() then
                    drop_stale("fallback_async", "left_before_retry")
                    return
                end
                startAsyncPack(qo, true)
            end, open_ctx.scope)
        end
        quickPackOpts = function()
            return {
                path = path, first = start_index, last = start_index,
                budget = math.min(budget or 12, 12),
                pages_limit = ((pages_limit or 0) > 0) and pages_limit or 6,
            }
        end
        startAsyncPack = function(pack_opts, fallback_quick)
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
            local track = SHARED.services.subproc.track(pid, nil, open_ctx.scope)
            local function detach_track()
                if track then local LC = SHARED.services.lifecycle; if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(track) end; track.done = true; track = nil end
                local f = SHARED.tasks:get("_comic_open_fork"); if f and f.pid == pid then f.track = nil end
            end
            Plog.dlog("comic_open", "async fork pid=%s index=%d quick=%s", tostring(pid), start_index, tostring(fallback_quick and true or false))
            waitToast()
            local started = os.time()
            SHARED.tasks:set("comic_prefetch", "_comic_open_fork", { path = path, pid = pid, started = started, track = track })
            Poll.every(0.4, function()
                if not still_current() then
                    local cur = self._comic_open_ctx
                    local inf = SHARED.tasks:get("_comic_open_fork")
                    local joining = cur and cur.path == path and cur.index == start_index and inf and inf.pid == pid
                    if not joining then
                        guard(function() if not ffiutil.isSubProcessDone(pid, false) then ffiutil.terminateSubProcess(pid, false) end; LocalUtil.reapSubProcessAsync(pid, 1) end)
                        detach_track()
                        if inf and inf.pid == pid then SHARED.tasks:set("comic_prefetch", "_comic_open_fork", nil) end
                    end
                    drop_stale("poll_pack", "left_while_packing")
                    return false
                end
                if ComicCache.packOk(path) and identityGood(path) then
                    guard(function() LocalUtil.reapSubProcessAsync(pid, 1) end); detach_track()
                    Plog.dlog("comic_open", "async done index=%d bytes=%d wait=%ds quick=%s", start_index, tonumber(lfs.attributes(path, "size")) or 0, os.time() - started, tostring(fallback_quick and true or false))
                    if SHARED.tasks:get("_comic_open_fork") and SHARED.tasks:get("_comic_open_fork").pid == pid then
                        SHARED.tasks:set("comic_prefetch", "_comic_open_fork", nil)
                    end
                    openIt()
                    return false
                end
                local alive = not ffiutil.isSubProcessDone(pid, false)
                if ComicCache.packOk(path) and not alive then
                    guard(os.remove, path); ComicCache.clearDone(path); ComicCache.clearMan(path)
                end
                if (not alive) or (os.time() - started > 90) then
                    if not alive then guard(function() LocalUtil.reapSubProcessAsync(pid, 1) end) end; detach_track()
                    local pk = ComicCache.packOk(path)
                    local iok, why = identityGood(path)
                    Plog.dlogw("comic_open", "async failed index=%d alive=%s wait=%ds pack_ok=%s id_ok=%s id_why=%s size=%s", start_index, tostring(alive), os.time() - started, tostring(pk), tostring(iok), tostring(why), tostring(lfs.attributes(path, "size")))
                    if SHARED.tasks:get("_comic_open_fork") and SHARED.tasks:get("_comic_open_fork").pid == pid then
                        SHARED.tasks:set("comic_prefetch", "_comic_open_fork", nil)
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
                        local okr, moved = guard(function() return os.rename(part, stale) end)
                        if okr and moved then Plog.dlogw("comic_open", "part_isolated path=%s", stale) end
                    end
                    fallbackSync(true)
                    return false
                end
                return true
            end, 0.4, open_ctx.scope)
        end
        local pref_key = tostring(book.bookUrl or book.name or "")
        local cjob = SHARED.tasks:get("_comic_job")
        if cjob and not cjob.cancelled and cjob.key == pref_key
            and cjob.sig == ComicCache.chapterFingerprint(chapters) then
            Plog.dlog("comic_open", "wait_prefetch index=%d pid=%s",
                start_index, tostring(cjob.pid))
            api.prefetchChapters(self, book, chapters, start_index, 1)
            local ahead = math.max(0, tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "1")) or 1)
            trim_queue(SHARED, cjob, ahead, start_index, { { start_index, start_index } })
            local visual = SHARED.session:get("comic_visual")
            local downloading_target = (cjob.pid ~= nil and visual ~= nil
                and visual.key == pref_key) and tonumber(visual.index) or nil
            if downloading_target ~= nil and downloading_target ~= start_index then
                Plog.dlogw("comic_open", "prefetch_skip_wait index=%d busy=%d wait=0s",
                    start_index, downloading_target)
                SHARED.hooks:call("cancelComicPrefetch", "open_priority")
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
                local job_alive = (SHARED.tasks:get("_comic_job") == cjob) and not cjob.cancelled
                local waited = os.time() - started
                if ComicCache.packOk(path) and identityGood(path) then
                    Plog.dlog("comic_open", "prefetch_done index=%d wait=%ds", start_index, os.time() - started)
                    openIt()
                    return false
                end
                if ComicCache.packOk(path) and not job_alive then
                    guard(os.remove, path); ComicCache.clearDone(path); ComicCache.clearMan(path)
                end
                if (not job_alive) or waited > wait_cap then
                    Plog.dlogw("comic_open", "prefetch_cut index=%d wait=%ds alive=%s cap=%ds", start_index, waited, tostring(job_alive), wait_cap)
                    SHARED.hooks:call("cancelComicPrefetch", "open_priority")
                    startAsyncPack(quickPackOpts(), true)
                    return false
                end
                return true
            end, 0.4, open_ctx.scope)
            waitToast()
            return
        end
        do
            local inflight = SHARED.tasks:get("_comic_open_fork")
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
                        local still = true
                        guard(function() still = not ffiutil.isSubProcessDone(inflight.pid, false) end)
                        if ComicCache.packOk(path) and identityGood(path) then
                            Plog.dlog("comic_open", "join_done index=%d wait=%ds", start_index, os.time() - join_started)
                            local ft = inflight.track; if ft then local LC = SHARED.services.lifecycle; if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(ft) end; ft.done = true; inflight.track = nil end
                            guard(function() LocalUtil.reapSubProcessAsync(inflight.pid, 1) end)
                            if SHARED.tasks:get("_comic_open_fork") and SHARED.tasks:get("_comic_open_fork").pid == inflight.pid then SHARED.tasks:set("comic_prefetch", "_comic_open_fork", nil) end
                            openIt()
                            return false
                        end
                        if ComicCache.packOk(path) and not still then
                            guard(os.remove, path); ComicCache.clearDone(path); ComicCache.clearMan(path)
                        end
                        if (not still) or (os.time() - join_started > 90) then
                            if still then guard(function() ffiutil.terminateSubProcess(inflight.pid, false) end) end; guard(function() LocalUtil.reapSubProcessAsync(inflight.pid, 1) end)
                            local ft = inflight.track; if ft then local LC = SHARED.services.lifecycle; if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(ft) end; ft.done = true; inflight.track = nil end
                            if SHARED.tasks:get("_comic_open_fork") and SHARED.tasks:get("_comic_open_fork").pid == inflight.pid then SHARED.tasks:set("comic_prefetch", "_comic_open_fork", nil) end
                            local part = path .. ".part"; if lfs.attributes(part, "mode") == "file" then local stale = part .. ".stale"; guard(os.remove, stale); local okr, moved = guard(function() return os.rename(part, stale) end); if okr and moved then Plog.dlogw("comic_open", "part_isolated path=%s", stale) end end
                            Plog.dlogw("comic_open", "join_failed index=%d wait=%ds alive=%s", start_index, os.time() - join_started, tostring(still)); startAsyncPack(quickPackOpts(), true); return false
                        end
                        return true
                    end, 0.4, open_ctx.scope)
                    waitToast()
                    return
                end
            end
        end
        startAsyncPack(opts, false)
    end
end
return M
