-- xread/host/catalog.lua —— 目录页与跳章入口（0.6.286，286-D）。
--
-- 从 main.lua 原样搬出 showReaderCatalog / queueCatalogJump /
-- jumpToChapterFromCatalog / showCatalog。它们与开书链路是「调用关系」而不是
-- 「共享状态」：真正换章仍走 self:_openChapterPrefetched / _beginChapterSwitch，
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
local Layout = require("xread.ui.layout")
local Overlay = require("xread.ui.overlay")
local Repaint = require("xread.xreadui.repaint")
local CatalogView = require("xread.book.catalog_view")
local ComicLayout = require("xread.reader.comic_layout")
local WallClock = require("xread.core.wall_clock")
local LocalUtil = require("xread.core.local_util")
local Timer = require("xread.core.timer")

local wallClock = WallClock.now
local xreadTocEntries = LocalUtil.xreadTocEntries
local isComic = LocalUtil.isComic

local function guard(fn, ...)
    return Err.safe("xread.host.catalog", "host.catalog.guard", nil, fn, ...)
end

function M.setup(env)
    local XRead = env.XRead
    -- 0.6.288：ctx（Context/Perf/Repaint/SHARED/UIManager/... 的注入表）由 main 在
    -- mount 之前赋好再传进来，本模块 setup 期就能拿到，不再依赖文件末尾时序。
    local Ctx = env.Ctx or {}

function XRead:showReaderCatalog(page, order)
    -- 0.6.170（重入）：用户连点「目录」时，第二次不要再关掉刚建好的目录重建。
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
        self:showInfo(_("请从书架打开书籍"))
        return
    end
    if self._catalog_view then
        Overlay.close(self._catalog_view, { channel = "catalog" })
        self._catalog_view = nil
    end
    -- 0.6.137：同上——目录的「在读」高亮取自 SHARED.index，
    -- 翻页后立刻点目录时防抖还没跑，会把「在读」标在上一章。先同步重算一次。
    guard(function()
        if self._refreshReaderChromeFromPage then self:_refreshReaderChromeFromPage() end
    end)
    -- 默认翻到当前章所在的那一页，不用从头翻
    if not page then
        local L = CatalogView.computeLayout()
        local idx = math.max(1, math.min(SHARED.index or 1, #chapters))
        page = math.max(1, math.ceil(idx / math.max(1, L.page_size)))
    end
    local layout = Layout.shelf(1)
    -- 优先复用书架已经下好的封面（书架缓存按尺寸分 key，这里把可能的书架版式都试一遍）
    local cover_path = SHARED.cover_paths and SHARED.cover_paths[book]
    if not cover_path then
        cover_path = self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
    end
    if not cover_path then
        for n = 1, 12 do
            local l = Layout.shelf(n)
            local p = self.cover_cache:pathFor(book, l.cover_w, l.cover_h)
            if p then cover_path = p; break end
        end
    end
    local view
    view = CatalogView:new{
        book = book,
        chapters = chapters,
        cover_path = cover_path,
        dur_index = (SHARED.index or 1) - 1,
        page = page,
        order = order or "asc",
        back_label = _("返回"),
        on_select = function(i)
            self:queueCatalogJump(view, book, chapters, i)
        end,
        on_back = function()
-- 0.6.131/0.6.132：整屏覆盖层关闭必须显式要整屏 full 刷。原来的 close() 走 _refresh(nil) 是空操作，
-- 主循环兜底发一次整屏 partial（真机 0.6~1.0s 出现），目录的细线条按钮还没退干净、正文就从缝里透出来。
-- 0.6.132 统一走 Repaint.close(view)，把 full 作为 refreshtype 直接传给 close；不再用 commit()+forceRePaint()（后者会多刷一次）。
            self._catalog_view = nil
            -- 用户没等跳章完成就返回：撤销「等新文档就绪再关目录」的挂起状态
            if self._switch_overlay == view then self._switch_overlay = nil end
            Overlay.close(view, { channel = "catalog" })
        end,
        on_order_toggle = function(next_order)
            -- 切顺序时回到第 1 页：倒序就从最后一章开始看
            self:showReaderCatalog(1, next_order)
        end,
        on_page_changed = function(new_page)
            self:showReaderCatalog(new_page, order)
        end,
        cache_fn = function(i, is_comic) return self:chapterCacheState(book, i, chapters, is_comic) end,
        on_cache_changed = function(p) self:showReaderCatalog(p, order) end,
    }
    self._catalog_view = view
    -- 0.6.212：目录页迁 Overlay（通道单实例 + 关闭兜底）；刷新仍保持整屏 full。
    Overlay.show(view, { channel = "catalog", commit = false })
    Repaint.setDirty(view, "full")
end

function XRead:queueCatalogJump(view, book, chapters, i)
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
        self:jumpToChapterFromCatalog(p.view, p.book, p.chapters, p.i)
    end)
end

function XRead:jumpToChapterFromCatalog(view, book, chapters, i)
    -- 0.6.170：目录重入保护。双击同一章时第一下已经收掉目录并开始换文档，
    -- 第二下会再排一次 _openChapterPrefetched（两次 switchDocument 抢同一个 ReaderUI）。
    local _jump_key = tostring((book and (book.bookUrl or book.name)) or "") .. "#" .. tostring(i)
    local _jump_now = wallClock()
    -- 0.6.186（O5）：与 openAtChapter 同步收窗 1.5s → 0.8s（只拦真实双击）
    if self._catalog_jump_key == _jump_key
        and (_jump_now - (self._catalog_jump_at or 0)) < 0.8 then
        Plog.dlog("catalog_tap", "dedupe i=%s", tostring(i))
        return
    end
    self._catalog_jump_key, self._catalog_jump_at = _jump_key, _jump_now
    -- 0.6.123：目录点哪就开哪，不再偷偷跳过卷标题。
    -- 0.6.116 曾在这里用 resolveReadableIndex 把卷标题（isVolume）跳到下一章，
    -- 根因是当时取空正文会弹窗；0.6.122 已改成「取不到正文用标题占位、绝不弹窗」，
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
    -- 0.6.138：点「已经在当前文档里」的章节不再重载文档，直接定位到该章起始页。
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
                -- 0.6.173：这里过去直接拿原生 toc[i-df+1]。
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
                local finish_switch = self:_beginChapterSwitch(book, chapters, i)
                UIManager:nextTick(function()
                    guard(function() ui:handleEvent(Event:new("GotoPage", page)) end)
                    guard(function() self:_refreshReaderChromeFromPage() end)
                    finish_switch()
                end)
                return
            end
        end
    end
    if self._switch_overlay and self._switch_overlay ~= view then
        -- 0.6.133：这里关的是「另一个插件实例遗留的等待浮层」（FM / ReaderUI 各一份），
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
-- 0.6.117：目录点未缓存章节也走子进程预取 + 非阻塞等待，浮层盖着底衬，正文就绪后 openAtChapter 切换，失败由浮层兜底计时器收掉。
-- 0.6.229（缺陷）：此处原来不带 land。漫画一话一包，换包后 doc sidecar 记着上次页码，「目录点第 8 话」落到 3/17（日志实测无 comic_land arm）。
-- 跳章语义就是「从头看这一话」，漫画必须显式章首；小说按章拼 HTML、首帧即章首，不加 land 以免多余 GotoPage。
    local _land = isComic(book) and "start" or nil
    self:_openChapterPrefetched(book, chapters, i, nil, _land)
end

function XRead:showCatalog(book, chapters, dur_index, page, cover_path, order)
    Perf.begin("catalog_open")
    if self._catalog_view then
        Overlay.close(self._catalog_view, { channel = "catalog" })
        self._catalog_view = nil
    end
    local view
    view = CatalogView:new{
        book = book,
        chapters = chapters,
        cover_path = cover_path,
        dur_index = dur_index,
        page = page or 1,
        order = order or "asc",
        on_select = function(i)
            -- 同阅读器内目录：目录盖到新文档就绪再关，避免中间空档闪出书架/首页
            self:queueCatalogJump(view, book, chapters, i)
        end,
        on_back = function()
            -- 0.6.131：同阅读器内目录——先整屏 full 刷干净再建书架。
            -- 原来 forceRePaint() 在队列为空时会被兜底成「整屏 partial」，
            -- 目录的按钮线条会半透明地留在正文上，再被书架盖掉。
            self._catalog_view = nil
            Overlay.close(view, { channel = "catalog" })
            self:showBookshelf(self._shelf_page or 1)
        end,
        on_order_toggle = function(next_order)
            self:showCatalog(book, chapters, dur_index, 1, cover_path, next_order)
        end,
        on_page_changed = function(new_page)
            self:showCatalog(book, chapters, dur_index, new_page, cover_path, order)
        end,
        cache_fn = function(i, is_comic) return self:chapterCacheState(book, i, chapters, is_comic) end,
        on_cache_changed = function(p)
            self:showCatalog(book, chapters, dur_index, p, cover_path, order)
        end,
    }
    self._catalog_view = view
    -- 0.6.212：书架入口的目录页同样走 Overlay 通道。
    Overlay.show(view, { channel = "catalog", commit = false })
    Repaint.setDirty(view, "full")
    Perf.finish("catalog_open", "chapters=" .. tostring(#(chapters or {})))
end

-- ---------- 章节缓存状态 / 目录灰底（0.6.288 从 main 下沉） ----------
-- 判定与刷新逻辑在 xread/feature/feature_chapter_state.lua（0.6.232 拆的）。这里只留委托，
-- 与原来 main 里那两段逐字等价；区别是 ctx 由 env.Ctx 传入而不是读 main 的局部表。
-- 懒加载：本文件加载期不 require feature 层，避免装配顺序与环形依赖。
local function chapterState()
    return require("xread.feature.feature_chapter_state")
end

-- 目录页预加载高亮：第 i 章正在后台缓存时返回 "active"
function XRead:chapterCacheState(book, i, chapters, is_comic)
    return chapterState().state(self, Ctx, book, i, chapters, is_comic)
end

function XRead:_notifyCatalogCache()
    return chapterState().notify(self, Ctx)
end

end

return M
