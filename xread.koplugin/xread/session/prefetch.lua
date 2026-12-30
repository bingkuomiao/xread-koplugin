-- xread/session/prefetch.lua
local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.prefetch")
local guard = Safe.safe
local Autotest, Plog, Poll, Trapper, logger, _ = D.Autotest, D.Plog, D.Poll, D.Trapper, D.logger, D._
local ffiutil, XUtil, Paths, MetaCache, ComicLayout, ProgressToast = D.ffiutil, D.XUtil, D.Paths, D.MetaCache, D.ComicLayout, D.ProgressToast
local SHARED, xreadTocEntries, looksLikeComic, writeComicMark, isComic, readable_error_parts = D.SHARED, D.xreadTocEntries, D.looksLikeComic, D.writeComicMark, D.isComic, D.readable_error_parts
local reapSubProcessAsync = D.reapSubProcessAsync
local wallClock = D.wallClock
local M = { start = nil }
function M.setup(env)
    local XRead = env.XRead; local api = {}
    local BOOK_DIR = Paths.bookDir()
-- 0.8.4：当前章预取取消下沉为 SHARED 领域回调（不依赖 self，供开书流程跨模块调用）。
local function cancelPrefetchCurrent(book, index, reason)
    local tasks = SHARED.tasks:get("_prefetch_tasks")
    if not tasks or not book then return false end
    local key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
    local task = tasks[key]
    if not task then return false end
    tasks[key] = nil
    if task._life_cleanup then
        local L = D.Lifecycle
        if L and type(L.remove_cleanup) == "function" then L.remove_cleanup(task._life_cleanup) end
        task._life_cleanup.done = true
        task._life_cleanup = nil
    end
    if task._poll_stop then local s = task._poll_stop; task._poll_stop = nil; s() end
    if task.pid and not task.done then
        guard(function() ffiutil.terminateSubProcess(task.pid) end)
        if reapSubProcessAsync then guard(function() reapSubProcessAsync(task.pid, 1) end) end
        Plog.dlogd("prefetch_cur", "cancel index=%s reason=%s", tostring(index), tostring(reason))
    end
    task.done = true
    return true
end
SHARED.hooks:register("cancelPrefetchCurrent", "prefetch", cancelPrefetchCurrent)
function api._prefetchRecentChapters(self, books, visible)
    if os.getenv("XREAD_NO_PREFETCH") == "1" then return end
    -- 新一代预取：上一轮排队中但还没发的请求全部作废（页面已换）
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    local target = self.meta_cache:pickRecent(books, nil, { only_started = true })
    local ttl = tonumber(SHARED.services.settings_log.getSetting(self, "catalog_ttl", "1800")) or 1800
    -- 只问「新不新」，不把章节数组解出来：这一步在首页每次进入都会跑，
    -- 全量解码 4 本书 ≈ 90ms + 8MB 临时堆，而它的结论只是一个布尔值。
    if target and not self.meta_cache:hasFreshChapters(target, ttl) then
        SHARED.services.bg_cache._bgFetchChapters(self, target, 0.5)
    end
    -- 其余可见书籍错峰预取目录（限制数量，避免一次进页面拉太多）
    local n = 0
    for _, b in ipairs(visible or {}) do
        -- 最多补 3 本、间隔 2.5s：每次预取都是一个 fork，500MB 设备上
        -- 排 6 本会在进书架那几秒里连续 fork + 并发 HTTP，反而拖慢点书。
        if b ~= target and n < 3 then
            n = n + 1
            if not self.meta_cache:hasFreshChapters(b, ttl) then
                SHARED.services.bg_cache._bgFetchChapters(self, b, 1.5 + n * 2.5)
            end
        end
    end
end
function api._precachePrevChapter(self, book, chapters, index)
    local prev = XUtil.resolveReadableIndex(chapters, index - 1, -1)
    if not prev or prev < 1 or type(chapters) ~= "table" or not chapters[prev] then return end
    local cache = self.chapter_cache
    if not cache then return end
    local ch = chapters[prev]
    local ok_has, cached = Err.safe("cache", "precache_prev.has", nil, function()
        return cache:has(book, prev, ch and (ch.url or ch.chapterUrl))
    end)
    if ok_has and cached then
        Plog.dlogd("precache_prev", "skip index=%d reason=cached", prev)
        return
    end
    Plog.dlog("precache_prev", "enqueue index=%d target=%d", index, prev)
    local tries = 0
    local scope = D.Lifecycle.current("chapter") or D.Lifecycle.current("book")
    if not scope then return end
    Poll.every(0.5, function()
        tries = tries + 1
        -- 只保留书/章一致性：真切走了由新开章自己的预热补它的上一章
        if SHARED.session:get("book") ~= book then
            Plog.dlogd("precache_prev", "skip index=%d reason=left_book", prev)
            return false
        end
        if tonumber(SHARED.session:get("index")) ~= tonumber(index) then
            Plog.dlogd("precache_prev", "skip index=%d reason=left_chapter cur=%s",
                prev, tostring(SHARED.session:get("index")))
            return false
        end
        local ok_late, cached_late = Err.safe("cache", "precache_prev.has_late", nil, function()
            return cache:has(book, prev, ch and (ch.url or ch.chapterUrl))
        end)
        if ok_late and cached_late then
            Plog.dlogd("precache_prev", "skip index=%d reason=cached_late", prev)
            return false
        end
        -- 换文档是瞬时状态：旧实现直接放弃，现在只短等（最多 6 拍 / 3s），
        -- 到点无条件入队；与漫画「切话重排队列、不丢前一话」同理。
        if SHARED.tasks:get("doc_switching") and tries <= 6 then
            Plog.dlogd("precache_prev", "wait index=%d reason=doc_switching try=%d", prev, tries)
            return true
        end
        Plog.dlog("precache_prev", "delegate index=%d target=%d", index, prev)
        api._prefetchAdjacentChapter(self, book, chapters, index, prev, "open_prev")
        return false
    end, 0.2, scope)
end
function api._prefetchAdjacentChapter(self, book, chapters, index, target, reason)
    if not book or type(chapters) ~= "table" then return false end
    if target < 1 or target > #chapters then return false end
    local ch = chapters[target]
    if not ch then return false end
    if self.chapter_cache:has(book, target, ch.url or ch.chapterUrl) then return false end
    Plog.dlogd("prefetch_adj", "begin index=%d target=%d reason=%s",
        tonumber(index) or 0, target, tostring(reason or "page"))
    if Autotest.enabled() then
        Autotest.logf("prefetch_adjacent target=%d reason=%s", target, tostring(reason or "page"))
    end
    api._prefetchCurrentContent(self, book, chapters, target, true)
    return true
end
local function _currentChapterPageRange(ui, index)
    index = tonumber(index)
    if not index then return nil end
    local cl = SHARED.session:get("comic_layout")
    if type(cl) == "table" and #cl > 0 then
        local s, e = ComicLayout.rangeOf(cl, index)
        if s and e and e >= s then return s, e end
    end
    local toc = xreadTocEntries(ui)
    local first = tonumber(SHARED.session:get("doc_first")) or 1
    local last = tonumber(SHARED.session:get("doc_last")) or 0
    local k = index - first + 1
    if not (toc and toc[k]) then return nil end
    local start_page = tonumber(toc[k].page)
    if not start_page then return nil end
    local next_page = toc[k + 1] and tonumber(toc[k + 1].page)
    local end_page = next_page and (next_page - 1) or last
    if not end_page or end_page < start_page then end_page = start_page end
    return start_page, end_page
end
function api._maybePrefetchAdjacentByPage(self, ui, pageno, index)
    if self._chapter_switch_token or self._opening_book or SHARED.tasks:get("doc_switching") then return end
    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
    if not (book and type(chapters) == "table" and #chapters > 0) then return end
    index = tonumber(index)
    pageno = tonumber(pageno)
    if not (index and pageno) then return end
    -- 只用屏幕这份文档；文档路径对不上时页码不可信。
    local doc_file = ui and ui.document and ui.document.file
    if doc_file and SHARED.session:get("doc_path") and doc_file ~= SHARED.session:get("doc_path") then return end
    if self._page_prefetch_chapter ~= index then
        self._page_prefetch_chapter = index
        self._page_prefetch_last = pageno
        self._page_prefetch_next, self._page_prefetch_prev = false, false
        return
    end
    local last = self._page_prefetch_last
    self._page_prefetch_last = pageno
    local dir = 0
    if last and pageno > last then dir = 1 elseif last and pageno < last then dir = -1 end
    if dir == 0 then return end
    if (SHARED.session:get("is_comic") or type(SHARED.session:get("comic_layout")) == "table")
        and SHARED.services.comic_open and type(SHARED.services.comic_open.prefetchChapters) == "function" then
        local cs, ce = _currentChapterPageRange(ui, index)
        if cs and ce then
            local cmid = math.floor((cs + ce) / 2)
            local ctarget
            if dir > 0 and pageno >= cmid and not self._page_prefetch_next then
                self._page_prefetch_next = true
                ctarget = index + 1
            elseif dir < 0 and pageno <= cmid and not self._page_prefetch_prev then
                self._page_prefetch_prev = true
                ctarget = index - 1
            end
            local c_batch = tonumber(SHARED.services.settings_log.getSetting(self, "comic_chapters", "1")) or 1
            local c_back = 1
            if ctarget then
                if c_batch < 1 then
                    ctarget = nil                      -- 配置关掉预取：按页也不预取
                elseif dir > 0 and ctarget > index + c_batch then
                    ctarget = nil
                elseif dir < 0 and ctarget < index - c_back then
                    ctarget = nil
                end
            end
            if ctarget and chapters[ctarget] then
                Plog.dlogd("comic_page_prefetch", "index=%d page=%d mid=%d target=%d dir=%d",
                    index, pageno, cmid, ctarget, dir)
                if Autotest.enabled() then
                    Autotest.logf("comic_page_prefetch direction=%s index=%d page=%d target=%d",
                        dir > 0 and "down" or "up", index, pageno, ctarget)
                end
                SHARED.services.comic_open.prefetchChapters(self, book, chapters, ctarget, 1)
            end
        end
        return
    end
    local start_page, end_page = _currentChapterPageRange(ui, index)
    if not (start_page and end_page) then return end
    -- 中点取整：10 页的章 1..10 在 5 页触发；2 页的章 1..2 在 1 页触发。
    local mid = math.floor((start_page + end_page) / 2)
    if dir > 0 and pageno >= mid and not self._page_prefetch_next then
        self._page_prefetch_next = true
        if Autotest.enabled() then
            Autotest.logf("page_prefetch direction=down index=%d page=%d mid=%d target=%d",
                index, pageno, mid, index + 1)
        end
        api._prefetchAdjacentChapter(self, book, chapters, index, index + 1, "page_down")
    elseif dir < 0 and pageno <= mid and not self._page_prefetch_prev then
        self._page_prefetch_prev = true
        if Autotest.enabled() then
            Autotest.logf("page_prefetch direction=up index=%d page=%d mid=%d target=%d",
                index, pageno, mid, index - 1)
        end
        api._prefetchAdjacentChapter(self, book, chapters, index, index - 1, "page_up")
    end
end
function api._prefetchCurrentContent(self, book, chapters, index, force)
    -- force=true：调用方（跳章 / 跨批续章）已经确定了目标章，不存在「云同步会改写
    -- start」的问题，必须预取，否则调用方只能同步抓正文 —— 真机上就是
    -- 「向后翻页卡住一段时间才看到翻页成功」。
    if SHARED.services.book_settings.syncOnOpenEnabled(self) and not force then
        Plog.dlogd("prefetch_cur", "skip index=%d reason=sync_on_open", index or 0)
        return
    end
    if type(chapters) ~= "table" or not chapters[index] then return end
    local cache, client = self.chapter_cache, self.client
    if not cache or not client then return end
    -- 已缓存就不用预取
    if cache:has(book, index, chapters[index] and chapters[index].url) then
        Plog.dlogd("prefetch_cur", "skip index=%d reason=cached", index)
        return
    end
    local b, ch = book, chapters[index]
    local L = D.Lifecycle
    local book_scope = L.current("book") or L.acquire("book", "book")
    if not book_scope or not book_scope.alive then return end
    local key = tostring(b.bookUrl or b.name or "") .. "#" .. tostring(index)
-- 回收与判断对不上号，B 想复用槽又只能看 key 猜。现在按 key 取、按 key 清，超限时显式把最旧那条 terminate + 异步 waitpid，不留僵尸。
    local tasks = SHARED.tasks:get("_prefetch_tasks")
    if not tasks then tasks = {}; SHARED.tasks:set("prefetch", "_prefetch_tasks", tasks)end
    local cur = tasks[key]
    if cur and not cur.done then return end
-- openAtChapter 就认为「本章已有正文」→ 跳过数图片 → 漫画被当小说渲染成一屏 [图 N] 且清缓存前一直坏（真机「有时有图、有时一直没图」就是这竞态）。
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        local ok, html = guard(function() return client:getBookContentRaw(ch, b) end)
        if not (ok and type(html) == "string" and html ~= "") then return end
        local urls = client:extractImageUrls(html)
        if looksLikeComic(html, urls) then
            writeComicMark(b, "images=" .. tostring(#urls))
            return
        end
        local content = client:toText(html)
        if content and content ~= "" then
            guard(function() cache:put(b, index, content, ch and ch.url) end)
        end
    end, false)
    if not (ok_fork and type(pid) == "number") then
        logger.warn("xread current-content prefetch fork failed:", tostring(pid))
        return
    end
    local task = { key = key, pid = pid, done = false, t = os.time() }
    task._life_cleanup = L.add_cleanup(book_scope, function()
        local ts = SHARED.tasks:get("_prefetch_tasks")
        if task.done or not ts or ts[key] ~= task then return end
        ts[key] = nil
        task.done = true
        guard(function() ffiutil.terminateSubProcess(pid) end)
        guard(function() ffiutil.isSubProcessDone(pid, true) end)
    end)
    local count, oldest_key, oldest = 0, nil, nil
    for k, v in pairs(tasks) do
        count = count + 1
        if not oldest or (tonumber(v.t or 0) < tonumber(oldest.t or 0)) then
            oldest_key, oldest = k, v
        end
    end
    if count >= 3 and oldest_key and oldest_key ~= key then
        tasks[oldest_key] = nil
        if oldest then
            local was_done = oldest.done
            if oldest._life_cleanup then
                L.remove_cleanup(oldest._life_cleanup)
                oldest._life_cleanup.done = true
                oldest._life_cleanup = nil
            end
            if oldest._poll_stop then local s = oldest._poll_stop; oldest._poll_stop = nil; s() end
            oldest.done = true
            if oldest.pid and not was_done then
                guard(function() ffiutil.terminateSubProcess(oldest.pid) end)
                if reapSubProcessAsync then Safe.safe(reapSubProcessAsync, oldest.pid, 1) end
            end
        end
        Plog.dlogd("prefetch_cur", "evict key=%s pid=%s", tostring(oldest_key),
            tostring(oldest and oldest.pid))
    end
    tasks[key] = task
    if Autotest.enabled() then
        Autotest.logf("prefetch current content started index=%s", tostring(index))
    end
    Plog.dlogd("prefetch_cur", "begin index=%d pid=%s", index, tostring(pid))
    task._poll_stop = Poll.every(0.2, function()
        if not ffiutil.isSubProcessDone(pid, false) then return true end
        task.done = true
        if task._life_cleanup then
            L.remove_cleanup(task._life_cleanup)
            task._life_cleanup.done = true
            task._life_cleanup = nil
        end
        task._poll_stop = nil
        Safe.safe(function() SHARED.hooks:call("catalog_cache_notify") end)
        Plog.dlogd("prefetch_cur", "done index=%d hit=%s comic=%s", index,
            tostring(cache:has(book, index)), tostring(isComic(book)))
        if Autotest.enabled() then
            Autotest.log("prefetch current content done index=" .. tostring(index))
        end
        return false
    end, 0.2, book_scope)
end
function api._openChapterPrefetched(self, book, chapters, index, after_open, land)
    local L = D.Lifecycle
    local scope = L.current("chapter") or L.current("book")
    if not scope or not scope.alive then return end
    local _pf_key = tostring((book and (book.bookUrl or book.name)) or "") .. "#" .. tostring(index)
    local _tasks = SHARED.tasks:get("_prefetch_tasks")
    local _running = _tasks and _tasks[_pf_key]
    if _running and not _running.done then
        local _alive = true
        if _running.pid then
            guard(function() _alive = not ffiutil.isSubProcessDone(_running.pid, false) end)
        end
        if _alive then
            Plog.dlog("open_chapter", "dedupe prefetch key=%s", _pf_key)
        else
            _tasks[_pf_key] = nil
        end
    end
    if _tasks and _tasks[_pf_key] and _tasks[_pf_key].done then _tasks[_pf_key] = nil end
    self._prefetch_chapter_key, self._prefetch_chapter_at = _pf_key, wallClock()
    local function doOpen()
        if not L.alive(scope) then return end
        local ok, err_id, err_text = guard(function()
            SHARED.services.open_chapter.openAtChapter(self, book, chapters, index, after_open, land)
        end)
        if not ok then
            logger.warn("xread openChapterPrefetched failed:", tostring(err_id), tostring(err_text))
            guard(function() ProgressToast.close() end); guard(function() local ob = SHARED.services.open_book; if ob and type(ob._abortOpenAttempt) == "function" then ob._abortOpenAttempt(self) elseif ob and type(ob._finishOpenAttempt) == "function" then ob._finishOpenAttempt(self) end end)
            local body, hint = readable_error_parts(tostring(err_text or err_id))
            SHARED.services.feedback.showInfo(self, { title = _("失败"), msg = body, note = hint })
        end
    end
    local _hit_ch = chapters and chapters[index]
    if book and book._xread_empty_catalog then doOpen(); return end
    if self.chapter_cache:has(book, index, _hit_ch and _hit_ch.url) then
        Plog.dlogd("open_chapter", "index=%d hit=cache", index)
        doOpen()
        return
    end
    if isComic(book) then
        Plog.dlogd("open_chapter", "index=%d hit=comic", index)
        doOpen()
        return
    end
    api._prefetchCurrentContent(self, book, chapters, index, true)
    local key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
    local tasks = SHARED.tasks:get("_prefetch_tasks")
    local task = tasks and tasks[key]
    if not task or task.key ~= key then
        Plog.dlogw("open_chapter", "index=%d hit=none reason=no_prefetch_task", index)
        doOpen()   -- fork 不可用 / 云同步改写 start：走原同步兜底
        return
    end
    local function clearTask()
        if SHARED.tasks:get("_prefetch_tasks") and SHARED.tasks:get("_prefetch_tasks")[key] == task then
            SHARED.tasks:get("_prefetch_tasks")[key] = nil
        end
    end
    local tries = 0
    local _hit_url = (_hit_ch and (_hit_ch.url or _hit_ch.chapterUrl)) or nil
    Poll.every(0.2, function()
        if self.chapter_cache:has(book, index, _hit_url) then
            clearTask()
            Plog.dlogd("open_chapter", "index=%d hit=prefetch wait=%.1fs", index, tries * 0.2)
            if self._open_e2e then
                self._open_e2e.prefetch_ms = math.floor(tries * 0.2 * 1000)
            end
            doOpen()
            return false
        end
        if isComic(book) then
            clearTask()
            Plog.dlog("comic_open", "prefetch_mark index=%d wait=%.1fs", index, tries * 0.2)
            doOpen()
            return false
        end
        local alive = task.pid and not ffiutil.isSubProcessDone(task.pid, false)
        if task.done or not alive or tries > 30 then   -- 6s 兜底
            local timed_out_alive = alive and (tries > 30)
            Plog.dlogw("open_chapter", "index=%d hit=none reason=%s wait=%.1fs", index,
                task.done and "prefetch_empty" or (not alive and "proc_exit" or "timeout"), tries * 0.2)
            if timed_out_alive and task.pid then
                SHARED.tasks:set("prefetch", "_ph_skip_net", index)
                Plog.dlogw("open_chapter", "timeout_placeholder pid=%s index=%d", tostring(task.pid), index)
                doOpen()
                return false
            end
            clearTask()
            if alive and task.pid then
                guard(function() ffiutil.terminateSubProcess(task.pid, false) end)
                guard(function() reapSubProcessAsync(task.pid, 1) end)
                Plog.dlogw("open_chapter", "timeout_kill pid=%s index=%d", tostring(task.pid), index)
            end
            SHARED.tasks:set("prefetch", "_ph_skip_net", index)
            Plog.dlogw("open_chapter", "fallback_placeholder index=%d reason=%s",
                index, task.done and "prefetch_empty" or "proc_exit")
            doOpen()
            guard(function() api._prefetchCurrentContent(self, book, chapters, index, true) end)
            return false
        end
        tries = tries + 1
        return true
    end, 0.2, scope)
end
local bgStep; SHARED.services.prefetch = api
end
return M
