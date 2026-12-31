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
local active_exports = {}
local task_seq = 0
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
        if not book then
            SHARED.services.feedback.showInfo(self, _("没有可下载的书"))
            return
        end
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
        Trapper:wrap(function()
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
            local prog_file = BOOK_DIR .. "/" .. stem .. ".exportprog." .. task_id
            local res_file = BOOK_DIR .. "/" .. stem .. ".exportres." .. task_id
            export_entry.prog_file, export_entry.res_file = prog_file, res_file
            guard(os.remove, prog_file)
            guard(os.remove, res_file)
            local client, cache = self.client, self.chapter_cache
            local function writeProg(done, state)
                local f = io.open(prog_file .. ".tmp", "w")
                if not f then return end
                local okw = f:write(string.format("done=%d total=%d state=%s", done, total, state))
                local okc = f:close()
                if not (okw and okc and os.rename(prog_file .. ".tmp", prog_file)) then
                    guard(os.remove, prog_file .. ".tmp")
                end
            end
            local function writeResult(tag, payload)
                local f = io.open(res_file .. ".tmp", "w")
                if not f then return end
                local okw = f:write(tostring(tag) .. "\n" .. tostring(payload or "") .. "\n")
                local okc = f:close()
                if not (okw and okc and os.rename(res_file .. ".tmp", res_file)) then
                    guard(os.remove, res_file .. ".tmp")
                end
            end
            writeProg(0, "run")
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
                local function getContent(i, ch)
                    local cached = cache:get(book, i, XUtil.chapterUrl(ch))
                    if cached and cached ~= "" then return cached end
                    local ok, text = guard(function() return client:getBookContent(ch, book) end)
                    if ok and type(text) == "string" and text ~= "" then
                        guard(function() cache:put(book, i, text, XUtil.chapterUrl(ch)) end)
                        return text
                    end
                    return nil       -- nil = 该章失败，由 book_export 统计并计入门槛
                end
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
                guard(os.remove, prog_file .. ".tmp")
                release_export()
                SHARED.services.feedback.showInfo(self, { title = _("下载失败"), msg = _("当前环境不支持后台任务") })
                return
            end
            local LC = SHARED.services.lifecycle
            local task_scope = LC and LC.task("download:" .. tostring(task_id or stem), LC.app())
            local task_closed = false
            local function close_task()
                if task_scope and not task_closed then task_closed = true; LC.close(task_scope, "done") end
            end
            SHARED.services.subproc.track(pid, prog_file, task_scope)
            if task_scope and LC and type(LC.add_cleanup) == "function" then
                LC.add_cleanup(task_scope, function()
                    guard(os.remove, res_file)
                    guard(os.remove, res_file .. ".tmp")
                    guard(os.remove, prog_file .. ".tmp")
                end)
            end
            Trapper:clear()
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
            local progress_ok, progress_err = Err.safe(
                "cache", "export.progress", { book = book.name }, function()
            local deadline = os.time() + math.max(180, total * 30)
            local last_done, last_t = init_done, 0
            local user_aborted = false
            local ui_dead = false
            local done_seen = false
            local child_exited = false
            while os.time() < deadline do
                local text = ""
                local pf = io.open(prog_file, "r")
                if pf then
                    text = pf:read("*a") or ""
                    pf:close()
                end
                local state = text:match("state=(%w+)")
                local done = tonumber(text:match("done=(%d+)")) or 0
                if state == "end" then done_seen = true; break end
                -- 子进程异常退出时不能继续空等到章节数 * 30 秒。
                local alive = true
                guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
                if not alive then child_exited = true; break end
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
                        return { go = go_on }
                    end) }
                    local box = ui_res[1]
                    if box == nil then
                        ui_dead = true
                    elseif type(box) == "table" and box.go == false then
                        user_aborted = true
                        break
                    end
                else
                    ProgressToast.yield_slice(0.2)
                end
            end
            local timed_out = (not done_seen) and (not child_exited) and (not user_aborted) and os.time() >= deadline
            reapSubProcess(pid, user_aborted or timed_out)
            if user_aborted then
                guard(os.remove, prog_file)
                guard(os.remove, res_file)
                release_export()
                MessageBox.toast(_("已取消下载"), 2)
                close_task()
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
            close_task()
            if tag ~= "ok" or payload == "" then
                SHARED.services.feedback.showInfo(self, { title = _("下载失败"), msg = readable_error(payload) })
                close_task()
                return
            end
            local size = fileSize(payload)
            guard(function() SHARED.services.local_books.saveLocalCover(self, book, payload) end)
            if Autotest.enabled() then
                Autotest.logf("download_done path=%s", tostring(payload))
            end
            local human = XUtil.humanSize(size)
            MessageBox.toast(T(_("「%1」下载完成 · 共 %2 章 · %3 · 可在 KOReader 文件管理器打开"),
                tostring(book.name or ""), tostring(total), human), 3.5)
                close_task()
            end)
            ProgressToast.close()
            Trapper:clear()
            release_export()
            if not progress_ok then
                close_task()
                Err.safe("cache", "export.reap", { book = book.name },
                    function() reapSubProcess(pid, true) end)
                logger.warn("xread download progress error:", tostring(progress_err))
                SHARED.services.feedback.showInfo(self, {
                    title = _("下载失败"),
                    msg = _("下载中断，进度窗口异常，已清理"),
                    note = _("可再点一次「下载」；仍失败请到设置里导出诊断包。"),
                })
            end
        end)
    end
end
return M
