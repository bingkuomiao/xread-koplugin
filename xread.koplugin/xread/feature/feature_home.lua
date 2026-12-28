-- xread.koplugin/xread/home.lua
local Safe = require("xread.core.err").scope("featurehome")
local Context = require("xread.core.context")
local MessageBox = require("xread.panels.message_box")
local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Layout = require("xread.uikit.layout")
local MiuiHome = require("xread.home.home_view")
local HeroInfo = require("xread.home.hero_info")
local Repaint = require("xread.uikit.repaint")
local ProgressToast = require("xread.panels.progress_toast")
local ActivityStatus = require("xread.core.activity_status")
local Err = require("xread.core.err")
local WallClock = require("xread.core.timer"); local Timer = WallClock
local Night = require("xread.reader.reader_night")
local Subproc = require("xread.core.subproc")
local Json = require("xread.core.json")
local M = {}
-- 首页重建合并窗口（秒）
local HOME_REBUILD_MIN_INTERVAL = 0.6
function M.setup(env)
    local XRead = env.XRead; local _watchMenuCloseRepaint; local SHARED = env.SHARED; local api = SHARED.services.home or {}; SHARED.services.home = api
    local HomeSync = require("xread.feature.home_sync").setup{
        SHARED = SHARED, Safe = Safe, Err = Err, Autotest = Autotest, Subproc = Subproc, Json = Json,
        ProgressToast = ProgressToast, MessageBox = MessageBox, Repaint = Repaint, WallClock = WallClock }
    function api.heroInfo(self, hero_book, cover_paths) return HeroInfo.build(self, hero_book, cover_paths, SHARED) end
    SHARED.hooks:register("scheduleSilentOrderSync", "feature_home", function(plugin, delay) HomeSync.scheduleSilentOrderSync(plugin, delay) end)
    api.openHome = function(self)
        SHARED.hooks:call("scheduleSilentOrderSync", self, 0.5)
        if not (Context.current(self) and Context.current(self).document) then
            SHARED.services.reader_close.releaseReadingState(self, "open_home", true)
        end
        -- 本地已有书架缓存直接渲染；首次无缓存才联网（先 2.5s 探活）。
        local cached = self.meta_cache:getShelf(nil)
        if cached and #cached > 0 then
            SHARED.services.home.showHome(self)
            return
        end
        -- 首次使用、本地没有缓存：唯一必须联网的情况，先做 2.5s 探活
        SHARED.services.backend.withBackend(self, function()
            SHARED.services.backend.runQuiet(self, function()
                if SHARED.services.backend.ensureLogin(self) then SHARED.services.home.showHome(self) end
            end)
        end)
    end
    local _auto_env = os.getenv("XREAD_AUTOTEST")
    local _flow_env = os.getenv("XREAD_AUTOTEST_FLOW")
    if (_auto_env and _auto_env ~= "") or (_flow_env and _flow_env ~= "") then
        local ok_dev, dev_home = Err.safe("misc", "autotest.home.load", nil,
            require, "dev.autotest_home_flow")
        if ok_dev and dev_home and dev_home.install then
            dev_home.install(env)
        end
    end
    local function precise_now()
        local ok, socket = Err.safe("misc", "home.socket", nil, require, "socket")
        if ok and socket and socket.gettime then return socket.gettime() end
        return os.time()
    end
    local function live_home(plugin)
        local fn = SHARED.services.home and SHARED.services.home.liveView
        if fn then
            local hv = fn(plugin)
            if hv and not hv._miu_closed then return hv end
        end
        local hv = plugin and plugin._home_view
        return (hv and not hv._miu_closed) and hv or nil
    end
    api.rebuildHomeNow = function(self)
        if self._opening_book or SHARED.session:get("open_path") then return end
        if self._shelf_view and not self._shelf_view._miu_closed then return end
        if not live_home(self) then return end
        self._home_rebuild_at = precise_now()
        Err.safe("misc", "home.show", nil, function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
    end
    api.refreshHomeIfOpen = function(self)
        if self._opening_book or SHARED.session:get("open_path") then return end
        if self._shelf_view and not self._shelf_view._miu_closed then return end
        if not live_home(self) then return end
        local now = precise_now()
        local last = tonumber(self._home_rebuild_at) or 0
        local elapsed = now - last
        if elapsed < HOME_REBUILD_MIN_INTERVAL then
            -- 刚重建过：撤销上一个待执行的合并重建，按最新状态再排一次
            Repaint.debounce("home.rebuild", HOME_REBUILD_MIN_INTERVAL - elapsed, function()
                api.rebuildHomeNow(self)
            end)
            return
        end
        Repaint.cancel("home.rebuild")
        api.rebuildHomeNow(self)
    end
    local function loginAsync(plugin, address, username, password, cb) return HomeSync.loginAsync(plugin, address, username, password, cb) end
    SHARED.hooks:register("loginAsync", "feature_home", loginAsync)
    local function fetchShelfAsync(plugin, cb) return HomeSync.fetchShelfAsync(plugin, cb) end
    SHARED.hooks:register("fetchShelfAsync", "feature_home", fetchShelfAsync)
    -- 最近阅读卡片右上角刷新：只更新 hero 一张卡；网络请求放子进程，不阻塞首页。
    api.refreshRecentBook = function(self)
        if Autotest.enabled() then
            Autotest.log("hero_refresh tapped shown=" .. tostring(MiuiHome.is_shown()))
        end
        if not MiuiHome.is_shown() or self._opening_book or SHARED.session:get("open_path") then return end
        if self._hero_refresh_pending then return end
        self._hero_refresh_pending = true
        fetchShelfAsync(self, function(ok, books)
            self._hero_refresh_pending = nil
            if not ok or type(books) ~= "table" then
                Timer.next_tick(function()
                    MessageBox.toast(_("最近阅读暂时取不到，先看缓存内容。"), 2.5)
                end, Timer.app_scope())
                return
            end
            if #books == 0 then
                if Autotest.enabled() then Autotest.log("hero_refresh empty books=0 no_notice") end
                return
            end
            if self._opening_book or SHARED.session:get("open_path") or not MiuiHome.is_shown() then return end
            Safe.safe(function()
                local local_books = self.meta_cache:getShelf(nil)
                books = self.meta_cache:mergeShelf(books, local_books) or books
                self.meta_cache:putShelf(books)
            end)
            local last_url = self._last_open_book_url or SHARED.services.settings_log.getSetting(self, "last_book_url", "")
            local hero_book = self.meta_cache:pickRecent(books, last_url) or books[1]
            local layout = Layout.shelf(1)
            local cover_paths = SHARED.services.cover.prepareCovers(self, { hero_book }, 1, 1, layout, true)
            -- 本地还没缓存封面时，刷新后异步补一张；否则「刷新」只会把空白封面
            -- 再画一遍，看起来像按钮没生效。
            local hero_src = self.cover_cache:sourceFor(hero_book)
            if cover_paths[hero_book] == nil and hero_src then
                SHARED.services.cover._fetchCoverAsync(self, hero_book, layout.cover_w, layout.cover_h, function(p)
                    if not p or not MiuiHome.is_shown() or self._opening_book then return end
                    local hero2 = api.heroInfo(self, hero_book, { [hero_book] = p })
                    hero2.cover_path, hero2.home_cover_path = p, p
                    Err.safe("misc", "home.hero", nil, function() MiuiHome.update_hero(hero2) end)
                end)
            end
            local hero = api.heroInfo(self, hero_book, cover_paths)
            local updated = MiuiHome.update_hero(hero)
            if not updated then
                -- 几何变化导致局部刷新失败：退回整页重建兜底
                Err.safe("misc", "home.refresh", nil, function() api.refreshHomeIfOpen(self) end)
            end
        end)
    end
    -- 首页点左上角标题：呼出 KOReader 原生菜单，并直接落进「阅读X」这一层
    local function _enterXReadMenuLevel(self, menu)
        local container = menu and menu.menu_container
        local mm = container and container[1]
        if not mm then return false end
        local want_sub, want_text = self._xreadMenuSub, self._xreadMenuText
        local function is_target(item)
            if type(item) ~= "table" then return false end
            local st = item.sub_item_table
            if want_sub and st == want_sub then return true end
            return st ~= nil and #st > 0 and want_text ~= nil
                and tostring(item.text or "") == tostring(want_text)
        end
        local function find_in(tbl)
            for _i, item in ipairs(tbl or {}) do
                if is_target(item) then return item end
            end
            return nil
        end
        -- 当前页签里就有（正常情况：工具页签）——等价于点它一下
        local item = find_in(mm.item_table)
        if item and type(mm.onMenuSelect) == "function" then
            Err.safe("misc", "home.menu.select", nil, function() mm:onMenuSelect(item) end)
            return true
        end
        -- 落在别的页签：先切过去，再点
        for ti, tab in ipairs(mm.tab_item_table or {}) do
            if find_in(tab) then
                if Err.safe("misc", "home.menu.tab", nil, function() mm:switchMenuTab(ti) end) then
                    -- 页签高亮跟着切，否则画面停在旧页签的图标上、内容却是「阅读X」的条目
                    Safe.safe(function()
                        if mm.bar and type(mm.bar.switchToTab) == "function" then
                            mm.bar:switchToTab(ti)
                        end
                    end)
                    local item2 = find_in(mm.item_table)
                    if item2 then
                        Err.safe("misc", "home.menu.select2", nil, function() mm:onMenuSelect(item2) end)
                        return true
                    end
                end
                break
            end
        end
        return false
    end
    api.openReaderMenuFromHome = function(self)
        local function top_widget()
            local stack = UIManager._window_stack or {}
            local last = stack[#stack]
            return last and last.widget or nil
        end
        -- 返回首页后 Context/SHARED.runtime.ui 可能仍指着已关闭的 ReaderUI；真正还活着的是 FileManager，必须也进候选。
        local ok_fm, FileManager = Safe.probe(require, "apps/filemanager/filemanager")
        local fm_inst = ok_fm and FileManager and FileManager.instance or nil
        local function reader_alive(ui)
            local m = type(ui) == "table" and ui.menu
            return type(m) == "table" and type(m.onShowMenu) == "function" and Context.in_stack(ui) and tostring(m.name or ""):lower():find("readermenu", 1, true) ~= nil
        end
        local fm_ready = fm_inst and type(fm_inst.menu) == "table"
            and type(fm_inst.menu.onShowMenu) == "function"
        if ok_fm and FileManager and not fm_ready
            and not (reader_alive(Context.current(self)) or reader_alive(SHARED.runtime:get("ui"))) then
            Safe.safe(function() FileManager:showFiles() end)
            fm_inst = FileManager.instance
            Safe.safe(function() MiuiHome.raise() end)
        end
        local candidates = {}
        local function add_candidate(ui)
            if type(ui) ~= "table" then return end
            local menu = type(ui.menu) == "table" and ui.menu or nil
            -- 已退出窗口栈的 ReaderUI（即使 document 未释放）调 ReaderMenu 只会静默失败；FileManagerMenu 不受影响。
            local reader_menu = menu and tostring(menu.name or ""):lower():find("readermenu", 1, true)
            if reader_menu and not Context.in_stack(ui) then
                logger.dbg("xread menu candidate skip off-stack ReaderUI")
                return
            end
            candidates[#candidates + 1] = ui
        end
        add_candidate(Context.current(self))
        add_candidate(fm_inst)
        add_candidate(fm_inst and fm_inst.ui or nil)
        add_candidate(SHARED.runtime:get("fm") and SHARED.runtime:get("fm").ui or nil)
        add_candidate(SHARED.runtime:get("ui"))
        add_candidate(SHARED.runtime:get("fm"))
        local seen = {}
        for _, ui in ipairs(candidates) do
            local menu = type(ui) == "table" and ui.menu or nil
            if menu and type(menu.onShowMenu) == "function" and not seen[menu] then
                seen[menu] = true
                if Autotest.enabled() then
                    Autotest.log(string.format(
                        "menu.probe ui=%s menu=%s doc=%s in_stack=%s fm=%s shared_fm=%s",
                        tostring(ui.name), tostring(menu.name), tostring(ui.document ~= nil),
                        tostring(Context.in_stack(ui)), tostring(ui == fm_inst),
                        tostring(ui == SHARED.runtime:get("fm"))))
                end
                if menu.menu_container then
                    if Context.in_stack(menu.menu_container) then
                        logger.warn("[XRead][menu_stale] close residual container ui=" .. tostring(ui.name))
                        Safe.safe(function() UIManager:close(menu.menu_container) end)
                        Safe.safe(function() Repaint.commit() end)
                    end
                    menu.menu_container = nil
                end
                local before = top_widget()
                Err.safe("misc", "home.menu.show", nil, function() menu:onShowMenu() end)
                Safe.safe(function() Repaint.flush_deferred() end) -- 原生菜单不经 Overlay：立即解冻补脏，不等 0.25s watchdog
                local after = top_widget()
                local shown = menu.menu_container ~= nil
                if shown and after == before then
                    local in_stack = false
                    for _j, entry in ipairs(UIManager._window_stack or {}) do
                        if entry and entry.widget == menu.menu_container then in_stack = true break end
                    end
                    shown = in_stack or (#(UIManager._window_stack or {}) == 0)
                end
                if shown then
                    self._last_home_menu = menu
                    if Autotest.enabled() then Autotest.log("header_title menu_ok") end
                    Err.safe("misc", "home.menu.watch", nil, function() _watchMenuCloseRepaint(self, menu) end)
                    -- 菜单画出来之后再进一层，落到「阅读X」的六条功能项上。
                    Timer.next_tick(function()
                        Err.safe("misc", "home.menu.enter", nil, function() _enterXReadMenuLevel(self, menu) end)
                    end, Timer.app_scope())
                    return
                end
            end
        end
        -- 全部失败时给一条可见提示；不重弹「更多」，否则会像点系统管理没反应。
        if Autotest.enabled() then Autotest.log("header_title fallback notice") end
        MessageBox.toast(_("系统菜单暂时打不开，请稍后再试"), 3)
    end
    function _watchMenuCloseRepaint(self, menu)
        self._menu_watch_gen = (self._menu_watch_gen or 0) + 1
        local gen = self._menu_watch_gen
        local ticks = 0
        local tick
        tick = function()
            if gen ~= self._menu_watch_gen then return end
            ticks = ticks + 1
            if ticks > 62 then return end          -- 0.4s × 62 ≈ 25s
            local still_open = type(menu) == "table" and menu.menu_container ~= nil
            if still_open then
                Repaint.debounce("home.menu_close_repaint", 0.4, tick)
                return
            end
            local home = self._home_view
            if home and home._miu_closed then return end
            local stack = UIManager._window_stack or {}
            local top = stack[#stack] and stack[#stack].widget
            if home and top and top ~= home then
                Repaint.debounce("home.menu_close_repaint", 0.4, tick)
                return
            end
            local ok, Repaint = Err.safe("misc", "home.repaint.load", nil, require, "xread.uikit.repaint")
            local mode = "ui"
            if ok and Repaint and Repaint.transition_mode then
                Safe.safe(function() mode = Repaint.transition_mode() end)
            end
            if mode == "full" and ok and Repaint and Repaint.commit then
                Repaint.commit()
            else
                Err.safe("misc", "home.ui.dirty", nil, function() Repaint.setDirty("all", mode) end)
            end
            if Autotest.enabled() then Autotest.log("menu_close_repaint mode=" .. mode) end
        end
        Repaint.debounce("home.menu_close_repaint", 0.4, tick)
    end
    -- 首页「同步」：把插件本地记录的书籍进度推到后端。
    api.syncProgressFromHome = function(self, opts) return HomeSync.syncProgressFromHome(self, opts) end
    -- 搜书并加入书架：按书名搜启用书源，结果点一下即 saveBook
    api.searchAndAddBook = function(self)
        local prev = self._search_dialog
        if prev and UIManager:isWidgetShown(prev) then return end
        self._search_dialog = nil
        local InputDialog = require("ui/widget/inputdialog")
        local d
        d = InputDialog:new{
            title = _("搜索书籍"),
            input = "",
            input_type = "string",
            buttons = {{
                { text = _("取消"), callback = function() if self._search_dialog == d then self._search_dialog = nil end Repaint.close(d) end },
                { text = _("搜索"), is_enter_default = true, callback = function()
                    local kw = d:getInputValue()
                    if self._search_dialog == d then self._search_dialog = nil end
                    Repaint.close(d)
                    if not kw or kw == "" then return end
                    SHARED.services.backend.withBackend(self, function()
                    SHARED.services.backend.runQuiet(self, function()
                        if not SHARED.services.backend.ensureLogin(self) then return end
                        local found = nil
                        local ok_s, sources = Err.safe("misc", "home.sources", nil, function() return self.client:getBookSources() end)
                        if ok_s and type(sources) == "table" then
                            -- 单源短超时，坏源不拖死搜索（超时随请求传入，不碰全局 http.TIMEOUT）
                            for _si, s in ipairs(sources) do
                                if s.enabled and s.bookSourceUrl then
                                    local ok_r, res = Safe.safe(function()
                                        return self.client:searchBook(kw, s.bookSourceUrl, 8)
                                    end)
                                    if ok_r and type(res) == "table" and #res > 0 then
                                        found = res
                                        break
                                    end
                                end
                            end
                        end
                        Timer.next_tick(function()
                            if not found or #found == 0 then
                                local ok_e, Empty = Err.safe("misc", "home.empty.load", nil, require, "xread.uikit.empty_state")
                                if ok_e and Empty then
                                    local dialog
                                    dialog = Empty.dialog("search", {
                                        title = T(_("没有找到「%1」"), tostring(kw)),
                                        hint = _("换个关键词，或检查书源是否可用"),
                                        on_close = function() UIManager:close(dialog) end,
                                    })
                                    UIManager:show(dialog)
                                    if Autotest.enabled() then
                                        Autotest.log("empty_state kind=search kw=" .. tostring(kw))
                                    end
                                else
                                    SHARED.services.feedback.showInfo(self, T(_("没有找到：%1"), tostring(kw)))
                                end
                                return
                            end
                            local items = {}
                            for _ri, r in ipairs(found) do
                                items[#items + 1] = {
                                    label = tostring(r.name or "?") .. "　" .. tostring(r.author or ""),
                                    callback = function()
                                        SHARED.services.backend.runQuiet(self, function()
                                            local ok_save = Err.safe("misc", "home.book.save", nil, function() self.client:batchBooks({ r }, "upsert") end)
                                            Err.safe("misc", "home.shelf.clear", nil, function() self.meta_cache:clearShelf() end)
                                            Timer.next_tick(function()
                                                if not ok_save then SHARED.services.feedback.showInfo(self, _("加入书架失败")) end
                                            end, Timer.app_scope())
                                        end)
                                    end,
                                }
                            end
                            SHARED.services.menu_entries.showMoreListPanel(self, _("搜索结果"), items,
                                { hint = _("点击条目加入书架；点右上角 ✕ 或弹窗外区域返回。") })
                        end, Timer.app_scope())
                    end)
                    end)
                end },
            }},
        }
        self._search_dialog = d
        UIManager:show(d)
        Timer.next_tick(function()
            Err.safe("misc", "home.keyboard", nil, function() d:onShowKeyboard() end)
        end, Timer.app_scope())
    end
    -- 首页中部功能按钮排（更新/搜索/同步/夜晚/设置）
    api.buildHomeActions = function(self)
        return {
            { icon_key = "refresh", label = _("更新"), callback = function()
                if self._home_update_pending then return end
                self._home_update_pending = true
                if Autotest.enabled() then Autotest.log("refresh_tap") end
                Err.safe("misc", "home.activity.set", nil, function() ActivityStatus.set(_("更新中")) end)
                local function done()
                    self._home_update_pending = nil
                    Err.safe("misc", "home.activity.clear", nil, function() ActivityStatus.clear() end)
                end
                -- withBackend 在地址为空/冷却期会直接返回 false 且不走 on_fail，
                -- 这里兜底清状态，避免「更新中」残留在状态栏。
                local started = SHARED.services.backend.withBackend(self, function()
                    if not SHARED.services.backend.ensureLogin(self) then done() return end
                    fetchShelfAsync(self, function(ok, books)
                        Err.safe("misc", "home.update.cb", nil, function()
                            if ok and type(books) == "table" and #books > 0 then
                                Safe.safe(function()
                                    local local_books = self.meta_cache:getShelf(nil)
                                    books = self.meta_cache:mergeShelf(books, local_books) or books
                                    self.meta_cache:putShelf(books)
                                end)
                                if not self._opening_book and not SHARED.session:get("open_path")
                                    and not (self._shelf_view and not self._shelf_view._miu_closed) then
                                    SHARED.services.home.showHome(self, self._home_shelf_page or 1)
                                elseif self._home_view and not self._home_view._miu_closed then
                                    api.refreshHomeIfOpen(self)
                                end
                            elseif not self._opening_book and not SHARED.session:get("open_path") then
                                if not (self._shelf_view and not self._shelf_view._miu_closed) then
                                    SHARED.services.home.showHome(self, self._home_shelf_page or 1)
                                end
                                Timer.next_tick(function()
                                    SHARED.services.backend.showBackendIssue(self, {
                                        title = _("更新失败"), msg = _("书架暂时更新不了"),
                                        note = _("当前显示缓存内容。"),
                                    })
                                end, Timer.app_scope())
                            end
                        end)
                        done()
                    end)
                end, { on_fail = done })
                if not started then done() end
            end },
            { icon_key = "search", label = _("搜索"), callback = function() api.searchAndAddBook(self) end },
            { icon_key = "sync", label = _("同步"), callback = function() api.syncProgressFromHome(self) end },
            {
                -- 首页夜晚：月亮=当前日间（点击进夜晚），太阳=当前夜晚（点击回日间）
                icon_key = (function()
                    local ok, Screen = Err.safe("misc", "home.screen.load", nil, function() return require("device").screen end)
                    return (ok and Screen and Screen.night_mode) and "sun" or "night"
                end)(),
                label = _("夜晚"),
                callback = function()
                    -- 立即生效：走 KOReader 官方事件（全局反色+重绘），再重建首页让图标/文案同步切换
                    Night.toggleNightMode(self, { defer_commit = true })
                    self._home_skip_skeleton = true
                    local ok_build, err_build = Err.safe("main", "home.night.rebuild", nil,
                        function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
                    self._home_skip_skeleton = nil
                    if not ok_build then logger.warn("xread home rebuild after night toggle failed:", tostring(err_build)); Repaint.commit() end
                end,
            },
            { icon_key = "settings", label = _("设置"), callback = function() SHARED.services.menu_entries.showSettings(self) end },
        }
    end
    require("xread.home.home_screen").setup(env)
    require("xread.home.home_ticker").setup(env)
    require("xread.book.bookshelf_view").setup{ XRead = XRead }
end
return M
