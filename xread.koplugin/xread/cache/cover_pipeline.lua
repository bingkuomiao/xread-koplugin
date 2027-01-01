local Safe = require("xread.core.err").scope("coverpipeline")
local logger = require("logger")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local Timer = require("xread.core.timer")
local Poll = require("xread.core.poll")
local Perf = require("xread.core.perf")
local BookFilter = require("xread.data.book_filter")
local M, Layout = {}
function M.set_ui(d) Layout = (d and d.layout) or Layout end
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
local api = {}
function api.prepareCovers(self, books, first, last, layout, skip_download)
    local UI = require("ui/trapper")
    local cover_paths = {}
    local total = last - first + 1
    local done = 0
    for i = first, last do
        local book = books[i]
        local path = self.cover_cache:bestPathFor(book, layout.cover_w, layout.cover_h)
        local src = self.cover_cache:sourceFor(book)
        if not path and not skip_download and src then
            done = done + 1
            logger.dbg("xread cover fetch", tostring(done), "/", tostring(total))
            local ok, p = Safe.safe(function()
                return self.cover_cache:fetchAndStore(book, src,
                    layout.cover_w, layout.cover_h)
            end)
            if ok and p then path = p end
        end
        if path then cover_paths[book] = path end
    end
    UI:clear()
    return cover_paths
end
SHARED.services.cover = api
function api._fetchCoverAsync(self, book, max_w, max_h, callback)
    if SHARED.services.backend.asyncEnabled and not SHARED.services.backend.asyncEnabled("cover") then
        if callback then callback(nil) end return
    end
    local cc = self.cover_cache
    if not cc or not book then if callback then callback(nil) end return end
    local existing = cc:pathFor(book, max_w, max_h)
    if existing then if callback then callback(existing) end return end
    if not cc:sourceFor(book) then if callback then callback(nil) end return end
    if cc:recentlyFailed(book, max_w, max_h) then if callback then callback(nil) end return end
    self._cover_inflight = self._cover_inflight or {}
    local key = cc:keyFor(book, max_w, max_h)
    if self._cover_inflight[key] then if callback then callback(nil) end return end
    self._cover_inflight[key] = true
    local res_path = cc:rawTempPath(book, max_w, max_h) .. ".res"
    Perf.begin("cover_fork")
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        local data, ferr = cc:fetchRaw(book, book.coverUrl)
        if not data then cc:writeRawError(book, ferr, max_w, max_h) return end
        local ok_store, p, perr = Safe.safe(function()
            return cc:storeFromData(book, data, max_w, max_h)
        end)
        if ok_store and p then
            local rf = io.open(res_path .. ".tmp", "w")
            local okw = rf and rf:write(p)
            local okc = rf and rf:close()
            if not (okw and okc and os.rename(res_path .. ".tmp", res_path)) then
                Safe.safe(os.remove, res_path .. ".tmp")
            end
        else
            cc:writeRawError(book, tostring(perr or p or "decode failed"), max_w, max_h)
        end
    end, false)
    Perf.finish("cover_fork")
    if not (ok_fork and type(pid) == "number") then
        self._cover_inflight[key] = nil
        if callback then callback(nil) end
        return
    end
    self._cover_pids = self._cover_pids or {}
    self._cover_pids[pid] = true
    local track_entry = SHARED.services.subproc.track(pid, res_path, Timer.app_scope())
    local LC = package.loaded["xread.core.lifecycle"]
    local scope = Timer.app_scope()
    local inflight_entry
    if LC and type(LC.add_cleanup) == "function" and scope and scope.alive then
        inflight_entry = LC.add_cleanup(scope, function()
            self._cover_inflight[key] = nil
            if self._cover_pids then self._cover_pids[pid] = nil end
            Safe.safe(os.remove, res_path)
            Safe.safe(os.remove, res_path .. ".tmp")
            Safe.safe(os.remove, cc:rawErrPath(book, max_w, max_h) .. ".tmp")
        end)
    end
    local started = os.time()
    Poll.every(0.1, function()
        local finished = ffiutil.isSubProcessDone(pid, false)
        local timed_out = (not finished) and (os.time() - started >= 20)
        if not finished and not timed_out then return true end
        if timed_out then
            Safe.safe(function() ffiutil.terminateSubProcess(pid) end)
            Safe.safe(function() ffiutil.isSubProcessDone(pid, true) end)
        end
        if track_entry then
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(track_entry) end
            track_entry = nil
        end
        if inflight_entry then
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(inflight_entry) end
            inflight_entry = nil
        end
        self._cover_inflight[key] = nil
        if self._cover_pids then self._cover_pids[pid] = nil end
        if timed_out then
            cc:markFailed(book, max_w, max_h, "timeout")
            Safe.safe(os.remove, res_path)
            Safe.safe(os.remove, res_path .. ".tmp")
            Safe.safe(os.remove, cc:rawErrPath(book, max_w, max_h) .. ".tmp")
            if callback then callback(nil) end
            return false
        end
        local p = nil
        local rf = io.open(res_path, "r")
        if rf then p = rf:read("*a"); rf:close(); Safe.safe(os.remove, res_path) end
        Safe.safe(os.remove, res_path .. ".tmp")
        if p and p ~= "" then
            Safe.safe(function() cc.cover_index:invalidate() end)
            if callback then callback(p) end
        else
            local perr = cc:readRawError(book, max_w, max_h) or "decode failed"
            cc:markFailed(book, max_w, max_h, perr)
            if callback then callback(nil) end
        end
        return false
    end, nil, Timer.app_scope())
end
function api._queueMissingCovers(self, books, first, last, layout, miui_books, view, refresh_fn, on_done)
    local finished = false
    local function finish()
        if finished then return end
        finished = true
        if on_done then Safe.safe(on_done) end
    end
    if os.getenv("XREAD_COVER_ASYNC") == "0" then finish() return end
    local queue = {}
    for i = first, last do
        local book = books[i]
        if book and not (miui_books and miui_books[i] and miui_books[i].cover_path)
            and not self.cover_cache:bestPathFor(book, layout.cover_w, layout.cover_h) and self.cover_cache:sourceFor(book) then
            queue[#queue + 1] = { i = i, book = book }
        end
    end
    if #queue == 0 then finish() return end
    local LC = package.loaded["xread.core.lifecycle"]
    local view_scope = view and view._lifecycle_scope or (LC and LC.app())
    local gen = (self._cover_generation or 0) + 1
    self._cover_generation = gen
    local function nextOne(k)
        Perf.phase("cover_queue_" .. tostring(k))
        if k > #queue then finish() return end
        Timer.after(Timer.key_for(self, "cover.queue"), 0.05, function()
            if self._cover_generation ~= gen then finish() return end
            if not SHARED.services.backend._backendUsable(self) then finish() return end
            if SHARED.services.feedback.uiHasOverlay(self) then
                Timer.after(Timer.key_for(self, "cover.queue"), 1.5, function() nextOne(k) end, view_scope)
                return
            end
            local item = queue[k]
            api._fetchCoverAsync(self, item.book, layout.cover_w, layout.cover_h, (LC and view_scope and LC.bind(view_scope, function(p)
                if self._cover_generation ~= gen then finish() return end
                if p and miui_books[item.i] then
                    miui_books[item.i].cover_path = p
                    if SHARED.runtime:get("cover_paths") then SHARED.runtime:get("cover_paths")[item.book] = p end
                    if refresh_fn then
                        refresh_fn(item.i)
                    elseif view.updateItem then
                        view:updateItem(item.i, miui_books[item.i])
                    elseif view.updateItems then
                        view:updateItems()
                    end
                end
                nextOne(k + 1)
            end)) or function(p)
                if self._cover_generation ~= gen then finish() return end
                if p and miui_books[item.i] then
                    miui_books[item.i].cover_path = p
                    if SHARED.runtime:get("cover_paths") then SHARED.runtime:get("cover_paths")[item.book] = p end
                    if refresh_fn then refresh_fn(item.i)
                    elseif view.updateItem then view:updateItem(item.i, miui_books[item.i])
                    elseif view.updateItems then view:updateItems() end
                end
                nextOne(k + 1)
            end)
        end, view_scope)
    end
    nextOne(1)
end
function api._startCoverRetryLoop(self, view, on_cover)
    if os.getenv("XREAD_COVER_ASYNC") == "0" then return end
    if not self.client then return end
    api._stopCoverRetryLoop(self)
    local LC = package.loaded["xread.core.lifecycle"]
    local retry_scope = view and view._lifecycle_scope or (LC and LC.app())
    local ttl_min = tonumber(SHARED.services.settings_log.getSetting(self, "cover_retry_ttl", "120")) or 120
    if ttl_min < 60 then ttl_min = 60 end
    local ttl_max = math.max(ttl_min * 4, 900)
    local ttl = ttl_min
    local generation = (self._cover_retry_generation or 0) + 1
    self._cover_retry_generation = generation
    local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
    local rounds = 0
    local round
    local function next_round(delay)
        if generation ~= self._cover_retry_generation then return end
        self._cover_retry_task = round
        Timer.after(Timer.key_for(self, "cover.round"), delay or ttl, round, retry_scope)
    end
    local function processBooks(books, fetched)
        if generation ~= self._cover_retry_generation then return end
        if type(books) ~= "table" or #books == 0 then next_round() return end
        local layout = Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))
        local queue = {}
        for _, b in ipairs(books) do
            if not self.cover_cache:bestPathFor(b, layout.cover_w, layout.cover_h)
                and self.cover_cache:sourceFor(b) then queue[#queue + 1] = b end
        end
        if #queue == 0 then
            if fetched then ttl = ttl_min else ttl = math.min(ttl_max, ttl * 2) end
            next_round()
            return
        end
        local function nextOne(k, added)
            if generation ~= self._cover_retry_generation then return end
            if k > #queue then
                if added > 0 then logger.info("xread cover retry: fetched", added) end
                if added > 0 then ttl = ttl_min else ttl = math.min(ttl_max, ttl * 2) end
                next_round()
                return
            end
            local b = queue[k]
            Timer.after(Timer.key_for(self, "cover.next"), 1.0, function()
                if generation ~= self._cover_retry_generation then return end
                if SHARED.services.feedback.uiHasOverlay(self) then
                    Timer.after(Timer.key_for(self, "cover.next"), 1.5, function() nextOne(k, added) end, retry_scope)
                    return
                end
                local function done(p)
                    if p and on_cover then Safe.safe(on_cover, b) end
                    nextOne(k + 1, added + ((p ~= nil) and 1 or 0))
                end
                api._fetchCoverAsync(self, b, layout.cover_w, layout.cover_h,
                    (LC and retry_scope and LC.bind(retry_scope, done)) or done)
            end, retry_scope)
        end
        nextOne(1, 0)
    end
    local function fetchedShelf(ok, res)
        self._cover_retry_fetching = false
        if generation ~= self._cover_retry_generation then return end
        if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then return end
        local books, fetched = self._shelf_books, false
        if ok and type(res) == "table" and #res > 0 then
            fetched = true
            books = BookFilter.filterReadable(res)
            self._shelf_books = books
            Safe.safe(function()
                local local_books = self.meta_cache:getShelf(nil)
                self.meta_cache:putShelf(self.meta_cache:mergeShelf(books, local_books) or books)
            end)
        end
        if fetched then ttl = ttl_min end
        processBooks(books, fetched)
    end
    round = function()
        if generation ~= self._cover_retry_generation then return end
        if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then return end
        if not SHARED.services.backend._backendUsable(self) then next_round() return end
        if SHARED.services.feedback.uiHasOverlay(self) then next_round(1.5) return end
        rounds = rounds + 1
        local books = self._shelf_books
        local need_fetch = (rounds % 10 == 0) or type(books) ~= "table" or #books == 0
        if need_fetch and not self._cover_retry_fetching then
            self._cover_retry_fetching = true
            local task, task_err = SHARED.services.backend.clientTask(self, "cover.shelf",
                function(c) return c:getBookshelf() end, fetchedShelf,
                { timeout = 20, rollout = "cover", scope = retry_scope })
            if task then return end
            if task_err == "unavailable" then return end
            self._cover_retry_fetching = false
        end
        processBooks(books, false)
    end
    self._cover_retry_task = round
    Timer.after(Timer.key_for(self, "cover.round"), ttl, round, retry_scope)
end
function api._stopCoverRetryLoop(self)
    self._cover_retry_generation = (self._cover_retry_generation or 0) + 1
    self._cover_retry_fetching = false
    -- 只停本轮重试定时器；不能 cancel_contains("cover.")/杀掉 _cover_pids：
    -- 那会误杀封面队列与正在下载的封面，超时回调还会 markFailed 写 3 分钟冷却。
    Safe.safe(function() Timer.cancel(Timer.key_for(self, "cover.round")) end)
    Safe.safe(function() Timer.cancel(Timer.key_for(self, "cover.next")) end)
    self._cover_retry_task = nil
end
end
return M
