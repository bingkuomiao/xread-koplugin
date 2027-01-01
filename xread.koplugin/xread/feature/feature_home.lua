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
local Poll = package.loaded["xread.core.poll"] or require("xread.core." .. "poll")
local Json = require("xread.core.json")
local M = {}
local HOME_REBUILD_MIN_INTERVAL = 0.6
function M.setup(env)
    local XRead = env.XRead; local _watchMenuCloseRepaint; local SHARED = env.SHARED; local api = SHARED.services.home or {}; SHARED.services.home = api
    -- 近期书统一通过 meta_cache:pickRecent 选择，feature_home 不自行比较 durChapterTime。
    local HomeSync = require("xread.feature.home_sync").setup{ SHARED = SHARED, Safe = Safe, Err = Err, Autotest = Autotest, Subproc = Subproc, Json = Json, ProgressToast = ProgressToast, MessageBox = MessageBox, Repaint = Repaint, WallClock = WallClock, LocalUtil = env.LocalUtil }
    -- 首页 Hero 封面异步补全由 home_screen 统一调用 SHARED.services.cover._fetchCoverAsync(self, ...) 触发。
    function api.heroInfo(self, hero_book, cover_paths) return HeroInfo.build(self, hero_book, cover_paths, SHARED) end
    SHARED.hooks:register("scheduleSilentOrderSync", "feature_home", function(plugin, delay) HomeSync.scheduleSilentOrderSync(plugin, delay) end)
    api.openHome = function(self)
        SHARED.hooks:call("scheduleSilentOrderSync", self, 0.5)
        if not (Context.current(self) and Context.current(self).document) then
            SHARED.services.reader_close.releaseReadingState(self, "open_home", true)
        end
        local open_token = {}
        self._home_open_token = open_token
        local cached = self.meta_cache:getShelf(nil)
        if cached and #cached > 0 then
            SHARED.services.home.showHome(self)
            return
        end
        local function still_current()
            if self._home_open_token ~= open_token then return false end
            local ui = Context.current(self)
            if ui and ui.document then return false end
            if self._opening_book or SHARED.session:get("open_path") then return false end
            if self._shelf_view and not self._shelf_view._miu_closed then return false end
            if self._local_view and not self._local_view._miu_closed then return false end
            return true
        end
        local function open_after_login(ok)
            if ok and still_current() then SHARED.services.home.showHome(self) end
        end
        SHARED.services.backend.withBackend(self, function()
            if not still_current() then return end
            SHARED.services.backend.ensureLoginAsync(self, open_after_login)
        end)
    end
    local _auto_env = os.getenv("XREAD_AUTOTEST")
    local _flow_env = os.getenv("XREAD_AUTOTEST_FLOW")
    if (_auto_env and _auto_env ~= "") or (_flow_env and _flow_env ~= "") then
        local ok_dev, dev_home = Err.safe("misc", "autotest.home.load", nil, require, "dev.autotest_home_flow"); if ok_dev and dev_home and dev_home.install then dev_home.install(env) end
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
        if SHARED.services.home.shelfCoversHome and SHARED.services.home.shelfCoversHome(self) then return end
        if not live_home(self) then return end
        self._home_rebuild_at = precise_now()
        Err.safe("misc", "home.show", nil, function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
    end
    api.refreshHomeIfOpen = function(self)
        if self._opening_book or SHARED.session:get("open_path") then return end
        if SHARED.services.home.shelfCoversHome and SHARED.services.home.shelfCoversHome(self) then return end
        if not live_home(self) then return end
        local now = precise_now()
        local last = tonumber(self._home_rebuild_at) or 0
        local elapsed = now - last
        if elapsed < HOME_REBUILD_MIN_INTERVAL then
            Repaint.debounce("home.rebuild", HOME_REBUILD_MIN_INTERVAL - elapsed, function()
                api.rebuildHomeNow(self)
            end)
            return
        end
        Repaint.cancel("home.rebuild")
        api.rebuildHomeNow(self)
    end
    local function loginAsync(plugin, address, username, password, cb, opts) return HomeSync.loginAsync(plugin, address, username, password, cb, opts) end
    SHARED.hooks:register("loginAsync", "feature_home", loginAsync)
    local function fetchShelfAsync(plugin, cb) return HomeSync.fetchShelfAsync(plugin, cb) end
    SHARED.hooks:register("fetchShelfAsync", "feature_home", fetchShelfAsync)
    api.refreshRecentBook = function(self)
        if Autotest.enabled() then
            Autotest.log("hero_refresh tapped shown=" .. tostring(MiuiHome.is_shown()))
        end
        if not MiuiHome.is_shown() or self._opening_book or SHARED.session:get("open_path") then return end
        if self._hero_refresh_pending then return end
        self._hero_refresh_pending = true
        local refresh_token = {}
        self._hero_refresh_token = refresh_token
        local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
        local LC = SHARED.services.lifecycle
        local home_scope = LC and type(LC.current) == "function" and LC.current("home") or nil
        fetchShelfAsync(self, function(ok, books)
            if self._hero_refresh_token == refresh_token then
                self._hero_refresh_token = nil
                self._hero_refresh_pending = nil
            end
            if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then return end
            if not ok and books == "left_scope" then return end
            if not ok or type(books) ~= "table" then
                Timer.next_tick(function()
                    if not MiuiHome.is_shown() or not live_home(self) then return end
                    MessageBox.toast(_("最近阅读暂时取不到，先看缓存内容。"), 2.5)
                end, home_scope or Timer.app_scope())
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
            -- 刷新按钮同时刷新 Hero 与「我的书架」区域，避免只换 Hero、书架顺序保持旧缓存。
            local refreshed = false
            Safe.safe(function()
                local hv = SHARED.services.home.liveView and SHARED.services.home.liveView(self)
                    or self._home_view
                if hv and type(SHARED.services.home.refreshHomeInPlace) == "function" then
                    refreshed = SHARED.services.home.refreshHomeInPlace(self, hv, self._home_shelf_page or 1) == true
                end
            end)
            if not refreshed then
                Err.safe("misc", "home.refresh", nil, function() api.refreshHomeIfOpen(self) end)
            end
        end)
    end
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
        local item = find_in(mm.item_table)
        if item and type(mm.onMenuSelect) == "function" then
            Err.safe("misc", "home.menu.select", nil, function() mm:onMenuSelect(item) end)
            return true
        end
        for ti, tab in ipairs(mm.tab_item_table or {}) do
            if find_in(tab) then
                if Err.safe("misc", "home.menu.tab", nil, function() mm:switchMenuTab(ti) end) then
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
        local ok_fm, FileManager = Safe.probe(require, "apps/filemanager/filemanager")
        local fm_inst = ok_fm and FileManager and FileManager.instance or nil
        local ok_r, ReaderUI = Safe.probe(require, "apps/reader/readerui")
        local reader_inst = ok_r and ReaderUI and ReaderUI.instance or nil
        local function alive_ui(ui)
            if type(ui) ~= "table" or not Context.in_stack(ui) then return false end
            if ui.document then return true end
            local m = type(ui.menu) == "table" and ui.menu or nil
            return type(m) == "table" and type(m.onShowMenu) == "function"
                and tostring(m.name or ""):lower():find("readermenu", 1, true) ~= nil
        end
        local function reader_alive(ui)
            if alive_ui(ui) then return true end
            return reader_inst ~= nil and reader_inst ~= ui and alive_ui(reader_inst)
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
            local reader_menu = menu and tostring(menu.name or ""):lower():find("readermenu", 1, true)
            if reader_menu and not Context.in_stack(ui) then
                logger.dbg("xread menu candidate skip off-stack ReaderUI")
                return
            end
            candidates[#candidates + 1] = ui
        end
        add_candidate(Context.current(self))
        add_candidate(reader_inst)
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
                        Err.safe("misc", "home.repaint.commit", nil, function() Repaint.commit() end)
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
                    Timer.next_tick(function()
                        Err.safe("misc", "home.menu.enter", nil, function() _enterXReadMenuLevel(self, menu) end)
                    end, Timer.app_scope())
                    return
                end
            end
        end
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
    api.syncProgressFromHome = function(self, opts) return HomeSync.syncProgressFromHome(self, opts) end
    local function addSearchResultToShelf(self, r, home_scope, alive, LC)
        ProgressToast.show(_("正在加入书架…"), { title = _("加入书架"), activity = _("保存中"), ack = true, key = "home_add" })
        local task_add, add_finished, add_cleanup
        local function remove_add_cleanup()
            if add_cleanup and LC and type(LC.remove_cleanup) == "function" then
                LC.remove_cleanup(add_cleanup)
            end
            add_cleanup = nil
        end
        local function finish_add(ok_save, _data, save_err)
            if add_finished then return end
            add_finished = true
            remove_add_cleanup()
            Safe.safe(function() ProgressToast.close_if("home_add") end)
            if not alive() then return end
            if not ok_save then return SHARED.services.feedback.showInfo(self, _("加入书架失败") .. (save_err and ("：" .. tostring(save_err)) or "")) end
            local cache_ops = SHARED.services.cache_ops
            if cache_ops and type(cache_ops.clearBookRemovedState) == "function" then
                Safe.safe(function() cache_ops.clearBookRemovedState(self, r) end)
            end
            -- 不先清空本地书架：拉取失败、被取消或离页（left_scope）时保留原有缓存，
            -- 成功拉回后再与当前缓存合并，避免新增一本书却把整个本地书架清空。
            fetchShelfAsync(self, function(ok_shelf, books)
                if not alive() then return end
                if ok_shelf and type(books) == "table" and #books > 0 then
                    Safe.safe(function()
                        self.meta_cache:putShelf(self.meta_cache:mergeShelf(books, self.meta_cache:getShelf(nil) or {}) or books)
                        api.refreshHomeIfOpen(self)
                    end)
                end
            end)
        end
        if home_scope and LC and type(LC.add_cleanup) == "function" then
            add_cleanup = LC.add_cleanup(home_scope, function()
                add_cleanup = nil
                if add_finished then return end
                add_finished = true
                Safe.safe(function() if task_add then task_add.cancel() end end)
                Safe.safe(function() ProgressToast.close_if("home_add") end)
            end)
        end
        local new_task, add_err = SHARED.services.backend.clientTask(self, "home.add", function(c) return c:batchBooks({ r }, "upsert") end,
            finish_add, { timeout = 20, scope = home_scope or Timer.app_scope() })
        task_add = new_task
        if not task_add and add_err ~= "unavailable" then finish_add(false, nil, add_err or "无法启动后台任务") end
    end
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
                    local LC = SHARED.services.lifecycle
                    local home_scope = LC and type(LC.current) == "function" and LC.current("home")
                        or Timer.home_scope() or Timer.app_scope()
                    local function alive()
                        return not home_scope or not LC or type(LC.alive) ~= "function" or LC.alive(home_scope)
                    end
                    SHARED.services.backend.withBackend(self, function()
                        if not alive() then return end
                        SHARED.services.backend.ensureLoginAsync(self, function(ok_login)
                            if not ok_login or not alive() then return end
                            local task, finished, cleanup_entry
                            local function finish_search(msg)
                                if finished then return end
                                finished = true
                                if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then
                                    LC.remove_cleanup(cleanup_entry)
                                end
                                cleanup_entry = nil
                                Safe.safe(function() ProgressToast.close_if("home_search") end)
                                if not alive() then return end
                                if msg then SHARED.services.feedback.showInfo(self, msg) end
                            end
                            ProgressToast.show(_("正在搜索书源…"), { title = _("搜索书籍"), activity = _("搜索中"),
                                buttons = true, only_cancel = true, key = "home_search",
                                on_close = function()
                                    if finished then return end
                                    finished = true
                                    Safe.safe(function() if task then task.cancel() end end)
                                end })
                            if home_scope and LC and type(LC.add_cleanup) == "function" then
                                cleanup_entry = LC.add_cleanup(home_scope, function()
                                    cleanup_entry = nil
                                    if finished then return end
                                    finished = true
                                    Safe.safe(function() if task then task.cancel() end end)
                                    Safe.safe(function() ProgressToast.close_if("home_search") end)
                                end)
                            end
                            Poll.every(0.15, function()
                                if finished then return false end
                                if not alive() then if task then task.cancel() end; finish_search() return false end
                                if ProgressToast.aborted_for("home_search") then if task then task.cancel() end; finish_search() return false end
                                return true
                            end, nil, home_scope or Timer.app_scope())
                            local search_task, search_task_err = SHARED.services.backend.clientTask(self, "home.search", function(c, report)
                                local sources = c:getBookSources() or {}
                                local list = {}
                                for _si, s in ipairs(sources) do if s.enabled and s.bookSourceUrl then list[#list + 1] = s end end
                                local out, seen = {}, {}
                                for idx, s in ipairs(list) do
                                    report(idx, #list, s.bookSourceUrl or "")
                                    local ok_r, res = Safe.safe(function() return c:searchBook(kw, s.bookSourceUrl, 8) end); if ok_r and type(res) == "table" then
                                        for _ri, r in ipairs(res) do
                                            local u = tostring(r.bookUrl or "")
                                            if u ~= "" and not seen[u] and #out < 30 then
                                                seen[u] = true; r._xread_source = s.bookSourceUrl; out[#out + 1] = r
                                            end
                                        end
                                    end
                                end
                                return { items = out, total = #list }
                            end, function(ok_s, data, err)
                                if finished then return end
                                if not alive() then finish_search() return end
                                if not ok_s then
                                    if err == "已取消" then finish_search() else finish_search(T(_("搜索失败：%1"), tostring(err or _("请稍后重试")))) end
                                    return
                                end
                                finish_search()
                                local found = type(data) == "table" and data.items or {}
                                Timer.next_tick(function()
                                    if not alive() then return end
                                    if #found == 0 then
                                        local ok_e, Empty = Err.safe("misc", "home.empty.load", nil, require, "xread.uikit.empty_state")
                                        if ok_e and Empty then
                                            local dialog
                                            dialog = Empty.dialog("search", { title = T(_("没有找到「%1」"), tostring(kw)),
                                                hint = _("换个关键词，或检查书源是否可用"),
                                                on_close = function() UIManager:close(dialog) end })
                                            UIManager:show(dialog)
                                            if Autotest.enabled() then Autotest.log("empty_state kind=search kw=" .. tostring(kw)) end
                                        else SHARED.services.feedback.showInfo(self, T(_("没有找到：%1"), tostring(kw))) end
                                        return
                                    end
                                    local items = {}
                                    for _ri, r in ipairs(found) do
                                        items[#items + 1] = {
                                            label = tostring(r.name or "?") .. "　" .. tostring(r.author or ""),
                                            callback = function() addSearchResultToShelf(self, r, home_scope, alive, LC) end,
                                        }
                                    end
                                    SHARED.services.menu_entries.showMoreListPanel(self, _("搜索结果"), items,
                                        { hint = _("点击条目加入书架；点右上角 ✕ 或弹窗外区域返回。") })
                                end, home_scope or Timer.app_scope())
                            end, { timeout = 90, rollout = "search", scope = home_scope or Timer.app_scope(), on_progress = function(done, total, label)
                                if not finished and ProgressToast.owned_by("home_search") then Safe.safe(function() ProgressToast.update(T(_("正在搜索书源 %1/%2"), tostring(done), tostring(total))) end) end
                            end })
                            task = search_task
                            if not task and search_task_err ~= "unavailable" then
                                finish_search(T(_("搜索失败：%1"), tostring(search_task_err or _("请稍后重试"))))
                            end
                        end, { scope = home_scope, on_cancel = function() end })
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
    api.buildHomeActions = function(self)
        return {
            { icon_key = "refresh", label = _("更新"), callback = function()
                if self._home_update_pending then return end
                self._home_update_pending = true
                if Autotest.enabled() then Autotest.log("refresh_tap") end
                Err.safe("misc", "home.activity.set", nil, function() ActivityStatus.set(_("更新中")) end)
                local LC = SHARED.services.lifecycle
                local lscope = LC and type(LC.current) == "function" and LC.current("home") or nil
                local cleanup_entry
                local function done()
                    if cleanup_entry then
                        if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cleanup_entry) end
                        cleanup_entry = nil
                    end
                    self._home_update_pending = nil
                    Err.safe("misc", "home.activity.clear", nil, function() ActivityStatus.clear() end)
                end
                if lscope and type(LC.add_cleanup) == "function" then cleanup_entry = LC.add_cleanup(lscope, function() if self._home_update_pending then done() end end) end
                local started = SHARED.services.backend.withBackend(self, function()
                    if lscope and LC and type(LC.alive) == "function" and not LC.alive(lscope) then done() return end
                    local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
                    SHARED.services.backend.ensureLoginAsync(self, function(ok_login)
                        if lscope and LC and type(LC.alive) == "function" and not LC.alive(lscope) then done() return end
                        if not ok_login or not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then done() return end
                        fetchShelfAsync(self, function(ok, books)
                        if lscope and LC and type(LC.alive) == "function" and not LC.alive(lscope) then done() return end
                        Err.safe("misc", "home.update.cb", nil, function()
                            if lscope and LC and type(LC.alive) == "function" and not LC.alive(lscope) then done() return end
                            if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then done() return end
                            if not ok and books == "left_scope" then return end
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
                                    if not live_home(self) then return end
                                    SHARED.services.backend.showBackendIssue(self, {
                                        title = _("更新失败"), msg = _("书架暂时更新不了"),
                                        note = _("当前显示缓存内容。"),
                                    })
                                end, lscope or Timer.app_scope())
                            end
                        end)
                        done()
                    end)
                    end)
                end, { on_fail = done })
                if not started then done() end
            end },
            { icon_key = "search", label = _("搜索"), callback = function() api.searchAndAddBook(self) end },
            { icon_key = "sync", label = _("同步"), callback = function() api.syncProgressFromHome(self) end },
            {
                icon_key = (function()
                    local ok, Screen = Err.safe("misc", "home.screen.load", nil, function() return require("device").screen end)
                    return (ok and Screen and Screen.night_mode) and "sun" or "night"
                end)(),
                label = _("夜晚"),
                callback = function()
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
