-- xread.koplugin/main.lua
local Safe = require("xread.core.err").scope("main")
local Mod232 = {}   -- 0.6.232：拆出模块的 ctx 载体（文件末尾统一赋值）
local Autotest = require("xread.core.autotest")
local Plog = require("xread.core.plog")
local Err = require("xread.core.err")
local guard = Err.scope("main", "main.guard").safe
local Perf = require("xread.core.perf")
local DataStorage  = require("datastorage")
local LuaSettings  = require("luasettings")
local UIManager    = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ConfirmBox   = require("ui/widget/confirmbox")
local Trapper      = require("ui/trapper")
local Event        = require("ui/event")
local Device       = require("device")
local Screen       = Device.screen
local util         = require("util")
local lfs          = require("libs/libkoreader-lfs")
local logger       = require("logger")
local _            = require("gettext")
local T            = require("ffi/util").template
local ffiutil      = require("ffi/util")
local LocalUtil    = require("xread.core.local_util")
local Paths        = require("xread.core.paths")
local Client = require("xread.net.client")
local CoverCache = require("xread.cache.cover_cache")
local ChapterCache = require("xread.cache.chapter_cache")
local WallClock = require("xread.core.wall_clock")
local wallClock = WallClock.now
local MetaCache = require("xread.cache.meta_cache")
local Repaint = require("xread.xreadui.repaint")
local HeroInfo = require("xread.xreadui.hero_info")
local BookExport = require("xread.book.book_export")
local BackendProbe = require("xread.net.backend_probe")
local ProgressToast = require("xread.ui.progress_toast")
local EngineProgress = require("xread.reader.engine_progress")
local ActivityStatus = require("xread.core.activity_status")
local MessageBox = require("xread.ui.message_box")
local XRead = WidgetContainer:extend{
    name = "xread",
    is_doc_only = false,
    version = LocalUtil.readPluginVersion(),
}
local SETTINGS_FILE = DataStorage:getSettingsDir() .. "/xread.lua"
-- 0.7.72：撤销 0.7.70 的「霍尔传感器默认开启」。PW3 上强制打开合盖传感器后，
-- 静置/合盖休眠再唤醒会偶发屏幕完全无响应（触摸被挂在输入抑制态，电源键和合盖都救不回）。
-- 启动时只做一次安全回退：把 0.7.70 自动开启过的传感器关掉；之后尊重用户在 KOReader
-- 原生菜单「Disable cover events」里的选择，不再每次启动覆盖。
local function ensureKindleCoverEvents(plugin_settings)
    local powerd = Device and Device.powerd
    if not powerd or type(powerd.hasHallSensor) ~= "function" or not powerd:hasHallSensor() then
        return false
    end
    local migrated = false
    Safe.safe(function()
        migrated = plugin_settings and plugin_settings:readSetting("kindle_cover_safe_072") == true
    end)
    if migrated then
        local on = false
        Safe.safe(function()
            on = G_reader_settings:readSetting("kindle_hall_effect_sensor_enabled") == true
        end)
        Plog.dlog("kindle_cover", "hall sensor kept=%s", tostring(on))
        return on
    end
    local was_on = false
    Safe.safe(function()
        was_on = G_reader_settings:readSetting("kindle_hall_effect_sensor_enabled") == true
    end)
    local ok = false
    Safe.safe(function()
        if type(powerd.onToggleHallSensor) == "function" then
            powerd:onToggleHallSensor(false)
            ok = true
        end
    end)
    Safe.safe(function()
        if plugin_settings then
            plugin_settings:saveSetting("kindle_cover_safe_072", true)
            if plugin_settings.flush then plugin_settings:flush() end
        end
    end)
    Plog.dlog("kindle_cover", "hall sensor disabled_for_safety=%s was_on=%s", tostring(ok), tostring(was_on))
    if Autotest.enabled() then
        Autotest.logf("kindle_cover hall_disabled=%s was_on=%s", tostring(ok), tostring(was_on))
    end
    return false
end
-- 0.7.62：首启把旧三处数据整体搬进 <data>/xread/，必须在任何模块取 Paths.bookDir()
-- 之前跑（LocalUtil.init、各 cache:new 都在下面），否则会先按旧路径建出空目录。
-- 迁移逻辑内联在此（不放 core/paths）：paths 是纯叶子契约，不得 require 项目内部模块或裸 pcall。
do
    local data_dir = DataStorage:getDataDir()
    local guard = Err.scope("main", "main.migrateDirs").safe
    guard(function() util.makePath(Paths.root()) end)
    local moves = {
        { data_dir .. "/xread_books", Paths.bookDir() },
        { data_dir .. "/xread-diag", Paths.diagDir() },
        { data_dir .. "/xread_update", Paths.updateDir() },
    }
    for _, pair in ipairs(moves) do
        local old, new = pair[1], pair[2]
        guard(function()
            if lfs.attributes(old, "mode") ~= "directory" then return end
            if lfs.attributes(new, "mode") then return end
            os.rename(old, new)
        end)
    end
end
local BOOK_DIR = Paths.bookDir()
Paths.set(BOOK_DIR)
local SHARED = require("xread.core.shared")
local Context = require("xread.core.context")
Context.setup(SHARED)

LocalUtil.init{ SHARED = SHARED }
local reapSubProcess, reapSubProcessAsync = LocalUtil.reapSubProcess, LocalUtil.reapSubProcessAsync
local display_address = LocalUtil.display_address
local pageChapterIndex, chapterTitleAgrees = LocalUtil.pageChapterIndex, LocalUtil.chapterTitleAgrees
local xreadTocEntries, looksLikeComic = LocalUtil.xreadTocEntries, LocalUtil.looksLikeComic
local chapterHtmlHead, chapterBlock = LocalUtil.chapterHtmlHead, LocalUtil.chapterBlock
local bookCacheStem = LocalUtil.bookCacheStem
local cleanupOldBatches = LocalUtil.cleanupOldBatches
local comicMarkPath = LocalUtil.comicMarkPath
local writeComicMark, isComicBook = LocalUtil.writeComicMark, LocalUtil.isComicBook
local isComic = LocalUtil.isComic
local fileSize, hotReload = LocalUtil.fileSize, LocalUtil.hotReload
local disableEndPopup, restoreEndPopup = LocalUtil.disableEndPopup, LocalUtil.restoreEndPopup
local autotest_now, now_ms = LocalUtil.autotest_now, LocalUtil.now_ms
local readable_error, readable_error_parts = LocalUtil.readable_error, LocalUtil.readable_error_parts
local moveItemAfter = LocalUtil.moveItemAfter

function XRead:hookMenuOrder()
    local menu = self.ui and self.ui.menu
    if not menu or menu._xread_order_hooked then return end
    if type(menu.setUpdateItemTable) ~= "function" then return end
    menu._xread_order_hooked = true
    local orig = menu.setUpdateItemTable
    menu.setUpdateItemTable = function(m, ...)
        orig(m, ...)
        Safe.safe(moveItemAfter, m.tab_item_table, "xread", nil)
    end
end

--- 0.7.64：KOReader 退出时把插件压在窗口栈上的自有页面一并关掉。
-- KOReader 的「退出」菜单走 broadcastEvent(Event:new("Exit")) → DeviceListener:onExit →
-- menu:exitOrRestart()，它只关 FileManager / ReaderUI，之后靠「窗口栈为空」让
-- UIManager 在下一轮 handleInput 自己 quit。插件的首页（xread_home）等全屏页是额外
-- 压在栈上的窗口，不跟着关就会一直兜住窗口栈 —— 表现就是「点退出没反应，还停在
-- 插件页面」。Exit 事件会广播给 UI 的模块（插件实例就是模块），这里只关带插件标记
-- 的窗口，FileManager / ReaderUI 仍由 KOReader 自己关。
function XRead:onExit()
    local owned = {}
    Safe.safe(function()
        for _, win in ipairs(UIManager._window_stack or {}) do
            local w = win and win.widget
            if w then
                local name = w.name
                local mine = w._xread_owned == true or w._xread_modal_surface == true
                    or w._xread_transient == true or w._xread_home_occluder == true
                    or (type(name) == "string" and name:sub(1, 5) == "xread")
                if mine then owned[#owned + 1] = w end
            end
        end
    end)
    for i = #owned, 1, -1 do
        local w = owned[i]
        Safe.safe(function()
            if UIManager:isWidgetShown(w) then UIManager:close(w) end
        end)
    end
end

require("xread.core.plugin_host").mount_core{
    XRead = XRead,
    SHARED = SHARED,
    LocalUtil = LocalUtil,
    BackendProbe = BackendProbe,
    MessageBox = MessageBox,
    ActivityStatus = ActivityStatus,
}

require("xread.ui.feedback").attach(XRead, {
    reapSubProcessAsync = reapSubProcessAsync,
})

function XRead:init()
    Perf.begin("plugin_init")
    Perf.mark("boot_begin")
    self.settings = LuaSettings:open(SETTINGS_FILE)
    SHARED.plugin = self
    guard(function() self:initLogTap() end)
    guard(function() Perf.stall_watch() end)
    Perf.mark("boot_settings")
    -- 0.7.72：一次性关闭 0.7.70 自动开启的 Kindle 霍尔传感器（防休眠后触摸失效）
    guard(function() ensureKindleCoverEvents(self.settings) end)
    local U = require("xread.core.updater")
    local local_v = U:new{}:getLocalVersion()
    if local_v and U.channelOf(local_v) == "beta" then
        U.defaultChannel = "beta"
    else
        U.defaultChannel = "stable"
        U:new{}:cleanBetaLeftovers()
    end
    Perf.mark("boot_channel")
    guard(function()
        EngineProgress.set_mode(self.openProgressMode and self:openProgressMode() or "hide")
        if Autotest.enabled() then
            Autotest.log("open_progress mode=" .. tostring(EngineProgress.get_mode())
                .. " installed=" .. tostring(EngineProgress.installed()))
        end
    end)
    Perf.mark("boot_progress")
    SHARED.zh_mode = tostring(self:getSetting("zh_convert", "none") or "none")
    util.makePath(BOOK_DIR)
    self.cover_cache = CoverCache:new(BOOK_DIR .. "/covers",
        self:getSetting("address", "http://192.168.31.51:7777"),
        function() return SHARED.client end)
    self.chapter_cache = ChapterCache:new(BOOK_DIR .. "/chapters")
    ChapterCache.setOnPut(function(_book, _index)
        self:_notifyCatalogCache()
    end)
    SHARED.catalog_cache_notify = function() self:_notifyCatalogCache() end
    self.meta_cache = MetaCache:new(BOOK_DIR .. "/meta")
    self._scheduleIdle = ChapterCache.scheduleIdle
    self.meta_cache.on_order_dirty = function()
        if SHARED.scheduleSilentOrderSync then SHARED.scheduleSilentOrderSync(self) end
    end
    local address = self:getSetting("address", "http://192.168.31.51:7777")
    if not SHARED.client then
        SHARED.client = Client:new(address)
    else
        SHARED.client.address = address
    end
    self.client = SHARED.client
    SHARED.settings = self.settings
    Perf.mark("boot_caches")
    self.client.auth_sink = function() self:_persistAuthState() end
    guard(function()
        local cid = tostring(self:getSetting("client_id", "") or "")
        if cid == "" then
            cid = "xread-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
            self:saveSetting("client_id", cid)
        end
        self.client.clientId = cid
        self.client.on_progress_stale = function(book, p)
            self.meta_cache:applyServerProgress(tostring(book and (book.bookUrl or book.name) or ""), p)
        end
    end)
    guard(function() self:_restoreAuthState() end)
    self.ui.menu:registerToMainMenu(self)
    self:hookMenuOrder()
    Perf.mark("boot_menu")
    if self.ui.document then
        Context.set_ui(self.ui, "reader_init")
        SHARED.open_path = self.ui.document.file
        if SHARED.txt_path == self.ui.document.file then disableEndPopup() end
        self:setupCenterTap()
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
    local leftover = self.settings:readSetting("_prev_end_action")
    if leftover and G_reader_settings then
        SHARED.prev_end_action = leftover
        restoreEndPopup()
    end
    SHARED.fm = self
    guard(function() self:applyBootTarget() end)
    guard(function() self:warmup() end)
    guard(function() SHARED.scheduleSilentOrderSync(self, 2.0) end)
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

function XRead:addToMainMenu(menu_items)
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
            {
                text = _("关于本机"),
                callback = function() self:showAboutPanel() end,
            },
        },
    }
    self._xreadMenuSub = menu_items.xread.sub_item_table
    self._xreadMenuText = menu_items.xread.text
end
function XRead:testConnection(opts)
    opts = opts or {}
    local on_result = opts.on_result
    local quiet = opts.quiet == true
    local addr = display_address(self:backendAddress())
    local t0 = now_ms()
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
    local started = self:withBackend(function()
        local ok, res, res_text = guard(function() return self.client:health({ timeout = 3 }) end)
        local ms = math.floor(now_ms() - t0 + 0.5)
        local good = ok and type(res) == "table" and res.isSuccess ~= false
        if good then
            logger.info("xread health ok", ms, "ms")
            Plog.dlog("test_conn", "OK addr=%s ms=%s", tostring(addr), tostring(ms))
            self._health_ok = true
            self:clearBackendDown()
            guard(function() ActivityStatus.setBase(ActivityStatus.statusText(true), true) end)
            report(true,
                T(_("已连接 · %1 ms"), tostring(ms)),
                T(_("已连接：%1（%2 ms）"), addr, tostring(ms)))
            if Autotest.enabled() then Autotest.log("health_ok") end
            return
        end
        local reason
        if not ok then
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
        self:markBackendDown(reason)
        self:pushConnStatus(false)
        report(false,
            T(_("连接失败：%1"), reason),
            T(_("连接失败：%1"), addr), reason)
    end, { force = true, timeout = 2.5, connecting = not quiet, quiet = quiet,
           on_fail = function(reason)
               local why = readable_error(tostring(reason))
               report(false,
                   T(_("连接失败：%1"), why),
                   T(_("连接失败：%1"), addr), why)
           end })
    if started == false then
        report(false, T(_("连接失败：%1"), _("未设置后端地址")),
            _("还没有设置后端地址"))
    end
end



function XRead:warmup()
    if self._warmed then return end
    self._warmed = true
    UIManager:scheduleIn(3, function()
        Perf.begin("warmup")
        guard(function() self.meta_cache:warm() end)
        Perf.finish("warmup")
    end)
end

function XRead:_makeHeroInfo(hero_book, cover_paths)
    return HeroInfo.build(self, hero_book, cover_paths)
end






local function openHtmlModule()
    return require("xread.feature.feature_open_html")
end

function XRead:_openHtmlSeamless(path, after_open)
    return openHtmlModule().open(Mod232.ctx, self, path, after_open)
end

local MemGuard = require("xread.feature.feature_mem_guard")
function XRead:memGuard(tag, soft_override, hard_override)
    return MemGuard.guard_now(self, Mod232.ctx, tag, soft_override, hard_override)
end
function XRead:memGuardTick(tag)
    return MemGuard.guard_tick(self, Mod232.ctx, tag)
end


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
