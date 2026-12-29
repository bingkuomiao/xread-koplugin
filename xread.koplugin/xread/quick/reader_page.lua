-- xread/quick/reader_page.lua —— 页事件监听、chrome 刷新、相邻章预取与 onReaderReady。
-- 0.6.283：自 feature_quick_actions 搬迁，onReaderReady 保持原语句顺序。
local Autotest = require("xread.core.autotest")
local ChapterNo = require("xread.core.chapter_no")
local ComicLayout = require("xread.reader.comic_layout")
local Context = require("xread.core.context")
local Footer = require("xread.reader.reader_footer")
local Night = require("xread.reader.reader_night")
local Perf = require("xread.core.perf")
local Plog = require("xread.core.plog")
local ReaderToolbar = require("xread.uikit.reader_toolbar")
local Repaint = require("xread.uikit.repaint")
local T = require("ffi/util").template
local _ = require("gettext")
local Common = require("xread.quick.common")
local guard = Common.guard
local prefetchPageNo = Common.prefetchPageNo
local Turn = require("xread.quick.turn")
local Timer = require("xread.core.timer")
local Paths = require("xread.core.paths")
-- 0.8.21（架构第十二批）：位置文案直接用 core.chapter_no，quick 不再反向依赖 book.catalog_view。
local function posLabel(chapters, index, total, is_comic)
    local no, tot = ChapterNo.pos(chapters, index, total)
    return T(is_comic and _("第 %1 / %2 话") or _("第 %1 / %2 章"), tostring(no), tostring(tot))
end
-- 0.7.62：运行产物迁到 <data>/xread/books/ 后，正文文件路径随之改变。
-- 同时认旧路径，兼容迁移前已打开、会话中途还没重开的文档。
local function isOurDoc(f)
    if not f then return false end
    return f:find(Paths.bookDir() .. "/", 1, true) ~= nil
        or f:find("/xread_books/", 1, true) ~= nil
end
local M = {}
function M.setup(env)
    local XRead = env.XRead; local _onReaderPageChanged, _maybePrefetchNextBatch
    local SHARED = env.SHARED; local api = SHARED.services.reader_page or {}; SHARED.services.reader_page = api
    local pageChapterIndex = env.pageChapterIndex
    local chapterTitleAgrees = env.chapterTitleAgrees
    local fileSize = env.fileSize
    local disableEndPopup = env.disableEndPopup
    Repaint.set_night_text_chapter_resolver(function(ui, pageno)
        return pageChapterIndex(ui, pageno, SHARED.session:get("chapters"),
            SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
    end)
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end
    local function _ensureReaderPageWatcher(self)
        local ui = Context.current(self)
        if not ui or self._page_watcher_ui == ui then return end
        self._page_watcher_ui = ui
        local ok_w, Widget = guard(require, "ui/widget/widget")
        if not ok_w then return end
        local owner = self
        local Watcher = Widget:extend{
            onPageUpdate = function() _onReaderPageChanged(owner) end,
            onPosUpdate = function() _onReaderPageChanged(owner) end,
        }
        local watcher = Watcher:new{}
        -- always_active=true：即使当前不在前台也收事件
        guard(function() ui:registerModule("xreadPageWatcher", watcher, true) end)
    end
    -- 同一帧里可能连发多个 PageUpdate（跨章时还有 PosUpdate），0.3s 防抖合并成一次刷新
    function _onReaderPageChanged(self)
        if os.getenv("XREAD_DIAG") == "1" then
            local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
            print(string.format("[XREAD_DIAG] page_changed pageno=%s pages=%s idx=%s first=%s last=%s",
                tostring(footer and footer.pageno), tostring(footer and footer.pages),
                tostring(SHARED.session:get("index")), tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last"))))
        end
        -- 0.6.214（rev2）：按阅读进度触发相邻章预取。必须在下面的 0.3s chrome 防抖之前判断， 否则连续快速翻页时最后几页可能被合并掉，错过「过半」这个点。
        local prefetchSvc = SHARED.services and SHARED.services.prefetch
        if prefetchSvc and type(prefetchSvc._maybePrefetchAdjacentByPage) == "function" then
            guard(function()
                local ui = Context.current(self)
                if not (ui and ui.document and SHARED.session:get("txt_path") == ui.document.file) then ui = SHARED.runtime:get("ui") end
                local docp = prefetchPageNo(ui, SHARED)
                local idxp = docp and pageChapterIndex(ui, docp, SHARED.session:get("chapters"),
                    SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
                if idxp then prefetchSvc._maybePrefetchAdjacentByPage(self, ui, docp, idxp) end
            end)
        end
        -- 此时页脚不单独重绘（这行能解释「文本对了但像素没变」）。
        guard(function()
            local ui = Context.current(self)
            if not (ui and ui.document and SHARED.session:get("txt_path") == ui.document.file) then ui = SHARED.runtime:get("ui") end
            local doc = ui and ui.document
            local footer = ui and ui.view and ui.view.footer
            local docp = doc and doc.getCurrentPage and doc:getCurrentPage()
            -- 别用 SHARED.session.index：它由 PosUpdate 写入，常比 doc 页码慢一拍， 会让日志看起来「正文 488、日志 487」。这里按 docp 现算。
            local idxp = docp and pageChapterIndex(ui, docp, SHARED.session:get("chapters"),
                SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
            Plog.dlogd("page_turn", "docp=%s footp=%s pages=%s idx=%s first=%s last=%s gate=%s",
                tostring(docp),
                tostring(footer and footer.pageno), tostring(footer and footer.pages),
                tostring(idxp), tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")),
                tostring(SHARED.tasks:get("footer_gate") and 1 or 0))
        end)
        -- → 页脚文本更新了但像素 一直停在跳章那一章（用户截图：正文 488、页尾 486）。这里只在页脚文本 真的变了时补一次「页脚区域 ui 刷」，不会每页双刷。
        if not SHARED.tasks:get("footer_gate") then
            guard(function()
                local ui = Context.current(self)
                if not (ui and ui.document and SHARED.session:get("txt_path") == ui.document.file) then
                    ui = SHARED.runtime:get("ui")
                end
                local footer = ui and ui.view and ui.view.footer
                if not (footer and footer.genFooterText and footer.updateFooterText) then return end
                local doc = ui.document
                local pageno = doc and doc.getCurrentPage and doc:getCurrentPage()
                if pageno and footer.pageno ~= pageno then footer.pageno = pageno end
                local text = footer:genFooterText()
                if type(text) == "string" and text ~= SHARED.session:get("_footer_painted_text") then
                    -- 0.7.89：prev 必须取「上一次真正上屏的文本」；footer.footer_text.text 可能
                    -- 已被 KOReader 原生 onPageUpdate(false) 提前写成新文本，拿它比较会永远相等
                    -- 从而丢掉局部刷判定。
                    local prev_text = tostring(SHARED.session:get("_footer_painted_text") or "")
                    SHARED.session:set("_footer_painted_text", text)
                    -- 先无重绘更新文本/布局，再按前后文本差异只标脏右端页码小区域；
                    -- 章节名变了才回退整条页尾区域（不整屏）。
                    footer:updateFooterText(false)
                    local new_text = footer.footer_text and tostring(footer.footer_text.text or "") or text
                    local region = Footer.partialRegionForTextChange(footer, prev_text, new_text)
                    local painted = Footer.repaintFooter(footer, region)
                    if not painted then
                        local fregion
                        guard(function()
                            fregion = (footer.footer_content and footer.footer_content.dimen)
                                or footer.dimen
                        end)
                        Repaint.setDirty(footer, "ui", fregion)
                    end
                    if region then
                        Plog.dlogd("footer_partial",
                            "region=%sx%s+%s+%s page=%s",
                            tostring(region.w), tostring(region.h),
                            tostring(region.x), tostring(region.y), tostring(new_text))
                    end
                    Plog.dlogd("footer_paint", "repaint=1 pageno=%s pages=%s partial=%s text=%s",
                        tostring(footer.pageno), tostring(footer.pages),
                        tostring(region and "1" or "0"), tostring(text))
                end
            end)
        else
            Plog.dlogd("footer_paint", "repaint=0 why=footer_gate")
        end
        -- 真机上表现为「章内向上翻页卡一下」。
        local cl = SHARED.session:get("comic_layout")
        if type(cl) == "table" and #cl > 0 then
            local ui = Context.current(self)
            local footer = ui and ui.view and ui.view.footer
            local hit = ComicLayout.at(cl, footer and footer.pageno or 1)
            if hit and hit.chapter == tonumber(SHARED.session:get("index")) and hit.in_page > 1 then
                return
            end
        end
        if self._page_chrome_task then
            Timer.cancel(Timer.key_for(self, "page_chrome"))
            self._page_chrome_task = nil
        end
        local task
        task = function()
            if self._page_chrome_task ~= task then return end
            self._page_chrome_task = nil
            guard(function() api.refreshReaderChrome(self) end)
        end
        self._page_chrome_task = task
        Timer.after(Timer.key_for(self, "page_chrome"), 0.3, task, Timer.book_scope())
    end
    -- 按当前页码重算「第 N / M 章」和章节名，刷新正文工具栏 + 底栏。 原来只有 onReaderReady（打开/跳章）时刷一次，正常翻页跨章后一直是旧章节名。
    api.refreshReaderChrome = function(self, retry)
        Perf.begin("page_chrome")
        local ui = Context.current(self)
        if not (ui and SHARED.session:get("book")) then return end
        local doc = ui.document
        if not (doc and doc.file and SHARED.session:get("txt_path") == doc.file) then return end
        local footer = ui.view and ui.view.footer
        local total = type(SHARED.session:get("chapters")) == "table" and #SHARED.session:get("chapters") or 0
        local pageno = (doc.getCurrentPage and doc:getCurrentPage())
            or (footer and footer.pageno)
        -- 顺手把页脚页码纠回文档真值，否则页脚文本还会按旧页码重算
        if footer and pageno and footer.pageno ~= pageno then footer.pageno = pageno end
        local idx = pageChapterIndex(ui, pageno, SHARED.session:get("chapters"),
            SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
        if idx then SHARED.session:set("index", idx)end
        -- reload」， 实测边界停顿 466ms；预热后只剩拼 HTML/reload。
        _maybePrefetchNextBatch(self)
        -- refreshHeader 一遍（新建 TextWidget）， KPW3 上就是「章内翻页要顿一下」。只有跨章或换文档时才真正重建。
        local chrome_changed = (SHARED.session:get("_chrome_idx") ~= idx) or (SHARED.session:get("_chrome_file") ~= doc.file)
        if chrome_changed then SHARED.services.reader_footer._syncDocSpanFromToc(self) end
        retry = tonumber(retry) or 0
        -- 标题」和算出来的章标题对一下，不一致就 0.4s 后重算（最多 3 次）： TOC 重建完自然收敛，比一直显示错章号强。 只在章号变化时做（页内翻页不必每次查 TOC）。
        if chrome_changed and idx and retry < 3 and chapterTitleAgrees then
            local agree = chapterTitleAgrees(ui, pageno, SHARED.session:get("chapters"), idx)
            if agree == false then
                if Autotest.enabled() then
                    Autotest.logf("chrome_retry idx=%s retry=%s pageno=%s",
                        tostring(idx), tostring(retry), tostring(footer and footer.pageno))
                end
                Timer.fire("reader_page", 0.4, function()
                    guard(function() api.refreshReaderChrome(self, retry + 1) end)
                end, Timer.book_scope())
            end
        end
        if Autotest.enabled() and idx then
            local first = tonumber(SHARED.session:get("doc_first"))
            local last = tonumber(SHARED.session:get("doc_last"))
            if first and last and (idx < first or idx > last) then
                Autotest.log("chapter_index_out_of_range idx=" .. tostring(idx)
                    .. " first=" .. tostring(first) .. " last=" .. tostring(last))
            end
        end
        if os.getenv("XREAD_DIAG") == "1" then
            local toc = ui and ui.toc and ui.toc.toc
            print(string.format("[XREAD_DIAG] refresh pageno=%s toc=%s first=%s last=%s pages=%s idx=%s total=%s",
                tostring(footer and footer.pageno), tostring(toc and #toc), tostring(SHARED.session:get("doc_first")),
                tostring(SHARED.session:get("doc_last")), tostring(footer and footer.pages), tostring(idx), tostring(total)))
        end
        local cur = math.max(1, math.min(tonumber(SHARED.session:get("index")) or 1, math.max(1, total)))
        local ch = (SHARED.session:get("chapters") and SHARED.session:get("chapters")[cur]) or {}
        local ch_title = ch.title or ch.name
        if not ch_title or ch_title == "" then
            ch_title = T(_("第 %1 章"), tostring(cur))
        end
        if chrome_changed then
SHARED.session:set("_chrome_idx", idx); SHARED.session:set("_chrome_file", doc.file)
            guard(function()
                ReaderToolbar.refreshHeader({
                    title = SHARED.session:get("book").name or _("未知书籍"),
                    chapter_label = tostring(ch_title),
                    location_label = posLabel(SHARED.session:get("chapters"), cur, total, SHARED.session:get("is_comic")),
                    progress_label = (total > 0 and tostring(math.floor(cur / total * 100 + 0.5)) or "0") .. "%",
                })
            end)
        end
        -- ReaderFooter:onUpdateFooter() -> updateFooterText(false)，readerfooter.lua 注释明确写了跳过翻页重绘：
        -- 「We skip repaints on page turns/pos update, as that is redundant and slow」。
        -- not forced and not footer_gate 恒为 false（_footerUpdate 返回 true 等价于不在 footer_gate 窗口内），
        -- 是死代码，实测从未执行。这里一并删掉，避免误导。 换文档窗口内的页尾门控仍由 _footerUpdate + SHARED.tasks.footer_gate 负责，
        -- 与正常翻页路径互不干扰。
        Perf.finish("page_chrome")
    end
    function _maybePrefetchNextBatch(self)
        if SHARED.session:get("is_comic") then return end
        local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
        if type(book) ~= "table" or type(chapters) ~= "table" then return end
        local last = tonumber(SHARED.session:get("doc_last"))
        local cur = tonumber(SHARED.session:get("index"))
        local total = #chapters
        if not last or not cur or total <= last then return end
        if cur < last - 1 then return end
        local target = last + 1
        if target > total then return end
        local key = tostring(book.bookUrl or book.name or "") .. "#next#" .. tostring(target)
        if SHARED.tasks:get("_next_batch_prefetch_key") == key then return end
        SHARED.tasks:set("prefetch", "_next_batch_prefetch_key", key)
        Plog.dlogd("prefetch_next_batch", "cur=%d doc_last=%d target=%d", cur, last, target)
        guard(function() SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, target, true) end)
    end
    -- 每次阅读器加载好文档记一个会话起点，退出时结算到阅读记录
    -- （_plateTapOpenMenu 在 reader_toolbar_ui.lua，跟工具栏放一起）
    function XRead:onReaderReady()
        SHARED.runtime:set("plugin", self)
        local doc = Context.current(self) and Context.current(self).document
        guard(function()
            local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
            local path = tostring(doc and doc.file)
            Plog.dlog("reader_ready", "kind=%s file=%s pages=%s chapter=%s/%s",
                tostring(SHARED.tasks:get("doc_switching") and "switch" or "open"),
                path:match("[^/\\]+$") or path,
                tostring(footer and footer.pages), tostring(SHARED.session:get("index")),
                tostring(SHARED.session:get("chapters") and #SHARED.session:get("chapters")))
        end)
        SHARED.tasks:set("open_flow", "doc_switching", nil)
        -- 0.6.289：跳章与首次开书的收尾撞车时（首页构建变快后，跳章会更早发出），
        -- 新文档就绪的这一刻 SHARED.session.chapters 可能还是空的，页脚就算不出章号，
        -- 会一直钉在上一章。这里兜一次：书还在、章表没了，就用目录缓存补回来。
        if SHARED.session:get("book") and type(SHARED.session:get("chapters")) ~= "table" then
            guard(function()
                local mc = self.meta_cache
                local chs
                if mc and mc.peekChapters then chs = mc:peekChapters(SHARED.session:get("book")) end
                if type(chs) ~= "table" and mc and mc.getChapters then
                    chs = mc:getChapters(SHARED.session:get("book"))
                end
                if type(chs) == "table" and #chs > 0 then
                    SHARED.session:set("chapters", chs)
                    Plog.dlogd("chapters_restored", "n=%d index=%s",
                        #chs, tostring(SHARED.session:get("index")))
                end
            end)
        end
        SHARED.services.toolbar_ui._flushPlateTapPending(self)  -- 0.6.273 #2：牌上点过中间 → 就绪后补弹工具栏
        if SHARED.session:get("local_reading") and doc and doc.file ~= SHARED.session:get("local_reading") then
            SHARED.session:set("local_reading", nil)
        end
        if SHARED.session:get("local_reading") then
            guard(function() SHARED.services.local_books._installLocalExitHome(self) end)
        end
        -- 换章锁由落点状态机收口后释放，onReaderReady 不再提前解锁（F6）。
        -- 跳章（switchDocument）会先关旧文档：onCloseDocument 把 SHARED.session.txt_path 清成 nil，
        -- 新文档就绪时若 SHARED.session.book 仍在（说明是从阅读X打开的书），必须把 txt_path 指回当前文件。
        -- 否则 onReaderTapZone 的 doc.file == SHARED.session.txt_path 判定失败，点正文中央呼不出工具栏。
        if doc and doc.file and not SHARED.session:get("txt_path") and SHARED.session:get("book") then
SHARED.session:set("txt_path", doc.file); SHARED.session:set("txt_size", fileSize(doc.file))
        end
        if doc and doc.file and SHARED.session:get("book") then
            SHARED.session:set("doc_path", doc.file)
        end
        -- show 出去的时候把插件记住的号数应用一次，保证整本书一致。 只认 xread_books 目录下的文档，用户用 KOReader 直接看本地书不受影响。
        guard(function()
            local f = doc and doc.file
            if f and (not SHARED.session:get("txt_path") or SHARED.session:get("txt_path") == f)
                and isOurDoc(f) then
                SHARED.services.font.applyFontSizePref(self)
                SHARED.services.font.applyFontFacePref(self)
            end
        end)
        -- nil（同文件重开、换话窗口里旧文档先关，都会走到）， 后续翻页与章节号逻辑就退回「按文本算」——表现为页码/话数错乱、页尾每翻一页重算。 现在按「当前文档是不是
        -- xread_books 下的 .cbz」直接复原，不再依赖历史时机。
        guard(function()
            local f = doc and doc.file
            if f and f:lower():sub(-4) == ".cbz" and isOurDoc(f) then
                local CL = require("xread.reader.comic_layout")
                SHARED.session:set("is_comic", true)
                local layout = CL.build(f)
                if layout then
                    SHARED.session:set("comic_layout", layout)
                    local first, last = CL.chapterRange(layout)
                    if first and last then
SHARED.session:set("doc_first", first); SHARED.session:set("doc_last", last)
                        SHARED.session:set("file_last", last)
                    end
                end
            end
        end)
        -- 原生只在这个文档内翻页： · 往后翻到文档最后一页：KOReader 原生会发 EndOfBook（readerrolling.lua:919/948）， 由
        -- XRead:onEndOfBook 续开下一批（落点=下一章第一页）。这条可靠，桥完全不插手。 · 往前翻到文档第一页：KOReader 什么都不发（源码只在 diff>0 发
        -- 判「到末尾」，但该方法返回的是 「每屏可见页数(1~2)」而非文档总页数（readerrolling.lua:923 拿它算一次翻几页）， 于是 cur>=pages 几乎恒真
        -- 自己的判定口径——「翻页前后位置是否真的变了」 （readerrolling.lua:915/919、924/948 记录 old_pos/old_page 再比较）。 ·
        -- 往后翻：一律交回原生，章内一页页翻；到文档尾由 EndOfBook 续章。 · 往前翻：先让原生翻，位置变了=章内正常翻页放行；位置没变=已到本文档最前，
        -- 才主动换全书上一章（落点=上一章最后一页）。 控制器按 document.info.has_pages 二选一（HTML 走 ui.rolling），每个新 ReaderUI
        -- 装一次。
        -- 0.6.283：换章桥/落点原来就在这段位置内联定义，改为同一位置安装模块，时机不变。
        require("xread.quick.landing").setup(env)
    -- 与关闭路径相同），但新文档就绪后 onReaderReady 以前 只恢复 txt_path、不恢复 open_path。后果：后台补章任务 bgStep 检测 `not
    -- SHARED.session.open_path` 会停摆 15 轮后被 stopBg("reader never opened") 杀掉——于是跳章后的文档永远只有
    -- 拼接那一刻缓存里已有的章节（真机表现为只有 6 页），读到页尾就误报「已到本书最后一章」， 向前/向后翻章也没有可翻的新内容。这里在新文档就绪后把 open_path/ui
    -- 指回当前文件， 让后台补章继续接上，翻到页尾能持续热加载后续章节。
        if doc and doc.file and SHARED.session:get("book") and SHARED.session:get("txt_path") == doc.file then
            SHARED.session:set("open_path", doc.file)
            Context.set_ui(Context.current(self), "reader_ready")
        end
        if doc and doc.file and SHARED.session:get("txt_path") == doc.file then
            SHARED.session:set("read_start", os.time())
            -- 跳章会先关旧文档（onCloseDocument 恢复了结束动作），新文档就绪后必须重新关掉；
            -- 否则读到本批末尾仍会执行 KOReader 原生结束动作，闪回书架/文件管理器。
            disableEndPopup()
        end
        -- 底部状态栏：左对齐章节名 / 右对齐页码，去掉进度条
        SHARED.services.reader_footer._applyReaderFooter(self)
        guard(function() Footer.refreshChapterSoon(self) end)
        SHARED.services.reader_footer._startFooterGuard(self)
        -- 0.6.223：漫画页脚补画由 downloadComicAndOpen 的 openIt 触发（见
        -- _scheduleComicFooterPaint）。这里不再重复调度，避免同一文档两套定时器。 正文排版的用户偏好（段落缩进 / 字体粗细 /
        -- 本书夜晚）在每次文档就绪后重新套一遍： crengine 换文档会丢掉 setStyleSheet 追加的覆盖规则
        guard(function() Night.applyBookNightCss(self) end)
        guard(function() SHARED.services.book_settings.applyFontBold(self) end)
        -- 后台扫描正文 "== 章节标题 ==" 注入 TOC，章节名随翻页自动更新
        SHARED.services.reader_footer._injectTocFromText(self)
        -- 跳章/换文档（switchDocument）会重建阅读器触摸分区，插件注册的 xread_tap_* 丢失：
        -- 必须在文档就绪后重新注册，否则跳章后点正文中央无法呼出工具栏、回不了书架。 onReaderReady 在文档加载完成后触发，是补注册的正确时机。
        SHARED.services.page_mode.setupCenterTap(self)
        -- 监听翻页：正常读到下一章时同步菜单里的章节名 / 底栏章节名
        _ensureReaderPageWatcher(self)
        -- switchDocument 会重建 ReaderUI + paging，所以每个新实例都要装一次。
        SHARED.services.comic_landing._installChapterTurnBridge(self)
        -- 换书/切书源/跳章后，工具栏若还开着，标题仍是上一本书的名字（正文已变）。 用当前 SHARED.session.book 原地刷新标题/章节名，不必关掉重建。
        if SHARED.session:get("book") and SHARED.session:get("chapters") then
            local total = #SHARED.session:get("chapters")
            local idx = SHARED.session:get("index") or 1
            local ch = SHARED.session:get("chapters")[idx] or {}
            local ch_title = ch.title or ch.name
            if not ch_title or ch_title == "" then
                ch_title = T(_("第 %1 章"), tostring(idx))
            end
            guard(function()
                ReaderToolbar.refreshHeader({
                    title = SHARED.session:get("book").name or _("未知书籍"),
                    chapter_label = tostring(ch_title),
                    location_label = posLabel(SHARED.session:get("chapters"), idx, total, SHARED.session:get("is_comic")),
                    progress_label = (total > 0 and tostring(math.floor(idx / total * 100 + 0.5)) or "0") .. "%",
                })
            end)
        end
        -- 目录跳章：目录一直盖在正文上，等新文档就绪才收起来。 这样「关目录 → switchDocument 关旧文档」的中间空档不会露出底层书架。
        local overlay = self._switch_overlay
        if overlay then
            self._switch_overlay = nil
            guard(function() Repaint.close(overlay) end)
        end
        -- 自动关闭，于是「目录/缓存/下载…那一行面板 + 目录列表」 一起叠在正文上（真机截图复现）。这里随目录浮层一并收掉，并补一次整屏刷
        -- 清掉局部刷新范围外的旧像素，避免还要再点一下才消失。
        local panel_closed = false
        if SHARED.runtime:get("panel") then
            local panel = SHARED.runtime:get("panel")
            SHARED.runtime:set("panel", nil)
            guard(function() Repaint.close(panel) end)
            panel_closed = true
        end
        -- ReaderFooter 原生绘制；这里只做章节名/进度的常规校正， 短延迟 0.15s 仅用于等文档就绪，不再人为拖到正文 settle 之后。
        Timer.fire("reader_page", 0.15, function()
            guard(function() api.refreshReaderChrome(self) end)
        end, Timer.book_scope())
    end
end
return M
