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
-- ---------- 书架 ----------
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
-- 封面异步抓取：网络段（最长 8s）放 fork 子进程里跑，写原始字节到临时文件；
-- 主线程只轮询回收 + 本地解码 + 回调，彻底消除封面下载对 UI 线程的阻塞。
-- @param callback function(path|nil) 完成后回调（一定在主线程）
function api._fetchCoverAsync(self, book, max_w, max_h, callback)
    local cc = self.cover_cache
    if not cc or not book then
        if callback then callback(nil) end
        return
    end
    -- 已有缓存直接命中，不 fork
    local existing = cc:pathFor(book, max_w, max_h)
    if existing then
        if callback then callback(existing) end
        return
    end
    if not cc:sourceFor(book) then
        if callback then callback(nil) end
        return
    end
    -- 近期已确认取不到（AVIF / 书源 404）：别再 fork 一个子进程白跑
    if cc:recentlyFailed(book, max_w, max_h) then
        if callback then callback(nil) end
        return
    end
    -- 主线程维护的 inflight 去重：封面队列与重试循环可能同时瞄同一张图
    self._cover_inflight = self._cover_inflight or {}
    local key = cc:keyFor(book, max_w, max_h)
    if self._cover_inflight[key] then
        if callback then callback(nil) end
        return
    end
    self._cover_inflight[key] = true
    Perf.begin("cover_fork")
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        local data, ferr = cc:fetchRaw(book, book.coverUrl)
        if data then
            cc:writeRawFile(book, data, max_w, max_h)
        else
            cc:writeRawError(book, ferr, max_w, max_h)   -- 让主线程知道失败原因
        end
    end, false)
    Perf.finish("cover_fork")
    if not (ok_fork and type(pid) == "number") then
        self._cover_inflight[key] = nil
        if callback then callback(nil) end
        return
    end
    SHARED.services.subproc.track(pid, nil, Timer.app_scope())
    Poll.every(0.1, function()
        if not ffiutil.isSubProcessDone(pid, false) then return true end
        self._cover_inflight[key] = nil
        Perf.begin("cover_store")
        local ok2, p, perr = Safe.safe(function()
            return cc:storeFromRawFile(book, max_w, max_h)
        end)
        Perf.finish("cover_store", tostring(book and book.name or ""))
        if not (ok2 and p) then cc:markFailed(book, max_w, max_h, perr) end
        if callback then callback(ok2 and p or nil) end
        return false
    end, nil, Timer.app_scope())
end
-- 未缓存封面不阻塞书架：先显示占位，再逐张静默下载并局部刷新。
-- 用 generation 号防止翻页/关闭后旧队列继续刷新界面。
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
            -- 后端不可达时整队放弃，别一张一张撞超时（每张都是同步请求，会冻 UI）
            if not SHARED.services.backend._backendUsable(self) then finish() return end
            -- 弹层开着时封面下载让路，别让同步 HTTP 卡住弹层里的点击
            if SHARED.services.feedback.uiHasOverlay(self) then
                Timer.after(Timer.key_for(self, "cover.queue"), 1.5, function() nextOne(k) end, view_scope)
                return
            end
            local item = queue[k]
            -- 网络段进子进程，主线程只做解码 + 局部刷新，不再被单张 8s 冻住
            api._fetchCoverAsync(self, item.book, layout.cover_w, layout.cover_h, (LC and view_scope and LC.bind(view_scope, function(p)
                if self._cover_generation ~= gen then finish() return end
                if p and miui_books[item.i] then
                    miui_books[item.i].cover_path = p
                    if SHARED.runtime:get("cover_paths") then SHARED.runtime:get("cover_paths")[item.book] = p end
                    if refresh_fn then
                        refresh_fn(item.i)
                    elseif view.updateItem then
                        -- 只换这一格：整页 updateItems() 会把 16 张卡连同封面反复
                        -- 解码重画，真机上就是「最后一行封面反复加载」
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
-- 无封面书籍定时静默拉取：书架/首页显示期间，后台每 cover_retry_ttl 秒
-- 刷新一次书架元数据（后端可能稍后才生成封面），把新出现的封面逐张
-- 下载到本地缓存；首页视图下载成功即动态刷新对应卡片。
function api._startCoverRetryLoop(self, view, on_cover)
    if os.getenv("XREAD_COVER_ASYNC") == "0" then return end
    if not self.client then return end
    -- 一个捕获 view 的闭包（每回一次首页漏一份，实测 150~260KB/次）。
    api._stopCoverRetryLoop(self)
    -- 后台封面补救的节奏（这是全插件最「主动」的一个后台任务，必须收敛）：
    --   · 起始 120s 一轮；本轮一张封面都没补到时指数退避，最长 15 分钟；
    --   · 只有「本地内存里没有书架」或每 10 轮才真去拉一次 getBookshelf
    --     （原来每一轮都拉，5 分钟一次全量书架 + 每 12 轮一次 refresh，
    --      后端和 500MB 设备都吃不消）；
    --   · 封面都齐了、书架也没变化 → 这一轮完全不发请求。
    local LC = package.loaded["xread.core.lifecycle"]
    local retry_scope = view and view._lifecycle_scope or (LC and LC.app())
    local ttl_min = tonumber(SHARED.services.settings_log.getSetting(self, "cover_retry_ttl", "120")) or 120
    if ttl_min < 60 then ttl_min = 60 end
    local ttl_max = math.max(ttl_min * 4, 900)
    local ttl = ttl_min
    local generation = (self._cover_retry_generation or 0) + 1
    self._cover_retry_generation = generation
    local rounds = 0
    local function round()
        if generation ~= self._cover_retry_generation then return end
        -- 后端不可达：整轮跳过（这一轮里全是同步请求，会让首页每轮冻结十几秒）
        if not SHARED.services.backend._backendUsable(self) then
            self._cover_retry_task = round
    Timer.after(Timer.key_for(self, "cover.round"), ttl, round, retry_scope)
            return
        end
        if SHARED.services.feedback.uiHasOverlay(self) then
            self._cover_retry_task = round
            Timer.after(Timer.key_for(self, "cover.round"), 1.5, round, retry_scope)
            return
        end
        rounds = rounds + 1
        local books = self._shelf_books
        local fetched = false
        if rounds == 1 or rounds % 10 == 0 or type(books) ~= "table" or #books == 0 then
            local ok = Safe.safe(function() books = self.client:getBookshelf() end)
            if ok and type(books) == "table" and #books > 0 then
                fetched = true
                books = BookFilter.filterReadable(books)
                self._shelf_books = books
                Safe.safe(function()
                    local local_books = self.meta_cache:getShelf(nil)
                    self.meta_cache:putShelf(self.meta_cache:mergeShelf(books, local_books) or books)
                end)
            else
                books = self._shelf_books
            end
        end
        if type(books) ~= "table" or #books == 0 then
            self._cover_retry_task = round
    Timer.after(Timer.key_for(self, "cover.round"), ttl, round, retry_scope)
            return
        end
        local layout = Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))
        local queue = {}
        for _, b in ipairs(books) do
            if not self.cover_cache:bestPathFor(b, layout.cover_w, layout.cover_h)
                and self.cover_cache:sourceFor(b) then
                queue[#queue + 1] = b
            end
        end
        if #queue == 0 then
            if fetched then ttl = ttl_min else ttl = math.min(ttl_max, ttl * 2) end
            self._cover_retry_task = round
    Timer.after(Timer.key_for(self, "cover.round"), ttl, round, retry_scope)
            return
        end
        local function nextOne(k, added)
            if generation ~= self._cover_retry_generation then return end
            if k > #queue then
                if added > 0 then logger.info("xread cover retry: fetched", added) end
                if added > 0 then ttl = ttl_min else ttl = math.min(ttl_max, ttl * 2) end
                self._cover_retry_task = round
    Timer.after(Timer.key_for(self, "cover.round"), ttl, round, retry_scope)
                return
            end
            local b = queue[k]
            Timer.after(Timer.key_for(self, "cover.next"), 1.0, function()
                if generation ~= self._cover_retry_generation then return end
                if SHARED.services.feedback.uiHasOverlay(self) then
                    Timer.after(Timer.key_for(self, "cover.next"), 1.5, function() nextOne(k, added) end, retry_scope)
                    return
                end
                api._fetchCoverAsync(self, b, layout.cover_w, layout.cover_h, (LC and retry_scope and LC.bind(retry_scope, function(p)
                    if p and on_cover then Safe.safe(on_cover, b) end
                    nextOne(k + 1, added + ((p ~= nil) and 1 or 0))
                end)) or function(p)
                    if p and on_cover then Safe.safe(on_cover, b) end
                    nextOne(k + 1, added + ((p ~= nil) and 1 or 0))
                end)
            end, retry_scope)
        end
        nextOne(1, 0)
    end
    self._cover_retry_task = round
    Timer.after(Timer.key_for(self, "cover.round"), ttl, round, retry_scope)
end
function api._stopCoverRetryLoop(self)
    self._cover_retry_generation = (self._cover_retry_generation or 0) + 1
    Safe.safe(function() Timer.cancel_prefix("cover.") end)
    self._cover_retry_task = nil
end
end
return M
