-- xread/session/open_book.lua
local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.open_book")
local guard = Safe.safe
local Autotest, Plog, Perf, _, T, ffiutil = D.Autotest, D.Plog, D.Perf, D._, D.T, D.ffiutil
local Paths, ComicPlate, Repaint, SHARED, isComic, autotest_now = D.Paths, D.ComicPlate, D.Repaint, D.SHARED, D.isComic, D.autotest_now
local wallClock = D.wallClock
local Timer = require("xread.core.timer")
local Subproc = require("xread.core.subproc")
local M, api = { start = nil }, {}
local CLOUD_PROGRESS = { at = 0, map = nil, pending = nil }
local CLOUD_TTL_S = 60
local CLOUD_WAIT_MS = 1500
local now_ms = D.now_ms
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
local function cloudFinishPending(pending, map)
    if map then
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map = os.time(), map
    end
    if CLOUD_PROGRESS.pending == pending then CLOUD_PROGRESS.pending = nil end
    cloudResolveWaiters(pending, map)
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
    if CLOUD_PROGRESS.map and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then return end
    if CLOUD_PROGRESS.pending then return end
    if not Subproc.available() then return end
    local path = Subproc.tmpPath("cloud_progress")
    local pid = Subproc.start{
        path = path, log_tag = "cloud_progress",
        child = function() childCloudProgress(plugin, path) end,
    }
    if not pid then return end
    local pending = { pid = pid, path = path, t0 = os.time(), waiters = {} }
    CLOUD_PROGRESS.pending = pending
    local L = D.Lifecycle
    if scope and L and type(L.add_cleanup) == "function" then
        L.add_cleanup(scope, function()
            if CLOUD_PROGRESS.pending == pending then CLOUD_PROGRESS.pending = nil end; cloudResolveWaiters(pending, nil)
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
        on_result = function(text) cloudFinishPending(pending, parseCloudMap(text)) end,
        on_fail = function() cloudFinishPending(pending, nil) end,
    })
end
-- 等云端进度：缓存命中直接给结论；在途则挂 waiter，由上面的轮询回调；
-- 超时/失败给 nil（按本地进度开书，不弹错）。返回本书 1 基章节号或 nil。
local function awaitCloudChapterIndex(plugin, book, cb, wait_ms, scope)
    local url = tostring(book and book.bookUrl or "")
    if url == "" then cb(nil) return end
    if CLOUD_PROGRESS.map and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then
        cb(cloudIndexFor(CLOUD_PROGRESS.map, url))
        return
    end
    startCloudProgressFetch(plugin, scope)
    local pending = CLOUD_PROGRESS.pending
    if pending then
        pending.waiters[#pending.waiters + 1] = {
            url = url, cb = cb, deadline = now_ms() + (wait_ms or CLOUD_WAIT_MS),
        }
        return
    end
    -- 无 fork 的极老环境（或 fork 失败）：退回本线程同步拉一次，保持旧行为
    local ok, shelf = guard(function() return plugin.client:getBookshelf(1, { timeout = 4 }) end)
    if ok and type(shelf) == "table" then
        local map = {}
        for _i, b in ipairs(shelf) do
            local u = tostring(b.bookUrl or "")
            if u ~= "" then map[u] = tonumber(b.durChapterIndex) end
        end
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map = os.time(), map
        cb(cloudIndexFor(map, url))
    else
        cb(nil)
    end
end
function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()
    SHARED.services.open_book = api
api._cancelOpenBook = function(self)
    self._opening_book = false
    self._open_cloud_gate = nil
    guard(function() ComicPlate.close("cancel_open") end)
    local home = self._home_view
    if home and not home._miu_closed then
        SHARED.services.home_ticker.startHomeTicker(self, home)
        SHARED.services.cover._startCoverRetryLoop(self, home, function(b)
            guard(function() home:updateBook(tostring(b.bookUrl)) end)
        end)
    end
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
        if ok and type(list) == "table" and #list > 0 then
            guard(function() cache:putChapters(book, list) end)
        end
    end, false)
    if not (ok_fork and type(pid) == "number") then
        local list
        guard(function() list = client:getChapterList(book) end)
        if type(list) == "table" and #list > 0 then
            guard(function() cache:putChapters(book, list) end)
        end
        guard(cb, list)
        return
    end
    local tries = 0
    local entry = L.add_cleanup(scope, function()
        Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
        Safe.safe(function() ffiutil.isSubProcessDone(pid, false) end)
    end)
    local function stop(result) if entry then entry.done = true end guard(cb, result) return false end
    D.Poll.every(0.2, function()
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
--- 开书。
--- @param book 书架记录（带 durChapterIndex 等）
--- @param opts 可选：opts.index = 明确要开的 1 基章节号（调用方已定章节时传）
api.openBook = function(self, book, opts)
    local explicit = tonumber(opts and opts.index)
    if explicit and explicit < 1 then explicit = nil end
    -- 探活、云同步和开章预取，和第一下抢同一路网络，真机表现为「点书后更久没反应」。
    -- 8s 兜底复位已按代次隔离，这里只丢弃同一次开书窗口内的重复点击。
    if self._opening_book then
        Plog.dlog("open_book", "dedupe opening book=%s", tostring(book and book.name))
        return
    end
    Perf.begin("open_book")
    Perf.begin("first_frame")
    self._open_e2e = {}
    self._open_cloud_gate = nil
    -- 开书优先：先把「抢网络/抢 UI 线程」的后台任务全部停掉，再走网络取章节。
    -- 之前从书架点书慢，就是因为书架显示后还有一串目录预取、封面下载和
    -- health 心跳排队（都是同步阻塞请求），和开书互相等。
    self._opening_book = true
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    self._cover_generation = (self._cover_generation or 0) + 1
    SHARED.services.home_ticker.stopHomeTicker(self)
    SHARED.services.cover._stopCoverRetryLoop(self)
    -- 8s 兜底复位必须带代次：8s 内又点开第二本书时，
    -- 第一本的定时器会把第二本的守卫提前解除，导致后台任务插队抢网络。
    self._open_generation = (self._open_generation or 0) + 1
    local open_gen = self._open_generation
    local L = D.Lifecycle
    L.close_key("home", "open_book")
    local scope = L.open("book", "book")
    L.add_cleanup(scope, function()
        if self._open_generation ~= open_gen then return end
        self._opening_book = false
        self._open_cloud_gate = nil
        guard(function() ComicPlate.close("lifecycle_closed") end)
    end)
    -- （实测 10~36s），原来固定 8s 就放开，用户看不到反馈再点一次，就会起第二个
    -- fork 写同一个 .part → rename 冲突 → 这一话整包白下（真机日志已复现）。
    -- 这里每 2s 复查一次，最多 80s 硬上限，子进程一收就立刻放开。
    local function releaseOpenGuard(ticks)
        if self._open_generation ~= open_gen then return end
        local job = SHARED.tasks:get("_comic_open_fork")
        if job and job.pid then
            local alive = true
            guard(function() alive = not ffiutil.isSubProcessDone(job.pid, false) end)
            if alive and (ticks or 0) < 36 then
                Timer.after(Timer.key_for(self, "open_book.comic_guard"), 2,
                    function() releaseOpenGuard((ticks or 0) + 1) end, scope)
                return
            end
        end
        self._opening_book = false
    end
    Timer.after(Timer.key_for(self, "open_book.comic_guard"), 8, function() releaseOpenGuard(0) end, scope)
    -- 记住最后一次打开的书：首页「最近阅读」卡片实时指向它（写进设置，重启后仍生效）
    self._last_open_book_url = tostring((book and book.bookUrl) or "")
    if tostring(SHARED.services.settings_log.getSetting(self, "last_book_url") or "") ~= self._last_open_book_url then
        SHARED.services.settings_log.saveSetting(self, "last_book_url", self._last_open_book_url)
    end
    -- 目录：优先本地缓存。**过期也先用**——点书时为了目录新章节再等后端
    -- 重新抓一遍目录（几秒）是进书慢的主因；目录刷新改由后台静默补。
    local ttl = tonumber(SHARED.services.settings_log.getSetting(self, "catalog_ttl", "1800")) or 1800
    local chapters = self.meta_cache:getChapters(book, ttl)
    local using_stale = false
    if not chapters then
        chapters = self.meta_cache:getChapters(book, nil)
        using_stale = chapters ~= nil
    end
    local start = explicit or ((tonumber(book.durChapterIndex) or 0) + 1)
    if start < 1 then start = 1 end
    if chapters and start > #chapters then start = #chapters end
    -- 这一章正文是否已在本地：决定「点了就能开」还是「必须联网取」
    -- 序号命中的可能是目录刷新前的旧章，那种「已缓存」会让开书直接开错章。
    local _first_ch = type(chapters) == "table" and chapters[start] or nil
    local cached_first = self.chapter_cache:get(book, start, _first_ch and _first_ch.url) ~= nil
    -- 0.8.93：本地 CBZ 已就绪时走秒开，不显示全屏加载牌（夜间加载牌整屏刷新会闪白屏）。
    local function comicPackLocal(index)
        local ok_p, p = guard(function()
            return Paths.bookDir() .. "/" .. D.bookCacheStem(book) .. "_" .. tostring(index) .. ".cbz"
        end)
        if not ok_p or not p then return false end
        local ok_a, size = guard(function() return D.lfs.attributes(p, "size") end)
        return ok_a and (tonumber(size) or 0) > 0
    end
    local plate_shown = isComic(book) and not cached_first and not comicPackLocal(start)
    if plate_shown then
        guard(function()
            ComicPlate.show{
                key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(start),
                title = T(_("正在加载 %1"),
                    tostring((_first_ch and (_first_ch.title or _first_ch.name)) or _("正在打开"))),
                sub = tostring(book.name or ""),
                on_tap = function() SHARED.services.toolbar_ui._plateTapOpenMenu(self) end,
            }
        end)
        if Autotest.enabled() then
            Autotest.logf("open_book comic_plate_tap index=%d", start)
        end
    end
    Plog.dlog("open_book", "begin name=%s start=%d chapters=%s cached_first=%s stale_dir=%s",
        tostring(book and book.name), start, tostring(chapters and #chapters or 0),
        tostring(cached_first), tostring(using_stale))
    if self._open_e2e then
        self._open_e2e.cached_first = cached_first and true or false
        self._open_e2e.comic = isComic(book) and true or false
    end
    -- 等 openAtChapter 时缓存多半已命中，省掉同步 15s 等待。失败静默走原兜底。
    if not cached_first and chapters and not isComic(book) then
        if self._open_e2e then self._open_e2e.prefetch_ms = 0 end
        SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, start, true)
    end
    if SHARED.services.book_settings.syncOnOpenEnabled(self) and not explicit and book and book.bookUrl then
        startCloudProgressFetch(self, scope)
    end
    -- 云同步结论落定后的开书主体（cloud 为 1 基章节号或 nil）
    local function continueOpen(cloud, apply_cloud)
        if not L.alive(scope) then return end
        if apply_cloud then
            -- use=true 只表示「云端更靠后、要接管」，不再用 cloud ~= start 判断
            local newer = cloud ~= nil and cloud > start
            Plog.dlog("sync_open", "cloud=%s local=%d use=%s why=%s",
                tostring(cloud), start, tostring(newer),
                newer and "cloud_newer" or (cloud and "local_not_older" or "no_cloud"))
            if newer then
                local _old_start = start
                start = cloud
                book.durChapterIndex = cloud - 1
                if chapters and start > #chapters then start = #chapters end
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
                        book.bookUrl or book.name, cloud - 1, os.time(), chapters)
                end)
                if Autotest.enabled() then
                    Autotest.log("sync_open chapter=" .. tostring(cloud))
                end
            end
        end
        local chs = chapters
        if using_stale and chs and #chs > 0 then
            -- 用的旧目录：后台补一次新目录（refresh=1 让后端重抓），不挡这次开书
            SHARED.services.bg_cache._bgFetchChapters(self, book, 1, 1)
        end
        local function openWith(list)
            if not L.alive(scope) then return end
            if list and #list > 0 then book._xread_empty_catalog = nil else
                book._xread_empty_catalog = true
                list = { { title = tostring(book.name or _("正文")), url = "" } }
                if Autotest.enabled() then Autotest.log("open_book empty_catalog placeholder=1") end
            end
            local st = start
            if st < 1 then st = 1 end
            if st > #list then st = #list end
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: chapters_ready=" .. autotest_now())
            end
            -- openBook 开头已 fork 预取当前章；这里非阻塞等它落盘后再秒开。
            SHARED.services.prefetch._openChapterPrefetched(self, book, list, st)
        end
        if chs and #chs > 0 then
            openWith(chs)
            return
        end
        api._fetchChapterListAsync(self, book, function(list)
            if self._open_generation ~= open_gen or not L.alive(scope) then return end
            if list and #list > 0 then chapters = list end
            SHARED.services.backend.runQuiet(self, function() openWith(list) end)
        end)
    end
    local function proceed()
        if not L.alive(scope) then return end
        -- 已缓存首章本地直开：登录可能阻塞 1~3s，云端进度由子进程独立鉴权；未缓存仍先登录。
        if not cached_first then
            local login_ok = false
            SHARED.services.backend.runQuiet(self, function()
                login_ok = SHARED.services.backend.ensureLogin(self)
                if not login_ok then api._cancelOpenBook(self) end
            end)
            if not login_ok then return end
        end
        -- 进入同步：开书前主动拉一次云端进度，跟随其它设备读到的最新章。
        -- 失败/未开启时保持本地缓存位置，不影响开书。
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
                    -- 云端结论同步就绪（TTL 命中/同拍返回）：直接按结论开章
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
        -- 本地齐活：不探活、不等网络，直接开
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
    -- 需要联网：先 2.5s 探活。地址不通时立刻提示，不再让点书毫无反应地卡半分钟。
    SHARED.services.backend.withBackend(self, proceed, {
        on_fail = function(reason)
            if not L.alive(scope) then return end
            api._cancelOpenBook(self)
            local probe_failed = tostring(reason or "") ~= ""
                and not tostring(reason):match("^E[A-Z]%d%d%d%d$")
            if probe_failed and chapters and #chapters > 0 and not isComic(book) then
                local ok_cat, err_cat = guard(function()
                    -- 与阅读器内呼出的目录同款页面（左下「返回」，背后回书架），不另做一套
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
        -- 灰底残留要等下一次 full 才消失。统一走 Repaint.close（close 自带 full）。
        guard(function() Repaint.close(overlay) end)
    end
end
-- ---------- 文档打开（无缝换章） → xread/feature/feature_open_html.lua ----------
end
return M
