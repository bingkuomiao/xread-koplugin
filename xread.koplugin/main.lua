-- xread.koplugin/main.lua
local Safe = require("xread.core.err").scope("main")
local Mod232 = {}   -- 0.6.232：拆出模块的 ctx 载体（文件末尾统一赋值）
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local guard = Err.scope("main", "main.guard").safe
local Perf = require("xread.core.perf")
local DataStorage  = require("datastorage")
local LuaSettings  = require("luasettings")
local UIManager    = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ConfirmBox   = require("ui/widget/confirmbox")
local Event        = require("ui/event")
local util         = require("util")
local lfs          = require("libs/libkoreader-lfs")
local logger       = require("logger")
local _            = require("gettext")
local LocalUtil    = require("xread.core.local_util")
local Paths        = require("xread.core.paths")
local Client = require("xread.net.client")
local CoverCache = require("xread.cache.cover_cache")
local ChapterCache = require("xread.cache.chapter_cache")
local WallClock = require("xread.core.timer")
local wallClock = WallClock.now
local MetaCache = require("xread.cache.meta_cache")
local Repaint = require("xread.uikit.repaint")
local Lifecycle = require("xread.core.lifecycle")
local BookExport = require("xread.book.book_export")
local ReadingStats = require("xread.book.reading_stats")
local BackendProbe = require("xread.net.backend_probe")
local ProgressToast = require("xread.panels.progress_toast")
local EngineProgress = require("xread.uikit.engine_progress")
local ActivityStatus = require("xread.core.activity_status")
local MessageBox = require("xread.panels.message_box")
-- 调度入口护栏：非法 action 丢弃，避免 release 构建在 _checkTasks 直接崩溃。
local function callable(value)
    if type(value) == "function" then return true end
    if type(value) == "table" then
        local mt = getmetatable(value)
        return type(mt) == "table" and type(mt.__call) == "function"
    end
    return false
end
local function installQueueGuard()
    if rawget(UIManager, "_xread_schedule_guarded") then return false end
    local original = rawget(UIManager, "schedule")
    if type(original) ~= "function" then return false end
    rawset(UIManager, "_xread_schedule_guarded", true)
    local dropped = 0
    rawset(UIManager, "schedule", function(self, sched_time, action, ...)
        if not callable(action) then
            dropped = dropped + 1
            if dropped <= 3 then
                local tb = debug and debug.traceback and debug.traceback("", 2) or ""
                tb = tostring(tb):gsub("stack traceback:", "schedule caller:")
                logger.warn(string.format(
                    "[XRead][QueueGuard] invalid scheduled action type=%s dropped=%d\n%s",
                    type(action), dropped, tb))
            end
            return
        end
        return original(self, sched_time, action, ...)
    end)
    return true
end
local function installWidgetInvertGuard()
    if rawget(UIManager, "_xread_widget_invert_guarded") then return false end
    local original = rawget(UIManager, "widgetInvert")
    if type(original) ~= "function" then return false end
    rawset(UIManager, "_xread_widget_invert_guarded", true)
    rawset(UIManager, "widgetInvert", function(self, widget, x, y, w, h)
        if not widget or not x or not y then return end
        local dimen = type(widget) == "table" and widget.dimen or nil
        local dw = type(dimen) == "table" and dimen.w or nil
        local dh = type(dimen) == "table" and dimen.h or nil
        if (not w and not dw) or (not h and not dh) then
            logger.warn("[XRead][WidgetInvertGuard] skip widget without dimen: "
                .. tostring(type(widget) == "table" and (widget.name or widget.id) or widget))
            return
        end
        return original(self, widget, x, y, w, h)
    end)
    return true
end
local XRead = WidgetContainer:extend{
    name = "xread",
    is_doc_only = false,
    version = LocalUtil.readPluginVersion(),
}
local SETTINGS_FILE = DataStorage:getSettingsDir() .. "/xread.lua"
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
    guard(function() util.makePath(Paths.wallpaperDir()) end)
    guard(function() util.makePath(Paths.updateLocalDir()) end)
end
local BOOK_DIR = Paths.bookDir()
Paths.set(BOOK_DIR)
local SHARED = require("xread.core.shared")
local Context = require("xread.core.context")
Context.setup(SHARED)
SHARED.services.lifecycle = SHARED.services.lifecycle or Lifecycle
Lifecycle.acquire("app", "app")
-- 设置/网络客户端/三套缓存等跨实例基础设施统一存入显式运行时服务。
local RUNTIME_FIELDS = { settings = true, client = true, cover_cache = true,
    chapter_cache = true, meta_cache = true, _scheduleIdle = true,
    _shelf_page = true, _home_shelf_page = true, _last_open_book_url = true }
SHARED.services.plugin_runtime = SHARED.services.plugin_runtime or {}
local instance_mt = { __index = function(t, k)
    local runtime = SHARED.services.plugin_runtime
    if runtime[k] ~= nil then return runtime[k] end
    if RUNTIME_FIELDS[k] then return nil end
    return XRead[k]
end, __newindex = function(t, k, v)
    if RUNTIME_FIELDS[k] then
        SHARED.services.plugin_runtime[k] = v
    else
        rawset(t, k, v)
    end
end }
local base_extend = XRead.extend
XRead.extend = function(self, o)
    o = base_extend(self, o)
    if self == XRead then setmetatable(o, instance_mt) end
    return o
end
LocalUtil.init{
    SHARED = SHARED,
    chapterCache = ChapterCache,
    comicLayout = require("xread.reader.comic_layout"),
    repaint = Repaint,
}
local reapSubProcess, reapSubProcessAsync = LocalUtil.reapSubProcess, LocalUtil.reapSubProcessAsync
local display_address = LocalUtil.display_address
local pageChapterIndex, chapterTitleAgrees = LocalUtil.pageChapterIndex, LocalUtil.chapterTitleAgrees
local xreadTocEntries = LocalUtil.xreadTocEntries
local chapterHtmlHead, chapterBlock = LocalUtil.chapterHtmlHead, LocalUtil.chapterBlock
local bookCacheStem = LocalUtil.bookCacheStem
local cleanupOldBatches = LocalUtil.cleanupOldBatches
local comicMarkPath = LocalUtil.comicMarkPath
local writeComicMark, isComicBook = LocalUtil.writeComicMark, LocalUtil.isComicBook
local isComic = LocalUtil.isComic
local fileSize, hotReload = LocalUtil.fileSize, LocalUtil.hotReload
local disableEndPopup, restoreEndPopup = LocalUtil.disableEndPopup, LocalUtil.restoreEndPopup
local autotest_now, now_ms = LocalUtil.autotest_now, LocalUtil.now_ms
local function move_item_after(tab_item_table, key, after_key)
    if type(tab_item_table) ~= "table" then return false end
    for _i, tab in ipairs(tab_item_table) do
        if type(tab) == "table" then
            local key_pos, after_pos
            for j, item in ipairs(tab) do
                if type(item) == "table" then
                    if item.id == key then key_pos = j end
                    if item.id == after_key then after_pos = j end
                end
            end
            if key_pos then
                if after_pos and key_pos ~= after_pos + 1 then
                    local item = table.remove(tab, key_pos)
                    if key_pos < after_pos then after_pos = after_pos - 1 end
                    table.insert(tab, after_pos + 1, item)
                elseif not after_pos and key_pos ~= 1 then
                    local item = table.remove(tab, key_pos)
                    table.insert(tab, 1, item)
                end
                return true
            end
        end
    end
    return false
end
local function hookMenuOrder(self)
    local menu = self.ui and self.ui.menu
    if not menu or menu._xread_order_hooked then return end
    if type(menu.setUpdateItemTable) ~= "function" then return end
    menu._xread_order_hooked = true
    local orig = menu.setUpdateItemTable
    menu.setUpdateItemTable = function(m, ...)
        orig(m, ...)
        Safe.safe(move_item_after, m.tab_item_table, "xread", nil)
    end
end
function XRead:onExit()
    Lifecycle.close_all("exit")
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
    Safe.safe(function()
        if type(self.showKindleStatusBar) == "function" then return self:showKindleStatusBar() end
        local ok, AS = Safe.probe(require, "xread.menus.autosleep")
        if ok and type(AS) == "table" then AS.show_kindle_statusbar() end
    end)
end
require("xread.core.plugin_host").mount_core{
    XRead = XRead,
    SHARED = SHARED,
    LocalUtil = LocalUtil,
    BackendProbe = BackendProbe,
    MessageBox = MessageBox,
    ActivityStatus = ActivityStatus,
}
require("xread.panels.feedback").attach(XRead, {
    reapSubProcessAsync = reapSubProcessAsync, SHARED = SHARED,
})
local function warmup(self)
    if self._warmed then return end
    self._warmed = true
    WallClock.after("main.warmup", 3, function()
        Perf.begin("warmup")
        guard(function() self.meta_cache:warm() end)
        Perf.finish("warmup")
    end, WallClock.app_scope())
end
function XRead:init()
    Perf.begin("plugin_init")
    guard(function() installQueueGuard() end)
    guard(function() installWidgetInvertGuard() end)
    Perf.mark("boot_begin")
    self.settings = LuaSettings:open(SETTINGS_FILE)
    SHARED.runtime:set("plugin", self)
    guard(function() SHARED.services.settings_log.initLogTap(self) end)
    guard(function() Perf.stall_watch() end)
    Perf.mark("boot_settings")
    local U = require("xread.menus.updater")
    U.setup{ paths = Paths }
    guard(function() U:new{}:recoverInterruptedInstall() end)
    local local_v = U:new{}:getLocalVersion()
    if local_v and U.channelOf(local_v) == "beta" then
        U.defaultChannel = "beta"
    else
        U.defaultChannel = "stable"
        U:new{}:cleanBetaLeftovers()
    end
    Perf.mark("boot_channel")
    guard(function()
        EngineProgress.set_mode(SHARED.services.book_settings.openProgressMode(self))
        if Autotest.enabled() then
            Autotest.log("open_progress mode=" .. tostring(EngineProgress.get_mode())
                .. " installed=" .. tostring(EngineProgress.installed()))
        end
    end)
    Perf.mark("boot_progress")
    SHARED.runtime:set("zh_mode", tostring(SHARED.services.settings_log.getSetting(self, "zh_convert", "none") or "none"))
    util.makePath(BOOK_DIR)
    self.cover_cache = CoverCache:new(BOOK_DIR .. "/covers",
        SHARED.services.settings_log.getSetting(self, "address", "http://192.168.31.51:7777"),
        function() return SHARED.runtime:get("client") end, Client.request)
    self.chapter_cache = ChapterCache:new(BOOK_DIR .. "/chapters")
    ChapterCache.setOnPut(function(_book, _index)
        SHARED.services.catalog._notifyCatalogCache(self)
    end)
    SHARED.hooks:register("catalog_cache_notify", "main", function() SHARED.services.catalog._notifyCatalogCache(self) end)
    self.meta_cache = MetaCache:new(BOOK_DIR .. "/meta")
    self._scheduleIdle = ChapterCache.scheduleIdle
    self.meta_cache.on_order_dirty = function()
        SHARED.hooks:call("scheduleSilentOrderSync", self)
    end
    local address = SHARED.services.settings_log.getSetting(self, "address", "http://192.168.31.51:7777")
    if not SHARED.runtime:get("client") then
        SHARED.runtime:set("client", Client:new(address))
    else
        SHARED.runtime:get("client").address = address
    end
    self.client = SHARED.runtime:get("client")
    SHARED.runtime:set("settings", self.settings)
    Perf.mark("boot_caches")
    self.client.auth_sink = function() SHARED.services.backend._persistAuthState(self) end
    guard(function()
        local cid = tostring(SHARED.services.settings_log.getSetting(self, "client_id", "") or "")
        if cid == "" then
            cid = "xread-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
            SHARED.services.settings_log.saveSetting(self, "client_id", cid)
        end
        self.client.clientId = cid
        self.client.on_progress_stale = function(book, p)
            self.meta_cache:applyServerProgress(tostring(book and (book.bookUrl or book.name) or ""), p)
        end
    end)
    guard(function() SHARED.services.backend._restoreAuthState(self) end)
    -- 上次异常退出遗留的 _prev_end_action：仅在本进程尚未处于阅读禁用态时恢复，
    -- 且必须在下面 reader document 初始化之前处理，避免先写入 "nothing" 后又被旧值覆盖。
    local leftover = self.settings:readSetting("_prev_end_action")
    if leftover and G_reader_settings and SHARED.runtime:get("prev_end_action") == nil then
        SHARED.runtime:set("prev_end_action", leftover)
        restoreEndPopup()
    end
    self.ui.menu:registerToMainMenu(self)
    hookMenuOrder(self)
    Perf.mark("boot_menu")
    if self.ui.document then
        Context.set_ui(self.ui, "reader_init")
        SHARED.session:set("open_path", self.ui.document.file)
        if SHARED.session:get("txt_path") == self.ui.document.file then disableEndPopup() end
        SHARED.services.page_mode.setupCenterTap(self)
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
    SHARED.runtime:set("fm", self)
    guard(function() local PinLock = require("xread.menus.pinlock"); PinLock.set_ui{ timer = WallClock, err = Err, repaint = Repaint, screen_class = require("xread.panels.pinlock_screen"), shared = SHARED }; SHARED.services.pinlock = PinLock end)
    guard(function() require("xread.core.plugin_host").set_ui_hooks{ repaint = Repaint, progress_toast = ProgressToast, layout = require("xread.uikit.layout") } end)
    guard(function() require("xread.menus.autosleep").setup(self, SHARED) end)
    guard(function() SHARED.services.boot.applyBootTarget(self) end)
    guard(function() warmup(self) end)
    guard(function() SHARED.hooks:call("scheduleSilentOrderSync", self, 2.0) end)
    local autotest = os.getenv("XREAD_AUTOTEST")
    if autotest == "" then autotest = nil end
    if autotest then
        local ok_boot, Boot = Safe.probe(require, "dev.autotest_boot")
        if ok_boot and Boot and Boot.run then
            Boot.run({ self = self, SETTINGS_FILE = SETTINGS_FILE })
        elseif Autotest.enabled() and not tostring(Boot):find("module 'dev.autotest_boot' not found", 1, true) then
            logger.warn("xread autotest boot unavailable:", tostring(Boot))
        end
    end
    Perf.mark("boot_ready")
    Perf.finish("plugin_init")
    Perf.watchdog()
    guard(function() Perf.stall_watch() end)
end
function XRead:addToMainMenu(menu_items)
    menu_items.xread = {
        text = _("阅读X"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("我的首页"),
                callback = function() SHARED.services.home.openHome(self) end,
            },
            {
                text = _("我的书架"),
                callback = function() SHARED.services.shelf.openShelf(self) end,
            },
            {
                text = _("本地书架"),
                callback = function() SHARED.services.local_books.showLocalBooks(self) end,
            },
            {
                text = _("地址管理"),
                callback = function() SHARED.services.server.showServerManage(self) end,
            },
            {
                text = _("账号管理"),
                callback = function() SHARED.services.menu_entries.showAccountManage(self) end,
            },
            {
                text = _("关于本机"),
                callback = function() SHARED.services.update.showAboutPanel(self) end,
            },
        },
    }
    self._xreadMenuSub = menu_items.xread.sub_item_table
    self._xreadMenuText = menu_items.xread.text
end
local function openHtmlModule()
    return require("xread.feature.feature_open_html")
end
SHARED.services.open_html = { open = function(self, path, after_open)
    return openHtmlModule().open(Mod232.ctx, self, path, after_open)
end }
local MemGuard = require("xread.feature.feature_mem_guard")
Mod232.ctx = {
    Context = Context, Perf = Perf, Repaint = Repaint, SHARED = SHARED,
    UIManager = UIManager, Autotest = Autotest, autotest_now = autotest_now,
    wallClock = wallClock, guard = guard, Lifecycle = Lifecycle,
    bookCacheStem = bookCacheStem, isComicBook = isComicBook, isComic = isComic,
    BookExport = BookExport, ReadingStats = ReadingStats,
    WifiInfo = require("xread.panels.wifi_info"),
}
SHARED.services.mem_guard = { guard = function(self, tag, soft, hard) return MemGuard.guard_now(self, Mod232.ctx, tag, soft, hard) end }
require("xread.core.plugin_host").mount_features{
    XRead = XRead, SHARED = SHARED, LocalUtil = LocalUtil, Context = Context,
    BackendProbe = BackendProbe, Ctx = Mod232.ctx,
    Net = require("xread.net.api"), AsyncHttp = require("xread.net.async_http"),
    PAGE_MODES = require("xread.reader.reader_toolbar_ui").PAGE_MODES,
}
SHARED.services.subproc = package.loaded["xread.core.subproc"]
Lifecycle.attach({
    WallClock, package.loaded["xread.core.poll"],
    package.loaded["xread.core.subproc"], package.loaded["xread.net.async_http"],
})
return XRead
