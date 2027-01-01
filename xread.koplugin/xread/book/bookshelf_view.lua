-- 首页「我的书架」翻页后进入的整页书架：取数据（可选缓存）→ 过滤 → 分页 → 预取目录/封面 → 交给自绘书架视图（0.6.279 起不再有旧版回退）。
-- 只负责构建与展示，数据契约仍走 xread.net.client / meta_cache。
local Perf = require("xread.core.perf")
local Plog = require("xread.core.plog")
local Err = require("xread.core.err")
local Layout = require("xread.uikit.layout")
local BookFilter = require("xread.data.book_filter")
local Timer = require("xread.core.timer")
local _ = require("gettext")
local SHARED = require("xread.core.shared")
local logger = require("logger")
local M = {}
function M.setup(env)
    local XRead = env.XRead; local api = SHARED.services.shelf or {}; SHARED.services.shelf = api
    local function restartHomeTicker(self)
        local home = self._home_view
        local ticker = SHARED.services.home_ticker
        if home and not home._miu_closed and ticker and type(ticker.startHomeTicker) == "function" then
            ticker.startHomeTicker(self, home)
        end
    end
    local function reportShelfFailure(self, src, why)
        why = tostring(why or "")
        Plog.dlogw("shelf_refresh", "fail src=%s err=%s", tostring(src or ""), why)
        SHARED.services.backend.showBackendIssue(self, {
            title = _("获取书架失败"),
            msg = _("书架暂时取不到"),
            note = why,
        })
        restartHomeTicker(self)
    end
    local function fetchShelfTask(self, cb, scope)
        local Backend = SHARED.services.backend
        if not Backend or type(Backend.clientTask) ~= "function" then
            cb(false, nil, "当前环境不支持后台任务")
            return false
        end
        local task, task_err = Backend.clientTask(self, "shelf.fetch", function(c)
            local ok, books, books_err = Err.safe("net", "shelf.fetch", nil, function() return c:getBookshelf() end)
            if ok and type(books) == "table" then return { ok = true, books = books } end
            return { ok = false, err = tostring(books_err or books or "获取书架失败") }
        end, function(ok_task, data, err)
            if ok_task and type(data) == "table" and data.ok and type(data.books) == "table" then
                cb(true, data.books)
            else
                local why = type(data) == "table" and data.err or err
                cb(false, nil, tostring(why or "获取书架失败"))
            end
        end, { timeout = 15, scope = scope or Timer.app_scope() })
        if task then return true end
        if task_err == "unavailable" then return false end
        cb(false, nil, tostring(task_err or "无法启动后台任务"))
        return false
    end
    local function renderBooks(self, page, want_last, books, src, merge_cache)
        Perf.mark("shelf_data", "src=" .. tostring(src))
        books = books or {}
        -- 只展示小说与漫画（过滤视频类条目）
        books = BookFilter.filterReadable(books)
        Perf.mark("shelf_filtered")
        if #books == 0 then
            SHARED.services.feedback.showInfo(self, _("书架中没有小说或漫画"))
            restartHomeTicker(self)
            return
        end
        if merge_cache then
            -- 保住「刚读的书排第一」、保住本地比后端新的进度；后端已删的书才会掉。
            local local_books = self.meta_cache:getShelf(nil)
            books = self.meta_cache:mergeShelf(books, local_books) or books
            self.meta_cache:putShelf(books)
        end
        Plog.dlog("shelf_refresh", "ok src=%s books=%d page=%d", src, #books, page)
        Perf.mark("shelf_merged", "books=" .. tostring(#books))
        self._shelf_books = books
        -- 0.6.274：页范围/页数必须按真机视图的同一套几何算。
        -- 旧代码拿 rows=3 的旧书架布局（每页 12 本）切页，导致每页最后一行 4 本
        -- 永远不在封面队列里，退首页再回书架就只剩占位块。
        -- 0.7.82：按插件管理里选中的书架布局（4x4 / 3x3）切页。
        local layout = Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))
        local page_count = math.max(1, math.ceil(#books / layout.page_size))
        if want_last then page = page_count end
        if page < 1 then page = 1 end
        if page > page_count then page = page_count end
        self._shelf_page = page
        local first = (page - 1) * layout.page_size + 1
        local last = math.min(#books, first + layout.page_size - 1)
        -- 显示后预取本页书籍的章节目录（最近在读优先），下次点开直接命中缓存
        local visible = {}
        for _vi = first, last do visible[#visible + 1] = books[_vi] end
        SHARED.services.prefetch._prefetchRecentChapters(self, books, visible)
        Perf.mark("shelf_prefetch")
        -- 本函数已在 runQuiet 的 Trapper 协程里，不能再套 Trapper:wrap
        local cover_paths = SHARED.services.cover.prepareCovers(self, books, first, last, layout, true)
        -- 0.6.279：旧版书架（shelf_grid.lua）已删除，只剩 miui 整页书架这一条路。
        Perf.mark("shelf_covers")
        SHARED.services.shelf.showMiuiShelfGrid(self, books, page, cover_paths)
        Perf.finish("shelf_build", "books=" .. tostring(#books))
        Perf.mark("shelf_after_show")
        Timer.fire("bookshelf", 0, function()
            Perf.mark("shelf_painted")
            Perf.phase("shelf_idle")
        end, Timer.app_scope())
    end
    function api.showBookshelf(self, page, cached_books, from_network)
        Perf.begin("shelf_build")
        local want_last = (page == "last" or page == -1)
        page = tonumber(page) or 1
        -- 0.6.213：书架页与首页同一策略——有本地书架先渲染，再后台刷新。 旧实现每次进书架都同步 getBookshelf，后端 200–400ms 直接进入
        -- shelf_build 中位；先读缓存可把首屏稳定压到目标内。
        local src = from_network and "network" or (cached_books and "cache" or "network")
        if cached_books then
            renderBooks(self, page, want_last, cached_books, src, from_network == true)
            return
        end
        local cached = self.meta_cache:getShelf(nil)
        if cached and #cached > 0 then
            renderBooks(self, page, want_last, cached, "cache", true)
            return
        end
        local tok = (self._shelf_show_token or 0) + 1
        self._shelf_show_token = tok
        local Backend = SHARED.services.backend
        local auth_epoch = Backend and type(Backend.currentAuthEpoch) == "function"
            and Backend.currentAuthEpoch(self) or nil
        local LC = SHARED.services.lifecycle
        local view_scope = LC and type(LC.current) == "function"
            and (LC.current("home") or LC.current("book")) or nil
        local function view_alive()
            return not view_scope or not LC or type(LC.alive) ~= "function" or LC.alive(view_scope)
        end
        fetchShelfTask(self, function(ok_f, books_f, err_f)
            if not view_alive() then return end
            if self._shelf_show_token ~= tok then return end
            if auth_epoch ~= nil and Backend and type(Backend.isAuthEpoch) == "function"
                    and not Backend.isAuthEpoch(self, auth_epoch) then return end
            if self._opening_book or SHARED.session:get("open_path") then return end
            if ok_f and type(books_f) == "table" then
                renderBooks(self, page, want_last, books_f, "network", true)
            else
                reportShelfFailure(self, "network", err_f or books_f or "")
            end
        end, view_scope or Timer.app_scope())
    end
    function api.openShelf(self)
        if not (self.ui and self.ui.document) then
            Err.safe("misc", "shelf.release_state", nil, SHARED.services.reader_close.releaseReadingState, self, "open_shelf", true)
        end
        -- 书架会盖在首页上面（返回时能瞬间回家）：先停首页心跳，
        -- 否则它每 30s 发一次 health（同步阻塞，最长 3s）会拖慢书架上的点书
        SHARED.services.home_ticker.stopHomeTicker(self)
        -- 缓存优先：本地书架先秒开，网络刷新放到后台，不阻塞界面。 0.6.213：不再用 shelf_cache_ttl 把过期缓存判成“没缓存”；过期只影响
        -- 后台刷新频率，首屏始终先拿本地书架，避免 5 分钟后再次同步等网络。
        local cache_disabled = os.getenv("XREAD_SHELF_CACHE") == "0"
        local cached = not cache_disabled and self.meta_cache:getShelf(nil) or nil
        if cached then
            SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, cached)
            -- 节流：反复进出不重复排队全量 getBookshelf。
            local last = self._shelf_refresh_at or 0
            if os.time() - last >= 60 then
                self._shelf_refresh_at = os.time()
                SHARED.services.shelf._refreshShelfInBackground(self)
            end
            return
        end
        -- 本地没有可用书架缓存：这是唯一必须等网络的路径， 先探活（2.5s、不冻结 UI），地址不通时直接提示，不再卡到 socket 超时。
        if self._shelf_net_pending then Plog.dlog("open_shelf", "dedupe network"); return end
        self._shelf_net_pending = true
        local LC = SHARED.services.lifecycle
        local app_scope = Timer.app_scope()
        local view_scope = LC and type(LC.current) == "function"
            and (LC.current("home") or LC.current("book")) or nil
        local task_scope = view_scope or app_scope
        local finished, cleanup_entry = false, nil
        local function detach_shelf_cleanup()
            if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then
                LC.remove_cleanup(cleanup_entry)
            end
            cleanup_entry = nil
        end
        local function finish_shelf(ok_open)
            if finished then return end
            finished = true
            detach_shelf_cleanup()
            self._shelf_net_pending = nil
            if not ok_open then restartHomeTicker(self) end
        end
        if LC and task_scope and type(LC.add_cleanup) == "function" then
            cleanup_entry = LC.add_cleanup(task_scope, function()
                cleanup_entry = nil
                finished = true
                self._shelf_net_pending = nil
                restartHomeTicker(self)
            end)
        end
        local Backend = SHARED.services.backend
        local auth_epoch = Backend.currentAuthEpoch(self)
        local accepted = Backend.withBackend(self, function()
            if finished or not Backend.isAuthEpoch(self, auth_epoch) then finish_shelf(false); return end
            Backend.ensureLoginAsync(self, function(ok_login)
                if finished then return end
                if not Backend.isAuthEpoch(self, auth_epoch) then finish_shelf(false); return end
                if not ok_login then finish_shelf(false); return end
                if self._opening_book or SHARED.session:get("open_path") then finish_shelf(true); return end
                fetchShelfTask(self, function(ok_f, books_f, err_f)
                    if finished then return end
                    if not Backend.isAuthEpoch(self, auth_epoch) then finish_shelf(false); return end
                    if self._opening_book or SHARED.session:get("open_path") then finish_shelf(true); return end
                    if ok_f and type(books_f) == "table" then
                        finish_shelf(true)
                        SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, books_f, true)
                    else
                        reportShelfFailure(self, "network", err_f or books_f or "")
                        finish_shelf(true)
                    end
                end, task_scope)
            end, { scope = task_scope or Timer.app_scope() })
        end, { on_fail = function() finish_shelf(false) end })
        if not accepted then finish_shelf(false) end
    end
    -- 后台静默刷新书架元数据：只写缓存，不重建当前界面（避免点书/翻页时被闪掉）
    function api._refreshShelfInBackground(self)
        -- 错峰：书架刚显示时用户可能马上点书，刷新延后 2s；
        -- 超时由 xread/http_client 统一给（默认 12s），不再动全局 http.TIMEOUT
        local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
        SHARED.services.feedback.scheduleNetJob(self, 2, function()
            if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then return end
            if not self.client.accessToken then return end
            -- 已经在开书就别抢网络：开书用的也是同步请求，会互相等
            if self._opening_book or SHARED.session:get("open_path") then return end
            if SHARED.services.feedback.uiHasOverlay(self) then return end
            local fetch = SHARED.hooks:get("fetchShelfAsync")
            if not fetch then return end
            fetch(self, function(ok, books)
                if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then return end
                if ok and type(books) == "table" and #books > 0 then
                    local local_books = self.meta_cache:getShelf(nil)
                    books = self.meta_cache:mergeShelf(books, local_books) or books
                    self.meta_cache:putShelf(books)
                    logger.info("xread shelf refreshed in background")
                end
            end)
        end)
    end
end
return M
