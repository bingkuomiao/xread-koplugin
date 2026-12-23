-- xread/host/shelf_ui.lua —— 书架入口的 UI 壳（0.6.286，286-D）。
--
-- 从 main.lua 原样搬出 showMiuiShelfGrid / showBookCatalog：这两个方法只负责
-- 「把数据装进 miui 书架视图」和「书架长按进目录」，不碰开书链路与后台缓存，
-- 也不共享任何模块级可变状态，是 main 里最适合先切出去的一块。
--
-- 依赖全部在本文件 require；只有宿主类 XRead 经 env 传入（方法仍挂在同一个类上）。
-- 两处延时任务改用 core/timer（带 key，重复排会撤旧的一拍），不再裸 scheduleIn。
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
local LocalUtil = require("xread.core.local_util")
-- 0.6.286：直呼 setDirty 在 main 里有额度，新文件没有 —— 走 Repaint 门面。
local Repaint = require("xread.uikit.repaint")
local Timer = require("xread.core.timer")
local readable_error_parts = LocalUtil.readable_error_parts
local guard = Err.scope("xread.host.shelf_ui", "host.shelf_ui.guard").safe
function M.setup(env)
    local XRead = env.XRead; local api = SHARED.services.shelf or {}; SHARED.services.shelf = api
function api.showMiuiShelfGrid(self, books, page, cover_paths)
    if type(self.hideKindleStatusBar) == "function" then
        guard(function() self:hideKindleStatusBar(false) end)
    end
    Perf.mark("shelf_view_begin")
    SHARED.cover_paths = cover_paths
    if self._shelf_view then
        UIManager:close(self._shelf_view)
        self._shelf_view = nil
    end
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
            SHARED.shelf_view = nil
            local home = self._home_view
            if home and not home._miu_closed then
                -- 首页还在栈里：关书架后直接唤醒它，瞬间回首页。
                -- 不做 setDirty("all","full")：那会把栈底的文件管理器一起
                -- 标脏并触发整屏刷新，真机上就是「闪一下 KOReader 页面」。
                if shelf and not shelf._miu_closed then
                    guard(function() UIManager:close(shelf) end)
                end
                guard(function() SHARED.services.home_ticker.startHomeTicker(self, home) end)
                Repaint.setDirty(home, "ui")
                -- 略后再按最新进度重建一次（静默，读者可能已经翻过章）
                Timer.after(Timer.key_for(self, "shelf.return_home"), 1.2, function()
                    if self._opening_book or SHARED.open_path then return end
                    if self._home_view ~= home or home._miu_closed then return end
                    guard(function() SHARED.services.home.refreshHomeIfOpen(self) end)
                end)
            else
                -- 首页已不在栈里：先建好新首页（新页压在书架之上），
                -- 再收掉书架；中间不留 repaint 空档。
                local ok, err_id, err_text = guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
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
            -- 0.6.215：书架翻页后必须把当前页记回插件状态。
            -- 删除书籍会走 _refreshShelvesAfterRemove -> showBookshelf(self._shelf_page)；
            -- 旧实现只更新了 miui 内部 page，_shelf_page 永远停在进入书架时那一页，
            -- 于是删完书重建就落回书架第一页。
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
            SHARED.cover_paths = paths
            if shelf_view then
                SHARED.services.cover._queueMissingCovers(self, books, first, last, layout, miui_books, shelf_view)
            end
        end,
        on_back = returnToHome,
        -- 书架第一页继续向右滑：回「我的首页」；非第一页仍由 swipe 先翻上一页。
        on_swipe_back = returnToHome,
        on_close = function()
            self._shelf_view = nil
            -- 书架以任何方式关掉（返回键/开书/系统关闭）后，首页心跳要接回来；
            -- 开书中（_opening_book）由 openBook 自己管，别在这里抢
            if self._opening_book or SHARED.open_path then return end
            local home = self._home_view
            if home and not home._miu_closed then SHARED.services.home_ticker.startHomeTicker(self, home) end
        end,
    }
    self._shelf_view = view
    SHARED.shelf_view = view
    Perf.mark("shelf_view_show")
    -- 首屏未缓存的封面走后台补，不阻塞书架显示。
    -- 0.6.274：页范围以视图实际的 perpage / page 为准（视图可能把传入页夹到末页），
    -- 别再按另一套 layout 猜，否则每页最后一行永远补不到封面。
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
        -- 不在打开目录前同步下载封面：没有本地缓存的书要先卡 8~16s 才出目录。
        -- 先渲染占位块，目录出来后再在空闲时补一张（下次打开就直接命中）。
        if not cover_path and self.cover_cache:sourceFor(book) then
            Timer.after(Timer.key_for(self, "shelf.catalog_cover"), 1.5, function()
                if self._opening_book or SHARED.open_path then return end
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
