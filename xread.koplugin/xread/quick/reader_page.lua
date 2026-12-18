-- xread/quick/reader_page.lua —— 页事件监听、chrome 刷新、相邻章预取与 onReaderReady。
-- 0.6.283：自 feature_quick_actions 搬迁，onReaderReady 保持原语句顺序。

local Autotest = require("xread.core.autotest")
local CatalogView = require("xread.book.catalog_view")
local ComicLayout = require("xread.reader.comic_layout")
local Context = require("xread.core.context")
local Footer = require("xread.reader.reader_footer")
local Night = require("xread.reader.reader_night")
local Perf = require("xread.core.perf")
local Plog = require("xread.core.plog")
local ReaderToolbar = require("xread.xreadui.reader_toolbar")
local Repaint = require("xread.xreadui.repaint")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local Common = require("xread.quick.common")
local guard = Common.guard
local prefetchPageNo = Common.prefetchPageNo
local Turn = require("xread.quick.turn")
local Timer = require("xread.core.timer")
local Paths = require("xread.core.paths")

-- 0.7.62：运行产物迁到 <data>/xread/books/ 后，正文文件路径随之改变。
-- 同时认旧路径，兼容迁移前已打开、会话中途还没重开的文档。
local function isOurDoc(f)
    if not f then return false end
    return f:find(Paths.bookDir() .. "/", 1, true) ~= nil
        or f:find("/xread_books/", 1, true) ~= nil
end

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local pageChapterIndex = env.pageChapterIndex
    local chapterTitleAgrees = env.chapterTitleAgrees
    local fileSize = env.fileSize
    local disableEndPopup = env.disableEndPopup
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end

    function XRead:_ensureReaderPageWatcher()
        local ui = Context.current(self)
        if not ui or self._page_watcher_ui == ui then return end
        self._page_watcher_ui = ui
        local ok_w, Widget = guard(require, "ui/widget/widget")
        if not ok_w then return end
        local owner = self
        local Watcher = Widget:extend{
            onPageUpdate = function() owner:_onReaderPageChanged() end,
            onPosUpdate = function() owner:_onReaderPageChanged() end,
        }
        local watcher = Watcher:new{}
        -- always_active=true：即使当前不在前台也收事件
        guard(function() ui:registerModule("xreadPageWatcher", watcher, true) end)
    end
    -- 同一帧里可能连发多个 PageUpdate（跨章时还有 PosUpdate），0.3s 防抖合并成一次刷新
    function XRead:_onReaderPageChanged()
        if os.getenv("XREAD_DIAG") == "1" then
            local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
            print(string.format("[XREAD_DIAG] page_changed pageno=%s pages=%s idx=%s first=%s last=%s",
                tostring(footer and footer.pageno), tostring(footer and footer.pages),
                tostring(SHARED.index), tostring(SHARED.doc_first), tostring(SHARED.doc_last)))
        end
        -- 0.6.214（rev2）：按阅读进度触发相邻章预取。必须在下面的 0.3s chrome 防抖之前判断， 否则连续快速翻页时最后几页可能被合并掉，错过「过半」这个点。
        if type(self._maybePrefetchAdjacentByPage) == "function" then
            guard(function()
                local ui = Context.current(self)
                if not (ui and ui.document and SHARED.txt_path == ui.document.file) then ui = SHARED.ui end
                local docp = prefetchPageNo(ui, SHARED)
                local idxp = docp and pageChapterIndex(ui, docp, SHARED.chapters,
                    SHARED.doc_first, SHARED.doc_last)
                if idxp then self:_maybePrefetchAdjacentByPage(ui, docp, idxp) end
            end)
        end
        -- 0.6.176：翻页诊断（调试级别，进 xread_debug.log）。 docp 与 footp 差一，说明原生页码还没跟上；gate=1 说明换文档门控还开着，
        -- 此时页脚不单独重绘（这行能解释「文本对了但像素没变」）。
        guard(function()
            local ui = Context.current(self)
            if not (ui and ui.document and SHARED.txt_path == ui.document.file) then ui = SHARED.ui end
            local doc = ui and ui.document
            local footer = ui and ui.view and ui.view.footer
            local docp = doc and doc.getCurrentPage and doc:getCurrentPage()
            -- 别用 SHARED.index：它由 PosUpdate 写入，常比 doc 页码慢一拍， 会让日志看起来「正文 488、日志 487」。这里按 docp 现算。
            local idxp = docp and pageChapterIndex(ui, docp, SHARED.chapters,
                SHARED.doc_first, SHARED.doc_last)
            Plog.dlogd("page_turn", "docp=%s footp=%s pages=%s idx=%s first=%s last=%s gate=%s",
                tostring(docp),
                tostring(footer and footer.pageno), tostring(footer and footer.pages),
                tostring(idxp), tostring(SHARED.doc_first), tostring(SHARED.doc_last),
                tostring(SHARED.footer_gate and 1 or 0))
        end)
        -- 0.6.176：翻页后页脚像素必须跟着走。 KOReader 原生刻意跳过翻页时的页脚重绘，指望「整刷区域包含页脚」； 实测窗口下整刷区域只有 1072x1309，页脚在更下方
        -- → 页脚文本更新了但像素 一直停在跳章那一章（用户截图：正文 488、页尾 486）。这里只在页脚文本 真的变了时补一次「页脚区域 ui 刷」，不会每页双刷。
        if not SHARED.footer_gate then
            guard(function()
                local ui = Context.current(self)
                if not (ui and ui.document and SHARED.txt_path == ui.document.file) then
                    ui = SHARED.ui
                end
                local footer = ui and ui.view and ui.view.footer
                if not (footer and footer.genFooterText and footer.updateFooterText) then return end
                local doc = ui.document
                local pageno = doc and doc.getCurrentPage and doc:getCurrentPage()
                if pageno and footer.pageno ~= pageno then footer.pageno = pageno end
                local text = footer:genFooterText()
                if type(text) == "string" and text ~= SHARED._footer_painted_text then
                    SHARED._footer_painted_text = text
                    footer:updateFooterText(true)
                    UIManager:setDirty(footer, "ui")
                    Plog.dlogd("footer_paint", "repaint=1 pageno=%s pages=%s text=%s",
                        tostring(footer.pageno), tostring(footer.pages), tostring(text))
                end
            end)
        else
            Plog.dlogd("footer_paint", "repaint=0 why=footer_gate")
        end
        -- 0.6.138：漫画话内翻页不做工具栏重建。 章节名/百分比都按「第几话」算，话内翻页两者都不变（页码由原生页尾自己画）， 每页都刷一次工具栏文本是纯开销 ——
        -- 真机上表现为「章内向上翻页卡一下」。
        local cl = SHARED.comic_layout
        if type(cl) == "table" and #cl > 0 then
            local ui = Context.current(self)
            local footer = ui and ui.view and ui.view.footer
            local hit = ComicLayout.at(cl, footer and footer.pageno or 1)
            if hit and hit.chapter == tonumber(SHARED.index) and hit.in_page > 1 then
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
            guard(function() self:_refreshReaderChromeFromPage() end)
        end
        self._page_chrome_task = task
        Timer.after(Timer.key_for(self, "page_chrome"), 0.3, task)
    end
    -- 按当前页码重算「第 N / M 章」和章节名，刷新正文工具栏 + 底栏。 原来只有 onReaderReady（打开/跳章）时刷一次，正常翻页跨章后一直是旧章节名。
    function XRead:_refreshReaderChromeFromPage(retry)
        Perf.begin("page_chrome")
        local ui = Context.current(self)
        if not (ui and SHARED.book) then return end
        local doc = ui.document
        if not (doc and doc.file and SHARED.txt_path == doc.file) then return end
        local footer = ui.view and ui.view.footer
        local total = type(SHARED.chapters) == "table" and #SHARED.chapters or 0
        -- 0.6.176：页码以文档为准。footer.pageno 在部分翻页路径（GotoPage/局部刷新）上 会滞后一页甚至停在旧文档，按它算章节就会整段钉在落点章。
        local pageno = (doc.getCurrentPage and doc:getCurrentPage())
            or (footer and footer.pageno)
        -- 顺手把页脚页码纠回文档真值，否则页脚文本还会按旧页码重算
        if footer and pageno and footer.pageno ~= pageno then footer.pageno = pageno end
        local idx = pageChapterIndex(ui, pageno, SHARED.chapters,
            SHARED.doc_first, SHARED.doc_last)
        if idx then SHARED.index = idx end
        -- 0.6.165（Batch2）：读到本批最后两章时，提前把下一批第一章抓进缓存。 原来必须等 EndOfBook 才 fork，跨批那一刻同时做「抓正文 + 拼 HTML +
        -- reload」， 实测边界停顿 466ms；预热后只剩拼 HTML/reload。
        self:_maybePrefetchNextBatch()
        -- 0.6.161（D30）：同一章内翻页不重建工具栏。 工具栏三行（书名 / 章名 / 「第 N / M 章」+ 百分比）全都按「章」计算， 章内翻页三者都不变；以前每页都
        -- refreshHeader 一遍（新建 TextWidget）， KPW3 上就是「章内翻页要顿一下」。只有跨章或换文档时才真正重建。
        local chrome_changed = (SHARED._chrome_idx ~= idx) or (SHARED._chrome_file ~= doc.file)
        if chrome_changed then self:_syncDocSpanFromToc() end
        retry = tonumber(retry) or 0
        -- 0.6.137 自校验：换章瞬间原生 TOC 可能还挂着上一份文档，按页码算出来的 章节就会差一两章（真机：正文实际 264，工具栏/目录 263）。这里拿「当前页的 TOC
        -- 标题」和算出来的章标题对一下，不一致就 0.4s 后重算（最多 3 次）： TOC 重建完自然收敛，比一直显示错章号强。 只在章号变化时做（页内翻页不必每次查 TOC）。
        if chrome_changed and idx and retry < 3 and chapterTitleAgrees then
            local agree = chapterTitleAgrees(ui, pageno, SHARED.chapters, idx)
            if agree == false then
                if Autotest.enabled() then
                    Autotest.logf("chrome_retry idx=%s retry=%s pageno=%s",
                        tostring(idx), tostring(retry), tostring(footer and footer.pageno))
                end
                Timer.fire("reader_page", 0.4, function()
                    guard(function() self:_refreshReaderChromeFromPage(retry + 1) end)
                end)
            end
        end
        if Autotest.enabled() and idx then
            local first = tonumber(SHARED.doc_first)
            local last = tonumber(SHARED.doc_last)
            if first and last and (idx < first or idx > last) then
                Autotest.log("chapter_index_out_of_range idx=" .. tostring(idx)
                    .. " first=" .. tostring(first) .. " last=" .. tostring(last))
            end
        end
        if os.getenv("XREAD_DIAG") == "1" then
            local toc = ui and ui.toc and ui.toc.toc
            print(string.format("[XREAD_DIAG] refresh pageno=%s toc=%s first=%s last=%s pages=%s idx=%s total=%s",
                tostring(footer and footer.pageno), tostring(toc and #toc), tostring(SHARED.doc_first),
                tostring(SHARED.doc_last), tostring(footer and footer.pages), tostring(idx), tostring(total)))
        end
        local cur = math.max(1, math.min(tonumber(SHARED.index) or 1, math.max(1, total)))
        local ch = (SHARED.chapters and SHARED.chapters[cur]) or {}
        local ch_title = ch.title or ch.name
        if not ch_title or ch_title == "" then
            ch_title = T(_("第 %1 章"), tostring(cur))
        end
        if chrome_changed then
            SHARED._chrome_idx, SHARED._chrome_file = idx, doc.file
            guard(function()
                ReaderToolbar.refreshHeader({
                    title = SHARED.book.name or _("未知书籍"),
                    chapter_label = tostring(ch_title),
                    location_label = CatalogView.posLabel(SHARED.chapters, cur, total, SHARED.is_comic),
                    progress_label = (total > 0 and tostring(math.floor(cur / total * 100 + 0.5)) or "0") .. "%",
                })
            end)
        end
        -- 0.6.132：翻页时插件不再单独刷页尾，交给 KOReader 原生。 原生 onPageUpdate / onPosUpdate 都会调
        -- ReaderFooter:onUpdateFooter() -> updateFooterText(false)，readerfooter.lua 注释明确写了跳过翻页重绘：
        -- 「We skip repaints on page turns/pos update, as that is redundant and slow」。
        -- 文本已更新，由本次翻页的整屏刷新一起带出（章节名来自插件注入的 TOC， 同样由原生生成器渲染）。0.6.128 在这里 updateFooterText(true) 会额外排
        -- 一次「页尾区域 ui 刷」，因 0.3s 防抖落在翻页刷之后，实测每翻一页 2 次物理刷新，第 2 次（1072x28）纯冗余。 0.6.131 想改成「整屏 ui 刷」，但条件
        -- not forced and not footer_gate 恒为 false（_footerUpdate 返回 true 等价于不在 footer_gate 窗口内），
        -- 是死代码，实测从未执行。这里一并删掉，避免误导。 换文档窗口内的页尾门控仍由 _footerUpdate + SHARED.footer_gate 负责，
        -- 与正常翻页路径互不干扰。
        Perf.finish("page_chrome")
    end

    -- - 0.6.165（Batch2）：进入本批倒数第二章时，提前抓下一批第一章。 - 同一本书同一目标只抓一次；失败静默，EndOfBook 仍会走原有预取/占位兜底。
    function XRead:_maybePrefetchNextBatch()
        if SHARED.is_comic then return end
        local book, chapters = SHARED.book, SHARED.chapters
        if type(book) ~= "table" or type(chapters) ~= "table" then return end
        local last = tonumber(SHARED.doc_last)
        local cur = tonumber(SHARED.index)
        local total = #chapters
        if not last or not cur or total <= last then return end
        if cur < last - 1 then return end
        local target = last + 1
        if target > total then return end
        local key = tostring(book.bookUrl or book.name or "") .. "#next#" .. tostring(target)
        if SHARED._next_batch_prefetch_key == key then return end
        SHARED._next_batch_prefetch_key = key
        Plog.dlogd("prefetch_next_batch", "cur=%d doc_last=%d target=%d", cur, last, target)
        guard(function() self:_prefetchCurrentContent(book, chapters, target, true) end)
    end
    -- 每次阅读器加载好文档记一个会话起点，退出时结算到阅读记录
    -- （_plateTapOpenMenu 在 reader_toolbar_ui.lua，跟工具栏放一起）
    function XRead:onReaderReady()
        -- 0.6.177：当前实例登记给模块级闭包（页脚生成器写日志用）
        SHARED.plugin = self
        local doc = Context.current(self) and Context.current(self).document
        -- 0.6.138 全流程日志：文档就绪（开书 / 跳章 / 换书源 / 续章共用这一条）。 放在最前面：后面会清 doc_switching，晚了就分不清是跳章还是开书。
        guard(function()
            local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
            local path = tostring(doc and doc.file)
            Plog.dlog("reader_ready", "kind=%s file=%s pages=%s chapter=%s/%s",
                tostring(SHARED.doc_switching and "switch" or "open"),
                path:match("[^/\\]+$") or path,
                tostring(footer and footer.pages), tostring(SHARED.index),
                tostring(SHARED.chapters and #SHARED.chapters))
        end)
        -- 0.6.116：新文档就绪 = 换文档完成，清除 switching 标志
        SHARED.doc_switching = nil
        -- 0.6.289：跳章与首次开书的收尾撞车时（首页构建变快后，跳章会更早发出），
        -- 新文档就绪的这一刻 SHARED.chapters 可能还是空的，页脚就算不出章号，
        -- 会一直钉在上一章。这里兜一次：书还在、章表没了，就用目录缓存补回来。
        if SHARED.book and type(SHARED.chapters) ~= "table" then
            guard(function()
                local mc = self.meta_cache
                local chs
                if mc and mc.peekChapters then chs = mc:peekChapters(SHARED.book) end
                if type(chs) ~= "table" and mc and mc.getChapters then
                    chs = mc:getChapters(SHARED.book)
                end
                if type(chs) == "table" and #chs > 0 then
                    SHARED.chapters = chs
                    Plog.dlogd("chapters_restored", "n=%d index=%s",
                        #chs, tostring(SHARED.index))
                end
            end)
        end
        self:_flushPlateTapPending()  -- 0.6.273 #2：牌上点过中间 → 就绪后补弹工具栏
        -- 0.6.155：本地书架打开的书，退出时直接回「我的首页」。 换成了别的文档（例如又开了本阅读X的书）就撤掉标记，避免误改退出路径。
        if SHARED.local_reading and doc and doc.file ~= SHARED.local_reading then
            SHARED.local_reading = nil
        end
        if SHARED.local_reading then
            guard(function() self:_installLocalExitHome() end)
        end
        -- 0.6.132：换章闭环解锁点（替代原来 1.5s 的猜时定时器）
        _endChapterTurn()
        -- 跳章（switchDocument）会先关旧文档：onCloseDocument 把 SHARED.txt_path 清成 nil，
        -- 新文档就绪时若 SHARED.book 仍在（说明是从阅读X打开的书），必须把 txt_path 指回当前文件。
        -- 否则 onReaderTapZone 的 doc.file == SHARED.txt_path 判定失败，点正文中央呼不出工具栏。
        if doc and doc.file and not SHARED.txt_path and SHARED.book then
            SHARED.txt_path, SHARED.txt_size = doc.file, fileSize(doc.file)
        end
        -- 0.6.176：文档真正就绪时以它为准记路径，页脚据此校验 chapter 记账是否对得上
        if doc and doc.file and SHARED.book then
            SHARED.doc_path = doc.file
        end
        -- 0.6.139：字号对齐。每章是独立 html，cre 字号按文档存在各自 sidecar 里， 改了号数再往前翻回老章节会"变回旧字号"（真机反馈）。这里在新文档就绪、 还没
        -- show 出去的时候把插件记住的号数应用一次，保证整本书一致。 只认 xread_books 目录下的文档，用户用 KOReader 直接看本地书不受影响。
        guard(function()
            local f = doc and doc.file
            if f and (not SHARED.txt_path or SHARED.txt_path == f)
                and isOurDoc(f) then
                self:applyFontSizePref()
            end
        end)
        -- 0.6.139：漫画状态自愈。 is_comic / comic_layout 原来是「打开漫画时设一次」的运行期变量：只要有一次 onCloseDocument 把它清成
        -- nil（同文件重开、换话窗口里旧文档先关，都会走到）， 后续翻页与章节号逻辑就退回「按文本算」——表现为页码/话数错乱、页尾每翻一页重算。 现在按「当前文档是不是
        -- xread_books 下的 .cbz」直接复原，不再依赖历史时机。
        guard(function()
            local f = doc and doc.file
            if f and f:lower():sub(-4) == ".cbz" and isOurDoc(f) then
                local CL = require("xread.reader.comic_layout")
                SHARED.is_comic = true
                local layout = CL.build(f)
                if layout then
                    SHARED.comic_layout = layout
                    local first, last = CL.chapterRange(layout)
                    if first and last then
                        SHARED.doc_first, SHARED.doc_last = first, last
                        SHARED.file_last = last
                    end
                end
            end
        end)
        -- 0.6.105 起接管翻页边界；0.6.114 重写为「事后检测」，修掉章内翻页被吞的问题。 xread 把书按章拼成一个 HTML 文档，KOReader
        -- 原生只在这个文档内翻页： · 往后翻到文档最后一页：KOReader 原生会发 EndOfBook（readerrolling.lua:919/948）， 由
        -- XRead:onEndOfBook 续开下一批（落点=下一章第一页）。这条可靠，桥完全不插手。 · 往前翻到文档第一页：KOReader 什么都不发（源码只在 diff>0 发
        -- EndOfBook）， 插件无从感知 —— 这才是唯一需要桥补的场景。 0.6.113 的根因：用 getVisiblePageNumberCount()
        -- 判「到末尾」，但该方法返回的是 「每屏可见页数(1~2)」而非文档总页数（readerrolling.lua:923 拿它算一次翻几页）， 于是 cur>=pages 几乎恒真
        -- —— 每次往后翻都被当成边界换章，整批 5 章一次跳过， 章内翻页彻底失效；往前 cur<=1 也恒真，变成一次翻一章。 0.6.114 正解：完全照 KOReader
        -- 自己的判定口径——「翻页前后位置是否真的变了」 （readerrolling.lua:915/919、924/948 记录 old_pos/old_page 再比较）。 ·
        -- 往后翻：一律交回原生，章内一页页翻；到文档尾由 EndOfBook 续章。 · 往前翻：先让原生翻，位置变了=章内正常翻页放行；位置没变=已到本文档最前，
        -- 才主动换全书上一章（落点=上一章最后一页）。 控制器按 document.info.has_pages 二选一（HTML 走 ui.rolling），每个新 ReaderUI
        -- 装一次。
        -- 0.6.283：换章桥/落点原来就在这段位置内联定义，改为同一位置安装模块，时机不变。
        require("xread.quick.landing").setup(env)
    -- 0.6.104 关键修复：跳章（switchDocument）时 onCloseDocument 会把 SHARED.open_path 清成 nil（旧文档的 open_path
    -- 与关闭路径相同），但新文档就绪后 onReaderReady 以前 只恢复 txt_path、不恢复 open_path。后果：后台补章任务 bgStep 检测 `not
    -- SHARED.open_path` 会停摆 15 轮后被 stopBg("reader never opened") 杀掉——于是跳章后的文档永远只有
    -- 拼接那一刻缓存里已有的章节（真机表现为只有 6 页），读到页尾就误报「已到本书最后一章」， 向前/向后翻章也没有可翻的新内容。这里在新文档就绪后把 open_path/ui
    -- 指回当前文件， 让后台补章继续接上，翻到页尾能持续热加载后续章节。
        if doc and doc.file and SHARED.book and SHARED.txt_path == doc.file then
            SHARED.open_path = doc.file
            Context.set_ui(Context.current(self), "reader_ready")
        end
        if doc and doc.file and SHARED.txt_path == doc.file then
            SHARED.read_start = os.time()
            -- 跳章会先关旧文档（onCloseDocument 恢复了结束动作），新文档就绪后必须重新关掉；
            -- 否则读到本批末尾仍会执行 KOReader 原生结束动作，闪回书架/文件管理器。
            disableEndPopup()
        end
        -- 底部状态栏：左对齐章节名 / 右对齐页码，去掉进度条
        self:_applyReaderFooter()
        -- 0.6.171：新文档就绪后强制重算一次页脚文本（换文档时页脚不会自动重绘， 会保留上一本书/上一章的章节名，翻一页才恢复）
        guard(function() Footer.refreshChapterSoon(self) end)
        -- 0.6.155：页尾页码守护。点几下屏幕后页码消失（底栏被切到 off 模式）时， 看门狗会在 1.5s 内按设置把「章节名 + 页码」挂回来。
        self:_startFooterGuard()
        -- 0.6.223：漫画页脚补画由 downloadComicAndOpen 的 openIt 触发（见
        -- _scheduleComicFooterPaint）。这里不再重复调度，避免同一文档两套定时器。 正文排版的用户偏好（段落缩进 / 字体粗细 /
        -- 本书夜晚）在每次文档就绪后重新套一遍： crengine 换文档会丢掉 setStyleSheet 追加的覆盖规则
        guard(function() Night.applyBookNightCss(self) end)
        guard(function() self:applyFontBold() end)
        -- 后台扫描正文 "== 章节标题 ==" 注入 TOC，章节名随翻页自动更新
        self:_injectTocFromText()
        -- 跳章/换文档（switchDocument）会重建阅读器触摸分区，插件注册的 xread_tap_* 丢失：
        -- 必须在文档就绪后重新注册，否则跳章后点正文中央无法呼出工具栏、回不了书架。 onReaderReady 在文档加载完成后触发，是补注册的正确时机。
        self:setupCenterTap()
        -- 监听翻页：正常读到下一章时同步菜单里的章节名 / 底栏章节名
        self:_ensureReaderPageWatcher()
        -- 0.6.105：接管翻页边界，让正文能翻到上一章 / 下一章（见方法定义处说明）。
        -- switchDocument 会重建 ReaderUI + paging，所以每个新实例都要装一次。
        self:_installChapterTurnBridge()
        -- 换书/切书源/跳章后，工具栏若还开着，标题仍是上一本书的名字（正文已变）。 用当前 SHARED.book 原地刷新标题/章节名，不必关掉重建。
        if SHARED.book and SHARED.chapters then
            local total = #SHARED.chapters
            local idx = SHARED.index or 1
            local ch = SHARED.chapters[idx] or {}
            local ch_title = ch.title or ch.name
            if not ch_title or ch_title == "" then
                ch_title = T(_("第 %1 章"), tostring(idx))
            end
            guard(function()
                ReaderToolbar.refreshHeader({
                    title = SHARED.book.name or _("未知书籍"),
                    chapter_label = tostring(ch_title),
                    location_label = CatalogView.posLabel(SHARED.chapters, idx, total, SHARED.is_comic),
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
        -- 0.6.119 新残留修复：换章/开书时，若工具栏快捷面板还开着（如从目录项 直接点了章、或面板与目录浮层同时挂在窗口栈里），新文档就绪后它不会随 switchDocument
        -- 自动关闭，于是「目录/缓存/下载…那一行面板 + 目录列表」 一起叠在正文上（真机截图复现）。这里随目录浮层一并收掉，并补一次整屏刷
        -- 清掉局部刷新范围外的旧像素，避免还要再点一下才消失。
        local panel_closed = false
        if SHARED.panel then
            local panel = SHARED.panel
            SHARED.panel = nil
            guard(function() Repaint.close(panel) end)
            panel_closed = true
        end
        -- 0.6.132：两个覆盖层的 close 已各自排出整屏 full（同 tick 由 KOReader 合并成一次），不再需要 0.12s 后的 after() 补刷。
        -- 0.6.128：移除 0.6.123 的 1.35s 长延迟，恢复即时刷新。 此前用「掐空门控 + 多重延迟」控制页码/正文先后，反复出现时序错位。 现在页尾回归
        -- ReaderFooter 原生绘制；这里只做章节名/进度的常规校正， 短延迟 0.15s 仅用于等文档就绪，不再人为拖到正文 settle 之后。
        Timer.fire("reader_page", 0.15, function()
            guard(function() self:_refreshReaderChromeFromPage() end)
        end)
    end
end

return M
