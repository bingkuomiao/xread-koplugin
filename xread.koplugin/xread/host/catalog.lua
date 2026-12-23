-- xread/host/catalog.lua —— 目录页与跳章入口（0.6.286，286-D）。
--
-- 从 main.lua 原样搬出 showReaderCatalog / queueCatalogJump /
-- jumpToChapterFromCatalog / showCatalog。它们与开书链路是「调用关系」而不是
-- 「共享状态」：真正换章仍走 SHARED.services.prefetch._openChapterPrefetched / _beginChapterSwitch，
-- 目录层只负责建视图、点章去抖、落点判定与关闭时机。
--
-- 依赖全部在本文件 require；只有宿主类 XRead 经 env 传入。
-- 两处延时任务改用 core/timer（带 key），不再裸 scheduleIn。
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
    -- 0.6.288：ctx（Context/Perf/Repaint/SHARED/UIManager/... 的注入表）由 main 在
    -- mount 之前赋好再传进来，本模块 setup 期就能拿到，不再依赖文件末尾时序。
    local Ctx = env.Ctx or {}
    -- 0.7.19：目录页唯一构建入口。书架入口（showCatalog）、阅读器入口
    -- （showReaderCatalog）与离线兜底（openBook 探活失败）都走这里，区别只在
    -- back_label 与返回/重建回调；不许再另起一套 CatalogView:new。
    local function openCatalogView(self, book, chapters, cfg)
        Perf.begin("catalog_open")
        if self._catalog_view then
            Overlay.close(self._catalog_view, { channel = "catalog" })
            self._catalog_view = nil
        end
        local cover_path = cfg.cover_path
        if not cover_path or cover_path == "" then
            -- 优先复用本地已缓存封面（任意尺寸）：本地有图却显示「无封面」是用户实测过的毛病
            local layout = Layout.shelf(1)
            cover_path = SHARED.cover_paths and SHARED.cover_paths[book]
            if not cover_path then
                cover_path = self.cover_cache:bestPathFor(book, layout.cover_w, layout.cover_h)
            end
        end
        local view
        view = CatalogView:new{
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
        -- 0.6.212：目录页迁 Overlay（通道单实例 + 关闭兜底）。
        -- 0.7.71：大面板清底模式上屏/关闭（墨水屏 [partial]）；去掉追加的整屏 full，
        -- 否则同 tick 合并升级成整屏 full 黑闪（每次点「目录」先黑一下）。
        local mode = Repaint.catalog_mode()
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
    -- 跳章切文档期间：目录只是等新文档就绪的遮罩，缓存轮询/翻页回调会重建它。
    -- onCloseDocument 此时把 SHARED.txt_path 清成 nil，下面的守卫会误判成
    -- 「从别处打开的普通文件」，闪一下「请从书架打开书籍」。切换期间静默跳过。
    if self._switch_overlay then return end
    local doc = self.ui.document
    if not doc or not doc.file then return end
    local book, chapters = SHARED.book, SHARED.chapters
    -- 从别处打开的普通文件：退回书架去选书
    if not book or not chapters or SHARED.txt_path ~= doc.file then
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
        local idx = math.max(1, math.min(SHARED.index or 1, #chapters))
        page = math.max(1, math.ceil(idx / math.max(1, L.page_size)))
    end
    openCatalogView(self, book, chapters, {
        dur_index = (SHARED.index or 1) - 1,
        page = page,
        order = order,
        -- 阅读器内呼出：返回按钮只收目录，露出下面的正文
        back_label = _("返回"),
        reopen = function(p, ord) api.showReaderCatalog(self, p, ord) end,
        on_back = function(view)
            self._catalog_view = nil
            -- 用户没等跳章完成就返回：撤销「等新文档就绪再关目录」的挂起状态
            if self._switch_overlay == view then self._switch_overlay = nil end
            Overlay.close(view, { channel = "catalog" })
        end,
    })
end
function api.queueCatalogJump(self, view, book, chapters, i)
    self._catalog_jump_pending = { view = view, book = book, chapters = chapters, i = i }
    if self._catalog_jump_timer then return end
    self._catalog_jump_timer = true
    Timer.after(Timer.key_for(self, "catalog.jump_debounce"), 0.12, function()
        self._catalog_jump_timer = nil
        local p = self._catalog_jump_pending
        self._catalog_jump_pending = nil
        if not p or (p.view and p.view._closed) then return end
        Plog.dlogd("catalog_tap", "debounce i=%s", tostring(p.i))
        if Autotest.enabled() then
            Autotest.log("catalog_jump_debounce i=" .. tostring(p.i))
        end
        api.jumpToChapterFromCatalog(self, p.view, p.book, p.chapters, p.i)
    end)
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
    -- 跳过逻辑失去意义反而违背用户意图——点「第一卷 紫霞宗」却跳到第一章正文。
    -- 现在卷标题本身也是一章：有正文就显示正文，无正文就显示标题占位，绝不改落点。
    if os.getenv("XREAD_DIAG") == "1" then
        print(string.format("[XREAD_DIAG] catalog_tap i=%s total=%s title=%s cur=%s",
            tostring(i), tostring(chapters and #chapters),
            tostring(chapters and chapters[i] and chapters[i].title), tostring(SHARED.index)))
    end
    Plog.dlogd("catalog_tap", "i=%s total=%s title=%s cur=%s",
        tostring(i), tostring(chapters and #chapters),
        tostring(chapters and chapters[i] and chapters[i].title), tostring(SHARED.index))
    -- 真机反馈：在当前章第一页打开目录、双击当前章，屏幕会黑一下并重新加载一遍
    -- （漫画更明显：要重新解析整个 CBZ）。同一份文档里跳章本来只是 GotoPage 的事。
    do
        local ui = self.ui
        local df = tonumber(SHARED.doc_first)
        local dl = tonumber(SHARED.doc_last)
        local same_doc = ui and ui.document and ui.document.file
            and SHARED.txt_path == ui.document.file
        -- 同章也算：用户双击的正是当前章时，重新解析一遍文档纯属白等
        -- （漫画要重新打开整个 CBZ），定位到章首即可。
        if same_doc and df and dl and i >= df and i <= dl then
            local page
            local cl = SHARED.comic_layout
            if type(cl) == "table" and #cl > 0 then
                page = select(1, ComicLayout.rangeOf(cl, i))
            else
                -- 原生 toc 第一条是 HTML <title> 生成的无内容条目，真实章节从第二条起，
                -- 于是「点目录第151章」会定位到第150章的起始页（用户实测）。
                -- 用过滤空标题后的条目表，下标才与章节号对齐。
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
                UIManager:nextTick(function()
                    guard(function() ui:handleEvent(Event:new("GotoPage", page)) end)
                    guard(function() SHARED.services.reader_page.refreshReaderChrome(self) end)
                    finish_switch()
                end)
                return
            end
        end
    end
    if self._switch_overlay and self._switch_overlay ~= view then
        -- 纯关闭且紧接着就要进入换章冻结。裸 close 会被兜底成整屏 partial，
        -- 把底下的旧正文先画出来一帧再冻结 —— 用户看到的就是「闪一下再跳章」。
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
    end)
-- 0.6.229（缺陷）：此处原来不带 land。漫画一话一包，换包后 doc sidecar 记着上次页码，「目录点第 8 话」落到 3/17（日志实测无 comic_land arm）。
-- 跳章语义就是「从头看这一话」，漫画必须显式章首；小说按章拼 HTML、首帧即章首，不加 land 以免多余 GotoPage。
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
-- ---------- 章节缓存状态 / 目录灰底（0.6.288 从 main 下沉） ----------
-- 判定与刷新逻辑在 xread/cache/chapter_state.lua（0.6.232 拆的）。这里只留委托，
-- 与原来 main 里那两段逐字等价；区别是 ctx 由 env.Ctx 传入而不是读 main 的局部表。
-- 懒加载：本文件加载期不 require feature 层，避免装配顺序与环形依赖。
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
