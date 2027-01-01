-- xread.koplugin/xread/home/home_screen.lua
local Safe = require("xread.core.err").scope("homescreen")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local Plog = require("xread.core.plog")
local _ = require("gettext")
local BookFilter = require("xread.data.book_filter")
local Layout = require("xread.uikit.layout")
local ReadingStats = require("xread.book.reading_stats")
local HomeDate = require("xread.home.home_date")
local ActivityStatus = require("xread.core.activity_status")
local MiuiHome = require("xread.home.home_view")
local BookMap = require("xread.uikit.book_map")
local Perf = require("xread.core.perf")
-- 依赖倒置：首页层把顶栏原地更新能力注册给 core/activity_status，core 不再反向 require home。
ActivityStatus.set_home_updater(MiuiHome.update_header)
local _week_stats_cache, _week_stats_at
local logger = require("logger")
local Err = require("xread.core.err")
local M = {}
function M.setup(env)
    local SHARED = env.SHARED
    local api = SHARED.services.home or {}; SHARED.services.home = api
    -- FM 与 ReaderUI 各有一个 XRead 实例，_home_view 不能各存一份；从共享存活实例统一解析。
    api.liveView = function(self)
        local function shown(hv)
            if not (hv and not hv._miu_closed) then return false end
            local ok, yes = Safe.safe(function() return UIManager:isWidgetShown(hv) end)
            return ok and yes == true
        end
        if shown(self and self._home_view) then return self._home_view end
        if shown(SHARED.runtime:get("home_view")) then return SHARED.runtime:get("home_view") end
        local ok, cur = Safe.safe(function() return MiuiHome.current() end)
        if ok and shown(cur) then return cur end
        return nil
    end
    -- 书架被首页盖住时仍可能留在窗口栈里（_miu_closed=false）：只有书架在首页上方才算盖住首页。
    api.shelfCoversHome = function(self)
        local shelf = self and (self._shelf_view or SHARED.runtime:get("shelf_view"))
        if not (shelf and not shelf._miu_closed) then return false end
        local hv = api.liveView(self); if not hv then return false end
        local hi, si = nil, nil
        for i, e in ipairs(UIManager._window_stack or {}) do
            local w = e and e.widget
            if w == hv then hi = i elseif w == shelf then si = i end
        end
        return si ~= nil and (hi == nil or si > hi)
    end
    -- 进度签名：首页快照要能感知同一本书的章节/时间/章号变化，不能只比 URL。
    local function _progress_sig(b)
        if type(b) ~= "table" then return "" end
        return table.concat({
            tostring(tonumber(b.durChapterIndex) or 0),
            tostring(tonumber(b.durChapterTime) or 0),
            tostring(tonumber(b.durChapterNo) or 0),
            tostring(tonumber(b.durChapterNoAt) or -1),
            tostring(tonumber(b.totalChapterNum) or 0),
        }, "|")
    end
    local function _raw_book(entry)
        if type(entry) ~= "table" then return nil end
        return type(entry._xread_book) == "table" and entry._xread_book or entry
    end
    -- 判断旧首页快照是否落后于最新阅读/书架首位，供正文直返与书架返回首页共用。
    api.isHomeStale = function(self, view)
        if not view or view._miu_closed then return true end
        if self._home_account_stale then return true end
        local opts0 = view.opts or {}
        local hero0 = opts0.hero
        local hero0_url = tostring(type(hero0) == "table" and (hero0.bookId or "") or "")
        local last_url = self._last_open_book_url
            or SHARED.services.settings_log.getSetting(self, "last_book_url", "")
        if last_url ~= "" and hero0_url ~= tostring(last_url) then return true end
        local snaps = type(opts0.shelf_books) == "table" and opts0.shelf_books or {}
        local books = self.meta_cache and self.meta_cache:getShelf(nil) or nil
        if type(books) == "table" and #books > 0 then
            books = BookFilter.filterReadable(books) or books
        end
        -- 删除最后一本/书架被清空时，旧快照仍有 Hero 或书架内容就必须刷新为空态。
        if type(books) ~= "table" or #books == 0 then
            return hero0_url ~= "" or #snaps > 0
        end
        local shelf_total = tonumber(opts0.shelf_total)
        if shelf_total ~= nil and shelf_total ~= #books then return true end
        local cur_by_url = {}
        for _i, b in ipairs(books) do
            local u = tostring(type(b) == "table" and (b.bookUrl or b.name or "") or "")
            if u ~= "" then cur_by_url[u] = b end
        end
        -- 1) Hero 进度与存在性：Hero 书被删除，或同一本书章节/时间变化都必须刷新。
        if hero0_url ~= "" then
            local cur_hero = cur_by_url[hero0_url]
            if not cur_hero then return true end
            local snap_hero = _raw_book(hero0)
            if cur_hero and snap_hero and _progress_sig(cur_hero) ~= _progress_sig(snap_hero) then
                return true
            end
        end
        -- 2) 当前首页页书架：URL 顺序 + 每本书进度都要与快照一致。
        if #snaps > 0 then
            local page = tonumber(opts0.shelf_page) or 1
            local cols = tonumber(opts0.shelf_columns) or 0
            local rows = tonumber(opts0.shelf_home_rows) or 0
            local per_page = (cols > 0 and rows > 0) and math.max(1, cols * rows) or #snaps
            local start_i = (page - 1) * per_page + 1
            local count = math.max(0, math.min(#books, start_i + per_page - 1) - start_i + 1)
            if count ~= #snaps then return true end
            for j = 1, #snaps do
                local cur = books[start_i + j - 1]
                local snap = snaps[j]
                local cu = tostring(type(cur) == "table" and (cur.bookUrl or cur.name or "") or "")
                local su = tostring(type(snap) == "table" and (snap.bookId or "") or "")
                if cu ~= su then return true end
                local snap_raw = _raw_book(snap)
                if type(snap_raw) == "table" and _progress_sig(cur) ~= _progress_sig(snap_raw) then
                    return true
                end
            end
        end
        return false
    end
    -- 返回首页复用旧 HomeWidget 时，只刷新 Hero 与书架区域，不整页关闭重建、不触发全屏重绘。
    -- 打开新书后 Hero 与书架首项必须同步到最近阅读，刷新按钮也复用同一条链路。
    api.refreshHomeInPlace = function(self, view, page)
        view = view or self._home_view
        if not view or view._miu_closed then return false end
        if type(view.ensureLifecycleScope) == "function" then view:ensureLifecycleScope() end
        local books = self.meta_cache:getShelf(nil)
        if not books or #books == 0 then return false end
        books = BookFilter.filterReadable(books)
        if not books or #books == 0 then return false end
        local shelf_cols = Layout.shelf_grid(SHARED.services.settings_log.shelfLayoutMode(self))
        local shelf_home_rows = (shelf_cols == 3) and 1 or 2
        local per_page = shelf_cols * shelf_home_rows
        local total_pages = math.max(1, math.ceil(#books / per_page))
        page = tonumber(page) or self._home_shelf_page or 1
        if page < 1 then page = 1 end
        if page > total_pages then page = total_pages end
        self._home_shelf_page = page
        local page_books = {}
        local start_i = (page - 1) * per_page + 1
        for _pi = start_i, math.min(#books, start_i + per_page - 1) do
            page_books[#page_books + 1] = books[_pi]
        end
        local layout = Layout.shelf(#page_books)
        local show_n = #page_books
        local cover_paths = SHARED.services.cover.prepareCovers(self, page_books, 1, show_n, layout, true)
        local miui_books = BookMap.toShelfBooks(page_books, cover_paths)
        local last_url = self._last_open_book_url or SHARED.services.settings_log.getSetting(self, "last_book_url", "")
        local hero_book = self.meta_cache:pickRecent(books, last_url) or books[1]
        if cover_paths[hero_book] == nil then
            local ok_hero_cover, hero_covers = Safe.safe(function()
                return SHARED.services.cover.prepareCovers(self, { hero_book }, 1, 1, layout, true)
            end)
            if ok_hero_cover and type(hero_covers) == "table" then
                for hb, hp in pairs(hero_covers) do cover_paths[hb] = hp end
            end
        end
        local hero = SHARED.services.home.heroInfo(self, hero_book, cover_paths)
        self._shelf_books = books
        self._hero_ref = hero
        local ok_section = type(view.updateSection) == "function" and Safe.safe(function()
            return view:updateSection({
                shelf_books = miui_books,
                shelf_columns = shelf_cols,
                shelf_home_rows = shelf_home_rows,
                shelf_page = page,
                shelf_pages = total_pages,
                shelf_total = #books,
                -- 返回首页/手动刷新走原位局部刷新；延迟 full 补刷会把书架区域再整块闪一次。
                skip_section_clean = true,
            })
        end)
        local ok_hero = type(view.updateHero) == "function" and Safe.safe(function()
            return view:updateHero(hero)
        end)
        if hero and hero_book and not hero.cover_path and self.cover_cache:sourceFor(hero_book) then
            local function on_hero_cover(p)
                if not p or view._miu_closed or self._home_view ~= view then return end
                hero.cover_path, hero.home_cover_path = p, p
                Safe.safe(function() view:updateHero(hero) end)
            end
            local LC = SHARED.services.lifecycle
            local cb = (LC and LC.bind and view._lifecycle_scope and LC.bind(view._lifecycle_scope, on_hero_cover))
                or on_hero_cover
            SHARED.services.cover._fetchCoverAsync(self, hero_book, layout.cover_w, layout.cover_h, cb)
        end
        return ok_section ~= false and ok_hero ~= false
    end
    -- 首页/正文共用昵称口径：设置里的昵称优先，其次登录账号名，最后兜底「书友」。
    api.accountDisplayName = function(self)
        local username = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
        local nickname = tostring(SHARED.services.settings_log.getSetting(self, "nickname", "") or "")
        if nickname == "" then nickname = username end
        if nickname == "" then nickname = _("书友") end
        return nickname
    end
    -- 0.8.128：账号管理/设置保存昵称或账号名后只原地改顶栏文字，不再依赖首页整页重建；
    -- 弹层关闭瞬间重建可能被节流/刷新链路跳过，导致首页仍显示旧账号名。
    api.refreshHomeAccountName = function(self)
        local view = api.liveView(self) or self._home_view or SHARED.runtime:get("home_view")
        if view and not view._miu_closed and type(view.updateHeader) == "function" then
            local ok, done = Safe.safe(function()
                return view:updateHeader({ account_name = api.accountDisplayName(self) })
            end)
            if ok and done == true then return true end
        end
        if type(MiuiHome.update_header) == "function" then
            local ok, done = Safe.safe(function()
                return MiuiHome.update_header({ account_name = api.accountDisplayName(self) })
            end)
            if ok and done == true then return true end
        end
        return false
    end
    api.showHome = function(self, page, refresh_mode)
        local force_empty = self._home_force_empty_once
        self._home_force_empty_once = nil
        local LC = SHARED.services.lifecycle
        local lscope = LC and LC.acquire("home", "home")
        if type(self.hideKindleStatusBar) == "function" then
            Err.safe("main", "home.hide_kindle_bar", nil, self.hideKindleStatusBar, self, false)
        end
        if not self._home_view or self._home_view._miu_closed then
            self._home_view = api.liveView(self)
        end
        if not self._home_view and not self._home_skip_skeleton
            and not self._home_skeleton_pending then
            local Skeleton = require("xread.uikit.skeleton")
            if Skeleton then
                local skel = Skeleton.show()
                self._home_skeleton_pending = true
                local skel_cleanup
                local function clear_skeleton_pending()
                    if self._home_skeleton_pending then self._home_skeleton_pending = false end
                    if skel_cleanup then
                        if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(skel_cleanup) end
                        skel_cleanup = nil
                    end
                end
                if lscope and LC and type(LC.add_cleanup) == "function" then
                    skel_cleanup = LC.add_cleanup(lscope, function()
                        skel_cleanup = nil
                        self._home_skeleton_pending = false
                        Safe.safe(function() skel:close() end)
                    end)
                end
                Timer.after(Timer.key_for(self, "skeleton"), 0.15, function()
                    clear_skeleton_pending()
                    skel:close()
                    self._home_skip_skeleton = true
                    local ok_build, err_build, err_build_text = Err.safe("main", "home.skeleton_build", nil,
                        function() SHARED.services.home.showHome(self, page) end)
                    self._home_skip_skeleton = nil
                    if not ok_build then
                        SHARED.services.feedback.showInfo(self, _("首页加载失败"))
                        logger.warn("xread home build after skeleton failed:",
                            tostring(err_build), tostring(err_build_text))
                    end
                end, lscope)
                return
            end
        end
        Perf.begin("home_build")
        -- 分段计时：每个取点只累加，构建结束打一行 home_parts，避免 Perf.mark 混进被测量耗时。
        local seg = Perf.seg("home_build")
        -- 单实例收尾放在数据就绪、马上建新首页处，避免中途取书架失败只剩空白。
        local ttl = tonumber(SHARED.services.settings_log.getSetting(self, "shelf_cache_ttl", "300")) or 300
        local books = force_empty and {} or self.meta_cache:getShelf(ttl)
        local show_epoch = SHARED.services.backend.currentAuthEpoch(self)
        seg("shelf_read")
        if not books then
            -- 缓存过期但旧缓存可用：先渲染旧数据，后台静默刷新，避免返回首页等网络。
            books = self.meta_cache:getShelf(nil)
            if books then
                -- 节流去重：只保留一个待执行刷新，60s 内不重复拉。
                local last = self._home_refresh_at or 0
                if not self._home_refresh_pending and os.time() - last >= 60 then
                    local refresh_epoch = {}
                    self._home_refresh_epoch = refresh_epoch
                    self._home_refresh_pending = true
                    local refresh_cleanup
                    if lscope and LC and type(LC.add_cleanup) == "function" then
                        refresh_cleanup = LC.add_cleanup(lscope, function()
                            refresh_cleanup = nil
                            if self._home_refresh_epoch == refresh_epoch then self._home_refresh_pending = false end
                        end)
                    end
                    local function clear_refresh_pending()
                        if self._home_refresh_epoch == refresh_epoch then self._home_refresh_pending = false end
                        if refresh_cleanup then
                            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(refresh_cleanup) end
                            refresh_cleanup = nil
                        end
                    end
                    Timer.after(Timer.key_for(self, "home.refresh"), 1, function()
                        clear_refresh_pending()
                        self._home_refresh_at = os.time()
                        if not SHARED.services.backend.isAuthEpoch(self, show_epoch) then return end
                        -- 用户可能已经点书或进书架了：别和开书/书架上的点击抢网络
                        if self._opening_book or SHARED.session:get("open_path") then return end
                        local shelf = SHARED.runtime:get("shelf_view")
                        if shelf and not shelf._miu_closed then return end
                        if not self.client.accessToken then return end
                        -- 子进程写完缓存文件，下次 getShelf 按 mtime 自动取到新数据。
                        local client, meta = self.client, self.meta_cache
                        local forked = SHARED.services.feedback.spawnNetTask(self, function()
                            local ok2, fresh2 = Safe.safe(function() return client:getBookshelf() end)
                            if not SHARED.services.backend.isAuthEpoch(self, show_epoch) then return end
                            if ok2 and fresh2 and #fresh2 > 0 then
                                Safe.safe(function()
                                    local local_books = meta:getShelf(nil)
                                    meta:putShelf(meta:mergeShelf(fresh2, local_books) or fresh2)
                                end)
                            end
                        end, nil, lscope)
                        if not forked then
                            -- 无法 fork 时跳过本轮后台刷新，绝不在 UI 线程同步拉书架。
                            return
                        end
                    end, lscope)
                end
            end
        end
        if not books then
            -- 账号/地址切换窗口期缓存刚清空：不自行探活，保留旧首页等 doLogin 回填。
            if self._auth_switching then return end
            -- 冷启动无缓存：探活后异步拉书架，不阻塞主线程。
            if self._home_loading then return end
            self._home_loading = true
            local cold_cleanup
            if lscope and LC and type(LC.add_cleanup) == "function" then cold_cleanup = LC.add_cleanup(lscope, function() self._home_loading = false end) end
            local function clear_cold_loading()
                self._home_loading = false
                if cold_cleanup then
                    if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cold_cleanup) end
                    cold_cleanup = nil
                end
            end
            Perf.mark("boot_net", "cold=1")
            local cold_epoch = SHARED.services.backend.currentAuthEpoch(self)
            local function done_cold(ok, res)
                clear_cold_loading()
                if not SHARED.services.backend.isAuthEpoch(self, cold_epoch) then return end
                if not ok and res == "left_scope" then return end
                Perf.mark("boot_net_done", "ok=" .. tostring(ok) .. ",n=" .. tostring(ok and type(res) == "table" and #res or 0))
                local away = self._opening_book or SHARED.session:get("open_path")
                    or (self._shelf_view and not self._shelf_view._miu_closed)
                if ok and type(res) == "table" then
                    if #res > 0 then
                        self.meta_cache:putShelf(res)
                        if not away then SHARED.services.home.showHome(self, page) end
                    elseif not away then
                        self.meta_cache:clearShelf()
                        SHARED.services.home.showEmptyHome(self, page)
                    end
                elseif not away then
                    SHARED.services.backend.showBackendIssue(self, {
                        title = _("首页加载失败"),
                        msg = _("暂时取不到书架"),
                        note = _("可以先看本地缓存。"),
                    })
                end
            end
            local accepted = SHARED.services.backend.withBackend(self, function()
                local fetch = SHARED.hooks:get("fetchShelfAsync")
                if fetch then
                    fetch(self, done_cold)
                else
                    done_cold(false, nil)
                end
            end, { on_fail = clear_cold_loading })
            if not accepted then clear_cold_loading() end
            return
        end
        -- 只展示小说与漫画（过滤视频类条目）
        books = BookFilter.filterReadable(books) or {}
        seg("filtered")
        self._home_account_stale = false
        local has_books = #books > 0
        self._shelf_books = books
        local shelf_cols = Layout.shelf_grid(SHARED.services.settings_log.shelfLayoutMode(self))
        local shelf_home_rows = (shelf_cols == 3) and 1 or 2
        local per_page = shelf_cols * shelf_home_rows
        local total_pages = has_books and math.max(1, math.ceil(#books / per_page)) or 1
        page = tonumber(page) or self._home_shelf_page or 1
        if page < 1 then page = 1 end
        if page > total_pages then page = total_pages end
        self._home_shelf_page = page
        local page_books = {}
        local layout = nil
        local show_n = 0
        local defer_books, defer_page_books = {}, {}
        local cover_paths = {}
        local miui_books = {}
        local hero_book, hero = nil, nil
        if has_books then
            local start_i = (page - 1) * per_page + 1
            for _pi = start_i, math.min(#books, start_i + per_page - 1) do
                page_books[#page_books + 1] = books[_pi]
            end
            layout = Layout.shelf(#page_books)
            show_n = #page_books
            defer_books, defer_page_books = books, page_books
            seg("prefetch")
            cover_paths = SHARED.services.cover.prepareCovers(self, page_books, 1, show_n, layout, true)
            seg("covers")
            miui_books = BookMap.toShelfBooks(page_books, cover_paths)
            seg("data")
            -- hero = 最近读的书：优先按最后阅读时间（durChapterTime），无时间信息才回退章节号。
            local last_url = self._last_open_book_url or SHARED.services.settings_log.getSetting(self, "last_book_url", "")
            hero_book = self.meta_cache:pickRecent(books, last_url) or books[1]
            -- hero 不在当前书架页时单独备好封面，返回值必须合并回 cover_paths，否则 hero 封面空白。
            if cover_paths[hero_book] == nil then
                local ok_hero_cover, hero_covers = Safe.safe(function()
                    return SHARED.services.cover.prepareCovers(self, { hero_book }, 1, 1, layout, true)
                end)
                if ok_hero_cover and type(hero_covers) == "table" then
                    for hb, hp in pairs(hero_covers) do cover_paths[hb] = hp end
                end
            end
            hero = SHARED.services.home.heroInfo(self, hero_book, cover_paths)
            seg("hero")
        end
        self._hero_ref = hero   -- 自动验收用：hero_title flow 会换成长书名重排这张卡
        -- 右侧区域：上面时钟，下面本周阅读记录（每天打卡）
        -- 修复：本周统计随首页首帧同步构建，不再上屏后用空闲任务二次补刷，
        -- 避免「本周阅读」卡片比其他区域晚一拍出现。周统计查询已按时间范围在
        -- SQLite 内过滤，只返回少量行，同步开销可控。
        local week_stats = {}
        seg("hero_stats")
        local now_s = os.time()
        local fresh = _week_stats_cache and _week_stats_at and (now_s - _week_stats_at <= 60)
        if not fresh then
            _week_stats_at = now_s
            local ok_stats, stats = Safe.safe(function() return ReadingStats.getHomeStats() end)
            if ok_stats and type(stats) == "table" then _week_stats_cache = stats end
        end
        week_stats = _week_stats_cache or {}
        seg("week_stats")
        local nickname = api.accountDisplayName(self)
        -- 顶部连接状态：沿用已知状态；只有从未探测过才先显示「连接中」，随后由 health 检查纠正。
        local sync_ready = self._health_ok
        local sync_text = self._auth_invalid and _("未登录") or ActivityStatus.statusText(sync_ready)
        -- 同步状态通道的联通标志：此后若有后台操作，「已断开/连接中」会优先于「×中」显示。
        Safe.safe(function() ActivityStatus.setQuiet(sync_text, sync_ready and not self._auth_invalid) end)
        local now_time = os.date("%H:%M")
        local dev_status = ActivityStatus.device_status()
        local opts = {
            title = _("阅读X"),
            refresh_mode = refresh_mode,
            account_name = nickname,
            sync_text = sync_text,
            battery_text = dev_status.battery_text,
            -- 顶部时间由 header 直接渲染；补上初值，重建时不再出现「--:-- → 真实时间」的闪变。
            time_text = now_time,
            hero = hero,
            shelf_books = miui_books,
            shelf_columns = shelf_cols,
            shelf_home_rows = shelf_home_rows,
            shelf_title = _("我的书架"),
            empty_text = _("书架暂时是空的"),
            on_empty_account = function() SHARED.services.menu_entries.showAccountManage(self) end,
            on_shelf_all = function() SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books) end,
            -- 标题「共 N 本」用真实总藏书数，不随首页预览分页变化（与书架页一致）
            shelf_total = #books,
            shelf_page = page,
            shelf_pages = total_pages,
            home_actions = SHARED.services.home.buildHomeActions(self),
            tabs = {},
            shelf_subtabs = {},
            show_local_stats = true,
            local_stats = week_stats,
            show_clock_card = true,
            clock_text = now_time,
            date_text = HomeDate.format(),
            -- 「本地阅读」卡片：标题进本地书架，数据区进阅读记录
            on_local_stats = function() SHARED.services.local_books.showLocalBooks(self) end,
            on_stats_page = function() SHARED.services.reading_ops.showReadingStats(self) end,
            on_open_book = function(mbook) SHARED.services.open_book.openBook(self, mbook._xread_book) end,
            -- 长按封面 = 从书架移除（原来弹目录页，和短按进书重复了）
            on_hold_book = function(mbook) SHARED.services.cache_ops.removeBookFlow(self, mbook._xread_book) end,
            on_shelf_page = function(delta)
                local d = tonumber(delta) or 0
                if d > 0 then
                    Plog.dlog("home_shelf_page", "to_shelf first")
                    SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books)
                elseif d < 0 then
                    Plog.dlog("home_shelf_page", "no_prev_page")
                end
            end,
            -- 点「我的书架」标题 → 用首页已加载缓存进入插件书架页，避免重复请求失败弹错窗。
            on_shelf_title = function() SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books) end,
            on_quick_panel = function() SHARED.services.shelf.openShelf(self) end,
            on_menu = function() SHARED.services.menu_entries.showMorePanel(self) end,
            -- 点左上角「阅读X」标题呼出 KOReader 菜单（首页/书架/阅读记录…入口所在）
            on_header_title = function() SHARED.services.home.openReaderMenuFromHome(self) end,
            -- 点昵称区域 → 账号管理；点 Wi-Fi 图标 → 网络信息弹窗；点连接状态 → 地址管理
            on_account = function() SHARED.services.menu_entries.showAccountManage(self) end,
            on_wifi = function() env.Ctx.WifiInfo.show() end,
            on_sync = function() SHARED.services.server.showServerManage(self) end,
        }
        opts._lifecycle_scope = lscope
        -- 单实例：数据就绪后建新首页前先收掉旧首页，避免反复「首页 → 书架 → 返回」叠出多份旧首页。
        if self._home_view and not self._home_view._miu_closed then
            SHARED.services.home_ticker.stopHomeTicker(self)
            Safe.safe(function() UIManager:close(self._home_view) end)
        end
        -- 只关 _home_view 不够：HomeView 内部 live_widget 可能指向另一个仍在栈里的首页实例，show 会原地更新它并返回；若它被文件管理器盖住，首页就永远出不来。
        Safe.safe(function() MiuiHome.close() end)
        self._home_view = nil
        seg("before_show")
        local view = MiuiHome.show(opts)
        seg("show")
        Perf.finish("home_build", "page_books=" .. tostring(#page_books))
        Perf.flush_parts("home_build.", "page_books=" .. tostring(#page_books))
        Timer.after(Timer.key_for(self, "home.perf_mark"), 0, function()
            Perf.mark("home_painted")
        end, lscope)
        if has_books then
            Timer.after(Timer.key_for(self, "home.prefetch"), 0.05, function()
                Safe.safe(function() SHARED.services.prefetch._prefetchRecentChapters(self, defer_books, defer_page_books) end)
            end, lscope)
        end
        self._home_view = view
        SHARED.runtime:set("home_view", view)
        -- 首屏封面队列是否还在跑：更新提示要等它结束再弹（见 _notifyUpdateWhenHomeReady）
        self._home_covers_busy = has_books
        if has_books then
            SHARED.services.cover._queueMissingCovers(self, page_books, 1, show_n, layout, miui_books, view,
                function(i)
                    if miui_books[i] then view:updateBook(miui_books[i].bookId) end
                end,
                function() self._home_covers_busy = false end)
            -- hero 封面异步补救：不在当前书架页/缓存未好时单独拉一张，只刷新最近阅读卡（不动整页）。
            if hero and hero_book and not hero.cover_path
                and self.cover_cache:sourceFor(hero_book) then
                local on_hero_cover = function(p)
                    if not p or self._home_view ~= view then return end
                    hero.cover_path, hero.home_cover_path = p, p
                    Safe.safe(function() MiuiHome.update_hero(hero) end)
                end
                SHARED.services.cover._fetchCoverAsync(self, hero_book, layout.cover_w, layout.cover_h,
                    (LC and LC.bind and LC.bind(view._lifecycle_scope, on_hero_cover)) or on_hero_cover)
            end
        end
        -- 首页定时器：时钟每 30s 走字；服务器连接状态每 60s 测一次（异常时明确显示）
        SHARED.services.home_ticker.startHomeTicker(self, view)
        -- 无封面书籍定时静默拉取：后端稍后生成封面后自动补上
        if has_books then
            SHARED.services.cover._startCoverRetryLoop(self, view, function(b)
                Safe.safe(function() view:updateBook(tostring(b.bookUrl)) end)
            end)
        end
        -- 自动检查更新：首页起来后错峰查一次，发现新版才提示（失败无声）
        SHARED.services.update.quietUpdateCheck(self, 45)
        -- 看书时攒下的「发现新版本」提示，回到首页再补一次
        if self._update_pending_notice then
            self._update_pending_notice = nil
            Timer.after(Timer.key_for(self, "home.update_notice"), 1.0, function()
                if self._home_view == view then SHARED.services.update._notifyUpdateWhenHomeReady(self) end
            end, lscope)
        end
    end
    api.showEmptyHome = function(self, page, refresh_mode)
        self._home_force_empty_once = true
        local res = api.showHome(self, page or 1, refresh_mode)
        self._home_force_empty_once = nil
        return res
    end
end
return M
