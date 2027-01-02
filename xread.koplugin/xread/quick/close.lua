local Autotest = require("xread.core.autotest")
local ComicPlate = require("xread.reader.comic_plate")
local Context = require("xread.core.context")
local Device = require("device")
local Err = require("xread.core.err")
local MessageBox = require("xread.panels.message_box")
local Plog = require("xread.core.plog")
local Repaint = require("xread.uikit.repaint")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local XUtil = require("xread.core.util")
local _ = require("gettext")
local logger = require("logger")
local Common = require("xread.quick.common")
local guard = Common.guard
local Turn = require("xread.quick.turn")
local TailPlan = require("xread.quick.tail_plan")
local Timer = require("xread.core.timer")
local Idle = package.loaded["xread.core.idle"] or require("xread.core." .. "idle")
local endOfBookTailPlan = TailPlan.endOfBookTailPlan
local M, api = {}, {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    SHARED.services.reader_close = api
    local BG = require("xread.core.bg_state")
    local stopBg = BG.stop
    local pageChapterIndex = env.pageChapterIndex
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local disableEndPopup = env.disableEndPopup
    local restoreEndPopup = env.restoreEndPopup
    local hotReload = env.hotReload
    local LocalUtil = env.LocalUtil
    local ReadingStats = env.Ctx and env.Ctx.ReadingStats
    local END_TURN_DEDUPE_SEC = Turn.DEDUPE_SEC
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end
    local function _clearDocSwitching(reason)
        if SHARED.tasks:get("doc_switching") then
            SHARED.tasks:set("open_flow", "doc_switching", nil)
            Plog.dlog("doc_switch", "clear reason=%s", tostring(reason))
        end
    end
    local function clearChapterTurn(reason)
        SHARED.tasks:set("chapter_turn", "_chapter_turning_gen", (tonumber(SHARED.tasks:get("_chapter_turning_gen")) or 0) + 1)
        for _, k in ipairs({ "_chapter_turning", "_chapter_turn_reason", "_end_turn_path", "_end_turn_target", "_end_turn_at" }) do
            SHARED.tasks:set("chapter_turn", k, nil)
        end
        Plog.dlog("chapter_turn", "clear reason=%s", tostring(reason))
    end
    local function progress_auth_epoch(self)
        local B = SHARED.services.backend
        return B and type(B.currentAuthEpoch) == "function" and B.currentAuthEpoch(self) or 0
    end
    local function progress_same_auth(self, epoch)
        return (tonumber(progress_auth_epoch(self)) or 0) == (tonumber(epoch) or -1)
    end
    local function stopActiveProgressUpload(self)
        local active = self._progress_upload_active
        self._progress_upload_active = nil
        if active and active.pid and LocalUtil and type(LocalUtil.reapSubProcessAsync) == "function" then
            guard(function() LocalUtil.reapSubProcessAsync(active.pid, 0, true) end)
        end
    end
    local startProgressUpload
    startProgressUpload = function(self)
        local pending = self._progress_upload_pending
        if not pending then return false end
        self._progress_upload_pending = nil
        if not progress_same_auth(self, pending.auth_epoch) then return false end
        local active = { pid = nil, seq = pending.seq, auth_epoch = pending.auth_epoch,
            after_upload = pending.after_upload }
        self._progress_upload_active = active
        local function done()
            if self._progress_upload_active ~= active then return end
            self._progress_upload_active = nil
            if type(active.after_upload) == "function" then guard(active.after_upload) end
            local nxt = self._progress_upload_pending
            if not nxt then return end
            if (tonumber(nxt.seq) or 0) >= (tonumber(active.seq) or 0) then
                startProgressUpload(self)
            else
                self._progress_upload_pending = nil
            end
        end
        local forked, pid = SHARED.services.feedback.spawnNetTask(self, function()
            guard(function() pending.client:saveBookProgress(pending.book, pending.zero) end)
        end, done, Timer.app_scope())
        if not forked then
            self._progress_upload_active = nil
            return false
        end
        active.pid = pid
        return true
    end
    api._queueProgressUpload = function(self, payload)
        if type(payload) ~= "table" then return false end
        if self._progress_upload_active
            and not progress_same_auth(self, self._progress_upload_active.auth_epoch) then
            stopActiveProgressUpload(self)
        end
        local cur = self._progress_upload_pending
        if cur and (tonumber(payload.seq) or 0) < (tonumber(cur.seq) or 0) then return true end
        if cur and type(cur.after_upload) == "function" then guard(cur.after_upload) end
        self._progress_upload_pending = payload
        if self._progress_upload_active then return true end
        return startProgressUpload(self)
    end
    api._clearProgressUpload = function(self)
        self._progress_upload_pending = nil
        stopActiveProgressUpload(self)
    end
    api.releaseReadingState = function(self, reason, force)
        if not force and (SHARED.session:get("open_path") or (Context.current(self) and Context.current(self).document)) then return false end
        self._opening_book, self._opening_book_key = false, nil
        self._open_cloud_gate, self._open_chapter_inflight = nil, nil
        self._open_chapter_key, self._open_chapter_at = nil, 0
        self._prefetch_chapter_key, self._prefetch_chapter_at = nil, 0
        self._open_gen = (self._open_gen or 0) + 1
        clearChapterTurn(reason)
        if SHARED.services.comic_landing then guard(function() SHARED.services.comic_landing._cancelLanding(self, "release", false) end) end
        local LC = SHARED.services.lifecycle
        if LC then
            LC.close_key("open_html", "release:" .. tostring(reason))
            LC.close_key("chapter", "release:" .. tostring(reason))
            LC.close_key("book", "release:" .. tostring(reason))
        end
        local had_book = SHARED.session:get("book") ~= nil
        self._comic_open_ctx = nil
        guard(function() ComicPlate.close("release") end)
        SHARED.session:clear(reason)
        if had_book then
            Plog.dlog("state_release", "reason=%s", tostring(reason or ""))
            if Autotest.enabled() then
                Autotest.log("state_release reason=" .. tostring(reason or ""))
            end
        end
        return true
    end
    function XRead:onCloseDocument()
        if SHARED.session:get("reloading") then return end
        Timer.cancel("quick.footer_guard")
        local read_elapsed = 0
        if SHARED.session:get("read_start") and SHARED.session:get("book") then
            local elapsed = os.time() - SHARED.session:get("read_start")
            read_elapsed = math.max(0, elapsed)
            SHARED.session:set("read_start", nil)
            if elapsed > 0 and elapsed < 12 * 3600 then
                local stat_name = SHARED.session:get("book").title or SHARED.session:get("book").name
                if type(stat_name) == "string" and stat_name:match("^%x+$") and #stat_name >= 12 then
                    stat_name = nil
                end
                if stat_name and stat_name ~= "" then
                    guard(function() ReadingStats.record(stat_name, elapsed) end)
                end
            end
        end
        if SHARED.runtime:get("panel") then
            local panel = SHARED.runtime:get("panel")
            SHARED.runtime:set("panel", nil)
            Repaint.close(panel)   -- 0.6.133：整屏压暗层，纯关闭需 full
        end
        local doc = Context.current(self) and Context.current(self).document
        local path = (doc and doc.file) or (self.document and self.document.file)
        SHARED.services.reader_footer._restoreReaderFooter(self)
        if not path then
            restoreEndPopup()
            if not SHARED.tasks:get("doc_switching") then
                api.releaseReadingState(self, "close_book_nopath", true)
            end
            return
        end
        local active_path = SHARED.session:get("txt_path")
        if active_path and active_path ~= path then return end
        if SHARED.session:get("open_path") == path then
            SHARED.session:set("open_path", nil)
        end
        if SHARED.runtime:get("ui") and SHARED.runtime:get("ui").document and SHARED.runtime:get("ui").document.file == path then
            Context.clear_ui(SHARED.runtime:get("ui"))
        end
        local closing_comic = SHARED.session:get("is_comic") and true or false
        if SHARED.session:get("txt_path") == path then
            Plog.dlog("close_book", "file=%s chapter=%s/%s switching=%s read=%ss",
                tostring(path:match("[^/\\]+$") or path), tostring(SHARED.session:get("index")),
                tostring(SHARED.session:get("chapters") and #SHARED.session:get("chapters")),
                tostring(SHARED.tasks:get("doc_switching") or false),
                tostring(read_elapsed))
            SHARED.services.book_settings.uploadProgressOnExit(self)
            if not SHARED.tasks:get("doc_switching") then api._commitReadProgress(self) end
            SHARED.session:set("txt_path", nil)
            SHARED.session:set("txt_size", nil)
            if not SHARED.tasks:get("doc_switching") then
SHARED.session:set("is_comic", nil); SHARED.session:set("comic_layout", nil)
            end
            restoreEndPopup()
            if BG.job and BG.job.path == path then stopBg("closed book") end
            if not SHARED.tasks:get("doc_switching") and SHARED.session:get("book") then
                guard(function() SHARED.hooks:call("cancelComicPrefetch", "close_book") end)
                local cc = self.chapter_cache
                local idx = tonumber(SHARED.session:get("index")) or tonumber(SHARED.session:get("doc_first"))
                local trim_book = SHARED.session:get("book")
                local trim_comic = closing_comic
                if cc and trim_book then
                    local max_ch = math.max(20, tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3)
                    local ttl_days = tonumber(SHARED.services.settings_log.getSetting(self, "chapter_ttl_days", 30)) or 30
                    local ttl_sec = ttl_days > 0 and (ttl_days * 86400) or 0
                    local cache_mb = tonumber(SHARED.services.settings_log.getSetting(self, "chapter_cache_mb", 64)) or 64
                    -- 按书隔离空闲清理 key：连续开关多本书时，固定 key 会让后一次 Idle.schedule 覆盖前一本的章节裁剪。
                    local trim_key = tostring(trim_book.bookUrl or trim_book.name or "")
                    Idle.schedule("cache.close_trim#" .. trim_key, function()
                        guard(function() cc:touch(trim_book) end)
                        if idx then guard(function() cc:trimBook(trim_book, idx, max_ch) end) end
                        guard(function() cc:gcSoon(cache_mb, nil, ttl_sec) end)
                        local cov = self.cover_cache
                        if cov and cov.trim then guard(function() cov:trim(32) end) end
                        if trim_comic then
                            guard(function() SHARED.services.comic_open.scheduleTrim(self, trim_book, idx, true) end)
                        end
                    end, { quiet = 1, max_wait = 8 })
                end
            end
        end
        if closing_comic and not SHARED.tasks:get("doc_switching") then
            local cleared = guard(function()
                require("document/doccache"):clear()
                collectgarbage("collect")
                collectgarbage("collect")
            end)
            Plog.dlog("close_book", "doccache_clear ok=%s", tostring(cleared))
        end
        if not SHARED.tasks:get("doc_switching") then
            api.releaseReadingState(self, "close_book", true)
        end
    end
    local function _endBookWaitToast(self)
        local now = os.time()
        if (self._end_wait_toast_at or 0) >= now then return end
        self._end_wait_toast_at = now
        local unit = SHARED.session:get("is_comic") and _("话") or _("章")
        guard(function() MessageBox.toast(T(_("正在加载下一%1…"), unit), 2.5) end)
    end
    function XRead:onEndOfBook()
        local doc = Context.current(self).document
        if not doc or not doc.file then return end
        local path = doc.file
        if SHARED.session:get("txt_path") ~= path then return end
        disableEndPopup()
        if SHARED.session:get("reloading") then
            Plog.dlog("end_of_book", "wait_reloading")
            return true
        end
        local size = fileSize(path)
        logger.dbg("xread EndOfBook", path, "size", tostring(size), "loaded", tostring(SHARED.session:get("txt_size")))
        local last_ch = math.max(tonumber(SHARED.session:get("doc_last")) or 0, tonumber(SHARED.session:get("index")) or 0)
        local total_ch = type(SHARED.session:get("chapters")) == "table" and #SHARED.session:get("chapters") or 0
        Plog.dlog("end_of_book", "doc_last=%s total=%s comic=%s size=%s",
            tostring(SHARED.session:get("doc_last")), tostring(total_ch),
            tostring(SHARED.session:get("is_comic") or false), tostring(size))
        local next_readable = (total_ch > 0 and last_ch < total_ch)
            and XUtil.resolveReadableIndex(SHARED.session:get("chapters"), last_ch + 1, 1) or nil
        if next_readable then
            local target = next_readable
            local pend_path = SHARED.tasks:get("_end_turn_path")
            local pend_target = tonumber(SHARED.tasks:get("_end_turn_target"))
            local pend_at = tonumber(SHARED.tasks:get("_end_turn_at")) or 0
            if pend_path == path and pend_target == tonumber(target)
                and SHARED.tasks:get("_chapter_turning")
                and (os.time() - pend_at) < END_TURN_DEDUPE_SEC then
                Plog.dlog("end_of_book", "dedupe_pending target=%s age=%ds",
                    tostring(target), os.time() - pend_at)
                _endBookWaitToast(self)
                return true
            end
        end
        if SHARED.tasks:get("_chapter_turning") then
            Plog.dlog("end_of_book", "wait_turning reason=%s file=%s",
                tostring(SHARED.tasks:get("_chapter_turn_reason")),
                tostring(tostring(path):match("[^/\\]+$")))
            _endBookWaitToast(self)
            return true
        end
        if next_readable then
            local target = next_readable
            SHARED.tasks:set("chapter_turn", "_end_turn_path", path); SHARED.tasks:set("chapter_turn", "_end_turn_target", target); SHARED.tasks:set("chapter_turn", "_end_turn_at", os.time())
            _beginChapterTurn("end_of_book")   -- onReaderReady 后由落点状态机收口解锁
            if Autotest.enabled() then
                Autotest.logf("end_of_book incremental from=%s to=%s total=%s",
                    tostring(last_ch), tostring(target), tostring(total_ch))
            end
            Plog.dlogd("end_of_book", "incremental_open from=%d to=%d bytes=%d",
                last_ch, target, tonumber(size) or 0)
            Timer.next_tick(function()
                SHARED.services.backend.runQuiet(self, function()
                    SHARED.services.prefetch._openChapterPrefetched(self, SHARED.session:get("book"), SHARED.session:get("chapters"), target, nil, "start")
                end)
            end, Timer.app_scope())
            return true
        end
        if SHARED.session:get("txt_size") and size > SHARED.session:get("txt_size") + 512 then
            local prev_txt_size = SHARED.session:get("txt_size")
            local doc_end = tonumber(SHARED.session:get("doc_last")) or 0
            local file_end = tonumber(SHARED.session:get("file_last")) or 0
            local plan = endOfBookTailPlan(doc_end, file_end, total_ch, SHARED.session:get("chapters"))
            if Autotest.enabled() then
                Autotest.logf("end_of_book plan=%s doc=%s file=%s total=%s",
                    plan, tostring(doc_end), tostring(file_end), tostring(total_ch))
            end
            if plan == "incremental" then
                local tail = XUtil.resolveReadableIndex(SHARED.session:get("chapters"), doc_end + 1, 1)
                if tail then
                    SHARED.tasks:set("chapter_turn", "_end_turn_path", path); SHARED.tasks:set("chapter_turn", "_end_turn_target", tail); SHARED.tasks:set("chapter_turn", "_end_turn_at", os.time())
                    _beginChapterTurn("end_of_book_tail")
                    Plog.dlog("end_of_book", "tail_incremental from=%s to=%s files=%s..%s",
                        tostring(doc_end), tostring(tail), tostring(doc_end), tostring(file_end))
                    Timer.next_tick(function()
                        SHARED.services.backend.runQuiet(self, function()
                            SHARED.services.prefetch._openChapterPrefetched(self, SHARED.session:get("book"), SHARED.session:get("chapters"), tail, nil, "start")
                        end)
                    end, Timer.app_scope())
                    return true
                end
            end
            if plan == "reload" then
                local prev_doc = SHARED.session:get("doc_last")
                Timer.next_tick(function()
                    local t0 = os.clock()
                    local committed = false
                    local function commit()
                        if committed then return end
                        committed = true
                        SHARED.session:set("doc_last", file_end)
                        SHARED.session:set("txt_size", size)
                    end
                    hotReload(Context.current(self), path, commit)
                    Timer.fire("quick.close", 1.5, function()
                        if committed then
                            if self.dlogd then
                                Plog.dlogd("end_of_book", "hot_reload cost=%.3fs bytes=%d chapters=%d..%d",
                                    os.clock() - t0, tonumber(size) or 0,
                                    tonumber(SHARED.session:get("doc_first")) or 0, tonumber(SHARED.session:get("doc_last")) or 0)
                            end
                            return
                        end
                        SHARED.session:set("doc_last", prev_doc)
                        SHARED.session:set("txt_size", prev_txt_size)
                        Plog.dlog("end_of_book", "reload_failed_rollback doc=%s txt=%s",
                            tostring(prev_doc), tostring(prev_txt_size))
                    end, Timer.app_scope())
                end, Timer.app_scope())
                return true
            end
            Plog.dlog("end_of_book", "skip_reload files=%s doc=%s total=%s",
                tostring(file_end), tostring(doc_end), tostring(total_ch))
            return true
        end
        local job = BG.job
        if job and job.path == path and job.next <= job.last then
            job.want_reload = true
            logger.info("xread end of book, waiting for next chunks")
            return true
        end
        if self._end_notified_path ~= path then
            self._end_notified_path = path
            Timer.next_tick(function()
                guard(function()
                    SHARED.services.feedback.showInfo(self, _("已到本书最后一章"))
                end)
            end, Timer.app_scope())
        end
        logger.info("xread end of book, no more chunks; swallow end action")
        return true
    end
    api._commitReadProgress = function(self, opts)
        if not SHARED.session:get("book") or SHARED.tasks:get("doc_switching") then return nil end
        local cur_book = SHARED.session:get("book")
        if type(cur_book) == "table" and cur_book._xread_empty_catalog then return nil end
        local idx = tonumber(SHARED.session:get("index")) or 1
        local ui = Context.current(self)
        local doc_path = SHARED.session:get("txt_path")
        local doc_ok = ui and ui.document and (not doc_path or ui.document.file == doc_path)
        local open_gen = self._open_gen or 0
        if doc_ok and type(SHARED.session:get("chapters")) == "table" and #SHARED.session:get("chapters") > 0 then
            local pageno
            guard(function()
                pageno = ui.document.getCurrentPage and ui.document:getCurrentPage()
            end)
            if pageno then
                local pos = pageChapterIndex(ui, pageno, SHARED.session:get("chapters"),
                    SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
                if tonumber(pos) and tonumber(pos) >= 1 then idx = tonumber(pos) end
            end
        end
        if idx < 1 then idx = 1 end
        SHARED.session:set("index", idx)
        local bk = SHARED.session:get("book"); local chapters = SHARED.session:get("chapters")
        local prev_dur = tonumber(bk.durChapterIndex)
        local chapter_changed = (idx - 1) ~= prev_dur
        if chapter_changed then bk.durChapterPos = 0 end
        bk.durChapterIndex = idx - 1
        local ch_now = type(chapters) == "table" and chapters[idx] or nil
        local ch_title = type(ch_now) == "table" and tostring(ch_now.title or ch_now.name or "") or ""
        if ch_title ~= "" then
            bk.durChapterTitle = ch_title
        elseif chapter_changed then
            bk.durChapterTitle = nil
        end
        local url = tostring(bk.bookUrl or bk.name or "")
        local sig = url .. "#" .. tostring(idx) .. "#" .. tostring(open_gen)
        local need_upload = opts and opts.upload == true
        if self._progress_commit_sig ~= sig then
            local commit_seq = (self._progress_commit_seq or 0) + 1
            self._progress_commit_seq = commit_seq
            self._progress_commit_sig, self._progress_uploaded_sig = sig, nil
            if url ~= "" and self.meta_cache then
                guard(function()
                    self.meta_cache:updateShelfProgress(url, idx - 1, os.time(), chapters)
                end)
            end
        end
        if not need_upload or self._progress_uploaded_sig == sig then return idx end
        local commit_seq = self._progress_commit_seq
        if url ~= "" and self.client and self.client.accessToken then
            local client, zero, mark = self.client, idx - 1, url .. "#" .. tostring(idx)
            local after_upload = opts and opts.after_upload
            local queued = api._queueProgressUpload(self, {
                client = client, book = bk, zero = zero, sig = sig, seq = commit_seq,
                auth_epoch = progress_auth_epoch(self), after_upload = after_upload,
            })
            if queued then
                self._progress_uploaded_sig = sig
                self._auto_synced_mark = mark
                if Autotest.enabled() then Autotest.log("auto_sync close idx=" .. tostring(idx)) end
            end
        end
        return idx
    end
    local function protectFmBase(fm)
        if not fm or fm._xread_flash_guard then return end
        fm._xread_flash_guard = true
        local tb = fm.title_bar
        if type(tb) ~= "table" then return end
        for _i, key in ipairs({ "left_button", "right_button" }) do
            local b = tb[key]
            if type(b) == "table" then b.allow_flash = false end
        end
    end
    local function reassertHomeAboveFm(view)
        if not (view and not view._miu_closed and UIManager:isWidgetShown(view)) then return end
        local FM
        guard(function() FM = require("apps/filemanager/filemanager") end)
        local fm = FM and FM.instance
        if not (fm and UIManager:isWidgetShown(fm)) then return end
        local stack, hi, fi = UIManager._window_stack or {}, nil, nil
        for i = 1, #stack do
            local w = stack[i] and stack[i].widget
            if w == view then hi = i elseif w == fm then fi = i end
        end
        if fi and (not hi or fi > hi) then guard(function() view:raise_window(true) end) end
    end
    local function ensureFileManagerBase(ui, file)
        local FM
        guard(function() FM = require("apps/filemanager/filemanager") end)
        if not FM then return nil, false, "no_module" end
        if FM.instance then
            protectFmBase(FM.instance)
            return FM.instance, UIManager:isWidgetShown(FM.instance) and true or false, "reused"
        end
        local action = "showFileManager"
        if ui and type(ui.showFileManager) == "function" then
            guard(function() ui:showFileManager(file) end)
        else
            action = "showFiles"
            guard(function() FM:showFiles(file) end)
        end
        protectFmBase(FM.instance)
        return FM.instance,
            (FM.instance and UIManager:isWidgetShown(FM.instance)) and true or false,
            action
    end
    api.closeBookToShelf = function(self)
        if Autotest.enabled() then
            Autotest.log("close_book_to_shelf done")
        end
        SHARED.session:set("local_reading", nil)
        self._comic_open_ctx = nil
        _clearDocSwitching("shelf")
        api._commitReadProgress(self)
        local cache_ops = SHARED.services.cache_ops
        if cache_ops and type(cache_ops.wasShelfEmptiedByRemove) == "function"
            and cache_ops.wasShelfEmptiedByRemove(self) then
            local books = self.meta_cache and self.meta_cache:getShelf(nil) or nil
            if type(books) ~= "table" or #books == 0 then
                Plog.dlog("close", "close_shelf_empty_after_remove")
                return api.closeBookToHome(self, true)
            end
        end
        local ui = Context.current(self)
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        Timer.next_tick(function()
            local doc_file
            if ui and ui.document then
                doc_file = ui.document.file
                if ui.onClose then
                    guard(function() ui:onClose(false) end)
                elseif ui.onHome then
                    guard(function() ui:onHome() end)
                end
            end
            ensureFileManagerBase(ui, doc_file)
            local fm = SHARED.runtime:get("fm")
            if fm and fm.openShelf then
                guard(function() local open = fm.openShelf; open(fm) end)
            else
                guard(function() SHARED.services.shelf.openShelf(self) end)
            end
        end, Timer.app_scope())
    end
    api.closeBookToHome = function(self, direct)
        local was_local = SHARED.session:get("local_reading") ~= nil
        SHARED.session:set("local_reading", nil)
        if not was_local and not direct and SHARED.runtime:get("shelf_view") and not SHARED.runtime:get("shelf_view")._miu_closed
            and UIManager:isWidgetShown(SHARED.runtime:get("shelf_view")) then
            Plog.dlog("home_return", "skip_home book_from_shelf=1")
            return api.closeBookToShelf(self)
        end
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        self._comic_open_ctx = nil
        local function do_return_home()
            local ui = Context.current(self)
            SHARED.services.home_ticker.stopHomeTicker(self)
            local home_before = (SHARED.services.home.liveView and SHARED.services.home.liveView(self))
                or self._home_view
            local home_before_shown = home_before and not home_before._miu_closed
                and UIManager:isWidgetShown(home_before) or false
            _clearDocSwitching("home")
            api._commitReadProgress(self)
            local co = SHARED.services.cache_ops
            local empty_shelf = co and type(co.wasShelfEmptiedByRemove) == "function"
                and co.wasShelfEmptiedByRemove(self) or false
            if empty_shelf then
                local books = self.meta_cache and self.meta_cache:getShelf(nil) or nil
                empty_shelf = type(books) ~= "table" or #books == 0
            end
            local reuse_home = direct == true and home_before_shown and true or false
            if empty_shelf then reuse_home = false end
            local reuse_refresh = reuse_home and SHARED.services.home.isHomeStale
                and SHARED.services.home.isHomeStale(self, home_before) or false
            local view, home_ready
            if reuse_home then
                view = home_before
                home_ready = true
                local LC = SHARED.services.lifecycle
                if LC then LC.acquire("home", "home") end
                if type(view.ensureLifecycleScope) == "function" then view:ensureLifecycleScope() end
                self._home_view = view
                SHARED.runtime:set("home_view", view)
            else
                local prev_skip = self._home_skip_skeleton
                self._home_skip_skeleton = true
                local ok_home = guard(function()
                    if empty_shelf and type(SHARED.services.home.showEmptyHome) == "function" then
                        SHARED.services.home.showEmptyHome(self, self._home_shelf_page or 1)
                    else
                        SHARED.services.home.showHome(self, self._home_shelf_page or 1)
                    end
                end)
                self._home_skip_skeleton = prev_skip
                if not ok_home then
                    Plog.dlogw("home_return", "build_failed_direct=%s", tostring(direct == true))
                end
                view = self._home_view
                home_ready = view and not view._miu_closed and UIManager:isWidgetShown(view)
            end
            local skeleton_layer = self._home_skeleton_pending and true or false
            local close_mode = "onHome"
            local doc_file = nil
            if ui and ui.document then
                doc_file = ui.document.file
                if (home_ready or skeleton_layer) and ui.onClose then
                    close_mode = "onClose"
                    ui:onClose(false)
                elseif ui.onHome then
                    ui:onHome()
                else
                    ui:onClose()
                end
            end
            if Autotest.enabled() then
                Autotest.logf("home_return before=%s ready=%s skeleton=%s close=%s direct=%s",
                    tostring(home_before_shown), tostring(home_ready),
                    tostring(skeleton_layer), close_mode, tostring(direct == true))
                Autotest.flush()
            end
            if home_ready then
                local fm_base, fm_shown, fm_action = ensureFileManagerBase(ui, doc_file)
                local reader_live = false
                guard(function()
                    local ReaderUI = require("apps/reader/readerui")
                    reader_live = ReaderUI and ReaderUI.instance ~= nil or false
                end)
                Plog.dlog("home_return", "base_ui fm=%s fm_shown=%s action=%s reader=%s",
                    tostring(fm_base ~= nil), tostring(fm_shown == true),
                    tostring(fm_action or "?"), tostring(reader_live))
                local raised = false
                guard(function() raised = view:raise_window(reuse_home == true) end)
                guard(function() reassertHomeAboveFm(view) end)
                Timer.next_tick(function() reassertHomeAboveFm(view) end, Timer.app_scope())
                if not raised then
                    local FM = nil
                    guard(function() FM = require("apps/filemanager/filemanager") end)
                    if FM and FM.instance and UIManager:isWidgetShown(FM.instance) then
                        guard(function() Repaint.close(FM.instance) end)
                    end
                end
                if not UIManager:isWidgetShown(view) then
                    guard(function() UIManager:show(view) end)
                end
                if reuse_home then
                    if reuse_refresh then
                        local refreshed = false
                        guard(function()
                            refreshed = SHARED.services.home.refreshHomeInPlace(self, view, self._home_shelf_page or 1) == true
                        end)
                        if not refreshed then
                            guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
                            view = self._home_view or view
                            if view and not view._miu_closed then
                                guard(function()
                                    if not UIManager:isWidgetShown(view) then UIManager:show(view) end
                                    if type(view.raise_window) == "function" then view:raise_window(true) end
                                    guard(function() reassertHomeAboveFm(view) end)
                                end)
                            end
                        end
                    end
                    guard(function() SHARED.services.home_ticker.startHomeTicker(self, view) end)
                    local mode = Repaint.home_transition_mode()
                    Repaint.home_set_dirty(view, nil, mode)
                    logger.info("[XRead][HomePaint] mode=" .. mode .. " reuse=true")
                end
            end
            if Autotest.enabled() then
                local fm = nil
                guard(function() fm = require("apps/filemanager/filemanager") end)
                local fm_top = false
                if fm and fm.instance and UIManager:isWidgetShown(fm.instance) then
                    local stack = UIManager._window_stack or {}
                    fm_top = stack[#stack] and stack[#stack].widget == fm.instance or false
                end
                Autotest.logf("home_return_after top_home=%s fm_top=%s",
                    tostring(view and UIManager:isWidgetShown(view) or false),
                    tostring(fm_top))
                Autotest.flush()
            end
            guard(function() SHARED.services.mem_guard.guard(self, "close") end)
            if direct and not reuse_home then
                Err.safe("ui", "home_return.commit", nil,
                    function() Repaint.commit() end)
            end
        end
        if direct then
            do_return_home()
        else
            Timer.next_tick(do_return_home, Timer.app_scope())
        end
    end
end
return M
