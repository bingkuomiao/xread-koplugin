local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.open_book")
local guard = Safe.safe
local Autotest, Plog, Perf, _, T, ffiutil, ProgressToast = D.Autotest, D.Plog, D.Perf, D._, D.T, D.ffiutil, D.ProgressToast
local Paths, ComicPlate, Repaint, SHARED, isComic, autotest_now = D.Paths, D.ComicPlate, D.Repaint, D.SHARED, D.isComic, D.autotest_now
local wallClock = D.wallClock
local Timer = require("xread.core.timer")
local MessageBox = require("xread.panels.message_box")
local Subproc = require("xread.core.subproc")
local M, api = { start = nil }, {}
local CLOUD_PROGRESS = { at = 0, map = nil, pending = nil, tag = nil }
local CLOUD_TTL_S = 60
local CLOUD_WAIT_MS = 1500
-- 开书反馈延迟：正常打开不弹任何等待层，超过该阈值仍在加载才显示。
local OPEN_FEEDBACK_DELAY = 2
local function cancelSlowFeedback(plugin)
    if not plugin then return end
    guard(function() Timer.cancel(Timer.key_for(plugin, "open_book.slow_plate")) end)
    guard(function() Timer.cancel(Timer.key_for(plugin, "open_book.slow_toast")) end)
    guard(function() Timer.cancel(Timer.key_for(plugin, "open_book.slow_login")) end)
end
local now_ms = D.now_ms
local function cloud_auth_tag(plugin)
    local B = SHARED.services.backend
    local epoch = B and type(B.currentAuthEpoch) == "function" and B.currentAuthEpoch(plugin) or 0
    local c = plugin and plugin.client
    return tostring(epoch or 0) .. "|" .. tostring(c and c.address or "")
        .. "|" .. tostring(c and c.username or "")
end
local function cloudIndexFor(map, url)
    local idx = map and map[url]
    if idx and idx >= 0 then return idx + 1 end
    return nil
end
local function cloudResolveWaiters(pending, map)
    local waiters = pending.waiters or {}
    pending.waiters = {}
    for _, w in ipairs(waiters) do
        guard(w.cb, cloudIndexFor(map, w.url))
    end
end
local function clearCloudProgress(plugin, reason)
    local pend = CLOUD_PROGRESS.pending
    CLOUD_PROGRESS.at, CLOUD_PROGRESS.map, CLOUD_PROGRESS.tag = 0, nil, nil
    if not pend then return end
    CLOUD_PROGRESS.pending = nil
    if pend.cleanup then
        local L = D.Lifecycle
        if L and type(L.remove_cleanup) == "function" then L.remove_cleanup(pend.cleanup) end
        pend.cleanup = nil
    end
    if pend.pid then
        guard(ffiutil.terminateSubProcess, pend.pid)
        guard(function() ffiutil.isSubProcessDone(pend.pid, true) end)
    end
    cloudResolveWaiters(pend, nil)
    if plugin and reason then Plog.dlog("sync_open", "cloud_cache_clear why=%s", tostring(reason)) end
end
local function cloudFinishPending(plugin, pending, map)
    if CLOUD_PROGRESS.pending ~= pending then return end
    local same_auth = pending.tag ~= nil and pending.tag == cloud_auth_tag(plugin)
    if same_auth and map then
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map, CLOUD_PROGRESS.tag = os.time(), map, pending.tag
    elseif not same_auth then
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map, CLOUD_PROGRESS.tag = 0, nil, nil
    end
    if pending.cleanup then
        local L = D.Lifecycle
        if L and type(L.remove_cleanup) == "function" then L.remove_cleanup(pending.cleanup) end
        pending.cleanup = nil
    end
    if CLOUD_PROGRESS.pending == pending then CLOUD_PROGRESS.pending = nil end
    cloudResolveWaiters(pending, same_auth and map or nil)
end
local function cloudExpireWaiters(pending)
    local now = now_ms()
    local keep, expired = {}, {}
    for _, w in ipairs(pending.waiters or {}) do
        if w.deadline and now > w.deadline then expired[#expired + 1] = w
        else keep[#keep + 1] = w end
    end
    pending.waiters = keep
    for _, w in ipairs(expired) do
        guard(w.cb, nil)
    end
end
local function parseCloudMap(text)
    if not text or text == "" then return nil end
    if (text:match("^[^\n]*")) ~= "OK" then return nil end
    local map = {}
    for line in text:gmatch("[^\n]+") do
        local idx, url = line:match("^(%-?%d+)\t(.+)$")
        if idx and url then map[url] = tonumber(idx) end
    end
    return map
end
local function childCloudProgress(plugin, path)
    local ok, shelf, err_text = guard(function()
        local client = plugin.client
        client:syncSettings(function(k, d) return SHARED.services.settings_log.getSetting(plugin, k, d) end, { detach = true })
        return client:getBookshelf(1, { timeout = 4 })
    end)
    if not ok or type(shelf) ~= "table" then
        Subproc.writeAtomic(path, "ERR " .. tostring(err_text or shelf or "获取书架失败"):gsub("[\r\n]+", " "))
        return
    end
    local lines = { "OK" }
    for _i, b in ipairs(shelf) do
        local u = tostring(b.bookUrl or "")
        local idx = tonumber(b.durChapterIndex)
        if u ~= "" and idx then
            lines[#lines + 1] = tostring(idx) .. "\t" .. u:gsub("[\t\r\n]", " ")
        end
    end
    Subproc.writeAtomic(path, table.concat(lines, "\n"))
end
local function startCloudProgressFetch(plugin, scope)
    local tag = cloud_auth_tag(plugin)
    if CLOUD_PROGRESS.map and CLOUD_PROGRESS.tag == tag
        and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then return end
    if CLOUD_PROGRESS.pending then
        if CLOUD_PROGRESS.pending.tag == tag then return end
        clearCloudProgress(plugin, "auth_changed")
    end
    if CLOUD_PROGRESS.tag ~= tag then
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map, CLOUD_PROGRESS.tag = 0, nil, nil
    end
    if not Subproc.available() then return end
    local path = Subproc.tmpPath("cloud_progress")
    local pid = Subproc.start{
        path = path, log_tag = "cloud_progress",
        child = function() childCloudProgress(plugin, path) end,
    }
    if not pid then return end
    local pending = { pid = pid, path = path, t0 = os.time(), waiters = {}, tag = tag }
    CLOUD_PROGRESS.pending = pending
    local L = D.Lifecycle
    if scope and L and type(L.add_cleanup) == "function" then
        pending.cleanup = L.add_cleanup(scope, function()
            pending.cleanup = nil
            if CLOUD_PROGRESS.pending == pending then CLOUD_PROGRESS.pending = nil end
            cloudResolveWaiters(pending, nil)
        end)
    end
    Subproc.watch(pid, {
        scope = scope,
        path = path, interval = .1, timeout = 6,
        on_poll = function()
            if CLOUD_PROGRESS.pending ~= pending then return false end
            cloudExpireWaiters(pending)
            return true
        end,
        on_result = function(text) cloudFinishPending(plugin, pending, parseCloudMap(text)) end,
        on_fail = function() cloudFinishPending(plugin, pending, nil) end,
    })
end
local function awaitCloudChapterIndex(plugin, book, cb, wait_ms, scope)
    local url = tostring(book and book.bookUrl or "")
    if url == "" then cb(nil) return end
    local tag = cloud_auth_tag(plugin)
    if CLOUD_PROGRESS.map and CLOUD_PROGRESS.tag == tag
        and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then
        cb(cloudIndexFor(CLOUD_PROGRESS.map, url))
        return
    end
    startCloudProgressFetch(plugin, scope)
    local pending = CLOUD_PROGRESS.pending
    if pending and pending.tag == tag then
        pending.waiters[#pending.waiters + 1] = {
            url = url, cb = cb, deadline = now_ms() + (wait_ms or CLOUD_WAIT_MS),
        }
        return
    end
    Timer.next_tick(function() cb(nil) end, scope or Timer.app_scope())
end
api.clearCloudProgress = function(self, reason) clearCloudProgress(self, reason) end
function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()
    SHARED.services.open_book = api
api._cancelOpenBook = function(self)
    cancelSlowFeedback(self)
    self._opening_book = false
    self._opening_book_key = nil
    self._open_cloud_gate = nil
    self._open_gen = (self._open_gen or 0) + 1; self._open_generation = (self._open_generation or 0) + 1
    self._open_chapter_inflight = nil
    self._prefetch_chapter_key, self._prefetch_chapter_at = nil, 0
    local L = D.Lifecycle
    if L and type(L.close_key) == "function" then L.close_key("book", "cancel_open") end
    guard(function() ProgressToast.close_if("open_book") end)
    guard(function() ComicPlate.close("cancel_open") end)
    local home = self._home_view
    if home and not home._miu_closed then
        SHARED.services.home_ticker.startHomeTicker(self, home)
        SHARED.services.cover._startCoverRetryLoop(self, home, function(b)
            guard(function() home:updateBook(tostring(b.bookUrl)) end)
        end)
    end
end
api._finishOpenAttempt = function(self)
    cancelSlowFeedback(self)
    self._opening_book, self._opening_book_key = false, nil
    self._open_cloud_gate = nil
    self._open_chapter_inflight = nil
    self._open_chapter_key, self._open_chapter_at = nil, 0
    self._prefetch_chapter_key, self._prefetch_chapter_at = nil, 0
    guard(function() ProgressToast.close_if("open_book") end)
    guard(function() ProgressToast.close_if("chapter_switch") end)
end; api._abortOpenAttempt = function(self) if self._opening_book then api._cancelOpenBook(self) else api._finishOpenAttempt(self) end end
-- 部分老书源目录为空（源站失效），同一站点可能有可用的新版源：按同域筛选启用文字源逐个回退。
local function _base_domain(u)
    local s = tostring(u or "")
    local host = s:match("^[%a][%w+.-]*://([^/?#]+)") or s:match("^([^/?#]+)") or ""
    host = host:gsub("^[^@]*@", ""):gsub(":%d+$", ""):lower()
    local parts = {}
    for p in host:gmatch("[^%.]+") do parts[#parts + 1] = p end
    if #parts <= 2 then return host end
    return parts[#parts - 1] .. "." .. parts[#parts]
end
local function _alt_source_candidates(client, book, origin)
    local want = _base_domain(book and (book.bookUrl or book.origin))
    if want == "" or type(client.getBookSources) ~= "function" then return {} end
    local ok_s, sources = Err.probe("misc", "open_book.get_sources", function()
        return client:getBookSources()
    end)
    if not (ok_s and type(sources) == "table") then return {} end
    local cands, seen = {}, {}
    for idx, s in ipairs(sources) do
        if type(s) == "table" and s.enabled ~= false and (s.bookSourceType == nil or tonumber(s.bookSourceType) == 0 or s.bookSourceType == "0") then
            local su = tostring(s.bookSourceUrl or "")
            local name = tostring(s.bookSourceName or s.name or "")
            if su ~= "" and su ~= tostring(origin or "") and _base_domain(su) == want and not seen[su] then
                seen[su] = true
                local score = 0
                if name:lower():find("api", 1, true) then score = score + 3 end
                if su:sub(-1) == "/" then score = score + 1 end
                cands[#cands + 1] = { url = su, name = name, score = score, idx = idx }
            end
        end
    end
    table.sort(cands, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.idx < b.idx
    end)
    return cands
end
local function _fetch_alt_chapter_list(client, book, origin)
    local cands = _alt_source_candidates(client, book, origin)
    for i = 1, math.min(#cands, 6) do
        local c = cands[i]
        local fb = {}
        for k, v in pairs(book) do fb[k] = v end
        fb.origin = c.url
        fb.bookSourceUrl = c.url
        if c.name ~= "" then fb.originName = c.name end
        local ok_l, list = Err.probe("misc", "open_book.get_chapters_alt", function()
            return client:getChapterList(fb)
        end)
        if ok_l and type(list) == "table" and #list > 0 then
            Plog.dlog("open_book", "chapters_alt source=%s n=%d", c.url, #list)
            return list, c.url, c.name
        end
    end
    return nil
end
api._fetchChapterListAsync = function(self, book, cb)
    local L = D.Lifecycle
    local scope = L.current("book") or L.acquire("book", "book")
    cb = L.bind(scope, cb)
    local client, cache = self.client, self.meta_cache
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        local ok, list = Err.probe("misc", "open_book.get_chapters", function()
            return client:getChapterList(book)
        end)
        if not (ok and type(list) == "table" and #list > 0) then
            local alt_list, alt_src, alt_name = _fetch_alt_chapter_list(client, book, book and book.origin)
            if alt_list then
                list = alt_list
                guard(function()
                    cache:replaceShelfBook(book.bookUrl or book.name, {
                        origin = alt_src,
                        originName = alt_name or "",
                    })
                end)
            end
        end
        if type(list) == "table" and #list > 0 then
            guard(function() cache:putChapters(book, list) end)
        end
    end, false)
    if not (ok_fork and type(pid) == "number") then
        Timer.next_tick(function() guard(cb, nil) end, scope or Timer.app_scope())
        return
    end
    local tries = 0
    local entry = L.add_cleanup(scope, function()
        Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
        Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
    end)
    local poll_stop
    local function stop(result)
        if entry then
            local e = entry
            entry = nil
            if L and type(L.remove_cleanup) == "function" then L.remove_cleanup(e) end
            e.done = true
        end
        if poll_stop then local s = poll_stop; poll_stop = nil; s() end
        Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
        Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
        guard(cb, result)
        return false
    end
    poll_stop = D.Poll.every(0.2, function()
        local got = cache:getChapters(book, nil)
        if type(got) == "table" and #got > 0 then return stop(got) end
        local alive = true
        guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
        if not alive or tries > 75 then
            if alive then guard(function() ffiutil.terminateSubProcess(pid) end) end
            guard(function() ffiutil.isSubProcessDone(pid, false) end)
            Plog.dlogw("open_book", "chapters_async_fail tries=%d alive=%s", tries, tostring(alive))
            return stop(nil)
        end
        tries = tries + 1
        return true
    end, 0.2, scope)
end
api._settlePreviousBook = function(self, book)
    local old = SHARED.session:get("book")
    if not old then return end
    local old_key = tostring(old.bookUrl or old.name or "")
    local new_key = tostring((book and (book.bookUrl or book.name)) or "")
    if old_key == new_key then return end
    local rc = SHARED.services.reader_close
    self._old_reader_doc_path = tostring(SHARED.session:get("txt_path") or "")
    if rc and rc._commitReadProgress then guard(function() rc._commitReadProgress(self) end) end
    guard(function() SHARED.services.book_settings.uploadProgressOnExit(self) end)
    if rc and rc.releaseReadingState then guard(function() rc.releaseReadingState(self, "switch_book", true) end) end
end
api._adoptAltSource = function(self, book, scope)
    if not (book and book.bookUrl) then return nil end
    local shelf = self.meta_cache and self.meta_cache:getShelf(nil)
    local entry
    for _i, b in ipairs(shelf or {}) do
        if type(b) == "table" and tostring(b.bookUrl or "") == tostring(book.bookUrl) then entry = b break end
    end
    if not entry then return nil end
    local cur = tostring(entry.origin or "")
    if cur == "" then return nil end
    local changed = cur ~= tostring(book.origin or "")
    if not changed then return nil end
    book.origin = cur
    if tostring(entry.originName or "") ~= "" then book.originName = entry.originName end
    book._xread_source_fallback = true
    Plog.dlog("open_book", "source_adopt origin=%s name=%s", cur, tostring(book.name))
    local backend = SHARED.services.backend
    if backend and type(backend.clientTask) == "function" then
        local url = tostring(book.bookUrl)
        guard(function()
            backend.clientTask(self, "open_book.set_source", function(c)
                return c:setBookSource(url, url, cur)
            end, function(ok, _data, err)
                if not ok then Plog.dlogw("open_book", "source_sync_fail err=%s", tostring(err)) end
            end, { timeout = 12, rollout = "open_book", scope = scope or Timer.app_scope() })
        end)
    end
    return cur
end
api.openBook = function(self, book, opts)
    local explicit = tonumber(opts and opts.index)
    if explicit and explicit < 1 then explicit = nil end
    local incoming_key = tostring((book and (book.bookUrl or book.name)) or "")
    if self._opening_book and self._opening_book_key == incoming_key then
        Plog.dlog("open_book", "dedupe opening book=%s", tostring(book and book.name))
        return
    end
    cancelSlowFeedback(self)
    local L = D.Lifecycle
    if self._opening_book then
        -- 关闭旧 book scope 只移除旧开书登录等待方，不取消共享登录任务；新请求可复用同一登录。
        L.close_key("book", "open_book_replace")
        self._opening_book, self._open_cloud_gate = false, nil
        guard(function() ProgressToast.close_if("open_book") end)
    end
    api._settlePreviousBook(self, book)
    self._open_request_gen = (self._open_request_gen or 0) + 1
    local attempt_gen = self._open_request_gen
    self._open_attempt_gen = attempt_gen
    self._opening_book_key = tostring((book and (book.bookUrl or book.name)) or "")
    Perf.begin("open_book")
    Perf.begin("first_frame")
    self._open_e2e = {}
    self._open_cloud_gate = nil
    self._opening_book = true
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    self._cover_generation = (self._cover_generation or 0) + 1
    SHARED.services.home_ticker.stopHomeTicker(self)
    SHARED.services.cover._stopCoverRetryLoop(self)
    self._open_generation = (self._open_generation or 0) + 1
    local open_gen = self._open_generation
    L.close_key("home", "open_book")
    local scope = L.open("book", "book")
    L.add_cleanup(scope, function()
        if self._open_generation ~= open_gen then return end
        cancelSlowFeedback(self)
        self._opening_book, self._opening_book_key = false, nil
        self._open_cloud_gate = nil
        guard(function() ProgressToast.close_if("open_book") end)
        guard(function() ComicPlate.close("lifecycle_closed") end)
    end)
    -- 用户重新打开同一本书时清掉此前的删除防重标记，避免书重新上架后无法再次删除。
    guard(function()
        local cache_ops = SHARED.services.cache_ops
        if cache_ops and type(cache_ops.clearBookRemovedState) == "function" then
            cache_ops.clearBookRemovedState(self, book)
        end
    end)
    self._last_open_book_url = tostring((book and book.bookUrl) or "")
    if tostring(SHARED.services.settings_log.getSetting(self, "last_book_url") or "") ~= self._last_open_book_url then
        SHARED.services.settings_log.saveSetting(self, "last_book_url", self._last_open_book_url)
    end
    -- 打开即置顶本地书架：空目录/占位页不更新进度，否则 hero 已换书而书架顺序不动。
    guard(function()
        if self.meta_cache.touchShelfBook then
            self.meta_cache:touchShelfBook(book.bookUrl or book.name)
        end
    end)
    local ttl = tonumber(SHARED.services.settings_log.getSetting(self, "catalog_ttl", "1800")) or 1800
    if self.meta_cache.dropStaleMismatchedChapters and self.meta_cache:dropStaleMismatchedChapters(book, ttl) then
        Plog.dlog("open_book", "drop_stale_mismatch name=%s", tostring(book and book.name))
    end
    local chapters = self.meta_cache:getChapters(book, ttl)
    local using_stale = false
    if not chapters then
        chapters = self.meta_cache:getChapters(book, nil)
        using_stale = chapters ~= nil
    end
    local function clamp_chapter(i)
        local v = tonumber(i) or 1
        if v < 1 then v = 1 end
        if type(chapters) == "table" and #chapters > 0 and v > #chapters then v = #chapters end
        return v
    end
    local start = explicit or ((tonumber(book.durChapterIndex) or 0) + 1)
    start = clamp_chapter(start)
    local expected_pack = BOOK_DIR .. "/" .. D.bookCacheStem(book) .. "_" .. tostring(start) .. ".cbz"
    local function releaseOpenGuard(ticks)
        if self._open_generation ~= open_gen then return end
        local job = SHARED.tasks:get("_comic_open_fork")
        if job and job.pid and job.path == expected_pack then
            local alive = true
            guard(function() alive = not ffiutil.isSubProcessDone(job.pid, false) end)
            if alive and (ticks or 0) < 36 then
                Timer.after(Timer.key_for(self, "open_book.comic_guard"), 2,
                    function() releaseOpenGuard((ticks or 0) + 1) end, scope)
                return
            end
        end
        if self._open_generation == open_gen then
            self._opening_book, self._opening_book_key = false, nil
        end
    end
    Timer.after(Timer.key_for(self, "open_book.comic_guard"), 8, function() releaseOpenGuard(0) end, scope)
    local _first_ch = type(chapters) == "table" and chapters[start] or nil
    local cached_first = self.chapter_cache:get(book, start, D.XUtil.chapterUrl(_first_ch)) ~= nil
    local function comicPackLocal(index)
        local ok_p, p = guard(function()
            return Paths.bookDir() .. "/" .. D.bookCacheStem(book) .. "_" .. tostring(index) .. ".cbz"
        end)
        if not ok_p or not p then return false end
        local ok_a, size = guard(function() return D.lfs.attributes(p, "size") end)
        return ok_a and (tonumber(size) or 0) > 0
    end
    local plate_wanted = isComic(book) and not cached_first and not comicPackLocal(start)
    local plate_shown = false
    local scheduleSlowFeedback = function() if plate_wanted then
        Timer.after(Timer.key_for(self, "open_book.slow_plate"), OPEN_FEEDBACK_DELAY, function()
            if self._open_generation ~= open_gen or not L.alive(scope) then return end
            if not self._opening_book or self._opening_book_key ~= incoming_key then return end
            local now_ch = type(chapters) == "table" and chapters[start] or nil
            if self.chapter_cache:get(book, start, D.XUtil.chapterUrl(now_ch)) ~= nil then return end
            if comicPackLocal(start) then return end
            plate_shown = true
            guard(function()
                ComicPlate.show{
                    key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(start),
                    title = T(_("正在加载 %1"),
                        tostring((now_ch and (now_ch.title or now_ch.name)) or _("正在打开"))),
                    sub = tostring(book.name or ""),
                    on_tap = function() SHARED.services.toolbar_ui._plateTapOpenMenu(self) end,
                }
            end)
            if Autotest.enabled() then
                Autotest.logf("open_book comic_plate_tap index=%d", start)
            end
            Plog.dlog("comic_plate", "defer_show source=open_book index=%d delay=%s", start, tostring(OPEN_FEEDBACK_DELAY))
        end, scope)
    end
    if not cached_first and not isComic(book) then
        Timer.after(Timer.key_for(self, "open_book.slow_toast"), OPEN_FEEDBACK_DELAY, function()
            if self._open_generation ~= open_gen or not L.alive(scope) then return end
            if not self._opening_book or self._opening_book_key ~= incoming_key then return end
            guard(function()
                ProgressToast.show(T(_("正在打开 %1"), tostring(book.name or "")), {
                    title = _("打开书籍"), activity = _("加载中"), ack = true, key = "open_book",
                })
            end)
        end, scope)
    end end; scheduleSlowFeedback()
    Plog.dlog("open_book", "begin name=%s start=%d chapters=%s cached_first=%s stale_dir=%s",
        tostring(book and book.name), start, tostring(chapters and #chapters or 0),
        tostring(cached_first), tostring(using_stale))
    if self._open_e2e then
        self._open_e2e.cached_first = cached_first and true or false
        self._open_e2e.comic = isComic(book) and true or false
    end
    if not cached_first and chapters and not isComic(book) then
        if self._open_e2e then self._open_e2e.prefetch_ms = 0 end
        SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, start, true)
    end
    if SHARED.services.book_settings.syncOnOpenEnabled(self) and not explicit and book and book.bookUrl then
        startCloudProgressFetch(self, scope)
    end
    local function continueOpen(cloud, apply_cloud)
        if self._open_attempt_gen ~= attempt_gen then return end
        if not L.alive(scope) then return end
        if apply_cloud then
            local newer = cloud ~= nil and cloud > start
            Plog.dlog("sync_open", "cloud=%s local=%d use=%s why=%s",
                tostring(cloud), start, tostring(newer),
                newer and "cloud_newer" or (cloud and "local_not_older" or "no_cloud"))
            if newer then
                local _old_start = start
                start = clamp_chapter(cloud)
                book.durChapterIndex = start - 1
                if _old_start ~= start and not isComic(book) then
                    guard(function() SHARED.hooks:call("cancelPrefetchCurrent", book, _old_start, "cloud_newer") end)
                    if chapters then
                        SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, start, true)
                    end
                end
                if plate_shown then
                    local pch = type(chapters) == "table" and chapters[start] or nil
                    guard(function()
                        ComicPlate.set_title(T(_("正在加载 %1"),
                            tostring((pch and (pch.title or pch.name)) or start)))
                    end)
                    Plog.dlog("comic_plate", "retitle index=%d cloud=%d", start, cloud)
                end
                guard(function()
                    self.meta_cache:updateShelfProgress(
                        book.bookUrl or book.name, start - 1, os.time(), chapters)
                end)
                if Autotest.enabled() then
                    Autotest.log("sync_open chapter=" .. tostring(cloud))
                end
            end
        end
        local chs = chapters
        if using_stale and chs and #chs > 0 then
            SHARED.services.bg_cache._bgFetchChapters(self, book, 1, 1)
        end
        local function openWith(list)
            if self._open_attempt_gen ~= attempt_gen then return end
            if not L.alive(scope) then return end
            local placeholder_only = not (list and #list > 0)
            if not placeholder_only then book._xread_empty_catalog = nil else
                book._xread_empty_catalog = true
                list = { { title = tostring(book.name or _("正文")), url = "" } }
                start = 1
                if Autotest.enabled() then Autotest.log("open_book empty_catalog placeholder=1") end
            end
            local st = placeholder_only and 1 or clamp_chapter(start)
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: chapters_ready=" .. autotest_now())
            end
            SHARED.services.prefetch._openChapterPrefetched(self, book, list, st)
        end
        if chs and #chs > 0 then
            openWith(chs)
            return
        end
        api._fetchChapterListAsync(self, book, function(list)
            if self._open_generation ~= open_gen or not L.alive(scope) then return end
            if list and #list > 0 then
                chapters = list
                api._adoptAltSource(self, book, scope)
            end
            SHARED.services.backend.runQuiet(self, function() openWith(list) end)
        end)
    end
    local open_login_done = false
    local function proceed()
        if not L.alive(scope) then return end
        if not cached_first and not open_login_done then
            local login_prompt = { box = nil, cancelled = false, handle = {} }
            cancelSlowFeedback(self); ProgressToast.close_if("open_book"); if plate_shown then guard(function() ComicPlate.close("login") end); plate_shown = false end
            local login_timeout_key = Timer.key_for(self, "open_book.login")
            local login_slow_key = Timer.key_for(self, "open_book.slow_login")
            local cleanup_entry
            local function closeLoginPrompt()
                local b = login_prompt.box
                login_prompt.box = nil
                if b then guard(function() b:close() end) end
            end
            local function detachLoginWaiter()
                Timer.cancel(login_timeout_key)
                Timer.cancel(login_slow_key)
                if type(login_prompt.handle.cancel) == "function" then
                    guard(function() login_prompt.handle.cancel() end)
                end
                if cleanup_entry and type(L.remove_cleanup) == "function" then
                    L.remove_cleanup(cleanup_entry)
                end
                cleanup_entry = nil
            end
            local function cancelLoginOpen(abort_book)
                if login_prompt.cancelled then return end
                login_prompt.cancelled = true
                detachLoginWaiter()
                closeLoginPrompt()
                if abort_book ~= false and self._open_generation == open_gen and L.alive(scope) then
                    api._cancelOpenBook(self)
                end
            end
            cleanup_entry = L.add_cleanup(scope, function()
                cleanup_entry = nil
                if login_prompt.cancelled then return end
                login_prompt.cancelled = true
                detachLoginWaiter()
                closeLoginPrompt()
            end)
            Timer.after(login_timeout_key, 15, function()
                if not login_prompt.cancelled then cancelLoginOpen(true) end
            end, scope)
            Timer.after(login_slow_key, OPEN_FEEDBACK_DELAY, function()
                if login_prompt.cancelled or login_prompt.box then return end
                if self._open_generation ~= open_gen or not L.alive(scope) then return end
                guard(function()
                    login_prompt.box = MessageBox.show{
                        title = _("操作提示"),
                        msg = _("正在登录…"),
                        sticky = true,
                        dismissable = false,
                        buttons = { { text = _("知道了"), bold = true } },
                        on_close = function() if login_prompt.box then login_prompt.box = nil end end,
                    }
                end)
            end, scope)
            SHARED.services.backend.ensureLoginAsync(self, function(ok_login)
                if login_prompt.cancelled then return end
                login_prompt.cancelled = true
                detachLoginWaiter()
                closeLoginPrompt()
                if self._open_generation ~= open_gen or not L.alive(scope) then return end
                if not ok_login then api._cancelOpenBook(self) return end
                open_login_done = true; scheduleSlowFeedback()
                proceed()
            end, { scope = scope, timeout = 15, cancel_handle = login_prompt.handle })
            return
        end
        if SHARED.services.book_settings.syncOnOpenEnabled(self) and not explicit then
            local _cloud_t0 = Perf.now_ms()
            local gate = self._open_cloud_gate
            if gate and gate.active then
                if self._open_e2e then self._open_e2e.sync_open = true end
                gate.t0_ms = _cloud_t0
                if not gate.kicked then
                    gate.kicked = true
                    awaitCloudChapterIndex(self, book, function(cloud)
                        if self._open_generation ~= open_gen or not L.alive(scope) then return end
                        if gate.resolved then return end
                        gate.resolved = true
                        gate.cloud = cloud
                        if self._open_e2e and gate.t0_ms then
                            self._open_e2e.cloud_ms = math.floor(Perf.now_ms() - gate.t0_ms)
                        end
                        if not (gate.active and gate.opened_local) then return end
                        if cloud ~= nil and cloud > gate.start then
                            gate.active = false
                            self._open_cloud_gate = nil
                            Plog.dlog("sync_open", "prepaint_takeover local=%d cloud=%d", gate.start, cloud)
                            SHARED.services.backend.runQuiet(self, function() gate.continueOpen(cloud, true) end)
                        else
                            Plog.dlog("sync_open", "cloud=%s local=%d use=false why=%s",
                                tostring(cloud), gate.start,
                                cloud and "local_not_older" or "no_cloud")
                        end
                    end, nil, scope)
                end
                if gate.resolved then
                    self._open_cloud_gate = nil
                    gate.active = false
                    local cloud = gate.cloud
                    SHARED.services.backend.runQuiet(self, function() continueOpen(cloud, true) end)
                    return
                end
                gate.opened_local = true
                SHARED.services.backend.runQuiet(self, function() continueOpen(nil, false) end)
                return
            end
            if self._open_e2e then self._open_e2e.sync_open = true end
            awaitCloudChapterIndex(self, book, function(cloud)
                if not L.alive(scope) then return end
                if self._open_e2e and _cloud_t0 then
                    self._open_e2e.cloud_ms = math.floor(Perf.now_ms() - _cloud_t0)
                end
                SHARED.services.backend.runQuiet(self, function() continueOpen(cloud, true) end)
            end, nil, scope)
            return
        elseif explicit then
            Plog.dlog("sync_open", "skip reason=explicit index=%d", explicit)
            if self._open_e2e then self._open_e2e.sync_open = false end
        else
            if self._open_e2e then self._open_e2e.sync_open = false end
        end
        SHARED.services.backend.runQuiet(self, function() continueOpen(nil, false) end)
    end
    if cached_first and chapters then
        if Autotest.enabled() then Autotest.log("openbook_quick cached_skip_login=1") end
        if SHARED.services.book_settings.syncOnOpenEnabled(self) and not explicit and book and book.bookUrl then
            self._open_cloud_gate = {
                active = true, opened_local = false, resolved = false, cloud = nil,
                start = start, continueOpen = continueOpen, now_ms = now_ms,
                deadline = now_ms() + CLOUD_WAIT_MS, t0_ms = nil,
            }
        end
        proceed()
        return
    end
    SHARED.services.backend.withBackend(self, proceed, {
        on_fail = function(reason)
            if not L.alive(scope) then return end
            api._cancelOpenBook(self)
            local probe_failed = tostring(reason or "") ~= ""
                and not tostring(reason):match("^E[A-Z]%d%d%d%d$")
            if probe_failed and chapters and #chapters > 0 and not isComic(book) then
                local ok_cat, err_cat = guard(function()
                    SHARED.services.catalog.showCatalog(self, book, chapters, start - 1, 1, nil, nil, {
                        back_label = _("返回"),
                    })
                end)
                if ok_cat then
                    Plog.dlog("open_book", "offline_catalog name=%s chapters=%d reason=%s",
                        tostring(book and book.name), #chapters, tostring(reason))
                else
                    Plog.dlogw("open_book", "offline_catalog_fail name=%s err=%s",
                        tostring(book and book.name), tostring(err_cat))
                end
            end
        end,
    })
end
api._closeSwitchOverlay = function(self)
    local overlay = self._switch_overlay
    if overlay then
        self._switch_overlay = nil
        guard(function() Repaint.close(overlay) end)
    end
end
end
return M
