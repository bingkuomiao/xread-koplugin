local M = {}
local Err = require("xread.core.err")
local _ = require("gettext")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local SHARED = require("xread.core.shared")
local Perf = require("xread.core.perf")
local Autotest = require("xread.core.autotest")
local Layout = require("xread.uikit.layout")
local BookMap = require("xread.uikit.book_map")
local MiuiShelf = require("xread.uikit.full_shelf_view")
local CatalogView = require("xread.book.catalog_view")
local Repaint = require("xread.uikit.repaint")
local Timer = package.loaded["xread.core.timer"] or require("xread.core." .. "timer")
local ProgressToast = package.loaded["xread.panels.progress_toast"] or require("xread.panels." .. "progress_toast")
local readable_error_parts = Err.readable_error_parts
local guard = Err.scope("xread.host.shelf_ui", "host.shelf_ui.guard").safe
function M.setup(env)
    local XRead = env.XRead; local api = SHARED.services.shelf or {}; SHARED.services.shelf = api
    local function live_home(self)
        local fn = SHARED.services.home and SHARED.services.home.liveView
        if fn then
            local hv = fn(self)
            if hv and not hv._miu_closed then return hv end
        end
        local hv = self._home_view
        if hv and not hv._miu_closed then
            local ok, shown = guard(function() return UIManager:isWidgetShown(hv) end)
            if ok and shown then return hv end
        end
        return nil
    end
function api.showMiuiShelfGrid(self, books, page, cover_paths)
    if type(self.hideKindleStatusBar) == "function" then
        guard(function() self:hideKindleStatusBar(false) end)
    end
    Perf.mark("shelf_view_begin")
    SHARED.runtime:set("cover_paths", cover_paths)
    local old_shelf = self._shelf_view or SHARED.runtime:get("shelf_view")
    if old_shelf and not old_shelf._miu_closed then
        guard(function() UIManager:close(old_shelf) end)
    end
    self._shelf_view = nil
    local miui_books = BookMap.toShelfBooks(books, cover_paths)
    local shelf_mode = SHARED.services.settings_log.shelfLayoutMode(self)
    Perf.mark("shelf_view_books")
    local state = { books = books, miui_books = miui_books, mode = shelf_mode, last_page = tonumber(page) or 1 }
    local function returnToHome()
            local shelf = self._shelf_view
            self._shelf_view = nil
            SHARED.runtime:set("shelf_view", nil)
            local home = live_home(self)
            if home then
                if shelf and not shelf._miu_closed then
                    guard(function() UIManager:close(shelf) end)
                end
                if SHARED.services.home.isHomeStale and SHARED.services.home.isHomeStale(self, home) then
                    local refreshed = false
                    guard(function()
                        refreshed = SHARED.services.home.refreshHomeInPlace(self, home, self._home_shelf_page or 1) == true
                    end)
                    if not refreshed then
                        local books = self.meta_cache and self.meta_cache:getShelf(nil) or nil
                        local empty = type(books) ~= "table" or #books == 0
                        guard(function()
                            if empty and type(SHARED.services.home.showEmptyHome) == "function" then
                                SHARED.services.home.showEmptyHome(self, self._home_shelf_page or 1)
                            else
                                SHARED.services.home.showHome(self, self._home_shelf_page or 1)
                            end
                        end)
                        local next_home = self._home_view or live_home(self)
                        if next_home and not next_home._miu_closed then home = next_home end
                    end
                end
                local raised = false
                guard(function() raised = home:raise_window(true) end)
                if not raised then
                    local FM
                    guard(function() FM = require("apps/filemanager/filemanager") end)
                    if FM and FM.instance and UIManager:isWidgetShown(FM.instance) then
                        guard(function() Repaint.close(FM.instance) end)
                    end
                end
                guard(function() SHARED.services.home_ticker.startHomeTicker(self, home) end)
                Repaint.home_set_dirty(home, nil, Repaint.home_shelf_transition_mode())
            else
                local prev_skip = self._home_skip_skeleton
                self._home_skip_skeleton = true
                local ok, err_id, err_text = guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1, Repaint.home_shelf_transition_mode()) end)
                self._home_skip_skeleton = prev_skip
                if not ok then
                    logger.warn("xread back to home failed:", tostring(err_id), tostring(err_text))
                    local body, hint = readable_error_parts(tostring(err_text or err_id))
                    SHARED.services.feedback.showInfo(self, { title = _("返回首页失败"), msg = body, note = hint })
                elseif shelf and not shelf._miu_closed then
                    guard(function() UIManager:close(shelf) end)
                end
            end
    end
    local view
    view = MiuiShelf.show{
        books = miui_books,
        title = _("我的书架"),
        page = page,
        layout_mode = shelf_mode,
        refresh_mode = Repaint.home_shelf_transition_mode(),
        on_select = function(mbook)
            SHARED.services.open_book.openBook(self, mbook._xread_book)
        end,
        on_hold = function(mbook)
            SHARED.services.cache_ops.removeBookFlow(self, mbook._xread_book)
        end,
        on_page_changed = function(new_page, first, last, shelf_view)
            local page_no = tonumber(new_page) or state.last_page
            local changed = page_no ~= state.last_page
            state.last_page = page_no
            self._shelf_page = page_no
            if not changed then return end
            if Autotest.enabled() then
                Autotest.logf("shelf_page_changed page=%s first=%s last=%s",
                    tostring(self._shelf_page), tostring(first), tostring(last))
                Autotest.flush()
            end
            local layout = Layout.miui_shelf(#state.books, state.mode)
            local paths = SHARED.services.cover.prepareCovers(self, state.books, first, last, layout, true)
            for i = first, last do
                local mb = state.miui_books[i]
                if mb and paths[state.books[i]] and mb.cover_path ~= paths[state.books[i]] then
                    mb.cover_path = paths[state.books[i]]
                    if shelf_view then shelf_view:updateItem(i, mb) end
                end
            end
            SHARED.runtime:set("cover_paths", paths)
            if shelf_view then
                SHARED.services.cover._queueMissingCovers(self, state.books, first, last, layout, state.miui_books, shelf_view)
            end
        end,
        on_back = returnToHome,
        on_swipe_back = returnToHome,
        on_close = function()
            self._shelf_view = nil
            if self._opening_book or SHARED.session:get("open_path") then return end
            local home = live_home(self)
            if home and not home._miu_closed then SHARED.services.home_ticker.startHomeTicker(self, home) end
        end,
    }
    self._shelf_view = view
    view._xread_shelf_state = state
    SHARED.runtime:set("shelf_view", view)
    Perf.mark("shelf_view_show")
    local layout = Layout.miui_shelf(#books, shelf_mode)
    local cur_page = tonumber(view.page) or tonumber(page) or 1
    local perpage = tonumber(view.perpage) or layout.page_size
    local first = (cur_page - 1) * perpage + 1
    local last = math.min(#books, first + perpage - 1)
    SHARED.services.cover._queueMissingCovers(self, books, first, last, layout, miui_books, view)
    SHARED.services.cover._startCoverRetryLoop(self, view, nil)
end
function api.refreshMiuiShelfGrid(self, books, page, cover_paths)
    local view = self._shelf_view or SHARED.runtime:get("shelf_view")
    local state = view and not view._miu_closed and view._xread_shelf_state
    if not (state and type(view.updateBooks) == "function") then return api.showMiuiShelfGrid(self, books, page, cover_paths) or true end
    local mode = SHARED.services.settings_log.shelfLayoutMode(self)
    local L = Layout.miui_shelf(#books, mode); local pg = math.max(1, math.min(math.max(1, math.ceil(#books / L.page_size)), tonumber(page) or 1))
    local first = (pg - 1) * L.page_size + 1; local last = math.min(#books, first + L.page_size - 1)
    cover_paths = cover_paths or SHARED.services.cover.prepareCovers(self, books, first, last, L, true); local miui_books = BookMap.toShelfBooks(books, cover_paths)
    state.books, state.miui_books, state.mode, state.last_page = books, miui_books, mode, pg
    SHARED.runtime:set("cover_paths", cover_paths); self._shelf_page = pg
    local ok = view:updateBooks(miui_books, pg)
    if ok then SHARED.services.cover._queueMissingCovers(self, books, first, last, L, miui_books, view) end
    return ok
end
function api.showBookCatalog(self, book, cover_path, page)
    if not cover_path then
        local layout = Layout.shelf(1)
        cover_path = self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
        if not cover_path and self.cover_cache:sourceFor(book) then
            Timer.after(Timer.key_for(self, "shelf.catalog_cover"), 1.5, function()
                if self._opening_book or SHARED.session:get("open_path") then return end
                if SHARED.services.feedback.uiHasOverlay(self) then return end
                SHARED.services.cover._fetchCoverAsync(self, book, layout.cover_w, layout.cover_h, nil)
            end, Timer.app_scope())
        end
    end
    local ttl = tonumber(SHARED.services.settings_log.getSetting(self, "catalog_ttl", "1800")) or 1800
    local chapters = self.meta_cache:getChapters(book, ttl)
    local function present(list)
        local dur_idx = tonumber(book.durChapterIndex) or 0
        local target_page = page
        if not target_page then
            local L = CatalogView.computeLayout()
            target_page = math.max(1, math.ceil((dur_idx + 1) / math.max(1, L.page_size)))
        end
        SHARED.services.catalog.showCatalog(self, book, list, dur_idx, target_page, cover_path)
    end
    if chapters and #chapters > 0 then present(chapters) return end
    guard(function()
        ProgressToast.show(_("正在获取目录…"), {
            title = _("操作提示"), activity = _("加载中"), ack = true,
        })
    end)
    local LC = SHARED.services.lifecycle
    local app_scope = Timer.app_scope()
    local attempt, cancelled, cleanup_entry = 0, false, nil
    local function detach_cleanup()
        if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then
            guard(function() LC.remove_cleanup(cleanup_entry) end)
        end
        cleanup_entry = nil
    end
    local function close_catalog_toast()
        guard(function() ProgressToast.close() end)
        detach_cleanup()
    end
    if LC and app_scope and type(LC.add_cleanup) == "function" then
        cleanup_entry = LC.add_cleanup(app_scope, function()
            cleanup_entry = nil
            cancelled = true
            attempt = attempt + 1
            guard(function() ProgressToast.close() end)
        end)
    end
    local function load_catalog()
        SHARED.services.backend.ensureLoginAsync(self, function(ok_login)
            if cancelled then return end
            if not ok_login then
                close_catalog_toast()
                SHARED.services.feedback.showInfo(self, _("目录为空"))
                return
            end
            local unavailable = false
            local task, task_err = SHARED.services.backend.clientTask(self, "shelf.catalog",
                function(c) return c:getChapterList(book) end,
                function(ok, list, err)
                    if cancelled then return end
                    if ok and type(list) == "table" and #list > 0 then
                        close_catalog_toast()
                        guard(function() self.meta_cache:putChapters(book, list) end)
                        present(list)
                    elseif attempt < 1 and not unavailable then
                        attempt = attempt + 1
                        Timer.after(Timer.key_for(self, "shelf.catalog_retry"), 0.8, function()
                            if not cancelled then load_catalog() end
                        end, app_scope or Timer.app_scope())
                    else
                        close_catalog_toast()
                        SHARED.services.feedback.showInfo(self, _("目录为空") .. (err and ("：" .. tostring(err)) or ""))
                    end
                end, { timeout = 15, rollout = "catalog", scope = app_scope or Timer.app_scope() })
            unavailable = task_err == "unavailable"
            if not task and task_err ~= "unavailable" then
                close_catalog_toast()
                SHARED.services.feedback.showInfo(self, _("目录为空"))
            end
        end, { scope = app_scope or Timer.app_scope() })
    end
    load_catalog()
end
end
return M
