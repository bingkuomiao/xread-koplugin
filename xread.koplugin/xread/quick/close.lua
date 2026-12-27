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
    local function _clearDocSwitching(reason)
        if SHARED.tasks:get("doc_switching") then
            SHARED.tasks:set("open_flow", "doc_switching", nil)
            Plog.dlog("doc_switch", "clear reason=%s", tostring(reason))
        end
    end
    api.releaseReadingState = function(self, reason, force)
        -- force=true：onCloseDocument 触发时 ReaderUI 还在，Context.current(self).document 尚未销毁，
        -- 不能拿它当“仍在阅读”的判据；此时调用方已确认非换章。
        if not force and (SHARED.session:get("open_path") or (Context.current(self) and Context.current(self).document)) then return false end
        local LC = SHARED.services.lifecycle
        if LC then
            LC.close_key("chapter", "release:" .. tostring(reason))
            LC.close_key("book", "release:" .. tostring(reason))
        end
        local had_book = SHARED.session:get("book") ~= nil
        self._comic_open_ctx = nil
        guard(function() ComicPlate.close("release") end)
        -- 内重开书会继续被当成「换章中」。 递增 _chapter_turning_gen 同时让兜底定时器失效。
        if SHARED.tasks:get("_chapter_turning") then
            SHARED.tasks:set("chapter_turn", "_chapter_turning_gen", (tonumber(SHARED.tasks:get("_chapter_turning_gen")) or 0) + 1)
        end
        SHARED.session:clear(reason)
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
        if SHARED.session:get("reloading") then return end
        Timer.cancel("quick.footer_guard")
        -- 结算本次阅读会话（阅读记录），跳章切换文档时也会走这里，之后由 onReaderReady 重新计时
        if SHARED.session:get("read_start") and SHARED.session:get("book") then
            local elapsed = os.time() - SHARED.session:get("read_start")
            SHARED.session:set("read_start", nil)
            if elapsed > 0 and elapsed < 12 * 3600 then
                local stat_name = SHARED.session:get("book").title or SHARED.session:get("book").name
                if type(stat_name) == "string" and stat_name:match("^%x+$") and #stat_name >= 12 then
                    stat_name = nil
                end
                if stat_name and stat_name ~= "" then
                    guard(function() ReadingStats.record(stat_name, elapsed) end)
                end
            end
        end
        if SHARED.runtime:get("panel") then
            local panel = SHARED.runtime:get("panel")
            SHARED.runtime:set("panel", nil)
            Repaint.close(panel)   -- 0.6.133：整屏压暗层，纯关闭需 full
        end
        -- 文档路径：优先当前阅读器的 ui.document，其次插件实例快照的 self.document。 self.document
        -- 是插件实例创建时传入的快照，reloadDocument 之后它会指向 已关闭的旧对象；只认它会让下面的清理（open_path / txt_path / 首页时钟）全部失效。
        local doc = Context.current(self) and Context.current(self).document
        local path = (doc and doc.file) or (self.document and self.document.file)
        -- 恢复被 _applyReaderFooter 改写的底栏定制（只影响本实例，不动全局设置）
        SHARED.services.reader_footer._restoreReaderFooter(self)
        if not path then return end
        if SHARED.session:get("open_path") == path then
            SHARED.session:set("open_path", nil)
        end
        if SHARED.runtime:get("ui") and SHARED.runtime:get("ui").document and SHARED.runtime:get("ui").document.file == path then
            Context.clear_ui(SHARED.runtime:get("ui"))
        end
        local closing_comic = SHARED.session:get("is_comic") and true or false
        if SHARED.session:get("txt_path") == path then
            Plog.dlog("close_book", "file=%s chapter=%s/%s switching=%s read=%ss",
                tostring(path:match("[^/\\]+$") or path), tostring(SHARED.session:get("index")),
                tostring(SHARED.session:get("chapters") and #SHARED.session:get("chapters")),
                tostring(SHARED.tasks:get("doc_switching") or false),
                tostring(SHARED.session:get("read_start") and (os.time() - SHARED.session:get("read_start")) or 0))
            -- 退出同步：关书时把当前章上传到云端。放在清空 SHARED.session.index 之前， 失败静默（后端刚判定不可达时直接跳过，不让关书卡在网络超时上）。
            SHARED.services.book_settings.uploadProgressOnExit(self)
            -- 保证返回书架/首页时刚打开的书排在第一位。
            if not SHARED.tasks:get("doc_switching") then api._commitReadProgress(self) end
            SHARED.session:set("txt_path", nil)
            SHARED.session:set("txt_size", nil)
            -- —— 换话时旧文档先关，而新文档的 onReaderReady 会按 .cbz 后缀自己复原；清掉反而让新话丢掉漫画状态。
            if not SHARED.tasks:get("doc_switching") then
SHARED.session:set("is_comic", nil); SHARED.session:set("comic_layout", nil)
            end
            restoreEndPopup()
            if BG.job and BG.job.path == path then stopBg("closed book") end
            -- 跳章（doc_switching=true）也走 onCloseDocument，必须排除，否则会把刚 预缓存的章节清掉，导致来回翻章反复联网。
            -- 记下本书最近使用时间（额度回收按它排序）； 2) 裁掉「上次读到位置 ±window」以外的旧分片，占用有上限； 3) 排一次空闲额度回收（正在看书就跳过，回书架才跑）。
            -- 目录灰底的语义也随之变成「本机已有这一章」，不再靠删缓存对齐样式。
            if not SHARED.tasks:get("doc_switching") and SHARED.session:get("book") then
                -- isSubProcessDone 轮询、从不收尾，切话多了就留一堆僵尸）； · 顺手删掉 .part 残片，避免被下次的 junk 清理当成半成品。
                -- 跳章/换话（doc_switching）不清：同一条队列要继续给新话打前站。
                guard(function() SHARED.hooks:call("cancelComicPrefetch", "close_book") end)
                local cc = self.chapter_cache
                -- 位置取「正在读的那一章」：index 是当前章，doc_first 是本次 拼进 TXT 的第一章（两者一般相同，取不到就跳过裁剪，别乱删）。
                local idx = tonumber(SHARED.session:get("index")) or tonumber(SHARED.session:get("doc_first"))
                if cc then
                    guard(function() cc:touch(SHARED.session:get("book")) end)
                    if idx then
                        guard(function()
                            cc:trimBook(SHARED.session:get("book"), idx,
                                tonumber(SHARED.services.settings_log.getSetting(self, "chapter_cache_window", 20)) or 20)
                        end)
                    end
                    guard(function()
                        local ttl_days = tonumber(SHARED.services.settings_log.getSetting(self, "chapter_ttl_days", 30)) or 30
                        local ttl_sec = ttl_days > 0 and (ttl_days * 86400) or 0
                        cc:gcSoon(tonumber(SHARED.services.settings_log.getSetting(self, "chapter_cache_mb", 64)) or 64, nil, ttl_sec)
                    end)
                    local cov = self.cover_cache
                    if cov and cov.trim then
                        guard(function() cov:trim(32) end)
                    end
                    if SHARED.session:get("is_comic") then
                        guard(function() SHARED.services.comic_open.trimCache(self, SHARED.session:get("book"), idx, true) end)
                    end
                end
            end
        end
        -- xread_books 清了，但 DocCache 仍攥着几十 MB。只在真正退出 漫画（非换话）时清，避免把刚打开的新一话缓存也清掉。
        if closing_comic and not SHARED.tasks:get("doc_switching") then
            local cleared = guard(function()
                require("document/doccache"):clear()
                collectgarbage("collect")
                collectgarbage("collect")
            end)
            Plog.dlog("close_book", "doccache_clear ok=%s", tostring(cleared))
        end
        if not SHARED.tasks:get("doc_switching") then
            api.releaseReadingState(self, "close_book", true)
        end
    end
    local function _endBookWaitToast(self)
        local now = os.time()
        if (self._end_wait_toast_at or 0) >= now then return end
        self._end_wait_toast_at = now
        local unit = SHARED.session:get("is_comic") and _("话") or _("章")
        guard(function() MessageBox.toast(T(_("正在加载下一%1…"), unit), 2.5) end)
    end
    -- 读到本批末尾：若磁盘上已经追加了新章节，就热加载让用户接着往下翻
    function XRead:onEndOfBook()
        local doc = Context.current(self).document
        if not doc or not doc.file then return end
        local path = doc.file
        if SHARED.session:get("txt_path") ~= path then return end
        -- 读到末尾前再兜一次：任何路径把 end_document_action 恢复成别的值时， KOReader 会在最后一页执行原生结束动作（打开文件管理器/下一本），
        -- 真机表现就是连续翻页突然闪回书架。
        disableEndPopup()
        -- 真机表现就是「读完最后一页卡住、按钮没反应」。
        if SHARED.session:get("reloading") then
            Plog.dlog("end_of_book", "wait_reloading")
            return true
        end
        local size = fileSize(path)
        logger.dbg("xread EndOfBook", path, "size", tostring(size), "loaded", tostring(SHARED.session:get("txt_size")))
        -- 762ms（crengine 重解析整份文档 + 重排版）；按批开新文档 在 perf_boundary 里只有 38.4ms，且文档始终只装一批，内存更稳。
        if SHARED.tasks:get("_chapter_turning") then
            Plog.dlog("end_of_book", "wait_turning reason=%s file=%s",
                tostring(SHARED.tasks:get("_chapter_turn_reason")),
                tostring(tostring(path):match("[^/\\]+$")))
            _endBookWaitToast(self)
            return true
        end
        local last_ch = math.max(tonumber(SHARED.session:get("doc_last")) or 0, tonumber(SHARED.session:get("index")) or 0)
        local total_ch = type(SHARED.session:get("chapters")) == "table" and #SHARED.session:get("chapters") or 0
        Plog.dlog("end_of_book", "doc_last=%s total=%s comic=%s size=%s",
            tostring(SHARED.session:get("doc_last")), tostring(total_ch),
            tostring(SHARED.session:get("is_comic") or false), tostring(size))
        local next_readable = (total_ch > 0 and last_ch < total_ch)
            and XUtil.resolveReadableIndex(SHARED.session:get("chapters"), last_ch + 1, 1) or nil
        if next_readable then
            local target = next_readable
            local pend_path = SHARED.tasks:get("_end_turn_path")
            local pend_target = tonumber(SHARED.tasks:get("_end_turn_target"))
            local pend_at = tonumber(SHARED.tasks:get("_end_turn_at")) or 0
            if pend_path == path and pend_target == tonumber(target)
                and SHARED.tasks:get("_chapter_turning")
                and (os.time() - pend_at) < END_TURN_DEDUPE_SEC then
                Plog.dlog("end_of_book", "dedupe_pending target=%s age=%ds",
                    tostring(target), os.time() - pend_at)
                _endBookWaitToast(self)
                return true
            end
            SHARED.tasks:set("chapter_turn", "_end_turn_path", path); SHARED.tasks:set("chapter_turn", "_end_turn_target", target); SHARED.tasks:set("chapter_turn", "_end_turn_at", os.time())
            -- 增量加载不依赖当前 HTML 是否已变大；txt_size 只用于刷新时判断旧文档。
            if SHARED.session:get("txt_size") and size > SHARED.session:get("txt_size") + 512 then
                SHARED.session:set("txt_size", size)
            end
            _beginChapterTurn("end_of_book")   -- 0.6.132：闭环，onReaderReady 解锁
            if Autotest.enabled() then
                Autotest.logf("end_of_book incremental from=%s to=%s total=%s",
                    tostring(last_ch), tostring(target), tostring(total_ch))
            end
            Plog.dlogd("end_of_book", "incremental_open from=%d to=%d bytes=%d",
                last_ch, target, tonumber(size) or 0)
            Timer.next_tick(function()
                SHARED.services.backend.runQuiet(self, function()
                    SHARED.services.prefetch._openChapterPrefetched(self, SHARED.session:get("book"), SHARED.session:get("chapters"), target, nil, "start")
                end)
            end, Timer.app_scope())
            return true
        end
        -- 要重解析全文 + 重排版），而且它先把 doc_last 推到 file_last 再重载， 重载一旦被打断（连点/换书/触摸抑制窗口），账本就超前，后面换算必然越界。
        -- 现在改成三级： ① 尾部章节在目录里可寻址 → 走和正常续章同一条「按批增量」路径（实测 38ms 级） ② 不可寻址但文件确实变长 → 才整份热重载，且失败回滚账本 ③
        -- 文件没变长 / 没有新增章 → 什么都不做（避免无意义重解析）
        if SHARED.session:get("txt_size") and size > SHARED.session:get("txt_size") + 512 then
            -- 不恢复，下一次末章判断 size > txt_size + 512 恒为假，尾部章节永远不重试。
            local prev_txt_size = SHARED.session:get("txt_size")
            local doc_end = tonumber(SHARED.session:get("doc_last")) or 0
            local file_end = tonumber(SHARED.session:get("file_last")) or 0
            local plan = endOfBookTailPlan(doc_end, file_end, total_ch, SHARED.session:get("chapters"))
            if Autotest.enabled() then
                Autotest.logf("end_of_book plan=%s doc=%s file=%s total=%s",
                    plan, tostring(doc_end), tostring(file_end), tostring(total_ch))
            end
            if plan == "incremental" then
                local tail = XUtil.resolveReadableIndex(SHARED.session:get("chapters"), doc_end + 1, 1)
                if tail then
                    SHARED.tasks:set("chapter_turn", "_end_turn_path", path); SHARED.tasks:set("chapter_turn", "_end_turn_target", tail); SHARED.tasks:set("chapter_turn", "_end_turn_at", os.time())
                    _beginChapterTurn("end_of_book_tail")
                    Plog.dlog("end_of_book", "tail_incremental from=%s to=%s files=%s..%s",
                        tostring(doc_end), tostring(tail), tostring(doc_end), tostring(file_end))
                    Timer.next_tick(function()
                        SHARED.services.backend.runQuiet(self, function()
                            SHARED.services.prefetch._openChapterPrefetched(self, SHARED.session:get("book"), SHARED.session:get("chapters"), tail, nil, "start")
                        end)
                    end, Timer.app_scope())
                    return true
                end
            end
            if plan == "reload" then
                -- ② 尾部不可寻址（目录比文件短/目录已过期）：整份重载是唯一能补全末章的办法。
                -- reload 的本来就是同一个 path， 失败时旧文档还挂着，判断恒真，回滚永远不执行；txt_size 也早就被改掉。
                local prev_doc = SHARED.session:get("doc_last")
                SHARED.session:set("doc_last", file_end)
                Timer.next_tick(function()
                    local t0 = os.clock()
                    local committed = false
                    local function commit()
                        if committed then return end
                        committed = true
                        SHARED.session:set("txt_size", size)
                    end
                    hotReload(Context.current(self), path, commit)
                    -- on_ok 可能在 reloadDocument 内同步触发，也可能稍晚（ReaderReady）； 1.5s 后还没提交就认定失败：doc_last 和
                    -- txt_size 一起还原， 保证下一次末章事件还能重新判定、重新 reload。
                    Timer.fire("quick.close", 1.5, function()
                        if committed then
                            if self.dlogd then
                                Plog.dlogd("end_of_book", "hot_reload cost=%.3fs bytes=%d chapters=%d..%d",
                                    os.clock() - t0, tonumber(size) or 0,
                                    tonumber(SHARED.session:get("doc_first")) or 0, tonumber(SHARED.session:get("doc_last")) or 0)
                            end
                            return
                        end
                        SHARED.session:set("doc_last", prev_doc)
                        SHARED.session:set("txt_size", prev_txt_size)
                        Plog.dlog("end_of_book", "reload_failed_rollback doc=%s txt=%s",
                            tostring(prev_doc), tostring(prev_txt_size))
                    end, Timer.app_scope())
                end, Timer.app_scope())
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
            Timer.next_tick(function()
                guard(function()
                    SHARED.services.feedback.showInfo(self, _("已到本书最后一章"))
                end)
            end, Timer.app_scope())
        end
        logger.info("xread end of book, no more chunks; swallow end action")
        return true
    end
    -- 返回书架：先退出书籍，回到文件管理器，再把书架弹出来
    -- 返回书架：先退出书籍，回到文件管理器，再把书架弹出来
    api._commitReadProgress = function(self)
        if not SHARED.session:get("book") or SHARED.tasks:get("doc_switching") then return nil end
        local idx = tonumber(SHARED.session:get("index")) or 1
        local ui = Context.current(self)
        if ui and ui.document and type(SHARED.session:get("chapters")) == "table" and #SHARED.session:get("chapters") > 0 then
            local pageno
            guard(function()
                pageno = ui.document.getCurrentPage and ui.document:getCurrentPage()
            end)
            if pageno then
                local pos = pageChapterIndex(ui, pageno, SHARED.session:get("chapters"),
                    SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
                if tonumber(pos) and tonumber(pos) >= 1 then idx = tonumber(pos) end
            end
        end
        if idx < 1 then idx = 1 end
        SHARED.session:set("index", idx)
        local url = tostring(SHARED.session:get("book").bookUrl or SHARED.session:get("book").name or "")
        if url ~= "" and self.meta_cache then
            local chapters = SHARED.session:get("chapters")
            guard(function()
                self.meta_cache:updateShelfProgress(url, idx - 1, os.time(), chapters)
            end)
        end
        local bk = SHARED.session:get("book")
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
    -- ReaderUI 关书后需要原生文件管理器作为底衬；它入窗不带刷新，同一 tick 会被上层书架/首页盖住。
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
    api.closeBookToShelf = function(self)
        -- 验收标记：仅供 tests/ 判定返回书架链路是否执行（生产环境不输出）
        if Autotest.enabled() then
            Autotest.log("close_book_to_shelf done")
        end
        self._comic_open_ctx = nil
        _clearDocSwitching("shelf")
        api._commitReadProgress(self)
        local ui = Context.current(self)
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        Timer.next_tick(function()
            local doc_file
            if ui and ui.document then
                doc_file = ui.document.file
                if ui.onClose then
                    guard(function() ui:onClose(false) end)
                elseif ui.onHome then
                    guard(function() ui:onHome() end)
                end
            end
            ensureFileManagerBase(ui, doc_file)
            local fm = SHARED.runtime:get("fm")
            if fm and fm.openShelf then
                guard(function() local open = fm.openShelf; open(fm) end)
            else
                guard(function() SHARED.services.shelf.openShelf(self) end)
            end
        end, Timer.app_scope())
    end
    api.closeBookToHome = function(self, direct)
        if not direct and SHARED.runtime:get("shelf_view") and not SHARED.runtime:get("shelf_view")._miu_closed
            and UIManager:isWidgetShown(SHARED.runtime:get("shelf_view")) then
            Plog.dlog("home_return", "skip_home book_from_shelf=1")
            return api.closeBookToShelf(self)
        end
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        self._comic_open_ctx = nil
        local function do_return_home()
            local ui = Context.current(self)
            SHARED.services.home_ticker.stopHomeTicker(self)
            local home_before = (SHARED.services.home.liveView and SHARED.services.home.liveView(self))
                or self._home_view
            local home_before_shown = home_before and not home_before._miu_closed
                and UIManager:isWidgetShown(home_before) or false
            _clearDocSwitching("home")
            api._commitReadProgress(self)
            local reuse_home = direct == true and home_before_shown and true or false
            local view, home_ready
            if reuse_home then
                view = home_before
                home_ready = true
                self._home_view = view
                SHARED.runtime:set("home_view", view)
            else
                local prev_skip = self._home_skip_skeleton
                self._home_skip_skeleton = true
                local ok_home = guard(function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
                self._home_skip_skeleton = prev_skip
                if not ok_home then
                    Plog.dlogw("home_return", "build_failed_direct=%s", tostring(direct == true))
                end
                view = self._home_view
                home_ready = view and not view._miu_closed and UIManager:isWidgetShown(view)
            end
            local skeleton_layer = self._home_skeleton_pending and true or false
            local close_mode = "onHome"
            local doc_file = nil
            if ui and ui.document then
                doc_file = ui.document.file
                if (home_ready or skeleton_layer) and ui.onClose then
                    close_mode = "onClose"
                    ui:onClose(false)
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
                local fm_base, fm_shown, fm_action = ensureFileManagerBase(ui, doc_file)
                local reader_live = false
                guard(function()
                    local ReaderUI = require("apps/reader/readerui")
                    reader_live = ReaderUI and ReaderUI.instance ~= nil or false
                end)
                Plog.dlog("home_return", "base_ui fm=%s fm_shown=%s action=%s reader=%s",
                    tostring(fm_base ~= nil), tostring(fm_shown == true),
                    tostring(fm_action or "?"), tostring(reader_live))
                local raised = false
                guard(function() raised = view:raise_window(reuse_home == true) end)
                if not raised then
                    local FM = nil
                    guard(function() FM = require("apps/filemanager/filemanager") end)
                    if FM and FM.instance and UIManager:isWidgetShown(FM.instance) then
                        guard(function() Repaint.close(FM.instance) end)
                    end
                end
                if not UIManager:isWidgetShown(view) then
                    guard(function() UIManager:show(view) end)
                end
                if reuse_home then
                    local returned; guard(function() returned = SHARED.services.home.refreshHomeOnReturn(self, view, self._home_shelf_page or 1) end); if returned and returned ~= view and not returned._miu_closed then view = returned; self._home_view = view; SHARED.runtime:set("home_view", view) end
                    guard(function() SHARED.services.home_ticker.startHomeTicker(self, view) end)
                    local mode = Repaint.home_transition_mode()
                    Repaint.home_set_dirty(view, nil, mode)
                    logger.info("[XRead][HomePaint] mode=" .. mode .. " reuse=true rebuilt=true" .. " cards=" .. tostring(#(view.opts and view.opts.shelf_books or {})) .. " actions=" .. tostring(#(view.opts and view.opts.home_actions or {})) .. " sw=" .. tostring(view.dimen and view.dimen.w) .. " sh=" .. tostring(view.dimen and view.dimen.h) .. " stack=" .. tostring(#(UIManager._window_stack or {})))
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
            if direct and not reuse_home then
                Err.safe("ui", "home_return.commit", nil,
                    function() Repaint.commit() end)
            end
        end
        if direct then
            do_return_home()
        else
            Timer.next_tick(do_return_home, Timer.app_scope())
        end
    end
end
return M
