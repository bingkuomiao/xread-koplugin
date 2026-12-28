local M = {}
local Err = require("xread.core.err")
local _ = require("gettext")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local SHARED = require("xread.core.shared")
local Perf = require("xread.core.perf")
local Autotest = require("xread.core.autotest")
local Plog = require("xread.core.plog")
local Layout = require("xread.uikit.layout")
local Overlay = require("xread.uikit.overlay")
local Repaint = require("xread.uikit.repaint")
local CatalogView = require("xread.book.catalog_view")
local ComicLayout = require("xread.reader.comic_layout")
local LocalUtil = require("xread.core.local_util")
local Timer = require("xread.core.timer")
local wallClock = Timer.now
local xreadTocEntries = LocalUtil.xreadTocEntries
local isComic = LocalUtil.isComic
local guard = Err.scope("xread.host.catalog", "host.catalog.guard").safe
function M.setup(env)
    local XRead = env.XRead; local api = {}
    local Ctx = env.Ctx or {}
    local function openCatalogView(self, book, chapters, cfg)
        Perf.begin("catalog_open")
        api.cancelCatalogJump(self)
        if self._catalog_view then
            Overlay.close(self._catalog_view, { channel = "catalog" })
            self._catalog_view = nil
        end
        local cover_path = cfg.cover_path
        if not cover_path or cover_path == "" then
            -- 优先复用本地已缓存封面（任意尺寸）：本地有图却显示「无封面」是用户实测过的毛病
            local layout = Layout.shelf(1)
            cover_path = SHARED.runtime:get("cover_paths") and SHARED.runtime:get("cover_paths")[book]
            if not cover_path then
                cover_path = self.cover_cache:bestPathFor(book, layout.cover_w, layout.cover_h)
            end
        end
        local LC = SHARED.services.lifecycle
        local cat_scope
        if LC then
            LC.close_key("catalog", "catalog_reopen")
            cat_scope = LC.open("catalog", "catalog", "book")
        end
        local view
        view = CatalogView:new{
            lifecycle_scope = cat_scope, lifecycle = LC,
            on_lifecycle_close = LC and function() api.cancelCatalogJump(self); LC.close(cat_scope, "catalog_close") end,
            book = book,
            chapters = chapters,
            cover_path = cover_path,
            dur_index = cfg.dur_index,
            page = cfg.page or 1,
            order = cfg.order or "asc",
            swipe_reverse = tostring(SHARED.services.settings_log.getSetting(self, "catalog_swipe", "up_prev") or "up_prev") == "down_prev",
            back_label = cfg.back_label,
            on_select = function(i)
                SHARED.services.catalog.queueCatalogJump(self, view, book, chapters, i)
            end,
            on_back = function() cfg.on_back(view) end,
            on_order_toggle = function(next_order)
                if not view:setPage(1, next_order) then cfg.reopen(1, next_order) end
            end,
            on_page_changed = function(new_page)
                if not view:setPage(new_page, view.order) then cfg.reopen(new_page, cfg.order) end
            end,
            cache_fn = function(i, is_comic) return SHARED.services.catalog.chapterCacheState(self, book, i, chapters, is_comic) end,
            on_cache_changed = function(p)
                cfg.reopen(p, cfg.order)
            end,
        }
        self._catalog_view = view
        local tb = SHARED.services.toolbar_ui; local dark = false
        guard(function() dark = tb and tb.visualNightOn and tb.visualNightOn(self) == true end)
        local mode = Repaint.catalog_mode(dark)
        Overlay.show(view, { channel = "catalog", commit = false, show_mode = mode, repaint_mode = mode })
        Perf.finish("catalog_open", "chapters=" .. tostring(#(chapters or {})))
        return view
    end
function api.showReaderCatalog(self, page, order)
    -- 翻页/缓存回调会带 page/order 参数，那些重建必须允许。
    if page == nil and order == nil and self._catalog_view
        and not self._catalog_view._miu_closed then
        Plog.dlog("catalog", "dedupe open")
        return
    end
    -- 跳章切文档期间：目录只是等新文档就绪的遮罩；SHARED.session.txt_path 暂时为空时静默跳过。
    if self._switch_overlay then return end
    local doc = self.ui.document
    if not doc or not doc.file then return end
    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
    -- 从别处打开的普通文件：退回书架去选书
    if not book or not chapters or SHARED.session:get("txt_path") ~= doc.file then
        SHARED.services.feedback.showInfo(self, _("请从书架打开书籍"))
        return
    end
    -- 翻页后立刻点目录时防抖还没跑，会把「在读」标在上一章。先同步重算一次。
    guard(function()
        if SHARED.services.reader_page then SHARED.services.reader_page.refreshReaderChrome(self) end
    end)
    -- 默认翻到当前章所在的那一页，不用从头翻
    if not page then
        local L = CatalogView.computeLayout()
        local idx = math.max(1, math.min(SHARED.session:get("index") or 1, #chapters))
        page = math.max(1, math.ceil(idx / math.max(1, L.page_size)))
    end
    openCatalogView(self, book, chapters, {
        dur_index = (SHARED.session:get("index") or 1) - 1,
        page = page,
        order = order,
        -- 阅读器内呼出：返回按钮只收目录，露出下面的正文
        back_label = _("返回"),
        reopen = function(p, ord) api.showReaderCatalog(self, p, ord) end,
        on_back = function(view)
            api.cancelCatalogJump(self)
            self._catalog_view = nil
            -- 用户没等跳章完成就返回：撤销「等新文档就绪再关目录」的挂起状态
            if self._switch_overlay == view then self._switch_overlay = nil end
            Overlay.close(view, { channel = "catalog" })
        end,
    })
end
function api.cancelCatalogJump(self)
    if self._catalog_jump_timer_key then Timer.cancel(self._catalog_jump_timer_key); self._catalog_jump_timer_key = nil end
    self._catalog_jump_pending, self._catalog_jump_view = nil, nil
end
function api.queueCatalogJump(self, view, book, chapters, i)
    if self._catalog_jump_view and self._catalog_jump_view ~= view then api.cancelCatalogJump(self) end
    if view and view.lifecycle_scope and not view.lifecycle_scope.alive then api.cancelCatalogJump(self) end
    self._catalog_jump_pending = { view = view, book = book, chapters = chapters, i = i }
    if self._catalog_jump_timer_key then return end
    self._catalog_jump_view = view
    self._catalog_jump_timer_key = Timer.after(Timer.key_for(self, "catalog.jump_debounce"), 0.02, function()
        self._catalog_jump_timer_key = nil
        self._catalog_jump_view = nil
        local p = self._catalog_jump_pending
        self._catalog_jump_pending = nil
        if not p then return end
        Plog.dlogd("catalog_tap", "debounce i=%s", tostring(p.i))
        if Autotest.enabled() then
            Autotest.log("catalog_jump_debounce i=" .. tostring(p.i))
        end
        api.jumpToChapterFromCatalog(self, p.view, p.book, p.chapters, p.i)
    end, view and view.lifecycle_scope or (SHARED.services.lifecycle and (SHARED.services.lifecycle.current("book") or SHARED.services.lifecycle.app())))
    if not self._catalog_jump_timer_key then api.cancelCatalogJump(self) end
end
function api.jumpToChapterFromCatalog(self, view, book, chapters, i)
    -- 第二下会再排一次 _openChapterPrefetched（两次 switchDocument 抢同一个 ReaderUI）。
    local _jump_key = tostring((book and (book.bookUrl or book.name)) or "") .. "#" .. tostring(i)
    local _jump_now = wallClock()
    if self._catalog_jump_key == _jump_key
        and (_jump_now - (self._catalog_jump_at or 0)) < 0.8 then
        Plog.dlog("catalog_tap", "dedupe i=%s", tostring(i))
        return
    end
    self._catalog_jump_key, self._catalog_jump_at = _jump_key, _jump_now
    -- 卷标题本身也是一章：有正文显示正文，无正文显示标题占位，绝不改落点。
    if os.getenv("XREAD_DIAG") == "1" then
        print(string.format("[XREAD_DIAG] catalog_tap i=%s total=%s title=%s cur=%s",
            tostring(i), tostring(chapters and #chapters),
            tostring(chapters and chapters[i] and chapters[i].title), tostring(SHARED.session:get("index"))))
    end
    Plog.dlogd("catalog_tap", "i=%s total=%s title=%s cur=%s",
        tostring(i), tostring(chapters and #chapters),
        tostring(chapters and chapters[i] and chapters[i].title), tostring(SHARED.session:get("index")))
    -- 真机反馈：当前章双击会黑一下并重载（漫画要重解 CBZ）；同文档内跳章只需 GotoPage。
    do
        local ui = self.ui
        local df = tonumber(SHARED.session:get("doc_first"))
        local dl = tonumber(SHARED.session:get("doc_last"))
        local same_doc = ui and ui.document and ui.document.file
            and SHARED.session:get("txt_path") == ui.document.file
        -- 同章也算：用户双击的正是当前章，重解文档纯属白等，定位到章首即可。
        if same_doc and df and dl and i >= df and i <= dl then
            local page
            local cl = SHARED.session:get("comic_layout")
            if type(cl) == "table" and #cl > 0 then
                page = select(1, ComicLayout.rangeOf(cl, i))
            else
                -- 原生 toc 第一条常为 HTML <title> 空条目；过滤空标题后下标才与章节号对齐。
                local entries = xreadTocEntries(ui)
                local k = (tonumber(i) or 0) - (tonumber(df) or 1) + 1
                local entry = entries and entries[k] or nil
                page = entry and tonumber(entry.page)
            end
            if page and page > 0 then
                Plog.dlogd("catalog_locate", "i=%d page=%d same_doc=1", i, page)
                self._catalog_view = nil
                guard(function() Overlay.close(view, { channel = "catalog" }) end)
                local finish_switch = SHARED.services.open_chapter._beginChapterSwitch(self, book, chapters, i)
                local LC = SHARED.services.lifecycle
                Timer.next_tick(function()
                    guard(function() ui:handleEvent(Event:new("GotoPage", page)) end)
                    guard(function() SHARED.services.reader_page.refreshReaderChrome(self) end)
                    finish_switch()
                end, LC and (LC.current("book") or LC.app()))
                return
            end
        end
    end
    if self._switch_overlay and self._switch_overlay ~= view then
        -- 纯关闭且紧接着进入换章冻结；裸 close 会被兜底成整屏 partial，露出旧正文一帧。
        guard(function() Overlay.close(self._switch_overlay, { channel = "catalog" }) end)
    end
    self._switch_overlay = view
    self._catalog_view = nil
    -- 兜底：新文档一直没就绪（网络失败/文件坏）也不能把目录永久留在屏幕上
    Timer.after(Timer.key_for(self, "catalog.switch_fallback"), 15, function()
        if self._switch_overlay == view then
            self._switch_overlay = nil
            guard(function() Overlay.close(view, { channel = "catalog" }) end)   -- 0.6.212：统一关闭 + full
        end
    end, Timer.app_scope())
    local _land = isComic(book) and "start" or nil
    SHARED.services.prefetch._openChapterPrefetched(self, book, chapters, i, nil, _land)
end
-- opts.back_label：可选；离线兜底要与阅读器内呼出的目录同款（「返回」）时传。
function api.showCatalog(self, book, chapters, dur_index, page, cover_path, order, opts)
    local function reopen(p, ord)
        api.showCatalog(self, book, chapters, dur_index, p, cover_path, ord, opts)
    end
    openCatalogView(self, book, chapters, {
        dur_index = dur_index,
        page = page,
        order = order,
        cover_path = cover_path,
        back_label = opts and opts.back_label,
        reopen = reopen,
        on_back = function(view)
            -- 原来 forceRePaint() 在队列为空时会被兜底成「整屏 partial」，
            -- 目录的按钮线条会半透明地留在正文上，再被书架盖掉。
            self._catalog_view = nil
            Overlay.close(view, { channel = "catalog" })
            SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1)
        end,
    })
end
local function chapterState()
    return require("xread.cache.chapter_state")
end
-- 目录页预加载高亮：第 i 章正在后台缓存时返回 "active"
function api.chapterCacheState(self, book, i, chapters, is_comic)
    return chapterState().state(self, Ctx, book, i, chapters, is_comic)
end
function api._notifyCatalogCache(self)
    return chapterState().notify(self, Ctx)
end
    SHARED.services.catalog = api
end
return M
