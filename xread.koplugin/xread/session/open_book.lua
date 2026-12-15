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
    -- 0.6.116 开书加速：无本地缓存时，fork 子进程并行抓当前章正文（与探活同跑），
    -- 等 openAtChapter 时缓存多半已命中，省掉同步 15s 等待。失败静默走原兜底。
    if not cached_first and chapters and not isComic(book) then
        -- 0.7.13：显式目标章不存在「云同步会改写 start」的问题，照 force 语义预取
        self:_prefetchCurrentContent(book, chapters, start, explicit ~= nil)
    end

    local function proceed()
        self:runQuiet(function()
            if not self:ensureLogin() then
                self:_cancelOpenBook()
                return
            end
            -- 进入同步：开书前主动拉一次云端进度，跟随其它设备读到的最新章。
            -- 失败/未开启时保持本地缓存位置，不影响开书。
            -- 0.7.13：显式指定了章节就不拉——那是用户刚点的目录/封面，不能被云端顶掉。
            if self:syncOnOpenEnabled() and not explicit then
                local cloud = self:fetchCloudChapterIndex(book)
                -- 0.6.138 全流程日志：开书云同步（读到哪一章以云端为准与否）
                -- use=true 只表示「云端更靠后、要接管」，不再用 cloud ~= start 判断
                local newer = cloud ~= nil and cloud > start
                Plog.dlog("sync_open", "cloud=%s local=%d use=%s why=%s",
                    tostring(cloud), start, tostring(newer),
                    newer and "cloud_newer" or (cloud and "local_not_older" or "no_cloud"))
                if newer then
                    start = cloud
                    book.durChapterIndex = cloud - 1
                    if chapters and start > #chapters then start = #chapters end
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
                            book.bookUrl or book.name, cloud - 1, os.time())
                    end)
                    if Autotest.enabled() then
                        Autotest.log("sync_open chapter=" .. tostring(cloud))
                    end
                end
            elseif explicit then
                Plog.dlog("sync_open", "skip reason=explicit index=%d", explicit)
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
