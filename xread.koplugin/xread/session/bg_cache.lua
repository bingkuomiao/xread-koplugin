-- xread/session/bg_cache.lua
local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.bg_cache")
local guard = Safe.safe
local Autotest, Plog, Perf, Poll, UIManager, logger = D.Autotest, D.Plog, D.Perf, D.Poll, D.UIManager, D.logger
local _, T, ffiutil, lfs, LocalUtil, Paths = D._, D.T, D.ffiutil, D.lfs, D.LocalUtil, D.Paths
local ComicLayout, ActivityStatus, SHARED, BG, pageChapterIndex, chapterTitleAgrees = D.ComicLayout, D.ActivityStatus, D.SHARED, D.BG, D.pageChapterIndex, D.chapterTitleAgrees
local chapterBlock, bookCacheStem, writeComicMark, isComic, fileSize, hotReload = D.chapterBlock, D.bookCacheStem, D.writeComicMark, D.isComic, D.fileSize, D.hotReload
local disableEndPopup, reapSubProcess, reapSubProcessAsync = D.disableEndPopup, D.reapSubProcess, D.reapSubProcessAsync
local wallClock = D.wallClock
local Timer = require("xread.core.timer")
local M = { start = nil }
function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR, api = Paths.bookDir(), {}
    local bgStep
    local startBg
    local BG_DIR_PREFETCH_MAX = 2
    -- 在途目录预取计数（原 main 的同名私有函数，随本段一起搬）
local function _bgDirPrefetchCount()
    local t = SHARED.runtime:get("bg_dir_pids")
    local n = 0
    if t then for _ in pairs(t) do n = n + 1 end end
    return n
end
local function cancelBgDirPrefetch(reason)
    local t = SHARED.runtime:get("bg_dir_pids")
    if not t then return 0 end
    local n = 0
    for pid in pairs(t) do
        n = n + 1
        Safe.safe(ffiutil.terminateSubProcess, pid)
        if reapSubProcessAsync then Safe.safe(reapSubProcessAsync, pid, 1) end
    end
    SHARED.runtime:set("bg_dir_pids", {})
    if n > 0 then Plog.dlog("prefetch_dir", "cancel n=%d reason=%s", n, tostring(reason)) end
    return n
end
SHARED.hooks:register("cancelBgDirPrefetch", "bg_cache", cancelBgDirPrefetch)
function api._bgFetchChapters(self, book, delay, refresh)
    -- 记下排队时的代次：开书/重建页面会 +1，排队的预取自动作废
    local gen = self._prefetch_generation or 0
    local scope = D.Lifecycle.current("home") or D.Lifecycle.current("book")
    SHARED.services.feedback.scheduleNetJob(self, delay, function()
        if scope and not scope.alive then return end
        if (self._prefetch_generation or 0) ~= gen then return end
        if SHARED.session:get("open_path") or self._opening_book then return end
        if not self.client.accessToken then return end
        -- 弹层正开着（更多/设置/账号等）时再确认一次
        if SHARED.services.feedback.uiHasOverlay(self) then return end
        if _bgDirPrefetchCount() >= BG_DIR_PREFETCH_MAX then
            Plog.dlogd("prefetch_dir", "skip book=%s reason=inflight", tostring(book and book.name))
            return
        end
        local backoff_key = tostring((book and (book.bookUrl or book.name)) or "")
        local backoff = SHARED.runtime:get("bg_dir_fail") or {}
        SHARED.runtime:set("bg_dir_fail", backoff)
        -- fork 子进程修改的 Lua 表不会回写父进程；用元数据目录里的失败标记
        -- 把退避截止时间带回父进程，避免封面/目录失败后本会话反复重 fork。
        local fail_marker = BOOK_DIR .. "/meta/.bgdir_fail_" .. D.XUtil.hash64(backoff_key)
        local mf = io.open(fail_marker, "r")
        if mf then
            local until_ts = tonumber((mf:read("*a") or ""):match("%d+")) or 0
            mf:close()
            if until_ts > os.time() then backoff[backoff_key] = until_ts
            else Safe.probe(os.remove, fail_marker) end
        end
        if (backoff[backoff_key] or 0) > os.time() then
            Plog.dlogd("prefetch_dir", "skip book=%s reason=backoff", tostring(book and book.name))
            return
        end
        local client, cache = self.client, self.meta_cache
        local b = book
        Safe.probe(os.remove, fail_marker)
        Perf.begin("prefetch_fork")
        local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
            -- 后台预取是「错峰补数据」，失败属正常（后端抖动/换源挂掉），
            -- 这里用静默 probe：失败只留一行摘要 + 退避，不写 [ERR] 与 traceback。
            local ok, chapters = Err.probe("misc", "prefetch_dir.get", function()
                return client:getChapterList(b, { refresh = refresh })
            end)
            local saved = ok and type(chapters) == "table" and #chapters > 0
            if saved then
                local ok_put = Err.probe("misc", "prefetch_dir.put", function()
                    cache:putChapters(b, chapters)
                end)
                saved = ok_put == true
            end
            if not saved then
                local until_ts = os.time() + 300
                if LocalUtil.writeAtomicFile then
                    LocalUtil.writeAtomicFile(fail_marker, tostring(until_ts))
                else
                    local f = io.open(fail_marker, "w")
                    if f then f:write(tostring(until_ts)); f:close() end
                end
                Plog.dlogw("prefetch_dir", "fail book=%s backoff=300s",
                    tostring(b and b.name))
            end
        end, false)
        Perf.finish("prefetch_fork")
        if not (ok_fork and type(pid) == "number") then
            logger.warn("xread prefetch fork failed:", tostring(pid))
            return
        end
        -- 非阻塞轮询；isSubProcessDone(pid,false) 内部 waitpid(WNOHANG)，
        -- 子进程一退出就顺手回收，不产生僵尸。失败无声，下次再补。
        SHARED.runtime:set("bg_dir_pids", SHARED.runtime:get("bg_dir_pids") or {})
        SHARED.runtime:get("bg_dir_pids")[pid] = book and tostring(book.name or "") or "?"
        local entry
        if scope and scope.alive then
            entry = { done = false, scope = scope, fn = function()
                if SHARED.runtime:get("bg_dir_pids") then SHARED.runtime:get("bg_dir_pids")[pid] = nil end
                Safe.safe(ffiutil.terminateSubProcess, pid)
                Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
            end }
            scope._cleanups = scope._cleanups or {}
            scope._cleanups[#scope._cleanups + 1] = entry
        end
        Poll.every(0.3, function()
            Perf.phase("prefetch_poll")
            if not ffiutil.isSubProcessDone(pid, false) then return true end
            local mf = io.open(fail_marker, "r")
            if mf then
                local until_ts = tonumber((mf:read("*a") or ""):match("%d+")) or 0
                mf:close()
                if until_ts > os.time() then backoff[backoff_key] = until_ts end
            end
            if entry then
                local e = entry
                entry = nil
                e.done = true
                local LC = D.Lifecycle
                if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(e) end
            end
            if SHARED.runtime:get("bg_dir_pids") then SHARED.runtime:get("bg_dir_pids")[pid] = nil end
            if Autotest.enabled() then
                Autotest.log("prefetch chapters done")
            end
            logger.info("xread prefetched chapters for", tostring(book.name))
            return false
        end, 0.3, scope)
    end)
end
local function scheduleBg(delay)
    local job = BG.job
    if not job then return end
    local L = D.Lifecycle
    local scope = L.current("book") or L.acquire("book", "book")
    job.scope = scope
    Timer.after("bg_cache.step", delay or 1.2, function() if BG.job == job then bgStep() end end, scope)
end
local function reloadCommitted(job, ui)
    local prev_doc, prev_txt = SHARED.session:get("doc_last"), SHARED.session:get("txt_size")
    local committed = false
    local function commit()
        if committed or job.path ~= SHARED.session:get("txt_path") then return end
        committed = true
        SHARED.session:set("doc_last", SHARED.session:get("file_last"))
        SHARED.session:set("txt_size", fileSize(job.path))
    end
    if not hotReload(ui, job.path, commit) then
        SHARED.session:set("doc_last", prev_doc)
        SHARED.session:set("txt_size", prev_txt)
        Plog.dlogw("bg_reload", "rollback reason=%s", "hotreload_false:" .. tostring(job.path))
        return false
    end
    Timer.after(Timer.key_for(job, "bg_cache.reload_check"), 1.5, function()
        if committed then return end
        SHARED.session:set("doc_last", prev_doc)
        SHARED.session:set("txt_size", prev_txt)
        Plog.dlogw("bg_reload", "rollback reason=%s", "reload_timeout:" .. tostring(job.path))
    end, Timer.book_scope())
    return true
end
local function stopBg(reason)
    local job = BG.job
    BG.job = nil
    SHARED.session:set("cache_visual", nil)
    -- 后台静默缓存也在顶部同步图标显示「缓存中」；结束即回落（带最短展示时长）。
    guard(function() ActivityStatus.clear() end)
    -- 阅读中后台缓存跑完也不能恢复「文档结束」动作：
    -- 否则读到本批末尾（3 章）时 KOReader 会执行原生结束动作，
    -- 真机表现为连续点下一页突然闪回书架/文件管理器。
    -- 只有真正退出书籍（onCloseDocument / closed book）才恢复。
    if not job then return end
    job.stopped = true
    if job._life_cleanup then
        local L = D.Lifecycle
        if L and type(L.remove_cleanup) == "function" then L.remove_cleanup(job._life_cleanup) end
        job._life_cleanup.done = true
        job._life_cleanup = nil
    end
    -- 收掉抓取子进程（若还在跑），并真正回收（waitpid）避免僵尸。
    -- 原来只调 terminateSubProcess 而不再 waitpid：SIGKILL 之后内核不会自动
    -- 回收，defunct 条目会一直挂到 KOReader 退出。
    if job.proc_pid then
        Safe.safe(reapSubProcess, job.proc_pid, true)
    end
    if job.progress_file then
        Safe.probe(os.remove, job.progress_file)
        Safe.probe(os.remove, job.progress_file .. ".tmp")
    end
    -- 注意：进度只按“用户实际打开的章”保存（openAtChapter 里写过一次），
    -- 这里不能写 end_index，否则只是后台多缓存了几章，进度就会被推到很后面。
    logger.info("xread bg cache stop:", tostring(reason or ""),
        "cached to chapter", tostring(job.end_index))
end
BG.stop_impl = stopBg   -- 0.6.287：句柄归 bg_state，本段负责注册实现
local function spawnWorker(job)
    local prog_file = job.path .. ".bgprog"
    -- 先写一版基线进度，避免子进程首章完成前主进程读到旧/空文件
    do
        local f = io.open(prog_file .. ".tmp", "w")
        local okw = f and f:write(string.format("next=%d ok=%d fail=%d end_index=%d",
            job.next, job.ok or 0, job.failed or 0, job.end_index or 0))
        local okc = f and f:close()
        if not (okw and okc and os.rename(prog_file .. ".tmp", prog_file)) then
            Safe.probe(os.remove, prog_file .. ".tmp")
        end
    end
    job.progress_file = prog_file
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        Safe.safe(job.cache.detachNotify, job.cache)
        local n_ok, n_fail, end_i = job.ok or 0, job.failed or 0, job.end_index or 0
        local function writeProg(next_i, done)
            local f = io.open(prog_file .. ".tmp", "w")
            if not f then return end
            local okw = f:write(string.format("next=%d ok=%d fail=%d end_index=%d %s",
                next_i, n_ok, n_fail, end_i, done and "DONE" or ""))
            local okc = f:close()
            if not (okw and okc and os.rename(prog_file .. ".tmp", prog_file)) then
                Safe.probe(os.remove, prog_file .. ".tmp")
            end
        end
        local i = job.next
        while i <= job.last do
            local ch = job.chapters[i]
            local okc, content = Safe.safe(job.client.getBookContent, job.client, ch, job.book)
            if okc and type(content) == "string" and content ~= "" then
                Safe.safe(job.cache.put, job.cache, job.book, i, content, D.XUtil.chapterUrl(ch))
                local f = io.open(job.path, "a")
                local wok, cok = false, false
                if f then wok = f:write(chapterBlock(ch.title or ("第" .. i .. "章"), content)); cok = f:close() end
                if wok and cok then
                    n_ok = n_ok + 1
                    end_i = i
                else
                    n_fail = n_fail + 1
                    logger.warn("xread bg worker chapter append failed:", i)
                end
            else
                n_fail = n_fail + 1
                logger.warn("xread bg worker chapter failed:", i, tostring(content))
            end
            i = i + 1
            writeProg(i, i > job.last)
        end
    end, false)
    if ok_fork and pid then
        job.proc_pid = pid
    else
        -- fork 不可用（极端环境）：降级为主进程逐章模式（老行为，会短暂阻塞 UI）
        job.proc_pid = nil
        logger.warn("xread bg worker fork failed:", tostring(pid))
    end
end
bgStep = function()
    local job = BG.job
    if not job then return end
    if job.stopped then BG.job = nil; return end
    -- 书还没真正打开：等一会儿；始终没打开就放弃
    if not SHARED.session:get("open_path") then
        job.waits = (job.waits or 0) + 1
        if job.waits > 15 then
            stopBg("reader never opened")
        else
            scheduleBg(2)
        end
        return
    end
    -- 用户已经退出这本书 / 换了别的书：立刻中断
    if SHARED.session:get("open_path") ~= job.path then
        stopBg("left book")
        return
    end
    if job.next > job.last then
        stopBg("done")
        return
    end
    -- fork 失败的降级路径：老逻辑主进程同步抓一章（会短暂阻塞 UI，但功能可用）
    if not job.proc_pid then
        local i = job.next
        local ch = job.chapters[i]
        SHARED.session:set("cache_visual", {
            book_url = job.book and job.book.bookUrl,
            active = i,
            last = job.last,
        })
        local ok, content = guard(function() return job.client:getBookContent(ch, job.book) end)
        if ok and content and content ~= "" then
            job.cache:put(job.book, i, content, D.XUtil.chapterUrl(ch))
            local f = io.open(job.path, "a")
            local wok, cok = false, false
            if f then wok = f:write(chapterBlock(ch.title or ("第" .. i .. "章"), content)); cok = f:close() end
            if not (wok and cok) then
                job.failed = (job.failed or 0) + 1
                logger.warn("xread bg cache chapter append failed:", i)
            else
                job.end_index = i
                -- 不要把计划内的后续章继续追加进同一个 HTML；直接结束本批，下一批重新开文件。
                if job.target_bytes and fileSize(job.path) >= job.target_bytes then
                    job.last = math.min(job.last, job.end_index)
                end
                SHARED.session:set("file_last", math.max(SHARED.session:get("file_last") or 0, job.end_index))
                job.ok = (job.ok or 0) + 1
            end
        else
            job.failed = (job.failed or 0) + 1
            logger.warn("xread bg cache chapter failed:", i, tostring(content))
        end
        job.next = i + 1
        job.progress_done = (job.ok or 0) + (job.failed or 0)
        if job.on_progress then Safe.safe(job.on_progress, job) end
        if job.want_reload then
            job.want_reload = false
            local ui = SHARED.runtime:get("ui")
            Timer.next_tick(function() reloadCommitted(job, ui) end, Timer.book_scope())
        end
        if job.next > job.last then
            if job.on_done then Safe.safe(job.on_done, job) end
            stopBg("done")
            return
        end
        scheduleBg(1.2)
        return
    end
    local changed, done = false, false
    if job.progress_file then
        local f = io.open(job.progress_file, "r")
        if f then
            local s = f:read("*a") or ""
            f:close()
            local next_i = tonumber(s:match("next=(%d+)"))
            local ok_n   = tonumber(s:match("ok=(%d+)"))
            local fail_n = tonumber(s:match("fail=(%d+)"))
            local end_i  = tonumber(s:match("end_index=(%d+)"))
            done = s:find("DONE", 1, true) ~= nil
            if ok_n and next_i then
                if ok_n ~= (job.ok or 0) or fail_n ~= (job.failed or 0) or (end_i or 0) ~= (job.end_index or 0) then
                    job.ok, job.failed = ok_n, fail_n
                    if end_i then
                        job.end_index = end_i
                        SHARED.session:set("file_last", math.max(SHARED.session:get("file_last") or 0, end_i))
                    end
                    changed = true
                end
                if next_i ~= (job.next or 0) then
                    job.next = next_i
                    changed = true
                end
            end
        end
    end
    SHARED.session:set("cache_visual", (job.next <= job.last) and {
        book_url = job.book and job.book.bookUrl,
        active = job.next,
        last = job.last,
    } or nil)
    if changed then
        job.progress_done = (job.ok or 0) + (job.failed or 0)
        if job.on_progress then Safe.safe(job.on_progress, job) end
        if (job.end_index or 0) >= (job.logged_at or 0) + 10 then
            job.logged_at = job.end_index
            logger.info("xread bg cache progress", tostring(job.end_index) .. "/" .. tostring(job.last),
                "ok=" .. tostring(job.ok or 0), "fail=" .. tostring(job.failed or 0))
        end
        Safe.safe(function() SHARED.hooks:call("catalog_cache_notify") end)
    end
    if job.want_reload and changed then
        job.want_reload = false
        local ui = SHARED.runtime:get("ui")
        Timer.next_tick(function() reloadCommitted(job, ui) end, Timer.book_scope())
    end
    if done or job.next > job.last then
        if job.on_done then Safe.safe(job.on_done, job) end
        stopBg("done")
        return
    end
    if ffiutil.isSubProcessDone(job.proc_pid, false) then
        job.restarts = (job.restarts or 0) + 1
        if job.restarts > 2 then
            stopBg("worker died")
            return
        end
        spawnWorker(job)
    end
    scheduleBg(1.2)
end
function startBg(job)
    local okcc, ComicCache = Safe.probe(require, "xread.cache.comic_cache")
    if okcc and ComicCache and ComicCache.pathIsComicPack(job and job.path) then
        logger.warn("xread bg cache refused: comic pack path", tostring(job and job.path))
        return false
    end
    stopBg("replaced")
    BG.job = job
    local L = D.Lifecycle
    local scope = L.current("book") or L.acquire("book", "book")
    job.scope = scope
    job._life_cleanup = L.add_cleanup(scope, function()
        if BG.job == job then stopBg("lifecycle_close") end
    end)
    logger.info("xread bg cache start", tostring(job.next) .. ".." .. tostring(job.last),
        "path=" .. tostring(job.path))
    job.ok = job.ok or 0
    job.failed = job.failed or 0
    SHARED.session:set("cache_visual", nil)
    disableEndPopup()
    guard(function() ActivityStatus.set(_("缓存中")) end)
    spawnWorker(job)
    scheduleBg(2.5)   -- 先让阅读器把书打开、首屏排好版
end
function api.startCacheMore(self, count)
    if BG.job and not BG.job.stopped then
        Plog.dlog("cache_more", "dedupe running")
        return false, _("正在缓存中")
    end
    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
    local path = SHARED.session:get("txt_path")
    if not book or not chapters or not path then
        return false, _("当前书无法缓存")
    end
    if isComic(book) then
        Plog.dlog("cache_more", "skip reason=comic book=%s", tostring(book.name))
        return false, _("漫画不支持按章缓存，请使用漫画预取")
    end
    local index = SHARED.session:get("index") or 1
    local cached = api.countCachedAhead(self, book, chapters, index)
    local from = index + cached
    if from > #chapters then
        return false, _("剩余章节已全部缓存")
    end
    local last = math.min(from + count - 1, #chapters)
    local total = last - from + 1
    Plog.dlog("cache_more", "begin from=%d to=%d count=%d", from, last, total)
    local panel = SHARED.runtime:get("panel")
    startBg{
        client = self.client,
        cache = self.chapter_cache,
        book = book,
        chapters = chapters,
        path = path,
        start_index = from,
        end_index = from - 1,
        next = from,
        last = last,
        manual = true,
        on_progress = function(job)
            if panel and SHARED.runtime:get("panel") == panel then
                panel:setCacheHint(T(_("缓存中 %1/%2"),
                    tostring(job.progress_done or 0), tostring(total)))
            end
        end,
        on_done = function()
            if panel and SHARED.runtime:get("panel") == panel then
                panel:setCacheHint(api.cacheHintText(self, book, chapters, index))
            end
        end,
    }
    return true
end
function api.cacheHintText(self, book, chapters, index)
    local memo = self._cache_hint_memo
    local key = tostring(book and (book.bookUrl or book.name) or "")
    local now = os.time()
    if memo and memo.key == key and math.abs((tonumber(index) or 0) - (memo.idx or 0)) <= 5
        and (now - (memo.at or 0)) <= 15 then
        return memo.text
    end
    local cached = api.countCachedAhead(self, book, chapters, index)
    local remain = #chapters - index + 1
    local comic = isComic(book)
    local unit = comic and _("话") or _("章")
    local text
    if cached >= remain then
        text = _("本地已全部缓存 · 点按同步整本到服务器")
    else
        text = T(_("本地已缓存 %1/%2 %3 · 点按同步整本到服务器"),
            tostring(cached), tostring(remain), unit)
    end
    self._cache_hint_memo = { key = key, idx = tonumber(index) or 0, at = now, text = text }
    return text
end
local COUNT_CACHED_MAX_SCAN = 500
local function primeComicSidecar(path, index, land)
    if not path then return end
    local page
    if land == "start" then
        page = 1
    else
        local cl = SHARED.session:get("comic_layout")
        if type(cl) == "table" and #cl > 0 then
            local ok, _sp, ep = guard(function() return ComicLayout.rangeOf(cl, index) end)
            if ok and tonumber(ep) then page = tonumber(ep) end
        end
    end
    if not page or page < 1 then
        local okcc, ComicCache = Safe.probe(require, "xread.cache.comic_cache")
        local okm, man = false, nil
        if okcc and ComicCache then
            okm, man = guard(function() return ComicCache.readMan(path) end)
        end
        local pages = okm and tonumber(man and (man.pages or man.total)) or nil
        if land ~= "start" and pages and pages >= 1 then page = pages end
    end
    if not page or page < 1 then return end
    local okds, DocSettings = Safe.probe(require, "docsettings")
    if not okds or not DocSettings then return end
    local ok2, ds = Safe.safe(DocSettings.open, DocSettings, path)
    if not (ok2 and ds and type(ds.data) == "table") then return end
    if tonumber(ds.data.last_page) == page then
        Plog.dlogd("comic_prime", "path=%s land=%s page=%d flush=skip",
            tostring(path:match("[^/\\]+$")), tostring(land), page)
        return
    end
    ds.data.last_page = page
    local ok3 = guard(function() ds:flush() end)
    Plog.dlogd("comic_prime", "path=%s land=%s page=%d flush=%s",
        tostring(path:match("[^/\\]+$")), tostring(land), page, tostring(ok3))
end
SHARED.hooks:register("primeComicSidecar", "bg_cache", primeComicSidecar)
local function comicPackPath(book, i)
    return BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. tostring(i) .. ".cbz"
end
function api.countCachedAhead(self, book, chapters, index)
    local n = 0
    local last = math.min(#chapters, index + COUNT_CACHED_MAX_SCAN - 1)
    local comic = isComic(book)
    if comic then
        local okcc, ComicCache = Safe.probe(require, "xread.cache.comic_cache")
        for i = index, last do
            local p = comicPackPath(book, i)
            local good
            if okcc and ComicCache then
                local ch = chapters and chapters[i]
                local url = D.XUtil.chapterUrl(ch) or ""
                good = ComicCache.packOk(p)
                    and ComicCache.identityOk(p, tostring(book.bookUrl or book.name or ""), url, i)
                    and (ComicCache.hasDone(p) or ComicCache.readMan(p) ~= nil)
            else
                good = (lfs.attributes(p, "mode") == "file")
            end
            if good then n = n + 1 else break end
        end
        return n
    end
    if not self.chapter_cache then return 0 end
    for i = index, last do
        local ch = chapters and chapters[i]
        local url = D.XUtil.chapterUrl(ch)
        if self.chapter_cache:has(book, i, url) then n = n + 1 else break end
    end
    return n
end
XRead.pageChapterIndex = pageChapterIndex
XRead.chapterTitleAgrees = chapterTitleAgrees
function api.setComicMode(self, book, on)
    book = book or SHARED.session:get("book")
    if type(book) ~= "table" then return false end
    if on then
        guard(function() writeComicMark(book, "manual") end)
    else
        guard(function() writeComicMark(book, "manual_novel") end)
        guard(function() SHARED.hooks:call("cancelComicPrefetch", "mode_switch") end)
        guard(function()
            local okcc, ComicCache = Safe.probe(require, "xread.cache.comic_cache")
            if okcc and ComicCache then
                local stem = tostring(bookCacheStem(book) or "")
                for _i, it in ipairs(ComicCache.issueFiles(BOOK_DIR, stem) or {}) do
                    ComicCache.removePack(it.path)
                end
                ComicCache.cleanParts(BOOK_DIR, stem, SHARED)
            end
        end)
    end
    if SHARED.session:get("book") then
        local a = tostring(SHARED.session:get("book").bookUrl or SHARED.session:get("book").name)
        local b = tostring(book.bookUrl or book.name)
        if a == b then SHARED.session:set("is_comic", on == true); SHARED.session:set("comic_layout", nil) end
    end
    guard(function() self.chapter_cache:remove(book) end)
    guard(function() Plog.dlog("comic_mark", "%s book=%s", on and "marked" or "cleared", tostring(book.name)) end)
    return true
end
function api.clearComicMark(self, book) return api.setComicMode(self, book, false) end
    SHARED.services.bg_cache = api
    BG.stop_impl = stopBg
    BG.start_impl = startBg
    M.stop = stopBg
end
return M
