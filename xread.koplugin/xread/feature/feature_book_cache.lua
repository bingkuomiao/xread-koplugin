-- xread.koplugin/xread/book_cache.lua
-- 书架侧的书本操作：从后端移除书籍、整本预缓存（含人工中止）、漫画下载并打包 CBZ。
--
-- 从 main.lua 拆出（Batch 2），方法仍挂在同一个 XRead 类上。
local Autotest = require("xread.core.autotest")
local Plog = require("xread.core.plog")
local UIManager = require("ui/uimanager")
local Poll = require("xread.core.poll")
local Menu = require("ui/widget/menu")
local Trapper = require("ui/trapper")
local Screen = require("device").screen
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local ffiutil = require("ffi/util")
local BookExport = require("xread.book.book_export")
local ProgressToast = require("xread.ui.progress_toast")
local MessageBox = require("xread.ui.message_box")
-- 0.6.138：漫画包的「第几页 ↔ 第几话」映射（CBZ 没有 TOC）
local ComicLayout = require("xread.reader.comic_layout")
-- 0.6.143：漫画包的完整性与额度（残包判定 / 留最近几话 / 总额回收）
local ComicCache = require("xread.cache.comic_cache")
local ComicPlate = require("xread.reader.comic_plate")
local Err = require("xread.core.err")
-- 0.6.247：子进程回收直接用 local_util 的模块函数，不再绕 XRead:_reapAsync
local LocalUtil = require("xread.core.local_util")
local Paths = require("xread.core.paths")
-- 0.6.270（#3）：0.6.265 起下载完成提示用 XUtil.humanSize 换算体积，
-- 但这个文件从来没 require 过它 —— 下载已经成功，末了 index 全局 XUtil 崩一次，
-- 外层 Err.safe 把整段判成失败，弹窗就成了「下载中断，进度窗口异常，已清理」。
local XUtil = require("xread.core.util")
local Footer = require("xread.reader.reader_footer")
-- 0.6.231：裸 pcall 收成可回查错误号的守卫（立即执行，语义与 pcall 一致：
-- 成功原样透传返回值，失败返回 false, err_id 并写一行 [ERR]）
local function guard(fn, ...)
    return Err.safe("cache", "cache.guard", nil, fn, ...)
end

local M = {}

-- 0.6.290：4xx／缺书源是「按书永久失败」，同一本书的多条链路（预取、额度回收、点开）
-- 各自再试一次，每次都会让 cache.guard 打一条同样的 EC0002；两条相同错误即触发
-- ERRDUP 致命中断（126 漫画跨话加载牌就是这么被判红的）。这里按书短期记忆失败，
-- 后到的链路直接返回，不再重复请求、不再重复打日志。
local PERM_FAIL_TTL = 120
local perm_fail_at = {}
local function perm_fail_key(book)
    if type(book) ~= "table" then return "?" end
    return table.concat({
        tostring(book.bookSourceUrl or book.bookUrl or book.url or "?"),
        tostring(book.title or "?"),
        tostring(book.author or "?"),
    }, "|")
end
local function perm_fail_fresh(book)
    local t = perm_fail_at[perm_fail_key(book)]
    return t ~= nil and (os.time() - t) <= PERM_FAIL_TTL
end
local function perm_fail_mark(book)
    perm_fail_at[perm_fail_key(book)] = os.time()
end

-- 0.6.263：漫画三件套（一话路径 / 漫画标记 / 区间打包）从 M.setup 提升为文件级函数。
-- 它们被预取、额度回收、下载并打开三条链路共用，留在 setup 里会把 M.setup 顶到 1,319 行；
-- env 上的绑定改由 BC 承载，调用点签名不变。
local BC = {}
local function comicPathOf(book, chapter)
    return BC.BOOK_DIR .. "/" .. BC.bookCacheStem(book) .. "_" .. tostring(chapter) .. ".cbz"
end

--- 0.6.139/0.6.148（D2）：漫画标记落盘（跨重启记「是不是漫画」，否则章节缓存里的
--- "[图 1]…" 占位文本会让下次打开永远走文本分支）。统一走 main.lua 的 writeComicMark
--- （带书籍指纹），两边各写一份靠命名约定同步的旧写法容易写串。
local function markComicBook(book)
    if BC.writeComicMark then
        BC.writeComicMark(book, "open_cbz")
    else
        guard(function()
            local f = io.open(BC.BOOK_DIR .. "/" .. BC.bookCacheStem(book) .. "_.comic", "w")
            if f then f:write(tostring(os.time())); f:close() end
        end)
    end
end

--- 把 [first..last] 这几话的图片打包成 cbz。
--- @param opts table { path=, first=, last=, budget=, pages_limit=, mtime= }
--- @return images, chapters, err
local function packComicRange(self, book, chapters, opts)
    local Archiver = require("ffi/archiver")
    local path = opts.path
    -- 0.6.143：绝不直接写最终路径。写到 <path>.part，全部写完再 rename，
    -- 中途异常/被杀只会留下 .part（下次 junk 清理），不会留下「半个包被当成好包」。
    local tmp = path .. ".part"
    guard(os.remove, tmp)
    -- 0.6.150（D7）：预算只覆盖「图片阶段」。原来从进函数就计时，
    -- 后端抓这一话 HTML 的 10~15s 全算进预算里，慢后端会出现
    -- 「一张图都没下就 budget_stop」，用户看到空白漫画。
    -- 现在 deadline 在拿到第一份 HTML 之后才起算。
    local budget_secs = math.max(5, tonumber(opts.budget) or 30)
    local deadline = nil
    local pages_limit = tonumber(opts.pages_limit) or 0   -- 0 = 不限（整话都下）
    local mtime = opts.mtime or os.time()
    if perm_fail_fresh(book) then
        return 0, 0, "后端 400：缺书源（已判定永久失败，跳过重复请求）"
    end
    local arc = Archiver.Writer:new{}
    if not arc:open(tmp, "zip") then
        return 0, 0, "无法创建漫画文件"
    end
    arc:setZipCompression("store")   -- 图片已压缩，无需再 deflate
    local total_img, total_ch = 0, 0
    -- 0.6.148（D3）：本话「应该有几张图」——清单里用它判断包是否下全
    local first_expect = 0
    -- 是否有截断（超时预算 / 页数上限 / 有图下载失败）：只有全下齐才算「完整」
    local truncated = false
    -- 用 pcall 包住整个下载 + 写包过程：任何异常都必须能走到 arc:close()，
    -- 否则 libarchive 句柄泄漏，并留下半个 .cbz（下次会被当成完整缓存直接打开）。
    local ok_loop, loop_err = guard(function()
        for i = opts.first, math.min(opts.last, #chapters) do
            if deadline and os.time() > deadline then
                Plog.dlogd("comic_pack", "budget_stop i=%d images=%d", i, total_img)
                truncated = true
                break
            end
            local ch = chapters[i]
            if ch then
                local ok, html = guard(function() return self.client:getBookContentRaw(ch, book) end)
                if not ok then
                    -- 0.6.289：永久性失败（4xx／缺书源）重试一次也必失败，重试只会把同一条
                    -- 错误再打一条 ERR，累计两条即触发 ERRDUP 致命中断（后台打包 fork 收尾时
                    -- 尤其明显，用例会被判 FAIL）。只在可能瞬时失败时才重试。
                    local emsg = tostring(html or "")
                    local permanent = emsg:find("400", 1, true) or emsg:find("bookSource", 1, true)
                    if permanent then
                        perm_fail_mark(book)
                        Plog.dlogw("comic_pack", "chapter_fail_permanent i=%d msg=%s", i, emsg)
                        -- 同一本书后面每一话都会是同一条 400：继续循环只会把同一条错误
                        -- 再打一遍（两条即 ERRDUP 致命中断），这里直接收尾。
                        break
                    else
                        -- 第一次可能是后端正在联网抓这一话（或本地网络抖了一下）：
                        -- 立刻重试一次，第二次基本命中后端刚写好的缓存。
                        ok, html = guard(function() return self.client:getBookContentRaw(ch, book) end)
                        if ok then Plog.dlogd("comic_pack", "chapter_retry i=%d ok=true", i) end
                    end
                end
                if ok then
                    if not deadline then
                        deadline = os.time() + budget_secs
                        Plog.dlogd("comic_pack", "image_phase_start i=%d budget=%ds", i, budget_secs)
                    end
                    local urls = self.client:extractImageUrls(html)
                    if i == opts.first then first_expect = #urls end
                    local n, failed = 0, 0
                    for j, url in ipairs(urls) do
                        if deadline and os.time() > deadline then break end
                        if pages_limit > 0 and n >= pages_limit then
                            Plog.dlogd("comic_pack", "pages_limit i=%d n=%d limit=%d", i, n, pages_limit)
                            truncated = true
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
                                Plog.dlogw("comic_img_fail", "url=%s err=%s",
                                    tostring(url), tostring(err))
                            end
                        end
                        -- 静默下载：不弹进度框，点书后直接等正文打开（避免弹窗挡住操作）
                    end
                    if n > 0 then total_ch = total_ch + 1 end
                    if failed > 0 or (pages_limit > 0 and n < #urls) then truncated = true end
                    Plog.dlogd("comic_pack", "chapter i=%d urls=%d ok=%d failed=%d",
                        i, #urls, n, failed)
                else
                    -- 后端取正文失败（连接超时属于这一类）：留日志便于真机判断
                    Plog.dlogw("comic_pack", "chapter i=%d raw_error=%s", i, tostring(html))
                end
            end
        end
    end)
    guard(arc.close, arc)
    if not ok_loop then
        guard(os.remove, tmp)
        return 0, 0, loop_err
    end
    if total_img == 0 then
        guard(os.remove, tmp)      -- 不留 0 图片的坏 cbz
        return 0, 0, "没有下载到任何图片"
    end
    if opts.last > #chapters then truncated = true end
    -- 落最终路径：先腾出旧文件（Windows 上 rename 不覆盖已存在目标）
    if lfs.attributes(path, "mode") == "file" then guard(os.remove, path) end
    local renamed = os.rename(tmp, path)
    if not renamed then
        guard(os.remove, tmp)
        return 0, 0, "无法写入漫画文件"
    end
    -- 完整包才写 .done：预算截断的包照样能读，但下次进书会被后台补全
    if truncated then
        ComicCache.clearDone(path)
    else
        ComicCache.markDone(path, total_img)
    end
    -- 0.6.148（D3）：写身份清单，打开前用它挡「目录重排后的错图」
    local ch0 = chapters[opts.first]
    ComicCache.writeMan(path, {
        book = book.bookUrl or book.name,
        chapter = ch0 and (ch0.url or ch0.chapterUrl) or "",
        pages = total_img,
        total = first_expect,
        complete = (not truncated) and (total_img >= first_expect and first_expect > 0),
    })
    -- 0.6.235：这一话落盘就按额度收一次，别攒到关书（关书前能涨到几百 MB）
    guard(function() self:trimComicCache(book, opts.first) end)
    return total_img, total_ch, nil, not truncated
end

--- 0.6.150（D8）：漫画预取「一本书一条队列 + 单 worker」。旧实现两处硬伤：停止条件用
--- SHARED.open_path（换话时 onCloseDocument 清掉，队列死掉，下一话退回同步下载）；每次打开
--- 新起队列，切话时旧队列子进程无人回收成僵尸。现在 job 绑 bookKey，切话只追加范围，
--- 真离开/删书/换书才 cancel（terminate + 非阻塞 waitpid + 清 .part 残片）。

local install_remove, install_download, install_cache, install_comic

function M.setup(env)
    local XRead = env.XRead
    -- 文件级漫画三件套需要的绑定只在这里落一次
    BC.BOOK_DIR = Paths.bookDir()
    BC.bookCacheStem = env.bookCacheStem
    BC.writeComicMark = env.writeComicMark
    -- 0.6.263：1,319 行的装配体按链路拆成四块，M.setup 只保留入口与顺序。
    install_remove(XRead, env)
    install_download(XRead, env)
    install_cache(XRead, env)
    install_comic(XRead, env)
end

install_remove = function(XRead, env)
    local SHARED = env.SHARED
    local removeBookCacheFiles = env.removeBookCacheFiles
    function XRead:_confirmRemoveBook(book)
        -- 0.6.179：防重入看「确认框还在屏上」，而不是 os.clock 去重（CPU 时间在空闲界面几乎不走，
        -- 点过「忽略」后长按会被误判连点而静默 return）。不依赖关闭回调，框一消失即恢复。
        local prev = self._remove_confirm_box
        if prev and UIManager:isWidgetShown(prev) then return end
        local box
        box = MessageBox.confirm{
            title = _("删除书籍"),
            msg = T(_("移除「%1」？"), book.name or ""),
            note = _("服务器书架与本地缓存都会删除，无法撤销。"),
            ok_text = _("移除"),
            -- 0.6.169：长按封面在「抬起」时还会再发一次 tap，默认 confirm 可被
            -- 点外部关闭，对话框会自己消失。这里锁成只能点按钮关闭。
            dismissable = false,
            sticky = true,
            callback = function(ok)
                if not ok then return end
                self:_doRemoveBook(book)
            end,
        }
        self._remove_confirm_box = box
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
                        guard(function()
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
                        guard(function() self.meta_cache:removeShelfBook(book) end)
                        -- 再拉一次最新书架，确认服务端状态
                        local fresh
                        local ok_fresh, res = guard(function() return self.client:getBookshelf() end)
                        if ok_fresh and type(res) == "table" and #res > 0 then
                            -- 0.6.192：merge 而不是覆盖，保住本地顺序（removeShelfBook 已摘掉这本书）
                            local local_books = self.meta_cache:getShelf(nil)
                            fresh = self.meta_cache:mergeShelf(res, local_books) or res
                            guard(function() self.meta_cache:putShelf(fresh) end)
                        end
                        -- 最后重建当前可见的界面：原来只写了缓存文件，
                        -- 屏幕上的图层还是旧的，用户看到「删了书还在」。
                        guard(function() self:_refreshShelvesAfterRemove(book, fresh) end)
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
                guard(function() UIManager:close(shelf) end)
                self._shelf_view, SHARED.shelf_view = nil, nil
                self:showHome(self._home_shelf_page or 1)
            end
            return
        end
        if self._home_view and not self._home_view._miu_closed then
            self._home_refresh_at = 0
            if type(self._rebuildHomeNow) == "function" then
                guard(function() self:_rebuildHomeNow() end)
            else
                guard(function() self:_refreshHomeIfOpen() end)
            end
        end
    end
    -- 正文「下载」：把整本书导出为 EPUB 到 Kindle/KOReader 本地文档目录。
    -- 后端无整本下载接口，按目录逐章 getBookContent；优先用本地章节缓存， networked 拉取带重试。
end

install_download = function(XRead, env)
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local readable_error = env.readable_error
    local reapSubProcess = env.reapSubProcess
    function XRead:downloadBookToDevice(book)
        -- 0.6.179：删掉 0.6.170 的 os.clock()「2 秒去重」——见 removeBookFlow 的说明，
        -- os.clock 是 CPU 时间，空闲时窗口被拉得极长，取消一次之后要等很久才能再点。
        -- 「连点只弹一个框」由 MessageBox 的单实例保证（已有卡在屏上时不重复弹）。
        if not book then
            self:showInfo(_("没有可下载的书"))
            return
        end
        -- 已经导出过：确认框改成「覆盖」。
        -- 不再向用户展示本机文件系统路径（Kindle 上是 /mnt/us/documents/xread/…，
        -- 又长又没用）——只说「本机文档目录」/「旧文件」，路径留在日志里。
        local existing
        guard(function() existing = BookExport:exportPath(book) end)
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
            local ok_chapters, chapters = guard(function()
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
            guard(os.remove, prog_file)
            guard(os.remove, res_file)
            local client, cache = self.client, self.chapter_cache

            local function writeProg(done, state)
                local f = io.open(prog_file .. ".tmp", "w")
                if not f then return end
                f:write(string.format("done=%d total=%d state=%s", done, total, state))
                f:close()
                guard(os.rename, prog_file .. ".tmp", prog_file)
            end

            local function writeResult(tag, payload)
                local f = io.open(res_file .. ".tmp", "w")
                if not f then return end
                f:write(tostring(tag) .. "\n" .. tostring(payload or "") .. "\n")
                f:close()
                guard(os.rename, res_file .. ".tmp", res_file)
            end
            writeProg(0, "run")
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()

                local function getContent(i, ch)
                    local cached = cache:get(book, i, ch and ch.url)
                    if cached and cached ~= "" then return cached end
                    local ok, text = guard(function() return client:getBookContent(ch, book) end)
                    if ok and type(text) == "string" and text ~= "" then
                        guard(function() cache:put(book, i, text, ch and ch.url) end)
                        return text
                    end
                    return nil       -- nil = 该章失败，由 book_export 统计并计入门槛
                end
                -- 多返回值用表接：createEpub -> path, err, stats
                local r = { guard(BookExport.createEpub, BookExport, book, chapters, getContent,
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
                guard(os.remove, prog_file)
                self:showInfo{ title = _("下载失败"), msg = _("当前环境不支持后台任务") }
                return
            end
            -- 先关掉上面那条「正在准备目录…」：Trapper:clear() 会把它从窗口栈上摘掉，
            -- 否则它会一直压在进度框上面（看着像进度框没出来、旧的提示一直不消失）。
            Trapper:clear()
            -- 进度框：只建一次，文字原地刷新（见 xread/ui/progress_toast.lua 里的说明）。
            -- 原来是每轮 Trapper:info(nil) —— 它会新建一个空文字 InfoMessage，
            -- 真机上就是「进度框不停闪 + 反复出现空框」。
            ProgressToast.show(ProgressToast.hint(T(_("正在下载 %1%（%2/%3）"),
                "0", "0", tostring(total))), { buttons = true, wait_button = true })
            -- 0.6.210：整段轮询包一层 pcall，异常时也必须 close 进度卡并回收子进程。
            -- 旧实现异常会穿透到 Trapper:wrap，进度卡没有 finally，会一直压在屏上，
            -- 表现为「导出/导入进度弹窗卡住不消失」。
            local progress_ok, progress_err = Err.safe(
                "cache", "export.progress", { book = book.name }, function()
            local deadline = os.time() + math.max(180, total * 30)
            local last_done, last_t = -1, 0
            local user_aborted = false
            local ui_dead = false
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
                -- 0.6.268（#3）：下载中弹「导出过程中断 / EC0021」的根源。
                -- 进度框自己出问题（被系统关掉、被别的弹层顶掉）时 update 会抛错，
                -- 旧写法把整段轮询包在一个 Err.safe 里，抛一次就判整个下载失败，
                -- 而子进程其实还在正常写——用户白等一本其实能下成的书。
                -- 现在单次刷新失败只停界面刷新，继续等子进程的结果文件。
                if not ui_dead then
                    local ui_res = { Err.safe("cache", "export.update",
                        { book = book.name }, function()
                        local now = os.time()
                        local go_on
                        if done ~= last_done and (now - last_t >= 1 or done >= total) then
                            last_done, last_t = done, now
                            go_on = ProgressToast.update(ProgressToast.hint(T(_("正在下载 %1%（%2/%3）"),
                                tostring(math.floor(done / total * 100)), tostring(done), tostring(total))))
                        else
                            go_on = ProgressToast.update(nil)   -- 保持提示，仅让出一次时间片
                        end
                        -- 用表包一层：nil 才是「刷新失败」，false 才是「用户点了进度框」
                        return { go = go_on }
                    end) }
                    local box = ui_res[1]
                    if box == nil then
                        ui_dead = true
                    elseif type(box) == "table" and box.go == false then
                        user_aborted = true
                        break
                    end
                end
            end
            -- 轮询已结束：回收子进程。中止或超时时先杀掉，否则它会在后台把整本书
            -- 继续写完（界面提示「已取消」但导出文件照样生成）。
            reapSubProcess(pid, user_aborted or os.time() >= deadline)
            if user_aborted then
                -- 用户主动中止：子进程可能还在写，清掉进度文件，不要误报「下载失败」
                guard(os.remove, prog_file)
                guard(os.remove, res_file)
                MessageBox.toast(_("已取消下载"), 2)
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
            guard(os.remove, prog_file)
            guard(os.remove, res_file)
            if tag ~= "ok" or payload == "" then
                -- 失败原因经 readable_error 清洗：去掉可能残留的路径 / URL / lua 行号
                self:showInfo{ title = _("下载失败"), msg = readable_error(payload) }
                return
            end
            local size = fileSize(payload)
            -- 顺手把封面存到 EPUB 旁边：本地书架（含离线）就能显示和「我的书架」一样的封面
            guard(function() self:saveLocalCover(book, payload) end)
            -- 结果反馈走轻量 toast，不打断阅读；且只说书名/章节/大小，
            -- 不把本机路径（payload）展示给用户——路径留在日志里。
            if Autotest.enabled() then
                Autotest.logf("download_done path=%s", tostring(payload))
            end
            -- 0.6.265（问题归档 #4）：149570 B 这种裸字节数换成 146 KB / 1.2 MB
            local human = XUtil.humanSize(size)
            MessageBox.toast(T(_("「%1」下载完成 · 共 %2 章 · %3 · 可在 KOReader 文件管理器打开"),
                tostring(book.name or ""), tostring(total), human), 3.5)
            end)
            -- finally：无论正常结束、用户中止还是中途异常，进度卡都必须下屏。
            ProgressToast.close()
            Trapper:clear()
            if not progress_ok then
                Err.safe("cache", "export.reap", { book = book.name },
                    function() reapSubProcess(pid, true) end)
                logger.warn("xread download progress error:", tostring(progress_err))
                self:showInfo{
                    title = _("下载失败"),
                    msg = _("下载中断，进度窗口异常，已清理"),
                    -- 错误号只进日志（[ERR] 行），弹窗里不再拿 E 号当提示给用户看
                    note = _("可再点一次「下载」；仍失败请到设置里导出诊断包。"),
                }
            end
        end)
    end
    -- 正文里的「删除」直接删当前书；没有传入书时才列书单供选择
end

install_cache = function(XRead, env)
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local readable_error = env.readable_error
    local reapSubProcess = env.reapSubProcess
    function XRead:removeBookFlow(book)
        -- 0.6.179：删掉 os.clock「2 秒去重」（CPU 时间口径让窗口长达数分钟，会吞掉用户长按）；
        -- 防重入改看确认框是否开着（见 _confirmRemoveBook），框一关就恢复。
        if book then
            if Autotest.enabled() then
                Autotest.logf("remove_flow_requested name=%s",
                    tostring(book.name or ""))
                Autotest.flush()
            end
            self:_confirmRemoveBook(book)
            return
        end
        local ok, books = guard(function() return self.client:getBookshelf() end)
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
        Plog.dlog("cache_book", "begin book=%s count=%d", tostring(book and book.name), wanted)
        Trapper:wrap(function()
            local opts = {
                count = wanted,   -- 0 = 全部章节
                concurrentCount = 8,
                refresh = 0,
            }
            local stem = bookCacheStem(book)
            local prog_file = BOOK_DIR .. "/" .. stem .. ".sseprog"
            local err_file = prog_file .. ".err"
            guard(os.remove, prog_file)
            guard(os.remove, err_file)
            local client = self.client

            local function writeProg(info, done)
                local f = io.open(prog_file .. ".tmp", "w")
                if not f then return end
                f:write(string.format("cached=%d ok=%d fail=%d state=%s",
                    info.cachedCount or 0, info.successCount or 0, info.failedCount or 0,
                    done and "end" or "run"))
                f:close()
                guard(os.rename, prog_file .. ".tmp", prog_file)
            end
            writeProg({}, false)
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
                local last = {}
                local ok_req, req_err = guard(function()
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
                guard(os.remove, prog_file)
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
                guard(os.remove, prog_file)
                guard(os.remove, err_file)
                MessageBox.toast(_("已取消缓存"), 2)
                return
            end
            local err_text
            local ef = io.open(err_file, "r")
            if ef then
                err_text = ef:read("*a")
                ef:close()
            end
            guard(os.remove, prog_file)
            guard(os.remove, err_file)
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
end

install_comic = function(XRead, env)
    local SHARED = env.SHARED
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local readable_error_parts = env.readable_error_parts
    function XRead:_cancelComicPrefetch(reason)
        local job = SHARED._comic_job
        if not job then return end
        SHARED._comic_job = nil
        job.cancelled = true
        if job.pid then
            local pid = job.pid
            guard(ffiutil.terminateSubProcess, pid)
            -- 非阻塞回收：每 0.4s waitpid(WNOHANG)，10 次不成再 kill 一次
            local tries = 0
            local function reap()
                tries = tries + 1
                local ok, done = guard(ffiutil.isSubProcessDone, pid)
                if ok and done then return end
                if tries > 10 then guard(ffiutil.terminateSubProcess, pid) return end
                UIManager:scheduleIn(0.4, reap)
            end
            reap()
        end
        if job.part then
            guard(os.remove, job.part)
            guard(os.remove, job.part .. ".txt")
        end
        Plog.dlog("comic_prefetch", "cancel reason=%s", tostring(reason))
    end

    --- 后台预取后续话（各自一话一包），不占 UI 线程。
    --- 用户翻到本话末尾时，下一话的包多半已经躺在磁盘上，直接切文件即可。
    --- @param count 往后预取几话（含正在读的下一话）
    function XRead:_prefetchComicChapters(book, chapters, from_index, count)
        count = tonumber(count) or 1
        if count < 1 or type(chapters) ~= "table" then return end
        from_index = tonumber(from_index) or 1
        local last = math.min(from_index + count - 1, #chapters)
        if from_index > last then return end
        local key = tostring(book.bookUrl or book.name or "")
        local job = SHARED._comic_job
        if job and (job.cancelled or job.key ~= key) then
            self:_cancelComicPrefetch("replace")
            job = nil
        end
        if not job then
            job = { key = key, book = book, chapters = chapters, queue = {}, order = {},
                cancelled = false, pid = nil, part = nil, worker_alive = false }
            SHARED._comic_job = job
        end
        -- 入队（有序、去重）；同书切话时只是把新范围并进来，不新起 worker
        for i = from_index, last do
            if not job.queue[i] then
                job.queue[i] = true
                job.order[#job.order + 1] = i
            end
        end
        if job.worker_alive then
            Plog.dlogd("comic_prefetch", "merge %d..%d queued=%d", from_index, last, #job.order)
            return
        end
        job.worker_alive = true
        Plog.dlog("comic_prefetch", "begin %d..%d book=%s queued=%d",
            from_index, last, tostring(book.name), #job.order)
        local function finish()
            job.worker_alive = false
            SHARED.comic_visual = nil
            if SHARED._comic_job == job then SHARED._comic_job = nil end
            Plog.dlog("comic_prefetch", "done")
        end
        local function nextTarget()
            while #job.order > 0 do
                local i = table.remove(job.order, 1)
                job.queue[i] = nil
                local p = comicPathOf(book, i)
                if ComicCache.packOk(p) and ComicCache.hasDone(p) then
                    Plog.dlogd("comic_prefetch", "skip i=%d reason=cached", i)
                else
                    return i, p
                end
            end
            return nil
        end
        local pump
        pump = function()
            if job.cancelled or SHARED._comic_job ~= job then finish() return end
            -- 停止条件：换书（而不是 open_path 为空）。同书切话时 book 不变，队列继续跑。
            if SHARED.book and tostring(SHARED.book.bookUrl or SHARED.book.name or "") ~= key then
                Plog.dlogd("comic_prefetch", "stop reason=book_changed")
                self:_cancelComicPrefetch("book_changed")
                return
            end
            local target, path = nextTarget()
            -- 0.6.229：目录「下载中」档——漫画预取时记下正在下的这一话。
            if target then
                SHARED.comic_visual = { key = key, index = target }
            end
            if not target then finish() return end
            local ch = chapters[target]
            if not ch then pump() return end
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
                -- 子进程里直接写包：父子共享文件系统
                local Archiver = require("ffi/archiver")
                local tmp = path .. ".part"
                guard(os.remove, tmp)
                local arc = Archiver.Writer:new{}
                if not arc:open(tmp, "zip") then return end
                arc:setZipCompression("store")
                local ok_html, html = guard(function() return self.client:getBookContentRaw(ch, book) end)
                if not ok_html then return end
                local urls = self.client:extractImageUrls(html)
                local mtime = os.time()
                local okn, fail = 0, 0
                for j, url in ipairs(urls) do
                    local data = self.client:downloadImage(url, nil, book.origin, 10)
                    if data then
                        okn = okn + 1
                        arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                    else
                        fail = fail + 1
                    end
                end
                arc:close()
                -- 子进程不能直接决定「完整」：把下载结果写给父进程，由它落 .done
                -- expect 是「本话应该有几张图」，父进程用它判断是否下全（D3）
                local f = io.open(path .. ".part.txt", "w")
                if f then
                    f:write(string.format("ok=%d fail=%d expect=%d", okn, fail, #urls))
                    f:close()
                end
            end, false)
            if not (ok_fork and type(pid) == "number") then
                Plog.dlogw("comic_prefetch", "fork_failed i=%d", target)
                finish()
                return
            end
            job.pid, job.part = pid, path .. ".part"
            Poll.every(0.5, function()
                if job.cancelled or SHARED._comic_job ~= job then return false end
                if not ffiutil.isSubProcessDone(pid, false) then return true end
                job.pid = nil
                local tmp = path .. ".part"
                local okn, fail, expect = 0, 0, 0
                local f = io.open(path .. ".part.txt", "r")
                if f then
                    local s = f:read("*a") or ""
                    f:close()
                    okn = tonumber(s:match("ok=(%d+)") or 0) or 0
                    fail = tonumber(s:match("fail=(%d+)") or 0) or 0
                    expect = tonumber(s:match("expect=(%d+)") or 0) or 0
                end
                guard(os.remove, path .. ".part.txt")
                if ComicCache.packOk(tmp) then
                    if lfs.attributes(path, "mode") == "file" then guard(os.remove, path) end
                    if os.rename(tmp, path) then
                        if fail == 0 and okn > 0 then
                            ComicCache.markDone(path, okn)
                        else
                            ComicCache.clearDone(path)
                        end
                        -- 0.6.148（D3）：身份清单（章节 url 打包时就知道）
                        ComicCache.writeMan(path, {
                            book = book.bookUrl or book.name,
                            chapter = ch and (ch.url or ch.chapterUrl) or "",
                            pages = okn,
                            total = expect,
                            complete = (fail == 0 and expect > 0 and okn >= expect),
                        })
                        Plog.dlog("comic_prefetch", "chunk i=%d bytes=%d ok=%d fail=%d",
                            target, lfs.attributes(path, "size") or 0, okn, fail)
                        -- 0.6.235：预取每落一话就过一遍额度闸（只扫目录，超限才删，当前话受保护）
                        guard(function() self:trimComicCache(book, target) end)
                        -- D13 相关：预取结果落盘后，若工具栏/面板正开着，刷新它的缓存提示
                        if SHARED.catalog_cache_notify then guard(SHARED.catalog_cache_notify) end
                    else
                        guard(os.remove, tmp)
                        Plog.dlogw("comic_prefetch", "rename_failed i=%d", target)
                    end
                else
                    guard(os.remove, tmp)
                    Plog.dlogw("comic_prefetch", "part_invalid i=%d", target)
                end
                job.part = nil
                pump()
                return false
            end)
        end
        pump()
    end

    --- 0.6.143：漫画包额度回收（关书时调）。
    --- 规则：本书留「当前话 + 最近 comic_keep_issues 话」（默认 3），
    --- 再把所有书加起来压到 comic_cache_mb（默认 128MB）以内，只删包不动 _.comic。
    function XRead:trimComicCache(book, around)
        if type(book) ~= "table" then return 0, 0 end
        local ok, del, freed = guard(function()
            local stem = bookCacheStem(book)
            ComicCache.cleanParts(BOOK_DIR, stem)
            local keep = tonumber(self:getSetting("comic_keep_issues", 3)) or 3
            local mb = tonumber(self:getSetting("comic_cache_mb", 128)) or 128
            local d1, f1, o1 = ComicCache.trimBook(BOOK_DIR, stem, tonumber(around), keep, mb)
            if (o1 or 0) > 0 then
                Plog.dlog("comic_trim", "over around=%s over=%d keep=%d mb=%d",
                    tostring(around), o1, keep, mb)
            end
            local protect = around and comicPathOf(book, around) or nil
            local d2, f2 = ComicCache.trimGlobal(BOOK_DIR, mb, protect)
            return (d1 or 0) + (d2 or 0), (f1 or 0) + (f2 or 0)
        end)
        if not ok then return 0, 0 end
        if (del or 0) > 0 then
            Plog.dlog("comic_trim", "book=%s around=%s del=%d freed=%d",
                tostring(book.name), tostring(around), del, freed)
        end
        return del, freed
    end

    --- 0.6.148（D3）：残缺包补页。预算截断/个别图失败会留下「能读但少页」的包（有 .cbz 无 .done）；
    --- archiver 不能往已写 zip 追加，故补页 = 后台整包重建，成功再写 .done，失败保持可读。
    --- 只在用户翻到别话（或离开）后才动手，避免读到一半文件被换掉。
    function XRead:_comicExtendIfNeeded(book, chapters, index, attempt)
        attempt = tonumber(attempt) or 0
        if attempt > 5 then return end
        if type(book) ~= "table" or type(chapters) ~= "table" then return end
        local path = comicPathOf(book, index)
        if not ComicCache.packOk(path) then return end
        if ComicCache.hasDone(path) then return end
        -- 老包没有身份清单：历史上就是「能读就算好」，别为了补页把老用户
        -- 几十个包全部重下一次（新版打包一定带清单，缺 .done 才说明没下全）
        if not ComicCache.readMan(path) then return end
        local cur = tonumber(SHARED.index) or tonumber(SHARED.doc_first) or 0
        if cur == tonumber(index) then
            -- 还停在这一话：30s 后再看一次
            UIManager:scheduleIn(30, function()
                self:_comicExtendIfNeeded(book, chapters, index, attempt + 1)
            end)
            return
        end
        Plog.dlog("comic_extend", "rebuild index=%d attempt=%d", index, attempt)
        self:_prefetchComicChapters(book, chapters, index, 1)
    end

    --- 打开漫画：本地已有包就直接开，没有就下一个（必要时先只下一话）。
    --- @param after_open 新文档就绪后的落点回调（往前翻时用它落到上一话末尾）
    function XRead:downloadComicAndOpen(book, chapters, start_index, after_open)
        start_index = tonumber(start_index) or 1
        if start_index < 1 then start_index = 1 end
        if type(chapters) ~= "table" or #chapters == 0 then return end
        if start_index > #chapters then start_index = #chapters end
        -- 0.6.233：跨话换包时，新文档真正画出来之前不再让旧话画面顶在屏幕上。
        -- after_open 由 _openHtmlSeamless 在「新阅读器已 show + 已排整屏 full」之后调用，
        -- 在这里收牌，收牌的 full 与正文那一帧合并，不会多刷一次。
        -- 0.6.234：话名取标题不用下标（目录把话1/话2 拆条，下标 314 = 第215话1）；
        -- 牌在时不叠 toast（牌上已写着「正在加载 <话名>」）。
        local _ch = chapters[start_index]
        local _ct = _ch and (_ch.title or _ch.name)
        local _ch_label = tostring((_ct ~= nil and _ct ~= "") and _ct or start_index)
        local function waitToast()
            if ComicPlate.is_active() then
                Plog.dlog("comic_open", "toast_skip plate=1 index=%d", start_index)
                return
            end
            guard(function() MessageBox.toast(T(_("正在取 %1…"), _ch_label), 2.5) end)
        end
        local _plate_book_key = tostring(book.bookUrl or book.name or "")
        local _plate_prev = tonumber(SHARED.index)
        if type(after_open) == "function" then
            local _base_after_open = after_open
            after_open = function()
                guard(function() ComicPlate.close("doc_ready") end)
                return _base_after_open()
            end
        else
            after_open = function()
                guard(function() ComicPlate.close("doc_ready") end)
            end
        end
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
        -- 0.6.161（D31）：默认从「整话」改成 20 页。
        -- 一话 40~60 张图时整话下完才出画面，就是首开慢的主因；
        -- 20 页足够先看两屏，剩余页由 _comicExtendIfNeeded 后台补齐（不影响阅读）。
        local pages_limit = tonumber(self:getSetting("comic_pages_limit", "20")) or 20
        local path = comicPathOf(book, start_index)
        local total = #chapters
        Plog.dlog("comic_open", "begin index=%d label=%s total=%d batch=%d budget=%ds limit=%d local=%s",
            start_index, _ch_label, total, batch, budget, pages_limit,
            tostring(lfs.attributes(path, "mode") == "file"))

        -- 0.6.217：本次打开操作的上下文令牌。用户可能在 90s 后轮询结束前
        -- 已经打开下一本书 / 返回首页 / 切到别的话；旧轮询再弹「漫画加载失败」
        -- 或把旧漫画 openIt 切回来，都是错误现场。所有异步回调先校验令牌。
        local open_ctx = {
            gen = tonumber(self._open_generation) or 0,
            path = tostring(path or ""),
            key = tostring(book.bookUrl or book.name or ""),
            index = start_index,
        }
        self._comic_open_ctx = open_ctx
        local function still_current()
            return self._comic_open_ctx == open_ctx
                and (tonumber(self._open_generation) or 0) == open_ctx.gen
        end
        local function drop_stale(where, why)
            -- 0.6.233：这条开书请求已被放弃（用户换书/回首页），加载牌不能留。
            guard(function() ComicPlate.close("stale") end)
            if self._comic_open_ctx == open_ctx then self._comic_open_ctx = nil end
            Plog.dlog("comic_open", "stale_drop where=%s index=%d reason=%s",
                tostring(where), start_index, tostring(why or "left"))
        end

        local function openIt()
            if not still_current() then
                drop_stale("open", "left_before_open")
                return
            end
            -- 布局：本包里每话有多少页、起始页是第几页。
            -- 有了它，「当前页 → 第几话」才算得出来（CBZ 没有 TOC）。
            local layout = ComicLayout.build(path)
            if not layout then
                Plog.dlogw("comic_open", "layout_failed path=%s", tostring(path))
            end
            -- 0.6.229（体验）：布局已就绪，把落点页写进侧车，让 KOReader 打开
            -- 文档的第一帧就落在目标页（不再「先画旧页码再被钉回来」闪一下）。
            do
                local pland = self._comic_prime_land
                self._comic_prime_land = nil
                if pland and type(self._primeComicSidecar) == "function" then
                    guard(function() self:_primeComicSidecar(path, start_index, pland) end)
                end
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
            Plog.dlog("comic_open", "layout=%s bytes=%d doc=%d..%d",
                ComicLayout.describe(layout), tonumber(SHARED.txt_size) or 0, first_ch, last_ch)
            -- 进度上报不要挡打开（漫画包可能几十 MB，上传失败也不影响阅读）
            -- 0.6.259：改到子进程。这条 saveBookProgress 是**同步 HTTP**（超时 5s，
            -- token 过期还要先登录一次），挂在 0.5s 定时器上跑 UI 线程 —— 跨话到下一话
            -- 第一页时正好撞上它，真机表现就是「缓存里明明已经有这一话，还是卡一下」。
            UIManager:scheduleIn(0.5, function()
                local book_url = book.bookUrl or book.name
                local zero = math.max(0, start_index - 1)
                local client, meta_cache = self.client, self.meta_cache
                local forked = self:_spawnNetTask(function()
                    guard(function() client:saveBookProgress(book, zero) end)
                    guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time()) end)
                end)
                if not forked then
                    -- 没有 fork 的老环境：只写本地书架，不在 UI 线程发请求
                    Plog.dlogw("sync_comic_report", "skip reason=no_fork index=%d", start_index)
                    guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time()) end)
                end
            end)
            -- 后台预取后续话（本话已在磁盘上，从下一话开始）
            self:_prefetchComicChapters(book, chapters, last_ch + 1, batch)
            -- 0.6.265（#13）：原来只朝后预取，补上前两话，回翻不再现下现等。
            local prev_to = math.min(2, start_index - 1)
            if prev_to >= 1 then
                self:_prefetchComicChapters(book, chapters,
                    math.max(1, start_index - prev_to), prev_to)
            end
            -- 0.6.148（D3）：本话如果不是完整包（预算截断/部分图失败），
            -- 在用户读到别的话之后后台整包重建补齐。这就是原代码注释里
            -- 提到、却从来没有实现过的 _comicExtendIfNeeded。
            self:_comicExtendIfNeeded(book, chapters, start_index, 0)
            -- 0.6.259：交给 KOReader 之前再验一次包。半截包/空包会让 DocumentRegistry
            -- 报「格式不支持」并**拆掉当前阅读器**（真机就是翻下一话时弹格式错误、
            -- 然后掉回书架）。提前拦掉：删坏包 + 提示，留在本话，下一轮按未命中重下。
            if not ComicCache.packOk(path) then
                Plog.dlogw("comic_open", "bad_pack index=%d", start_index)
                guard(os.remove, path)
                ComicCache.clearDone(path)
                ComicCache.clearMan(path)
                guard(function()
                    MessageBox.toast(T(_("这一话的文件不完整，已重新排队下载")), 2.5)
                end)
                return
            end
            -- 0.6.138：换文档必须走冻结重绘那条路（_openHtmlSeamless）。
            -- 原来直接 switchDocument 时旧阅读器一关，底衬（书架/首页）会被画出来
            -- —— 真机反馈的「翻页过程还是闪现我的书架页面」。
            self:_openHtmlSeamless(path, after_open)
            -- 0.6.223：CBZ 图片文档开书不触发 PageUpdate；在门控解除后补画页脚。
            if type(Footer.scheduleComicFooterPaint) == "function" then
                guard(function() Footer.scheduleComicFooterPaint(self, "comic_open") end)
            end
        end

        if ComicCache.packOk(path) then
            -- 0.6.148（D3/D1）：包名只带「话号」，目录重排后可能指向另一话。
            -- 命中前核对身份清单，对不上就当未命中，删了重下（宁可多下一次，不可错图）。
            local cur_ch = chapters[start_index]
            local ok_id, why = ComicCache.identityOk(path, book.bookUrl or book.name,
                (cur_ch and (cur_ch.url or cur_ch.chapterUrl)) or "")
            if ok_id then
                Plog.dlog("comic_open", "hit=local skip_download id=%s", tostring(why))
                openIt()
                return
            end
            Plog.dlogw("comic_open", "identity_mismatch index=%d why=%s", start_index, tostring(why))
            guard(os.remove, path)
            ComicCache.clearDone(path)
            ComicCache.clearMan(path)
        end
        -- 0.6.233：走到这里 = 目标话没有可用本地包，接下来要联网下（几秒到几十秒）。旧行为冻结
        -- 旧正文等包（真机就是「先闪上一话再跳过去」），现在整屏换加载牌。gate 用屏上文档而不是
        -- SHARED.index/SHARED.book（关书换书会清 nil），按「同 stem + 不同话号」识别同书跨话。
        local _doc = tostring(SHARED.txt_path or "")
        local _doc_stem = _doc:match("([^/\\]+)_%d+%.cbz$")
        -- 0.6.267（#3）：首次开漫画时屏上没有旧文档（_doc == ""），以前这条 gate 判 false，
        -- 于是用户在首页/书架上干等，还会冒出「切换章节」卡。现在首次开书同样先换白屏加载牌。
        local _stem = tostring(bookCacheStem(book) or "")
        local _plate_wanted = (_doc == "")
            or (_doc_stem ~= nil and _doc_stem == _stem and _doc ~= path)
        Plog.dlog("comic_plate", "gate wanted=%s prev=%s doc=%s path=%s",
            tostring(_plate_wanted), tostring(_plate_prev),
            tostring(_doc:match("[^/\\]+$")), tostring(path:match("[^/\\]+$")))
        if _plate_wanted then
            local _pch = chapters[start_index]
            local _ptitle = tostring((_pch and (_pch.title or _pch.name)) or start_index)
            guard(function()
                ComicPlate.show{
                    key = _plate_book_key .. "#" .. tostring(start_index),
                    title = T(_("正在加载 %1"), _ptitle),
                    sub = tostring(book.name or ""),
                    -- 0.6.271（#2）：下包期间点屏幕中间 = 呼出工具栏（真机上这十几秒
                    -- 以前是死的，既不能回书架也不能看设置）。
                    on_tap = function() self:_plateTapOpenMenu() end,
                }
            end)
            Plog.dlog("comic_plate", "show index=%d from=%s", start_index, tostring(_plate_prev))
        end
        -- 老版本直接写最终路径留下的残包：必须清掉，否则这次打包 rename 会撞上它
        if lfs.attributes(path, "mode") == "file" then
            guard(os.remove, path)
            ComicCache.clearDone(path)
            Plog.dlogw("comic_open", "drop_broken_pack path=%s", tostring(path))
        end

        -- 只下当前这一话：一话一包，点书到出画面从「N 话图」缩短到「一话图」
        local opts = { path = path, first = start_index, last = start_index,
            budget = budget, pages_limit = pages_limit }
        -- 0.6.160（D28）：兜底两档。quick=true 只抓首屏若干页 + 12s 预算，拿到一页就开，余下交
        -- _comicExtendIfNeeded 后台重建（主线程冻结上限从 30s/90s 压到 ~12s）；
        -- quick=false 是 fork 起不来时的整包同步兜底。
        local function fallbackSync(quick)
            if not still_current() then
                drop_stale("fallback", "left_before_fallback")
                return
            end
            local o = opts
            if quick then
                o = {
                    path = path, first = start_index, last = start_index,
                    budget = math.min(budget or 12, 12),
                    pages_limit = ((pages_limit or 0) > 0) and pages_limit or 6,
                }
            end
            local images, chs, err = packComicRange(self, book, chapters, o)
            if not images or images == 0 then
                local body, hint = readable_error_parts(tostring(err or ""))
                Plog.dlogw("comic_open", "fail index=%d err=%s", start_index, tostring(err))
                -- 同步兜底可能又跑 12s，期间用户已经离开：结果静默丢弃，
                -- 不在新书/首页上弹旧书的失败提示。
                if not still_current() then
                    drop_stale("fallback_error", "left_during_fallback")
                    return
                end
                -- 0.6.217：文案从「下载失败」改为「加载失败」：失败原因可能是
                -- 后端无图/打包失败/超时，不只是网络下载。只有仍停留在本书时才提示。
                if body == _("没有下载到任何图片") or body == "" then
                    body = _("当前话没有下载到图片")
                end
                guard(function() ComicPlate.close("pack_failed") end)
                self:showInfo{ title = _("漫画加载失败"), msg = body, note = hint }
                return
            end
            if not still_current() then
                drop_stale("fallback_open", "left_after_fallback")
                return
            end
            Plog.dlog("comic_open", "%s index=%d images=%d chapters=%d bytes=%d",
                quick and "emergency_open" or "downloaded",
                start_index, images, chs, tonumber(lfs.attributes(path, "size")) or 0)
            openIt()
        end
        -- 0.6.223：统一异步下包入口（原来首话冷开和预取超时各写一份 fork+轮询，跳章只会干等）。
        -- 超时先取消后台 worker（避免两个进程写同一 .part），再用同一套快速包先打开当前话。
        local function quickPackOpts()
            return {
                path = path, first = start_index, last = start_index,
                budget = math.min(budget or 12, 12),
                pages_limit = ((pages_limit or 0) > 0) and pages_limit or 6,
            }
        end
        local function startAsyncPack(pack_opts, fallback_quick)
            if not still_current() then
                drop_stale("async_start", "left_before_pack")
                return
            end
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
                packComicRange(self, book, chapters, pack_opts)
            end, false)
            if not (ok_fork and type(pid) == "number") then
                Plog.dlogw("comic_open", "async fork_failed index=%d", start_index)
                fallbackSync(fallback_quick)
                return
            end
            Plog.dlog("comic_open", "async fork pid=%s index=%d quick=%s",
                tostring(pid), start_index, tostring(fallback_quick and true or false))
            waitToast()
            local started = os.time()
            SHARED._comic_open_fork = { path = path, pid = pid, started = started }
            Poll.every(0.4, function()
                if not still_current() then
                    drop_stale("poll_pack", "left_while_packing")
                    return false
                end
                if ComicCache.packOk(path) then
                    Plog.dlog("comic_open", "async done index=%d bytes=%d wait=%ds quick=%s",
                        start_index, tonumber(lfs.attributes(path, "size")) or 0,
                        os.time() - started, tostring(fallback_quick and true or false))
                    if SHARED._comic_open_fork and SHARED._comic_open_fork.pid == pid then
                        SHARED._comic_open_fork = nil
                    end
                    openIt()
                    return false
                end
                local alive = not ffiutil.isSubProcessDone(pid, false)
                if (not alive) or (os.time() - started > 90) then
                    Plog.dlogw("comic_open", "async failed index=%d alive=%s wait=%ds",
                        start_index, tostring(alive), os.time() - started)
                    if SHARED._comic_open_fork and SHARED._comic_open_fork.pid == pid then
                        SHARED._comic_open_fork = nil
                    end
                    if alive then
                        guard(function() ffiutil.terminateSubProcess(pid, false) end)
                        guard(function() LocalUtil.reapSubProcessAsync(pid, 1) end)
                        Plog.dlogw("comic_open", "fallback_kill pid=%s index=%d", tostring(pid), start_index)
                    end
                    local part = path .. ".part"
                    if lfs.attributes(part, "mode") == "file" then
                        local stale = part .. ".stale"
                        guard(os.remove, stale)
                        if guard(os.rename, part, stale) then
                            Plog.dlogw("comic_open", "part_isolated path=%s", stale)
                        end
                    end
                    fallbackSync(true)
                    return false
                end
                return true
            end)
        end
        -- 0.6.158：这一话已经在后台预取 worker 里排队/下载时，不再单独 fork 一个进程。
        -- 两个子进程同时写同一个 .part/.cbz，会出现图错、IO 打满，真机表现为
        -- 「连续翻页多了越来越卡，其他按钮都没反应」。交给 worker 产出，这里只等包出现。
        local pref_key = tostring(book.bookUrl or book.name or "")
        local cjob = SHARED._comic_job
        if cjob and not cjob.cancelled and cjob.key == pref_key then
            Plog.dlog("comic_open", "wait_prefetch index=%d pid=%s",
                start_index, tostring(cjob.pid))
            self:_prefetchComicChapters(book, chapters, start_index, 1)
            local started = os.time()
            -- 0.6.223：后台 worker 是「整话下载」，当前话排在队尾时可能几十秒都不出包。
            -- 用户主动跳章不能无限干等：最多等 8s（且不超过 comic_open_budget），
            -- 到点取消 worker（先 terminate + 收 .part，避免双写），再用 quick 包先开。
            local wait_cap = math.min(8, math.max(4, tonumber(budget) or 8))
            Poll.every(0.4, function()
                if not still_current() then
                    drop_stale("poll_prefetch", "left_while_waiting")
                    return false
                end
                if ComicCache.packOk(path) then
                    Plog.dlog("comic_open", "prefetch_done index=%d wait=%ds",
                        start_index, os.time() - started)
                    openIt()
                    return false
                end
                local job_alive = (SHARED._comic_job == cjob) and not cjob.cancelled
                local waited = os.time() - started
                if (not job_alive) or waited > wait_cap then
                    Plog.dlogw("comic_open", "prefetch_cut index=%d wait=%ds alive=%s cap=%ds",
                        start_index, waited, tostring(job_alive), wait_cap)
                    self:_cancelComicPrefetch("open_priority")
                    startAsyncPack(quickPackOpts(), true)
                    return false
                end
                return true
            end)
            waitToast()
            return
        end
        -- 0.6.203r2：同一话已经有 fork 在写，就加入等待，绝不起第二个。
        -- 触发场景：下载 15~30s 期间用户再点一次这本书（或「正在取第 N 话」时又点）。
        -- 两条 fork 写同一个 .part，会互相删对方文件，最终 rename 失败 → 整话白下。
        do
            local inflight = SHARED._comic_open_fork
            if inflight and inflight.path == path and inflight.pid then
                local alive = true
                guard(function() alive = not ffiutil.isSubProcessDone(inflight.pid, false) end)
                if alive then
                    local join_started = inflight.started or os.time()
                    Plog.dlog("comic_open", "join_inflight index=%d pid=%s",
                        start_index, tostring(inflight.pid))
                    Poll.every(0.4, function()
                        if not still_current() then
                            drop_stale("poll_join", "left_while_joining")
                            return false
                        end
                        if ComicCache.packOk(path) then
                            Plog.dlog("comic_open", "join_done index=%d wait=%ds",
                                start_index, os.time() - join_started)
                            openIt()
                            return false
                        end
                        local still = true
                        guard(function() still = not ffiutil.isSubProcessDone(inflight.pid, false) end)
                        if (not still) or (os.time() - join_started > 90) then
                            Plog.dlogw("comic_open", "join_failed index=%d wait=%ds",
                                start_index, os.time() - join_started)
                            fallbackSync(true)
                            return false
                        end
                        return true
                    end)
                    waitToast()
                    return
                end
            end
        end
        -- 0.6.150（D7）：首话下包也放子进程，主线程只轮询落盘。
        -- 0.6.223：fork/轮询统一收敛到 startAsyncPack，避免与「预取等待超时」两套逻辑漂移。
        startAsyncPack(opts, false)
    end
end

return M
