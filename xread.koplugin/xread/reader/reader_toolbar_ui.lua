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
-- 0.8.55：原 core/swipe_gate.lua 仅此处单消费者，内联以收口静态依赖边。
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
-- 0.6.270（诊断包 EX0017/EX0019）：下面 guard 里的 pageChapterIndex 在本文件里
-- 从未定义，guard(nil, ...) 每次都抛 "not a function"，工具栏拿不到当前话。
local LocalUtil = require("xread.core.local_util")
local MU = require("xread.uikit.util")
-- 0.7.66：顶栏昵称截断 / Wi-Fi 信息弹窗，与首页共用同一份实现
local WifiInfo = require("xread.panels.wifi_info")
local Err = require("xread.core.err")
local Timer = require("xread.core.timer")
local guard = Err.scope("toolbar", "toolbar.guard").safe
local wallClock = Timer.now
local function posLabel(chapters, index, total, is_comic)
    local no, tot = ChapterNo.pos(chapters, index, total)
    return T(is_comic and _("第 %1 / %2 话") or _("第 %1 / %2 章"), tostring(no), tostring(tot))
end
local M, api, ui_api = {}, {}, {}
function M.setup(env)
    local XRead = env.XRead; local _showLegacyQuickPanel
    local onReaderTapZone, onReaderFooterGuard
    local SHARED = env.SHARED
    SHARED.services.page_mode = api
    SHARED.services.toolbar_ui = ui_api
    local BOOK_DIR = Paths.bookDir()  -- 0.6.253：路径走单例，不再吃 env 透传
    local fileSize = env.fileSize
    local BackendProbe = env.BackendProbe
-- ---------- 第三步：自绘阅读工具栏（视觉层，数据仍走 xread） ----------
-- 用 xread 自有状态构造阅读工具栏的 opts；读什么/跳到哪全部走 xread。
local function buildMiuiToolbarOptions(self, book, chapters, index, font_size)
    local total = #chapters
    local percent = total > 0 and math.floor(index / total * 100 + 0.5) or 0
    local name = book.name or _("未知书籍")
    local function chapterLabel()
        -- 工具栏左下格显示「当前章节名」（单行截断），章号由中间位置格承担；
        -- 书名改到第二行标题位显示
        local ch = chapters[index]
        local t = ch and (ch.title or ch.name)
        if t and tostring(t) ~= "" then
            local ok, label = guard(function() return ChapterNo.label(t) end)
            if ok and label and label ~= "" then return tostring(label) end
            return tostring(t)
        end
        return T(_("第 %1 章"), tostring(index))
    end
    local function fontLabel()
        local f = Context.current(self) and Context.current(self).font
        local v = f and f.configurable and tonumber(f.configurable.font_size)
        return tostring(v or font_size)
    end
    -- 行距：crengine 的 setInterlineSpacePercent，100% 就是原生行距。
    -- 原来这里的 ± 没有回调，只有文字「原生」两个字，点了没有任何反应。
    local function currentLineSpacing()
        local v
        guard(function()
            local f = Context.current(self) and Context.current(self).font
            v = f and f.configurable and tonumber(f.configurable.line_spacing)
        end)
        return v or 100
    end
    local function spacingLabel()
        local v = currentLineSpacing()
        -- 100% 就是原生行距，但统一显示成百分比，避免出现「原生」这种
        -- 和其它档位不同类的文案（用户反馈菜单里应显示为 100%）。
        return tostring(v) .. "%"
    end
    -- 0.7.65：电池实际电量 + 当前 Wi-Fi 名称，与首页顶栏共用 ActivityStatus 读数。
    local dev_status = ActivityStatus.device_status()
    local battery_label = dev_status.battery_text or "--%"
    local light = ActivityStatus.frontlight_state()
    local is_local_book = LocalUtil.isLocalBook(book, SHARED and SHARED.local_reading)
    -- 最后一行：夜晚 / 前光 / 刷新 / 书源（本地书置灰）/ 设置。
    -- 前光/书源：不可用时禁用置灰；五按钮与上一行 5 列逐列对齐。
    local device_actions = {
        -- 夜晚只管当前书（月亮=日间，太阳=夜晚），不反色整屏；刷新=重载当前章+全屏重绘。
        { icon = Night.bookNightOn(self) and "sun" or "night",
          label = _("夜晚"), active = Night.bookNightOn(self), callback = function() Night.toggleBookNightMode(self) end },
        { icon = "frontlight-off", icon_on = "frontlight-on", icon_off = "frontlight-off",
          label = _("前光"), active = light ~= nil and light.on == true, enabled = light ~= nil,
          callback = function()
              local on = ActivityStatus.frontlight_toggle()
              if Autotest.enabled() then Autotest.logf("toolbar_frontlight on=%s", tostring(on)) end
          end },
        { icon = "refresh", label = _("刷新"),
          callback = function() SHARED.services.reading_ops.refreshCurrentChapter(self) end },
    }
    device_actions[#device_actions + 1] = {
        icon = "sync", label = _("书源"), enabled = not is_local_book,
        callback = function()
            if not is_local_book then SHARED.services.reading_ops.switchBookSource(self) end
        end,
    }
    device_actions[#device_actions + 1] = {
        icon = "settings", label = _("设置"), direct = true, callback = function() SHARED.services.book_settings.showPanel(self) end,
    }
    -- 昵称单独占格（与首页同规则最多三字）；第二行显示书名，左下格显示章节名。
    local nickname = tostring(SHARED.services.settings_log.getSetting(self, "nickname", "") or "")
    if nickname == "" then nickname = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "") end
    if nickname == "" then nickname = _("书友") end
    nickname = MU.nickname_header_text(nickname)
    if nickname == "" then nickname = _("书友") end
    -- 文案统一走 ActivityStatus；未探测时沿用「已连接」。
    local health_text = ActivityStatus.statusText(self._health_ok)
    if Autotest.enabled() then
        Autotest.logf("title_probe toolbar=%s", tostring(chapterLabel()))
    end
    -- 工具栏「首页」直返：direct=true 跳过关闭过渡两拍延迟。
    local function go_home()
        SHARED.services.reader_close.closeBookToHome(self, true)
    end
    local opts = {
        header = {
            home_label = _("首页"),
            nickname_label = nickname,
            title = name,
            time_label = os.date("%H:%M"),
            battery_label = battery_label,
            chapter_label = chapterLabel(),
            location_label = posLabel(chapters, index, total, SHARED.is_comic),
            progress_label = tostring(percent) .. "%",
            wifi_callback = function() WifiInfo.show() end,
            sync_label = health_text,
            sync_callback = function() SHARED.services.reading_ops.syncProgress(self) end,
            home_callback = go_home,
            more_callback = function() SHARED.services.menu_entries.showMorePanel(self) end,
            book_callback = nil,
            chapter_callback = nil,
            progress_callback = nil,
        },
        actions = {
            { icon = "toc", label = _("目录"), direct = true, callback = function() SHARED.services.catalog.showReaderCatalog(self) end },
            -- 「缓存」= 服务器缓存整本书（长按换书）；本地预取由开书后台任务负责。
            { icon = "cache", label = _("缓存"), value = SHARED.services.bg_cache.cacheHintText(self, book, chapters, index),
                callback = function()
                    -- 缓存深度由「设置 → 缓存管理」决定；未选时引导去设置。
                    local count = SHARED.services.cache_admin.cacheDepthCount(self)
                    if count == nil then
                        MessageBox.show{
                            msg = _("请设置服务器预缓存章节数"),
                            note = _("到首页「设置」里选择缓存深度后再试。"),
                            sticky = true,
                            dismissable = false,
                            buttons = { { text = _("知道了") } },
                        }
                        return
                    end
                    local msg, note
                    if count == 0 then
                        msg = T(_("让服务器缓存「%1」的全部章节？"), book.name or "")
                    else
                        msg = T(_("让服务器缓存「%1」的 %2 章？"),
                            book.name or "", tostring(count))
                    end
                    note = _("缓存后阅读秒开，失败会提示。")
                    if Autotest.enabled() then
                        Autotest.log("cache_confirm ok=缓存")
                    end
                    MessageBox.confirm{
                        title = _("缓存书籍"),
                        msg = msg,
                        note = note,
                        ok_text = _("缓存"),
                        callback = function(ok)
                            if ok then SHARED.services.cache_ops.doCacheBook(self, book, count) end
                        end,
                    }
                end,
                hold_callback = function() SHARED.services.cache_ops.chooseBookToCache(self) end },
            { icon = "download", label = _("下载"), callback = function() SHARED.services.cache_ops.downloadBookToDevice(self, book) end },
            { icon = "trash", label = _("删除"), callback = function() SHARED.services.cache_ops.removeBookFlow(self, book) end },
            { icon = "library", label = _("书架"), callback = function() SHARED.services.reader_close.closeBookToShelf(self) end },
        },
        typeset = {
            font = {
                label = _("字号"), value = fontLabel(), direct = true,
                callback = function() SHARED.services.book_settings.showPanel(self) end,
                on_decrease = function() SHARED.services.reading_ops.changeFontSize(self, -1); return fontLabel() end,
                on_increase = function() SHARED.services.reading_ops.changeFontSize(self, 1); return fontLabel() end,
            },
            spacing = {
                label = _("行距"), value = spacingLabel(), direct = true,
                callback = function() SHARED.services.book_settings.showPanel(self) end,
                on_decrease = function() SHARED.services.reading_ops.changeLineSpacing(self, -10); return spacingLabel() end,
                on_increase = function() SHARED.services.reading_ops.changeLineSpacing(self, 10); return spacingLabel() end,
            },
        },
        device_actions = device_actions,
    }
    return opts
end
--- 0.6.273（#2）：漫画加载牌上点中间 = 用户要菜单。
-- 冷开漫画时牌比阅读器先上屏，那几秒 ReaderUI 还没建好，工具栏（挂在 ReaderUI 上）
-- 根本无处可弹；旧写法还要求 SHARED.book + 非空目录，那会儿两者都还没有，
-- 于是点了完全没反应。现在分两段：就绪了就立刻弹；没就绪先记下来，
-- 把牌上提示行改成「菜单会在打开后自动显示」，onReaderReady 到位后补弹一次。
ui_api._plateTapOpenMenu = function(self)
    local ui = Context.current(self)
    if ui and ui.document and SHARED.book then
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
--- 0.6.273（#2）：onReaderReady 里调用 —— 用户在加载牌上点过中间，补弹工具栏。
ui_api._flushPlateTapPending = function(self)
    if not self._plate_tap_pending then return end
    self._plate_tap_pending = nil
    if Autotest.enabled() then Autotest.log("plate_tap pending_menu=flush") end
    UIManager:nextTick(function()
        guard(function() ui_api.showMiuiToolbar(self) end)
    end)
end
ui_api.showMiuiToolbar = function(self)
    local book, chapters = SHARED.book, SHARED.chapters
    if not book or not chapters or #chapters == 0 then
        SHARED.services.feedback.showInfo(self, _("这本书不是从阅读X打开的"))
        return
    end
    -- 面板已关闭（点了按钮/点外部收起）时清掉残留引用，否则会一直挡住重新呼出
    if SHARED.panel then
        if SHARED.panel.closed then SHARED.panel = nil else return end
    end
    -- 原调用 _refreshReaderChromeFromPage 会重建 header，还可能触发下一批预取（fork），
    -- 真机表现为点中部后要等一会儿才弹面板。这里只同步重算 index。
    guard(function()
        local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
        local p = tonumber(footer and footer.pageno)
        if not p or not SHARED.chapters then return end
        local ok_idx, idx = guard(LocalUtil.pageChapterIndex, Context.current(self), p, SHARED.chapters,
            SHARED.doc_first, SHARED.doc_last)
        if ok_idx and idx and idx >= 1 then SHARED.index = idx end
    end)
    local index = math.max(1, math.min(SHARED.index or 1, #chapters))
    local font_size = 23
    guard(function()
        local f = Context.current(self) and Context.current(self).font
        if f and f.configurable and f.configurable.font_size then
            font_size = tonumber(f.configurable.font_size) or font_size
        end
    end)
    local opts = buildMiuiToolbarOptions(self, book, chapters, index, font_size)
    local panel, err = ReaderToolbar.show(opts, "xread-" .. tostring(SHARED.open_path or "reader"))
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
        BackendProbe.check(addr, 2.5, function(ok)
            if (tonumber(self._conn_seq) or 0) ~= seq then return end
            if SHARED.services.backend.backendAddress(self) ~= addr then return end
            if not panel or panel.closed then return end
            local next_healthy = ok and true or false
            self._health_ok = next_healthy
            -- 走统一状态通道：若此刻有后台操作，同步图标优先显示「×中」，
            -- 否则回落到已连接/已断开。避免固定回写覆盖掉操作状态。
            guard(function() ActivityStatus.setBase(ActivityStatus.statusText(next_healthy), next_healthy) end)
            guard(function() ActivityStatus.refresh() end)
        end)
    end)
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
    SHARED.panel = panel
    -- 空闲时几乎不走，0.6s 会变成几十秒：面板开着时点中部长期收不起来。
    SHARED._panel_just_opened = true
    UIManager:nextTick(function() SHARED._panel_just_opened = nil end)
    -- 首帧用 fast（A2）抢时间，0.45s 后再用 ui 局部刷新把文字精修一遍
    Timer.fire("toolbar_ui", 0.45, function()
        if not (panel and panel.panel_dimen) or panel.closed then return end
        guard(function()
            UIManager:setDirty(panel, function() return "ui", panel.panel_dimen end)
        end)
    end)
end
-- 0.6.267：quick panel 缺装配只告警一次，避免每次点中部都刷一条
local _qp_missing_warned = false
ui_api.showQuickPanel = function(self)
    logger.info("[XRead][ReaderToolbar] center tap", "guard=" .. tostring(SHARED._quick_panel_guard == true), "panel=" .. tostring(SHARED.panel ~= nil), "open=" .. tostring(ReaderToolbar.isOpen and ReaderToolbar.isOpen() or false))
    -- 下一 tick 就解除。原来用 os.clock() 量 0.12s/0.6s——那是 CPU 时间，
    -- 界面空闲时窗口被拉长到几十秒，用户连点「中部」呼不出面板、面板也收不起。
    if SHARED._quick_panel_guard then return end
    SHARED._quick_panel_guard = true
    UIManager:nextTick(function() SHARED._quick_panel_guard = nil end)
    Perf.begin("quick_panel")
    local book, chapters = SHARED.book, SHARED.chapters
    if not book or not chapters or #chapters == 0 then
        SHARED.services.feedback.showInfo(self, _("这本书不是从阅读X打开的"))
        return
    end
    -- onCloseWidget 的旧面板（closed=false），旧逻辑会一直 return，表现为
    -- 「点中部没反应/卡住」。这里以 ReaderToolbar 的真实存活状态为准清理。
    if SHARED.panel then
        local live = ReaderToolbar.isOpen and ReaderToolbar.isOpen()
        if SHARED.panel.closed or not live then
            SHARED.panel = nil
        else
            -- 不再用 os.clock 的 0.6s 窗口（空闲时等价于永久忽略）。
            if SHARED._panel_just_opened then return end
            guard(function()
                if ReaderToolbar.close then ReaderToolbar.close() end
            end)
            SHARED.panel = nil
            return
        end
    end
    if os.getenv("XREAD_PANEL_LEGACY") ~= "1" then
        return ui_api.showMiuiToolbar(self)
    end
    return _showLegacyQuickPanel(self, book, chapters)
end
function _showLegacyQuickPanel(self, book, chapters)
    local index = math.max(1, math.min(SHARED.index or 1, #chapters))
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
            if SHARED.panel == panel then SHARED.panel = nil end
        end,
    }
    SHARED.panel = panel
    -- 0.7.68：正文内快捷面板不再整屏 full（baseline + setDirty full 每次点按钮先黑闪）；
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
    -- off 则完全不注册，横滑全部交回原生翻页。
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
-- 只有“从阅读X打开的书”才接管点击分区，普通 TXT/EPUB 不受影响
-- act: -1 上一页 / 0 呼出工具栏 / 1 下一页
function onReaderTapZone(self, ges, act)
    local doc = Context.current(self) and Context.current(self).document
    if not doc or not doc.file then return false end
    -- 只认领阅读X打开的书（正文文件都在 BOOK_DIR 下）；非 xread 书不拦截
    if not SHARED.book or not doc.file:find(BOOK_DIR, 1, true) then return false end
    -- 自愈：跳章/重开等瞬间 txt_path 可能短暂错位，直接认领并修复，
    -- 绝不把点击泄漏给 KOReader 原生菜单/设置面板（表现为正文里弹出双栏/屏幕方向设置）
    if SHARED.txt_path ~= doc.file then
        SHARED.txt_path, SHARED.txt_size = doc.file, fileSize(doc.file)
    end
    if act == 0 then
        -- 0.6.267（问题归档 #12）：诊断包里 toolbar.guard 连续 74 次
        -- 「showQuickPanel not a function」（EX0003→EX0054 同一根因）。中部点按
        -- 落在只装配了一半的实例上（热重载/关书途中的残留手势）时会反复抛错。
        -- 这里先验方法存在，缺失只提示一次并放行，不再每次点按生成一个 E 号。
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
    -- 无论翻页是否成功都吞掉事件，防止落回原生 readerconfigmenu/readermenu 分区
    return true
end
-- 页尾条点击：吞掉原生「切底栏模式」的点击，再把底栏按设置纠正回来。
-- 底栏在「正文设置 → 页面管理 → 页尾页码」里被关掉时不动它，尊重用户设置。
function onReaderFooterGuard(self, ges)
    if not (Context.current(self) and Context.current(self).document) then return false end
    if SHARED.services.settings_log.getSetting(self, "reader_footer", "1") == "0" then return false end
    guard(function() SHARED.services.reader_footer.ensureReaderFooterVisible(self) end)
    return true
end
-- 打开阅读器内的目录弹窗（右滑触发）。
-- 阅读X 的书有自己的一套目录页（能显示缓存状态、在读高亮），优先用它；
-- 本地书架导入的 epub 没有 SHARED.book/chapters，退回 KOReader 原生目录弹窗。
local function openReaderToc(self)
    local doc = Context.current(self) and Context.current(self).document
    local book, chapters = SHARED.book, SHARED.chapters
    if book and chapters and doc and doc.file == SHARED.txt_path then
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
-- 阅读器大部分时间在等待/绘制，CPU 时间几乎不走，用过它会让 1.5s 窗口变成几十秒。
-- 统一引用，避免各模块各写一份、也避免「定义在使用点之后」的可见性问题。
--   · 右滑 → 目录弹窗
-- 其它书（从文件管理器直接打开的）返回 false，交给原生滑动翻页，不影响普通阅读。
function XRead:onReaderSwipe(ges, edge)
    local dir = ges and ges.direction
    guard(function() Plog.dlog("swipe_enter", "dir=%s edge=%s", tostring(dir), tostring(edge)) end)
    if dir ~= "east" and dir ~= "west" then return false end
    local doc = Context.current(self) and Context.current(self).document
    if not doc or not doc.file then return false end
    local file = doc.file
    local is_local = (SHARED.local_reading == file)
    local is_shelf = (SHARED.txt_path == file) or (SHARED.book ~= nil and file:find(BOOK_DIR, 1, true) ~= nil)
    if not (is_local or is_shelf) then return false end
    local from = is_local and "local" or "shelf"
    local mode = "edge"
    if mode == "off" then return false end
    -- 旧确认只对同一本书有效：换书/重开后不能沿用（否则新书第一划就直接执行）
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
        SHARED.local_reading = nil
        SHARED.services.reader_close.closeBookToHome(self)
    else
        SHARED.services.reader_close.closeBookToShelf(self)
    end
    return true
end
end
return M
