-- xread/session/open_book.lua
-- 0.6.287（287-E）：开书入口（从 main 搬出）。
-- 搬移原则与 285/286 一致：函数体一字不改；main 的文件级局部改为本模块自己的
-- require 与模块级前向声明；装配走 plugin_host 的 FEATURE_SPECS，只吃 XRead 一个 token。

local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.open_book")
local function guard(fn, ...)
    return Err.safe("session.open_book", "session.open_book.guard", nil, fn, ...)
end
local Autotest, Plog, Perf, _, T, ffiutil = D.Autotest, D.Plog, D.Perf, D._, D.T, D.ffiutil
local Paths, ComicPlate, Repaint, SHARED, isComicBook, autotest_now = D.Paths, D.ComicPlate, D.Repaint, D.SHARED, D.isComicBook, D.autotest_now
local wallClock = D.wallClock
local Timer = require("xread.core.timer")


local M = { start = nil }

function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()

function XRead:_cancelOpenBook()
    self._opening_book = false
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

function XRead:openBook(book)
    -- 0.6.170：点书重入保护。首页/书架封面连续点两下时，第二下会再走一遍
    -- 探活、云同步和开章预取，和第一下抢同一路网络，真机表现为「点书后更久没反应」。
    -- 8s 兜底复位已按代次隔离，这里只丢弃同一次开书窗口内的重复点击。
    if self._opening_book then
        Plog.dlog("open_book", "dedupe opening book=%s", tostring(book and book.name))
        return
    end
    Perf.begin("open_book")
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
    self:saveSetting("last_book_url", self._last_open_book_url)
    -- 目录：优先本地缓存。**过期也先用**——点书时为了目录新章节再等后端
    -- 重新抓一遍目录（几秒）是进书慢的主因；目录刷新改由后台静默补。
    local ttl = tonumber(self:getSetting("catalog_ttl", "1800")) or 1800
    local chapters = self.meta_cache:getChapters(book, ttl)
    local using_stale = false
    if not chapters then
        chapters = self.meta_cache:getChapters(book, nil)
        using_stale = chapters ~= nil
    end
    local start = (tonumber(book.durChapterIndex) or 0) + 1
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
    if isComicBook(book) and not cached_first then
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
    -- 0.6.116 开书加速：无本地缓存时，fork 子进程并行抓当前章正文（与探活同跑），
    -- 等 openAtChapter 时缓存多半已命中，省掉同步 15s 等待。失败静默走原兜底。
    if not cached_first and chapters and not isComicBook(book) then
        self:_prefetchCurrentContent(book, chapters, start)
    end

    local function proceed()
        self:runQuiet(function()
            if not self:ensureLogin() then
                self:_cancelOpenBook()
                return
            end
            -- 进入同步：开书前主动拉一次云端进度，跟随其它设备读到的最新章。
            -- 失败/未开启时保持本地缓存位置，不影响开书。
            if self:syncOnOpenEnabled() then
                local cloud = self:fetchCloudChapterIndex(book)
                -- 0.6.138 全流程日志：开书云同步（读到哪一章以云端为准与否）
                Plog.dlog("sync_open", "cloud=%s local=%d use=%s",
                    tostring(cloud), start, tostring(cloud ~= nil and cloud ~= start))
                if cloud and cloud ~= start then
                    start = cloud
                    book.durChapterIndex = cloud - 1
                    if chapters and start > #chapters then start = #chapters end
                    guard(function()
                        self.meta_cache:updateShelfProgress(
                            book.bookUrl or book.name, cloud - 1, os.time())
                    end)
                    if Autotest.enabled() then
                        Autotest.log("sync_open chapter=" .. tostring(cloud))
                    end
                end
            end
            local chs = chapters
            if not chs or #chs == 0 then
                chs = self.client:getChapterList(book)
                if chs and #chs > 0 then self.meta_cache:putChapters(book, chs) end
            elseif using_stale then
                -- 用的旧目录：后台补一次新目录（refresh=1 让后端重抓），不挡这次开书
                self:_bgFetchChapters(book, 1, 1)
            end
            if not chs or #chs == 0 then
                self:showInfo(_("目录为空"))
                self:_cancelOpenBook()
                return
            end
            local st = start
            if st < 1 then st = 1 end
            if st > #chs then st = #chs end
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: chapters_ready=" .. autotest_now())
            end
            -- 0.6.117：无缓存的当前章不再在 UI 线程同步抓（12-15s 卡 UI）。
            -- openBook 开头已 fork 预取当前章；这里非阻塞等它落盘后再秒开。
            -- 已有缓存或云同步改写 start 时，内部自动走原路径。
            self:_openChapterPrefetched(book, chs, st)
        end)
    end
    if cached_first and chapters then
        -- 本地齐活：不探活、不等网络，直接开
        if Autotest.enabled() then Autotest.log("openbook_quick") end
        proceed()
        return
    end
    -- 需要联网：先 2.5s 探活。地址不通时立刻提示，不再让点书毫无反应地卡半分钟。
    self:withBackend(proceed, {
        on_fail = function() self:_cancelOpenBook() end,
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

-- ---------- 文档打开（无缝换章） → xread/feature_open_html.lua ----------
-- 0.6.232：225 行的换文档流程已拆出（见模块头部注释），这里只保留委托。
local OpenHtml = require("xread.feature_open_html")

end

return M
