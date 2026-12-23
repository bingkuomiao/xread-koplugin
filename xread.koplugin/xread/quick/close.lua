-- xread/quick/close.lua —— 关书、读到章末、进度提交与回书架/回首页。
local Autotest = require("xread.core.autotest")
local ComicPlate = require("xread.reader.comic_plate")
local Context = require("xread.core.context")
local Device = require("device")
local Err = require("xread.core.err")
local MessageBox = require("xread.panels.message_box")
local Plog = require("xread.core.plog")
local Repaint = require("xread.uikit.repaint")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local XUtil = require("xread.core.util")
local _ = require("gettext")
local logger = require("logger")
local Common = require("xread.quick.common")
local guard = Common.guard
local Turn = require("xread.quick.turn")
local TailPlan = require("xread.quick.tail_plan")
local Timer = require("xread.core.timer")
local endOfBookTailPlan = TailPlan.endOfBookTailPlan
local M, api = {}, {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    SHARED.services.reader_close = api
    -- 0.6.286（286-C）：句柄与停止入口都归 xread/bg_state，不再经 env 注入。
    local BG = require("xread.core.bg_state")
    local stopBg = BG.stop
    local pageChapterIndex = env.pageChapterIndex
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local disableEndPopup = env.disableEndPopup
    local restoreEndPopup = env.restoreEndPopup
    local hotReload = env.hotReload
    local ReadingStats = env.Ctx and env.Ctx.ReadingStats
    local END_TURN_DEDUPE_SEC = Turn.DEDUPE_SEC
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end
    -- 0.7.18（P1）：显式退出（回书架 / 回首页）无条件清掉换文档标志。
    -- 换文档失败（文件不存在 / 格式不支持）时 showReader 永不回调，若此时退出，
    -- 残留的 doc_switching=true 会让 onCloseDocument 跳过进度提交、清缓存与会话释放。
    -- 不能写在 onCloseDocument 顶部：换章（switchDocument 先 onClose）也会走那里。
    local function _clearDocSwitching(reason)
        if SHARED.doc_switching then
            SHARED.doc_switching = nil
            Plog.dlog("doc_switch", "clear reason=%s", tostring(reason))
        end
    end
    api.releaseReadingState = function(self, reason, force)
        -- force=true：onCloseDocument 触发时 ReaderUI 还在，Context.current(self).document 尚未销毁，
        -- 不能拿它当“仍在阅读”的判据；此时调用方已确认非换章。
        if not force and (SHARED.open_path or (Context.current(self) and Context.current(self).document)) then return false end
        local had_book = SHARED.book ~= nil
        -- 0.6.217：离开阅读器即让漫画首开的异步轮询失效，旧书失败不再弹到新页面。
        self._comic_open_ctx = nil
        -- 0.6.233：离开阅读器时加载牌必须一起收，不能把白牌留到首页/书架。
        guard(function() ComicPlate.close("release") end)
        -- 内重开书会继续被当成「换章中」。 递增 _chapter_turning_gen 同时让兜底定时器失效。
        if SHARED._chapter_turning then
            SHARED._chapter_turning_gen = (tonumber(SHARED._chapter_turning_gen) or 0) + 1
        end
        -- 0.6.267：会话字段统一走 shared.clear_session（清单与 R8 契约同源）。
        -- 原来这里只清 book/chapters/index/doc_*/_chrome_*/_end_turn_*/_chapter_turning，
        -- open_path、is_comic、comic_layout、_comic_job、_prefetch_tasks、trace 等
        -- 靠各自调用点零散收拾，漏一处就会把上一本的漫画态/页表带进下一本。
        SHARED.clear_session(reason)
        if had_book then
            Plog.dlog("state_release", "reason=%s", tostring(reason or ""))
            if Autotest.enabled() then
                Autotest.log("state_release reason=" .. tostring(reason or ""))
            end
        end
        return true
    end
    -- 退出书籍：清掉“正在阅读”标记，后台缓存下一步就会自己停
    -- 退出书籍：清掉“正在阅读”标记，后台缓存下一步就会自己停
    function XRead:onCloseDocument()
        -- 热加载（追加新章节后刷新同一个文件）不算退出书籍
        if SHARED.reloading then return end
        Timer.cancel("quick.footer_guard")
        -- 结算本次阅读会话（阅读记录），跳章切换文档时也会走这里，之后由 onReaderReady 重新计时
        if SHARED.read_start and SHARED.book then
            local elapsed = os.time() - SHARED.read_start
            SHARED.read_start = nil
            if elapsed > 0 and elapsed < 12 * 3600 then
                -- 0.6.265（#15）：漫画 book.name 可能是内部哈希 id，优先书名，纯哈希不记。
                local stat_name = SHARED.book.title or SHARED.book.name
                if type(stat_name) == "string" and stat_name:match("^%x+$") and #stat_name >= 12 then
                    stat_name = nil
                end
                if stat_name and stat_name ~= "" then
                    guard(function() ReadingStats.record(stat_name, elapsed) end)
                end
            end
        end
        if SHARED.panel then
            local panel = SHARED.panel
            SHARED.panel = nil
            Repaint.close(panel)   -- 0.6.133：整屏压暗层，纯关闭需 full
        end
        -- 文档路径：优先当前阅读器的 ui.document，其次插件实例快照的 self.document。 self.document
        -- 是插件实例创建时传入的快照，reloadDocument 之后它会指向 已关闭的旧对象；只认它会让下面的清理（open_path / txt_path / 首页时钟）全部失效。
        local doc = Context.current(self) and Context.current(self).document
        local path = (doc and doc.file) or (self.document and self.document.file)
        -- 恢复被 _applyReaderFooter 改写的底栏定制（只影响本实例，不动全局设置）
        SHARED.services.reader_footer._restoreReaderFooter(self)
        if not path then return end
        if SHARED.open_path == path then
            SHARED.open_path = nil
        end
        if SHARED.ui and SHARED.ui.document and SHARED.ui.document.file == path then
            Context.clear_ui(SHARED.ui)
        end
        local closing_comic = SHARED.is_comic and true or false
        if SHARED.txt_path == path then
            Plog.dlog("close_book", "file=%s chapter=%s/%s switching=%s read=%ss",
                tostring(path:match("[^/\\]+$") or path), tostring(SHARED.index),
                tostring(SHARED.chapters and #SHARED.chapters),
                tostring(SHARED.doc_switching or false),
                tostring(SHARED.read_start and (os.time() - SHARED.read_start) or 0))
            -- 退出同步：关书时把当前章上传到云端。放在清空 SHARED.index 之前， 失败静默（后端刚判定不可达时直接跳过，不让关书卡在网络超时上）。
            SHARED.services.book_settings.uploadProgressOnExit(self)
            -- 保证返回书架/首页时刚打开的书排在第一位。
            -- 0.6.276：进度写入收口到 _commitReadProgress（回首页/回书架都会先调一次），
            -- 这里再兜一次，任何关闭路径都不会把旧章节留在缓存里。
            if not SHARED.doc_switching then api._commitReadProgress(self) end
            SHARED.txt_path = nil
            SHARED.txt_size = nil
            -- —— 换话时旧文档先关，而新文档的 onReaderReady 会按 .cbz 后缀自己复原；清掉反而让新话丢掉漫画状态。
            if not SHARED.doc_switching then
                SHARED.is_comic, SHARED.comic_layout = nil, nil
            end
            restoreEndPopup()
            if BG.job and BG.job.path == path then stopBg("closed book") end
            -- 跳章（doc_switching=true）也走 onCloseDocument，必须排除，否则会把刚 预缓存的章节清掉，导致来回翻章反复联网。
            -- 记下本书最近使用时间（额度回收按它排序）； 2) 裁掉「上次读到位置 ±window」以外的旧分片，占用有上限； 3) 排一次空闲额度回收（正在看书就跳过，回书架才跑）。
            -- 目录灰底的语义也随之变成「本机已有这一章」，不再靠删缓存对齐样式。
            if not SHARED.doc_switching and SHARED.book then
                -- isSubProcessDone 轮询、从不收尾，切话多了就留一堆僵尸）； · 顺手删掉 .part 残片，避免被下次的 junk 清理当成半成品。
                -- 跳章/换话（doc_switching）不清：同一条队列要继续给新话打前站。
                guard(function() SHARED.cancelComicPrefetch("close_book") end)
                local cc = self.chapter_cache
                -- 位置取「正在读的那一章」：index 是当前章，doc_first 是本次 拼进 TXT 的第一章（两者一般相同，取不到就跳过裁剪，别乱删）。
                local idx = tonumber(SHARED.index) or tonumber(SHARED.doc_first)
                if cc then
                    guard(function() cc:touch(SHARED.book) end)
                    if idx then
                        guard(function()
                            cc:trimBook(SHARED.book, idx,
                                tonumber(SHARED.services.settings_log.getSetting(self, "chapter_cache_window", 20)) or 20)
                        end)
                    end
                    guard(function()
                        local ttl_days = tonumber(SHARED.services.settings_log.getSetting(self, "chapter_ttl_days", 30)) or 30
                        local ttl_sec = ttl_days > 0 and (ttl_days * 86400) or 0
                        cc:gcSoon(tonumber(SHARED.services.settings_log.getSetting(self, "chapter_cache_mb", 64)) or 64, nil, ttl_sec)
                    end)
                    -- 0.6.280：封面缓存也按上限回收（原来只按删书清，长期只增不减）
                    local cov = self.cover_cache
                    if cov and cov.trim then
                        guard(function() cov:trim(32) end)
                    end
                    -- 0.7.10：当前话号由 trimComicCache 内聚写入本地话号文件（开书落点/关书
                    -- /预取落盘三处共用同一入口），这里不再单独写，避免多处口径漂移。
                    if SHARED.is_comic then
                        -- 0.7.15：关书必须立刻全扫（force），不能被预取节流窗口挡掉：
                        -- 离开这本书是最后一次收敛额度的时机，跳过去就等下次开书了。
                        guard(function() SHARED.services.comic_open.trimCache(self, SHARED.book, idx, true) end)
                    end
                end
            end
        end
        -- xread_books 清了，但 DocCache 仍攥着几十 MB。只在真正退出 漫画（非换话）时清，避免把刚打开的新一话缓存也清掉。
        if closing_comic and not SHARED.doc_switching then
            local cleared = guard(function()
                require("document/doccache"):clear()
                collectgarbage("collect")
                collectgarbage("collect")
            end)
            Plog.dlog("close_book", "doccache_clear ok=%s", tostring(cleared))
        end
        if not SHARED.doc_switching then
            api.releaseReadingState(self, "close_book", true)
        end
    end
    local function _endBookWaitToast(self)
        local now = os.time()
        if (self._end_wait_toast_at or 0) >= now then return end
        self._end_wait_toast_at = now
        local unit = SHARED.is_comic and _("话") or _("章")
        guard(function() MessageBox.toast(T(_("正在加载下一%1…"), unit), 2.5) end)
    end
    -- 读到本批末尾：若磁盘上已经追加了新章节，就热加载让用户接着往下翻
    function XRead:onEndOfBook()
        local doc = Context.current(self).document
        if not doc or not doc.file then return end
        local path = doc.file
        if SHARED.txt_path ~= path then return end
        -- 读到末尾前再兜一次：任何路径把 end_document_action 恢复成别的值时， KOReader 会在最后一页执行原生结束动作（打开文件管理器/下一本），
        -- 真机表现就是连续翻页突然闪回书架。
        disableEndPopup()
        -- 真机表现就是「读完最后一页卡住、按钮没反应」。
        if SHARED.reloading then
            Plog.dlog("end_of_book", "wait_reloading")
            return true
        end
        local size = fileSize(path)
        logger.dbg("xread EndOfBook", path, "size", tostring(size), "loaded", tostring(SHARED.txt_size))
        -- 762ms（crengine 重解析整份文档 + 重排版）；按批开新文档 在 perf_boundary 里只有 38.4ms，且文档始终只装一批，内存更稳。
        if SHARED._chapter_turning then
            Plog.dlog("end_of_book", "wait_turning reason=%s file=%s",
                tostring(SHARED._chapter_turn_reason),
                tostring(tostring(path):match("[^/\\]+$")))
            _endBookWaitToast(self)
            return true
        end
        -- 0.6.236：续章必须从「屏上文档真正读到的最后一章」往后开，不能只看 doc_last （本地 TXT 一次拼多章，doc_last
        -- 只记起点时下一批会重开本文件里已有的章）。
        local last_ch = math.max(tonumber(SHARED.doc_last) or 0, tonumber(SHARED.index) or 0)
        local total_ch = type(SHARED.chapters) == "table" and #SHARED.chapters or 0
        Plog.dlog("end_of_book", "doc_last=%s total=%s comic=%s size=%s",
            tostring(SHARED.doc_last), tostring(total_ch),
            tostring(SHARED.is_comic or false), tostring(size))
        local next_readable = (total_ch > 0 and last_ch < total_ch)
            and XUtil.resolveReadableIndex(SHARED.chapters, last_ch + 1, 1) or nil
        if next_readable then
            local target = next_readable
            local pend_path = SHARED._end_turn_path
            local pend_target = tonumber(SHARED._end_turn_target)
            local pend_at = tonumber(SHARED._end_turn_at) or 0
            if pend_path == path and pend_target == tonumber(target)
                and SHARED._chapter_turning
                and (os.time() - pend_at) < END_TURN_DEDUPE_SEC then
                Plog.dlog("end_of_book", "dedupe_pending target=%s age=%ds",
                    tostring(target), os.time() - pend_at)
                _endBookWaitToast(self)
                return true
            end
            SHARED._end_turn_path, SHARED._end_turn_target, SHARED._end_turn_at =
                path, target, os.time()
            -- 增量加载不依赖当前 HTML 是否已变大；txt_size 只用于刷新时判断旧文档。
            if SHARED.txt_size and size > SHARED.txt_size + 512 then
                SHARED.txt_size = size
            end
            _beginChapterTurn("end_of_book")   -- 0.6.132：闭环，onReaderReady 解锁
            if Autotest.enabled() then
                Autotest.logf("end_of_book incremental from=%s to=%s total=%s",
                    tostring(last_ch), tostring(target), tostring(total_ch))
            end
            Plog.dlogd("end_of_book", "incremental_open from=%d to=%d bytes=%d",
                last_ch, target, tonumber(size) or 0)
            UIManager:nextTick(function()
                SHARED.services.backend.runQuiet(self, function()
                    SHARED.services.prefetch._openChapterPrefetched(self, SHARED.book, SHARED.chapters, target, nil, "start")
                end)
            end)
            return true
        end
        -- 要重解析全文 + 重排版），而且它先把 doc_last 推到 file_last 再重载， 重载一旦被打断（连点/换书/触摸抑制窗口），账本就超前，后面换算必然越界。
        -- 现在改成三级： ① 尾部章节在目录里可寻址 → 走和正常续章同一条「按批增量」路径（实测 38ms 级） ② 不可寻址但文件确实变长 → 才整份热重载，且失败回滚账本 ③
        -- 文件没变长 / 没有新增章 → 什么都不做（避免无意义重解析）
        if SHARED.txt_size and size > SHARED.txt_size + 512 then
            -- 不恢复，下一次末章判断 size > txt_size + 512 恒为假，尾部章节永远不重试。
            local prev_txt_size = SHARED.txt_size
            local doc_end = tonumber(SHARED.doc_last) or 0
            local file_end = tonumber(SHARED.file_last) or 0
            local plan = endOfBookTailPlan(doc_end, file_end, total_ch, SHARED.chapters)
            if Autotest.enabled() then
                Autotest.logf("end_of_book plan=%s doc=%s file=%s total=%s",
                    plan, tostring(doc_end), tostring(file_end), tostring(total_ch))
            end
            if plan == "incremental" then
                local tail = XUtil.resolveReadableIndex(SHARED.chapters, doc_end + 1, 1)
                if tail then
                    SHARED._end_turn_path, SHARED._end_turn_target, SHARED._end_turn_at =
                        path, tail, os.time()
                    _beginChapterTurn("end_of_book_tail")
                    Plog.dlog("end_of_book", "tail_incremental from=%s to=%s files=%s..%s",
                        tostring(doc_end), tostring(tail), tostring(doc_end), tostring(file_end))
                    UIManager:nextTick(function()
                        SHARED.services.backend.runQuiet(self, function()
                            SHARED.services.prefetch._openChapterPrefetched(self, SHARED.book, SHARED.chapters, tail, nil, "start")
                        end)
                    end)
                    return true
                end
            end
            if plan == "reload" then
                -- ② 尾部不可寻址（目录比文件短/目录已过期）：整份重载是唯一能补全末章的办法。
                -- reload 的本来就是同一个 path， 失败时旧文档还挂着，判断恒真，回滚永远不执行；txt_size 也早就被改掉。
                local prev_doc = SHARED.doc_last
                SHARED.doc_last = file_end
                UIManager:nextTick(function()
                    local t0 = os.clock()
                    local committed = false
                    local function commit()
                        if committed then return end
                        committed = true
                        SHARED.txt_size = size
                    end
                    hotReload(Context.current(self), path, commit)
                    -- on_ok 可能在 reloadDocument 内同步触发，也可能稍晚（ReaderReady）； 1.5s 后还没提交就认定失败：doc_last 和
                    -- txt_size 一起还原， 保证下一次末章事件还能重新判定、重新 reload。
                    Timer.fire("quick.close", 1.5, function()
                        if committed then
                            if self.dlogd then
                                Plog.dlogd("end_of_book", "hot_reload cost=%.3fs bytes=%d chapters=%d..%d",
                                    os.clock() - t0, tonumber(size) or 0,
                                    tonumber(SHARED.doc_first) or 0, tonumber(SHARED.doc_last) or 0)
                            end
                            return
                        end
                        SHARED.doc_last = prev_doc
                        SHARED.txt_size = prev_txt_size
                        Plog.dlog("end_of_book", "reload_failed_rollback doc=%s txt=%s",
                            tostring(prev_doc), tostring(prev_txt_size))
                    end)
                end)
                return true
            end
            Plog.dlog("end_of_book", "skip_reload files=%s doc=%s total=%s",
                tostring(file_end), tostring(doc_end), tostring(total_ch))
            return true
        end
        local job = BG.job
        if job and job.path == path and job.next <= job.last then
            job.want_reload = true
            logger.info("xread end of book, waiting for next chunks")
            return true
        end
        -- 真正的全书末章：同样吞掉事件。 不能让 KOReader 落回自带的「文档结束」动作（可能配置成打开文件管理器/下一本），
        -- 否则正文里连续点下一页会突然闪回书架。退出请走工具栏「书架 / 首页」。 但完全静默会让人误以为"翻页失灵/卡死"，所以第一次到底给一次轻提示。
        if self._end_notified_path ~= path then
            self._end_notified_path = path
            UIManager:nextTick(function()
                guard(function()
                    SHARED.services.feedback.showInfo(self, _("已到本书最后一章"))
                end)
            end)
        end
        logger.info("xread end of book, no more chunks; swallow end action")
        return true
    end
    -- 返回书架：先退出书籍，回到文件管理器，再把书架弹出来
    -- 返回书架：先退出书籍，回到文件管理器，再把书架弹出来
    --- 关书前把「最后读到第几章」写进书架缓存（0.6.276）。
    -- 首页卡片读的是 meta_cache 的 durChapterIndex，而 closeBookToHome 会先
    -- showHome 再关文档：旧实现只在 onCloseDocument 里写缓存，首页已经按旧值
    -- 建好了，卡片就停在上一章。这里在重建首页/书架之前先落一次，之后
    -- onCloseDocument 再兜一次，两条路径都是同一份口径。
    api._commitReadProgress = function(self)
        if not SHARED.book or SHARED.doc_switching then return nil end
        local idx = tonumber(SHARED.index) or 1
        local ui = Context.current(self)
        if ui and ui.document and type(SHARED.chapters) == "table" and #SHARED.chapters > 0 then
            local pageno
            guard(function()
                pageno = ui.document.getCurrentPage and ui.document:getCurrentPage()
            end)
            if pageno then
                local pos = pageChapterIndex(ui, pageno, SHARED.chapters,
                    SHARED.doc_first, SHARED.doc_last)
                if tonumber(pos) and tonumber(pos) >= 1 then idx = tonumber(pos) end
            end
        end
        if idx < 1 then idx = 1 end
        SHARED.index = idx
        local url = tostring(SHARED.book.bookUrl or SHARED.book.name or "")
        if url ~= "" and self.meta_cache then
            -- 0.7.19：把当前目录（标题口径）随进度落盘，供首页 hero 卡直接读章号。
            -- 这里在主进程、SHARED.chapters 配属当前书（openAtChapter 处成对赋值）。
            local chapters = SHARED.chapters
            guard(function()
                self.meta_cache:updateShelfProgress(url, idx - 1, os.time(), chapters)
            end)
        end
        -- 0.7.45：关书/回首页自动上报最后进度（子进程，不阻塞关书；同一进度只报一次）
        local bk = SHARED.book
        if bk and url ~= "" and self.client and self.client.accessToken then
            local mark = url .. "#" .. tostring(idx)
            if self._auto_synced_mark ~= mark then
                local client, zero = self.client, idx - 1
                local forked = SHARED.services.feedback.spawnNetTask(self, function()
                    guard(function() client:saveBookProgress(bk, zero) end)
                end)
                if forked then
                    self._auto_synced_mark = mark
                    if Autotest.enabled() then Autotest.log("auto_sync close idx=" .. tostring(idx)) end
                end
            end
        end
        return idx
    end
    api.closeBookToShelf = function(self)
        -- 验收标记：仅供 tests/ 判定返回书架链路是否执行（生产环境不输出）
        if Autotest.enabled() then
            Autotest.log("close_book_to_shelf done")
        end
        -- 0.6.217：离开阅读器立即让漫画首开轮询失效。
        self._comic_open_ctx = nil
        -- 0.6.276：先落进度再重建书架，否则书架/首页按旧缓存渲染，卡片落后一章。
        _clearDocSwitching("shelf")
        api._commitReadProgress(self)
        local ui = Context.current(self)
        -- 切换界面的瞬间屏蔽一下触摸，避免这一下的“抬手”被新界面当成点击
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        UIManager:nextTick(function()
            -- 关书与重建书架必须在同一个 UI tick 内完成。 之前先盖书架 → 延时 0.15s 关书 → 再延时 0.4s 补书架， 中间两次 repaint 会把
            -- KOReader 文件管理器露出来（闪现 xread_books）。 onHome 会关书并重新拉起文件管理器；只 close 的话整个 UI 会一起退出。
            if ui and ui.document then
                if ui.onHome then
                    ui:onHome()
                else
                    ui:onClose()
                end
            end
            -- 关书后立刻盖书架：同一 tick 内入窗， UIManager 下一次 repaint 直接画书架，不再经过文件管理器那一帧
            local fm = SHARED.fm
            if fm and fm.openShelf then
                guard(function() local open = fm.openShelf; open(fm) end)
            else
                guard(function() SHARED.services.shelf.openShelf(self) end)
            end
        end)
    end
    -- 返回我的首页：与 closeBookToShelf 同思路——先把首页盖到最上层，再关书， 避免关书露出文件管理器闪现。供正文工具栏顶部「首页」按钮使用。
    -- 0.7.87：KOReader 的 Screensaver:setup() 只认 ReaderUI.instance 或
    -- FileManager.instance。用 onClose 直接关 ReaderUI 后两者都为 nil，回首页再
    -- 休眠就会「Screensaver called without UI instance, skipped」：屏幕变暗但
    -- 不显示屏保、触摸也失效。所以关书后必须在首页下方补回一个常驻 FileManager
    -- 实例（不置顶、不触发额外绘制），并把首页抬回它上方。
    local function ensureFileManagerBase(ui, file)
        local FM
        guard(function() FM = require("apps/filemanager/filemanager") end)
        if not FM then return nil, false, "no_module" end
        if FM.instance then
            return FM.instance, UIManager:isWidgetShown(FM.instance) and true or false, "reused"
        end
        local action = "showFileManager"
        if ui and type(ui.showFileManager) == "function" then
            guard(function() ui:showFileManager(file) end)
        else
            action = "showFiles"
            guard(function() FM:showFiles(file) end)
        end
        return FM.instance,
            (FM.instance and UIManager:isWidgetShown(FM.instance)) and true or false,
            action
    end
    api.closeBookToHome = function(self, direct)
        -- 0.6.267（问题归档 #2）：从「我的书架」页开的书，向前翻页/返回时应当一步回到
        -- 书架，而不是「先落到首页、几秒后再切书架」（日志 home_return_after top_home=true
        -- → 3s 后 home_shelf_page to_shelf first，中间那帧首页就是用户看到的闪现）。
        -- 工具栏「首页」按钮传 direct=true，仍按用户意愿直返首页，不受影响。
        if not direct and SHARED.shelf_view and not SHARED.shelf_view._miu_closed
            and UIManager:isWidgetShown(SHARED.shelf_view) then
            Plog.dlog("home_return", "skip_home book_from_shelf=1")
            return api.closeBookToShelf(self)
        end
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        -- 0.6.217：离开阅读器立即让漫画首开轮询失效。
        self._comic_open_ctx = nil
        local function do_return_home()
            local ui = Context.current(self)
            SHARED.services.home_ticker.stopHomeTicker(self)
            -- 0.6.215：返回首页不再先关掉现有首页。 旧实现先 close(_home_view) + MiuiHome.close() + 置 nil，再
            -- showHome()； 此时 showHome 必然走「首次进入」骨架屏分支：先挂 Skeleton、0.15s 后才 真正建首页。随后 ui:onHome() 又会把
            -- KOReader 文件管理器拉到栈顶， 于是关书后的第一帧画的是原生书架，等首页建好才盖回去（用户看到的闪现）。 保留阅读期间停在栈里的首页，showHome
            -- 就能原地更新并同步就绪； 即使首页已不存在，showHome 也会先挂 Skeleton，仍是一层插件自己的全屏页。
            local home_before = self._home_view
            local home_before_shown = home_before and not home_before._miu_closed
                and UIManager:isWidgetShown(home_before) or false
            -- 0.6.217：返回首页不显示「正在恢复书架…」骨架。直接置 skip 标志让 showHome 在 ReaderUI 仍盖满屏幕时同步建好；没有首页实例也不再先挂
            -- 骨架屏再等 0.15s，避免关书第一帧露出骨架页。
            -- 0.6.276：showHome 在 ReaderUI 关文档之前执行，先落进度，首页才会读到最后一章。
            _clearDocSwitching("home")
            api._commitReadProgress(self)
            local prev_skip = self._home_skip_skeleton
            self._home_skip_skeleton = true
            local ok_home = guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
            self._home_skip_skeleton = prev_skip
            if not ok_home then
                Plog.dlogw("home_return", "build_failed_direct=%s", tostring(direct == true))
            end
            local view = self._home_view
            local home_ready = view and not view._miu_closed and UIManager:isWidgetShown(view)
            local skeleton_layer = self._home_skeleton_pending and true or false
            -- 只要插件已经有全屏层（首页），就用 onClose 关 ReaderUI， 不走 onHome：onHome 会
            -- showFileManager，把原生文件管理器插到插件页上面。 onClose 只拆阅读器，下面的插件全屏层原样保留，下一次重绘直接画它。
            local close_mode = "onHome"
            local doc_file = nil
            if ui and ui.document then
                doc_file = ui.document.file
                if (home_ready or skeleton_layer) and ui.onClose then
                    close_mode = "onClose"
                    ui:onClose()
                elseif ui.onHome then
                    ui:onHome()
                else
                    ui:onClose()
                end
            end
            if Autotest.enabled() then
                Autotest.logf("home_return before=%s ready=%s skeleton=%s close=%s direct=%s",
                    tostring(home_before_shown), tostring(home_ready),
                    tostring(skeleton_layer), close_mode, tostring(direct == true))
                Autotest.flush()
            end
            if home_ready then
                -- 0.7.87：onClose 之后补齐底座 FileManager 实例（见 ensureFileManagerBase 注释）。
                local fm_base, fm_shown, fm_action = ensureFileManagerBase(ui, doc_file)
                local reader_live = false
                guard(function()
                    local ReaderUI = require("apps/reader/readerui")
                    reader_live = ReaderUI and ReaderUI.instance ~= nil or false
                end)
                Plog.dlog("home_return", "base_ui fm=%s fm_shown=%s action=%s reader=%s",
                    tostring(fm_base ~= nil), tostring(fm_shown == true),
                    tostring(fm_action or "?"), tostring(reader_live))
                -- onHome/onClose 之后 KOReader 可能把文件管理器放到栈顶，盖住首页。 优先把首页「抬」到 FM 之上（HomeView.raise
                -- 只重排窗口栈 + ui 刷新）。 原来无条件 close(FM)：FM 是全屏 widget，拆除时 KOReader 会排一次整屏 full， 在
                -- SDL/桌面上就是回首页那一下白闪，鼠标指针在这几帧里看不见。
                local raised = false
                guard(function() raised = view:raise_window() end)
                if not raised then
                    local FM = nil
                    guard(function() FM = require("apps/filemanager/filemanager") end)
                    if FM and FM.instance and UIManager:isWidgetShown(FM.instance) then
                        guard(function() Repaint.close(FM.instance) end)
                    end
                end
                -- 首页若被意外挤下去（仍存活），重新置顶
                if not UIManager:isWidgetShown(view) then
                    guard(function() UIManager:show(view) end)
                end
            end
            if Autotest.enabled() then
                local fm = nil
                guard(function() fm = require("apps/filemanager/filemanager") end)
                local fm_top = false
                if fm and fm.instance and UIManager:isWidgetShown(fm.instance) then
                    local stack = UIManager._window_stack or {}
                    fm_top = stack[#stack] and stack[#stack].widget == fm.instance or false
                end
                Autotest.logf("home_return_after top_home=%s fm_top=%s",
                    tostring(view and UIManager:isWidgetShown(view) or false),
                    tostring(fm_top))
                Autotest.flush()
            end
            guard(function() SHARED.services.mem_guard.guard(self, "close") end)
            -- 工具栏「首页」直返：面板已以 repaint=false 关闭，首页也已在 ReaderUI 还盖着时建好；这里只做一次整屏提交，避免中间露出正文帧。
            if direct then
                Err.safe("ui", "home_return.commit", nil,
                    function() Repaint.commit() end)
            end
        end
        if direct then
            do_return_home()
        else
            UIManager:nextTick(do_return_home)
        end
    end
end
return M
