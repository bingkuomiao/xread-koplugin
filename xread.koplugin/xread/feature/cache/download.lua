-- xread.koplugin/xread/feature/cache/download.lua
-- 正文「下载」：把整本书导出为 EPUB 到 Kindle/KOReader 本地文档目录（后端无整本接口，
-- 按目录逐章取正文，优先用本地章节缓存，联网拉取带重试）。
-- 0.7.2：从 feature_book_cache.lua 的 install_download 整块搬出，行为不变。
local Autotest = require("xread.core.autotest")
local Trapper = require("ui/trapper")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local ffiutil = require("ffi/util")
local BookExport = require("xread.book.book_export")
local ProgressToast = require("xread.panels.progress_toast")
local MessageBox = require("xread.panels.message_box")
local Err = require("xread.core.err")
local Paths = require("xread.core.paths")
local XUtil = require("xread.core.util")
local guard = require("xread.feature.cache.guard")
local M = {}
-- 0.7.68：下载单飞锁。按 bookCacheStem(book) 记录正在进行的导出任务；同一本书在
-- 导出完成/取消前再次点「下载」只重显已有进度卡，不再 fork 第二个子进程。
-- 旧实现两次导出共用 <stem>.exportprog/.exportres 和同一个临时成品文件，互相
-- os.remove/覆盖，最后两边都读不到结果而判「下载失败」。
local active_exports = {}
local task_seq = 0
-- 读进度文件：done / total / state（文件缺失或损坏时返回 0,0,nil）
local function readProgressFile(path)
    local f = path and io.open(path, "r")
    if not f then return 0, 0, nil end
    local text = f:read("*a") or ""
    f:close()
    local done = tonumber(text:match("done=(%d+)")) or 0
    local total = tonumber(text:match("total=(%d+)")) or 0
    local state = text:match("state=(%w+)")
    return done, total, state
end
local function progressText(done, total)
    total = tonumber(total) or 0
    done = tonumber(done) or 0
    local pct = total > 0 and math.floor(done / total * 100) or 0
    return T(_("正在下载 %1%（%2/%3）"), tostring(pct), tostring(done), tostring(total))
end
function M.setup(env)
    local XRead = env.XRead; local _doDownloadBook
    local SHARED = env.SHARED; local api = SHARED.services.cache_ops or {}; SHARED.services.cache_ops = api
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local readable_error = env.readable_error
    local reapSubProcess = env.reapSubProcess
    -- 同一本书已有导出在跑：只把现有进度卡重新显示出来（原轮询协程会继续
    -- 通过 ProgressToast.update 刷新这张卡），绝不新起第二个导出进程。
    local function reshowActiveExport(act)
        local done, total = readProgressFile(act.prog_file)
        if total <= 0 then total = tonumber(act.total) or 0 end
        if (tonumber(act.total) or 0) > total then total = tonumber(act.total) end
        if total > 0 and done > total then done = total end
        ProgressToast.show(progressText(done, total), {
            buttons = true, wait_button = true,
            key = "download:" .. tostring(act.stem or ""),
        })
    end
    function api.downloadBookToDevice(self, book)
        -- os.clock 是 CPU 时间，空闲时窗口被拉得极长，取消一次之后要等很久才能再点。
        -- 「连点只弹一个框」由 MessageBox 的单实例保证（已有卡在屏上时不重复弹）。
        if not book then
            SHARED.services.feedback.showInfo(self, _("没有可下载的书"))
            return
        end
        -- 0.7.68：正在导出中 → 不再弹确认框、不再起第二个进程，只重显进度卡。
        local active_stem
        guard(function() active_stem = bookCacheStem(book) end)
        local active = active_stem and active_exports[active_stem]
        if active then
            if Autotest.enabled() then
                Autotest.logf("download_dup_guard stem=%s", tostring(active_stem))
            end
            reshowActiveExport(active)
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
                if ok then _doDownloadBook(self, book) end
            end,
        }
    end
    function _doDownloadBook(self, book)
        -- 0.7.68：单飞锁（与 downloadBookToDevice 同一张表，防竞态重复进入）
        local stem_lock
        guard(function() stem_lock = bookCacheStem(book) end)
        if not stem_lock then
            SHARED.services.feedback.showInfo(self, _("无法下载这本书"))
            return
        end
        if active_exports[stem_lock] then
            reshowActiveExport(active_exports[stem_lock])
            return
        end
        task_seq = task_seq + 1
        local task_id = string.format("%d_%d", os.time(), task_seq)
        local export_entry = { stem = stem_lock, task_id = task_id, total = 0,
            prog_file = nil, res_file = nil }
        active_exports[stem_lock] = export_entry
        local function release_export()
            if active_exports[stem_lock] == export_entry then
                active_exports[stem_lock] = nil
            end
        end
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
                release_export()
                SHARED.services.feedback.showInfo(self, { title = _("下载失败"), msg = _("无法获取目录") })
                return
            end
            local total = #chapters
            local stem = bookCacheStem(book)
            export_entry.total = total
            -- 0.7.68：进度/结果文件名带任务号（task_id），只由本任务读写与清理：
            -- 杜绝旧共享文件名被另一次导出删掉/覆盖，或读到上一次残留进度（首帧 31%）。
            local prog_file = BOOK_DIR .. "/" .. stem .. ".exportprog." .. task_id
            local res_file = BOOK_DIR .. "/" .. stem .. ".exportres." .. task_id
            export_entry.prog_file, export_entry.res_file = prog_file, res_file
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
                release_export()
                SHARED.services.feedback.showInfo(self, { title = _("下载失败"), msg = _("当前环境不支持后台任务") })
                return
            end
            -- 先关掉上面那条「正在准备目录…」：Trapper:clear() 会把它从窗口栈上摘掉，
            -- 否则它会一直压在进度框上面（看着像进度框没出来、旧的提示一直不消失）。
            Trapper:clear()
            -- 进度框：只建一次，文字原地刷新（见 xread/panels/progress_toast.lua 里的说明）。
            -- 原来是每轮 Trapper:info(nil) —— 它会新建一个空文字 InfoMessage，
            -- 真机上就是「进度框不停闪 + 反复出现空框」。
            -- 0.7.68：建卡前先读一次本任务的进度文件，把真实进度直接建进首帧卡里，
            -- 不再先用「0/0」建卡再被同 tick 的 update 覆盖（首帧残影）。
            local init_done = readProgressFile(prog_file)
            if init_done > total then init_done = total end
            if Autotest.enabled() then
                Autotest.logf("download_start stem=%s task=%s init=%d/%d",
                    tostring(stem), tostring(task_id), init_done, total)
            end
            ProgressToast.show(progressText(init_done, total), {
                buttons = true, wait_button = true,
                key = "download:" .. tostring(stem),
            })
            -- 旧实现异常会穿透到 Trapper:wrap，进度卡没有 finally，会一直压在屏上，
            -- 表现为「导出/导入进度弹窗卡住不消失」。
            local progress_ok, progress_err = Err.safe(
                "cache", "export.progress", { book = book.name }, function()
            local deadline = os.time() + math.max(180, total * 30)
            local last_done, last_t = init_done, 0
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
                release_export()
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
                SHARED.services.feedback.showInfo(self, { title = _("下载失败"), msg = readable_error(payload) })
                return
            end
            local size = fileSize(payload)
            -- 顺手把封面存到 EPUB 旁边：本地书架（含离线）就能显示和「我的书架」一样的封面
            guard(function() SHARED.services.local_books.saveLocalCover(self, book, payload) end)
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
            release_export()
            if not progress_ok then
                Err.safe("cache", "export.reap", { book = book.name },
                    function() reapSubProcess(pid, true) end)
                logger.warn("xread download progress error:", tostring(progress_err))
                SHARED.services.feedback.showInfo(self, {
                    title = _("下载失败"),
                    msg = _("下载中断，进度窗口异常，已清理"),
                    -- 错误号只进日志（[ERR] 行），弹窗里不再拿 E 号当提示给用户看
                    note = _("可再点一次「下载」；仍失败请到设置里导出诊断包。"),
                })
            end
        end)
    end
    -- 正文里的「删除」直接删当前书；没有传入书时才列书单供选择
end
return M
