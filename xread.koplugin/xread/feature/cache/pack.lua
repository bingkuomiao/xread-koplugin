-- xread.koplugin/xread/feature/cache/pack.lua
-- 漫画三件套：一话的本地包路径、漫画标记落盘、[first..last] 区间打包成 CBZ。
-- 原来在 feature_book_cache.lua 文件头，被预取 / 额度回收 / 下载并打开三条链路共用；
-- 0.7.2 独立成模块，env 上的绑定改由 init(env) 落到模块内的 BC 表，调用点签名不变。
local Paths = require("xread.core.paths")
local Plog = require("xread.core.plog")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local ComicCache = require("xread.cache.comic_cache")
local Err = require("xread.core.err")
local guard = require("xread.feature.cache.guard")

local M = {}

-- 0.7.26：自适应并发 + 滚动下载池。
-- 低内存档保持 2 路（照顾 KPW3），普通档 3 路；并发窗口随已完成任务滚动补位，
-- 不再等「一批全结束」才发下一批。结果按 j 顺序流式交给调用方，落盘后的临时
-- 文件也按序读取释放，常驻内存仍只有 1 张图量级（其余在子进程/临时文件中）。
local LOW_PARALLEL, NORMAL_PARALLEL = 2, 3
local PARALLEL_IMAGES = NORMAL_PARALLEL
local function parallel_limit()
    local ok, Memory = guard(function() return require("xread.xreadui.memory") end)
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
    return data
end

local function drop_job(job)
    if job.out then guard(os.remove, job.out) end
    if job.errp then guard(os.remove, job.errp) end
end

local function launch_job(client, book, j, url, ffiutil)
    local out = os.tmpname()
    local errp = out and (out .. ".err") or nil
    local pid
    if out then
        local ok_fork, child = guard(ffiutil.runInSubProcess, function()
            local data, err = client:downloadImage(url, nil, book.origin, 10)
            if data then
                local f = io.open(out, "wb")
                if f then f:write(data); f:close() end
            else
                local ef = io.open(errp, "wb")
                if ef then ef:write(tostring(err or "网络错误")); ef:close() end
            end
        end, false)
        if ok_fork and type(child) == "number" then pid = child end
    end
    if not pid then
        -- fork 不可用：退回同步下载，保持旧行为可工作
        local data, err = client:downloadImage(url, nil, book.origin, 10)
        if out and data then
            local f = io.open(out, "wb")
            if f then f:write(data); f:close() end
        elseif errp and not data then
            local ef = io.open(errp, "wb")
            if ef then ef:write(tostring(err or "网络错误")); ef:close() end
        end
    end
    return { j = j, out = out, errp = errp, pid = pid, done = (pid == nil), t0 = os.time() }
end

--- 滚动并发下载 [from_j .. from_j+count-1] 的图片。
--- 返回按 j 升序的 { j=, data=, err= }；传 opts.on_result(j,data,err) 时逐张流式
--- 回调（不积攒整批图片数据）。opts.should_stop / opts.max_parallel 可选。
--- 子进程只负责下载并落临时文件；fork 失败会当场退回同步下载，
--- 保证单张超时/异常时不会丢页、不会改变调用方口径。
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
            if not data and job.errp then
                err = read_and_remove(job.errp)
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
                -- 单张客户端超时 10s；再兜一层，避免子进程异常卡死拖住整话
                guard(ffiutil.terminateSubProcess, job.pid)
                guard(ffiutil.isSubProcessDone, job.pid, false)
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
                guard(ffiutil.isSubProcessDone, job.pid, false)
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

-- packComicRange 原文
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
    local ffiutil = get_ffiutil()
    local total_img, total_ch = 0, 0
    -- 0.6.148（D3）：本话「应该有几张图」——清单里用它判断包是否下全
    local first_expect = 0
    -- 是否有截断（超时预算 / 页数上限 / 有图下载失败）：只有全下齐才算「完整」
    local truncated = false
    -- 用 pcall 包住整个下载 + 写包过程：任何异常都必须能走到 arc:close()，
    -- 否则 libarchive 句柄泄漏，并留下半个 .cbz（下次会被当成完整缓存直接打开）。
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
                    local function accept(j, data, err)
                        if data then
                            n = n + 1
                            arc:addFileFromMemory(string.format("%04d_%04d.jpg", i, j), data, mtime)
                            total_img = total_img + 1
                        else
                            failed = failed + 1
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
                        -- 单张或并发不可用：保持旧串行路径
                        for j = 1, #urls do
                            if should_stop() then break end
                            local data, err = self.client:downloadImage(urls[j], nil, book.origin, 10)
                            accept(j, data, err)
                        end
                    end
                    -- 静默下载：不弹进度框，点书后直接等正文打开（避免弹窗挡住操作）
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
        -- 0.7.19：返回原文（第三个返回值）给上层弹窗，E 号只进日志
        return 0, 0, tostring(loop_err_text or loop_err_id)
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
        index = opts.first,
        pages = total_img,
        total = first_expect,
        chs = total_ch,
        complete = (not truncated) and (total_img >= first_expect and first_expect > 0),
    })
    -- 0.6.235：这一话落盘就按额度收一次，别攒到关书（关书前能涨到几百 MB）
    -- 0.7.15：开书首包走 force —— 这是「窗口刚挪位」的那一拍，必须真扫一次；
    -- 之后的预取落盘共用节流窗口，避免连落几话时在同一帧里叠三次全扫。
    guard(function() self:trimComicCache(book, opts.first, true) end)
    return total_img, total_ch, nil, not truncated
end

--- 0.6.150（D8）：漫画预取「一本书一条队列 + 单 worker」。旧实现两处硬伤：停止条件用
--- SHARED.open_path（换话时 onCloseDocument 清掉，队列死掉，下一话退回同步下载）；每次打开
--- 新起队列，切话时旧队列子进程无人回收成僵尸。现在 job 绑 bookKey，切话只追加范围，
--- 真离开/删书/换书才 cancel（terminate + 非阻塞 waitpid + 清 .part 残片）。

local install_remove, install_download, install_cache, install_comic


--- 把 env 上的绑定落到模块内的 BC 表（setup 期调用一次）。
function M.init(env)
    BC.BOOK_DIR = Paths.bookDir()
    BC.bookCacheStem = env.bookCacheStem
    BC.writeComicMark = env.writeComicMark
end

M.comicPathOf = comicPathOf
M.markComicBook = markComicBook
M.packRange = packComicRange

return M
