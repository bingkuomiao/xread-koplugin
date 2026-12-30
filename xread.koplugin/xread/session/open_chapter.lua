local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.open_chapter")
local guard = Safe.safe
local Autotest, Plog, Perf, UIManager, _, T = D.Autotest, D.Plog, D.Perf, D.UIManager, D._, D.T
local ffiutil, lfs, XUtil, Paths, ComicPlate, MiuiUtil = D.ffiutil, D.lfs, D.XUtil, D.Paths, D.ComicPlate, D.MiuiUtil
local ProgressToast, SHARED, BG, pageChapterIndex, looksLikeComic, chapterHtmlHead = D.ProgressToast, D.SHARED, D.BG, D.pageChapterIndex, D.looksLikeComic, D.chapterHtmlHead
local chapterBlock, bookCacheStem, cleanupOldBatches, writeComicMark, isComic = D.chapterBlock, D.bookCacheStem, D.cleanupOldBatches, D.writeComicMark, D.isComic
local fileSize, hotReload, autotest_now = D.fileSize, D.hotReload, D.autotest_now
local wallClock = D.wallClock
local Timer = require("xread.core.timer")
local Trace = require("xread.core.trace")
local M, api = { start = nil }, {}
local function sameBook(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    local ka = tostring(a.bookUrl or a.name or "")
    return ka ~= "" and ka == tostring(b.bookUrl or b.name or "")
end
function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()
    SHARED.services.open_chapter = api
    local function startBg(job)
        local fn = BG.start_impl
        if fn then return fn(job) end
    end
api._beginChapterSwitch = function(self, book, chapters, index)
    local open_key = self._open_chapter_inflight
    local scope = D.Lifecycle.current("chapter")
    local token = {}
    self._chapter_switch_token = token
    self._chapter_switch_finish = nil
    local key = "chapter_switch"
    local title = type(chapters) == "table" and chapters[index] and chapters[index].title or nil
    local title_text = title and tostring(title) or ""
    local is_comic = isComic(book) and not book._xread_empty_catalog
    if is_comic then
        if Autotest.enabled() then
            Autotest.logf("chapter_switch_key=%s comic_skip_toast=1", tostring(index))
        end
        return function() end
    end
    local toast_book_key = tostring((book and (book.bookUrl or book.name)) or "")
    local toast_state_key = toast_book_key .. "#" .. tostring(index)
    local toast_delay = is_comic and 1.2 or 0.15
    local title_has_number = title_text:match("^第[0-9一二三四五六七八九十百千万零〇两]+[话章节回卷]") ~= nil
    local function switch_message()
        if is_comic then
            if title_text ~= "" then
                return T(_("正在加载 %1"), title_text)
            end
            return T(_("正在加载第 %1 话"), tostring(index))
        end
        if title_has_number then
            return T(_("正在加载 %1"), title_text)
        end
        local msg = T(_("正在加载第 %1 章"), tostring(index))
        if title_text ~= "" then
            msg = msg .. " · " .. title_text
        end
        return msg
    end
    local function finish()
        if self._chapter_switch_token ~= token then return end
        self._chapter_switch_token = nil
        if self._chapter_switch_finish == finish then self._chapter_switch_finish = nil end
        Timer.cancel(Timer.key_for(self, "open_chapter.switch_toast"))
        Timer.cancel(Timer.key_for(self, "open_chapter.switch_timeout"))
        ProgressToast.close_if(key)
        if self._open_chapter_inflight == open_key then self._open_chapter_inflight = nil end
        if Autotest.enabled() then Autotest.log("chapter_switch_finish") end
    end
    self._chapter_switch_finish = finish
    Timer.after(Timer.key_for(self, "open_chapter.switch_toast"), toast_delay, function()
        if self._chapter_switch_token ~= token then return end
        if ComicPlate.is_active() then return end   -- 0.6.233：加载牌在时不叠小卡
        if is_comic then
            local seen = SHARED.session:get("_chapter_switch_seen")
            if seen and seen[toast_state_key] then
                if Autotest.enabled() then
                    Autotest.logf("chapter_switch_text_skip key=%s", toast_state_key)
                end
                return
            end
            seen = seen or {}
            SHARED.session:set("_chapter_switch_seen", seen)
            seen[toast_state_key] = true
        end
        local msg = switch_message()
        ProgressToast.show(msg, {
            title = _("切换章节"),
            activity = _("加载中"),
            ack = true,
            key = key,
        })
        Plog.dlogd("chapter_switch", "progress index=%s", tostring(index))
        if Autotest.enabled() then
            Autotest.logf("chapter_switch_text=%s", msg)
            Autotest.log("chapter_switch_progress=1")
        end
    end, scope)
    Timer.after(Timer.key_for(self, "open_chapter.switch_timeout"), 12, function()
        if self._chapter_switch_token == token then
            Plog.dlogw("chapter_switch", "progress timeout index=%s", tostring(index))
            finish()
        end
    end, scope)
    return finish
end
api.openAtChapter = function(self, book, chapters, index, after_open, land)
    local _open_key = tostring((book and (book.bookUrl or book.name)) or "") .. "#" .. tostring(index)
    if self._open_chapter_inflight == _open_key then
        Plog.dlog("open_book", "dedupe chapter key=%s", _open_key)
        Perf.finish("open_book", "reason=dedupe")
        Perf.finish("first_frame", "reason=dedupe")
        if self._open_e2e then self._open_e2e = nil end
        return false
    end
    self._open_chapter_inflight = _open_key
    self._open_chapter_key, self._open_chapter_at = _open_key, wallClock()
    local snap_keys = { "book", "chapters", "index", "doc_first", "doc_last", "doc_path",
        "file_last", "txt_path", "txt_size", "open_path", "is_comic", "comic_layout" }
    local snap_values = {}
    for _i, k in ipairs(snap_keys) do snap_values[k] = SHARED.session:get(k) end
    self._open_session_snapshot = { values = snap_values, target = nil,
        had_book = snap_values.open_path ~= nil and snap_values.txt_path ~= nil }
    if SHARED.services.comic_landing then SHARED.services.comic_landing._cancelLanding(self, "reopen", false) end
    local L = D.Lifecycle
    local book_scope = L.current("book") or L.acquire("book", "book")
    L.close_key("chapter", "open_chapter")
    local scope = L.open("chapter", "chapter", book_scope)
    local _finish_switch = api._beginChapterSwitch(self, book, chapters, index)
    local function fail_switch(msg)
        if self._open_session_snapshot and not self._open_session_snapshot.target then self._open_session_snapshot = nil end
        _finish_switch()
        if SHARED.services.comic_landing then SHARED.services.comic_landing._cancelLanding(self, "open_fail", true) end
        guard(function() ProgressToast.close() end)
        SHARED.services.open_book._closeSwitchOverlay(self)
        if msg then SHARED.services.feedback.showInfo(self, msg) end
    end
    local _user_after_open = after_open
    self._page_prefetch_chapter, self._page_prefetch_last = nil, nil
    self._page_prefetch_next, self._page_prefetch_prev = false, false
    after_open = function()
        if not L.alive(scope) then return end
        _finish_switch()
        if _user_after_open then
            Err.safe("ui", "chapter.after_open", nil, _user_after_open)
        end
    end
    if land == "start" or land == "end" then
        local _base_after = after_open
        after_open = function()
            if _base_after then Safe.safe(_base_after) end
            if not L.alive(scope) then return end
            guard(function() SHARED.services.comic_landing._armComicLanding(self, index, land) end)
        end
    end
    SHARED.hooks:call("traceStart", book, index, land or "open")
    Perf.begin("open_at_chapter")
    Perf.mark("at_begin")
    Perf.finish("open_book")
    guard(function() SHARED.hooks:call("cancelBgDirPrefetch", "open_book") end)
    local same_book = sameBook(SHARED.session:get("book"), book)
    if not same_book then
SHARED.session:set("is_comic", nil); SHARED.session:set("comic_layout", nil)
    end
    if os.getenv("XREAD_DIAG") == "1" then
        local dch = type(chapters) == "table" and chapters[index] or nil
        print(string.format("[XREAD_DIAG] open_at index=%s total=%s title=%s has_url=%s cached=%s shared_path=%s",
            tostring(index), tostring(chapters and #chapters),
            tostring(dch and (dch.title or dch.name)),
            tostring(dch and (XUtil.chapterUrl(dch) ~= nil)),
            tostring(type(chapters) == "table" and self.chapter_cache:get(book, index) ~= nil),
            tostring(SHARED.session:get("txt_path"))))
    end
    local max_chapters = tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3
    if max_chapters < 1 then max_chapters = 1 end
    if max_chapters > 200 then max_chapters = 200 end
    if tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) ~= max_chapters then
        SHARED.services.settings_log.saveSetting(self, "max_chapters", tostring(max_chapters))
    end
    local target_kb = tonumber(SHARED.services.settings_log.getSetting(self, "batch_target_kb", "400")) or 400
    target_kb = math.max(150, math.min(800, target_kb))
    local target_bytes = target_kb * 1024
    local span = math.max(4, max_chapters)
    local hard_end = math.min(#chapters, index + span - 1)
    local byte_last = index - 1
    local bytes = 0
    local batch_texts = {}
    for i = index, hard_end do
        local ch_i = chapters[i]
        local text = self.chapter_cache:get(book, i, XUtil.chapterUrl(ch_i))
        if not text then break end
        batch_texts[i] = text
        bytes = bytes + #text + 64
        byte_last = i
        if bytes >= target_bytes then break end
    end
    local count_last = math.min(index + span - 1, #chapters)
    local last = math.min(#chapters, math.max(count_last, byte_last))
    local bg_last = last
    local raw, raw_ok = nil, false
    local cur_ch = type(chapters) == "table" and chapters[index] or nil
    local ph_skip = book._xread_empty_catalog == true
    if SHARED.tasks:get("_ph_skip_net") == index then
        ph_skip = true
        SHARED.tasks:set("prefetch", "_ph_skip_net", nil)
    end
    local cached_first = batch_texts[index] or self.chapter_cache:get(book, index, XUtil.chapterUrl(cur_ch))
    local content_src = (cached_first and cached_first ~= "") and "cache" or nil
    do
        local cbz_local = BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. tostring(index) .. ".cbz"
        local has_cbz = lfs.attributes(cbz_local, "mode") == "file"
        local novel_forced = D.LocalUtil.isNovelMode and D.LocalUtil.isNovelMode(book)
        if (has_cbz and not novel_forced) or (isComic(book) and not book._xread_empty_catalog) then
            Plog.dlog("comic_open", "fast_path index=%d reason=%s bytes=%d", index,
                has_cbz and "local_cbz" or "known_comic", fileSize(cbz_local))
            self._comic_prime_land = land
            return SHARED.services.comic_open.downloadAndOpen(self, book, chapters, index, after_open)
        end
    end
    local pre_intro_done = false
    if not book._xread_empty_catalog and (not cached_first or cached_first == "") and type(chapters) == "table" and chapters[index] then
        local pch = chapters[index]
        local ptitle = tostring(pch.title or "")
        local phas_url = XUtil.chapterUrl(pch) ~= nil
        local pre_intro_node = (not phas_url) or ptitle:find("序章", 1, true)
            or ptitle:find("楔子", 1, true) or ptitle:find("简介", 1, true)
            or ptitle:find("作品相关", 1, true)
        if pre_intro_node then
            local pintro = ""
            for _, key in ipairs({ "intro", "description", "desc", "summary",
                    "bookIntro", "introduction", "brief", "introText" }) do
                local s = tostring(book[key] or "")
                if s ~= "" then
                    local clean = MiuiUtil.intro_text(s)
                    if clean ~= "" then pintro = clean break end
                end
            end
            if pintro ~= "" then
                cached_first = pintro
                self.chapter_cache:put(book, index, pintro, XUtil.chapterUrl(cur_ch))
                pre_intro_done = true
                content_src = "intro"
                if Autotest.enabled() then
                    Autotest.logf("pre_intro fallback index=%s len=%d", tostring(index), #pintro)
                end
            end
        end
    end
    if not cached_first and not pre_intro_done and not ph_skip then
        local defer_ok = false
        guard(function()
            SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, index, true)
            local k = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
            defer_ok = SHARED.tasks:get("_prefetch_tasks") and SHARED.tasks:get("_prefetch_tasks")[k] ~= nil
        end)
        ph_skip = true
        Plog.dlogw("open_chapter", "defer_net index=%d reason=%s", index,
            defer_ok and "placeholder_first" or "no_sync_fallback")
    end
    if not cached_first and raw_ok then
        cached_first = self.client:toText(raw)
        if cached_first and cached_first ~= "" then
            self.chapter_cache:put(book, index, cached_first, XUtil.chapterUrl(cur_ch))
        end
    end
    if (not cached_first or cached_first == "") and type(chapters) == "table" and chapters[index] then
        local ch = chapters[index]
        local title = tostring(ch.title or "")
        local has_url = XUtil.chapterUrl(ch) ~= nil
        local is_intro_node = (not book._xread_empty_catalog) and ((not has_url) or index == 1
            or title:find("序章", 1, true) or title:find("楔子", 1, true)
            or title:find("简介", 1, true) or title:find("作品相关", 1, true))
        if is_intro_node then
            local intro = ""
            for _, key in ipairs({ "intro", "description", "desc", "summary",
                    "bookIntro", "introduction", "brief", "introText" }) do
                local s = tostring(book[key] or "")
                if s ~= "" then
                    local clean = MiuiUtil.intro_text(s)
                    if clean ~= "" then intro = clean break end
                end
            end
            if intro ~= "" then
                cached_first = intro
                self.chapter_cache:put(book, index, intro, XUtil.chapterUrl(cur_ch))
            elseif title ~= "" then
                cached_first = "　　（本章暂无内容）\n"
            end
            if Autotest.enabled() then
                Autotest.logf("intro fallback index=%s len=%d", tostring(index),
                    cached_first and #cached_first or 0)
            end
        end
    end
    if not cached_first or cached_first == "" then
        local ch = type(chapters) == "table" and chapters[index] or nil
        local title = ch and tostring(ch.title or ch.name or "") or ""
        local has_url = XUtil.chapterUrl(ch) ~= nil
        local fallback_title = title ~= "" and title or tostring(book.name or _("序章"))
        cached_first = "　　（正文没取到，可能是书源失效；可在工具栏「切换」换源后点「刷新」重试）\n"
        content_src = "placeholder"
        if Autotest.enabled() then
            Autotest.logf("final intro fallback index=%s title=%s", tostring(index), fallback_title)
        end
        if os.getenv("XREAD_DIAG") == "1" then
            print(string.format("[XREAD_DIAG] final_fallback index=%s title=%s has_url=%s len=%d",
                tostring(index), title, tostring(has_url), #cached_first))
        end
        Plog.dlogw("intro_fallback", "index=%s title=%s has_url=%s len=%d",
            tostring(index), title, tostring(has_url), #cached_first)
    end
    Perf.mark("at_content")
    local parts = {
        chapterHtmlHead(book.name or ""),
    }
    local contig_end = index - 1
    local first_text = batch_texts[index] or self.chapter_cache:get(book, index, XUtil.chapterUrl(cur_ch)); batch_texts[index] = nil
    if not first_text or first_text == "" then first_text = cached_first end
    if first_text and first_text ~= "" then
        parts[#parts + 1] = chapterBlock(
            chapters[index] and chapters[index].title or ("第" .. index .. "章"),
            tostring(first_text))
        contig_end = index
    end
    for i = index + 1, last do
        local ch_i = chapters[i]
        local text = batch_texts[i] or self.chapter_cache:get(book, i, XUtil.chapterUrl(ch_i)); batch_texts[i] = nil
        if not text then break end
        parts[#parts + 1] = chapterBlock(
            chapters[i] and chapters[i].title or ("第" .. i .. "章"), text)
        contig_end = i
    end
    if contig_end < index then
        fail_switch(_("正文获取失败，请稍后重试或切换书源"))
        SHARED.services.open_book._abortOpenAttempt(self)
        return
    end
    local path = BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. index .. ".html"
    if self._open_session_snapshot then self._open_session_snapshot.target = path end
    local f = io.open(path, "w")
    if not f then
        fail_switch(_("无法写入缓存文件"))
        SHARED.services.open_book._abortOpenAttempt(self)
        return
    end
    local wrote = f:write(table.concat(parts))
    f:close()
    if not wrote then
        Safe.probe(os.remove, path)
        fail_switch(_("写入缓存失败（可能磁盘已满）"))
        SHARED.services.open_book._abortOpenAttempt(self)
        return
    end
SHARED.session:set("book", book); SHARED.session:set("chapters", chapters); SHARED.session:set("index", index)
SHARED.session:set("doc_first", index); SHARED.session:set("doc_last", math.max(index, contig_end))
    SHARED.session:set("doc_path", path)
    Plog.dlog("open_range", "file=%s first=%d last=%d bytes=%s",
        tostring(path and path:match("[^/\\]+$")), index, contig_end, tostring(wrote))
    SHARED.session:set("file_last", math.max(index, contig_end))
SHARED.session:set("txt_path", path); SHARED.session:set("txt_size", fileSize(path))
    Plog.tlog("open.written", "path=%s src=%s chapters=%d..%d bytes=%d first_len=%d cost_ms=%d",
        tostring(path), tostring(content_src or "?"), index, math.max(index, contig_end),
        tonumber(SHARED.session:get("txt_size")) or 0, #tostring(cached_first or ""),
        math.floor(((Trace.open_trace_t0 and (wallClock() - Trace.open_trace_t0)) or 0) * 1000))
    Perf.mark("at_written")
    Perf.finish("open_at_chapter")
    if os.getenv("XREAD_AUTOTEST") == "opentime" then
        Autotest.log("opentime: html_written=" .. autotest_now())
    end
    Timer.after(Timer.key_for(self, "open_chapter.sync_report"), 0.5, function()
        local book_url = book.bookUrl or book.name
        local zero = math.max(0, index - 1)
        Plog.tlogd("sync.submit", "zero=%d via=open", zero)
        local client, meta_cache = self.client, self.meta_cache
        local forked = SHARED.services.feedback.spawnNetTask(self, function()
            guard(function() client:saveBookProgress(book, zero) end)
            guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
        end, function()
            guard(function() if meta_cache:orderDirty() then meta_cache:notifyOrderDirty() end end)
        end)
        if not forked then
            Plog.dlogw("sync_open_report", "skip reason=no_fork chapter=%d", index)
            guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
        end
    end, scope)
    local jump_to
    if Autotest.enabled() and not SHARED.session:get("_autotest_jump_done") then
        jump_to = tonumber(os.getenv("XREAD_AUTOTEST_JUMP") or "")
        if jump_to and jump_to > 0 then SHARED.session:set("_autotest_jump_done", true)end
    end
    local pending_bg_job
    if contig_end < bg_last then
        pending_bg_job = {
            client = self.client,
            cache = self.chapter_cache,
            book = book,
            chapters = chapters,
            path = path,
            start_index = index,
            end_index = contig_end,
            next = contig_end + 1,
            last = bg_last,
            target_bytes = target_bytes,
        }
    end
    if pending_bg_job or jump_to then
        local base_after_open = after_open
        after_open = function()
            if base_after_open then Safe.safe(base_after_open) end
            if not L.alive(scope) then return end
            local job = pending_bg_job
            pending_bg_job = nil
            if SHARED.session:get("txt_path") ~= path or not sameBook(SHARED.session:get("book"), book) then return end
            if job then guard(function() startBg(job) end) end
            if jump_to then
                Timer.after(Timer.key_for(self, "open_chapter.autotest_jump"), 0.8, function()
                    local _jt = XUtil.resolveReadableIndex(chapters, jump_to, 1) or jump_to
                    api.openAtChapter(self, book, chapters, _jt, nil, "start")
                end, scope)
            end
        end
    end
    SHARED.services.prefetch._precachePrevChapter(self, book, chapters, index)
    Timer.next_tick(function()
        local n, freed = cleanupOldBatches(book, index)
        if n > 0 then
            Plog.dlog("batch_cleanup", "kept=%d..%d removed=%d freed=%dKB",
                math.max(1, index - 1), index + 1, n, math.floor(freed / 1024))
        end
    end, scope)
    self._cover_generation = (self._cover_generation or 0) + 1
    SHARED.services.open_book._finishOpenAttempt(self)
    SHARED.services.open_html.open(self, path, after_open)
    if ph_skip then
        Plog.dlogw("placeholder_open", "index=%d path=%s", index, tostring(path))
        api._watchPlaceholderFill(self, book, chapters, index, path)
    end
end
api._watchPlaceholderFill = function(self, book, chapters, index, path, tries)
    local scope = D.Lifecycle.current("chapter")
    if not scope then return end
    if not tries then self._placeholder_watch_at = wallClock() end
    tries = (tries or 0) + 1
    local function stop_watch(reason)
        Plog.dlogw("placeholder_fill", "stop index=%s reason=%s tries=%d", tostring(index), reason, tries)
        self._open_chapter_key, self._open_chapter_at, self._placeholder_watch_at = nil, 0, nil
        guard(function() ProgressToast.close() end)
    end
    if tries > 16 then stop_watch("give_up"); return end
    if not sameBook(SHARED.session:get("book"), book) or SHARED.session:get("index") ~= index or SHARED.session:get("txt_path") ~= path then
        Plog.dlogd("placeholder_fill", "abandon index=%s user_left=1", tostring(index))
        self._placeholder_watch_at = nil
        return
    end
    local ch = chapters and chapters[index]
    local filled = self.chapter_cache:has(book, index, XUtil.chapterUrl(ch))
    local comic = (not filled) and isComic(book) and not book._xread_empty_catalog
    local waited = math.max(0, wallClock() - (self._placeholder_watch_at or wallClock()))
    if filled then Plog.dlog("placeholder_fill", "ok index=%d tries=%d wait=%.1fs", index, tries, waited)
    elseif comic then Plog.dlog("placeholder_fill", "comic_mark index=%d tries=%d wait=%.1fs", index, tries, waited) end
    if filled or comic then
        guard(function() ProgressToast.close() end)
        self._open_chapter_key, self._open_chapter_at = nil, 0
        self._placeholder_watch_at = nil
        api.openAtChapter(self, book, chapters, index, nil, "start")
        return
    end
    local key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
    local tasks = SHARED.tasks:get("_prefetch_tasks")
    local task = tasks and tasks[key]
    if task then
        local alive = task.pid and not ffiutil.isSubProcessDone(task.pid, false)
        if task.done or not alive then stop_watch(task.done and "task_done" or "task_exit"); return end
    elseif tries > 1 then stop_watch("no_task"); return end
    local FILL_DELAYS = {0.5, 1, 2, 4, 5}
    Timer.after(Timer.key_for(self, "open_chapter.placeholder_fill"), FILL_DELAYS[math.min(tries, #FILL_DELAYS)], function()
        api._watchPlaceholderFill(self, book, chapters, index, path, tries + 1)
    end, scope)
end
end
return M
