-- xread/session/prefetch.lua
-- 0.6.287（287-E）：预取族（从 main 搬出）。
-- 搬移原则与 285/286 一致：函数体一字不改；main 的文件级局部改为本模块自己的
-- require 与模块级前向声明；装配走 plugin_host 的 FEATURE_SPECS，只吃 XRead 一个 token。

local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.prefetch")
local guard = Safe.safe
local Autotest, Plog, Poll, Trapper, logger, _ = D.Autotest, D.Plog, D.Poll, D.Trapper, D.logger, D._
local ffiutil, XUtil, Paths, MetaCache, ComicLayout, ProgressToast = D.ffiutil, D.XUtil, D.Paths, D.MetaCache, D.ComicLayout, D.ProgressToast
local SHARED, xreadTocEntries, looksLikeComic, writeComicMark, isComic, readable_error_parts = D.SHARED, D.xreadTocEntries, D.looksLikeComic, D.writeComicMark, D.isComic, D.readable_error_parts
local reapSubProcessAsync = D.reapSubProcessAsync
local wallClock = D.wallClock


local M = { start = nil }

function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()

function XRead:_prefetchRecentChapters(books, visible)
    if os.getenv("XREAD_NO_PREFETCH") == "1" then return end
    -- 新一代预取：上一轮排队中但还没发的请求全部作废（页面已换）
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    -- 0.6.278：选取规则收口到 MetaCache:pickRecent（这里额外要求「有进度」，只预取正在读的那本）
    local target = self.meta_cache:pickRecent(books, nil, { only_started = true })
    local ttl = tonumber(self:getSetting("catalog_ttl", "1800")) or 1800
    -- 只问「新不新」，不把章节数组解出来：这一步在首页每次进入都会跑，
    -- 全量解码 4 本书 ≈ 90ms + 8MB 临时堆，而它的结论只是一个布尔值。
    if target and not self.meta_cache:hasFreshChapters(target, ttl) then
        self:_bgFetchChapters(target, 0.5)
    end
    -- 其余可见书籍错峰预取目录（限制数量，避免一次进页面拉太多）
    local n = 0
    for _, b in ipairs(visible or {}) do
        -- 最多补 3 本、间隔 2.5s：每次预取都是一个 fork，500MB 设备上
        -- 排 6 本会在进书架那几秒里连续 fork + 并发 HTTP，反而拖慢点书。
        if b ~= target and n < 3 then
            n = n + 1
            if not self.meta_cache:hasFreshChapters(b, ttl) then
                self:_bgFetchChapters(b, 1.5 + n * 2.5)
            end
        end
    end
end

function XRead:_precachePrevChapter(book, chapters, index)
    -- 0.6.116：往前跳过 isVolume 卷标题（无正文），预热真正可读的上一章
    local prev = XUtil.resolveReadableIndex(chapters, index - 1, -1)
    if not prev or prev < 1 or type(chapters) ~= "table" or not chapters[prev] then return end
    local cache = self.chapter_cache
    if not cache then return end
    local ch = chapters[prev]
    local ok_has, cached = Err.safe("cache", "precache_prev.has", nil, function()
        return cache:has(book, prev, ch and (ch.url or ch.chapterUrl))
    end)
    if ok_has and cached then
        Plog.dlogd("precache_prev", "skip index=%d reason=cached", prev)
        return
    end
    -- 0.7.19（缓存融合补齐）：与漫画 comic_open「开话即把 start_index-1 并入预取
    -- 队列」对齐——只判「已缓存」，其余不再让路。旧实现走「同步网络任务调度器」
    -- 的 2.5s 排期，那是为同步网络任务写的：_uiHasOverlay() 在阅读器里恒为真（顶层是
    -- ReaderUI，不是首页/书架），于是每 1.5s 让路直到 60s 上限才执行；真机诊断包
    -- 实测 14:02:37 schedule target=17 → 14:03:40 skip reason=left_book（63s），
    -- 用户早已切书，上一章永远补不上（目录里在读章的上一章一直白底）。
    -- 预取本身是 _prefetchCurrentContent 的子进程，不占 UI 线程，没有让路理由。
    Plog.dlog("precache_prev", "enqueue index=%d target=%d", index, prev)
    local tries = 0
    Poll.every(0.5, function()
        tries = tries + 1
        -- 只保留书/章一致性：真切走了由新开章自己的预热补它的上一章
        if SHARED.book ~= book then
            Plog.dlogd("precache_prev", "skip index=%d reason=left_book", prev)
            return false
        end
        if tonumber(SHARED.index) ~= tonumber(index) then
            Plog.dlogd("precache_prev", "skip index=%d reason=left_chapter cur=%s",
                prev, tostring(SHARED.index))
            return false
        end
        local ok_late, cached_late = Err.safe("cache", "precache_prev.has_late", nil, function()
            return cache:has(book, prev, ch and (ch.url or ch.chapterUrl))
        end)
        if ok_late and cached_late then
            Plog.dlogd("precache_prev", "skip index=%d reason=cached_late", prev)
            return false
        end
        -- 换文档是瞬时状态：旧实现直接放弃，现在只短等（最多 6 拍 / 3s），
        -- 到点无条件入队；与漫画「切话重排队列、不丢前一话」同理。
        if SHARED.doc_switching and tries <= 6 then
            Plog.dlogd("precache_prev", "wait index=%d reason=doc_switching try=%d", prev, tries)
            return true
        end
        Plog.dlog("precache_prev", "delegate index=%d target=%d", index, prev)
        self:_prefetchAdjacentChapter(book, chapters, index, prev, "open_prev")
        return false
    end, 0.2)
end

function XRead:_prefetchAdjacentChapter(book, chapters, index, target, reason)
    if not book or type(chapters) ~= "table" then return false end
    if target < 1 or target > #chapters then return false end
    local ch = chapters[target]
    if not ch then return false end
    if self.chapter_cache:has(book, target, ch.url or ch.chapterUrl) then return false end
    Plog.dlogd("prefetch_adj", "begin index=%d target=%d reason=%s",
        tonumber(index) or 0, target, tostring(reason or "page"))
    if Autotest.enabled() then
        Autotest.logf("prefetch_adjacent target=%d reason=%s", target, tostring(reason or "page"))
    end
    self:_prefetchCurrentContent(book, chapters, target, true)
    return true
end

local function _currentChapterPageRange(ui, index)
    index = tonumber(index)
    if not index then return nil end
    local cl = SHARED.comic_layout
    if type(cl) == "table" and #cl > 0 then
        local s, e = ComicLayout.rangeOf(cl, index)
        if s and e and e >= s then return s, e end
    end
    local toc = xreadTocEntries(ui)
    local first = tonumber(SHARED.doc_first) or 1
    local last = tonumber(SHARED.doc_last) or 0
    local k = index - first + 1
    if not (toc and toc[k]) then return nil end
    local start_page = tonumber(toc[k].page)
    if not start_page then return nil end
    local next_page = toc[k + 1] and tonumber(toc[k + 1].page)
    local end_page = next_page and (next_page - 1) or last
    if not end_page or end_page < start_page then end_page = start_page end
    return start_page, end_page
end

function XRead:_maybePrefetchAdjacentByPage(ui, pageno, index)
    if self._chapter_switch_token or self._opening_book or SHARED.doc_switching then return end
    local book, chapters = SHARED.book, SHARED.chapters
    if not (book and type(chapters) == "table" and #chapters > 0) then return end
    index = tonumber(index)
    pageno = tonumber(pageno)
    if not (index and pageno) then return end
    -- 只用屏幕这份文档；文档路径对不上时页码不可信。
    local doc_file = ui and ui.document and ui.document.file
    if doc_file and SHARED.doc_path and doc_file ~= SHARED.doc_path then return end
    if self._page_prefetch_chapter ~= index then
        self._page_prefetch_chapter = index
        self._page_prefetch_last = pageno
        self._page_prefetch_next, self._page_prefetch_prev = false, false
        return
    end
    local last = self._page_prefetch_last
    self._page_prefetch_last = pageno
    local dir = 0
    if last and pageno > last then dir = 1 elseif last and pageno < last then dir = -1 end
    if dir == 0 then return end
    -- 0.6.269：漫画的「读到一半预取相邻话」。
    -- _currentChapterPageRange 已能按包内布局给出本话页范围，但再往下走的是小说那条
    -- _prefetchAdjacentChapter（抓正文 HTML、写章节文本缓存），对 CBZ 只会写一个漫画
    -- 标记文件，等于什么都没下——所以漫画翻到一半时其实一直没有真正预取。
    -- 这里先认漫画，直接交给 _prefetchComicChapters 整包下载相邻话。
    if (SHARED.is_comic or type(SHARED.comic_layout) == "table")
        and type(self._prefetchComicChapters) == "function" then
        local cs, ce = _currentChapterPageRange(ui, index)
        if cs and ce then
            local cmid = math.floor((cs + ce) / 2)
            local ctarget
            if dir > 0 and pageno >= cmid and not self._page_prefetch_next then
                self._page_prefetch_next = true
                ctarget = index + 1
            elseif dir < 0 and pageno <= cmid and not self._page_prefetch_prev then
                self._page_prefetch_prev = true
                ctarget = index - 1
            end
            -- 0.6.271（#5）：按页预取只能补在「配置的前后窗口」里，绝不能越界：
            -- 配置 batch 话（comic_chapters，默认 2）是用户在缓存设置里定的往后预取量，
            -- 往前固定 1 话（0.7.12 起与保护窗口 reading-1 对齐，开书也不再补前两话）。
            -- 越界多下的话会被 trim 立刻回收，反而把配置预取下来的那几话挤掉，
            -- 看起来就像「按配置预取失效了」。ctarget 只会是 index±1，这里是防御性边界。
            local c_batch = tonumber(self:getSetting("comic_chapters", "2")) or 2
            local c_back = 1
            if ctarget then
                if c_batch < 1 then
                    ctarget = nil                      -- 配置关掉预取：按页也不预取
                elseif dir > 0 and ctarget > index + c_batch then
                    ctarget = nil
                elseif dir < 0 and ctarget < index - c_back then
                    ctarget = nil
                end
            end
            if ctarget and chapters[ctarget] then
                Plog.dlogd("comic_page_prefetch", "index=%d page=%d mid=%d target=%d dir=%d",
                    index, pageno, cmid, ctarget, dir)
                if Autotest.enabled() then
                    Autotest.logf("comic_page_prefetch direction=%s index=%d page=%d target=%d",
                        dir > 0 and "down" or "up", index, pageno, ctarget)
                end
                self:_prefetchComicChapters(book, chapters, ctarget, 1)
            end
        end
        return
    end
    local start_page, end_page = _currentChapterPageRange(ui, index)
    if not (start_page and end_page) then return end
    -- 中点取整：10 页的章 1..10 在 5 页触发；2 页的章 1..2 在 1 页触发。
    local mid = math.floor((start_page + end_page) / 2)
    if dir > 0 and pageno >= mid and not self._page_prefetch_next then
        self._page_prefetch_next = true
        if Autotest.enabled() then
            Autotest.logf("page_prefetch direction=down index=%d page=%d mid=%d target=%d",
                index, pageno, mid, index + 1)
        end
        self:_prefetchAdjacentChapter(book, chapters, index, index + 1, "page_down")
    elseif dir < 0 and pageno <= mid and not self._page_prefetch_prev then
        self._page_prefetch_prev = true
        if Autotest.enabled() then
            Autotest.logf("page_prefetch direction=up index=%d page=%d mid=%d target=%d",
                index, pageno, mid, index - 1)
        end
        self:_prefetchAdjacentChapter(book, chapters, index, index - 1, "page_up")
    end
end

-- 0.7.24（P0-a）：取消某本书某章的在途当前章预取（云端改章时用：不白下旧目标章、
-- 不占 3 条任务槽）。只摘本表任务并 terminate + 异步回收子进程；子进程可能已落盘的
-- 缓存按章节 url 归属，不会变成脏缓存。
function XRead:_cancelPrefetchCurrent(book, index, reason)
    local tasks = SHARED._prefetch_tasks
    if not tasks or not book then return false end
    local key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
    local task = tasks[key]
    if not task then return false end
    tasks[key] = nil
    if task.pid and not task.done then
        guard(function() ffiutil.terminateSubProcess(task.pid) end)
        if reapSubProcessAsync then guard(function() reapSubProcessAsync(task.pid, 1) end) end
        Plog.dlogd("prefetch_cur", "cancel index=%s reason=%s", tostring(index), tostring(reason))
    end
    return true
end

function XRead:_prefetchCurrentContent(book, chapters, index, force)
    -- force=true：调用方（跳章 / 跨批续章）已经确定了目标章，不存在「云同步会改写
    -- start」的问题，必须预取，否则调用方只能同步抓正文 —— 真机上就是
    -- 「向后翻页卡住一段时间才看到翻页成功」。
    if self:syncOnOpenEnabled() and not force then
        Plog.dlogd("prefetch_cur", "skip index=%d reason=sync_on_open", index or 0)
        return
    end
    if type(chapters) ~= "table" or not chapters[index] then return end
    local cache, client = self.chapter_cache, self.client
    if not cache or not client then return end
    -- 已缓存就不用预取
    if cache:has(book, index, chapters[index] and chapters[index].url) then
        Plog.dlogd("prefetch_cur", "skip index=%d reason=cached", index)
        return
    end
    local b, ch = book, chapters[index]
    local key = tostring(b.bookUrl or b.name or "") .. "#" .. tostring(index)
-- 0.6.149（D12）：在途任务从「单槽」改成按 book#index 的小表（上限 3 条）。单槽时跳章 A→B 会直接覆盖 A，但 A 的 poll 闭包与子进程还在跑，
-- 回收与判断对不上号，B 想复用槽又只能看 key 猜。现在按 key 取、按 key 清，超限时显式把最旧那条 terminate + 异步 waitpid，不留僵尸。
    local tasks = SHARED._prefetch_tasks
    if not tasks then tasks = {}; SHARED._prefetch_tasks = tasks end
    local cur = tasks[key]
    if cur and not cur.done then return end
-- 0.6.139：子进程里必须先判「是不是漫画」再决定写不写文本缓存。漫画 HTML 转出来是「[图 N]」，一旦落盘
-- openAtChapter 就认为「本章已有正文」→ 跳过数图片 → 漫画被当小说渲染成一屏 [图 N] 且清缓存前一直坏（真机「有时有图、有时一直没图」就是这竞态）。
-- 现在数到 ≥2 张图就只写漫画标记文件，绝不碰文本缓存。
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        local ok, html = guard(function() return client:getBookContentRaw(ch, b) end)
        if not (ok and type(html) == "string" and html ~= "") then return end
        local urls = client:extractImageUrls(html)
        if looksLikeComic(html, urls) then
            writeComicMark(b, "images=" .. tostring(#urls))
            return
        end
        local content = client:toText(html)
        if content and content ~= "" then
            guard(function() cache:put(b, index, content, ch and ch.url) end)
        end
    end, false)
    if not (ok_fork and type(pid) == "number") then
        logger.warn("xread current-content prefetch fork failed:", tostring(pid))
        return
    end
    -- 记录任务：_openChapterPrefetched 据此非阻塞等待正文落盘，避免 UI 线程同步抓
    local task = { key = key, pid = pid, done = false, t = os.time() }
    -- 小表上限 3：超出时把最旧的一条清掉并显式回收子进程
    local count, oldest_key, oldest = 0, nil, nil
    for k, v in pairs(tasks) do
        count = count + 1
        if not oldest or (tonumber(v.t or 0) < tonumber(oldest.t or 0)) then
            oldest_key, oldest = k, v
        end
    end
    if count >= 3 and oldest_key and oldest_key ~= key then
        tasks[oldest_key] = nil
        if oldest and oldest.pid then Safe.safe(reapSubProcessAsync, oldest.pid, 1) end
        Plog.dlogd("prefetch_cur", "evict key=%s pid=%s", tostring(oldest_key),
            tostring(oldest and oldest.pid))
    end
    tasks[key] = task
    if Autotest.enabled() then
        Autotest.logf("prefetch current content started index=%s", tostring(index))
    end
    Plog.dlogd("prefetch_cur", "begin index=%d pid=%s", index, tostring(pid))
    Poll.every(0.2, function()
        if not ffiutil.isSubProcessDone(pid, false) then return true end
        task.done = true
        -- 子进程写盘后主动刷新目录页灰底（若正好开着）
        if SHARED.catalog_cache_notify then Safe.safe(SHARED.catalog_cache_notify) end
        Plog.dlogd("prefetch_cur", "done index=%d hit=%s comic=%s", index,
            tostring(cache:has(book, index)), tostring(isComic(book)))
        if Autotest.enabled() then
            Autotest.log("prefetch current content done index=" .. tostring(index))
        end
        return false
    end)
end

function XRead:_openChapterPrefetched(book, chapters, index, after_open, land)
    -- 0.6.170（重入）：同一本同一章 2s 内只允许起一次预取/打开流程，
    -- 防止目录双击、续章回调重复排队两个轮询/子进程。
    local _pf_key = tostring((book and (book.bookUrl or book.name)) or "") .. "#" .. tostring(index)
    local _pf_now = wallClock()
    if self._prefetch_chapter_key == _pf_key
        and (_pf_now - (self._prefetch_chapter_at or 0)) < 2.0 then
        Plog.dlog("open_chapter", "dedupe prefetch key=%s", _pf_key)
        return
    end
    self._prefetch_chapter_key, self._prefetch_chapter_at = _pf_key, _pf_now
    -- 0.6.118：doOpen 绝不能再套 runQuiet（Trapper:wrap）。
    -- 调用方 openBook 的 proceed 本身已在 runQuiet 里；异步 poll 回调执行时外层
    -- Trapper 上下文已结束，再 wrap 一层会让 openAtChapter 静默失败（真机表现为
    -- 「点一次书进不去，多点几次缓存命中走同步路径才行」）。这里用轻量 pcall 兜底即可。
    local function doOpen()
        local ok, err_id, err_text = guard(function()
            self:openAtChapter(book, chapters, index, after_open, land)
        end)
        if not ok then
            -- 0.7.19：第二个返回值是 E 号，弹给用户的必须是第三个人话原文
            logger.warn("xread openChapterPrefetched failed:", tostring(err_id), tostring(err_text))
            guard(function() ProgressToast.close() end)
            local body, hint = readable_error_parts(tostring(err_text or err_id))
            self:showInfo{ title = _("失败"), msg = body, note = hint }
        end
    end
    local _hit_ch = chapters and chapters[index]
    if self.chapter_cache:has(book, index, _hit_ch and _hit_ch.url) then
        Plog.dlogd("open_chapter", "index=%d hit=cache", index)
        doOpen()
        return
    end
    -- 0.6.138：漫画的「正文」不是文本，章节缓存里永远不会有它。
    -- 继续走「子进程预取文本 + 轮询等缓存」只会白下一次 HTML 并多等几百毫秒，
    -- 直接进 openAtChapter 的漫画快速通道（本地有包就秒开，没有就只下这一话）。
    -- 0.6.139：判定改用 isComic（运行期标记 + 落盘标记），重启后同样有效。
    if isComic(book) then
        Plog.dlogd("open_chapter", "index=%d hit=comic", index)
        doOpen()
        return
    end
    -- 未缓存：启动/复用子进程预取
    -- 0.6.138：force=true —— 目标章已经由调用方敲定（不是「开书时可能被云同步改写」），
    -- 之前这里在开启「开书云同步」时拿不到预取任务，直接落到 doOpen 里同步抓正文，
    -- 于是每次跨批翻页 / 跳章都要卡一个 5~15s 的网络等待。
    self:_prefetchCurrentContent(book, chapters, index, true)
    local key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
    local tasks = SHARED._prefetch_tasks
    local task = tasks and tasks[key]
    if not task or task.key ~= key then
        Plog.dlogw("open_chapter", "index=%d hit=none reason=no_prefetch_task", index)
        doOpen()   -- fork 不可用 / 云同步改写 start：走原同步兜底
        return
    end
    local function clearTask()
        if SHARED._prefetch_tasks and SHARED._prefetch_tasks[key] == task then
            SHARED._prefetch_tasks[key] = nil
        end
    end
    local tries = 0
    local _hit_url = (_hit_ch and (_hit_ch.url or _hit_ch.chapterUrl)) or nil
    Poll.every(0.2, function()
        -- 0.6.159（D23）：轮询命中也带章节 url，与 has/get 同口径。
        -- 旧写法只看「同序号文件够大」，目录重排后旧分片会被当命中 → 提前 doOpen，
        -- 进去 get() 又不认，退回同步抓取，跳章卡顿以更隐蔽的形式回来。
        if self.chapter_cache:has(book, index, _hit_url) then
            clearTask()
            Plog.dlogd("open_chapter", "index=%d hit=prefetch wait=%.1fs", index, tries * 0.2)
            -- 0.7.20（P2）：预取落盘等待进 first_frame 行，省得再从秒级日志里反推
            if self._open_e2e then
                self._open_e2e.prefetch_ms = math.floor(tries * 0.2 * 1000)
            end
            doOpen()
            return false
        end
        -- 0.6.139：子进程发现这是漫画只会写标记、不会写正文缓存 —— 干等 18s 毫无意义，
        -- 一看到标记就改走漫画通道（下载本话图片并打开 cbz）。
        if isComic(book) then
            clearTask()
            Plog.dlog("comic_open", "prefetch_mark index=%d wait=%.1fs", index, tries * 0.2)
            doOpen()
            return false
        end
        -- 0.6.118：子进程已结束（done 或进程退出）即收敛，不再干等缓存；
        -- 正文为空的序章会在 openAtChapter 里走简介兜底。
        local alive = task.pid and not ffiutil.isSubProcessDone(task.pid, false)
        -- 0.6.160（D29）：等待上限 18s → 6s。
        -- 本地分片正常 1~2s 内落盘；超过 6s 基本就是弱网/后端慢，
        -- 再干等只会让「点书没反应」继续。到点先开占位页，正文落盘后自动补。
        if task.done or not alive or tries > 30 then   -- 6s 兜底
            local timed_out_alive = alive and (tries > 30)
            clearTask()
            Plog.dlogw("open_chapter", "index=%d hit=none reason=%s wait=%.1fs", index,
                task.done and "prefetch_empty" or (not alive and "proc_exit" or "timeout"), tries * 0.2)
            if timed_out_alive and task.pid then
                -- 0.6.160（D29）：等满 6s 但子进程还在抓（弱网/后端慢），旧写法是
                -- terminate 掉再在 UI 线程同步重抓 —— 等于把已经下了一半的活扔掉、
                -- 再冻一次 10~15s。现在改成：不杀，先开「标题占位页」让界面立刻回来，
                -- 正文一落盘就自动重开本章（_watchPlaceholderFill）。
                SHARED._ph_skip_net = index
                Plog.dlogw("open_chapter", "timeout_placeholder pid=%s index=%d", tostring(task.pid), index)
                doOpen()
                return false
            end
            -- 子进程已结束/没产出：不再需要它。
            if alive and task.pid then
                guard(function() ffiutil.terminateSubProcess(task.pid, false) end)
                guard(function() reapSubProcessAsync(task.pid, 1) end)
                Plog.dlogw("open_chapter", "timeout_kill pid=%s index=%d", tostring(task.pid), index)
            end
-- 0.6.164（P-03）：proc_exit / 无产出分支不再在 UI 线程同步 getBookContentRaw。旧写法会走到 openAtChapter 同步兜底
-- （15s + retry，最坏约 30s），子进程刚异常退出时再冻一次，真机就是「点书后彻底没反应」。
-- 现在与超时分支一致：先开标题占位页让界面可用，正文落盘后由 _watchPlaceholderFill 自动重开，并重启一次后台预取给失败路径补救。
            SHARED._ph_skip_net = index
            Plog.dlogw("open_chapter", "fallback_placeholder index=%d reason=%s",
                index, task.done and "prefetch_empty" or "proc_exit")
            doOpen()
            guard(function() self:_prefetchCurrentContent(book, chapters, index, true) end)
            return false
        end
        tries = tries + 1
        return true
    end)
end

-- ---------- 后台静默缓存 ----------
local bgStep

end

return M
