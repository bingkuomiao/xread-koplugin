local M = {}; function M.setup(deps)
    local Plog, Timer, Poll = deps.Plog, deps.Timer, deps.Poll
    local lfs, ffiutil, LocalUtil = deps.lfs, deps.ffiutil, deps.LocalUtil
    local ComicCache, Pack, guard = deps.ComicCache, deps.Pack, deps.guard
    local comicPathOf = deps.comicPathOf
    local methods = {}
    local api, SHARED, XRead
local function order_by_near(order, anchor)
    table.sort(order, function(a, b)
        local da, db = math.abs(a - anchor), math.abs(b - anchor)
        if da ~= db then return da < db end
        return a < b
    end)
    return order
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
local function detachTrackEntry(job)
    if not job or not job._track_entry then return end
    local LC = SHARED and SHARED.services and SHARED.services.lifecycle
    if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(job._track_entry) end
    job._track_entry.done = true
    job._track_entry = nil
end
local function stopPartWorker(pid, part, block)
    local function clean()
        if part then
            guard(os.remove, part)
            guard(os.remove, part .. ".txt")
            guard(os.remove, part .. ".txt.tmp")
        end
    end
    if not pid then clean(); return end
    guard(ffiutil.terminateSubProcess, pid)
    if block then guard(ffiutil.isSubProcessDone, pid, true); clean(); return end
    local tries = 0
    local function reap()
        tries = tries + 1
        local ok, done = guard(ffiutil.isSubProcessDone, pid, false)
        if ok and done then clean(); return end
        if tries > 10 then
            guard(ffiutil.terminateSubProcess, pid)
            guard(ffiutil.isSubProcessDone, pid, true)
            clean()
            return
        end
        Timer.fire("cache.comic", 0.4, reap, Timer.app_scope())
    end
    reap()
end
local function trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)
    local keep, dropped = prune_comic_order(job, anchor, ahead, ranges)
    if dropped <= 0 then return 0 end
    local cur = SHARED.session:get("comic_visual")
    if job.pid and cur and cur.key == job.key and not keep[tonumber(cur.index)] then
        detachTrackEntry(job)
        stopPartWorker(job.pid, job.part)
        job.pid, job.part = nil, nil
        SHARED.session:set("comic_visual", nil)
    end
    Plog.dlog("comic_prefetch", "trim anchor=%d dropped=%d queued=%d",
        anchor, dropped, #job.order)
    return dropped
end
function methods.trimQueue(SHARED, job, ahead, anchor, ranges)
    if not job or job.cancelled then return end
    trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)
end
function methods.install(XReadArg, SHAREDArg, apiArg)
    XRead, SHARED, api = XReadArg, SHAREDArg, apiArg
local function packGood(path, book_key, ch, target)
    return ComicCache.packOk(path)
        and ComicCache.identityOk(path, book_key, ch and (ch.url or ch.chapterUrl) or "", target)
        and (type(ComicCache.packHasData) ~= "function" or ComicCache.packHasData(path))
        and ComicCache.hasDone(path)
end
local function detachComicCleanup(job)
    if not job then return end
    if job._poll_stop then
        local s = job._poll_stop
        job._poll_stop = nil
        s()
    end
    detachTrackEntry(job)
    if job._life_cleanup then
        local LC = SHARED and SHARED.services and SHARED.services.lifecycle
        if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(job._life_cleanup) end
        job._life_cleanup.done = true
        job._life_cleanup = nil
    end
end
local function cancelComicPrefetch(reason)
    local job = SHARED.tasks:get("_comic_job")
    if not job then return end
    SHARED.tasks:set("comic_prefetch", "_comic_job", nil)
    job.cancelled = true
    detachComicCleanup(job)
    stopPartWorker(job.pid, job.part, reason == "lifecycle_close")
    Plog.dlog("comic_prefetch", "cancel reason=%s", tostring(reason))
end
SHARED.hooks:register("cancelComicPrefetch", "comic_open_prefetch", cancelComicPrefetch)
function api.prefetchChapters(self, book, chapters, from_index, count)
    count = tonumber(count) or 1
    if count < 1 or type(chapters) ~= "table" then return end
    from_index = tonumber(from_index) or 1
    local last = math.min(from_index + count - 1, #chapters)
    if from_index > last then return end
    local book_key = tostring(book.bookUrl or book.name or "")
    local fingerprint = ComicCache.chapterFingerprint(chapters)
    local key = book_key
    local job = SHARED.tasks:get("_comic_job")
    if job and (job.cancelled or job.key ~= key or job.sig ~= fingerprint) then
        cancelComicPrefetch("replace")
        job = nil
    end
    if not job then
        job = { key = key, sig = fingerprint, book = book, chapters = chapters, queue = {}, order = {},
            cancelled = false, pid = nil, part = nil, worker_alive = false }
        local LC = SHARED.services and SHARED.services.lifecycle
        if LC then
            local scope = LC.current("book") or LC.acquire("book", "book")
            job.scope = scope
            job._life_cleanup = LC.add_cleanup(scope, function()
                if SHARED.tasks:get("_comic_job") == job then cancelComicPrefetch("lifecycle_close") end
            end)
        end
        SHARED.tasks:set("comic_prefetch", "_comic_job", job)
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
        job.pid = nil
        detachComicCleanup(job)
        if SHARED.tasks:get("_comic_job") == job then
            local cur = SHARED.session:get("comic_visual")
            if cur and tostring(cur.key) == tostring(job.key) then SHARED.session:set("comic_visual", nil) end
            SHARED.tasks:set("comic_prefetch", "_comic_job", nil)
        end
        Plog.dlog("comic_prefetch", "done")
    end
    local function nextTarget()
        while #job.order > 0 do
            local i = table.remove(job.order, 1)
            job.queue[i] = nil
            local p = comicPathOf(book, i)
            local ch = chapters[i]
            if packGood(p, key, ch, i) and ComicCache.identityOk(p, key, ch and (ch.url or ch.chapterUrl) or "", i) then
                Plog.dlogd("comic_prefetch", "skip i=%d reason=cached", i)
            else
                return i, p
            end
        end
        return nil
    end
    local pump
    pump = function()
        if job.cancelled or SHARED.tasks:get("_comic_job") ~= job then finish() return end
        if SHARED.session:get("book") and tostring(SHARED.session:get("book").bookUrl or SHARED.session:get("book").name or "") ~= key then
            Plog.dlogd("comic_prefetch", "stop reason=book_changed")
            cancelComicPrefetch("book_changed")
            return
        end
        local target, path = nextTarget()
        if target then
            SHARED.session:set("comic_visual", { key = key, index = target })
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
            if not ok_html or type(html) ~= "string" or html == "" then
                Plog.dlogw("comic_prefetch", "chapter_fail i=%d ok=%s err=%s",
                    target, tostring(ok_html), tostring(html))
                return
            end
            local urls = self.client:extractImageUrls(html)
            if #urls == 0 then
                Plog.dlogw("comic_prefetch", "chapter_fail i=%d urls=0", target)
                return
            end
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
            local part_txt = path .. ".part.txt"
            local f = io.open(part_txt .. ".tmp", "w")
            if f then
                local okw = f:write(string.format("ok=%d fail=%d expect=%d", okn, fail, #urls))
                local okc = f:close()
                if not (okw and okc and os.rename(part_txt .. ".tmp", part_txt)) then
                    os.remove(part_txt .. ".tmp")
                end
            end
        end, false)
        if not (ok_fork and type(pid) == "number") then
            Plog.dlogw("comic_prefetch", "fork_failed i=%d", target)
            finish()
            return
        end
        job.pid, job.part = pid, path .. ".part"
        job._track_entry = SHARED.services.subproc.track(pid, job.part, job.scope)
        local started = os.time()
        job._poll_stop = Poll.every(0.8, function()
            if job.cancelled or SHARED.tasks:get("_comic_job") ~= job then return false end
            local finished = ffiutil.isSubProcessDone(pid, false)
            if not finished and os.time() - started >= 180 then
                guard(ffiutil.terminateSubProcess, pid)
                guard(ffiutil.isSubProcessDone, pid, true)
                detachTrackEntry(job)
                local tmp0 = job.part or (path .. ".part")
                guard(os.remove, tmp0)
                guard(os.remove, tmp0 .. ".txt")
                guard(os.remove, tmp0 .. ".txt.tmp")
                job.pid, job.part, job._poll_stop = nil, nil, nil
                Plog.dlogw("comic_prefetch", "timeout i=%d wait=%ds", target, os.time() - started)
                pump()
                return false
            end
            if not finished then return true end
            detachTrackEntry(job)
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
            guard(os.remove, path .. ".part.txt.tmp")
            if ComicCache.packOk(tmp) then
                if os.rename(tmp, path) then
                    local full = expect > 0 and okn >= expect and fail == 0
                    if full then
                        ComicCache.markDone(path, okn)
                    else
                        ComicCache.clearDone(path)
                    end
                    ComicCache.writeMan(path, {
                        book = book.bookUrl or book.name,
                        chapter = ch and (ch.url or ch.chapterUrl) or "",
                        index = target, chs = 1,
                        pages = okn, total = expect, complete = full,
                    })
                    Plog.dlog("comic_prefetch", "chunk i=%d bytes=%d ok=%d fail=%d",
                        target, lfs.attributes(path, "size") or 0, okn, fail)
                    guard(function() api.scheduleTrim(self, book, target) end)
                    guard(function() SHARED.hooks:call("catalog_cache_notify") end)
                else
                    guard(os.remove, tmp)
                    Plog.dlogw("comic_prefetch", "rename_failed i=%d", target)
                end
            else
                guard(os.remove, tmp)
                Plog.dlogw("comic_prefetch", "part_invalid i=%d", target)
            end
            job.part = nil
            job._poll_stop = nil
            pump()
            return false
        end, 0.8, job.scope)
    end
    pump()
end
end
    return methods
end; return M
