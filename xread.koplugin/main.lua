-- xread.koplugin/main.lua
local Safe = require("xread.core.err").scope("main")
local Mod232 = {}   -- 0.6.232：拆出模块的 ctx 载体（文件末尾统一赋值）
-- 流程：书架点书 -> 只抓 1 章 -> 立刻打开阅读器 -> 后台静默缓存后续章节
-- 退出书籍（CloseDocument）时自动中断后台缓存。
-- 数据源：xread-fpk /reader3/*（用 xread/net/client.lua 封装）
local Autotest = require("xread.core.autotest")
local Plog = require("xread.core.plog")
local Err = require("xread.core.err")
-- 0.6.231：裸 pcall 收成可回查错误号的守卫（立即执行，语义与 pcall 一致：
-- 成功原样透传返回值，失败返回 false, err_id 并写一行 [ERR]）
local guard = Err.scope("main", "main.guard").safe
local Perf = require("xread.core.perf")
local DataStorage  = require("datastorage")
local LuaSettings  = require("luasettings")
local UIManager    = require("ui/uimanager")
local Poll         = require("xread.core.poll")
local Overlay      = require("xread.ui.overlay")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ConfirmBox   = require("ui/widget/confirmbox")
local Trapper      = require("ui/trapper")
local Event        = require("ui/event")
local Screen       = require("device").screen
local util         = require("util")
local XUtil = require("xread.core.util")
local lfs          = require("libs/libkoreader-lfs")
-- 不再直接 require("socket.http")：所有请求都经 xread/client 与 xread/http_client，
-- 那里给每个请求单独设超时并保证恢复全局值，绝不在插件里改写 http.TIMEOUT。
local logger       = require("logger")
local _            = require("gettext")
local T            = require("ffi/util").template
local ffiutil      = require("ffi/util")
local LocalUtil    = require("xread.core.local_util")
local Paths        = require("xread.core.paths")
local Client = require("xread.net.client")
local CoverCache = require("xread.cache.cover_cache")
local ChapterCache = require("xread.cache.chapter_cache")
-- 0.6.184：统一墙钟。所有「N 秒内只做一次」的窗口都必须用它，不能用 os.clock()
local WallClock = require("xread.core.wall_clock")
local wallClock = WallClock.now
local MetaCache = require("xread.cache.meta_cache")
-- 自绘视觉层（第一步：书架 / 第二步：首页 / 第三步：阅读工具栏）；数据层仍走 xread.net.client
local Repaint = require("xread.xreadui.repaint")
local ComicPlate = require("xread.reader.comic_plate")
local MiuiUtil = require("xread.xreadui.util")
-- 0.6.272（#3）：简介为空的书，从书源详情/「内容简介」章节后台补一段
local HeroInfo = require("xread.xreadui.hero_info")
local BookExport = require("xread.book.book_export")
-- 0.6.206：后端探活拆到 xread/net/backend.lua 后，main 里的首屏心跳 / feature_home 仍要用
local BackendProbe = require("xread.net.backend_probe")
-- 长任务进度框：单实例、文字原地刷新（替代 Trapper:info 的空框闪屏）
local ProgressToast = require("xread.ui.progress_toast")
-- 开书/换章的引擎加载进度条：核心固定画在左上角，开书慢时会长时间挂在首页上。
-- 这里按设置改成屏幕中部（默认）或隐藏，见 xread/reader/engine_progress.lua。
local EngineProgress = require("xread.reader.engine_progress")
-- 漫画包（CBZ）的「第几页 ↔ 第几话」映射：CBZ 没有 TOC，靠它才能显示/跳转正确的章
local ComicLayout = require("xread.reader.comic_layout")
-- 操作状态通道：同步图标在后台任务期间显示「更新中/同步中/…」
local ActivityStatus = require("xread.core.activity_status")
-- 统一提示框：白底 + 2px 黑边 + 居中文字，全部提示都走它
local MessageBox = require("xread.ui.message_box")
local XRead = WidgetContainer:extend{
    name = "xread",
    is_doc_only = false,
    version = LocalUtil.readPluginVersion(),
}
local SETTINGS_FILE = DataStorage:getSettingsDir() .. "/xread.lua"
local BOOK_DIR = DataStorage:getDataDir() .. "/xread_books"
Paths.set(BOOK_DIR)
-- 跨实例运行时状态已提取到 xread/core/shared.lua（单例，两个实例共用同一份）
local SHARED = require("xread.core.shared")
-- A2（0.6.198）：会话上下文唯一写入点，内部镜像到 SHARED.ui
local Context = require("xread.core.context")
Context.setup(SHARED)

LocalUtil.init{ SHARED = SHARED }
local reapSubProcess, reapSubProcessAsync = LocalUtil.reapSubProcess, LocalUtil.reapSubProcessAsync
local display_address = LocalUtil.display_address
local pageChapterIndex, chapterTitleAgrees = LocalUtil.pageChapterIndex, LocalUtil.chapterTitleAgrees
local xreadTocEntries, looksLikeComic = LocalUtil.xreadTocEntries, LocalUtil.looksLikeComic
local chapterHtmlHead, chapterBlock = LocalUtil.chapterHtmlHead, LocalUtil.chapterBlock
local bookCacheStem = LocalUtil.bookCacheStem
local cleanupOldBatches, migrateLegacyBookFiles = LocalUtil.cleanupOldBatches, LocalUtil.migrateLegacyBookFiles
local comicMarkPath = LocalUtil.comicMarkPath
local writeComicMark, isComicBook = LocalUtil.writeComicMark, LocalUtil.isComicBook
local isComic = LocalUtil.isComic
local fileSize, hotReload = LocalUtil.fileSize, LocalUtil.hotReload
local disableEndPopup, restoreEndPopup = LocalUtil.disableEndPopup, LocalUtil.restoreEndPopup
local autotest_now, now_ms = LocalUtil.autotest_now, LocalUtil.now_ms
local readable_error, readable_error_parts = LocalUtil.readable_error, LocalUtil.readable_error_parts
local moveItemAfter = LocalUtil.moveItemAfter
-- 0.6.286（286-C）：后台任务句柄归 xread/bg_state（模块级状态不再靠 token 注入）。
-- 0.6.288：后台缓存段在 287 整段搬进 xread/session/bg_cache.lua，main 里已没有任何
-- BG.job 读者，这里连别名一起删掉——句柄的读写方（bg_cache / quick/close 等）
-- 各自 require 模块本身，main 不再持有第二份引用。
-- 前向声明：开书流程先于「后台静默缓存」段使用它
-- 统一的后台执行入口：一律静默，只有失败弹一次错误；不弹「加载中」模态框（会吞点击并触发 Trapper 的 Paused 确认框）。
-- 高精度时间源（唯一实现）：socket.gettime 秒数，socket 不可用退 os.time()；autotest_now（验收费时格式化）与 now_ms（连接耗时/进度节流）共用。

function XRead:hookMenuOrder()
    local menu = self.ui and self.ui.menu
    if not menu or menu._xread_order_hooked then return end
    if type(menu.setUpdateItemTable) ~= "function" then return end
    menu._xread_order_hooked = true
    local orig = menu.setUpdateItemTable
    menu.setUpdateItemTable = function(m, ...)
        orig(m, ...)
        -- 0.6.294：不再参照外部插件条目，直接把「阅读X」放到菜单最前。
        Safe.safe(moveItemAfter, m.tab_item_table, "xread", nil)
    end
end
-- ---------- 插件实例 ----------

-- 0.6.216（P0）：核心基础设施模块改由 core/plugin_host 组合根统一装配。
-- main 只提供依赖表，不再逐个 require + install；后续批次把 feature 模块也迁入。
-- 0.6.285（285-B）：依赖契约收缩。main 只注入「真有归属」的 token：
-- 宿主类、单例、真正的模块对象，以及 LocalUtil 这一个基础设施句柄。
-- readable_error/readable_error_parts/fileSize 等 18 个纯转发键改由 plugin_host
-- 从 LocalUtil 展开（见 plugin_host 的 LOCAL_TOKENS），main 不再逐个写一遍。
require("xread.core.plugin_host").mount_core{
    XRead = XRead,
    SHARED = SHARED,
    LocalUtil = LocalUtil,
    BackendProbe = BackendProbe,
    MessageBox = MessageBox,
    -- 0.7.14：backend 的连接状态唯一写入口（pushConnStatus）要用它纠正两处顶栏。
    -- 必须注入到 mount_core：backend 是 CORE_SPECS，缺键会直接装配失败（插件整个不加载）。
    ActivityStatus = ActivityStatus,
}

require("xread.ui.feedback").attach(XRead, {
    reapSubProcessAsync = reapSubProcessAsync,
})

function XRead:init()
    Perf.begin("plugin_init")
    Perf.mark("boot_begin")
    self.settings = LuaSettings:open(SETTINGS_FILE)
    -- 0.6.177：模块级闭包（ReaderFooter 生成器）拿不到 self，
    -- 统一通过 SHARED.plugin 找到当前实例写诊断日志。
    SHARED.plugin = self
    -- 诊断日志分流器（0.6.136）：把插件里所有 logger.* 也按级别写进
    -- xread_debug.log。放在最前面：后面 init 里的每条日志都能被抓到。
    guard(function() self:initLogTap() end)
    -- 0.7.16：常开卡顿看门狗（不依赖 XREAD_PERF）。用户说「卡住了」时，诊断包里
    -- 至少有一行 stall over=… phase=… 和一条 stall_summary，而不是几十秒空白。
    -- 必须在 initLogTap 之后装：落盘走 logger.warn 的分流器，前缀/级别都归它管。
    guard(function() Perf.stall_watch() end)
    Perf.mark("boot_settings")
    -- 0.6.208：通道由「已装版本」决定，不再要用户选。
    -- 装了 beta 就继续 beta（同版本 beta 优先）；装了正式版就只走 stable。
    local U = require("xread.core.updater")
    local local_v = U:new{}:getLocalVersion()
    if local_v and U.channelOf(local_v) == "beta" then
        U.defaultChannel = "beta"
    else
        U.defaultChannel = "stable"
        -- 正式版启动时清掉 beta 遗留的解压目录/旧包，保持插件目录干净
        U:new{}:cleanBetaLeftovers()
    end
    Perf.mark("boot_channel")
    -- 开书进度条落点：核心默认画在 (0, margin) 左上角，宽 1/3 屏，加载超过 2s
    -- 就出现；开书慢的书写（首次只有一章正文）会让它长时间挂在首页左上角。
    -- 默认搬到屏幕中部，设置里可改成隐藏。替换的是 ReaderRolling 的类方法，
    -- 装一次即对本进程所有阅读器实例生效（失败只记日志，不影响开书）。
    guard(function()
        EngineProgress.set_mode(self.openProgressMode and self:openProgressMode() or "center")
        if Autotest.enabled() then
            Autotest.log("open_progress mode=" .. tostring(EngineProgress.get_mode())
                .. " installed=" .. tostring(EngineProgress.installed()))
        end
    end)
    Perf.mark("boot_progress")
    -- 正文简繁转换模式（none / s 转简体 / t 转繁体）：拼正文时按这个模式转字
    SHARED.zh_mode = tostring(self:getSetting("zh_convert", "none") or "none")
    util.makePath(BOOK_DIR)
    -- 第三个参数是延迟 client getter：封面鉴权参数在本地书取图时才需要，
    -- 此时 SHARED.client 已由下面的 init 流程创建并登录。
    self.cover_cache = CoverCache:new(BOOK_DIR .. "/covers",
        self:getSetting("address", "http://192.168.31.51:7777"),
        function() return SHARED.client end)
    self.chapter_cache = ChapterCache:new(BOOK_DIR .. "/chapters")
    -- 0.6.116：缓存写入（含上一章预缓存 / 后台补章子进程）后主动通知目录页刷新灰底，
    -- 让目录样式严格跟随缓存，而不依赖 1.5s 轮询。
    ChapterCache.setOnPut(function(_book, _index)
        self:_notifyCatalogCache()
    end)
    SHARED.catalog_cache_notify = function() self:_notifyCatalogCache() end
    self.meta_cache = MetaCache:new(BOOK_DIR .. "/meta")
    local address = self:getSetting("address", "http://192.168.31.51:7777")
    if not SHARED.client then
        SHARED.client = Client:new(address)
    else
        SHARED.client.address = address
    end
    self.client = SHARED.client
    SHARED.settings = self.settings
    Perf.mark("boot_caches")
    -- 0.6.106 token 持久化：client 是纯网络层，把「登录/自愈成功后写回设置」
    -- 的回调注入进来（autotest 里独立 new 的 client 不带这个回调，不污染设置）。
    self.client.auth_sink = function() self:_persistAuthState() end
    -- 启动时恢复上次登录态：地址+账号都相符才恢复，省掉一次同步 net_login。
    -- 恢复失败（首装/换账号）保持 client 无 token，后续 ensureLogin 会正常登录并写回。
    guard(function() self:_restoreAuthState() end)
    self.ui.menu:registerToMainMenu(self)
    self:hookMenuOrder()
    Perf.mark("boot_menu")
    -- 阅读器实例：登记当前打开的文件，让后台缓存知道“书还开着”
    if self.ui.document then
        Context.set_ui(self.ui, "reader_init")
        SHARED.open_path = self.ui.document.file
        if SHARED.txt_path == self.ui.document.file then disableEndPopup() end
        self:setupCenterTap()
        -- 阅读器内自动演验收注入（XREAD_AUTOTEST_FLOW=panel|shelf|catalog 等）已外移到
        -- dev.autotest_flows.lua。0.6.211：开发资产不进入生产包，只在显式设置
        -- XREAD_AUTOTEST_FLOW 时按需加载；正常启动不 require，缺文件也不影响启动。
        local flow_env = os.getenv("XREAD_AUTOTEST_FLOW")
        if flow_env and flow_env ~= "" then
            local ok_flow, AutotestFlows = Err.safe("misc", "autotest.reader.load", nil,
                require, "dev.autotest_flows")
            if ok_flow and AutotestFlows and AutotestFlows.run then
                if AutotestFlows.run{
                    self = self, SHARED = SHARED, Autotest = Autotest,
                    BookExport = BookExport, ConfirmBox = ConfirmBox, Event = Event,
                    MessageBox = MessageBox, ProgressToast = ProgressToast,
                    UIManager = UIManager, T = T, _ = _, hotReload = hotReload,
                    lfs = lfs, logger = logger, util = util,
                } then return end
            end
        end
    end
    -- 上次异常退出可能没来得及还原“文档结束”动作，这里补一下
    local leftover = self.settings:readSetting("_prev_end_action")
    if leftover and G_reader_settings then
        SHARED.prev_end_action = leftover
        restoreEndPopup()
    end
    SHARED.fm = self
    -- 「更多 → 首页管理」：开机后按设置自动进入 我的首页 / 我的书架 / 原生界面
    guard(function() self:applyBootTarget() end)
    -- 冷启动预热：开机空闲时把书架缓存读进内存（只读本地文件，不联网）
    guard(function() self:warmup() end)
    -- 仅开发验收用：XREAD_AUTOTEST=home|shelf|open|opentime|update|... 的启动分发
    -- 已外移到 dev/autotest_boot.lua（0.6.285）。与 dev.autotest_flows 同一约定：
    -- 开发资产不进生产包（build_release.py --exclude_dev），只在显式设置
    -- XREAD_AUTOTEST 时按需加载；生产启动不 require，缺文件也不影响启动。
    local autotest = os.getenv("XREAD_AUTOTEST")
    if autotest == "" then autotest = nil end
    if autotest then
        local ok_boot, Boot = Err.safe("misc", "autotest.boot.load", nil,
            require, "dev.autotest_boot")
        if ok_boot and Boot and Boot.run then
            Boot.run({ self = self, SETTINGS_FILE = SETTINGS_FILE })
        elseif Autotest.enabled() then
            Autotest.log("boot: dev.autotest_boot unavailable: " .. tostring(Boot))
        end
    end
    Perf.mark("boot_ready")
    Perf.finish("plugin_init")
    Perf.watchdog()
end
-- ---------- 主菜单 ----------

function XRead:addToMainMenu(menu_items)
    -- 只保留一个「阅读X」入口：点开直接弹功能页（与原「阅读X · 更多」一致），不再单列「更多」
    menu_items.xread = {
        text = _("阅读X"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("我的首页"),
                callback = function() self:openHome() end,
            },
            {
                text = _("我的书架"),
                callback = function() self:openShelf() end,
            },
            {
                -- 0.6.224：从「更多」迁入，跟在「我的书架」下面，避免两个书架入口分散。
                text = _("本地书架"),
                callback = function() self:showLocalBooks() end,
            },
            {
                text = _("地址管理"),
                callback = function() self:showServerManage() end,
            },
            {
                text = _("账号管理"),
                callback = function() self:showAccountManage() end,
            },
            -- 0.6.222：测试管理移到「更多」面板（关于本机之上），
            -- KOReader 主菜单「阅读X」不再重复列这份入口。
            {
                text = _("关于本机"),
                callback = function() self:showAboutPanel() end,
            },
        },
    }
    -- 0.6.141：记下这份子项表，首页点标题时用它把菜单直接落进「阅读X」这一层
    -- （feature_home.lua 的 _enterXReadMenuLevel 按这张表和文本定位那一行）。
    self._xreadMenuSub = menu_items.xread.sub_item_table
    self._xreadMenuText = menu_items.xread.text
end
-- 测试连接：成功回报「地址 + 耗时」，失败回报原因（脱敏截断）
-- 菜单和验收脚本共用这一条路径，避免两处逻辑漂移
-- opts.quiet      = true 时不弹回执/不弹「正在连接」过程卡（测试管理页就地回显）
-- opts.on_result  = function(ok, short, full, note)：无论成败都会回调一次
function XRead:testConnection(opts)
    opts = opts or {}
    local on_result = opts.on_result
    local quiet = opts.quiet == true
    local addr = display_address(self:backendAddress())
    local t0 = now_ms()
    -- 统一回执出口：面板拿 short（一行内放得下），独立调用走弹窗拿 full+note
    local function report(ok, short, full, note)
        if type(on_result) == "function" then
            Safe.safe(on_result, ok, short, full, note)
        end
        if quiet then return end
        if note then
            self:showInfo{ msg = full, note = note }
        else
            self:showInfo(full)
        end
    end
    -- 先做 2.5s 的可达性探测：地址/端口不通时立刻给结论，
    -- 不再让界面卡在同步 health 请求上等到超时。
    local started = self:withBackend(function()
        local ok, res, res_text = guard(function() return self.client:health({ timeout = 3 }) end)
        local ms = math.floor(now_ms() - t0 + 0.5)
        local good = ok and type(res) == "table" and res.isSuccess ~= false
        if good then
            logger.info("xread health ok", ms, "ms")
            Plog.dlog("test_conn", "OK addr=%s ms=%s", tostring(addr), tostring(ms))
            -- 连接成功：立刻把顶部「已断开」纠正为「已连接」，别等下一轮心跳。
            -- 原来只弹提示，头部要等 60s 一轮的心跳或手动刷新才变，于是出现
            -- 「弹窗说已连接、顶部却显示已断开」的矛盾。
            self._health_ok = true
            self:clearBackendDown()
            guard(function() ActivityStatus.setBase(ActivityStatus.statusText(true), true) end)
            -- 成功也给回执：结论 + 地址 + 耗时，能判断是否连错了机器
            report(true,
                T(_("已连接 · %1 ms"), tostring(ms)),
                T(_("已连接：%1（%2 ms）"), addr, tostring(ms)))
            if Autotest.enabled() then Autotest.log("health_ok") end
            return
        end
        local reason
        if not ok then
            -- 0.7.19：guard 失败时 res 是 E 号（EX0004），原因在第三个返回值里。
            -- 只取 res 会让面板状态行只剩「连接失败：EX0004」，用户看不懂。
            reason = tostring(res_text or res)
        elseif type(res) == "table" then
            reason = tostring(res.errorMsg or "")
        else
            reason = ""
        end
        if reason == "" then reason = _("后端无响应") end
        reason = readable_error(reason)
        logger.warn("xread health failed:", reason)
        Plog.dlogw("test_conn", "FAIL addr=%s reason=%s", tostring(addr), tostring(reason))
        -- 端口通了但服务不健康：也进冷却，避免反复等
        self:markBackendDown(reason)
        -- 0.7.14：探活过（端口通）不代表可用——结论是失败，顶部不能停在「已连接」
        self:pushConnStatus(false)
        report(false,
            T(_("连接失败：%1"), reason),
            T(_("连接失败：%1"), addr), reason)
    end, { force = true, timeout = 2.5, connecting = not quiet, quiet = quiet,
           on_fail = function(reason)
               -- 探活就没通：同样要给面板一个结论（原来只弹「后端不可达」卡）
               -- 0.7.19：这一支也要过 readable_error——没被 map_socket_err 认出来的
               -- errno 会把英文原文（Transport endpoint is not connected）直接
               -- 拼进状态行，用户看不懂。
               local why = readable_error(tostring(reason))
               report(false,
                   T(_("连接失败：%1"), why),
                   T(_("连接失败：%1"), addr), why)
           end })
    if started == false then
        -- 没填地址就没探活：别让面板一直停在「正在检测」
        report(false, T(_("连接失败：%1"), _("未设置后端地址")),
            _("还没有设置后端地址"))
    end
end

-- ---------- 主菜单 ----------

-- 后台取章节目录写 meta_cache（错峰用，失败无声）。网络请求放 fork 子进程：getChapterList 最长 30s+重试，
-- 主线程同步跑会把「返回首页后点更多/翻页/点书」冻结；子进程直写磁盘 JSON，主线程非阻塞轮询回收。
-- 0.6.151（D20）并发与取消：原来只校验排队代次，点书后仍有最多 4 个 fork 抢同一条 HTTP，表现为点书更慢、首屏等更久，500MB 设备还被并发内存放大。
-- 现在同时在途最多 2 个，且开书瞬间把在途的 terminate + waitpid 回收。

function XRead:warmup()
    if self._warmed then return end
    self._warmed = true
    UIManager:scheduleIn(3, function()
        Perf.begin("warmup")
        guard(function() self.meta_cache:warm() end)
        Perf.finish("warmup")
    end)
end

-- ---------- 第一步：自绘书架视觉层（数据仍走 xread.net.client） ----------
-- 把「最近在读」的书组装成首页 hero 数据。
-- 封面右侧信息分行：作者·来源 / 阅读进度·上次时间 / 分类·章数 / 简介
-- 供 showHome 与「刷新最近阅读」局部刷新共用，避免两处格式漂移。
function XRead:_makeHeroInfo(hero_book, cover_paths)
    return HeroInfo.build(self, hero_book, cover_paths)
end

-- ---------- 书架长按进来的目录页（选中就直接开书） ----------

-- ---------- 阅读器内：目录 / 跳章 ----------

-- 目录页预加载高亮：第 i 章正在后台缓存时返回 "active"

-- ---------- 章节缓存状态 / 目录灰底 ----------
-- 0.6.232：判定与刷新逻辑拆到 xread/feature/feature_chapter_state.lua，main 只留委托。
-- 0.6.288：委托本身也下沉到 xread/host/catalog.lua（它是目录层唯一的调用方），
-- 前提是 ctx 已在 mount 之前就绪——见本文件末尾 ctx 赋值的位置说明。
-- 0.6.214（P0）：目录点章先做 120ms 合帧。连点不同章节时只保留最后一章，
-- 避免两次图目录点击各起一条换文档流程，在 ReaderUI 上互相抢。

-- 从目录点章节：目录先留着盖住底层书架，等新文档真正就绪（onReaderReady）再关。
-- 之前是「关目录 + 立即全刷 + switchDocument」，中间空档会把书架画出来，
-- 真机表现为点章节先闪一下书架再进正文。

-- ---------- 开书：1 章即开 ----------
-- 开书没走成（未登录 / 目录为空）时的收尾：解除开书标记，
-- 并把 openBook 开头为「让路」而停掉的首页定时任务放回去，
-- 否则首页时钟与连接状态会一直停在点书那一刻，封面也不再重试。
-- 0.6.287：TC-130 修好后暴露的老洞——0.6.232 把流程拆到 xread/feature/feature_open_html.lua
-- 时漏了这个 require，OpenHtml 一直是 nil（只有「换章不闪屏」那条路径会踩到）。
-- 懒加载：本文件加载期不引入 feature 层，避免装配顺序依赖。
local function openHtmlModule()
    return require("xread.feature.feature_open_html")
end

function XRead:_openHtmlSeamless(path, after_open)
    return openHtmlModule().open(Mod232.ctx, self, path, after_open)
end

-- ---------- 内存水位线 → xread/feature/feature_mem_guard.lua ----------
-- 0.6.232：阈值线与回收动作已拆到模块，调用点签名不变，这里只保留委托。
local MemGuard = require("xread.feature.feature_mem_guard")
function XRead:memGuard(tag, soft_override, hard_override)
    return MemGuard.guard_now(self, Mod232.ctx, tag, soft_override, hard_override)
end
function XRead:memGuardTick(tag)
    return MemGuard.guard_tick(self, Mod232.ctx, tag)
end

-- 0.6.214（P1）：切章等待反馈。
-- 只在换文档超过 150ms 时才出卡片，避免缓存命中/同章定位闪一下；
-- 不提供取消按钮：切章是 KOReader 核心同步加载，假取消只会让用户误以为停了。
-- 返回 finish()，在 after_open（新文档真正 show 完）时收卡。

-- ---------- 0.6.232 拆出模块的依赖注入 ----------
-- 三处拆出的模块（open_html / mem_guard / chapter_state）都用显式 ctx 拿依赖，
-- 避免它们反向 require main.lua。
-- 0.6.288：这段赋值从文件末尾提到 mount 之前。原先「先 mount、后赋 ctx」意味着
-- 任何在 setup 期读 ctx 的模块都会拿到 nil，只是恰好没人读；现在 catalog 模块
-- 要在 setup 期接住 ctx（章节缓存状态/目录灰底委托跟着下沉），顺序必须正过来。
Mod232.ctx = {
    Context = Context, Perf = Perf, Repaint = Repaint, SHARED = SHARED,
    UIManager = UIManager, Autotest = Autotest, autotest_now = autotest_now,
    wallClock = wallClock, guard = guard,
    bookCacheStem = bookCacheStem, isComicBook = isComicBook, isComic = isComic,
}

require("xread.core.plugin_host").mount_features{
    XRead = XRead, SHARED = SHARED, LocalUtil = LocalUtil,
    BackendProbe = BackendProbe, Ctx = Mod232.ctx,
    PAGE_MODES = require("xread.reader.reader_toolbar_ui").PAGE_MODES,
}

return XRead
