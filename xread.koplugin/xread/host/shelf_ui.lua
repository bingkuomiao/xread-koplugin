-- xread/host/shelf_ui.lua —— 书架入口的 UI 壳（0.6.286，286-D）。
-- 仅负责书架视图展示与返回首页收尾；依赖本文件 require，延时任务统一走 core/timer。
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
-- 0.6.286：直呼 setDirty 在 main 里有额度，新文件没有 —— 走 Repaint 门面。
local Repaint = require("xread.uikit.repaint")
local Timer = require("xread.core.timer")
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
    SHARED.runtime.cover_paths = cover_paths
    local old_shelf = self._shelf_view or SHARED.runtime.shelf_view
    if old_shelf and not old_shelf._miu_closed then
        guard(function() UIManager:close(old_shelf) end)
    end
    self._shelf_view = nil
    local miui_books = BookMap.toShelfBooks(books, cover_paths)
    -- 0.7.82：书架布局在插件管理里可选 4x4 / 3x3，视图、分页、封面队列共用同一模式。
    local shelf_mode = SHARED.services.settings_log.shelfLayoutMode(self)
    Perf.mark("shelf_view_books")
    -- 0.6.227：MiuiShelf 在 onShow 里会发一次 on_page_changed，页码没变。
    -- 旧回调无条件 updateItems()，导致首屏 16 张卡完整重建第二次（实测 +42ms）。
    local last_page = tonumber(page) or 1
    -- 标题返回键与「第一页继续向右滑」共用同一条回首页路径，避免两套状态收尾不一致。
    local function returnToHome()
            local shelf = self._shelf_view
            self._shelf_view = nil
            SHARED.runtime.shelf_view = nil
            local home = live_home(self)
            if home then
                -- 首页还在栈里：关书架直接唤醒；从正文进书架时原生文件管理器压在首页上面，先抬回首页。
                if shelf and not shelf._miu_closed then
                    guard(function() UIManager:close(shelf) end)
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
                Repaint.setDirty(home, Repaint.home_transition_mode())
                -- 略后仅当首页可见数据确有变化才重建，纯返回不再二次整屏刷新。
                local sig_before = self._home_content_sig
                if sig_before == nil then sig_before = SHARED.runtime.home_content_sig end
                Timer.after(Timer.key_for(self, "shelf.return_home"), 1.2, function()
                    if self._opening_book or SHARED.session.open_path or live_home(self) ~= home or home._miu_closed then return end
                    local sig_fn = SHARED.services.home.homeContentSig
                    if sig_before and sig_fn then
                        local ok_s, sig_now = guard(sig_fn, self)
                        if ok_s and sig_now and sig_now == sig_before then return end
                    end
                    guard(function() SHARED.services.home.refreshHomeIfOpen(self) end)
                end)
            else
                -- 首页已不在栈里：跳过骨架屏，直接把新首页建在书架之上再收掉书架，避免任何整屏闪烁。
                local prev_skip = self._home_skip_skeleton
                self._home_skip_skeleton = true
                local ok, err_id, err_text = guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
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
        -- 标题「共 N 本」沿用首页同款 toc-kit 样式（0.6.279：旧版书架已删）
        page = page,
        layout_mode = shelf_mode,
        refresh_mode = Repaint.home_transition_mode(),
        on_select = function(mbook)
            SHARED.services.open_book.openBook(self, mbook._xread_book)
        end,
        on_hold = function(mbook)
            -- 长按封面 = 移除书籍；目录页由短按进书后从正文菜单打开
            SHARED.services.cache_ops.removeBookFlow(self, mbook._xread_book)
        end,
        on_page_changed = function(new_page, first, last, shelf_view)
            local page_no = tonumber(new_page) or last_page
            local changed = page_no ~= last_page
            last_page = page_no
            -- 0.6.215：书架翻页后必须把当前页记回 self._shelf_page，删除后重建才不会落回第一页。
            self._shelf_page = page_no
            if not changed then return end
            if Autotest.enabled() then
                Autotest.logf("shelf_page_changed page=%s first=%s last=%s",
                    tostring(self._shelf_page), tostring(first), tostring(last))
                Autotest.flush()
            end
            -- miui 内部已按新页重建；这里补下新页封面再刷新
            local layout = Layout.miui_shelf(#books, shelf_mode)
            local paths = SHARED.services.cover.prepareCovers(self, books, first, last, layout, true)
            for i = first, last do
                local mb = miui_books[i]
                if mb and paths[books[i]] and mb.cover_path ~= paths[books[i]] then
                    mb.cover_path = paths[books[i]]
                    if shelf_view then shelf_view:updateItem(i, mb) end
                end
            end
            SHARED.runtime.cover_paths = paths
            if shelf_view then
                SHARED.services.cover._queueMissingCovers(self, books, first, last, layout, miui_books, shelf_view)
            end
        end,
        on_back = returnToHome,
        -- 书架第一页继续向右滑：回「我的首页」；非第一页仍由 swipe 先翻上一页。
        on_swipe_back = returnToHome,
        on_close = function()
            self._shelf_view = nil
            -- 书架以任何方式关闭后首页心跳要接回来；开书中由 openBook 自己管，别在这里抢
            if self._opening_book or SHARED.session.open_path then return end
            local home = live_home(self)
            if home and not home._miu_closed then SHARED.services.home_ticker.startHomeTicker(self, home) end
        end,
    }
    self._shelf_view = view
    SHARED.runtime.shelf_view = view
    Perf.mark("shelf_view_show")
    -- 首屏未缓存的封面走后台补，不阻塞书架显示。
    -- 0.6.274：页范围以视图实际的 perpage/page 为准，别再按另一套 layout 猜。
    local layout = Layout.miui_shelf(#books, shelf_mode)
    local cur_page = tonumber(view.page) or tonumber(page) or 1
    local perpage = tonumber(view.perpage) or layout.page_size
    local first = (cur_page - 1) * perpage + 1
    local last = math.min(#books, first + perpage - 1)
    local paths = SHARED.services.cover.prepareCovers(self, books, first, last, layout, true)
    for i = first, last do
        local mb = miui_books[i]
        local p = paths[books[i]]
        if mb and p and mb.cover_path ~= p then
            mb.cover_path = p
            view:updateItem(i, mb)
        end
    end
    SHARED.services.cover._queueMissingCovers(self, books, first, last, layout, miui_books, view)
    -- 无封面书籍定时静默拉取（书架打开期间；封面写缓存，翻页/下次进书架生效）
    SHARED.services.cover._startCoverRetryLoop(self, view, nil)
end
function api.showBookCatalog(self, book, cover_path, page)
    if not cover_path then
        local layout = Layout.shelf(1)
        cover_path = self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
        -- 不在打开目录前同步下载封面：先渲染占位块，目录出来后再空闲补图。
        if not cover_path and self.cover_cache:sourceFor(book) then
            Timer.after(Timer.key_for(self, "shelf.catalog_cover"), 1.5, function()
                if self._opening_book or SHARED.session.open_path then return end
                if SHARED.services.feedback.uiHasOverlay(self) then return end
                -- 网络段进子进程，主线程只做解码
                SHARED.services.cover._fetchCoverAsync(self, book, layout.cover_w, layout.cover_h, nil)
            end)
        end
    end
    SHARED.services.backend.runQuiet(self, function()
        local ttl = tonumber(SHARED.services.settings_log.getSetting(self, "catalog_ttl", "1800")) or 1800
        local chapters = self.meta_cache:getChapters(book, ttl)
        if not chapters then
            chapters = self.client:getChapterList(book)
            if chapters and #chapters > 0 then self.meta_cache:putChapters(book, chapters) end
        end
        if not chapters or #chapters == 0 then SHARED.services.feedback.showInfo(self, _("目录为空")); return end
        local dur_idx = tonumber(book.durChapterIndex) or 0
        -- 自动跳到当前章节所在目录页，不用从头翻
        local target_page = page
        if not target_page then
            local L = CatalogView.computeLayout()
            target_page = math.max(1, math.ceil((dur_idx + 1) / math.max(1, L.page_size)))
        end
        SHARED.services.catalog.showCatalog(self, book, chapters, dur_idx, target_page, cover_path)
    end)
end
end
return M
