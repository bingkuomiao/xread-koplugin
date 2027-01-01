local logger = require("logger")
local Context = require("xread.core.context")
local Plog = require("xread.core.plog")
local ReaderToolbar = require("xread.uikit.reader_toolbar")
local ChapterNo = require("xread.core.chapter_no")
local QuickPanel = require("xread.reader.quick_panel")
local MessageBox = require("xread.panels.message_box")
local Device = require("device")
local UIManager = require("ui/uimanager")
local Autotest = require("xread.core.autotest")
local _ = require("gettext")
local T = require("ffi/util").template
local Perf = require("xread.core.perf")
local SwipeGate = { CONFIRM_WINDOW = 1.5 }
function SwipeGate.gate(mode, dir, last, now)
    if mode == "off" then return "ignore" end
    if mode ~= "edge" and mode ~= "double" then mode = "edge" end
    if dir ~= "east" and dir ~= "west" then return "ignore" end
    if mode == "double" then
        if last and last.dir == dir
            and ((tonumber(now) or 0) - (tonumber(last.at) or 0)) <= SwipeGate.CONFIRM_WINDOW then
            return "go"
        end
        return "confirm"
    end
    return "go"
end
local Paths = require("xread.core.paths")
local ActivityStatus = require("xread.core.activity_status")
local Overlay = require("xread.uikit.overlay")
local Night = require("xread.reader.reader_night")
local LocalUtil = require("xread.core.local_util")
local MU = require("xread.uikit.util")
local WifiInfo = require("xread.panels.wifi_info")
local Err = require("xread.core.err")
local Timer = require("xread.core.timer")
local guard = Err.scope("toolbar", "toolbar.guard").safe
local wallClock = Timer.now
local M, api, ui_api = {}, {}, {}
function M.setup(env)
    local XRead = env.XRead; local _showLegacyQuickPanel
    local onReaderTapZone, onReaderFooterGuard
    local SHARED = env.SHARED
    SHARED.services.page_mode = api
    SHARED.services.toolbar_ui = ui_api
    ui_api.visualNightOn = function(self) return Night.visualNightOn(self) end
    local BOOK_DIR = Paths.bookDir()  -- 0.6.253：路径走单例，不再吃 env 透传
    local fileSize = env.fileSize
    local BackendProbe = env.BackendProbe
    local buildMiuiToolbarOptions = QuickPanel.setupToolbarOptions{ SHARED = SHARED, guard = guard,
        Context = Context, ChapterNo = ChapterNo, ActivityStatus = ActivityStatus, Autotest = Autotest,
        Night = Night, LocalUtil = LocalUtil, MU = MU, WifiInfo = WifiInfo, MessageBox = MessageBox }
-- 冷开漫画时牌比阅读器先上屏，那几秒 ReaderUI 还没建好，工具栏（挂在 ReaderUI 上）
-- 根本无处可弹；旧写法还要求 SHARED.session.book + 非空目录，那会儿两者都还没有，
-- 于是点了完全没反应。现在分两段：就绪了就立刻弹；没就绪先记下来，
-- 把牌上提示行改成「菜单会在打开后自动显示」，onReaderReady 到位后补弹一次。
ui_api._plateTapOpenMenu = function(self)
    local ui = Context.current(self)
    if ui and ui.document and SHARED.session:get("book") then
        self._plate_tap_pending = nil
        guard(function() ui_api.showMiuiToolbar(self) end)
        return true
    end
    self._plate_tap_pending = true
    guard(function()
        require("xread.reader.comic_plate").set_hint(_("菜单会在打开后自动显示"))
    end)
    if Autotest.enabled() then Autotest.log("plate_tap pending_menu=1") end
    return false
end
ui_api._flushPlateTapPending = function(self)
    if not self._plate_tap_pending then return end
    self._plate_tap_pending = nil
    if Autotest.enabled() then Autotest.log("plate_tap pending_menu=flush") end
    Timer.next_tick(function()
        guard(function() ui_api.showMiuiToolbar(self) end)
    end, Timer.book_scope())
end
ui_api.showMiuiToolbar = function(self)
    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
    if not book or not chapters or #chapters == 0 then
        SHARED.services.feedback.showInfo(self, _("这本书不是从阅读X打开的"))
        return
    end
    -- 面板已关闭（点了按钮/点外部收起）时清掉残留引用，否则会一直挡住重新呼出
    if SHARED.runtime:get("panel") then
        if SHARED.runtime:get("panel").closed then SHARED.runtime:set("panel", nil) else return end
    end
    -- 原调用 _refreshReaderChromeFromPage 会重建 header，还可能触发下一批预取（fork），
    -- 真机表现为点中部后要等一会儿才弹面板。这里只同步重算 index。
    guard(function()
        local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
        local p = tonumber(footer and footer.pageno)
        if not p or not SHARED.session:get("chapters") then return end
        local ok_idx, idx = guard(LocalUtil.pageChapterIndex, Context.current(self), p, SHARED.session:get("chapters"),
            SHARED.session:get("doc_first"), SHARED.session:get("doc_last"))
        if ok_idx and idx and idx >= 1 then SHARED.session:set("index", idx)end
    end)
    local index = math.max(1, math.min(SHARED.session:get("index") or 1, #chapters))
    local font_size = 23
    guard(function()
        local f = Context.current(self) and Context.current(self).font
        if f and f.configurable and f.configurable.font_size then
            font_size = tonumber(f.configurable.font_size) or font_size
        end
    end)
    local opts = buildMiuiToolbarOptions(self, book, chapters, index, font_size)
    opts.night_dark = Night.visualNightOn(self) == true
    local panel, err = ReaderToolbar.show(opts, "xread-" .. tostring(SHARED.session:get("open_path") or "reader"))
    Perf.finish("quick_panel", "ok=" .. tostring(panel ~= nil))
    if not panel then
        logger.warn("xread miui toolbar failed:", tostring(err))
        SHARED.services.feedback.showInfo(self, _("工具栏打开失败，已改用旧面板"))
        return _showLegacyQuickPanel(self)
    end
    -- 打开后只回显已知连接状态，不在 UI 线程重新探测。
    -- 原来这里每呼出一次工具栏就同步打 2 个请求（各 3s 超时，最坏阻塞 6s），
    -- 表现就是「点正文中央，工具栏好几秒才响应」。状态由首页心跳维护（60s 一次），
    -- 只有从未探测过（nil）时才在后台补一次。
    Timer.fire("toolbar_ui", 0.5, function()
        if not panel or panel.closed then return end
        local healthy = self._health_ok
        if healthy ~= nil then
            guard(function() ActivityStatus.setBase(ActivityStatus.statusText(healthy), healthy) end)
            guard(function() ActivityStatus.refresh() end)
            return
        end
        -- 未知状态只用异步探活补一次，绝不在 UI 线程同步打 health。
        if type(BackendProbe) ~= "table" or type(SHARED.services.backend) ~= "table" or type(SHARED.services.backend.backendAddress) ~= "function" then
            guard(function() ActivityStatus.setBase(ActivityStatus.statusText(nil), nil) end)
            guard(function() ActivityStatus.refresh() end)
            return
        end
        local addr = SHARED.services.backend.backendAddress(self)
        local seq = tonumber(self._conn_seq) or 0
        local function on_probe(ok)
            if (tonumber(self._conn_seq) or 0) ~= seq then return end
            if SHARED.services.backend.backendAddress(self) ~= addr then return end
            if not panel or panel.closed then return end
            local next_healthy = ok and true or false
            self._health_ok = next_healthy
            -- 走统一状态通道：若此刻有后台操作，同步图标优先显示「×中」，
            -- 否则回落到已连接/已断开。避免固定回写覆盖掉操作状态。
            guard(function() ActivityStatus.setBase(ActivityStatus.statusText(next_healthy), next_healthy) end)
            guard(function() ActivityStatus.refresh() end)
        end
        local LC = SHARED.services.lifecycle
        local probe_scope = Timer.book_scope()
        if LC and LC.bind then on_probe = LC.bind(LC.current("book") or LC.app(), on_probe) end
        BackendProbe.check(addr, 2.5, on_probe, probe_scope)
    end, Timer.book_scope())
    panel.setCacheHint = function(_, text)
        local header = panel.opts and panel.opts.header
        if header then
            header.location_label = tostring(text or "")
            -- 关键：面板收起时只更新文本，绝不能调 updateFromOptions——
            -- 它内部会把 self.closed 置回 false，把已收起的工具栏“复活”，
            -- 结果是后台缓存期间面板反复拦截点击（表现为点了没反应）。
            if panel.closed then return end
            -- 节流：缓存进度每完成一章就回调一次，逐章都整块重排 + 区域重绘
            -- 会让工具栏在后台缓存期间反复闪。1s 内只刷一次足够。
            local now = os.time()
            if panel._hint_last_t == now then return end
            panel._hint_last_t = now
            guard(function()
                if panel.updateFromOptions then panel:updateFromOptions(panel.opts) end
            end)
        end
    end
    SHARED.runtime:set("panel", panel)
    -- 空闲时几乎不走，0.6s 会变成几十秒：面板开着时点中部长期收不起来。
    SHARED.tasks:set("toolbar", "_panel_just_opened", true); Timer.next_tick(function() SHARED.tasks:set("toolbar", "_panel_just_opened", nil)end, Timer.book_scope())
end
-- 删除状态变化（删除中/删除成功/删除失败恢复）后刷新当前书籍工具栏的删除按钮可用态。
-- 工具栏通常已随删除动作收起；再次呼出时会用最新删除标记重新构建 options（enabled=false 置灰不可点）。
ui_api.refreshRemoveAction = function(self, book)
    local panel = SHARED.runtime:get("panel")
    if not panel or panel.closed then return false end
    local cur = SHARED.session:get("book")
    if not cur then return false end
    local function book_key(b)
        return tostring(type(b) == "table" and (b.bookUrl or b.name) or b or "")
    end
    if book_key(cur) ~= book_key(book) then return false end
    -- 面板仍存活时关闭并重开，确保动作 enabled 状态按最新删除标记重建。
    guard(function()
        if ReaderToolbar.close then ReaderToolbar.close() end
        SHARED.runtime:set("panel", nil)
    end)
    guard(function() ui_api.showMiuiToolbar(self) end)
    return true
end
local _qp_missing_warned = false
ui_api.showQuickPanel = function(self)
    logger.info("[XRead][ReaderToolbar] center tap", "guard=" .. tostring(SHARED.tasks:get("_quick_panel_guard") == true), "panel=" .. tostring(SHARED.runtime:get("panel") ~= nil), "open=" .. tostring(ReaderToolbar.isOpen and ReaderToolbar.isOpen() or false))
    -- 下一 tick 就解除。原来用 os.clock() 量 0.12s/0.6s——那是 CPU 时间，
    -- 界面空闲时窗口被拉长到几十秒，用户连点「中部」呼不出面板、面板也收不起。
    if SHARED.tasks:get("_quick_panel_guard") then return end
    SHARED.tasks:set("toolbar", "_quick_panel_guard", true)
    Timer.next_tick(function() SHARED.tasks:set("toolbar", "_quick_panel_guard", nil)end, Timer.book_scope())
    Perf.begin("quick_panel")
    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
    if not book or not chapters or #chapters == 0 then
        SHARED.services.feedback.showInfo(self, _("这本书不是从阅读X打开的"))
        return
    end
    -- onCloseWidget 的旧面板（closed=false），旧逻辑会一直 return，表现为
    -- 「点中部没反应/卡住」。这里以 ReaderToolbar 的真实存活状态为准清理。
    if SHARED.runtime:get("panel") then
        local live = ReaderToolbar.isOpen and ReaderToolbar.isOpen()
        if SHARED.runtime:get("panel").closed or not live then
            SHARED.runtime:set("panel", nil)
        else
            -- 不再用 os.clock 的 0.6s 窗口（空闲时等价于永久忽略）。
            if SHARED.tasks:get("_panel_just_opened") then return end
            guard(function()
                if ReaderToolbar.close then ReaderToolbar.close() end
            end)
            SHARED.runtime:set("panel", nil)
            return
        end
    end
    if os.getenv("XREAD_PANEL_LEGACY") ~= "1" then
        return ui_api.showMiuiToolbar(self)
    end
    return _showLegacyQuickPanel(self, book, chapters)
end
function _showLegacyQuickPanel(self, book, chapters)
    local index = math.max(1, math.min(SHARED.session:get("index") or 1, #chapters))
    local font_size = 23
    guard(function()
        local f = Context.current(self) and Context.current(self).font
        if f and f.configurable and f.configurable.font_size then
            font_size = tonumber(f.configurable.font_size) or font_size
        end
    end)
    local panel
    panel = QuickPanel:new{
        book = book,
        chapters = chapters,
        index = index,
        font_size = font_size,
        cache_hint = SHARED.services.bg_cache.cacheHintText(self, book, chapters, index),
        on_catalog = function() SHARED.services.catalog.showReaderCatalog(self) end,
        on_cache = function()
            local max_chapters = tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3
            if max_chapters < 1 then max_chapters = 1 end
            if max_chapters > 200 then max_chapters = 200 end
            local ok, msg = SHARED.services.bg_cache.startCacheMore(self, max_chapters)
            if not ok then panel:setCacheHint(msg) end
        end,
        on_stats = function() SHARED.services.reading_ops.showReadingStats(self) end,
        -- 正文菜单里的夜晚按钮只作用于当前书籍，不影响菜单/弹出页
        on_night = function() Night.toggleBookNightMode(self) end,
        on_prev_chapter = function() SHARED.services.reading_ops.jumpChapter(self, -1) end,
        on_next_chapter = function() SHARED.services.reading_ops.jumpChapter(self, 1) end,
        on_seek_chapter = function(ratio)
            local target = math.max(1, math.min(#chapters,
                math.floor(ratio * #chapters + 0.5)))
            if target ~= index then SHARED.services.reading_ops.jumpToChapter(self, target) end
        end,
        on_reload = function() SHARED.services.reading_ops.reloadCurrent(self) end,
        on_sync = function() SHARED.services.reading_ops.syncProgress(self) end,
        on_settings = function() SHARED.services.menu_entries.showSettings(self) end,
        on_shelf = function() SHARED.services.reader_close.closeBookToShelf(self) end,
        on_font = function(delta) SHARED.services.reading_ops.changeFontSize(self, delta) end,
        on_close = function()
            if SHARED.runtime:get("panel") == panel then SHARED.runtime:set("panel", nil)end
        end,
    }
    SHARED.runtime:set("panel", panel)
    -- 走 Overlay 默认 ui 波形上屏，关闭也走 ui 局部刷新。
    Overlay.show(panel, {
        channel = "quick_panel",
        commit = false,
        show_mode = "ui",
    })
end
-- ---------- 阅读点击分区：上下各 3/8 翻页、中间 1/4 调出配置菜单 ----------
-- 翻页分区方案：act -1=上一页 0=呼出工具栏 1=下一页
-- mode key 存设置 page_mode，翻页管理页展示同款描述
-- 四种方案都固定拆成 4 个分区、铺满整屏、id 不变（切方案只是重新注册覆盖旧矩形）
local PAGE_MODES = {
    default = { label = _("上下分区 · 点中间呼出工具栏"),
        desc = _("上点上一页 · 下点下一页"),
        zones = {
            { x = 0, y = 0, w = 1/2, h = 3/8, act = -1 },
            { x = 1/2, y = 0, w = 1/2, h = 3/8, act = -1 },
            { x = 0, y = 3/8, w = 1, h = 1/4, act = 0 },
            { x = 0, y = 5/8, w = 1, h = 3/8, act = 1 },
        } },
    left_right = { label = _("左右分区 · 点中间呼出工具栏"),
        desc = _("左点上一页 · 右点下一页"),
        zones = {
            { x = 0, y = 0, w = 3/8, h = 1, act = -1 },
            { x = 3/8, y = 0, w = 1/4, h = 1, act = 0 },
            { x = 5/8, y = 0, w = 3/16, h = 1, act = 1 },
            { x = 13/16, y = 0, w = 3/16, h = 1, act = 1 },
        } },
    top_left = { label = _("左上分区 · 点中间呼出工具栏"),
        desc = _("左上点上一页 · 其余点下一页"),
        zones = {
            { x = 0, y = 0, w = 1/2, h = 3/8, act = -1 },
            { x = 1/2, y = 0, w = 1/2, h = 3/8, act = 1 },
            { x = 0, y = 3/8, w = 1, h = 1/4, act = 0 },
            { x = 0, y = 5/8, w = 1, h = 3/8, act = 1 },
        } },
    top_right = { label = _("右上分区 · 点中间呼出工具栏"),
        desc = _("右上点上一页 · 其余点下一页"),
        zones = {
            { x = 0, y = 0, w = 1/2, h = 3/8, act = 1 },
            { x = 1/2, y = 0, w = 1/2, h = 3/8, act = -1 },
            { x = 0, y = 3/8, w = 1, h = 1/4, act = 0 },
            { x = 0, y = 5/8, w = 1, h = 3/8, act = 1 },
        } },
}
-- 实际拿到 nil，点首页设置直接 pairs(nil) 崩溃。导出唯一表，禁止再复制。
M.PAGE_MODES = PAGE_MODES
function api.currentPageMode(self)
    local mode = tostring(SHARED.services.settings_log.getSetting(self, "page_mode", "default") or "default")
    return PAGE_MODES[mode] and mode or "default"
end
function api.setupCenterTap(self)
    if not Device:isTouchDevice() then return end
    local ui = Context.current(self)
    if not ui or not ui.document or not ui.registerTouchZones then return end
    -- 接管这些默认分区：翻页、顶部菜单、底部配置菜单、状态栏点击（防止切走 footer 模式）
    local overrides = {}
    for _i, id in ipairs({
        "tap_forward", "tap_backward",
        "readermenu_tap", "readermenu_ext_tap",
        "readerconfigmenu_tap", "readerconfigmenu_ext_tap",
        "readerfooter_tap", "xread_center_tap",
    }) do
        if ui:checkRegisterTouchZone(id) then overrides[#overrides + 1] = id end
    end
    -- 按翻页管理选中的方案注册分区（id 不变，重新注册即覆盖旧方案）
    local mode = PAGE_MODES[api.currentPageMode(self)] or PAGE_MODES.default
    local zone_ids = { "xread_tap_top_left", "xread_tap_top_right",
        "xread_tap_middle", "xread_tap_bottom" }
    for i, z in ipairs(mode.zones) do
        local act = z.act
        ui:registerTouchZones({
            {
                id = zone_ids[i],
                ges = "tap",
                screen_zone = { ratio_x = z.x, ratio_y = z.y, ratio_w = z.w, ratio_h = z.h },
                overrides = overrides,
                handler = function(ges) return onReaderTapZone(self, ges, act) end,
            },
        })
    end
    -- 现象：本地书里在屏幕上多点几下，页尾页码会消失（正常翻页不会）。
    -- 成因是 KOReader 自带的「点页尾切换底栏模式」分区 readerfooter_tap：
    -- 点几次就切到 off 模式（view.footer_visible=false），插件定制的
    -- 「章节名 + 页码」也就跟着没了。这里盖住最底部 7% 的窄条，吞掉这类点击，
    -- 并顺手把底栏按设置纠正回来。
    ui:registerTouchZones({
        {
            id = "xread_footer_guard",
            ges = "tap",
            screen_zone = { ratio_x = 0, ratio_y = 0.93, ratio_w = 1, ratio_h = 0.07 },
            overrides = overrides,
            handler = function(ges) return onReaderFooterGuard(self, ges) end,
        },
    })
    --   · 右滑（east）= 打开目录弹出页
    --   · 左滑（west）= 关闭当前这本书
    -- 压在原生翻页滑动分区 paging_swipe 之上；不是这两类书返回 false，
    -- 照旧交给原生滑动翻页，不影响从文件管理器直接打开的普通书。
    --   edge   —— 默认。只认「从屏幕左/右边缘起手」的横滑，屏幕中间恢复原生翻页滑动；
    --             左边缘右滑 = 目录，右边缘左滑 = 关书。
    --   double —— 同样只认边缘，且必须 1.5s 内同向连划两次才执行（第一次只提示）。
    --   off    —— 不接管横滑，全部交回原生。
    -- 以前是全屏单次即可触发：正常翻页时手滑一下就可能关书/弹目录，误触风险高。
    -- 不再要求「同向 1.5s 内连划两次」。连划确认会让每次滑动先弹一句
    -- 「再划一次以确认」，用户反馈这会打断动作。
    local swipe_mode = "edge"
    self._swipe_mode = swipe_mode
    -- 三种模式用的 zone id 不同，registerTouchZones 只按「同 id」覆盖，
    -- 不清掉旧的会两套同时生效（edge→double 后边缘条还在，double→edge 后全屏仍在）。
    -- 所以每次重装先摘掉三套可能的残留（不存在的 id 自动跳过）。
    if ui.unRegisterTouchZones then
        ui:unRegisterTouchZones({
            { id = "xread_swipe_left_edge" },
            { id = "xread_swipe_right_edge" },
            { id = "xread_reader_swipe" },
        })
    end
    -- edge 和 double 都只认左右边缘两条竖条（double 只是多一道连划确认），
    if swipe_mode ~= "off" then
        ui:registerTouchZones({
            {
                id = "xread_swipe_left_edge",
                ges = "swipe",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 0.14, ratio_h = 1 },
                overrides = { "paging_swipe" },
                handler = function(ges) return self:onReaderSwipe(ges, "left") end,
            },
            {
                id = "xread_swipe_right_edge",
                ges = "swipe",
                screen_zone = { ratio_x = 0.86, ratio_y = 0, ratio_w = 0.14, ratio_h = 1 },
                overrides = { "paging_swipe" },
                handler = function(ges) return self:onReaderSwipe(ges, "right") end,
            },
        })
    end
    Plog.dlog("swipe_init", "mode=%s", swipe_mode)
end
function onReaderTapZone(self, ges, act)
    local doc = Context.current(self) and Context.current(self).document
    if not doc or not doc.file then return false end
    if not SHARED.session:get("book") or not doc.file:find(BOOK_DIR, 1, true) then return false end
    if SHARED.session:get("txt_path") ~= doc.file then
SHARED.session:set("txt_path", doc.file); SHARED.session:set("txt_size", fileSize(doc.file))
    end
    if act == 0 then
        if type(SHARED.services.toolbar_ui) ~= "table" or type(SHARED.services.toolbar_ui.showQuickPanel) ~= "function" then
            if not _qp_missing_warned then
                _qp_missing_warned = true
                Err.safe("ui", "toolbar.quick_panel_missing", { once = true }, function()
                    error("showQuickPanel 未装配（已抑制后续重复）")
                end)
            end
            return true
        end
        ui_api.showQuickPanel(self)
        return true
    end
    local pager = Context.current(self).paging or Context.current(self).rolling
    if pager and pager.onGotoViewRel then
        pager:onGotoViewRel(act)
    end
    return true
end
function onReaderFooterGuard(self, ges)
    if not (Context.current(self) and Context.current(self).document) then return false end
    if SHARED.services.settings_log.getSetting(self, "reader_footer", "1") == "0" then return false end
    guard(function() SHARED.services.reader_footer.ensureReaderFooterVisible(self) end)
    return true
end
local function openReaderToc(self)
    local doc = Context.current(self) and Context.current(self).document
    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
    if book and chapters and doc and doc.file == SHARED.session:get("txt_path") then
        SHARED.services.catalog.showReaderCatalog(self)
        return true
    end
    local toc = Context.current(self) and Context.current(self).toc
    if toc and toc.onShowToc then
        local ok = guard(function() toc:onShowToc() end)
        return ok
    end
    return false
end
function XRead:onReaderSwipe(ges, edge)
    local dir = ges and ges.direction
    guard(function() Plog.dlog("swipe_enter", "dir=%s edge=%s", tostring(dir), tostring(edge)) end)
    if dir ~= "east" and dir ~= "west" then return false end
    local doc = Context.current(self) and Context.current(self).document
    if not doc or not doc.file then return false end
    local file = doc.file
    local is_local = (SHARED.session:get("local_reading") == file)
    local is_shelf = (SHARED.session:get("txt_path") == file) or (SHARED.session:get("book") ~= nil and file:find(BOOK_DIR, 1, true) ~= nil)
    if not (is_local or is_shelf) then return false end
    local from = is_local and "local" or "shelf"
    local mode = "edge"
    if mode == "off" then return false end
    local last = self._swipe_confirm
    if last and last.file ~= file then last = nil end
    local verdict = SwipeGate.gate(mode, dir, last, wallClock())
    if verdict == "ignore" then return false end
    if verdict == "confirm" then
        self._swipe_confirm = { dir = dir, at = wallClock(), file = file }
        Plog.dlog("swipe_confirm", "dir=%s edge=%s ok=0", dir, tostring(edge))
        guard(function() MessageBox.toast(_("再划一次以确认"), 1.5) end)
        return true
    end
    if mode == "double" then
        self._swipe_confirm = nil
        Plog.dlog("swipe_confirm", "dir=%s edge=%s ok=1", dir, tostring(edge))
    end
    if dir == "east" then
        guard(function()
            Plog.dlog("swipe_toc", "dir=east from=%s edge=%s file=%s",
                from, tostring(edge), file:match("[^/\\]+$") or file)
        end)
        return openReaderToc(self)
    end
    guard(function()
        Plog.dlog("swipe_close", "dir=west from=%s edge=%s file=%s",
            from, tostring(edge), file:match("[^/\\]+$") or file)
    end)
    if is_local then
        SHARED.session:set("local_reading", nil)
        SHARED.services.reader_close.closeBookToHome(self)
    else
        SHARED.services.reader_close.closeBookToShelf(self)
    end
    return true
end
end
return M
