-- xread.koplugin/xread/book_cache.lua
-- 书架侧的书本操作：从后端移除书籍、整本预缓存（含人工中止）、漫画下载并打包 CBZ。
--
-- 从 main.lua 拆出（Batch 2），方法仍挂在同一个 XRead 类上。
local Autotest = require("xread.autotest")
local UIManager = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local Trapper = require("ui/trapper")
local Screen = require("device").screen
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local ffiutil = require("ffi/util")
local BookExport = require("xread.book_export")
local ProgressToast = require("xread.progress_toast")
local MessageBox = require("xread.message_box")
-- 0.6.138：漫画包的「第几页 ↔ 第几话」映射（CBZ 没有 TOC）
local ComicLayout = require("xread.comic_layout")

local M = {}

function M.install(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BOOK_DIR = env.BOOK_DIR
    local bookCacheStem = env.bookCacheStem
    local removeBookCacheFiles = env.removeBookCacheFiles
    local fileSize = env.fileSize
    local readable_error = env.readable_error
    local readable_error_parts = env.readable_error_parts
    local reapSubProcess = env.reapSubProcess

    -- ---------- 移除书籍（从后端书架删除） ----------
    -- 真正执行删除：后端 deleteBook + 本地章节/目录缓存清理 + 刷新书架缓存
    function XRead:_confirmRemoveBook(book)
        MessageBox.confirm{
            title = _("删除书籍"),
            msg = T(_("移除「%1」？"), book.name or ""),
            note = _("服务器书架与本地缓存都会删除，无法撤销。"),
            ok_text = _("移除"),
            callback = function(ok)
                if not ok then return end
                self:_doRemoveBook(book)
            end,
        }
    end
    -- 删除的实际执行体（确认框之后走这里；自动用例也直接调它）
    function XRead:_doRemoveBook(book)
                self:runQuiet(function()
                    local del_ok = self.client:deleteBook(book)
                    if Autotest.enabled() then
                        Autotest.logf("shelf_book_removed name=%s ok=%s",
                            tostring(book.name or ""), tostring(del_ok == true))
                        Autotest.flush()
                    end
                    if del_ok then
                        -- 清本地：章节分片目录 + 目录缓存 + 整本缓存文件 + 封面缓存
                        pcall(function()
                            local util = require("util")
                            local dir = self.chapter_cache:dirFor(book)
                            if lfs.attributes(dir, "mode") == "directory" then util.purgeDir(dir) end
                            self.meta_cache:removeChapters(book)
                            removeBookCacheFiles(book)
                            if self.cover_cache and self.cover_cache.removeBook then
                                self.cover_cache:removeBook(book)
                            end
                        end)
                        -- 先本地摘掉：即使随后拉书架失败（离线/超时），
                        -- 首页和书架也不会继续残留这本书
                        pcall(function() self.meta_cache:removeShelfBook(book) end)
                        -- 再拉一次最新书架，确认服务端状态
                        local fresh
                        local ok_fresh, res = pcall(function() return self.client:getBookshelf() end)
                        if ok_fresh and type(res) == "table" and #res > 0 then
                            fresh = res
                            pcall(function() self.meta_cache:putShelf(res) end)
                        end
                        -- 最后重建当前可见的界面：原来只写了缓存文件，
                        -- 屏幕上的图层还是旧的，用户看到「删了书还在」。
                        pcall(function() self:_refreshShelvesAfterRemove(book, fresh) end)
                    else
                        self:showInfo(_("移除失败"))
                    end
                end)
    end
    --- 删除一本书后重建当前可见的书架 / 首页。
    -- @param book        被删的书（用于兜底过滤）
    -- @param fresh_books 删除后重新拉到的书架（可能为 nil：网络失败时用本地缓存）
    function XRead:_refreshShelvesAfterRemove(book, fresh_books)
        local books = fresh_books
        if type(books) ~= "table" then
            books = self.meta_cache:getShelf(nil) or {}
        end
        -- 兜底再过滤一次：缓存里万一还留着同一本，也别画出来
        local want = tostring(book and book.bookUrl or "")
        local kept = {}
        for _i, b in ipairs(books) do
            if want == "" or tostring(b.bookUrl or "") ~= want then kept[#kept + 1] = b end
        end
        books = kept
        if Autotest.enabled() then
            Autotest.logf("shelf_refresh_after_remove name=%s left=%d",
                tostring(book and book.name or ""), #books)
            Autotest.flush()
        end
        local shelf = self._shelf_view
        if shelf and not shelf._miu_closed then
            -- 全屏书架在栈里且盖着首页：只重建书架，首页等返回时再重建
            if #books > 0 then
                self:showBookshelf(self._shelf_page or 1, books)
            else
                pcall(function() UIManager:close(shelf) end)
                self._shelf_view, SHARED.shelf_view = nil, nil
                self:showHome(self._home_shelf_page or 1)
            end
            return
        end
        if self._home_view and not self._home_view._miu_closed then
            self._home_refresh_at = 0
            if type(self._rebuildHomeNow) == "function" then
                pcall(function() self:_rebuildHomeNow() end)
            else
                pcall(function() self:_refreshHomeIfOpen() end)
            end
        end
    end
    -- 正文「下载」：把整本书导出为 EPUB 到 Kindle/KOReader 本地文档目录。
    -- 后端无整本下载接口，按目录逐章 getBookContent；优先用本地章节缓存， networked 拉取带重试。
    function XRead:downloadBookToDevice(book)
        if not book then
            self:showInfo(_("没有可下载的书"))
            return
        end
        -- 已经导出过：确认框改成「覆盖」。
        -- 不再向用户展示本机文件系统路径（Kindle 上是 /mnt/us/documents/xread/…，
        -- 又长又没用）——只说「本机文档目录」/「旧文件」，路径留在日志里。
        local existing
        pcall(function() existing = BookExport:exportPath(book) end)
        local exists = existing and lfs.attributes(existing, "mode") == "file"
        local msg, note
        if exists then
            msg = T(_("重新导出「%1」会覆盖旧文件？"), tostring(book.name or ""))
            note = _("本机那份会被替换，逐章拉取需要一会儿。")
        else
            msg = T(_("把「%1」导出成 EPUB？"), tostring(book.name or ""))
            note = _("导出到本机文档目录，逐章拉取需要一会儿。")
        end
        MessageBox.confirm{
            title = _("下载书籍"),
            msg = msg,
            note = note,
            ok_text = exists and _("覆盖") or _("下载"),
            callback = function(ok)
                if ok then self:_doDownloadBook(book) end
            end,
        }
    end

    function XRead:_doDownloadBook(book)
        -- 导出的网络 + 打包全部在 fork 出的子进程里做，主进程只轮询进度文件。
        -- 原实现逐章同步请求跑在 UI 线程（每章一个 12s 超时），几千章要跑很久，
        -- 期间界面完全无响应；失败章节还被写成「（本章获取失败）」后仍提示"下载完成"。
        Trapper:wrap(function()
            -- 取目录这一次请求仍在 UI 线程（本地缓存命中时是 0 网络）。
            -- 原来这里弹一个系统 Trapper:info「正在准备目录…」，样式与统一卡片不一致，
            -- 且紧接着就会进下面的 ProgressToast 进度卡，中间的横幅只会闪一下造成观感割裂；
            -- 直接由统一进度卡接管（见下方 ProgressToast.show），不再单独提示。
            local ok_chapters, chapters = pcall(function()
                local cached = self.meta_cache:getChapters(book)
                if type(cached) == "table" and #cached > 0 then return cached end
                return self.client:getChapterList(book)
            end)
            if not ok_chapters or type(chapters) ~= "table" or #chapters == 0 then
                Trapper:clear()
                self:showInfo{ title = _("下载失败"), msg = _("无法获取目录") }
                return
            end
            local total = #chapters
            local stem = bookCacheStem(book)
            local prog_file = BOOK_DIR .. "/" .. stem .. ".exportprog"
            local res_file = BOOK_DIR .. "/" .. stem .. ".exportres"
            pcall(os.remove, prog_file)
            pcall(os.remove, res_file)
            local client, cache = self.client, self.chapter_cache

            local function writeProg(done, state)
                local f = io.open(prog_file .. ".tmp", "w")
                if not f then return end
                f:write(string.format("done=%d total=%d state=%s", done, total, state))
                f:close()
                pcall(os.rename, prog_file .. ".tmp", prog_file)
            end

            local function writeResult(tag, payload)
                local f = io.open(res_file .. ".tmp", "w")
                if not f then return end
                f:write(tostring(tag) .. "\n" .. tostring(payload or "") .. "\n")
                f:close()
                pcall(os.rename, res_file .. ".tmp", res_file)
            end
            writeProg(0, "run")
            local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()

                local function getContent(i, ch)
                    local cached = cache:get(book, i)
                    if cached and cached ~= "" then return cached end
                    local ok, text = pcall(function() return client:getBookContent(ch, book) end)
                    if ok and type(text) == "string" and text ~= "" then
                        pcall(function() cache:put(book, i, text) end)
                        return text
                    end
                    return nil       -- nil = 该章失败，由 book_export 统计并计入门槛
                end
                -- 多返回值用表接：createEpub -> path, err, stats
                local r = { pcall(BookExport.createEpub, BookExport, book, chapters, getContent,
                    function(done) writeProg(done, "run") end) }
                if r[1] and r[2] then
                    writeResult("ok", r[2])
                elseif r[1] then
                    writeResult("err", r[3])
                else
                    writeResult("err", r[2])
                end
                writeProg(total, "end")
            end, false)
            if not (ok_fork and pid) then
                logger.warn("xread export fork failed:", tostring(pid))
                Trapper:clear()
                pcall(os.remove, prog_file)
                self:showInfo{ title = _("下载失败"), msg = _("当前环境不支持后台任务") }
                return
            end
            -- 先关掉上面那条「正在准备目录…」：Trapper:clear() 会把它从窗口栈上摘掉，
            -- 否则它会一直压在进度框上面（看着像进度框没出来、旧的提示一直不消失）。
            Trapper:clear()
            -- 进度框：只建一次，文字原地刷新（见 xread/progress_toast.lua 里的说明）。
            -- 原来是每轮 Trapper:info(nil) —— 它会新建一个空文字 InfoMessage，
            -- 真机上就是「进度框不停闪 + 反复出现空框」。
            ProgressToast.show(ProgressToast.hint(T(_("正在下载 %1%（%2/%3）"),
                "0", "0", tostring(total))), { buttons = true, wait_button = true })
            local deadline = os.time() + math.max(180, total * 30)
            local last_done, last_t = -1, 0
            local user_aborted = false
            while os.time() < deadline do
                local text = ""
                local pf = io.open(prog_file, "r")
                if pf then
                    text = pf:read("*a") or ""
                    pf:close()
                end
                local state = text:match("state=(%w+)")
                local done = tonumber(text:match("done=(%d+)")) or 0
                if state == "end" then break end
                local now = os.time()
                local go_on
                if done ~= last_done and (now - last_t >= 1 or done >= total) then
                    last_done, last_t = done, now
                    go_on = ProgressToast.update(ProgressToast.hint(T(_("正在下载 %1%（%2/%3）"),
                        tostring(math.floor(done / total * 100)), tostring(done), tostring(total))))
                else
                    go_on = ProgressToast.update(nil)   -- 保持提示，仅让出一次时间片
                end
                -- 用户点了进度框：不再等下去（子进程会自己跑完，不阻塞界面）
                if go_on == false then
                    user_aborted = true
                    break
                end
            end
            ProgressToast.close()
            Trapper:clear()
            -- 轮询已结束：回收子进程。中止或超时时先杀掉，否则它会在后台把整本书
            -- 继续写完（界面提示「已取消」但导出文件照样生成）。
            reapSubProcess(pid, user_aborted or os.time() >= deadline)
            if user_aborted then
                -- 用户主动中止：子进程可能还在写，清掉进度文件，不要误报「下载失败」
                pcall(os.remove, prog_file)
                pcall(os.remove, res_file)
                self:toast(_("已取消下载"), 2)
                return
            end
            local tag, payload = "err", _("子进程未返回结果")
            local rf = io.open(res_file, "r")
            if rf then
                local all = rf:read("*a") or ""
                rf:close()
                tag = all:match("^(%a+)") or "err"
                payload = all:match("^%a+\n(.-)\n*$") or ""
            end
            pcall(os.remove, prog_file)
            pcall(os.remove, res_file)
            if tag ~= "ok" or payload == "" then
                -- 失败原因经 readable_error 清洗：去掉可能残留的路径 / URL / lua 行号
                self:showInfo{ title = _("下载失败"), msg = readable_error(payload) }
                return
            end
            local size = fileSize(payload)
            -- 顺手把封面存到 EPUB 旁边：本地书架（含离线）就能显示和「我的书架」一样的封面
            pcall(function() self:saveLocalCover(book, payload) end)
            -- 结果反馈走轻量 toast，不打断阅读；且只说书名/章节/大小，
            -- 不把本机路径（payload）展示给用户——路径留在日志里。
            if Autotest.enabled() then
                Autotest.logf("download_done path=%s", tostring(payload))
            end
            self:toast(T(_("「%1」下载完成 · 共 %2 章 · %3 · 可在 KOReader 文件管理器打开"),
                tostring(book.name or ""), tostring(total),
                tostring(size) .. " B"), 3.5)
        end)
    end
    -- 正文里的「删除」直接删当前书；没有传入书时才列书单供选择
    function XRead:removeBookFlow(book)
        if book then
            if Autotest.enabled() then
                Autotest.logf("remove_flow_requested name=%s",
                    tostring(book.name or ""))
                Autotest.flush()
            end
            self:_confirmRemoveBook(book)
            return
        end
        local ok, books = pcall(function() return self.client:getBookshelf() end)
        if not ok or type(books) ~= "table" or #books == 0 then
            self:showInfo(_("书架为空或获取失败"))
            return
        end
        local items = {}
        for _i, b in ipairs(books) do
            items[#items + 1] = {
                text = (b.name or "?") .. "　" .. (b.author or ""),
                callback = function() self:_confirmRemoveBook(b) end,
            }
        end
        UIManager:show(Menu:new{
            title = _("选择要移除的书"),
            item_table = items,
            width = Screen:getWidth(),
            height = Screen:getHeight(),
        })
    end

    -- ---------- 整本预缓存（后端） ----------

    function XRead:chooseBookToCache()
        local books = self.client:getBookshelf()
        if #books == 0 then self:showInfo(_("书架为空")); return end
        local items = {}
        for _i, book in ipairs(books) do
            items[#items + 1] = {
                text = (book.name or "?") .. "　" .. (book.author or ""),
                callback = function()
                    if Autotest.enabled() then
                        Autotest.log("cache_confirm ok=缓存")
                    end
                    MessageBox.confirm{
                        title = _("缓存书籍"),
                        msg = T(_("让服务器缓存「%1」？"), book.name or ""),
                        note = _("缓存后阅读秒开，失败会提示。"),
                        ok_text = _("缓存"),
                        callback = function(ok)
                            if ok then self:doCacheBook(book) end
                        end,
                    }
                end,
            }
        end
        UIManager:show(Menu:new{
            title = _("选择要缓存的书"),
            item_table = items,
            width = Screen:getWidth(),
            height = Screen:getHeight(),
        })
    end

    function XRead:doCacheBook(book, count)
        -- 未设置缓存章节数（50/100/全部 全取消）= 不缓存，先提示去首页设置
        local wanted = tonumber(count)
        if wanted == nil then wanted = self:cacheDepthCount() end
        if wanted == nil then
            MessageBox.show{
                msg = _("请设置服务器预缓存章节数"),
                note = _("到首页「设置」里选择缓存深度后再试。"),
                sticky = true,
                dismissable = false,
                buttons = { { text = _("知道了") } },
            }
            return
        end
        -- 整本缓存是一条 SSE 长连接，几千章要跑几分钟。原来在 UI 线程同步跑，
        -- 这段时间界面完全无响应、无进度、不可取消，用户只能强杀 KOReader。
        -- 改成：子进程消费 SSE 并写进度文件，主进程轮询显示进度（网络不再占 UI 线程）。
        -- 0.6.138 全流程日志：整本缓存到服务器（起点）
        self:dlog("cache_book", "begin book=%s count=%d", tostring(book and book.name), wanted)
        Trapper:wrap(function()
            local opts = {
                count = wanted,   -- 0 = 全部章节
                concurrentCount = 8,
                refresh = 0,
            }
            local stem = bookCacheStem(book)
            local prog_file = BOOK_DIR .. "/" .. stem .. ".sseprog"
            local err_file = prog_file .. ".err"
            pcall(os.remove, prog_file)
            pcall(os.remove, err_file)
            local client = self.client

            local function writeProg(info, done)
                local f = io.open(prog_file .. ".tmp", "w")
                if not f then return end
                f:write(string.format("cached=%d ok=%d fail=%d state=%s",
                    info.cachedCount or 0, info.successCount or 0, info.failedCount or 0,
                    done and "end" or "run"))
                f:close()
                pcall(os.rename, prog_file .. ".tmp", prog_file)
            end
            writeProg({}, false)
            local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
                local last = {}
                local ok_req, req_err = pcall(function()
                    client:cacheBookSSE(book, opts, function(info)
                        last = info
                        if info.isEnd then
                            logger.info("xread cache book done", tostring(info.cachedCount),
                                tostring(info.successCount), tostring(info.failedCount))
                        end
                        writeProg(info, info.isEnd)
                    end)
                end)
                if not ok_req then
                    local f = io.open(err_file, "w")
                    if f then
                        f:write(tostring(req_err))
                        f:close()
                    end
                end
                writeProg(last, true)
            end, false)
            if not (ok_fork and pid) then
                Trapper:clear()
                pcall(os.remove, prog_file)
                self:showInfo{ title = _("缓存失败"), msg = _("当前环境不支持后台任务") }
                return
            end
            -- 主进程只轮询进度，不持有任何网络连接
            local deadline = os.time() + 3 * 3600
            -- 清掉「正在连接…」一类的残留提示，再显示进度框
            Trapper:clear()
            -- 进度框：只建一次，文字原地刷新（避免每轮新建空 InfoMessage 导致闪屏）
            ProgressToast.show(ProgressToast.hint(T(_("正在缓存到服务器：已处理 %1 章"), "0")),
                { buttons = true })
            local last_cached, last_t = -1, 0
            local user_aborted = false
            while os.time() < deadline do
                local text = ""
                local pf = io.open(prog_file, "r")
                if pf then
                    text = pf:read("*a") or ""
                    pf:close()
                end
                local state = text:match("state=(%w+)")
                local cached = tonumber(text:match("cached=(%d+)")) or 0
                if state == "end" then break end
                local now = os.time()
                local go_on
                if cached ~= last_cached and now - last_t >= 1 then
                    last_cached, last_t = cached, now
                    go_on = ProgressToast.update(ProgressToast.hint(T(_("正在缓存到服务器：已处理 %1 章"), tostring(cached))))
                else
                    go_on = ProgressToast.update(nil)
                end
                -- 用户点了进度框：不再等（子进程自己会结束，不阻塞界面）
                if go_on == false then
                    user_aborted = true
                    break
                end
            end
            ProgressToast.close()
            Trapper:clear()
            -- 轮询已结束：回收子进程。中止或超时时先杀掉，否则它还会在后台
            -- 按 SSE 继续把整本缓存完（可达数小时），用户却以为已经取消了。
            reapSubProcess(pid, user_aborted or os.time() >= deadline)
            if user_aborted then
                pcall(os.remove, prog_file)
                pcall(os.remove, err_file)
                self:toast(_("已取消缓存"), 2)
                return
            end
            local err_text
            local ef = io.open(err_file, "r")
            if ef then
                err_text = ef:read("*a")
                ef:close()
            end
            pcall(os.remove, prog_file)
            pcall(os.remove, err_file)
            if err_text and err_text ~= "" then
                -- 失败原因必须让用户看清楚：原来 showInfo 几秒就自动消失，
                -- 常常还没读完就没了，只能反复重试。改成置顶卡片，手动关闭。
                MessageBox.show{
                    msg = _("缓存失败"),
                    note = readable_error(err_text),
                    sticky = true,
                    dismissable = false,
                    buttons = { { text = _("知道了") } },
                }
            end
        end)
    end
    -- ---------- 漫画：下载图片 -> 打包 CBZ -> 打开 ----------

    --- 某一话的本地包路径。一话一包：打开只需等当前这一话，
    --- 后续话由后台各自成包（跨话时直接切文件，不必重建当前包）。
    local function comicPathOf(book, chapter)
        return BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. tostring(chapter) .. ".cbz"
    end

    --- 漫画标记文件（0.6.139）：和 main.lua 的 comicMarkPath 同一命名。
    --- 真机「漫画有时有图、有时没有」的根因是「是不是漫画」只存在内存里，
    --- 一旦章节缓存里躺了 "[图 1]…" 占位文本，下次打开就永远走文本分支。
    --- 这里在真正打开漫画包时落一次标记，跨重启有效。
    local function markComicBook(book)
        pcall(function()
            local f = io.open(BOOK_DIR .. "/" .. bookCacheStem(book) .. "_.comic", "w")
            if f then f:write(tostring(os.time())); f:close() end
        end)
    end

    --- 把 [first..last] 这几话的图片打包成 cbz。
    --- @param opts table { path=, first=, last=, budget=, pages_limit=, mtime= }
    --- @return images, chapters, err
    local function packComicRange(self, book, chapters, opts)
        local Archiver = require("ffi/archiver")
        local path = opts.path
        local deadline = os.time() + math.max(5, tonumber(opts.budget) or 30)
        local pages_limit = tonumber(opts.pages_limit) or 0   -- 0 = 不限（整话都下）
        local mtime = opts.mtime or os.time()
        local arc = Archiver.Writer:new{}
        if not arc:open(path, "zip") then
            return 0, 0, "无法创建漫画文件"
        end
        arc:setZipCompression("store")   -- 图片已压缩，无需再 deflate
        local total_img, total_ch = 0, 0
        -- 用 pcall 包住整个下载 + 写包过程：任何异常都必须能走到 arc:close()，
        -- 否则 libarchive 句柄泄漏，并留下半个 .cbz（下次会被当成完整缓存直接打开）。
        local ok_loop, loop_err = pcall(function()
            for i = opts.first, math.min(opts.last, #chapters) do
                if os.time() > deadline then
                    self:dlogd("comic_pack", "budget_stop i=%d images=%d", i, total_img)
                    break
                end
                local ch = chapters[i]
                if ch then
                    local ok, html = pcall(function() return self.client:getBookContentRaw(ch, book) end)
                    if not ok then
                        -- 第一次可能是后端正在联网抓这一话（或本地网络抖了一下）：
                        -- 立刻重试一次，第二次基本命中后端刚写好的缓存。
                        ok, html = pcall(function() return self.client:getBookContentRaw(ch, book) end)
                        if ok then self:dlogd("comic_pack", "chapter_retry i=%d ok=true", i) end
                    end
                    if ok then
                        local urls = self.client:extractImageUrls(html)
                        local n, failed = 0, 0
                        for j, url in ipairs(urls) do
                            if os.time() > deadline then break end
                            if pages_limit > 0 and n >= pages_limit then
                                self:dlogd("comic_pack", "pages_limit i=%d n=%d limit=%d", i, n, pages_limit)
                                break
                            end
                            -- 单张 10s：漫画 CDN 正常 0.15s，卡住的图不该拖垮整页
                            local data, err = self.client:downloadImage(url, nil, book.origin, 10)
                            if data then
                                n = n + 1
                                arc:addFileFromMemory(string.format("%04d_%04d.jpg", i, j), data, mtime)
                                total_img = total_img + 1
                            else
                                failed = failed + 1
                                if failed <= 2 then
                                    self:dlogw("comic_img_fail", "url=%s err=%s",
                                        tostring(url), tostring(err))
                                end
                            end
                            -- 静默下载：不弹进度框，点书后直接等正文打开（避免弹窗挡住操作）
                        end
                        if n > 0 then total_ch = total_ch + 1 end
                        self:dlogd("comic_pack", "chapter i=%d urls=%d ok=%d failed=%d",
                            i, #urls, n, failed)
                    else
                        -- 后端取正文失败（连接超时属于这一类）：留日志便于真机判断
                        self:dlogw("comic_pack", "chapter i=%d raw_error=%s", i, tostring(html))
                    end
                end
            end
        end)
        pcall(arc.close, arc)
        if not ok_loop then
            pcall(os.remove, path)
            return 0, 0, loop_err
        end
        if total_img == 0 then
            pcall(os.remove, path)      -- 不留 0 图片的坏 cbz
            return 0, 0, "没有下载到任何图片"
        end
        return total_img, total_ch, nil
    end

    --- 后台预取后续话（各自一话一包），不占 UI 线程。
    --- 用户翻到本话末尾时，下一话的包多半已经躺在磁盘上，直接切文件即可。
    --- @param count 往后预取几话（含正在读的下一话）
    function XRead:_prefetchComicChapters(book, chapters, from_index, count)
        count = tonumber(count) or 1
        if count < 1 or type(chapters) ~= "table" then return end
        local last = math.min(from_index + count - 1, #chapters)
        if from_index > last then return end
        self:dlog("comic_prefetch", "begin %d..%d", from_index, last)
        local client = self.client
        local ok_gen, gen = pcall(function() return self._comic_gen end)
        if not ok_gen then return end
        -- 每话一个子进程串行跑，主线程只等 done 标记（不占 UI）
        local idx = from_index
        local function step()
            if idx > last then
                self:dlog("comic_prefetch", "done")
                return
            end
            -- 已经退出这本书 / 换书：立刻停下，别继续替别人下图片
            if not SHARED.open_path or (SHARED.txt_path and SHARED.open_path ~= SHARED.txt_path) then
                self:dlogd("comic_prefetch", "stop reason=left_book")
                return
            end
            local target = idx
            local path = comicPathOf(book, target)
            local have = lfs.attributes(path, "mode") == "file"
            if have and lfs.attributes(path, "size") and lfs.attributes(path, "size") > 1024 then
                self:dlogd("comic_prefetch", "skip i=%d reason=cached", target)
                idx = idx + 1
                step()
                return
            end
            local ch = chapters[target]
            if not ch then idx = idx + 1; step(); return end
            local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
                -- 子进程里直接写包：父子共享文件系统
                local Archiver = require("ffi/archiver")
                local arc = Archiver.Writer:new{}
                if not arc:open(path, "zip") then return end
                arc:setZipCompression("store")
                local ok_html, html = pcall(function() return client:getBookContentRaw(ch, book) end)
                if not ok_html then return end
                local urls = client:extractImageUrls(html)
                local mtime = os.time()
                for j, url in ipairs(urls) do
                    local data = client:downloadImage(url, nil, book.origin, 10)
                    if data then
                        arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                    end
                end
                arc:close()
            end, false)
            if not (ok_fork and type(pid) == "number") then
                self:dlogw("comic_prefetch", "fork_failed i=%d", target)
                return
            end
            local function poll()
                if not ffiutil.isSubProcessDone(pid, false) then
                    UIManager:scheduleIn(0.5, poll)
                    return
                end
                local size = lfs.attributes(path, "size") or 0
                self:dlog("comic_prefetch", "chunk i=%d bytes=%d", target, size)
                if size < 1024 then pcall(os.remove, path) end
                idx = idx + 1
                step()
            end
            UIManager:scheduleIn(0.5, poll)
        end
        step()
    end

    --- 打开漫画：本地已有包就直接开，没有就下一个（必要时先只下一话）。
    --- @param after_open 新文档就绪后的落点回调（往前翻时用它落到上一话末尾）
    function XRead:downloadComicAndOpen(book, chapters, start_index, after_open)
        start_index = tonumber(start_index) or 1
        if start_index < 1 then start_index = 1 end
        if type(chapters) ~= "table" or #chapters == 0 then return end
        if start_index > #chapters then start_index = #chapters end
        -- 后台预取话数（本话之外往后预取几话）。原来是「打开时一次下 5 话」，
        -- 一话 60 张图时点书要等上百张图下载完才出画面 —— 真机反馈「打开慢」。
        -- 现在打开只等当前这一话，后续话交给 _prefetchComicChapters 后台各自成包。
        local batch = tonumber(self:getSetting("comic_chapters", "2")) or 2
        if batch < 1 then batch = 1 end
        -- 单次打开的下载预算（秒）：某张图卡住时不能把界面一直冻着——
        -- 到点就用已下到的图先打开，剩下的下次进书再补（cbz 有图就能读）。
        local budget = tonumber(self:getSetting("comic_open_budget", "30")) or 30
        -- 首屏页数上限（0 = 整话全下）。一话 60 页时只等前 N 页就能进书，
        -- 剩下的页在后台补，读完 N 页之前基本已经补齐（见 _comicExtendIfNeeded）。
        local pages_limit = tonumber(self:getSetting("comic_pages_limit", "0")) or 0
        local path = comicPathOf(book, start_index)
        local total = #chapters
        self:dlog("comic_open", "begin index=%d total=%d batch=%d budget=%ds limit=%d local=%s",
            start_index, total, batch, budget, pages_limit,
            tostring(lfs.attributes(path, "mode") == "file"))

        local function openIt()
            -- 布局：本包里每话有多少页、起始页是第几页。
            -- 有了它，「当前页 → 第几话」才算得出来（CBZ 没有 TOC）。
            local layout = ComicLayout.build(path)
            if not layout then
                self:dlogw("comic_open", "layout_failed path=%s", tostring(path))
            end
            SHARED.book, SHARED.chapters, SHARED.index = book, chapters, start_index
            SHARED.is_comic = true
            SHARED.comic_layout = layout
            -- 0.6.139：把「这本书是漫画」落盘，下次开书（含重启后）不必再数图片，
            -- 也不会因为章节缓存里有 "[图 N]" 占位文本而被打回文本分支。
            markComicBook(book)
            local first_ch, last_ch = start_index, start_index
            if layout then
                first_ch, last_ch = ComicLayout.chapterRange(layout)
                SHARED.doc_first, SHARED.doc_last = first_ch, last_ch
            else
                SHARED.doc_first, SHARED.doc_last = start_index, start_index
            end
            -- txt_path / txt_size 必须设：翻页桥、onEndOfBook、章节名刷新全都靠
            -- 「doc.file == SHARED.txt_path」判定是不是本插件的书。漫画以前完全没设，
            -- 于是往前翻页桥判定失败（翻不了上一章）、EndOfBook 里 doc_last 取到
            -- 上一本书残留值（跳章跳到第 1 话 / 第 8 话）。
            SHARED.txt_path, SHARED.txt_size = path, fileSize(path)
            SHARED.file_last = last_ch
            self:dlog("comic_open", "layout=%s bytes=%d doc=%d..%d",
                ComicLayout.describe(layout), tonumber(SHARED.txt_size) or 0, first_ch, last_ch)
            -- 进度上报不要挡打开（漫画包可能几十 MB，上传失败也不影响阅读）
            UIManager:scheduleIn(0.5, function()
                pcall(function() self.client:saveBookProgress(book, start_index - 1) end)
                pcall(function()
                    self.meta_cache:updateShelfProgress(
                        book.bookUrl or book.name, start_index - 1, os.time())
                end)
            end)
            -- 后台预取后续话（本话已在磁盘上，从下一话开始）
            self:_prefetchComicChapters(book, chapters, last_ch + 1, batch)
            -- 0.6.138：换文档必须走冻结重绘那条路（_openHtmlSeamless）。
            -- 原来直接 switchDocument 时旧阅读器一关，底衬（书架/首页）会被画出来
            -- —— 真机反馈的「翻页过程还是闪现我的书架页面」。
            self:_openHtmlSeamless(path, after_open)
        end

        if lfs.attributes(path, "mode") == "file" then
            self:dlog("comic_open", "hit=local skip_download")
            openIt()
            return
        end

        -- 只下当前这一话：一话一包，点书到出画面从「N 话图」缩短到「一话图」
        local images, chs, err = packComicRange(self, book, chapters, {
            path = path, first = start_index, last = start_index,
            budget = budget, pages_limit = pages_limit,
        })
        if not images or images == 0 then
            local body, hint = readable_error_parts(tostring(err or ""))
            self:dlogw("comic_open", "fail index=%d err=%s", start_index, tostring(err))
            self:showInfo{ title = _("漫画下载失败"), msg = body, note = hint }
            return
        end
        self:dlog("comic_open", "downloaded index=%d images=%d chapters=%d bytes=%d",
            start_index, images, chs, tonumber(lfs.attributes(path, "size")) or 0)
        openIt()
    end
end

return M
