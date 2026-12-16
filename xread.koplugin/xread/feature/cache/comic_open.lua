-- xread.koplugin/xread/feature/cache/comic_open.lua
-- 漫画链路：取消预取、按话后台预取（子进程 + 轮询落盘）、额度回收留最近几话、
-- 点开漫画时「下载当前话并打开」（当前话等包，后续话异步成包）。
-- 0.7.2：从 feature_book_cache.lua 的 install_comic 整块搬出，行为不变。
local Plog = require("xread.core.plog")
local Timer = require("xread.core.timer")
local Idle = require("xread.core.idle")
local UIManager = require("ui/uimanager")
local Poll = require("xread.core.poll")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local T = require("ffi/util").template
local ffiutil = require("ffi/util")
local MessageBox = require("xread.ui.message_box")
local ComicLayout = require("xread.reader.comic_layout")
local ComicCache = require("xread.cache.comic_cache")
local ComicReadIndex = require("xread.core.comic_read_index")
local ComicPlate = require("xread.reader.comic_plate")
local LocalUtil = require("xread.core.local_util")
local Paths = require("xread.core.paths")
local Footer = require("xread.reader.reader_footer")
local Archiver = require("ffi/archiver")
local Pack = require("xread.feature.cache.pack")
local guard = require("xread.feature.cache.guard")

local comicPathOf, markComicBook, packComicRange = Pack.comicPathOf, Pack.markComicBook, Pack.packRange

-- 0.7.15：漫画额度回收的节流/看门狗状态（进程级单例；同一时刻只有一本书在读）。
--   key      —— 上次真扫是哪本书（stem），换书不节流，立刻扫
--   at       —— 上次真扫的时刻（墙钟秒，见下面 now_s）
--   around   —— 待补跑那一次的锚点（预取落盘时传进来的 target）
--   cool_until —— 看门狗：单次全扫超预算后，到这个时刻为止只跑 force 回收
local TRIM_GAP, TRIM_SLOW, TRIM_COOL = 1.5, 0.6, 30
local trim_gate = { key = nil, at = 0, around = nil, pending = false, cool_until = 0 }

-- 墙钟秒（带亚秒）：与 core/wall_clock 同源（ffiutil.gettime），但这里不另引一条
-- require —— comic_open 本来就依赖 ffi/util，为一行时间戳新增依赖边不划算（58 棘轮）。
-- 取不到时间就退化成 os.time()：节流窗口变粗（1 秒精度），不会误判成「已过窗口」。
local function now_s()
    local ok, sec, usec = guard(function() return ffiutil.gettime() end)
    if ok and sec then
        return (tonumber(sec) or 0) + (tonumber(usec) or 0) / 1000000
    end
    return os.time()
end

--- 0.7.27：开漫画布局优先走新包身份清单快路径（一话一包：chs=1 且 index/pages
--- 与 zip EOCD 条目数一致），免去打开时整包扫中央目录；老包/多话包回退 ComicLayout.build
--- （已有 path+inode+mtime+size 缓存）。
local function buildLayout(path, start_index)
    local okm, man = guard(function() return ComicCache.readMan(path) end)
    if okm and type(man) == "table" and tonumber(man.chs) == 1
        and tonumber(man.index) == tonumber(start_index) and man.pages > 0
        and ComicCache.zipPages(path) == man.pages then
        Plog.dlogd("comic_open", "layout_fastpath pages=%d", man.pages)
        return { { chapter = start_index, pages = man.pages,
            start_page = 1, end_page = man.pages } }
    end
    return ComicLayout.build(path)
end

--- 0.7.9：按锚点重排预取队列（近的优先、同距话号小的优先）。
-- 纯函数，不碰 SHARED/worker；抽到 setup 外便于单测，也让 M.setup 不越 R7 巨型函数线。
local function order_by_near(order, anchor)
    table.sort(order, function(a, b)
        local da, db = math.abs(a - anchor), math.abs(b - anchor)
        if da ~= db then return da < db end
        return a < b
    end)
    return order
end

--- 0.7.9：生成受保护话号窗口（前一话 + 当前 + 后 ahead 话）。
-- 0.7.15（缓存融合）：形状定义下沉到 JC.window(kind="issue")，与小说章节窗口
-- JC.window(kind="chapter") 同一处维护。这里只保留「漫画往前固定 1 话」这一条业务含义：
-- 0.7.12 起预取往前也只补 1 话，窗口与预取边界必须一致，否则窗口外那话会被
-- comic_keep_issues 留下，目录灰底多亮一格。
local function reading_window(reading, ahead)
    return ComicCache.readingWindow(reading, ahead)
end

--- 0.7.10：跳章裁剪——只保留「锚点窗口 ∪ 指定入队区间」内的话号，其余从队列丢弃。
-- 锚点必须是稳定的 start_index（绝不用 from_index 或未更新的 SHARED.index）：
--  · 陷阱 A：openIt 里往后一批(last_ch+1..+batch)与往前一话(start_index-1)是两次入队，
--    若各自用自己的 from_index 当锚裁剪，后一次的窗口会把前一次刚入队的话删掉。
--    所以两批入队全部完成后统一裁一次，区间作为 ranges 一并传入。
--  · 陷阱 B：wait_prefetch 入队目标话时 SHARED.index 还是跳章前的旧值，用它会把目标话裁掉。
-- @param ranges 数组 {{from,to},...}，本次要保住的入队区间（含端点）
-- @return keep 话号集合, dropped 丢弃数
local function prune_comic_order(job, anchor, ahead, ranges)
    local keep = {}
    for k = -1, ahead do
        local idx = anchor + k
        if idx >= 1 then keep[idx] = true end
    end
    for _r, range in ipairs(ranges or {}) do
        for i = range[1], range[2] do
            if i >= 1 then keep[i] = true end
        end
    end
    local kept = {}
    for _i, idx in ipairs(job.order) do
        if keep[idx] then kept[#kept + 1] = idx end
    end
    local dropped = #job.order - #kept
    job.order = kept
    for idx in pairs(job.queue) do
        if not keep[idx] then job.queue[idx] = nil end
    end
    return keep, dropped
end

--- 0.7.10：跳章裁剪的完整执行（纯逻辑，只碰 job/SHARED 里的 comic 队列态）。
-- 正在下的话若落在集合外：终止子进程 + 清残片，但保留 job 让新话继续下。
-- @return dropped 丢弃数
local function trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)
    local keep, dropped = prune_comic_order(job, anchor, ahead, ranges)
    if dropped <= 0 then return 0 end
    local cur = SHARED.comic_visual
    if job.pid and cur and cur.key == job.key and not keep[tonumber(cur.index)] then
        guard(ffiutil.terminateSubProcess, job.pid)
        guard(LocalUtil.reapSubProcessAsync, job.pid, 1)
        if job.part then
            guard(os.remove, job.part)
            guard(os.remove, job.part .. ".txt")
        end
        job.pid, job.part = nil, nil
        SHARED.comic_visual = nil
    end
    Plog.dlog("comic_prefetch", "trim anchor=%d dropped=%d queued=%d",
        anchor, dropped, #job.order)
    return dropped
end

--- 0.7.10：裁剪封装（模块级，await SHARED/job 由调用方取，避免新增 XRead 方法）。
local function trim_queue(SHARED, job, ahead, anchor, ranges)
    if not job or job.cancelled then return end
    trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)
end

--- 0.7.10：把「所有书的最近窗口」路径并入全局 protect（方案 B）。
-- 话号来源优先本地 comic_read_index；缺失的 stem 用磁盘包名反推的最近一话兜底。
-- 纯函数：path 数组由调用方拼（comicPathOf 闭包），这里只合并话号→路径。
local function extend_global_protect(protect, path_of, ahead, read_idx, fallback_idx)
    -- 话号有两种来源格式：本地文件给裸数字，磁盘包名反推给 {index=,mtime=} 表。
    -- 统一归一化，否则表被当数字参与 idx+k 运算会抛错、整条全局回收被 guard 吞掉。
    local function idx_of(v)
        if type(v) == "table" then return tonumber(v.index) end
        return tonumber(v)
    end
    local seen = {}
    for _i, p in ipairs(protect) do seen[p] = true end
    local stems = {}
    for stem in pairs(read_idx) do stems[#stems + 1] = stem end
    for stem in pairs(fallback_idx) do
        if not idx_of(read_idx[stem]) then stems[#stems + 1] = stem end
    end
    for _i, stem in ipairs(stems) do
        local idx = idx_of(read_idx[stem]) or idx_of(fallback_idx[stem])
        if idx then
            for _k, w in ipairs(reading_window(idx, ahead)) do
                local p = path_of(stem, w)
                if not seen[p] then seen[p] = true protect[#protect + 1] = p end
            end
        end
    end
    return protect
end

--- 0.7.17：本书保护窗口（当前话 -1 .. +ahead，加 pin 的话）。单书裁剪与全局回收
--- 共用同一份形状，只是「以哪一刻的阅读位置为准」不同。
-- @return protect 路径数组, pin 话号或 nil, window 保护话号数组
local function book_protect(P, C)
    local book = C.book
    local reading = C.reading
    local window = reading_window(reading, C.ahead)
    local protect = {}
    local around_in_window = false
    for _i, idx in ipairs(window) do
        protect[#protect + 1] = P.path_of(book, idx)
        if C.around and tonumber(C.around) == idx then around_in_window = true end
    end
    -- around 只在阅读窗口内才 pin；无 reading（pack/close 态）退化为保护 around。
    local pin = C.around and (not reading or around_in_window) and tonumber(C.around) or nil
    if pin then protect[#protect + 1] = P.path_of(book, pin) end
    return protect, pin, window
end

--- 0.7.10：trimComicCache 的核心计算（纯逻辑，依赖全部由参数注入），从 setup 外提以守 R7。
-- 0.7.15：话号落盘（ReadIndex.set）从本函数上移到 trimComicCache —— 节流会跳过本函数，
-- 而话号是全局保护的前提，不能被节流吞掉。
-- 0.7.17：只做「本书目录」这一刀（trimBook）。跨书的全局回收（trimGlobal 扫整个 BOOK_DIR）
-- 拆到 compute_global_trim，由调用方排到空闲期，不和单书裁剪同一帧跑。
-- @param P 依赖包 { ComicCache, ReadIndex, stem_of, path_of, BOOK_DIR }
-- @param C 本次参数 { book, around, reading, spill_keep, quota_mb, ahead }
-- @return del, freed
local function compute_trim(P, C)
    local book, around = C.book, C.around
    local stem = P.stem_of(book)
    P.ComicCache.cleanParts(P.BOOK_DIR, stem)
    local _protect, pin, window = book_protect(P, C)
    local d1, f1, o1 = P.ComicCache.trimBook(P.BOOK_DIR, stem,
        pin, C.spill_keep, C.quota_mb, window)
    if (o1 or 0) > 0 then
        Plog.dlog("comic_trim", "over around=%s pin=%s over=%d spill=%d quota_mb=%d",
            tostring(around), tostring(pin), o1, C.spill_keep, C.quota_mb)
    end
    return d1 or 0, f1 or 0
end

--- 0.7.17：跨书全局回收（方案 B：按所有书的最近窗口保护，话号优先本地文件，
--- 缺记录按磁盘包兜底）。这是全链路最重的一次全目录扫描；从空闲队列跑时按「当时」
--- 的 SHARED.index 重算保护窗口 —— 排队期间用户可能已经翻到别的话或换了书，
--- 用排队那一刻的旧窗口会误删。
-- @return del, freed
local function compute_global_trim(P, C)
    local protect = book_protect(P, {
        book = C.book, around = C.around,
        reading = tonumber(P.SHARED.index), ahead = C.ahead,
    })
    extend_global_protect(protect,
        function(s, idx) return P.BOOK_DIR .. "/" .. s .. "_" .. idx .. ".cbz" end,
        C.ahead, P.ReadIndex.indices(P.BOOK_DIR), P.ComicCache.recentIndexByStem(P.BOOK_DIR))
    local d2, f2 = P.ComicCache.trimGlobal(P.BOOK_DIR, C.quota_mb, protect)
    return d2 or 0, f2 or 0
end

--- 0.7.17：把全局回收排进空闲队列（同键重排只替换成最新参数；max_wait 起算点不重置）。
local function schedule_global_trim(P, C, book, around)
    Idle.schedule("cache.comic.global", function()
        local ok, d2, f2 = guard(function()
            return compute_global_trim(P, { book = book, around = around,
                quota_mb = C.quota_mb, ahead = C.ahead })
        end)
        if ok and (d2 or 0) > 0 then
            Plog.dlog("comic_trim", "global del=%d freed=%d", d2, f2 or 0)
        end
    end, { quiet = 2, max_wait = 20 })
end

--- 0.7.16：回收参数装配（每本书共用同一份配置）。
-- 从 M.setup 里挪出来只有一个原因：M.setup 已在 R7 巨型函数线（700 行）上，
-- 而这几个 getSetting 与 trimComicCache 的入参一一对应，独立成纯装配更好读。
--- @return table C { spill_keep, quota_mb, ahead }
local function trim_opts(self)
    return {
        spill_keep = tonumber(self:getSetting("comic_keep_issues", 3)) or 3,
        -- 额度只有一个：comic_cache_mb。单书 trimBook 与跨书 trimGlobal 用同一个值，
        -- 语义是「单书不得超过全局上限」，不是两个额度（见 doc 第十二节）。
        quota_mb = tonumber(self:getSetting("comic_cache_mb", 128)) or 128,
        ahead = math.max(0, tonumber(self:getSetting("comic_chapters", "2")) or 2),
    }
end

--- 0.7.15：trimComicCache 的节流/看门狗外壳（控制流全部由参数注入，守 R7 巨型函数线）。
-- 顺序要点：话号先落盘（不能被节流吞掉）→ 过闸 → 真扫 → 记时刻/耗时。
-- @param P { ComicCache, ReadIndex, stem_of, BOOK_DIR, SHARED, gate }
-- @param C { book, around, force, spill_keep, quota_mb, ahead }
-- @return del, freed
local function trim_comic_cache(P, C)
    local book, around, force = C.book, C.around, C.force == true
    -- 0.7.18（P2）：延迟拍用排期时捕获的读点（reading_fixed），不再读执行时的
    -- SHARED.index —— 1.5s 内换书会把新书的读点写进旧书话号并给旧书开错保护窗口。
    local reading = C.reading_fixed and tonumber(C.reading) or tonumber(P.SHARED.index)
    local stem = P.stem_of(book)
    if reading then
        guard(function() P.ReadIndex.set(P.BOOK_DIR, stem, reading) end)
    end
    local now, gate = now_s(), P.gate
    local verdict = P.ComicCache.trimGate(gate, stem, now, force, TRIM_GAP)
    if verdict == "defer" then
        gate.around = around
        if not gate.pending then
            gate.pending = true
            local reading_at = reading
            Timer.fire("cache.comic", TRIM_GAP, function()
                local a = gate.around
                gate.pending, gate.key = false, nil
                guard(function() trim_comic_cache(P, { book = book, around = a,
                    reading = reading_at, reading_fixed = true,
                    spill_keep = C.spill_keep, quota_mb = C.quota_mb, ahead = C.ahead }) end)
            end)
        end
        return 0, 0
    end
    if verdict == "cool" then return 0, 0 end
    local ok, del, freed = guard(function()
        return compute_trim(P, { book = book, around = around, reading = reading,
            spill_keep = C.spill_keep, quota_mb = C.quota_mb, ahead = C.ahead })
    end)
    if not ok then return 0, 0 end
    gate.key, gate.at = stem, now_s()
    local cost = gate.at - now
    if cost > TRIM_SLOW then
        gate.cool_until = gate.at + TRIM_COOL
        Plog.dlog("comic_trim", "slow cost=%.2fs cool=%ds", cost, math.floor(TRIM_COOL))
    end
    -- 0.7.17：全局回收（跨书全目录扫描）排到空闲期。单书裁剪仍在上面当拍做完 ——
    -- 它只扫一本书自己的目录，是「当前书不超额度」的保证；跨书那一刀才是慢的部分，
    -- 而且晚一拍收敛不影响当前阅读。
    schedule_global_trim(P, C, book, around)
    return del or 0, freed or 0
end

--- 0.7.19：漫画预取与取消原先内联在 M.setup 里，抽成模块级安装函数，
-- 让 M.setup 不越 R7 的 700 行线。只依赖 XRead 与 SHARED 两个注入参数，
-- 不新增 require 边（TC-58 依赖棘轮不变）。
local function install_comic_prefetch(XRead, SHARED)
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
            Timer.fire("cache.comic", 0.4, reap)
        end
        reap()
    end
    if job.part then
        guard(os.remove, job.part)
        guard(os.remove, job.part .. ".txt")
    end
    Plog.dlog("comic_prefetch", "cancel reason=%s", tostring(reason))
end

--- 0.7.10：同书跳章后裁掉旧方向残留的预取话（乱跳的加载侧根因）。
-- job.key 是书级键，同书跳章不触发 _cancelComicPrefetch("replace")，旧队列整段留着
-- 继续下完、每落一话刷一次目录灰底。这里统一裁一次：锚点用 start_index，保护本次两批
-- 入队区间；正在下的子进程目标若落在集合外，终止并清 .part（只终止子进程，不取消整个
-- job——新话还得继续下）。Poll 回调见 job.pid 消失且 .part 不在，会自然收尾。
-- 跳章裁剪入口已下沉为模块级 trim_queue（守 R7/XRead 方法数棘轮），两处调用直调。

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
    -- 入队（去重）；同书切话时把新范围并进来，不新起 worker
    for i = from_index, last do
        if not job.queue[i] then
            job.queue[i] = true
            job.order[#job.order + 1] = i
        end
    end
    -- 0.7.9：以本次起点为锚重排待下载队列（离锚点近的优先，同距话号小的优先）。
    -- 旧实现只 append 到队尾：用户从第 14 话跳回第 8 话时，13→17 方向的旧任务
    -- 仍排在队首，worker 串行照单全收，落盘乱序（真机日志 chunk i=9,5,6,12...），
    -- 每落一话又触发 trim + catalog_cache_notify —— 这是「灰底乱跳」的加载侧根因。
    -- 正在下载的话已由 nextTarget 出队，重排不影响子进程，只收拾还没开始的。
    order_by_near(job.order, from_index)
    if job.worker_alive then
        Plog.dlogd("comic_prefetch", "merge %d..%d queued=%d anchor=%d",
            from_index, last, #job.order, from_index)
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
            -- 0.7.26：与当前话打包共用滚动并发池（Pack.fetchImageBatch）；
            -- 普通机型 3 路、低内存 2 路，随完成逐张补位，预取整话更早落盘。
            local par = type(Pack.parallelImages) == "function"
                and tonumber(Pack.parallelImages()) or tonumber(Pack.PARALLEL_IMAGES) or 1
            if #urls >= 2 and par > 1 and type(Pack.fetchImageBatch) == "function" then
                Pack.fetchImageBatch(self.client, book, urls, 1, #urls, ffiutil, {
                    max_parallel = par,
                    on_result = function(j, data)
                        if data then
                            okn = okn + 1
                            arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                        else
                            fail = fail + 1
                        end
                    end,
                })
            else
                for j = 1, #urls do
                    local data = self.client:downloadImage(urls[j], nil, book.origin, 10)
                    if data then
                        okn = okn + 1
                        arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                    else
                        fail = fail + 1
                    end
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
end

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local fileSize = env.fileSize
    local readable_error_parts = env.readable_error_parts
    install_comic_prefetch(XRead, SHARED)


    --- 0.7.8：漫画包额度回收。
    --- 保护窗口（无条件留）：当前话-1、当前话、当前话+1..+comic_chapters 配置话数
    --- （默认 2，用户可设 3）。窗口外的散落包按 LRU + keep_spill + comic_cache_mb 淘汰。
    --- 0.7.5 实测：预取落 i=6 那次 trim 删掉正在 switch 打开的第 9 话包（闪文件管理器
    --- + 目录灰底 cached→nil）。所以窗口话必须 pin；0.7.7 只 pin 当前话，窗口外
    --- 的散落包仍随乱序预取频繁增删，目录灰底看着「乱跳」，0.7.8 一并收口。
    --- @param force true = 必须立刻全扫（关书/删书）；默认走节流
    function XRead:trimComicCache(book, around, force)
        if type(book) ~= "table" then return 0, 0 end
        local P = { ComicCache = ComicCache, ReadIndex = ComicReadIndex,
            stem_of = bookCacheStem, path_of = comicPathOf, BOOK_DIR = BOOK_DIR,
            SHARED = SHARED, gate = trim_gate }
        local C = trim_opts(self)
        C.book, C.around, C.force = book, around, force
        local del, freed = trim_comic_cache(P, C)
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
            Timer.fire("cache.comic", 30, function()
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
            local layout = buildLayout(path, start_index)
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
            -- 0.7.10 方案B：开书落点记本地话号，供全局回收保护这本书的窗口。
            -- 走 guard 不挡打开；写的是 stem+话号，不含书名/URL。
            guard(function()
                ComicReadIndex.set(Paths.bookDir(), bookCacheStem(book), start_index)
            end)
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
            Timer.fire("cache.comic", 0.5, function()
                local book_url = book.bookUrl or book.name
                local zero = math.max(0, start_index - 1)
                local client, meta_cache = self.client, self.meta_cache
                -- 0.7.19：漫画开话上报一并落盘标题口径章号（openIt 的 chapters 成 upvalue）。
                local forked = self:_spawnNetTask(function()
                    guard(function() client:saveBookProgress(book, zero) end)
                    guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
                end)
                if not forked then
                    -- 没有 fork 的老环境：只写本地书架，不在 UI 线程发请求
                    Plog.dlogw("sync_comic_report", "skip reason=no_fork index=%d", start_index)
                    guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
                end
            end)
            -- 后台预取后续话（本话已在磁盘上，从下一话开始）
            self:_prefetchComicChapters(book, chapters, last_ch + 1, batch)
            -- 0.7.12（方案 A）：往前只补 1 话，与保护窗口 reading_window 的 reading-1 对齐。
            -- 0.6.265（#13）曾补前两话，但 start_index-2 落在窗口外：它只能靠
            -- comic_keep_issues 当散落包留在盘上，目录灰底就比窗口多亮一格；且先落盘
            -- 先刷 catalog_cache_notify，真机表现为「读第 N 话时第 N-2 话先灰、第 N-1 话后灰」。
            -- 回退两话时的即时性交给按页预取（session/prefetch.lua 的 index-1）覆盖。
            local prev_to = math.min(1, start_index - 1)
            if prev_to >= 1 then
                self:_prefetchComicChapters(book, chapters,
                    math.max(1, start_index - prev_to), prev_to)
            end
            -- 0.7.10：两批入队全部完成后统一裁一次（锚点 start_index）。
            -- 必须在两批之后：单独裁会互相删——后一批的窗口 [start_index-1..start_index+ahead]
            -- 不含第一批入队的 start_index+batch 话。区间显式传入，锚点只用 start_index。
            do
                local ranges = { { last_ch + 1, math.min(last_ch + batch, #chapters) } }
                if prev_to >= 1 then
                    ranges[#ranges + 1] = { math.max(1, start_index - prev_to), start_index - 1 }
                end
                trim_queue(SHARED, SHARED._comic_job, math.max(0, batch), start_index, ranges)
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
                -- 0.7.18（P3）：跨话加载牌可能还开着，失败必须一起收，否则白牌盖在旧正文上。
                guard(function() ComicPlate.close("pack_failed") end)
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
            -- 0.7.10：跳回时此刻 SHARED.index 还是旧话，绝不能用它当裁剪锚点；
            -- 用 start_index（本次目标话）裁掉旧方向残留，目标话本身在 ranges 里保住。
            local ahead = math.max(0, tonumber(self:getSetting("comic_chapters", "2")) or 2)
            trim_queue(SHARED, cjob, ahead, start_index, { { start_index, start_index } })
            -- P0-c（0.7.19）：worker 是「整话串行下载」，目标话排在队尾时最多要先等
            -- 正在下的那整话（40~60 张图）下完才轮到它。旧逻辑干等 wait_cap=8s 再取消重下，
            -- 前 8s 完全没有产出、还白丢已下的一半。现在先判「正在下的是不是目标话」：
            --  · 正在下的就是目标话 → 直接等它落盘（packOk 命中即开，本来就快）；
            --  · 正在下的是别的话   → 立即取消 worker + 起 quick 包，目标话立刻开始下，
            --    不再空等，把 14~16s 压到 ~5s。cancel 已正确处理 terminate + 收 .part。
            local visual = SHARED.comic_visual
            local downloading_target = (cjob.pid ~= nil and visual ~= nil
                and visual.key == pref_key) and tonumber(visual.index) or nil
            if downloading_target ~= nil and downloading_target ~= start_index then
                Plog.dlogw("comic_open", "prefetch_skip_wait index=%d busy=%d wait=0s",
                    start_index, downloading_target)
                self:_cancelComicPrefetch("open_priority")
                startAsyncPack(quickPackOpts(), true)
                waitToast()
                return
            end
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
