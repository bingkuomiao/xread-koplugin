local Paths = require("xread.core.paths")
local Plog = require("xread.core.plog")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local ComicCache = require("xread.cache.comic_cache")
local guard = require("xread.feature.cache.guard")
local M = {}
local LOW_PARALLEL, NORMAL_PARALLEL = 1, 2
local PARALLEL_IMAGES = NORMAL_PARALLEL
local function parallel_limit()
    local ok, Memory = guard(function() return require("xread.uikit.memory") end)
    if ok and Memory and type(Memory.is_low) == "function" then
        local ok_low, low = guard(function() return Memory.is_low() end)
        if ok_low then return low and LOW_PARALLEL or NORMAL_PARALLEL end
    end
    return LOW_PARALLEL
end
local function get_ffiutil()
    local ok, ffiutil = guard(function() return require("ffi/util") end)
    if ok and type(ffiutil) == "table"
        and type(ffiutil.runInSubProcess) == "function"
        and type(ffiutil.isSubProcessDone) == "function"
        and ffiutil.sleep ~= nil then  -- Linux 上 util.sleep = C.sleep（cdata，不能判 type）
        return ffiutil
    end
    return nil
end
local function read_and_remove(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    guard(os.remove, path)
    guard(os.remove, path .. ".tmp")
    if type(data) ~= "string" or data == "" then return nil end
    return data
end
local function drop_job(job)
    if job.out then
        guard(os.remove, job.out)
        guard(os.remove, job.out .. ".tmp")
    end
    if job.errp then
        guard(os.remove, job.errp)
        guard(os.remove, job.errp .. ".tmp")
    end
end
local function write_download_err(errp, err)
    if not errp then return end
    local tmp = errp .. ".tmp"
    local ef = io.open(tmp, "wb")
    local okw = ef and ef:write(tostring(err or "网络错误"))
    local okc = ef and ef:close()
    if okw and okc and os.rename(tmp, errp) then return end
    guard(os.remove, tmp)
end
local function write_image_file(out, data)
    if not out or type(data) ~= "string" or data == "" then return false end
    local tmp = out .. ".tmp"
    guard(os.remove, tmp)
    local f = io.open(tmp, "wb")
    local okw = f and f:write(data)
    local okc = f and f:close()
    if okw and okc and os.rename(tmp, out) then return true end
    guard(os.remove, tmp)
    return false
end
local function launch_job(client, book, j, url, ffiutil)
    local out = os.tmpname()
    -- os.tmpname 在 Linux/LuaJIT 上会先创建一个 0 字节文件；不先删掉，
    -- 子进程失败时父进程会把空文件误读成“下载成功”，最终写入 0 字节图片。
    if out then guard(os.remove, out) end
    local errp = out and (out .. ".err") or nil
    if errp then guard(os.remove, errp) end
    local pid
    if out then
        local ok_fork, child = guard(ffiutil.runInSubProcess, function()
            local data, err = client:downloadImage(url, nil, book.origin, 10)
            if type(data) == "string" and #data > 0 then
                if not write_image_file(out, data) then write_download_err(errp, "写入失败") end
            else
                write_download_err(errp, err)
            end
        end, false)
        if ok_fork and type(child) == "number" then pid = child end
    end
    if not pid then
        local data, err = client:downloadImage(url, nil, book.origin, 10)
        if type(data) == "string" and #data > 0 then
            if not write_image_file(out, data) then write_download_err(errp, "写入失败") end
        else
            write_download_err(errp, err)
        end
    end
    return { j = j, out = out, errp = errp, pid = pid, done = (pid == nil), t0 = os.time() }
end
local function fetch_image_batch(client, book, urls, from_j, count, ffiutil, opts)
    count = tonumber(count) or 0
    if count <= 0 then return {} end
    opts = type(opts) == "table" and opts or {}
    local on_result, should_stop = opts.on_result, opts.should_stop
    local max_par = tonumber(opts.max_parallel) or parallel_limit()
    if max_par < 1 then max_par = 1 end
    if max_par > count then max_par = count end
    local last_j = from_j + count - 1
    local active, pending, results = {}, {}, {}
    local pending_n = 0
    local next_launch, next_flush = from_j, from_j
    local stopped = false
    while true do
        if should_stop and should_stop() then stopped = true end
        if not stopped then
            while next_launch <= last_j do
                local cap = max_par
                if opts.launch_cap then
                    local cap_v = opts.launch_cap()
                    if cap_v then cap = math.min(cap, tonumber(cap_v) or cap) end
                end
                if #active + pending_n >= cap then break end
                local job = launch_job(client, book, next_launch, urls[next_launch], ffiutil)
                next_launch = next_launch + 1
                if job.done then
                    pending[job.j] = job
                    pending_n = pending_n + 1
                    break  -- 同步兜底先按序刷出去，别一口气下载整个窗口
                end
                active[#active + 1] = job
            end
        end
        local progressed = false
        while pending[next_flush] do
            local job = pending[next_flush]
            pending[next_flush] = nil
            pending_n = pending_n - 1
            local data = job.out and read_and_remove(job.out) or nil
            local err = nil
            if data and #data < 100 then
                err = "图片过小"
                data = nil
            end
            if not data and job.errp then
                err = read_and_remove(job.errp) or err
            elseif job.errp then
                guard(os.remove, job.errp)
            end
            if not data and not err and job.timed_out then err = "超时" end
            local j = next_flush
            next_flush = next_flush + 1
            progressed = true
            if on_result then
                on_result(j, data, err)
            else
                results[#results + 1] = { j = j, data = data, err = err }
            end
            if should_stop and should_stop() then stopped = true break end
        end
        if stopped or next_flush > last_j then break end
        local idx = 1
        while idx <= #active do
            local job = active[idx]
            local ok_done, done = guard(ffiutil.isSubProcessDone, job.pid, false)
            if not (ok_done and done) and os.time() - (job.t0 or 0) > 15 then
                guard(ffiutil.terminateSubProcess, job.pid)
                guard(ffiutil.isSubProcessDone, job.pid, true)
                job.timed_out, done = true, true
            end
            if done then
                job.done = true
                table.remove(active, idx)
                pending[job.j] = job
                pending_n = pending_n + 1
                progressed = true
            else
                idx = idx + 1
            end
        end
        if not progressed then guard(function() ffiutil.sleep(0.05) end) end
    end
    if stopped then
        for _, job in ipairs(active) do
            if not job.done and job.pid then
                guard(ffiutil.terminateSubProcess, job.pid)
                guard(ffiutil.isSubProcessDone, job.pid, true)
            end
            drop_job(job)
        end
        for _, job in pairs(pending) do drop_job(job) end
    end
    return results
end
M.PARALLEL_IMAGES = PARALLEL_IMAGES
M.parallelImages = parallel_limit
M.fetchImageBatch = fetch_image_batch
M.getFfiUtil = get_ffiutil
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
local BC = {}
local function comicPathOf(book, chapter)
    return BC.BOOK_DIR .. "/" .. BC.bookCacheStem(book) .. "_" .. tostring(chapter) .. ".cbz"
end
local function markComicBook(book)
    if BC.writeComicMark then
        BC.writeComicMark(book, "open_cbz")
    else
        guard(function()
            local p = BC.BOOK_DIR .. "/" .. BC.bookCacheStem(book) .. "_.comic"
            local t = p .. ".tmp"
            local f = io.open(t, "w")
            local okw = f and f:write(tostring(os.time()))
            local okc = f and f:close()
            if okw and okc and os.rename(t, p) then return end
            guard(os.remove, t)
        end)
    end
end
local function packComicRange(self, book, chapters, opts)
    local Archiver = require("ffi/archiver")
    local path = opts.path
    local tmp = path .. ".part"
    guard(os.remove, tmp)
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
    local ffiutil = get_ffiutil()
    local total_img, total_ch = 0, 0
    local failed_total = 0
    local first_expect = 0
    local truncated = false
    local ok_loop, loop_err_id, loop_err_text = guard(function()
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
                    local emsg = tostring(html or "")
                    local permanent = emsg:find("400", 1, true) or emsg:find("bookSource", 1, true)
                    if permanent then
                        perm_fail_mark(book)
                        Plog.dlogw("comic_pack", "chapter_fail_permanent i=%d msg=%s", i, emsg)
                        break
                    else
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
                    local function accept(j, data, err)
                        if data then
                            n = n + 1
                            arc:addFileFromMemory(string.format("%04d_%04d.jpg", i, j), data, mtime)
                            total_img = total_img + 1
                        else
                            failed = failed + 1
                            failed_total = failed_total + 1
                            if failed <= 2 then
                                Plog.dlogw("comic_img_fail", "url=%s err=%s",
                                    tostring(urls[j]), tostring(err or "网络错误"))
                            end
                        end
                    end
                    local limit_logged = false
                    local function should_stop()
                        if pages_limit > 0 and n >= pages_limit then
                            if not limit_logged then
                                limit_logged = true
                                Plog.dlogd("comic_pack", "pages_limit i=%d n=%d limit=%d", i, n, pages_limit)
                            end
                            return true
                        end
                        return deadline ~= nil and os.time() > deadline
                    end
                    if #urls >= 2 and ffiutil then
                        fetch_image_batch(self.client, book, urls, 1, #urls, ffiutil, {
                            max_parallel = parallel_limit(),
                            should_stop = should_stop,
                            launch_cap = function()
                                if pages_limit > 0 then
                                    return math.max(0, pages_limit - n)
                                end
                            end,
                            on_result = accept,
                        })
                    else
                        for j = 1, #urls do
                            if should_stop() then break end
                            local data, err = self.client:downloadImage(urls[j], nil, book.origin, 10)
                            accept(j, data, err)
                        end
                    end
                    if n > 0 then total_ch = total_ch + 1 end
                    if failed > 0 or (pages_limit > 0 and n < #urls) then truncated = true end
                    Plog.dlogd("comic_pack", "chapter i=%d urls=%d ok=%d failed=%d",
                        i, #urls, n, failed)
                else
                    Plog.dlogw("comic_pack", "chapter i=%d raw_error=%s", i, tostring(html))
                end
            end
        end
    end)
    guard(arc.close, arc)
    if not ok_loop then
        guard(os.remove, tmp)
        return 0, 0, tostring(loop_err_text or loop_err_id)
    end
    if total_img == 0 then
        guard(os.remove, tmp)      -- 不留 0 图片的坏 cbz
        return 0, 0, "没有下载到任何图片"
    end
    if opts.last > #chapters then truncated = true end
    if not os.rename(tmp, path) then
        guard(os.remove, tmp)
        return 0, 0, "无法写入漫画文件"
    end
    if truncated then
        ComicCache.clearDone(path)
    else
        ComicCache.markDone(path, total_img)
    end
    local ch0 = chapters[opts.first]
    ComicCache.writeMan(path, {
        book = book.bookUrl or book.name,
        chapter = ch0 and (ch0.url or ch0.chapterUrl) or "",
        index = opts.first,
        pages = total_img,
        total = first_expect,
        chs = total_ch,
        complete = (not truncated) and (total_img >= first_expect and first_expect > 0),
        partial_ok = total_img > 0 and ((not truncated) or failed_total == 0),
    })
    guard(function() BC.SHARED.services.comic_open.scheduleTrim(self, book, opts.first, true) end)
    return total_img, total_ch, nil, not truncated
end
local install_remove, install_download, install_cache, install_comic
function M.init(env)
    BC.BOOK_DIR = Paths.bookDir(); BC.SHARED = env.SHARED
    BC.bookCacheStem = env.bookCacheStem
    BC.writeComicMark = env.writeComicMark
end
M.comicPathOf = comicPathOf
M.markComicBook = markComicBook
M.packRange = packComicRange
return M
