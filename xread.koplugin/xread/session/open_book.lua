-- xread/session/open_book.lua
-- 0.6.287（287-E）：开书入口（从 main 搬出）。
-- 搬移原则与 285/286 一致：函数体一字不改；main 的文件级局部改为本模块自己的
-- require 与模块级前向声明；装配走 plugin_host 的 FEATURE_SPECS，只吃 XRead 一个 token。

local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.open_book")
local guard = Safe.safe
local Autotest, Plog, Perf, _, T, ffiutil = D.Autotest, D.Plog, D.Perf, D._, D.T, D.ffiutil
local Paths, ComicPlate, Repaint, SHARED, isComic, autotest_now = D.Paths, D.ComicPlate, D.Repaint, D.SHARED, D.isComic, D.autotest_now
local wallClock = D.wallClock
local Timer = require("xread.core.timer")


local M = { start = nil }

-- 0.7.19：开书云同步（云端读到哪一章）改子进程异步拉取。
-- 旧实现 fetchCloudChapterIndex 在主线程同步 getBookshelf（4s 超时），后端慢一点
-- 就白占 UI 线程；现在和预取当前章同款：fork 子进程拉书架、按行写临时文件，
-- 主线程只轮询最多 1.5s（期间界面可响应），拿不到就按本地进度开，不挡开书。
-- 缓存保留 60s：连续开几本书只拉一次书架。
local CLOUD_PROGRESS = { at = 0, map = nil, pending = nil }
local CLOUD_TTL_S = 60
local CLOUD_WAIT_MS = 1500
local cloud_seq = 0
local now_ms = D.now_ms

local function cloudIndexFor(map, url)
    local idx = map and map[url]
    if idx and idx >= 0 then return idx + 1 end
    return nil
end

local function cloudResolveWaiters(pending, map)
    local waiters = pending.waiters or {}
    pending.waiters = {}
    for _, w in ipairs(waiters) do
        guard(w.cb, cloudIndexFor(map, w.url))
    end
end

local function cloudFinishPending(pending, map)
    guard(os.remove, pending.path)
    guard(function() ffiutil.isSubProcessDone(pending.pid, true) end)
    if map then
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map = os.time(), map
    end
    if CLOUD_PROGRESS.pending == pending then CLOUD_PROGRESS.pending = nil end
    cloudResolveWaiters(pending, map)
end

local function cloudExpireWaiters(pending)
    local now = now_ms()
    local keep, expired = {}, {}
    for _, w in ipairs(pending.waiters or {}) do
        if w.deadline and now > w.deadline then expired[#expired + 1] = w
        else keep[#keep + 1] = w end
    end
    pending.waiters = keep
    for _, w in ipairs(expired) do
        guard(w.cb, nil)
    end
end

local function parseCloudMap(text)
    if not text or text == "" then return nil end
    if (text:match("^[^\n]*")) ~= "OK" then return nil end
    local map = {}
    for line in text:gmatch("[^\n]+") do
        local idx, url = line:match("^(%-?%d+)\t(.+)$")
        if idx and url then map[url] = tonumber(idx) end
    end
    return map
end

local function childCloudProgress(plugin, path)
    local function writeResult(text)
        local f = io.open(path .. ".tmp", "w")
        if not f then return end
        f:write(text)
        f:close()
        os.rename(path .. ".tmp", path)
    end
    local ok, shelf, err_text = guard(function()
        local client = plugin.client
        client.auth_sink = nil
        local u = tostring(plugin:getSetting("username", "") or "")
        local p = tostring(plugin:getSetting("password", "") or "")
        local addr = tostring(plugin:getSetting("address", "") or "")
        if addr ~= "" then client.address = addr end
        if u ~= "" then client.username = u end
        if p ~= "" then client.password = p end
        if not client.accessToken and u ~= "" and p ~= "" then
            client:login(u, p)
        end
        return client:getBookshelf(1, { timeout = 4 })
    end)
    if not ok or type(shelf) ~= "table" then
        writeResult("ERR " .. tostring(err_text or shelf or "获取书架失败"):gsub("[\r\n]+", " "))
        return
    end
    local lines = { "OK" }
    for _i, b in ipairs(shelf) do
        local u = tostring(b.bookUrl or "")
        local idx = tonumber(b.durChapterIndex)
        if u ~= "" and idx then
            lines[#lines + 1] = tostring(idx) .. "\t" .. u:gsub("[\t\r\n]", " ")
        end
    end
    writeResult(table.concat(lines, "\n"))
end

local function startCloudProgressFetch(plugin)
    if CLOUD_PROGRESS.map and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then return end
    if CLOUD_PROGRESS.pending then return end
    if not (type(ffiutil) == "table" and type(ffiutil.runInSubProcess) == "function") then return end
    cloud_seq = cloud_seq + 1
    local dir = os.getenv("TMPDIR")
    if not dir or dir == "" then dir = "/tmp" end
    local path = string.format("%s/xread_cloud_progress_%d_%d.txt", dir, os.time(), cloud_seq)
    local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
        childCloudProgress(plugin, path)
    end, false)
    if not (ok_fork and type(pid) == "number") then return end
    local pending = { pid = pid, path = path, t0 = os.time(), waiters = {} }
    CLOUD_PROGRESS.pending = pending
    D.Poll.every(0.1, function()
        if CLOUD_PROGRESS.pending ~= pending then return false end
        local f = io.open(path, "r")
        if f then
            local text = f:read("*a") or ""
            f:close()
            cloudFinishPending(pending, parseCloudMap(text))
            return false
        end
        local alive = true
        guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
        if not alive then
            cloudFinishPending(pending, nil)
            return false
        end
        if os.time() - pending.t0 > 6 then
            guard(function() ffiutil.terminateSubProcess(pid) end)
            guard(function() ffiutil.isSubProcessDone(pid, false) end)
            cloudFinishPending(pending, nil)
            return false
        end
        cloudExpireWaiters(pending)
        return true
    end, 0.1)
end

-- 等云端进度：缓存命中直接给结论；在途则挂 waiter，由上面的轮询回调；
-- 超时/失败给 nil（按本地进度开书，不弹错）。返回本书 1 基章节号或 nil。
local function awaitCloudChapterIndex(plugin, book, cb, wait_ms)
    local url = tostring(book and book.bookUrl or "")
    if url == "" then cb(nil) return end
    if CLOUD_PROGRESS.map and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then
        cb(cloudIndexFor(CLOUD_PROGRESS.map, url))
        return
    end
    startCloudProgressFetch(plugin)
    local pending = CLOUD_PROGRESS.pending
    if pending then
        pending.waiters[#pending.waiters + 1] = {
            url = url, cb = cb, deadline = now_ms() + (wait_ms or CLOUD_WAIT_MS),
        }
        return
    end
    -- 无 fork 的极老环境（或 fork 失败）：退回本线程同步拉一次，保持旧行为
    local ok, shelf = guard(function() return plugin.client:getBookshelf(1, { timeout = 4 }) end)
    if ok and type(shelf) == "table" then
        local map = {}
        for _i, b in ipairs(shelf) do
            local u = tostring(b.bookUrl or "")
            if u ~= "" then map[u] = tonumber(b.durChapterIndex) end
        end
        CLOUD_PROGRESS.at, CLOUD_PROGRESS.map = os.time(), map
        cb(cloudIndexFor(map, url))
    else
        cb(nil)
    end
end

function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()

function XRead:_cancelOpenBook()
    self._opening_book = false
    self._open_cloud_gate = nil
    -- 0.6.272（#2）：点下去就先上了漫画加载牌，登录失败/目录为空这些取消路径
    -- 必须把牌收掉，否则整屏白牌会挂在屏幕上。
    guard(function() ComicPlate.close("cancel_open") end)
    local home = self._home_view
    if home and not home._miu_closed then
        self:_startHomeTicker(home)
        self:_startCoverRetryLoop(home, function(b)
            guard(function() home:updateBook(tostring(b.bookUrl)) end)
        end)
    end
end

-- 0.7.22（P1）：空目录时的异步目录拉取。原来 continueOpen 里同步 getChapterList
-- （timeout 12s），后端慢/弱网会把 UI 线程冻住。请求丢子进程（与 _bgFetchChapters
-- 同一套请求体：getChapterList → meta_cache:putChapters），主线程每 0.2s 轮询
-- meta_cache（最长 15s）；成功 cb(chapters)，失败/超时 cb(nil)。无 fork 的老环境退回同步。
function XRead:_fetchChapterListAsync(book, cb)
    local client, cache = self.client, self.meta_cache
    local ok_fork, pid = Safe.safe(ffiutil.runInSubProcess, function()
        local ok, list = Err.probe("misc", "open_book.get_chapters", function()
            return client:getChapterList(book)
        end)
        if ok and type(list) == "table" and #list > 0 then
            guard(function() cache:putChapters(book, list) end)
        end
    end, false)
    if not (ok_fork and type(pid) == "number") then
        local list
        guard(function() list = client:getChapterList(book) end)
        if type(list) == "table" and #list > 0 then
            guard(function() cache:putChapters(book, list) end)
        end
        guard(cb, list)
        return
    end
    local tries = 0
    D.Poll.every(0.2, function()
        local got = cache:getChapters(book, nil)
        if type(got) == "table" and #got > 0 then
            guard(cb, got)
            return false
        end
        local alive = true
        guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
        if not alive or tries > 75 then
            if alive then guard(function() ffiutil.terminateSubProcess(pid) end) end
            guard(function() ffiutil.isSubProcessDone(pid, false) end)
            Plog.dlogw("open_book", "chapters_async_fail tries=%d alive=%s", tries, tostring(alive))
            guard(cb, nil)
            return false
        end
        tries = tries + 1
        return true
    end)
end

--- 开书。
--- @param book 书架记录（带 durChapterIndex 等）
--- @param opts 可选：opts.index = 明确要开的 1 基章节号（调用方已定章节时传）
function XRead:openBook(book, opts)
    -- 0.7.13：开书目标章优先级 = 调用方显式指定 > 云端更靠后 > 本地进度。
    -- 真机缺陷（12-14 22:45）：点封面打开《妖神记》，加载牌写着「第354话1」（内部 592），
    -- 打开后却是「第32话 蝴蝶」——云端书架进度还停在旧设备留下的 32，而这里只要
    -- cloud ~= start 就无条件覆盖。「进入拉取进度」的语义是「跟上其它设备读到的最新章」，
    -- 不是「云端说什么就是什么」：云端只在比本地更靠后时接管，回退重读一律以本机为准。
    local explicit = tonumber(opts and opts.index)
    if explicit and explicit < 1 then explicit = nil end
    -- 0.6.170：点书重入保护。首页/书架封面连续点两下时，第二下会再走一遍
    -- 探活、云同步和开章预取，和第一下抢同一路网络，真机表现为「点书后更久没反应」。
    -- 8s 兜底复位已按代次隔离，这里只丢弃同一次开书窗口内的重复点击。
    if self._opening_book then
        Plog.dlog("open_book", "dedupe opening book=%s", tostring(book and book.name))
        return
    end
    Perf.begin("open_book")
    -- 0.7.20（P2）：端到端「点击 → 用户真正看到首帧」。终点在
    -- Repaint.on_after_paint（UIManager:_repaint 返回之后），不是 setDirty ——
    -- e-ink 上标脏区不等于画出来，老埋点就是在这里量偏的。
    Perf.begin("first_frame")
    self._open_e2e = {}
    -- 0.7.24（P0-b）：上次开书挂在首帧前的云端判定闸门（本次开书作废旧的）
    self._open_cloud_gate = nil
    -- 开书优先：先把「抢网络/抢 UI 线程」的后台任务全部停掉，再走网络取章节。
    -- 之前从书架点书慢，就是因为书架显示后还有一串目录预取、封面下载和
    -- health 心跳排队（都是同步阻塞请求），和开书互相等。
    self._opening_book = true
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    self._cover_generation = (self._cover_generation or 0) + 1
    self:_stopHomeTicker()
    self:_stopCoverRetryLoop()
    -- 8s 兜底复位必须带代次：8s 内又点开第二本书时，
    -- 第一本的定时器会把第二本的守卫提前解除，导致后台任务插队抢网络。
    self._open_generation = (self._open_generation or 0) + 1
    local open_gen = self._open_generation
    -- 0.6.203r2：守卫要跟着「在途的漫画下载」走。漫画首开必须等一话的图
    -- （实测 10~36s），原来固定 8s 就放开，用户看不到反馈再点一次，就会起第二个
    -- fork 写同一个 .part → rename 冲突 → 这一话整包白下（真机日志已复现）。
    -- 这里每 2s 复查一次，最多 80s 硬上限，子进程一收就立刻放开。
    local function releaseOpenGuard(ticks)
        if self._open_generation ~= open_gen then return end
        local job = SHARED._comic_open_fork
        if job and job.pid then
            local alive = true
            guard(function() alive = not ffiutil.isSubProcessDone(job.pid, false) end)
            if alive and (ticks or 0) < 36 then
                Timer.after(Timer.key_for(self, "open_book.comic_guard"), 2,
                    function() releaseOpenGuard((ticks or 0) + 1) end)
                return
            end
        end
        self._opening_book = false
    end
    Timer.after(Timer.key_for(self, "open_book.comic_guard"), 8, function() releaseOpenGuard(0) end)
    -- 记住最后一次打开的书：首页「最近阅读」卡片实时指向它（写进设置，重启后仍生效）
    self._last_open_book_url = tostring((book and book.bookUrl) or "")
    -- 0.7.21（P1）：同一本书重复打开时跳过 saveSetting —— 内部每次 flush 落盘
    -- 并记一条 setting 日志，值没变时反复写只增加开书路径上的同步 IO。
    if tostring(self:getSetting("last_book_url") or "") ~= self._last_open_book_url then
        self:saveSetting("last_book_url", self._last_open_book_url)
    end
    -- 目录：优先本地缓存。**过期也先用**——点书时为了目录新章节再等后端
    -- 重新抓一遍目录（几秒）是进书慢的主因；目录刷新改由后台静默补。
    local ttl = tonumber(self:getSetting("catalog_ttl", "1800")) or 1800
    local chapters = self.meta_cache:getChapters(book, ttl)
    local using_stale = false
    if not chapters then
        chapters = self.meta_cache:getChapters(book, nil)
        using_stale = chapters ~= nil
    end
    local start = explicit or ((tonumber(book.durChapterIndex) or 0) + 1)
    if start < 1 then start = 1 end
    if chapters and start > #chapters then start = #chapters end
    -- 这一章正文是否已在本地：决定「点了就能开」还是「必须联网取」
    -- 0.6.142：改用带 url 的 get 判定（不再只看文件在不在）——
    -- 序号命中的可能是目录刷新前的旧章，那种「已缓存」会让开书直接开错章。
    local _first_ch = type(chapters) == "table" and chapters[start] or nil
    local cached_first = self.chapter_cache:get(book, start, _first_ch and _first_ch.url) ~= nil
    -- 0.6.272（#2）：漫画且首章不在本地（必然要联网下包）时，点下去立刻整屏换加载牌。
    -- 旧行为要等探活 + 目录 + 下载分支才换白屏，这几秒里首页还挂在屏上，首页心跳/
    -- 同步图标随手一刷，顶部就留下一条旧内容（真机看到「最上面一行残留」）。
    -- key 与 feature_book_cache 里的牌一致（bookUrl#起始话），后来的 show 直接复用。
    -- 0.7.14：牌按「点下去这一刻的起话」写标题。云端进度更靠后时会改 start，
    -- 牌上还挂着本地旧话名——真机看到的「牌写第 354 话 1、实际读更靠后的话」。
    -- 所以记下这一屏牌是不是本函数上的，云端接管后立刻改标题（见下方 newer 分支）。
    local plate_shown = isComic(book) and not cached_first
    if plate_shown then
        guard(function()
            ComicPlate.show{
                key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(start),
                title = T(_("正在加载 %1"),
                    tostring((_first_ch and (_first_ch.title or _first_ch.name)) or _("正在打开"))),
                sub = tostring(book.name or ""),
                -- 0.6.273（#2）：这一刻章节还没读出来，旧写法（要求 SHARED.book 与
                -- chapters 都在）永远不会成立 → 牌上点中间没反应。改走统一入口。
                on_tap = function() self:_plateTapOpenMenu() end,
            }
        end)
        if Autotest.enabled() then
            Autotest.logf("open_book comic_plate_tap index=%d", start)
        end
    end
    -- 0.6.138 全流程日志：点书这一刻的起点（目录来源 / 是否已缓存本章 / 起读章）
    Plog.dlog("open_book", "begin name=%s start=%d chapters=%s cached_first=%s stale_dir=%s",
        tostring(book and book.name), start, tostring(chapters and #chapters or 0),
        tostring(cached_first), tostring(using_stale))
    if self._open_e2e then
        self._open_e2e.cached_first = cached_first and true or false
        self._open_e2e.comic = isComic(book) and true or false
    end
    -- 0.6.116 开书加速：无本地缓存时，fork 子进程并行抓当前章正文（与探活同跑），
    -- 等 openAtChapter 时缓存多半已命中，省掉同步 15s 等待。失败静默走原兜底。
    if not cached_first and chapters and not isComic(book) then
        -- 0.7.24（P0-a）：正文预取不再被 sync_on_open 挡掉（旧写法传 explicit ~= nil，
        -- 默认开书 force=false → prefetch_cur skip reason=sync_on_open，预取被顺延到
        -- 云同步结论之后才起跑）。先按本地 start force 预取；若云端判定更靠后，
        -- continueOpen 的 newer 分支会取消这条任务并对云端章重新 fork。
        if self._open_e2e then self._open_e2e.prefetch_ms = 0 end
        self:_prefetchCurrentContent(book, chapters, start, true)
    end
    -- 0.7.19：云端进度子进程提前起跑（与探活/正文预取并行），proceed 里只需等结果
    if self:syncOnOpenEnabled() and not explicit and book and book.bookUrl then
        startCloudProgressFetch(self)
    end

    -- 云同步结论落定后的开书主体（cloud 为 1 基章节号或 nil）
    local function continueOpen(cloud, apply_cloud)
        if apply_cloud then
            -- 0.6.138 全流程日志：开书云同步（读到哪一章以云端为准与否）
            -- use=true 只表示「云端更靠后、要接管」，不再用 cloud ~= start 判断
            local newer = cloud ~= nil and cloud > start
            Plog.dlog("sync_open", "cloud=%s local=%d use=%s why=%s",
                tostring(cloud), start, tostring(newer),
                newer and "cloud_newer" or (cloud and "local_not_older" or "no_cloud"))
            if newer then
                local _old_start = start
                start = cloud
                book.durChapterIndex = cloud - 1
                if chapters and start > #chapters then start = #chapters end
                -- 0.7.24（P0-a）：目标章被云端改写——取消按本地章起的在途预取（不白下
                -- 一整章、不占任务槽），改对云端章 force 预取。
                if _old_start ~= start and not isComic(book) then
                    guard(function() self:_cancelPrefetchCurrent(book, _old_start, "cloud_newer") end)
                    if chapters then
                        self:_prefetchCurrentContent(book, chapters, start, true)
                    end
                end
                -- 0.7.14：牌已上屏（点书那一刻）就按接管后的话改标题，
                -- 别让用户对着旧话名等一件不是它的事。
                if plate_shown then
                    local pch = type(chapters) == "table" and chapters[start] or nil
                    guard(function()
                        ComicPlate.set_title(T(_("正在加载 %1"),
                            tostring((pch and (pch.title or pch.name)) or start)))
                    end)
                    Plog.dlog("comic_plate", "retitle index=%d cloud=%d", start, cloud)
                end
                guard(function()
                    self.meta_cache:updateShelfProgress(
                        book.bookUrl or book.name, cloud - 1, os.time(), chapters)
                end)
                if Autotest.enabled() then
                    Autotest.log("sync_open chapter=" .. tostring(cloud))
                end
            end
        end
        local chs = chapters
        if using_stale and chs and #chs > 0 then
            -- 用的旧目录：后台补一次新目录（refresh=1 让后端重抓），不挡这次开书
            self:_bgFetchChapters(book, 1, 1)
        end
        local function openWith(list)
            if not list or #list == 0 then
                self:showInfo(_("目录为空"))
                self:_cancelOpenBook()
                return
            end
            local st = start
            if st < 1 then st = 1 end
            if st > #list then st = #list end
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: chapters_ready=" .. autotest_now())
            end
            -- 0.6.117：无缓存的当前章不再在 UI 线程同步抓（12-15s 卡 UI）。
            -- openBook 开头已 fork 预取当前章；这里非阻塞等它落盘后再秒开。
            self:_openChapterPrefetched(book, list, st)
        end
        if chs and #chs > 0 then
            openWith(chs)
            return
        end
        -- 0.7.22（P1）：空目录不再在 UI 线程同步 getChapterList，改子进程拉 + 轮询缓存
        self:_fetchChapterListAsync(book, function(list)
            if self._open_generation ~= open_gen then return end
            if list and #list > 0 then chapters = list end
            self:runQuiet(function() openWith(list) end)
        end)
    end

    local function proceed()
        -- 登录仍可能同步阻塞（token 过期时登录 1~3s），单独包一层守卫；
        -- 结束即返回，后面的云同步等待走异步回调，避免嵌套 Trapper。
        local login_ok, login_done = false, false
        self:runQuiet(function()
            login_ok = self:ensureLogin()
            if not login_ok then self:_cancelOpenBook() end
            login_done = true
        end)
        if not (login_done and login_ok) then return end
        -- 进入同步：开书前主动拉一次云端进度，跟随其它设备读到的最新章。
        -- 失败/未开启时保持本地缓存位置，不影响开书。
        -- 0.7.13：显式指定了章节就不拉——那是用户刚点的目录/封面，不能被云端顶掉。
        if self:syncOnOpenEnabled() and not explicit then
            -- 0.7.19：异步等云端进度（最多 1.5s，期间 UI 可响应）；拿不到按本地进度开
            -- 0.7.20（P2）：这段等待单独计量，写进 first_frame 行（云同步是前置等待的大头）
            local _cloud_t0 = Perf.now_ms()
            local gate = self._open_cloud_gate
            if gate and gate.active then
                -- 0.7.24（P0-b 路线乙）：本地已命中（cached_first）时不再先等云端再开书。
                -- 先把本地章开起来、云端判定挂 waiter；首帧上屏前（feature_open_html
                -- 的 resumeAndThen）由闸门判定：云端更靠后则当场接管目标章（屏仍冻结，
                -- 只画云端章一次）；否则 / 超时按本地章正常上屏。
                if self._open_e2e then self._open_e2e.sync_open = true end
                gate.t0_ms = _cloud_t0
                if not gate.kicked then
                    gate.kicked = true
                    awaitCloudChapterIndex(self, book, function(cloud)
                        if self._open_generation ~= open_gen then return end
                        if gate.resolved then return end
                        gate.resolved = true
                        gate.cloud = cloud
                        if self._open_e2e and gate.t0_ms then
                            self._open_e2e.cloud_ms = math.floor(Perf.now_ms() - gate.t0_ms)
                        end
                        if not (gate.active and gate.opened_local) then return end
                        if cloud ~= nil and cloud > gate.start then
                            gate.active = false
                            self._open_cloud_gate = nil
                            Plog.dlog("sync_open", "prepaint_takeover local=%d cloud=%d", gate.start, cloud)
                            self:runQuiet(function() gate.continueOpen(cloud, true) end)
                        else
                            Plog.dlog("sync_open", "cloud=%s local=%d use=false why=%s",
                                tostring(cloud), gate.start,
                                cloud and "local_not_older" or "no_cloud")
                        end
                    end)
                end
                if gate.resolved then
                    -- 云端结论同步就绪（TTL 命中/同拍返回）：直接按结论开章
                    self._open_cloud_gate = nil
                    gate.active = false
                    local cloud = gate.cloud
                    self:runQuiet(function() continueOpen(cloud, true) end)
                    return
                end
                gate.opened_local = true
                self:runQuiet(function() continueOpen(nil, false) end)
                return
            end
            if self._open_e2e then self._open_e2e.sync_open = true end
            awaitCloudChapterIndex(self, book, function(cloud)
                if self._open_e2e and _cloud_t0 then
                    self._open_e2e.cloud_ms = math.floor(Perf.now_ms() - _cloud_t0)
                end
                self:runQuiet(function() continueOpen(cloud, true) end)
            end)
            return
        elseif explicit then
            Plog.dlog("sync_open", "skip reason=explicit index=%d", explicit)
            if self._open_e2e then self._open_e2e.sync_open = false end
        else
            if self._open_e2e then self._open_e2e.sync_open = false end
        end
        self:runQuiet(function() continueOpen(nil, false) end)
    end
    if cached_first and chapters then
        -- 本地齐活：不探活、不等网络，直接开
        if Autotest.enabled() then Autotest.log("openbook_quick") end
        -- 0.7.24（P0-b 路线乙）：本章已缓存时给云端进度判定挂一道「首帧前闸门」，
        -- 不再让 1.5s 的云端等待排在开书前面；详见 proceed 里的 gate 分支。
        if self:syncOnOpenEnabled() and not explicit and book and book.bookUrl then
            self._open_cloud_gate = {
                active = true, opened_local = false, resolved = false, cloud = nil,
                start = start, continueOpen = continueOpen, now_ms = now_ms,
                deadline = now_ms() + CLOUD_WAIT_MS, t0_ms = nil,
            }
        end
        proceed()
        return
    end
    -- 需要联网：先 2.5s 探活。地址不通时立刻提示，不再让点书毫无反应地卡半分钟。
    self:withBackend(proceed, {
        on_fail = function(reason)
            self:_cancelOpenBook()
            -- 0.7.19 离网兜底：目录有缓存时仍把目录页打开。已缓存的章照常可读（走缓存直开），
            -- 未缓存的章点了走占位页等联网。旧行为是直接取消，用户离线点一本目录早已
            -- 缓存的书只得到一张「服务异常」，本地缓存白存着用不上。
            -- 只认探活失败（中文原因）；proceed 抛错时 reason 是 E 号，不兜底。
            local probe_failed = tostring(reason or "") ~= ""
                and not tostring(reason):match("^E[A-Z]%d%d%d%d$")
            if probe_failed and chapters and #chapters > 0 and not isComic(book) then
                local ok_cat, err_cat = guard(function()
                    -- 与阅读器内呼出的目录同款页面（左下「返回」，背后回书架），不另做一套
                    self:showCatalog(book, chapters, start - 1, 1, nil, nil, {
                        back_label = _("返回"),
                    })
                end)
                if ok_cat then
                    Plog.dlog("open_book", "offline_catalog name=%s chapters=%d reason=%s",
                        tostring(book and book.name), #chapters, tostring(reason))
                else
                    Plog.dlogw("open_book", "offline_catalog_fail name=%s err=%s",
                        tostring(book and book.name), tostring(err_cat))
                end
            end
        end,
    })
end

function XRead:_closeSwitchOverlay()
    local overlay = self._switch_overlay
    if overlay then
        self._switch_overlay = nil
        -- 0.6.133：等待浮层是整屏压暗层，裸 close 会被 KOReader 兜底成整屏 partial，
        -- 灰底残留要等下一次 full 才消失。统一走 Repaint.close（close 自带 full）。
        guard(function() Repaint.close(overlay) end)
    end
end

-- ---------- 文档打开（无缝换章） → xread/feature/feature_open_html.lua ----------
-- 0.6.232：225 行的换文档流程已拆出（见模块头部注释），这里只保留委托。
local OpenHtml = require("xread.feature.feature_open_html")

end

return M
