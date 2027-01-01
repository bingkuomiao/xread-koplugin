local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local MessageBox = require("xread.panels.message_box")
local guard = require("xread.feature.cache.guard")
local Idle = package.loaded["xread.core.idle"] or require("xread.core." .. "idle")
local M = {}
local function stack_pos(widget)
    if not (widget and not widget._miu_closed) then return nil end
    local stack = UIManager._window_stack or {}
    for i = 1, #stack do
        if stack[i] and stack[i].widget == widget then return i end
    end
    return nil
end
function M.setup(env)
    local XRead = env.XRead; local _doRemoveBook
    local SHARED = env.SHARED; local api = SHARED.services.cache_ops or {}; SHARED.services.cache_ops = api
    local removeBookCacheFiles = env.removeBookCacheFiles
    api._remove_inflight = api._remove_inflight or {}
    api._deleted_books = api._deleted_books or {}
    if api._shelf_emptied_by_remove == nil then api._shelf_emptied_by_remove = false end
    local function book_key(book)
        if type(book) == "table" then return tostring(book.bookUrl or book.name or "") end
        return tostring(book or "")
    end
    api.isBookRemoving = function(self, book)
        local k = book_key(book)
        return k ~= "" and api._remove_inflight[k] == true
    end
    api.isBookDeleted = function(self, book)
        local k = book_key(book)
        if k == "" or not api._deleted_books[k] then return false end
        -- 若书已重新出现在本地书架（重新添加/切换账号恢复），自动清除删除标记，避免永远无法再删。
        local books = self and self.meta_cache and self.meta_cache.getShelf
            and self.meta_cache:getShelf(nil) or nil
        if type(books) == "table" then
            for _i, b in ipairs(books) do
                if book_key(b) == k then
                    api._deleted_books[k] = nil
                    if self and self.meta_cache and type(self.meta_cache.clearShelfDeleted) == "function" then
                        self.meta_cache:clearShelfDeleted(book)
                    end
                    return false
                end
            end
        end
        return true
    end
    api.clearBookRemovedState = function(self, book)
        local k = book_key(book)
        if k == "" then return end
        api._remove_inflight[k] = nil
        api._deleted_books[k] = nil
        -- 重新上架/恢复时撤销尚未执行的本地缓存清理，避免空闲期把新加入的书缓存删掉。
        if Idle and type(Idle.cancel) == "function" then Idle.cancel("cache.remove_local#" .. k) end
        if self and self.meta_cache and type(self.meta_cache.clearShelfDeleted) == "function" then
            self.meta_cache:clearShelfDeleted(book)
        end
        api._shelf_emptied_by_remove = false
    end
    api.clearShelfEmptiedByRemove = function()
        api._shelf_emptied_by_remove = false
    end
    api.wasShelfEmptiedByRemove = function()
        return api._shelf_emptied_by_remove == true
    end
    local function notify_remove_state(self, book)
        local ui = SHARED.services.toolbar_ui
        if ui and type(ui.refreshRemoveAction) == "function" then
            guard(function() ui.refreshRemoveAction(self, book) end)
        end
    end
    function api._confirmRemoveBook(self, book)
        if api.isBookDeleted(self, book) then
            if Autotest.enabled() then
                Autotest.logf("remove_dedupe name=%s state=deleted", tostring(book and book.name or ""))
                Autotest.flush()
            end
            return
        end
        if api.isBookRemoving(self, book) then
            if Autotest.enabled() then
                Autotest.logf("remove_dedupe name=%s state=inflight", tostring(book and book.name or ""))
                Autotest.flush()
            end
            return
        end
        local prev = self._remove_confirm_box
        if prev and UIManager:isWidgetShown(prev) then return end
        local box
        box = MessageBox.confirm{
            title = _("删除书籍"),
            msg = T(_("删除「%1」？"), book.name or ""),
            note = _("服务器书架与本地缓存都会删除，无法撤销。"),
            ok_text = _("删除"),
            dismissable = false,
            sticky = true,
            callback = function(ok)
                if not ok then return end
                _doRemoveBook(self, book)
            end,
        }
        self._remove_confirm_box = box
    end
    function _doRemoveBook(self, book)
        local key = book_key(book)
        if key == "" or api._remove_inflight[key] then return end
        if api.isBookDeleted(self, book) then
            if Autotest.enabled() then
                Autotest.logf("remove_dedupe name=%s state=deleted", tostring(book and book.name or ""))
                Autotest.flush()
            end
            notify_remove_state(self, book)
            return
        end
        api._remove_inflight[key] = true
        if self.meta_cache and type(self.meta_cache.markShelfDeleted) == "function" then
            guard(function() self.meta_cache:markShelfDeleted(book) end)
        end
        notify_remove_state(self, book)
        local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
        local function release_inflight()
            api._remove_inflight[key] = nil
        end
        local function restore()
            local k = key
            local function finish_restore()
                release_inflight()
                api._shelf_emptied_by_remove = false
                notify_remove_state(self, book)
            end
            guard(function()
                if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then finish_restore(); return end
                local books = self.meta_cache:getShelf(nil) or {}
                local exists = false
                for _i, b in ipairs(books) do if book_key(b) == k then exists = true break end end
                if not exists then table.insert(books, 1, book) end
                api._deleted_books[k] = nil
                if type(self.meta_cache.clearShelfDeleted) == "function" then self.meta_cache:clearShelfDeleted(book) end
                self.meta_cache:putShelf(books)
                SHARED.services.backend.refreshConnStatus(self, "remove_fail")
                api._refreshShelvesAfterRemove(self, nil, books)
                finish_restore()
            end)
        end
        local LC = SHARED.services.lifecycle
        local app_scope = require("xread.core.timer").app_scope()
        local origin_scope = LC and type(LC.current) == "function"
            and (LC.current("home") or LC.current("book")) or nil
        local function origin_alive()
            return not origin_scope or not LC or type(LC.alive) ~= "function" or LC.alive(origin_scope)
        end
        local settled, cleanup_entry = false, nil
        local function detach_cleanup()
            if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then
                guard(function() LC.remove_cleanup(cleanup_entry) end)
            end
            cleanup_entry = nil
        end
        local function restore_once()
            if settled then return end
            settled = true
            detach_cleanup()
            restore()
        end
        guard(function() self.meta_cache:removeShelfBook(book) end)
        guard(function() api._refreshShelvesAfterRemove(self, book, nil) end)
        if LC and app_scope and type(LC.add_cleanup) == "function" then
            cleanup_entry = LC.add_cleanup(app_scope, function()
                cleanup_entry = nil
                if settled then return end
                settled = true
                restore()
            end)
        end
        SHARED.services.backend.ensureLoginAsync(self, function(ok_login, err_login)
            if settled then return end
            if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then
                settled = true; detach_cleanup(); release_inflight(); notify_remove_state(self, book); return
            end
            if not ok_login then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo(self, { title = _("删除失败"), msg = err_login or _("登录失败") }) end; return end
            local ok_task, task_err = SHARED.services.backend.clientTask(self, "cache.remove", function(c)
                local del_ok = c:deleteBook(book)
                if not del_ok then return { del_ok = false } end
                local ok_shelf, shelf = guard(function() return c:getBookshelf() end)
                return { del_ok = true, shelf = (ok_shelf and type(shelf) == "table") and shelf or nil }
            end, function(ok, data, err)
                if settled then return end
                if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then
                    settled = true; detach_cleanup(); release_inflight(); notify_remove_state(self, book); return
                end
                if type(data) ~= "table" and not ok then
                    restore_once()
                    if origin_alive() then SHARED.services.feedback.showInfo(self, { title = _("删除失败"), msg = err or _("连接超时") }) end
                    return
                end
                data = type(data) == "table" and data or {}
                if Autotest.enabled() then
                    Autotest.logf("shelf_book_removed name=%s ok=%s", tostring(book.name or ""), tostring(data.del_ok == true))
                    Autotest.flush()
                end
                if not data.del_ok then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo(self, _("删除失败")) end return end
                settled = true
                detach_cleanup()
                release_inflight()
                -- 删除成功后立即落删除标记：残留面板/旧卡片再次触发删除时不再弹确认框、不再发 cache.remove。
                api._deleted_books[key] = true
                local local_books = self.meta_cache:getShelf(nil)
                api._shelf_emptied_by_remove = type(local_books) ~= "table" or #local_books == 0
                local settings = SHARED.services.settings_log
                local last_setting = tostring(settings.getSetting(self, "last_book_url", "") or "")
                if last_setting == key or tostring(self._last_open_book_url or "") == key then
                    self._last_open_book_url = ""
                    guard(function() settings.saveSetting(self, "last_book_url", "") end)
                end
                notify_remove_state(self, book)
                -- 按书隔离空闲清理 key：连续快速删除多本书时，固定 key 会让后一次 Idle.schedule 覆盖前一本的本地缓存清理。
                Idle.schedule("cache.remove_local#" .. key, function()
                    if api._deleted_books[key] ~= true then return end
                    if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then return end
                    guard(function()
                        self.chapter_cache:remove(book)
                        self.meta_cache:removeChapters(book)
                        removeBookCacheFiles(book)
                        if self.cover_cache and self.cover_cache.removeBook then self.cover_cache:removeBook(book) end
                    end)
                    local fresh = data.shelf
                    if type(fresh) == "table" and #fresh > 0 then
                        guard(function()
                            local local_books2 = self.meta_cache:getShelf(nil) or {}
                            fresh = self.meta_cache:mergeShelf(fresh, local_books2) or fresh
                            self.meta_cache:putShelf(fresh)
                        end)
                    end
                    guard(function() api._refreshShelvesAfterRemove(self, book, fresh) end)
                end, { quiet = 1, max_wait = 6 })
            end, { timeout = 20, rollout = "remove", scope = app_scope or require("xread.core.timer").app_scope() })
            if not ok_task and task_err ~= "unavailable" then restore_once(); if origin_alive() then SHARED.services.feedback.showInfo(self, _("删除失败")) end end
        end, { scope = app_scope, on_cancel = function() restore_once() end })
    end; XRead._doRemoveBook = _doRemoveBook
    function api._refreshShelvesAfterRemove(self, book, fresh_books)
        local books = fresh_books
        if type(books) ~= "table" then
            books = self.meta_cache:getShelf(nil) or {}
        end
        local want = book_key(book)
        local kept = {}
        for _i, b in ipairs(books) do
            if want == "" or book_key(b) ~= want then kept[#kept + 1] = b end
        end
        books = kept
        if Autotest.enabled() then
            Autotest.logf("shelf_refresh_after_remove name=%s left=%d",
                tostring(book and book.name or ""), #books)
            Autotest.flush()
        end
        -- 正文仍打开时不能关书架/弹出新首页盖到 Reader 上方；本地缓存已更新，关闭正文返回时按最新缓存刷新。
        local session = SHARED.session
        local open_path = nil
        if session and type(session.get) == "function" then open_path = session:get("open_path") end
        if self._opening_book or open_path then
            return
        end
        local shelf = self._shelf_view or SHARED.runtime:get("shelf_view")
        local home = self._home_view
        if (not home or home._miu_closed) and SHARED.services.home
            and type(SHARED.services.home.liveView) == "function" then
            local ok_view, live = guard(function() return SHARED.services.home.liveView(self) end)
            if ok_view and live then home = live end
        end
        local shelf_pos, home_pos = stack_pos(shelf), stack_pos(home)
        -- 书架曾经打开过时可能仍留在 UIManager 栈里（被回到首页的 homescreen 压在下面），
        -- 不能只看 _shelf_view/_miu_closed，否则首页删除书籍只会刷新屏幕外书架，首页 hero/首本残留到翻页才消失。
        local use_shelf = shelf and not shelf._miu_closed
            and (not (home and not home._miu_closed) or shelf_pos ~= nil and (home_pos == nil or shelf_pos > home_pos))
        if use_shelf then
            if #books > 0 then
                SHARED.services.shelf.refreshMiuiShelfGrid(self, books, self._shelf_page or 1)
            else
                guard(function() UIManager:close(shelf) end)
                self._shelf_view = nil; SHARED.runtime:set("shelf_view", nil)
                if type(SHARED.services.home.showEmptyHome) == "function" then
                    guard(function() SHARED.services.home.showEmptyHome(self, self._home_shelf_page or 1) end)
                else
                    guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
                end
            end
            return
        end
        if home and not home._miu_closed then
            self._home_view = home
            self._home_refresh_at = 0
            if #books == 0 and type(SHARED.services.home.showEmptyHome) == "function" then
                guard(function() SHARED.services.home.showEmptyHome(self, self._home_shelf_page or 1) end)
            elseif type(SHARED.services.home.rebuildHomeNow) == "function" then
                guard(function() SHARED.services.home.rebuildHomeNow(self) end)
            else
                guard(function() SHARED.services.home.refreshHomeIfOpen(self) end)
            end
        end
    end
end
return M
