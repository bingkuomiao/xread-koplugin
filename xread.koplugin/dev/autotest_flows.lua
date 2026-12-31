-- autotest_flows.lua —— 从 main.lua:init 外移的「阅读器内自动演验收注入」块。
-- 原样搬移 365 行；仅 XREAD_AUTOTEST_* 环境变量存在时产生动作，生产环境零副作用。
-- 依赖通过 ctx 显式传入；返回 true 表示调用方应立即 return（与原块末尾 return 等价）。
local M = {}
local Plog = require("xread.core.plog")
local Night = require("xread.reader.reader_night")

local Trace = require("xread.core.trace")
function M.run(ctx)
    local Autotest = ctx.Autotest
    local Err = require("xread.core.err")
    local BookExport = ctx.BookExport
    local ConfirmBox = ctx.ConfirmBox
    local Event = ctx.Event
    local MessageBox = ctx.MessageBox
    local ProgressToast = ctx.ProgressToast
    local SHARED = ctx.SHARED
    local T = ctx.T
    local UIManager = ctx.UIManager
    local _ = ctx._
    local hotReload = ctx.hotReload
    local lfs = ctx.lfs
    local logger = ctx.logger
    local util = ctx.util
    local self = ctx.self

        local flow = os.getenv("XREAD_AUTOTEST_FLOW")
        -- 跳章会重建 ReaderUI（插件 init 会再跑一遍）：验收 flow 只允许执行一次，
        -- 否则 catalog_jump 会无限跳章。生产环境没有该环境变量，不受影响。
        if flow and flow ~= "" and os.getenv("XREAD_AUTOTEST_ONCE") == "1" then
            local flow_flag = "/tmp/xread_flow_once"
            if lfs.attributes(flow_flag, "mode") == "file" then
                flow = nil
            else
                local fh = io.open(flow_flag, "w")
                if fh then fh:write("1"); fh:close() end
            end
        end
        -- 验收标记：仅供 tests/ 下的自动测试判定动作是否真的执行完
        local autotest_mark = function(tag)
            Autotest.log("" .. tag)
        end
        if flow == "exit_release" then
            -- 0.7.64：阅读器内菜单「退出」。首页停靠在 ReaderUI 下方（_miu_input_suspended），
            -- 退出时插件自有窗口同样要释放，否则 ReaderUI 关掉后首页兜住窗口栈、进程不退。
            UIManager:scheduleIn(6, function()
                Autotest.log("flow=exit_release_reader broadcast")
                UIManager:broadcastEvent(Event:new("Exit"))
            end)
        elseif flow == "panel" then
            UIManager:scheduleIn(4, function()
                SHARED.services.toolbar_ui.showQuickPanel(self)
                autotest_mark("flow=panel done")
            end)
        elseif flow == "panel_frontlight" then
            UIManager:scheduleIn(4, function()
                local Device = require("device")
                local fake = { intensity = 8, on = true }
                local powerd = {
                    fl_min = 0, fl_max = 24,
                    frontlightIntensity = function() return fake.on and fake.intensity or 0 end,
                    isFrontlightOn = function() return fake.on end,
                    setIntensity = function(_, v) fake.intensity = v; fake.on = v > 0 end,
                    turnOffFrontlight = function() fake.on = false; return true end,
                    turnOnFrontlight = function() fake.on = true; return true end,
                    updateResumeFrontlightState = function() end,
                }
                Device.hasFrontlight = function() return true end
                Device.getPowerDevice = function() return powerd end
                SHARED.services.toolbar_ui.showQuickPanel(self)
                autotest_mark("flow=panel_frontlight done")
            end)
        elseif flow == "catalog" then
            UIManager:scheduleIn(4, function()
                SHARED.services.catalog.showReaderCatalog(self)
                autotest_mark("flow=catalog done")
            end)
        elseif flow == "catalog_last" then
            -- 0.6.271（#4）：末页目录项必须从顶部起排（页面号给个超大值，CatalogView 会夹到最后一页）
            UIManager:scheduleIn(4, function()
                SHARED.services.catalog.showReaderCatalog(self, 9999)
                autotest_mark("flow=catalog_last done")
            end)
        elseif flow == "comic_plate_tap" then
            -- 0.6.271（#2）：漫画加载牌上点屏幕中间要能呼出工具栏
            UIManager:scheduleIn(4, function()
                local CP = require("xread.reader.comic_plate")
                CP.show{
                    key = "autotest_plate",
                    title = _("正在加载 第4话 神秘的黑玉4"),
                    sub = _("凤逆天下"),
                    on_tap = function()
                        autotest_mark("comic_plate tap hit")
                        CP.close("autotest")
                    end,
                }
                autotest_mark("flow=comic_plate_tap shown")
            end)
        elseif flow == "shelf_footer_cycle" then
            -- 0.6.272（#1）：单页书架的底部 ‹ › 要能回「我的首页」（on_swipe_back 被打到两次）
            UIManager:scheduleIn(4, function()
                local MiuiShelf = require("xread.uikit.full_shelf_view")
                local backs = 0
                local v = MiuiShelf.show{
                    books = { { title = "自动测试书", author = "测试" } },
                    title = _("本地书架"),
                    page = 1,
                    show_actions = true,
                    plain_covers = true,
                    hide_left_action = true,
                    right_action_label = _("返回"),
                    on_right_action = function() end,
                    on_select = function() end,
                    on_back = function() end,
                    on_swipe_back = function() backs = backs + 1 end,
                }
                local ok_prev = (v and v:_prev()) and true or false
                local ok_next = (v and v:_next()) and true or false
                local left_btn = v and v._footer and v._footer[1]
                local footer_prev = left_btn and type(left_btn.callback) == "function" and true or false
                autotest_mark(string.format(
                    "shelf_footer prev=%s next=%s backs=%d pages=%s footer_prev=%s",
                    tostring(ok_prev), tostring(ok_next), backs,
                    tostring(v and v.pages), tostring(footer_prev)))
                autotest_mark("flow=shelf_footer_cycle done")
            end)
        elseif flow == "intro_clean_unit" then
            -- 0.6.272（#3）：简介清洗/章节挑选的单元验收
            UIManager:scheduleIn(4, function()
                local BI = require("xread.book.book_intro")
                local a = BI.clean("<p>这是一段<br/>简介&nbsp;文本</p>")
                local b = BI.clean("")
                local chap = BI.pickChapter({
                    { title = "作者简介" }, { title = "内容简介" }, { title = "楔子" },
                })
                local chap2 = BI.pickChapter({ { title = "作者简介" }, { title = "楔子" } })
                autotest_mark(string.format(
                    "intro_clean text=%s empty=%s chap=%s none=%s",
                    tostring(a), tostring(b == ""),
                    tostring(chap and chap.title), tostring(chap2 == nil)))
                autotest_mark("flow=intro_clean_unit done")
            end)
        elseif flow == "settings" then
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showSettings(self)
                autotest_mark("flow=settings done")
            end)
        elseif flow == "cache_none" then
            -- 缓存章节数全部取消（none）时，点「缓存」应先提示去首页设置
            UIManager:scheduleIn(4, function()
                local old = SHARED.services.settings_log.getSetting(self, "cache_depth", "50")
                SHARED.services.settings_log.saveSetting(self, "cache_depth", "none")
                SHARED.services.cache_ops.doCacheBook(self, SHARED.session:get("book"))
                autotest_mark("flow=cache_none done")
                UIManager:scheduleIn(10, function()
                    SHARED.services.settings_log.saveSetting(self, "cache_depth", tostring(old or "50"))
                end)
            end)
        elseif flow == "download_confirm" then
            -- 本地已导出过同一本书：确认框按钮应为「覆盖」
            UIManager:scheduleIn(4, function()
                local p
                pcall(function() p = BookExport:exportPath(SHARED.session:get("book")) end)
                if p then
                    pcall(function() util.makePath(p:match("^(.*)/[^/]+$") or ".") end)
                    local f = io.open(p, "w")
                    if f then f:write("x") f:close() end
                end
                autotest_mark("flow=download_confirm path=" .. tostring(p))
                SHARED.services.cache_ops.downloadBookToDevice(self, SHARED.session:get("book"))
            end)
        elseif flow == "chapter_sync" then
            -- 正常翻到最后一页（跨章），菜单/底栏章节名应随之更新
            UIManager:scheduleIn(5, function()
                local footer = self.ui and self.ui.view and self.ui.view.footer
                local pages = tonumber(footer and footer.pages) or 1
                pcall(function() self.ui:handleEvent(Event:new("GotoPage", pages)) end)
                UIManager:scheduleIn(2.5, function()
                    local ch = (SHARED.session:get("chapters") or {})[SHARED.session:get("index") or 1] or {}
                    autotest_mark("flow=chapter_sync idx=" .. tostring(SHARED.session:get("index"))
                        .. " last=" .. tostring(SHARED.session:get("doc_last"))
                        .. " title=" .. tostring(ch.title))
                end)
            end)
        elseif flow == "soak" then
            -- 0.6.259 长稳夹具：同一进程里连续翻页，每隔 N 页采一次
            -- 「Lua 堆（GC 前/后）+ 进程 RSS」，用来判断页脚/文字层重建是否泄漏。
            -- 只走 GotoPage 这条生产路径，不碰打开/关闭书籍，避免把网络等待掺进来。
            local rounds = tonumber(os.getenv("XREAD_SOAK_ROUNDS") or "10") or 10
            local per = tonumber(os.getenv("XREAD_SOAK_TURNS") or "6") or 6
            local function rss_kb()
                local kb = 0
                local fh = io.open("/proc/self/status")
                if fh then
                    for line in fh:lines() do
                        local v = line:match("^VmRSS:%s*(%d+)")
                        if v then kb = tonumber(v) end
                    end
                    fh:close()
                end
                return kb
            end
            local function sample(tag, r, step)
                local peak = math.floor(collectgarbage("count"))
                collectgarbage("collect")
                local live = math.floor(collectgarbage("count"))
                Autotest.logf("soak %s round=%d step=%d lua_kb=%d lua_after_gc=%d rss_kb=%d",
                    tag, r, step, peak, live, rss_kb())
                Autotest.flush()
            end
            local round, step_n = 0, 0
            local function turn()
                if round >= rounds then
                    sample("end", round, step_n)
                    Autotest.log("flow=soak done")
                    return
                end
                local ok_doc, pageno = Err.probe("misc", "soak.pageno", function()
                    return self.ui.document:getCurrentPage()
                end)
                local ok_pg, pages = Err.probe("misc", "soak.pages", function()
                    return self.ui.document:getPageCount()
                end)
                local cur = (ok_doc and tonumber(pageno)) or 1
                local total = (ok_pg and tonumber(pages)) or 1
                local target = cur + 1
                if target > total then target = 1 end
                Err.probe("misc", "soak.goto", function()
                    self.ui:handleEvent(Event:new("GotoPage", target))
                end)
                step_n = step_n + 1
                if step_n % per == 0 then
                    round = round + 1
                    sample("tick", round, step_n)
                end
                UIManager:scheduleIn(1.0, turn)
            end
            UIManager:scheduleIn(6, turn)
        elseif flow == "shelf" then
            UIManager:scheduleIn(6, function()
                SHARED.services.reader_close.closeBookToShelf(self)
                autotest_mark("flow=shelf done")
            end)
        elseif flow == "home" then
            UIManager:scheduleIn(6, function()
                self.ui:onHome()
                autotest_mark("flow=home done")
            end)
        elseif flow == "cache" then
            UIManager:scheduleIn(4, function()
                SHARED.services.toolbar_ui.showQuickPanel(self)
                if SHARED.runtime:get("panel") then SHARED.services.bg_cache.startCacheMore(self, 10) end
                autotest_mark("flow=cache done")
            end)
        elseif flow == "actions_probe" then
            -- 0.6.291：首页按钮排原来的灰带是「没有自己的底」透出页面底色造成的。
            -- 这里把按钮排单独画到灰底离屏图，读几个点位确认底色已盖成纸白。
            UIManager:scheduleIn(3, function()
                local ok, res = pcall(function()
                    local Blitbuffer = require("ffi/blitbuffer")
                    local Cards = require("xread.home.cards")
                    local w, h = 900, 120
                    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
                    bb:fill(Blitbuffer.COLOR_GRAY_D)
                    local bar = Cards.action_bar({
                        { label = "更新", icon_key = "refresh" },
                        { label = "搜索", icon_key = "search" },
                        { label = "同步", icon_key = "sync" },
                        { label = "夜晚", icon_key = "night" },
                        { label = "设置", icon_key = "settings" },
                    }, w, h)
                    bar:paintTo(bb, 0, 0)
                    local function px(x, y)
                        -- 注意：Color8 重载了 __eq，任何 c == nil 都会走 __eq(nil) 崩掉，
                        -- 这里只用 pcall + type 判定，不做相等比较。
                        local ok2, c = pcall(function() return bb:getPixel(x, y) end)
                        if not ok2 then return -1 end
                        if type(c) == "number" then return c end
                        local ok3, a = pcall(function() return c.a end)
                        if ok3 and type(a) == "number" then return a end
                        return -1
                    end
                    local out = string.format("bg=%d,%d,%d,%d mid=%d",
                        px(3, 3), px(math.floor(w / 2), 3), px(w - 4, 3), px(3, h - 6),
                        px(math.floor(w / 4), math.floor(h / 2)))
                    bb:free()
                    return out
                end)
                Autotest.log("actions_probe " .. (ok and tostring(res) or ("ERR " .. tostring(res))))
                autotest_mark("flow=actions_probe done")
            end)
        elseif flow == "stats" then
            UIManager:scheduleIn(4, function()
                SHARED.services.reading_ops.showReadingStats(self)
                autotest_mark("flow=stats done")
            end)
        elseif flow == "more" then
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showMorePanel(self)
                autotest_mark("flow=more done")
            end)
        elseif flow == "more_server" then
            UIManager:scheduleIn(4, function()
                SHARED.services.server.showServerManage(self)
                autotest_mark("flow=more_server done")
            end)
        elseif flow == "more_account" then
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showAccountManage(self)
                autotest_mark("flow=more_account done")
            end)
        elseif flow == "more_shelf" then
            UIManager:scheduleIn(4, function()
                SHARED.services.server.showShelfManage(self)
                autotest_mark("flow=more_shelf done")
            end)
        elseif flow == "more_page" then
            UIManager:scheduleIn(4, function()
                SHARED.services.server.showPageManage(self)
                autotest_mark("flow=more_page done")
            end)
        elseif flow == "more_update" then
            -- 升级管理/周期设置已删除，检查更新统一走「关于本机」
            UIManager:scheduleIn(4, function()
                SHARED.services.update.showAboutPanel(self)
                autotest_mark("flow=more_update done")
            end)
        elseif flow == "cache_manage" then
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showCacheManage(self)
                autotest_mark("flow=cache_manage done")
            end)
        elseif flow == "about_edge" then
            UIManager:scheduleIn(4, function()
                SHARED.services.update.showAboutPanel(self, true)
                autotest_mark("flow=about_edge done")
            end)
        elseif flow == "more_about" then
            UIManager:scheduleIn(4, function()
                SHARED.services.update.showAboutPanel(self)
                autotest_mark("flow=more_about done")
            end)
        elseif flow == "book_settings" then
            UIManager:scheduleIn(4, function()
                SHARED.services.book_settings.showPanel(self)
                -- 验收：面板画完后导一张整屏，用来核对新增的「打开管理」行
                if os.getenv("XREAD_SHOT") == "1" then
                    UIManager:scheduleIn(1.2, function()
                        pcall(function()
                            local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                            require("device").screen.bb:writePNG(f)
                            Autotest.log("shot=" .. f)
                        end)
                    end)
                end
                autotest_mark("flow=book_settings done")
            end)
        elseif flow == "book_settings_comic" then
            UIManager:scheduleIn(4, function()
                SHARED.session:set("is_comic", true)
                SHARED.services.book_settings.showPanel(self)
                UIManager:scheduleIn(1.2, function()
                    local d = self._book_settings_dialog
                    local r = d and d._xread_panel_rect
                    local frame = d and d[1] and d[1][1]
                    local body = frame and frame[1]
                    local ok_b, size = pcall(function() return body and body:getSize() end)
                    local bh = ok_b and size and size.h or nil
                    local function find_node(w, pred)
                        if type(w) ~= "table" then return nil end
                        if pred(w) then return w end
                        for i = 1, #w do
                            local hit = find_node(w[i], pred)
                            if hit then return hit end
                        end
                    end
                    local function has_text(t) return find_node(d, function(w) return w.text == t end) ~= nil end
                    local novel_btn = find_node(d, function(w) return w.key == "novel" and w.active ~= nil end)
                    local comic_btn = find_node(d, function(w) return w.key == "comic" and w.active ~= nil end)
                    Autotest.logf("book_settings_comic panel_h=%s screen_h=%s body_h=%s scroll=%s vbar=%s type_label=%s has_indent=%s novel=%s comic=%s active_novel=%s active_comic=%s",
                        tostring(r and r.h), tostring(require("device").screen:getHeight()), tostring(bh),
                        tostring(body and body._max_scroll_offset_y ~= nil and body._max_scroll_offset_y > 0),
                        tostring(body and body._v_scroll_bar ~= nil),
                        tostring(has_text(_("页面类型"))), tostring(has_text(_("段落缩进"))),
                        tostring(novel_btn ~= nil), tostring(comic_btn ~= nil),
                        tostring(novel_btn and novel_btn.active), tostring(comic_btn and comic_btn.active))
                    autotest_mark("flow=book_settings_comic done")
                end)
            end)
        elseif flow == "comic_mode_toggle" then
            UIManager:scheduleIn(4, function()
                local ok, res = pcall(function()
                    local LocalUtil = require("xread.core.local_util")
                    local old_book, old_is = SHARED.session:get("book"), SHARED.session:get("is_comic")
                    local book = { name = "打开方式切换夹具", author = "fixture", bookUrl = "fixture://comic-toggle", durChapterIndex = 0 }
                    SHARED.session:set("book", book); SHARED.session:set("is_comic", false)
                    LocalUtil.writeComicMark(book, "fixture")
                    local mark = LocalUtil.comicMarkPath(book)
                    local before = LocalUtil.isComic(book)
                    SHARED.services.bg_cache.setComicMode(self, book, false)
                    local off = LocalUtil.isComic(book)
                    local mark_off = lfs.attributes(mark) == nil or LocalUtil.isNovelMode(book)
                    SHARED.services.bg_cache.setComicMode(self, book, true)
                    local on, mark_on = LocalUtil.isComic(book), lfs.attributes(mark) ~= nil
                    os.remove(mark)
                    SHARED.session:set("book", old_book); SHARED.session:set("is_comic", old_is)
                    return string.format("before=%s off=%s mark_off=%s on=%s mark_on=%s",
                        tostring(before), tostring(off), tostring(mark_off), tostring(on), tostring(mark_on))
                end)
                Autotest.logf("comic_mode_toggle %s", ok and tostring(res) or ("err=" .. tostring(res)))
                autotest_mark("flow=comic_mode_toggle done")
            end)
        elseif flow == "fullscreen_panels_unit" then
            UIManager:scheduleIn(4, function()
                local Geom = require("ui/geometry")
                local Screen = require("device").screen
                local Modal = require("xread.uikit.modal")
                local Ev = Event or require("ui/event")
                local function check_blank_close(tag, w, next_fn)
                    UIManager:scheduleIn(1.2, function()
                        local r = w and w._xread_panel_rect
                        local full = r and r.w == Screen:getWidth() and r.h == Screen:getHeight()
                        Autotest.logf("fs_%s_geom w=%s h=%s full=%s", tag,
                            tostring(r and r.w), tostring(r and r.h), tostring(full))
                        local pos = Geom:new{ x = 12, y = Screen:getHeight() - 12, w = 0, h = 0 }
                        UIManager:sendEvent(Ev:new("Gesture", { ges = "tap", pos = pos }))
                        UIManager:scheduleIn(1.2, function()
                            Autotest.logf("fs_%s_blank_closed=%s", tag,
                                tostring(not UIManager:isWidgetShown(w)))
                            if next_fn then next_fn() end
                        end)
                    end)
                end
                SHARED.services.book_settings.showPanel(self)
                check_blank_close("book", self._book_settings_dialog, function()
                    SHARED.services.boot.showBootManage(self)
                    check_blank_close("boot", Modal.current(), function()
                        UIManager:scheduleIn(0.5, function()
                            autotest_mark("flow=fullscreen_panels_unit done")
                        end)
                    end)
                end)
            end)
        elseif flow == "boot_manage" then
            UIManager:scheduleIn(4, function()
                SHARED.services.boot.showBootManage(self)
                autotest_mark("flow=boot_manage done")
            end)
        elseif flow == "boot_manage_light" then
            -- 0.7.28：模拟有前光 Kindle，验证「插件管理」页亮度调节区域可正常构建/绘制。
            UIManager:scheduleIn(4, function()
                local Device = require("device")
                local fake = { intensity = 5 }
                local powerd = {
                    fl_min = 0, fl_max = 24,
                    frontlightIntensity = function() return fake.intensity end,
                    setIntensity = function(_, v) fake.intensity = v end,
                    updateResumeFrontlightState = function() end,
                }
                Device.hasFrontlight = function() return true end
                Device.getPowerDevice = function() return powerd end
                SHARED.services.boot.showBootManage(self)
                autotest_mark("flow=boot_manage_light done")
            end)
        elseif flow == "diag_export" then
            -- 验收：一键诊断包（0.6.205 日志-4；0.7.19 起异步打包+上传，等结果再扫目录）
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1.5, function()
                    local ui = self._test_manage_ui
                    if not ui or not ui.export_diag then
                        autotest_mark("diag_export N UI")
                        UIManager:quit()
                        return
                    end
                    ui.export_diag()
                    local dir = require("xread.core.paths").diagDir()
                    local tries = 0
                    local function scan()
                        local newest, newest_t = nil, -1
                        for name in lfs.dir(dir) do
                            if name:match("^xread%-diag%-.+%.zip$") then
                                local p = dir .. "/" .. name
                                local t = lfs.attributes(p, "modification") or 0
                                if t > newest_t then newest, newest_t = p, t end
                            end
                        end
                        autotest_mark("diag_export path=" .. tostring(newest or "NONE")
                            .. " size=" .. tostring(newest and lfs.attributes(newest, "size") or 0))
                        UIManager:quit()
                    end
                    local function wait_result()
                        if self._diag_export_result or tries > 240 then
                            scan()
                            return
                        end
                        tries = tries + 1
                        UIManager:scheduleIn(0.25, wait_result)
                    end
                    wait_result()
                end)
            end)
        elseif flow == "test_manage" then
            -- 验收：测试管理弹窗（0.6.136 起含「打开进度条」一行）
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                if os.getenv("XREAD_SHOT") == "1" then
                    UIManager:scheduleIn(1.2, function()
                        pcall(function()
                            local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                            require("device").screen.bb:writePNG(f)
                            Autotest.log("shot=" .. f)
                        end)
                    end)
                end
                -- XREAD_TM_SWITCH=1：再点一下「隐藏」，核对真的落到引擎与设置里
                if os.getenv("XREAD_TM_SWITCH") == "1" then
                    UIManager:scheduleIn(2, function()
                        local ui = self._test_manage_ui
                        if ui and ui.set_open_progress then
                            ui.set_open_progress("hide", true)
                            local EP = require("xread.uikit.engine_progress")
                            autotest_mark(string.format("tm_switch mode=%s saved=%s",
                                tostring(EP.get_mode()),
                                tostring(SHARED.services.settings_log.getSetting(self, "open_progress", ""))))
                        else
                            autotest_mark("tm_switch N UI")
                        end
                        UIManager:quit()
                    end)
                end
                autotest_mark("flow=test_manage done")
            end)
        elseif flow == "log_check" then
            -- 验收：日志分流器（0.6.136）。logger.* 与 dlog* 各打一条，读回文件核对
            -- 各级别是否真的落盘；另外打一条非 xread 前缀的，确认没被误收。
            UIManager:scheduleIn(4, function()
                logger.info("xread LCK-info")
                logger.warn("xread LCK-warn")
                logger.err("xread LCK-err")
                logger.dbg("xread LCK-dbg")
                logger.info("koreader-other LCK-other")   -- 不该进文件
                Plog.dlog("logcheck", "LCK-normal")
                Plog.dlogw("logcheck", "LCK-dwarn")
                Plog.dlogd("logcheck", "LCK-ddebug")
                UIManager:scheduleIn(1, function()
                    local hits = {}
                    local f = io.open(require("xread.core.paths").debugLogPath(), "r")
                    if f then
                        for line in f:lines() do
                            local k = line:match("(LCK%-[%w%-]+)")
                            if k then hits[k] = (hits[k] or 0) + 1 end
                        end
                        f:close()
                    end
                    local keys = { "LCK-info", "LCK-warn", "LCK-err", "LCK-dbg",
                        "LCK-normal", "LCK-dwarn", "LCK-ddebug" }
                    local out = {}
                    for _i, k in ipairs(keys) do
                        out[#out + 1] = string.format("%s=%d", k, hits[k] or 0)
                    end
                    autotest_mark("logcheck " .. table.concat(out, " ")
                        .. " LCK-other=" .. tostring(hits["LCK-other"] or 0)
                        .. " level=" .. tostring(require("xread.core.shared").services.settings_log.debugLogLevel()))
                    UIManager:quit()
                end)
            end)
        elseif flow == "log_switch" then
            -- 验收：在「测试管理」里点级别 → 立刻生效（不重启），且新级别真的按新规则过滤
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1, function()
                    local ui = self._test_manage_ui
                    local before = tostring(require("xread.core.shared").services.settings_log.debugLogLevel())
                    if not ui then
                        autotest_mark("logswitch N UI")
                        UIManager:quit()
                        return
                    end
                    ui.set_level("debug")          -- 等价于点一下「调试」
                    local after = tostring(require("xread.core.shared").services.settings_log.debugLogLevel())
                    logger.dbg("xread LCK-switch-dbg")   -- 只有 debug 级别才写
                    Plog.dlogd("logcheck", "LCK-switch-ddebug")
                    UIManager:scheduleIn(1, function()
                        local hit_dbg, hit_dd = 0, 0
                        local f = io.open(require("xread.core.paths").debugLogPath(), "r")
                        if f then
                            for line in f:lines() do
                                if line:find("LCK%-switch%-dbg") then hit_dbg = hit_dbg + 1 end
                                if line:find("LCK%-switch%-ddebug") then hit_dd = hit_dd + 1 end
                            end
                            f:close()
                        end
                        autotest_mark(string.format(
                            "logswitch before=%s after=%s dbg=%d ddebug=%d saved=%s",
                            before, after, hit_dbg, hit_dd,
                            tostring(SHARED.services.settings_log.getSetting(self, "log_level", ""))))
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "progress" then
            -- 验收：带「取消 / 等待」的下载进度卡片（只展示几秒，不真的下书）
            -- 后台预取章节会自己 show/close 进度卡，把这张测试卡顶掉或关掉；
            -- 每 2 秒重顶一次，保证用例点击时卡片一定还在（尺寸不变，坐标稳定）。
            UIManager:scheduleIn(4, function()
                local function show_card()
                    ProgressToast.show(T(_("正在下载 %1%（%2/%3）"), "38", "8", "21"),
                        { buttons = true, wait_button = true, force = true })
                end
                show_card()
                autotest_mark("flow=progress done")
                for i = 1, 8 do
                    UIManager:scheduleIn(2 * i, show_card)
                end
            end)
        elseif flow == "update_notice" then
            -- 验收 v0.6.40：自动更新提示卡点「更新」应直接弹升级确认框，
            -- 不再跳「关于本机」。用假 manifest 触发，避免下载真更新包。
            UIManager:scheduleIn(4, function()
                self._update_info = { newer = true, remote_version = "9.9.9",
                    local_version = "0.6.40", via = "remote" }
                self._update_manifest = { version = "9.9.9", notes = "autotest" }
                self._update_notified = nil
                SHARED.services.update.notifyUpdateAvailable(self)
                autotest_mark("flow=update_notice done")
            end)
        elseif flow == "night_seq" then
            -- 验收：正文夜晚 → 首页夜晚连续切换（首页必须每次都能翻转）
            UIManager:scheduleIn(4, function()
                autotest_mark("flow=night_seq book start")
                Night.toggleBookNightMode(self)
                autotest_mark("flow=night_seq book done")
                UIManager:scheduleIn(2, function()
                    self.ui:onHome()
                    UIManager:scheduleIn(2, function()
                        local home_night = nil
                        for idx, entry in ipairs(SHARED.services.home.buildHomeActions(self)) do
                            if tostring(entry.label) == tostring(_("夜晚")) then
                                home_night = entry.callback
                                break
                            end
                        end
                        if home_night then home_night() end
                        autotest_mark("flow=night_seq home1 done")
                        UIManager:scheduleIn(2, function()
                            local home_night2 = nil
                            for idx2, entry in ipairs(SHARED.services.home.buildHomeActions(self)) do
                                if tostring(entry.label) == tostring(_("夜晚")) then
                                    home_night2 = entry.callback
                                    break
                                end
                            end
                            if home_night2 then home_night2() end
                            autotest_mark("flow=night_seq home2 done")
                        end)
                    end)
                end)
            end)
        elseif flow == "book_night" then
            -- 验收：书内夜晚（只改正文颜色）时页脚要跟着变深，不能留一条白
            -- 0.6.270：再补一层「画面对不对」——切完立刻截一张、稳定后再截一张，
            -- 用例端读像素：白天/夜晚都得有字，不能整屏黑或整屏白。
            local function shot(tag)
                pcall(function()
                    require("device").screen:shot("/tmp/xr_night_" .. tag .. ".png")
                end)
            end
            UIManager:scheduleIn(5, function()
                -- 先归位到「书内白天」：书内夜晚是按书持久化的，上一轮可能留了 true
                if Night.bookNightOn(self) then
                    Night.toggleBookNightMode(self)
                end
                Night.toggleBookNightMode(self)
                autotest_mark("flow=book_night on")
                UIManager:scheduleIn(0.7, function()
                    shot("on_early")
                    UIManager:scheduleIn(2.3, function()
                        shot("on_late")
                        Night.toggleBookNightMode(self)
                        autotest_mark("flow=book_night off")
                        UIManager:scheduleIn(0.7, function()
                            shot("off_early")
                            UIManager:scheduleIn(2.3, function()
                                shot("off_late")
                                autotest_mark("flow=book_night done")
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "msgbox" then
            -- 验收：统一提示框样式（白底 + 2px 黑边 + 居中文字）
            UIManager:scheduleIn(4, function()
                SHARED.services.backend.showBackendIssue(self, {
                    title = _("首页加载失败"),
                    msg = _("暂时取不到书架"),
                    note = _("可以先看本地缓存。"),
                })
                autotest_mark("flow=msgbox done")
            end)
        elseif flow == "msgconfirm" then
            -- 验收：统一确认框（两个按钮、确定加粗）
            UIManager:scheduleIn(4, function()
                MessageBox.confirm{
                    title = _("删除书籍"),
                    msg = _("移除「老子是马超」？"),
                    note = _("服务器书架、服务器缓存和本地缓存都会删除，无法撤销。"),
                    ok_text = _("移除"),
                    callback = function() end,
                }
                autotest_mark("flow=msgconfirm done")
            end)
        elseif flow == "local_books" then
            UIManager:scheduleIn(4, function()
                SHARED.services.local_books.showLocalBooks(self)
                autotest_mark("flow=local_books done")
            end)
        elseif flow == "local_back" then
            -- 验收：本地阅读页点「返回」→ 我的首页（而不是露出下面的旧画面）
            UIManager:scheduleIn(4, function()
                SHARED.services.local_books.showLocalBooks(self)
            end)
            UIManager:scheduleIn(12, function()
                if self._local_back then self._local_back() end
                autotest_mark("flow=local_back done")
            end)
        elseif flow == "offline_buttons" then
            -- 0.6.290 可靠性：无网 / 弱网下把按钮逐个点一遍，量「按下到处理返回」的耗时。
            -- 后端被指到不可达端口（dead）或只接连接不回包的吊死端口（slow），
            -- 判据：每个动作都不抛错、单次同步耗时 < 400ms、全程无 ERR。
            local mode = os.getenv("XREAD_OFFLINE_MODE") or "dead"
            local port = tonumber(os.getenv("XREAD_OFFLINE_PORT") or "1") or 1
            local results, max_ms, fails = {}, 0, 0
            local function now_ms() return os.clock() * 1000 end
            local function mark(name, ms, ok, err)
                results[#results + 1] = { name = name, ms = ms, ok = ok }
                if ms > max_ms then max_ms = ms end
                if not ok then fails = fails + 1 end
                Autotest.log(string.format("offline_btn mode=%s name=%s ms=%d ok=%s%s",
                    mode, name, math.floor(ms + 0.5), tostring(ok),
                    ok and "" or (" err=" .. tostring(err))))
            end
            local function home_widget()
                local v = self._home_view
                if not v then return nil end
                return v.live_widget or v
            end
            local function close_overlays()
                local hw = home_widget()
                for _ = 1, 8 do
                    local st = UIManager._window_stack or {}
                    local top = st[#st] and st[#st].widget
                    if not top or top == hw then break end
                    local okc = pcall(function() UIManager:close(top) end)
                    if not okc then break end
                end
            end
            local function run_action(name, fn)
                close_overlays()
                local t0 = now_ms()
                local ok, err = pcall(fn)
                mark(name, now_ms() - t0, ok, err)
            end
            local function finish()
                close_overlays()
                Autotest.log(string.format("offline_buttons mode=%s port=%d n=%d max_ms=%d fails=%d",
                    mode, port, #results, math.floor(max_ms + 0.5), fails))
                autotest_mark(string.format("flow=offline_buttons mode=%s n=%d max_ms=%d fails=%d",
                    mode, #results, math.floor(max_ms + 0.5), fails))
            end

            local function actions()
                local list = {
                    { "refresh", function()
                        local acts = SHARED.services.home.buildHomeActions(self)
                        if acts and acts[1] and acts[1].callback then acts[1].callback() end
                    end },
                    { "search", function() SHARED.services.home.searchAndAddBook(self) end },
                    { "sync", function() SHARED.services.home.syncProgressFromHome(self) end },
                    { "night_on", function() Night.toggleNightMode(self) end },
                    { "night_off", function() Night.toggleNightMode(self) end },
                    { "settings", function() SHARED.services.menu_entries.showSettings(self) end },
                    { "local_stats", function() SHARED.services.local_books.showLocalBooks(self) end },
                                        { "shelf_title", function() SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books) end },
                    { "quick_panel", function() SHARED.services.shelf.openShelf(self) end },
                    { "more_panel", function() SHARED.services.menu_entries.showMorePanel(self) end },
                    { "reader_menu", function() SHARED.services.home.openReaderMenuFromHome(self) end },
                    { "account", function() SHARED.services.menu_entries.showAccountManage(self) end },
                    { "server_manage", function() SHARED.services.server.showServerManage(self) end },
                }
                return list
            end

            UIManager:scheduleIn(10, function()
                SHARED.services.backend.backendAddress = function() return "http://127.0.0.1:" .. tostring(port) end
                self._backend_down = nil
                self._health_ok = nil
                Autotest.log(string.format("offline_btn mode=%s backend=http://127.0.0.1:%d", mode, port))
                local list = actions()
                local step_index = 0
                local function step()
                    step_index = step_index + 1
                    local item = list[step_index]
                    if not item then
                        finish()
                        return
                    end
                    run_action(item[1], item[2])
                    UIManager:scheduleIn(1.2, step)
                end
                UIManager:scheduleIn(0.5, step)
            end)
        elseif flow == "soft_down" then
            -- 验收：有缓存首页 + 后端不可达 → 首页照常渲染，居中卡片提示只发一次。
            -- 只在本次进程里覆盖 backendAddress（不写盘、不污染后续用例），
            -- 指向本机 1 端口必然 TCP 失败。
            UIManager:scheduleIn(4, function()
                SHARED.services.backend.backendAddress = function() return "http://127.0.0.1:1" end
                self._backend_down = nil
                self._home_soft_down_notified = nil
                self._health_ok = nil
                SHARED.services.reader_close.closeBookToHome(self)
                UIManager:scheduleIn(8, function()
                    -- 再调一次：一次性标记应挡住，日志里 soft_backend_down 只应出现一次
                    SHARED.services.backend.notifyBackendSoftDownOnce(self)
                    autotest_mark("flow=soft_down done")
                end)
            end)
        elseif flow == "swipe_unit" then
            -- 0.6.191 验收：边缘横滑改为「划一次即执行」。
            -- 直接调 onReaderSwipe（绕过手势识别，只验闸门语义）：右滑应立刻打开目录，
            -- 且不再留下「待二次确认」状态（_swipe_confirm 必须为 nil，否则就是又弹了
            -- 「再划一次以确认」）。
            UIManager:scheduleIn(8, function()
                -- 书可能还在拉章节/建文档，等 document 真正挂上再测（最多等 60s）
                local tries = 0
                local attempt
                attempt = function()
                    tries = tries + 1
                    -- 换章会重建 ReaderUI：self.ui 可能指向已拆除的那个，
                    -- 这里以 SHARED.runtime.ui（当前阅读器）为准，测完再还原。
                    local ui_now = SHARED.runtime:get("ui") or self.ui
                    local doc = ui_now and ui_now.document
                    if (not doc or not doc.file) and tries < 60 then
                        UIManager:scheduleIn(1, attempt)
                        return
                    end
                    local saved_ui = self.ui
                    self.ui = ui_now
                    local ok, ret = pcall(function()
                        return self:onReaderSwipe({ direction = "east" }, "left")
                    end)
                    self.ui = saved_ui
                    local confirm = self._swipe_confirm and "set" or "nil"
                    local f = (doc and doc.file) or "?"
                    local is_local = (SHARED.session:get("local_reading") == f) and "1" or "0"
                    local is_shelf = ((SHARED.session:get("txt_path") == f) or (SHARED.session:get("book") ~= nil)) and "1" or "0"
                    autotest_mark(string.format("swipe_unit ok=%s ret=%s confirm=%s file=%s local=%s shelf=%s shared_book=%s try=%d",
                        tostring(ok), tostring(ret), tostring(confirm), tostring(f),
                        is_local, is_shelf, tostring(SHARED.session:get("book") ~= nil), tries))
                end
                attempt()
            end)
        elseif flow == "home_btn_toolbar" then
            -- 验收：真实点击工具栏「首页」按钮，走 Toolbar:_activate(..., direct=true)
            -- 的直返分支；不能先收面板露出正文，也不能闪「正在恢复书架」。
            UIManager:scheduleIn(16, function()
                SHARED.services.toolbar_ui.showMiuiToolbar(self)
                UIManager:scheduleIn(1.5, function()
                    local stack = UIManager._window_stack or {}
                    local tb = nil
                    for i = #stack, 1, -1 do
                        local w = stack[i] and stack[i].widget
                        if w and (w.name == "xread_reader_toolbar" or w._xread_transient) then
                            tb = w
                            break
                        end
                    end
                    local cb = tb and tb.opts and tb.opts.header and tb.opts.header.home_callback
                    if type(cb) == "function" and tb._activate then
                        tb:_activate(cb, "首页", true)
                    else
                        Plog.dlogw("autotest", "home_btn_toolbar fallback")
                        SHARED.services.reader_close.closeBookToHome(self, true)
                    end
                    autotest_mark("flow=home_btn_toolbar done")
                end)
            end)
        elseif flow == "home_btn_toolbar_menu" then
            -- 验收：从正文用工具栏「首页」直返，再点左上角「阅读X」。
            -- 这是现场路径：退出 ReaderUI 后 Context/SHARED.runtime.ui 可能仍指向旧 ReaderUI，
            -- 菜单候选数组绝不能被开头的 nil 截断。
            UIManager:scheduleIn(16, function()
                SHARED.services.toolbar_ui.showMiuiToolbar(self)
                UIManager:scheduleIn(1.5, function()
                    local stack = UIManager._window_stack or {}
                    local tb = nil
                    for i = #stack, 1, -1 do
                        local w = stack[i] and stack[i].widget
                        if w and (w.name == "xread_reader_toolbar" or w._xread_transient) then
                            tb = w
                            break
                        end
                    end
                    local cb = tb and tb.opts and tb.opts.header and tb.opts.header.home_callback
                    if type(cb) == "function" and tb._activate then
                        tb:_activate(cb, "首页", true)
                    else
                        SHARED.services.reader_close.closeBookToHome(self, true)
                    end
                    autotest_mark("flow=home_btn_toolbar_menu returned")
                    -- 等首页真正建好后再走 header 的「阅读X」回调。
                    UIManager:scheduleIn(8, function()
                        self._last_home_menu = nil
                        SHARED.services.home.openReaderMenuFromHome(self)
                        autotest_mark("flow=home_btn_toolbar_menu invoked")
                        UIManager:scheduleIn(3, function()
                            local menu = self._last_home_menu
                            local container = menu and menu.menu_container
                            local in_stack = false
                            for _i, entry in ipairs(UIManager._window_stack or {}) do
                                if entry and entry.widget == container then in_stack = true break end
                            end
                            autotest_mark(string.format(
                                "flow=home_btn_toolbar_menu shown=%s in_stack=%s has_menu=%s",
                                tostring(container ~= nil), tostring(in_stack), tostring(menu ~= nil)))
                            pcall(function() menu:onCloseFileManagerMenu() end)
                        end)
                    end)
                end)
            end)
        elseif flow == "reader_system_menu_keep" then
            -- 0.8.81 验收：正文里点「系统管理」调用 openReaderMenuFromHome 时，
            -- 不得因 FileManager 未就绪而 showFiles 退出正文；应直接打开 ReaderMenu。
            UIManager:scheduleIn(16, function()
                local ReaderUI = require("apps/reader/readerui")
                local function reader_in_stack()
                    local inst = ReaderUI.instance
                    for _i, entry in ipairs(UIManager._window_stack or {}) do
                        if entry and entry.widget == inst then return true end
                    end
                    return false
                end
                local before = reader_in_stack()
                local fm_mod = package.loaded["apps/filemanager/filemanager"]
                local fm_before = fm_mod and fm_mod.instance ~= nil or false
                self._last_home_menu = nil
                SHARED.services.home.openReaderMenuFromHome(self)
                autotest_mark(string.format(
                    "flow=reader_system_menu_keep before=%s fm_before=%s",
                    tostring(before), tostring(fm_before)))
                UIManager:scheduleIn(2.5, function()
                    local after = reader_in_stack()
                    local fm2 = package.loaded["apps/filemanager/filemanager"]
                    local fm_after = fm2 and fm2.instance ~= nil or false
                    local menu = self._last_home_menu
                    local container = menu and menu.menu_container
                    local menu_in_stack = false
                    for _i, entry in ipairs(UIManager._window_stack or {}) do
                        if entry and entry.widget == container then menu_in_stack = true break end
                    end
                    autotest_mark(string.format(
                        "flow=reader_system_menu_keep result reader=%s fm_after=%s menu=%s menu_in_stack=%s",
                        tostring(after), tostring(fm_after), tostring(menu ~= nil), tostring(menu_in_stack)))
                end)
            end)
        elseif flow == "home_btn_toolbar_menu_fast" then
            -- 现场路径：从正文工具栏「首页」直返后，用户约 1s 内就点「阅读X」。
            -- 此时 ReaderUI 已退出窗口栈但 document 还没释放，不能把它当活菜单。
            UIManager:scheduleIn(16, function()
                SHARED.services.toolbar_ui.showMiuiToolbar(self)
                UIManager:scheduleIn(1.5, function()
                    local stack = UIManager._window_stack or {}
                    local tb = nil
                    for i = #stack, 1, -1 do
                        local w = stack[i] and stack[i].widget
                        if w and (w.name == "xread_reader_toolbar" or w._xread_transient) then
                            tb = w
                            break
                        end
                    end
                    local cb = tb and tb.opts and tb.opts.header and tb.opts.header.home_callback
                    if type(cb) == "function" and tb._activate then
                        tb:_activate(cb, "首页", true)
                    else
                        SHARED.services.reader_close.closeBookToHome(self, true)
                    end
                    autotest_mark("flow=home_btn_toolbar_menu_fast returned")
                    UIManager:scheduleIn(1, function()
                        self._last_home_menu = nil
                        SHARED.services.home.openReaderMenuFromHome(self)
                        autotest_mark("flow=home_btn_toolbar_menu_fast invoked")
                        UIManager:scheduleIn(3, function()
                            local menu = self._last_home_menu
                            local container = menu and menu.menu_container
                            local in_stack = false
                            for _i, entry in ipairs(UIManager._window_stack or {}) do
                                if entry and entry.widget == container then in_stack = true break end
                            end
                            autotest_mark(string.format(
                                "flow=home_btn_toolbar_menu_fast shown=%s in_stack=%s has_menu=%s",
                                tostring(container ~= nil), tostring(in_stack), tostring(menu ~= nil)))
                            pcall(function() menu:onCloseFileManagerMenu() end)
                        end)
                    end)
                end)
            end)
        elseif flow == "home_btn_toolbar_menu_nofm" then
            -- 现场：启动目标就是我的首页，根本没有 FileManager 实例；
            -- 从正文退回首页后点「阅读X」，不能因为没有 FM 菜单宿主就弹兜底。
            UIManager:scheduleIn(16, function()
                SHARED.services.toolbar_ui.showMiuiToolbar(self)
                UIManager:scheduleIn(1.5, function()
                    local stack = UIManager._window_stack or {}
                    local tb = nil
                    for i = #stack, 1, -1 do
                        local w = stack[i] and stack[i].widget
                        if w and (w.name == "xread_reader_toolbar" or w._xread_transient) then
                            tb = w
                            break
                        end
                    end
                    local cb = tb and tb.opts and tb.opts.header and tb.opts.header.home_callback
                    if type(cb) == "function" and tb._activate then
                        tb:_activate(cb, "首页", true)
                    else
                        SHARED.services.reader_close.closeBookToHome(self, true)
                    end
                    autotest_mark("flow=home_btn_toolbar_menu_nofm returned")
                    UIManager:scheduleIn(1, function()
                        local ok_fm, FileManager = pcall(require, "apps/filemanager/filemanager")
                        if ok_fm and FileManager then
                            FileManager.instance = nil
                        end
                        SHARED.runtime:set("fm", nil)
                        SHARED.runtime:set("ui", nil)
                        self._last_home_menu = nil
                        SHARED.services.home.openReaderMenuFromHome(self)
                        autotest_mark("flow=home_btn_toolbar_menu_nofm invoked")
                        UIManager:scheduleIn(3, function()
                            local menu = self._last_home_menu
                            local container = menu and menu.menu_container
                            local in_stack = false
                            for _i, entry in ipairs(UIManager._window_stack or {}) do
                                if entry and entry.widget == container then in_stack = true break end
                            end
                            autotest_mark(string.format(
                                "flow=home_btn_toolbar_menu_nofm shown=%s in_stack=%s has_menu=%s",
                                tostring(container ~= nil), tostring(in_stack), tostring(menu ~= nil)))
                            pcall(function() menu:onCloseFileManagerMenu() end)
                        end)
                    end)
                end)
            end)
        elseif flow == "home_more_plugin" then
            -- 现场：退出书籍回首页 → 更多 → 插件管理。
            UIManager:scheduleIn(16, function()
                SHARED.services.toolbar_ui.showMiuiToolbar(self)
                UIManager:scheduleIn(1.5, function()
                    local stack = UIManager._window_stack or {}
                    local tb = nil
                    for i = #stack, 1, -1 do
                        local w = stack[i] and stack[i].widget
                        if w and (w.name == "xread_reader_toolbar" or w._xread_transient) then
                            tb = w
                            break
                        end
                    end
                    local cb = tb and tb.opts and tb.opts.header and tb.opts.header.home_callback
                    if type(cb) == "function" and tb._activate then
                        tb:_activate(cb, "首页", true)
                    else
                        SHARED.services.reader_close.closeBookToHome(self, true)
                    end
                    autotest_mark("flow=home_more_plugin returned")
                    UIManager:scheduleIn(8, function()
                        SHARED.services.menu_entries.showMorePanel(self)
                        UIManager:scheduleIn(1, function()
                            self._last_home_menu = nil
                            SHARED.services.home.openReaderMenuFromHome(self)
                            autotest_mark("flow=home_more_plugin invoked")
                            UIManager:scheduleIn(3, function()
                                local menu = self._last_home_menu
                                local container = menu and menu.menu_container
                                local in_stack = false
                                for _i, entry in ipairs(UIManager._window_stack or {}) do
                                    if entry and entry.widget == container then in_stack = true break end
                                end
                                autotest_mark(string.format(
                                    "flow=home_more_plugin shown=%s in_stack=%s has_menu=%s",
                                    tostring(container ~= nil), tostring(in_stack), tostring(menu ~= nil)))
                                pcall(function() menu:onCloseFileManagerMenu() end)
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "home_btn" then
            -- 验收：正文工具栏「首页」按钮（closeBookToHome），而不是原生文件管理器。
            -- 0.6.217：走 direct 分支，等价于工具栏直返（冻结上屏→建首页→关 ReaderUI）。
            UIManager:scheduleIn(16, function()
                SHARED.services.reader_close.closeBookToHome(self, true)
                autotest_mark("flow=home_btn done")
            end)
        elseif flow == "shelf_btn_toolbar" then
            -- 验收：正文工具栏「书架」返回后稳定停在书架，不被启动目标再次拉回首页。
            UIManager:scheduleIn(16, function()
                SHARED.services.toolbar_ui.showMiuiToolbar(self)
                UIManager:scheduleIn(1.5, function()
                    local stack = UIManager._window_stack or {}
                    local tb = nil
                    for i = #stack, 1, -1 do
                        local w = stack[i] and stack[i].widget
                        if w and (w.name == "xread_reader_toolbar" or w._xread_transient) then
                            tb = w
                            break
                        end
                    end
                    local act = nil
                    if tb and tb.opts and type(tb.opts.actions) == "table" then
                        for _, a in ipairs(tb.opts.actions) do
                            if a.label == "书架" then act = a; break end
                        end
                    end
                    if act and type(act.callback) == "function" and tb._activate then
                        tb:_activate(act.callback, act.label, act.direct)
                    else
                        Plog.dlogw("autotest", "shelf_btn_toolbar fallback")
                        SHARED.services.reader_close.closeBookToShelf(self)
                    end
                    autotest_mark("flow=shelf_btn_toolbar done")
                end)
            end)
        elseif flow == "night_global_base" then
            -- 0.7.87：① 首页「夜晚」全局生效并压过旧书级覆盖，正文按钮只改当前书；
            -- ② closeBookToHome 后 FileManager.instance 常驻首页下方，Screensaver 能拿到 UI。
            UIManager:scheduleIn(8, function()
                -- 归位 global=false，并给当前书留下 epoch 匹配的显式书级 false
                if Night.globalNightOn() then Night.toggleNightMode(self) end
                Night.toggleBookNightMode(self)
                Night.toggleBookNightMode(self)
                local pre_global, pre_book = Night.globalNightOn(), Night.bookNightOn(self)
                local saved_book = SHARED and SHARED.session:get("book")
                SHARED.services.reader_close.closeBookToHome(self, true)
                UIManager:scheduleIn(3, function()
                    local FM, ReaderUI, Home = nil, nil, nil
                    pcall(function() FM = require("apps/filemanager/filemanager") end)
                    pcall(function() ReaderUI = require("apps/reader/readerui") end)
                    pcall(function() Home = require("xread.home.home_view") end)
                    local fm_inst = FM and FM.instance or nil
                    local fm_shown = fm_inst and UIManager:isWidgetShown(fm_inst) and true or false
                    local reader_nil = not (ReaderUI and ReaderUI.instance)
                    local home_shown = Home and Home.is_shown and Home.is_shown() or false
                    local ss_ui = nil
                    pcall(function()
                        local SS = require("ui/screensaver")
                        SS:setup()
                        ss_ui = SS.ui
                    end)
                    local ss_ok = ss_ui ~= nil and ss_ui == fm_inst
                    autotest_mark(string.format(
                        "flow=night_global_base home fm=%s fm_shown=%s reader_nil=%s home=%s screensaver_ui=%s pre=%s/%s",
                        tostring(fm_inst ~= nil), tostring(fm_shown), tostring(reader_nil),
                        tostring(home_shown), tostring(ss_ok),
                        tostring(pre_global), tostring(pre_book)))
                    local home_night = nil
                    for idx_home, entry in ipairs(SHARED.services.home.buildHomeActions(self)) do
                        if tostring(entry.label) == tostring(_("夜晚")) then
                            home_night = entry.callback
                            break
                        end
                    end
                    if home_night then home_night() end
                    local global_after_home = Night.globalNightOn()
                    autotest_mark("flow=night_global_base toggled global=" .. tostring(global_after_home))
                    UIManager:scheduleIn(2, function()
                        if saved_book then
                            pcall(function() SHARED.services.open_book.openBook(self, saved_book) end)
                        end
                        UIManager:scheduleIn(12, function()
                            local g0 = Night.globalNightOn()
                            local b0 = Night.bookNightOn(self)
                            Night.toggleBookNightMode(self)
                            local g1 = Night.globalNightOn()
                            local b1 = Night.bookNightOn(self)
                            local home_ok = (global_after_home == true) and (g0 == true and b0 == true)
                            local local_ok = (b1 == false and g1 == true and g1 == g0)
                            local base_ok = (fm_inst ~= nil) and fm_shown and reader_nil and home_shown and ss_ok
                            local verdict = (pre_global == false and pre_book == false
                                and base_ok and home_ok and local_ok)
                            autotest_mark(string.format(
                                "flow=night_global_base done verdict=%s base=%s home_scope=%s local_scope=%s g=%s b0=%s b1=%s",
                                verdict and "PASS" or "FAIL", tostring(base_ok), tostring(home_ok),
                                tostring(local_ok), tostring(g0), tostring(b0), tostring(b1)))
                        end)
                    end)
                end)
            end)
        elseif flow == "update_spam" then
            -- 验收：连点「检查更新」不应叠出多个确认框
            UIManager:scheduleIn(4, function()
                SHARED.services.update.showAboutPanel(self)
                UIManager:scheduleIn(3, function()
                    for k = 1, 4 do
                        UIManager:scheduleIn(k * 0.3, function()
                            SHARED.services.update.checkForUpdateInteractive(self)
                        end)
                    end
                    autotest_mark("flow=update_spam done")
                end)
            end)
        elseif flow == "confirm_native" then
            -- 验收：原生 ConfirmBox 在夜间模式下的背景是否不透字（对照用）
            UIManager:scheduleIn(6, function()
                UIManager:show(ConfirmBox:new{ text = "native confirm background test", ok_text = "OK" })
                autotest_mark("flow=confirm_native done")
            end)
        elseif flow == "reload" then
            -- 验收：热加载（追加章节后 reload）期间不得露出书架/首页
            UIManager:scheduleIn(16, function()
                hotReload(self.ui, SHARED.session:get("txt_path"))
                autotest_mark("flow=reload done")
            end)
        elseif flow == "defer_probe" then
            -- 0.7.22（P1）运行时验收：直接 openAtChapter 打开一个未缓存章节，
            -- 应走「先开占位页 + 后台预取补正文」（defer_net → placeholder_open → placeholder_fill）。
            local tries = 0
            local stable = 0
            local function wait_ready()
                tries = tries + 1
                local ui = self.ui
                local ok = ui and ui.document and ui.document.file
                    and SHARED.session:get("book") and SHARED.session:get("chapters")
                    and not self._opening_book
                    and not SHARED.tasks:get("doc_switching") and not SHARED.tasks:get("_chapter_turning")
                    and not SHARED.tasks:get("footer_gate")
                    and SHARED.session:get("txt_path") == ui.document.file
                if ok then stable = stable + 1 else stable = 0 end
                -- 必须连续稳定 3 拍（约 1.5s）再发跳章：首次开书的 open_done 收尾回调
                -- 可能晚于 reader_ready，撞上会把新开的占位章按旧开书收尾重置（TC-190）。
                if stable < 3 and tries < 80 then
                    UIManager:scheduleIn(0.5, wait_ready)
                    return
                end
                local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
                if not (book and chapters and #chapters > 0) then
                    autotest_mark("flow=defer_probe skipped no_book")
                    return
                end
                local cur = SHARED.session:get("index") or 1
                local target = nil
                for i = #chapters, cur + 1, -1 do
                    local ch = chapters[i]
                    if not self.chapter_cache:has(book, i, ch and (ch.url or ch.chapterUrl)) then
                        target = i
                        break
                    end
                end
                if not target then
                    autotest_mark("flow=defer_probe skipped all_cached")
                    return
                end
                autotest_mark("flow=defer_probe start cur=" .. tostring(cur)
                    .. " target=" .. tostring(target))
                SHARED.services.open_chapter.openAtChapter(self, book, chapters, target, nil, "start")
                local n = 0
                local function wait_done()
                    n = n + 1
                    local cached = self.chapter_cache:has(book, target,
                        chapters[target] and (chapters[target].url or chapters[target].chapterUrl))
                    local ui_doc = self.ui and self.ui.document and self.ui.document.file
                    local settled = SHARED.session:get("index") == target and cached
                        and not SHARED.tasks:get("doc_switching") and not SHARED.tasks:get("_chapter_turning")
                        and SHARED.session:get("txt_path") == ui_doc
                    if settled or n > 80 then
                        autotest_mark("flow=defer_probe done idx=" .. tostring(SHARED.session:get("index"))
                            .. " target=" .. tostring(target)
                            .. " cached=" .. tostring(cached) .. " tries=" .. tostring(n))
                        return
                    end
                    UIManager:scheduleIn(0.5, wait_done)
                end
                UIManager:scheduleIn(0.5, wait_done)
            end
            UIManager:scheduleIn(1, wait_ready)
        elseif flow == "catalog_jump" then
            -- 验收：目录点章节（目录保持到新文档就绪）
            -- 0.6.288：原来固定 4s 后开目录。XREAD_AUTOTEST_JUMP 指的章要现下正文时，
            -- 4s 时 SHARED.session.txt_path 还没对上 doc.file，showReaderCatalog 会走
            -- 「请从书架打开书籍」的守卫直接 return，接着 jump 看见 _catalog_view 是 nil
            -- 就什么也不做，但 flow 仍然打 done —— 用例拿到的是「没跳过的页脚」（假通过/假失败）。
            -- 现在先轮询到阅读器真的就绪（书、章表、文档路径三者对齐）再开目录。
            local tries = 0
            local stable = 0
            local why = "-"
            local function wait_ready()
                tries = tries + 1
                -- 0.7.24：开书换文档会重建 ReaderUI，flow 闭包里的 self.ui 可能已是被拆除的
                -- 旧实例（document=nil）。与其它 flow 同口径，优先取当前登记的 SHARED.runtime.ui；
                -- 拿到带 document 的实例后同步回 self.ui，后续 showReaderCatalog/jump 才用得上。
                local ui = SHARED.runtime:get("ui") or self.ui
                if ui and ui.document then self.ui = ui end
                -- 0.6.289：还要等首次开书的换文档真正收尾（doc_switching 清空）。
                -- 首页构建提速后，flow 会比「开书收尾」更早走到这里，抢跑会出现
                -- 「正文已换到第 20 章、记账/章表还是第 10 章」的假失败。
                -- 这条 flow 验的是「目录跳章后的页脚一致性」，不是「开书途中抢跳」。
                --
                -- 0.7.20：只判 doc_switching 仍会漏半拍。首次开书收尾的第二次换文档
                -- （reason=start 落到上次读的章）与目录跳章几乎同时发生：那一刻
                -- doc_switching 可能已清、而章级「换章中」标记 _chapter_turning 还在，
                -- 正文换了、记账还停在上一章，撞上就是「跳飞」（停在 _10.html）。
                -- 所以两个静默标记一起等，并要求 txt_path 连续 3 次对齐当前文档。
                local doc_ok = ui and ui.document and ui.document.file
                    and SHARED.session:get("book") and SHARED.session:get("chapters")
                    and not SHARED.tasks:get("doc_switching")
                    and not SHARED.tasks:get("_chapter_turning")
                local path_ok = doc_ok and (SHARED.session:get("txt_path") == ui.document.file)
                local ready = path_ok and true or false
                if not ready then
                    why = string.format("doc=%s book=%s ch=%s ds=%s turn=%s txt=%s",
                        tostring(ui and ui.document and ui.document.file),
                        tostring(SHARED.session:get("book") ~= nil), tostring(SHARED.session:get("chapters") ~= nil),
                        tostring(SHARED.tasks:get("doc_switching")), tostring(SHARED.tasks:get("_chapter_turning")),
                        tostring(SHARED.session:get("txt_path")))
                end
                -- 0.6.289：ready 只代表「此刻状态齐」，不代表「开书收尾已经停下来」。
                -- 连续 3 次（约 1.5s）都齐才算稳。
                if ready then stable = stable + 1 else stable = 0 end
                if stable < 3 and tries < 60 then   -- 最多等 30s
                    UIManager:scheduleIn(0.5, wait_ready)
                    return
                end
                Autotest.log("catalog_jump ready tries=" .. tostring(tries)
                    .. " ready=" .. tostring(ready and true or false)
                    .. " stable=" .. tostring(stable) .. " why=" .. tostring(why))
                SHARED.services.catalog.showReaderCatalog(self)
                UIManager:scheduleIn(2, function()
                    local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
                    local idx = math.min((SHARED.session:get("index") or 1) + 1,
                        chapters and #chapters or 1)
                    -- XREAD_JUMP_TO=章号：跳到指定章（验证漫画远跳只下这一话）
                    local force = tonumber(os.getenv("XREAD_JUMP_TO") or "")
                    if force and force > 0 then idx = force end
                    -- XREAD_JUMP_SAME=1：重跳当前章（验证「同一份文档内只定位不重载」）
                    if os.getenv("XREAD_JUMP_SAME") == "1" then idx = SHARED.session:get("index") or 1 end
                    local view = self._catalog_view
                    if view then
                        SHARED.services.catalog.jumpToChapterFromCatalog(self, view, book, chapters, idx)
                        autotest_mark("flow=catalog_jump jump idx=" .. tostring(idx))
                    else
                        autotest_mark("flow=catalog_jump jump skipped idx=" .. tostring(idx))
                    end
                    autotest_mark("flow=catalog_jump done idx=" .. tostring(idx))
                end)
            end
            UIManager:scheduleIn(1, wait_ready)
        elseif flow == "diag_chapter" then
            -- 诊断：开书位置 / 目录跳章后的章节号、文档范围、TOC 条目数是否一致
            UIManager:scheduleIn(4, function()
                local function dump(tag)
                    local ui = self.ui
                    local footer = ui and ui.view and ui.view.footer
                    local toc = ui and ui.toc and ui.toc.toc
                    local chapters = SHARED.session:get("chapters") or {}
                    local cur = tonumber(SHARED.session:get("index")) or 1
                    local ch = chapters[cur] or {}
                    print(string.format(
                        "[XREAD_DIAG] %s index=%s first=%s last=%s toc=%s page=%s pages=%s total=%s title=%s next=%s",
                        tag, tostring(SHARED.session:get("index")), tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")),
                        tostring(toc and #toc), tostring(footer and footer.pageno),
                        tostring(footer and footer.pages), tostring(#chapters),
                        tostring(ch.title), tostring((chapters[cur + 1] or {}).title)))
                end
                dump("at_open")
                if os.getenv("XREAD_DIAG") == "1" then
                    local cps = SHARED.session:get("chapters") or {}
                    for i = 1, math.min(8, #cps) do
                        print("[XREAD_DIAG] head " .. i .. " = " .. tostring(cps[i] and cps[i].title))
                    end
                    for i = math.max(1, #cps - 2), #cps do
                        print("[XREAD_DIAG] tail " .. i .. " = " .. tostring(cps[i] and cps[i].title))
                    end
                    local function dumpEntry(tag, i)
                        local e = cps[i] or {}
                        local parts = {}
                        for k, v in pairs(e) do
                            parts[#parts + 1] = tostring(k) .. "=" .. tostring(v)
                        end
                        table.sort(parts)
                        print("[XREAD_DIAG] entry " .. tag .. " " .. table.concat(parts, " "))
                    end
                    dumpEntry("1", 1)
                    dumpEntry("2", 2)
                    dumpEntry("3", 3)
                    dumpEntry("cur", tonumber(SHARED.session:get("index")) or 1)
                end
                local nchap = #(SHARED.session:get("chapters") or {})
                local target = tonumber(os.getenv("XREAD_DIAG_JUMP") or "")
                    or math.min(nchap, (tonumber(SHARED.session:get("index")) or 1) + 100)
                if nchap > 0 then target = math.max(1, math.min(nchap, target)) end
                local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
                if book and chapters then
                    SHARED.services.open_chapter.openAtChapter(self, book, chapters, target)
                    UIManager:scheduleIn(8, function()
                        dump("after_jump_" .. tostring(target))
                        autotest_mark("flow=diag_chapter done")
                    end)
                else
                    autotest_mark("flow=diag_chapter done")
                end
            end)
        elseif flow == "title_probe" then
            -- 0.6.185：四项标题一致性验收（数据 / 菜单栏 / 页脚 / 目录当前行）。
            -- 只落日志，由 tests/cases/13_title_consistency.sh 比对，不在运行期断言。
            -- 顺序：数据 → 页脚 → 目录（读完立即关）→ 菜单栏（Modal，放最后开）。
            UIManager:scheduleIn(10, function()
                local ui = SHARED.runtime:get("ui") or self.ui
                local footer = ui and ui.view and ui.view.footer
                local chapters = SHARED.session:get("chapters") or {}
                local idx = tonumber(SHARED.session:get("index")) or 0
                local ch = chapters[idx] or {}
                autotest_mark("title_probe data=" .. tostring(ch.title or ch.name or ""))
                -- 页脚取「已经画在屏上的那串」，比反调生成器更接近用户所见
                local f_txt = ""
                pcall(function() f_txt = tostring(footer and footer.footer_text and footer.footer_text.text or "") end)
                if f_txt == "" then
                    pcall(function()
                        local RF = require("apps/reader/modules/readerfooter")
                        f_txt = RF.textGeneratorMap.book_chapter(footer)
                    end)
                end
                autotest_mark("title_probe footer=" .. tostring(f_txt))
                pcall(function()
                    local d = self.ui and self.ui.document
                    autotest_mark("title_probe pre="
                        .. " switch=" .. tostring(self._switch_overlay ~= nil)
                        .. " doc=" .. tostring(d and d.file or "nil")
                        .. " txt=" .. tostring(SHARED.session:get("txt_path"))
                        .. " catalog=" .. tostring(self._catalog_view ~= nil))
                end)
                -- 跳章会重建 ReaderUI，flow 闭包里的 self 可能是旧实例；SHARED.runtime.plugin 才是当前在屏的那个
                local p = SHARED.runtime:get("plugin") or self
                local ok_open, err = pcall(function() SHARED.services.catalog.showReaderCatalog(p) end)
                if not ok_open then
                    autotest_mark("title_probe catalog_error=" .. tostring(err))
                end
                UIManager:scheduleIn(2, function()
                    local cat = ""
                    local detail = ""
                    pcall(function()
                        local v = p._catalog_view
                        local rows = (v and v._chapter_rows) or {}
                        detail = "view=" .. (v and "yes" or "nil")
                            .. " n=" .. tostring(#rows) .. " idx=" .. tostring(idx)
                        for _, row in ipairs(rows) do
                            if row.is_current
                                or (row.chapter_index and tonumber(row.chapter_index) == idx) then
                                cat = tostring(row.text or "")
                                detail = detail .. " hit=" .. tostring(row.chapter_index)
                                break
                            end
                        end
                        if cat == "" and #rows > 0 then
                            detail = detail .. " first_text=" .. tostring(rows[1].text)
                        end
                    end)
                    autotest_mark("title_probe catalog=" .. cat .. " (" .. detail .. ")")
                    -- 关掉目录再开工具栏：两个都是整屏 Modal，叠着会把下面那层按钮盖住
                    pcall(function()
                        if p._catalog_view then
                            UIManager:close(p._catalog_view)
                            p._catalog_view = nil
                        end
                    end)
                    UIManager:scheduleIn(1.5, function()
                        pcall(function() SHARED.services.toolbar_ui.showMiuiToolbar(p) end)
                        UIManager:scheduleIn(1.5, function()
                            if os.getenv("XREAD_SHOT") == "1" then
                                pcall(function()
                                    local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                                    require("device").screen.bb:writePNG(f)
                                    Autotest.log("shot=" .. f)
                                end)
                            end
                        end)
                    end)
                end)
            end)
        elseif flow == "diag_pages" then
            -- 诊断：翻页跨章时，原生 TOC 标题（底栏）与插件算出的章节号（工具栏）
            -- 是否一致。XREAD_DIAG_PAGES=翻几页（默认 6）。
            UIManager:scheduleIn(5, function()
                local n_max = tonumber(os.getenv("XREAD_DIAG_PAGES") or "") or 6
                local function dump(tag)
                    local ui = self.ui
                    local footer = ui and ui.view and ui.view.footer
                    local toc = ui and ui.toc and ui.toc.toc
                    local native = ""
                    pcall(function()
                        native = ui.toc:getTocTitleByPage(footer and footer.pageno or 1)
                    end)
                    local chapters = SHARED.session:get("chapters") or {}
                    local cur = tonumber(SHARED.session:get("index")) or 1
                    local mine = tostring((chapters[cur] or {}).title or "")
                    print(string.format(
                        "[XREAD_DIAG] %s page=%s pages=%s toc=%s first=%s last=%s index=%s mine=%s native=%s",
                        tag, tostring(footer and footer.pageno), tostring(footer and footer.pages),
                        tostring(toc and #toc), tostring(SHARED.session:get("doc_first")),
                        tostring(SHARED.session:get("doc_last")), tostring(SHARED.session:get("index")),
                        mine, tostring(native)))
                end
                dump("pg0")
                local n = 0
                local step
                step = function()
                    if n >= n_max then
                        autotest_mark("flow=diag_pages done")
                        UIManager:quit()
                        return
                    end
                    n = n + 1
                    local pager = self.ui.paging or self.ui.rolling
                    if pager and pager.onGotoViewRel then
                        pcall(function() pager:onGotoViewRel(1) end)
                    end
                    UIManager:scheduleIn(1.6, function()
                        dump("pg" .. n)
                        step()
                    end)
                end
                step()
            end)
        elseif flow == "diag_exit" then
            -- 诊断：退出书籍回首页后，UI 线程是否被长时间占住（点菜单没反应的根因在此）。
            -- 0.2s 一次心跳，记录 >0.6s 的空档，并每 5s 报一次窗口栈顶。
            UIManager:scheduleIn(6, function()
                local ok_s, socket = pcall(require, "socket")
                local now = (ok_s and socket and socket.gettime) and socket.gettime or os.time
                local t0 = now()
                autotest_mark("exit_begin")
                SHARED.services.reader_close.closeBookToHome(self)
                local last = now()
                local worst, worst_at = 0, 0
                local last_report = -99
                local function watch()
                    local t = now()
                    local gap = t - last
                    local at = t - t0
                    if gap > worst then worst, worst_at = gap, at end
                    if gap > 0.6 then
                        print(string.format("[XREAD_DIAG] stall gap=%.2f at=%.2f", gap, at))
                    end
                    last = t
                    if at - last_report >= 5 then
                        last_report = at
                        local top = UIManager:getTopmostVisibleWidget()
                        local home = self._home_view
                        local depth = 0
                        pcall(function() depth = #UIManager._window_stack end)
                        print(string.format(
                            "[XREAD_DIAG] stack at=%.1f depth=%d top_is_home=%s top_is_fm=%s open_path=%s",
                            at, depth, tostring(home ~= nil and top == home),
                            tostring(top ~= nil and top == self.ui),
                            tostring(SHARED.session:get("open_path"))))
                    end
                    if at > 30 then
                        autotest_mark(string.format("exit_worst=%.2f at=%.2f", worst, worst_at))
                        UIManager:quit()
                        return
                    end
                    UIManager:scheduleIn(0.2, watch)
                end
                UIManager:scheduleIn(0.2, watch)
            end)
        elseif flow == "unit_pageidx" then
            -- 纯逻辑自检：pageChapterIndex 的「页码 → 章节号」在各种文档状态下都要对。
            -- 不依赖真文档/TOC，直接构造假 ui 与假 chapters（覆盖真机反馈的 264/263）。
            UIManager:scheduleIn(3, function()
                local idx_fn = self.pageChapterIndex
                local chapters = {}
                for i = 280, 296 do chapters[i] = { title = "第" .. (i - 1) .. "章 T" .. i } end
                local function fake_ui(pairs_tbl, pageno, pages)
                    local list = {}
                    for _, p in ipairs(pairs_tbl) do
                        list[#list + 1] = { page = p[1], title = p[2] }
                    end
                    local toc = { toc = list }
                    function toc:getTocTitleByPage(pg)
                        local best
                        for _, e in ipairs(list) do
                            if e.page <= pg then best = e.title else break end
                        end
                        return best or ""
                    end
                    return { toc = toc, view = { footer = { pageno = pageno, pages = pages } } }
                end
                local function ch_title(i) return "第" .. (i - 1) .. "章 T" .. i end
                -- 共用：文档 288..290 三章，TOC 三页
                local toc3 = {
                    { 1, ch_title(288) }, { 15, ch_title(289) }, { 30, ch_title(290) },
                }
                local cases = {
                    -- ① 正常：doc_last 与 TOC 一致，第 15 页 = 289
                    { "exact",   fake_ui(toc3, 15, 40), 288, 290, 289 },
                    -- ② 真机 bug：后台补章已追加进文件、doc_last 还没跟上（只记到 288）
                    { "doc_lag", fake_ui(toc3, 15, 40), 288, 288, 289 },
                    -- ③ TOC 是上一份文档的（标题都不在范围内）：必须落在 [288,290]
                    { "stale",   fake_ui({ { 1, "第260章 旧" }, { 9, "第261章 旧" } }, 20, 40),
                      288, 290, nil },
                    -- ④ 完全没有 TOC：按页码比例，第 15/40 页 = 289
                    { "no_toc",  fake_ui({}, 15, 40), 288, 290, 289 },
                    -- ⑤ 同名章：两个 title 相同，取离推算值最近的那个
                    { "dup",     fake_ui({ { 1, ch_title(288) }, { 15, ch_title(289) },
                        { 30, ch_title(289) } }, 31, 40), 288, 290, 290 },
                }
                local out = {}
                for _, c in ipairs(cases) do
                    local got = idx_fn(c[2], c[2].view.footer.pageno, chapters, c[3], c[4])
                    local ok
                    if c[5] then
                        ok = (got == c[5])
                    else
                        ok = (got ~= nil and got >= c[3] and got <= c[4])
                    end
                    out[#out + 1] = string.format("%s=%s%s", c[1], tostring(got),
                        ok and "" or "!FAIL")
                end
                autotest_mark("unit_pageidx " .. table.concat(out, " "))
                UIManager:quit()
            end)
        elseif flow == "comic_probe" then
            -- 诊断：漫画包（CBZ）的「页码 → 第几话」和跨话翻页。
            -- 覆盖真机反馈的三个现象：章内向上翻卡住、翻到上一话/下一话翻不了、
            -- 跳章后目录高亮与页尾页码对不上。
            -- 用法：XREAD_AUTOTEST_BOOK=妖神记 AUTOTEST=open ... comic_probe
            UIManager:scheduleIn(6, function()
                local function dump(tag)
                    -- 注意：跳章会新建 ReaderUI，self.ui 可能还是「触发跳章的那个旧实例」，
                    -- 必须用 SHARED.runtime.ui（onReaderReady 里刷新的当前实例）才看得到新文档。
                    local ui = SHARED.runtime:get("ui") or self.ui
                    local footer = ui and ui.view and ui.view.footer
                    local chapters = SHARED.session:get("chapters") or {}
                    local idx = tonumber(SHARED.session:get("index")) or 0
                    local mine = tostring((chapters[idx] or {}).title or "")
                    local docfile = tostring(ui and ui.document and ui.document.file)
                    local lay = SHARED.session:get("comic_layout")
                    local hit
                    pcall(function()
                        local CL = require("xread.reader.comic_layout")
                        hit = CL.at(lay, footer and footer.pageno or 1)
                    end)
                    -- 页尾实际显示的页码文本（本话内第几页 / 本话共几页）
                    local footer_pp = "?"
                    pcall(function()
                        local RF = require("apps/reader/modules/readerfooter")
                        footer_pp = RF.textGeneratorMap.page_progress(footer)
                    end)
                    Autotest.logf("comic %s page=%s/%s doc=%s..%s index=%s in=%s/%s footer_pp=%s title=%s layout=%s file=%s",
                        tag, tostring(footer and footer.pageno), tostring(footer and footer.pages),
                        tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")), tostring(SHARED.session:get("index")),
                        tostring(hit and hit.in_page), tostring(hit and hit.in_pages),
                        tostring(footer_pp),
                        mine,
                        tostring(SHARED.session:get("comic_layout") and require("xread.reader.comic_layout").describe(SHARED.session:get("comic_layout")) or "nil"),
                        docfile:match("[^/\\]+$") or docfile)
                end
                local function turn(diff, n, done)
                    local i = 0
                    local function step()
                        if i >= n then done(); return end
                        i = i + 1
                        local pager = self.ui.paging or self.ui.rolling
                        if pager and pager.onGotoViewRel then
                            pcall(function() pager:onGotoViewRel(diff) end)
                        end
                        UIManager:scheduleIn(0.8, step)
                    end
                    step()
                end
                dump("t0")
                -- 证据截图：漫画页尾的「本话内页码」和工具栏章节名
                if os.getenv("XREAD_SHOT") == "1" then
                    UIManager:scheduleIn(1.0, function()
                        pcall(function()
                            local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                            require("device").screen.bb:writePNG(f)
                            Autotest.log("shot=" .. f)
                        end)
                    end)
                end
                -- ① 章内往后翻 2 页：章节号必须不变，页码 +2
                turn(1, 2, function()
                    dump("next2")
                    -- ② 回到第一页再往前翻：必须落到上一话（翻页桥 prev 分支）
                    pcall(function()
                        self.ui:handleEvent(Event:new("GotoPage", 1))
                    end)
                    UIManager:scheduleIn(1.2, function()
                        dump("at_first")
                        turn(-1, 1, function()
                            UIManager:scheduleIn(7, function()
                                dump("after_prev")
                                -- ③ 主动触发「读到本批末尾」：应续到下一话而不是跳回第 1 话。
                                -- 用 SHARED.runtime.ui 派发 Event：跳章后 self 可能是旧实例，
                                -- 直接调 self:onEndOfBook() 会因旧 ui 的 document 不匹配而提前返回。
                                local live = SHARED.runtime:get("ui")
                                if live then
                                    pcall(function()
                                        live:handleEvent(Event:new("EndOfBook"))
                                    end)
                                else
                                    pcall(function() self:onEndOfBook() end)
                                end
                                UIManager:scheduleIn(9, function()
                                    dump("after_end")
                                    Autotest.log("comic_probe done")
                                    UIManager:quit()
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "comic_reopen" then
            -- 回归 0.6.139「漫画有时有图、有时一直等也没有图」：
            -- 复现手法——把老版本会写下的「[图 1]…」占位文本塞进章节缓存，
            -- 再清掉运行期漫画标记（等价于重启进程），然后重新 openAtChapter 同一话。
            -- 旧版：缓存里"有正文"→ 跳过漫画判定 → 用 .html 渲染出一屏 [图 N]。
            -- 新版：占位缓存被作废 + 落盘漫画标记 → 依然打开 .cbz。
            UIManager:scheduleIn(8, function()
                local book = SHARED.session:get("book")
                local idx = tonumber(SHARED.session:get("index")) or 1
                local doc0 = tostring(SHARED.runtime:get("ui") and SHARED.runtime:get("ui").document and SHARED.runtime:get("ui").document.file)
                local path = self.chapter_cache:pathFor(book, idx)
                local dir = path:match("^(.*)/[^/]+$")
                if dir then pcall(function() util.makePath(dir) end) end
                local f = io.open(path, "w")
                if f then f:write("[图 1]\n[图 2]\n[图 3]\n"); f:close() end
                Autotest.logf("comic_reopen t0 doc=%s is_comic=%s poison=%s has=%s",
                    (doc0:match("[^/\\]+$") or doc0), tostring(SHARED.session:get("is_comic")),
                    path, tostring(self.chapter_cache:has(book, idx)))
SHARED.session:set("is_comic", nil); SHARED.session:set("comic_layout", nil)   -- 模拟重启进程
                pcall(function() SHARED.services.open_chapter.openAtChapter(self, book, SHARED.session:get("chapters"), idx, nil) end)
                UIManager:scheduleIn(10, function()
                    local ui = SHARED.runtime:get("ui") or self.ui
                    local doc = tostring(ui and ui.document and ui.document.file)
                    local rec = self.chapter_cache:get(book, idx)   -- 新版命中坏缓存会顺手删
                    Autotest.logf("comic_reopen t1 doc=%s is_comic=%s poison_file=%s body_len=%s",
                        (doc:match("[^/\\]+$") or doc), tostring(SHARED.session:get("is_comic")),
                        tostring(lfs.attributes(path, "mode")), tostring(rec and #rec))
                    Autotest.log("comic_reopen done")
                    UIManager:quit()
                end)
            end)
        elseif flow == "font_pref" then
            -- 回归 0.6.139「改字号后往前翻回老章节字还是原来的」：
            -- 选 26 号 → 跳到下一章（新文档）→ 再跳回来（已开过的文档），两处都应是 26。
            local function run_font_pref()
                local Screen = require("device").screen
                local function fs()
                    local ui = SHARED.runtime:get("ui") or self.ui
                    local v
                    pcall(function()
                        v = ui and ui.font and ui.font.configurable and ui.font.configurable.font_size
                    end)
                    local doc = tostring(ui and ui.document and ui.document.file)
                    return tostring(v), (doc:match("[^/\\]+$") or doc)
                end
                local function pref()
                    local f = require("xread.core.shared").services.font; return f and tostring(f.fontSizePref(self)) or "n/a"
                end
                local idx = tonumber(SHARED.session:get("index")) or 1
                local v0, d0 = fs()
                Autotest.logf("font t0 size=%s pref=%s file=%s", v0, pref(), d0)
                -- 等价于「正文设置 → 字号」里选 26
                pcall(function()
                    local ui = SHARED.runtime:get("ui") or self.ui
                    ui.font.configurable.font_size = 26
                    ui.document:setFontSize(Screen:scaleBySize(26))
                    local f = require("xread.core.shared").services.font; if f then f.rememberFontSize(self, 26) end
                end)
                Autotest.logf("font t1 size=%s pref=%s", (fs()), pref())
                pcall(function() SHARED.services.reading_ops.jumpToChapter(self, idx + 1) end)
                UIManager:scheduleIn(9, function()
                    local v2, d2 = fs()
                    Autotest.logf("font t2_next size=%s pref=%s file=%s", v2, pref(), d2)
                    pcall(function() SHARED.services.reading_ops.jumpToChapter(self, idx) end)
                    UIManager:scheduleIn(9, function()
                        local v3, d3 = fs()
                        Autotest.logf("font t3_back size=%s pref=%s file=%s", v3, pref(), d3)
                        Autotest.log("font_pref done")
                        UIManager:quit()
                    end)
                end)
            end
            local t_wait = os.time()
            local function wait_ready()
                local ui = SHARED.runtime:get("ui") or self.ui
                local doc = tostring(ui and ui.document and ui.document.file or "")
                local txt = tostring(SHARED.session:get("txt_path") or "")
                local want = tonumber(os.getenv("XREAD_AUTOTEST_JUMP") or "") or 0
                local idx = tonumber(SHARED.session:get("index")) or 0
                local lock = SHARED.tasks:get("_comic_land_lock")
                local busy = SHARED.tasks:get("_chapter_turning")
                    or self._open_chapter_inflight or self._chapter_switch_token
                    or (lock and not lock.settled)
                if (want <= 0 or idx == want) and not busy and txt ~= "" and doc == txt then
                    UIManager:scheduleIn(0.8, run_font_pref)
                    return
                end
                if os.time() - t_wait > 30 then
                    Autotest.logf("font_pref wait_timeout idx=%d want=%d doc=%s txt=%s", idx, want, doc, txt)
                    UIManager:scheduleIn(0.3, run_font_pref)
                    return
                end
                UIManager:scheduleIn(0.3, wait_ready)
            end
            UIManager:scheduleIn(1, wait_ready)
        elseif flow == "account_badpw" then
            -- 回归 0.6.139：账号管理里改错密码/账号都必须有且只有一条简明提示。
            -- XREAD_BADPW_MODE=password|user 决定改错哪一项。
            UIManager:scheduleIn(5, function()
                local old_u = SHARED.services.settings_log.getSetting(self, "username", "")
                local old_p = SHARED.services.settings_log.getSetting(self, "password", "")
                local old_a = SHARED.services.settings_log.getSetting(self, "address", "")
                local mode = os.getenv("XREAD_BADPW_MODE") or "password"
                local stamp = tostring(os.time())
                if mode == "user" then
                    SHARED.services.settings_log.saveSetting(self, "username", "no-such-user-" .. stamp)
                else
                    SHARED.services.settings_log.saveSetting(self, "password", "wrong-pass-" .. stamp)
                end
                local before = self._notice_seq or 0
                SHARED.services.backend._syncCredentials(self, old_u, old_p, old_a, false)
                local last
                pcall(function() last = self._last_notice_text end)
                UIManager:scheduleIn(2.5, function()
                    Autotest.logf("badpw mode=%s notices=%d switching=%s last=%s", mode,
                        (self._notice_seq or 0) - before, tostring(self._auth_switching),
                        tostring(last))
                    -- 还原凭据，别把模拟器留在错误账号上
                    SHARED.services.settings_log.saveSetting(self, "username", old_u)
                    SHARED.services.settings_log.saveSetting(self, "password", old_p)
                    self.client.username, self.client.password = old_u, old_p
                    UIManager:scheduleIn(0.5, function()
                        Autotest.log("account_badpw done")
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "panel_stats" then
            UIManager:scheduleIn(4, function()
                SHARED.services.toolbar_ui.showQuickPanel(self)
                UIManager:scheduleIn(2, function()
                    if SHARED.runtime:get("panel") then
                        UIManager:close(SHARED.runtime:get("panel"))
                        SHARED.runtime:set("panel", nil)
                        SHARED.services.reading_ops.showReadingStats(self)
                    end
                    autotest_mark("flow=panel_stats done")
                end)
            end)
        elseif flow == "cache_manage_shot" then
            -- 0.6.153 单例验收：缓存管理面板（分组顺序 + 漫画区文案）
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showCacheManage(self)
                autotest_mark("flow=cache_manage_shot done")
                if os.getenv("XREAD_SHOT") == "1" then
                    UIManager:scheduleIn(1.2, function()
                        pcall(function()
                            local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                            require("device").screen.bb:writePNG(f)
                            Autotest.log("shot=" .. f)
                        end)
                    end)
                end
            end)
        elseif flow == "book_settings_zh" then
            -- 0.6.153 单例验收：点「繁体」后弹窗仍在（不再自动消失）
            UIManager:scheduleIn(4, function()
                SHARED.services.book_settings.showPanel(self)
                autotest_mark("flow=book_settings_zh open")
                UIManager:scheduleIn(1.5, function()
                    local d = self._book_settings_dialog
                    pcall(function()
                        -- 找到「繁体」那格直接触发点击：按 SegItem.key 遍历子控件
                        local function walk(w)
                            if not w then return false end
                            if w.key == "t" and w.onTap then
                                w:onTap()
                                return true
                            end
                            if type(w) == "table" then
                                for i = 1, #w do
                                    if walk(w[i]) then return true end
                                end
                            end
                            return false
                        end
                        local hit = walk(d)
                        Autotest.log("zh_tap hit=" .. tostring(hit))
                    end)
                    UIManager:scheduleIn(1.5, function()
                        Autotest.log("panel_alive=" .. tostring(self._book_settings_dialog ~= nil
                            and self._book_settings_dialog == d))
                        if os.getenv("XREAD_SHOT") == "1" then
                            pcall(function()
                                local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                                require("device").screen.bb:writePNG(f)
                                Autotest.log("shot=" .. f)
                            end)
                        end
                        autotest_mark("flow=book_settings_zh done")
                    end)
                end)
            end)
        elseif flow == "notice_backend_shot" then
            -- 0.6.153 单例验收：后端异常提示卡文案（服务异常 / 请检查后端服务是否正常）
            UIManager:scheduleIn(4, function()
                self._home_soft_down_notified = nil
                SHARED.services.backend.notifyBackendSoftDownOnce(self)
                autotest_mark("flow=notice_backend_shot done")
                if os.getenv("XREAD_SHOT") == "1" then
                    UIManager:scheduleIn(1.2, function()
                        pcall(function()
                            local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                            require("device").screen.bb:writePNG(f)
                            Autotest.log("shot=" .. f)
                        end)
                    end)
                end
            end)
        elseif flow == "chapter_head_shot" then
            -- 0.6.153 单例验收：章首页标题字号（h2 由 1.5em 调到 1.3em）
            UIManager:scheduleIn(6, function()
                pcall(function()
                    local Event = require("ui/event")
                    self.ui:handleEvent(Event:new("GotoPage", 1))
                end)
                UIManager:scheduleIn(2.5, function()
                    autotest_mark("flow=chapter_head_shot done")
                    if os.getenv("XREAD_SHOT") == "1" then
                        pcall(function()
                            local f = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                            require("device").screen.bb:writePNG(f)
                            Autotest.log("shot=" .. f)
                        end)
                    end
                end)
            end)
        elseif flow == "comic_chapter_land_unit" then
            -- 0.6.229：漫画跨话落点运行态验收。
            -- 三话本地 CBZ 夹具（每话 3 页）→ 跳章落章首、回翻落章末、
            -- 换章后残余 ±1 翻页必须被落点锁吞掉；随后正向/反向跨章各走一次。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local LocalUtil = require("xread.core.local_util")
                    local DataStorage = require("datastorage")
                    local ComicCache = require("xread.cache.comic_cache")
                    local dir = require("xread.core.paths").bookDir()
                    pcall(function() require("ffi/util").makePath(dir) end)
                    local book = {
                        name = "漫画翻章夹具", author = "fixture",
                        bookUrl = "fixture://comic-land-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    local chapters = {}
                    for i = 1, 3 do
                        chapters[i] = { title = "第" .. i .. "话 翻章夹具",
                            url = "fixture://land-ch-" .. i }
                    end
                    local stem = LocalUtil.bookCacheStem(book)
                    for i = 1, 3 do
                        local src = os.getenv("XREAD_COMIC_CH" .. i)
                            or ("/tmp/xr_comic_ch" .. i .. ".cbz")
                        local dst = dir .. "/" .. stem .. "_" .. i .. ".cbz"
                        os.execute(string.format("cp %q %q", src, dst))
                        ComicCache.writeMan(dst, {
                            book = book.bookUrl, chapter = chapters[i].url, index = i,
                            pages = 3, total = 3, complete = true, src = "fixture",
                        })
                        ComicCache.markDone(dst, 3)
                    end
                    pcall(function()
                        require("xread.core.local_util").writeComicMark(book, "fixture")
                    end)
                    local out = {}
                    -- 短布局那个阶段以页脚读数为准（pageNo 在 headless 里读到的
                    -- ui.document 可能还是上一份文档的实例）。
                    local use_foot_page = false
                    local function pageNo()
                        if use_foot_page then
                            local key = Trace._diag_page_key
                            local n = type(key) == "string" and tonumber(key:match("^(%d+)"))
                            if n then return n end
                        end
                        local ui = SHARED.runtime:get("ui") or ui_live or (self and self.ui)
                        local doc = ui and ui.document
                        if doc and doc.getCurrentPage then
                            return tonumber(doc:getCurrentPage()) or 0
                        end
                        local p = ui and (ui.paging or ui.rolling)
                        return tonumber(p and p.current_page) or 0
                    end
                    local function record(tag, want_idx, want_page, nxt)
                        local got_idx, got_page = tonumber(SHARED.session:get("index")) or 0, pageNo()
                        out[#out + 1] = string.format("%s idx=%d page=%d want=%d/%d",
                            tag, got_idx, got_page, want_idx, want_page)
                        if got_idx == want_idx and got_page == want_page then
                            nxt()
                        else
                            autotest_mark("comic_chapter_land_unit " .. table.concat(out, " | ")
                                .. " verdict=FAIL")
                            UIManager:quit()
                        end
                    end
                    local function later(tag, want_idx, want_page, nxt)
                        UIManager:scheduleIn(1.6, function()
                            record(tag, want_idx, want_page, nxt)
                        end)
                    end
                    local function laterAt(tag, want_idx, want_page, secs, nxt)
                        UIManager:scheduleIn(secs, function()
                            record(tag, want_idx, want_page, nxt)
                        end)
                    end
                    -- 真机上 SHARED.runtime.ui 恒为 nil；这里用它只做手势派发，随时抓活的实例。
                    local ui_live = nil
                    local function stray(diff)
                        local ui = SHARED.runtime:get("ui") or ui_live or (self and self.ui)
                        local p = ui and (ui.paging or ui.rolling)
                        pcall(function() p:onGotoViewRel(diff) end)
                    end
                    local function finish()
                        autotest_mark("comic_chapter_land_unit " .. table.concat(out, " | ")
                            .. " verdict=PASS")
                        UIManager:quit()
                    end
                    local function phase_toast_dedup()
                        -- 0.6.229：漫画切章卡片去重 —— 同一本书同一话整个会话只提示一次。
                        -- 借 ProgressToast.show 计次：第一次必须弹，第二次必须静默。
                        local shown = 0
                        local orig_show = ProgressToast.show
                        ProgressToast.show = function(...)
                            shown = shown + 1
                            return orig_show(...)
                        end
                        -- 用一条本次会话没开过的话：前面几段的换章可能已经把第 1~3 话的
                        -- 提示记成「已提示过」，拿它测第一次会直接静默，断言没有意义。
                        local tch = {}
                        for i = 1, #chapters do tch[i] = chapters[i] end
                        tch[#tch + 1] = { title = "第4话 提示去重夹具", url = "fixture://land-ch-4" }
                        local tindex = #tch
                        local f1 = SHARED.services.open_chapter._beginChapterSwitch(self, book, tch, tindex)
                        UIManager:scheduleIn(1.6, function()
                            pcall(function() f1() end)
                            local f2 = SHARED.services.open_chapter._beginChapterSwitch(self, book, tch, tindex)
                            UIManager:scheduleIn(1.6, function()
                                pcall(function() f2() end)
                                ProgressToast.show = orig_show
                                out[#out + 1] = string.format("toast_show=%d toast_once=%s",
                                    shown, tostring(shown == 1))
                                finish()
                            end)
                        end)
                    end
                    local phase_lastpage, phase_cache_state

                    -- 页脚读数：直接读插件刚生成的那条诊断键（pageno|out|src），
                    -- 比在 headless 里硬拉 ReaderFooter 更可靠（ui.footer 常常是 nil）。
                    local function footout()
                        local key = Trace._diag_page_key
                        if type(key) ~= "string" then return "nil" end
                        return key:match("|([^|]+)|") or key
                    end

                    phase_lastpage = function()
                        -- 0.6.229（缺陷回归）：服务端布局把第2话记成 2 页，包内其实 3 页。
                        -- 修复前页脚在真正的末页仍显示「2 / 2」，用户以为到底了，再点
                        -- 一下才跳章（真机第22话「两个末页，都是 9 / 9」）。
                        -- 真机上 SHARED.runtime.ui 一直是 nil（插件从没赋值），这里也置空，
                        -- 否则「页脚用自己那份 ui」这条会被测试环境的便利变量掩盖。
                        use_foot_page = true
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 2, function()
                            UIManager:scheduleIn(1.6, function()
                                ui_live = SHARED.runtime:get("ui") or (self and self.ui)
                                SHARED.runtime:set("ui", nil)
                                local cl = SHARED.session:get("comic_layout")
                                if type(cl) == "table" and cl[2] then
                                    cl[2].pages = 2
                                    cl[2].end_page = (cl[2].start_page or 1) + 1
                                end
                                stray(1)
                                UIManager:scheduleIn(0.9, function()
                                    out[#out + 1] = "short_footer=" .. footout()
                                    record("short_p2", 2, 2, function()
                                        stray(1)
                                        UIManager:scheduleIn(0.9, function()
                                            out[#out + 1] = "last_footer=" .. footout()
                                            record("short_p3", 2, 3, function()
                                                SHARED.runtime:set("ui", ui_live)
                                                -- 真末页：+1 交原生不一定发 EndOfBook，显式打一发
                                                stray(1)
                                                UIManager:scheduleIn(1.2, function()
                                                    local rui = SHARED.runtime:get("ui") or ui_live
                                                    if rui then
                                                        rui:handleEvent(Event:new("EndOfBook"))
                                                    end
                                                end)
                                                laterAt("short_cross", 3, 1, 3.0, phase_cache_state)
                                            end)
                                        end)
                                    end)
                                end)
                            end)
                        end, "start")
                    end

                    phase_cache_state = function()
                        use_foot_page = false
                        -- 漫画目录三档：已缓存 / 下载中 / 在读。这里只验状态函数本身。
                        local st2, st3 = "err", "err"
                        pcall(function()
                            st2 = SHARED.services.catalog.chapterCacheState(self, book, 2, chapters) or "nil"
                            st3 = SHARED.services.catalog.chapterCacheState(self, book, 3, chapters) or "nil"
                        end)
                        out[#out + 1] = "cache_state=2:" .. tostring(st2) .. ",3:" .. tostring(st3)
                        record("cache_state", 3, 1, phase_toast_dedup)
                    end

                    local function phase_catalog()
                        -- 0.6.229（新增覆盖）：目录点第3话 = 真机「跳章后不是章内第一页」的入口。
                        -- 修复前这条路径不给 land，漫画直接按 doc sidecar 旧页码打开
                        -- （真机日志 20:02:37：点第8话落 3/17，全程没有 comic_land arm）。
                        -- 为了让 sidecar 里真是「旧页码 3」，先把第3话读到末页再去别的话。
                        -- 落点锁只活 1.2s，采样时刻不可靠，这里直接拦截 _armComicLanding
                        -- 记录「目录跳章那一下到底有没有挂 arm」，用 "-" 标出准备阶段的分界。
                        local arms = {}
                        local function done()
                            out[#out + 1] = "catalog_arms=" .. table.concat(arms, "|")
                            record("catalog_jump", 3, 1, phase_lastpage)
                        end
                        local function watch_lock(tries)
                            local lk = SHARED.tasks:get("_comic_land_lock")
                            if type(lk) == "table" and tonumber(lk.index) == 3 and lk.mode == "start" then
                                arms[#arms + 1] = "3:start"
                                return
                            end
                            if (tonumber(tries) or 0) < 12 then
                                UIManager:scheduleIn(0.15, function() watch_lock((tonumber(tries) or 0) + 1) end)
                            end
                        end
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 3, function()
                            UIManager:scheduleIn(1.6, function()
                                SHARED.services.open_chapter.openAtChapter(self, book, chapters, 2, function()
                                    UIManager:scheduleIn(1.6, function()
                                        arms[#arms + 1] = "-"
                                        local orig_arm = SHARED.services.comic_landing._armComicLanding
                                        SHARED.services.comic_landing._armComicLanding = function(sv, idx, md, ...)
                                            if tonumber(idx) == 3 and md == "start" then arms[#arms + 1] = "3:start" end
                                            return orig_arm(sv, idx, md, ...)
                                        end
                                        SHARED.services.catalog.jumpToChapterFromCatalog(self, nil, book, chapters, 3)
                                        UIManager:scheduleIn(2.4, function()
                                            SHARED.services.comic_landing._armComicLanding = orig_arm
                                            done()
                                        end)
                                    end)
                                end, "start")
                            end)
                        end, "end")
                    end
                    local function phase_inner_back()
                        -- 0.6.229（缺陷回归）：落章末之后锁已释放，继续往前翻必须仍在
                        -- 本话里一页页退（真机 bug：13/13 之后一下就直接跳到上一话页末）。
                        UIManager:scheduleIn(3.4, function()
                            stray(-1)
                            UIManager:scheduleIn(1.2, function()
                                record("inner_back1", 2, 2, function()
                                    stray(-1)
                                    laterAt("inner_back2", 2, 1, 1.2, function()
                                        stray(-1)
                                        laterAt("inner_cross", 1, 3, 1.6, phase_catalog)
                                    end)
                                end)
                            end)
                        end)
                    end
                    local function phase_prev_cross()
                        -- 第3话章首再往前翻：应落到第2话最后一页。
                        stray(-1)
                        later("prev_cross", 2, 3, phase_inner_back)
                    end
                    local function phase_fwd_cross()
                        -- 第2话章首先翻到末页，再走 KOReader 真实章末事件跨到第3话。
                        stray(1)
                        UIManager:scheduleIn(0.15, function()
                            stray(1)
                            UIManager:scheduleIn(0.15, function()
                                local ui = SHARED.runtime:get("ui")
                                pcall(function() ui:handleEvent(Event:new("EndOfBook")) end)
                                -- EndOfBook 到新文档就绪约 1s，落点锁再持续 1.25s；
                                -- 等锁释放后再校验并做反向跨章，避免把测试动作本身吞掉。
                                UIManager:scheduleIn(2.8, function()
                                    record("fwd_cross", 3, 1, phase_prev_cross)
                                end)
                            end)
                        end)
                    end
                    local function phase_end_landing()
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 1, function()
                            laterAt("jump_end", 1, 3, 2.8, function()
                                SHARED.services.open_chapter.openAtChapter(self, book, chapters, 2, function()
                                    UIManager:scheduleIn(1.6, function()
                                        record("open_ch2", 2, 1, phase_fwd_cross)
                                    end)
                                end, "start")
                            end)
                        end, "end")
                    end
                    local function phase_jump3()
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 3, function()
                            later("jump_start3", 3, 1, phase_end_landing)
                        end, "start")
                    end
                    SHARED.services.open_chapter.openAtChapter(self, book, chapters, 1, function()
                        later("jump_start1", 1, 1, phase_jump3)
                    end, "start")
                end)
                if not ok then
                    autotest_mark("comic_chapter_land_unit error=" .. tostring(err) .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)
        elseif flow == "batch5_landing_unit" then
            -- Batch 5：换章落点 GotoPage 次数、settle 刷新与反向翻页放行。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local Repaint = require("xread.uikit.repaint")
                    local ReaderUI = require("apps/reader/readerui")
                    local book = {
                        name = "Batch5落点夹具", author = "fixture",
                        bookUrl = "fixture://batch5-land-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    local chapters = {}
                    for i = 1, 3 do
                        chapters[i] = { title = "第" .. i .. "章 落点夹具", url = "fixture://b5-ch-" .. i }
                    end
                    local para = "Batch5 落点夹具正文，用来撑出多页并验证换章 GotoPage 与 settle 刷新次数。"
                    for i = 1, 3 do
                        local lines = {}
                        for j = 1, 60 do lines[j] = string.format("第%d章第%d段。%s%s", i, j, para, para) end
                        self.chapter_cache:put(book, i, table.concat(lines, "\n"), chapters[i].url)
                    end
                    local out = {}
                    local goto_count = 0
                    local counting = false
                    local orig_handle = ReaderUI.handleEvent
                    ReaderUI.handleEvent = function(ui_self, ev, ...)
                        if counting and ev and ev.handler == "onGotoPage" then goto_count = goto_count + 1 end
                        return orig_handle(ui_self, ev, ...)
                    end
                    local function curUi() return SHARED.runtime:get("ui") or (self and self.ui) end
                    local function pageNo()
                        local ui = curUi()
                        local f = ui and ui.view and ui.view.footer
                        local n = tonumber(f and f.pageno) or 0
                        if n < 1 then
                            local p = ui and (ui.paging or ui.rolling)
                            n = tonumber(p and p.current_page) or 0
                        end
                        return n
                    end
                    local function chapterEnd(idx)
                        local ui = curUi()
                        local toc = ui and ui.toc and ui.toc.toc
                        if type(toc) == "table" then
                            local pat = "^第" .. tostring(idx + 1) .. "章"
                            for _, e in ipairs(toc) do
                                if tostring(e.title or ""):match(pat) then return (tonumber(e.page) or 2) - 1 end
                            end
                        end
                        local f = ui and ui.view and ui.view.footer
                        return tonumber(f and f.pages) or 0
                    end
                    local function settleText()
                        local s1 = Repaint.settle_stats("reader.switch.settle1") or {}
                        local s2 = Repaint.settle_stats("reader.switch.settle2") or {}
                        return string.format("settle1=%s/%s settle2=%s/%s",
                            tostring(s1.fired or 0), tostring(s1.skipped or 0),
                            tostring(s2.fired or 0), tostring(s2.skipped or 0))
                    end
                    local finish_flow
                    local function openPhase(tag, idx, mode, wantEnd, nxt)
                        goto_count = 0
                        counting = true
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, idx, function()
                            UIManager:scheduleIn(1.8, function()
                                counting = false
                                local want = mode == "end" and chapterEnd(idx) or 1
                                local got = pageNo()
                                local okp = (got == want)
                                if wantEnd then okp = okp and got > 1 end
                                out[#out + 1] = string.format("%s idx=%d page=%d want=%d gotos=%d %s ok=%s",
                                    tag, idx, got, want, goto_count, settleText(), tostring(okp))
                                if not okp then finish_flow("FAIL") return end
                                nxt()
                            end)
                        end, mode)
                    end
                    finish_flow = function(verdict)
                        counting = false
                        ReaderUI.handleEvent = orig_handle
                        autotest_mark("batch5_landing_unit " .. table.concat(out, " | ") .. " verdict=" .. verdict)
                        UIManager:quit()
                    end
                    local function step_start()
                        openPhase("ch1_start", 1, "start", false, function()
                            openPhase("ch2_end", 2, "end", true, function()
                                -- 落点达成后用户反向翻页必须正常后退一页，不再被钉回章末。
                                local ui = curUi()
                                local p = ui and (ui.paging or ui.rolling)
                                local before = pageNo()
                                pcall(function() p:onGotoViewRel(-1) end)
                                UIManager:scheduleIn(0.8, function()
                                    local after = pageNo()
                                    local okrev = after == before - 1
                                    out[#out + 1] = string.format("reverse idx=2 before=%d after=%d ok=%s",
                                        before, after, tostring(okrev))
                                    if not okrev then finish_flow("FAIL") return end
                                    openPhase("ch2_start", 2, "start", false, function() finish_flow("PASS") end)
                                end)
                            end)
                        end)
                    end
                    step_start()
                end)
                if not ok then
                    autotest_mark("batch5_landing_unit error=" .. tostring(err) .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)
        elseif flow == "novel_chapter_land_unit" then
            -- 0.6.229：小说跨章落点运行态验收（本地三章文本夹具，全程离线）。
            -- 覆盖五条：跳章落章首 / 跳章落章末 / 章末继续向后翻落下一章第一页 /
            -- 章首向前翻落上一章最后一页 / 文档首屏向前翻（prev_bridge）落上一章最后一页。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local book = {
                        name = "小说翻章夹具", author = "fixture",
                        bookUrl = "fixture://novel-land-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    local chapters = {}
                    for i = 1, 3 do
                        chapters[i] = {
                            title = "第" .. i .. "章 翻章夹具",
                            url = "fixture://novel-land-ch-" .. i,
                        }
                    end
                    local para = "翻章夹具正文，用来把每章撑到多页，验证跨章落点不会停在中间页。"
                    for i = 1, 3 do
                        local lines = {}
                        for j = 1, 60 do
                            lines[j] = string.format("第%d章第%d段。%s%s", i, j, para, para)
                        end
                        self.chapter_cache:put(book, i, table.concat(lines, "\n"), chapters[i].url)
                    end
                    local out = {}
                    local function curUi()
                        return SHARED.runtime:get("ui") or (self and self.ui)
                    end
                    local function pageNo()
                        local ui = curUi()
                        local p = ui and (ui.paging or ui.rolling)
                        local n = tonumber(p and p.current_page)
                        if n and n > 0 then return n end
                        local f = ui and ui.view and ui.view.footer
                        return tonumber(f and f.pageno) or 0
                    end
                    -- 按「第N章」前缀找 TOC 条目：模拟器开着简繁转换，标题可能被转成
                    -- 「翻章夾具」，整串比对会失效。
                    local function tocPage(idx)
                        local ui = curUi()
                        local toc = ui and ui.toc and ui.toc.toc
                        if type(toc) ~= "table" then return 0 end
                        local pat = "^第" .. tostring(idx) .. "章"
                        for _, e in ipairs(toc) do
                            local t = e and tostring(e.title or "")
                            if t ~= "" and t:match(pat) then
                                return tonumber(e.page) or 0
                            end
                        end
                        return 0
                    end
                    local function chapterStart(idx)
                        if not chapters[idx] then return 0 end
                        return tocPage(idx)
                    end
                    local function chapterEnd(idx)
                        local nxt = chapterStart(idx + 1)
                        if nxt > 1 then return nxt - 1 end
                        local ui = curUi()
                        local f = ui and ui.view and ui.view.footer
                        return tonumber(f and f.pages) or 0
                    end
                    local function stray(diff)
                        local ui = curUi()
                        local p = ui and (ui.paging or ui.rolling)
                        pcall(function() p:onGotoViewRel(diff) end)
                    end
                    local function emit(verdict)
                        autotest_mark("novel_chapter_land_unit " .. table.concat(out, " | ")
                            .. " verdict=" .. verdict)
                        UIManager:quit()
                    end
                    local function tocDump()
                        local ui = curUi()
                        local toc = ui and ui.toc and ui.toc.toc
                        if type(toc) ~= "table" then return "tocn=0" end
                        local names = {}
                        for k = 1, math.min(#toc, 4) do
                            names[k] = string.format("%s@%s", tostring(toc[k] and toc[k].title),
                                tostring(toc[k] and toc[k].page))
                        end
                        return string.format("tocn=%d pages=%s [%s]", #toc,
                            tostring(ui and ui.view and ui.view.footer and ui.view.footer.pages),
                            table.concat(names, " / "))
                    end
                    local function check(tag, want_idx, want_page)
                        local got_idx, got_page = tonumber(SHARED.session:get("index")) or 0, pageNo()
                        local hit = (got_idx == want_idx) and (want_page > 0)
                            and (got_page == want_page)
                        local rec = string.format("%s idx=%d page=%d want=%d/%d ok=%d",
                            tag, got_idx, got_page, want_idx, want_page, hit and 1 or 0)
                        if not hit then rec = rec .. " " .. tocDump() end
                        out[#out + 1] = rec
                        return hit
                    end
                    local function fail_now(tag)
                        out[#out + 1] = "abort=" .. tostring(tag)
                        emit("FAIL")
                    end

                    local function phase_prev_bridge()
                        -- 文档本身就是从第 2 章开始拼的：首屏再往前翻必须走 prev_bridge。
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 2, function()
                            UIManager:scheduleIn(2.2, function()
                                if not check("jump_start2", 2, chapterStart(2)) then
                                    return fail_now("jump_start2")
                                end
                                stray(-1)
                                UIManager:scheduleIn(5.2, function()
                                    if not check("prev_bridge", 1, chapterEnd(1)) then
                                        return fail_now("prev_bridge")
                                    end
                                    emit("PASS")
                                end)
                            end)
                        end, "start")
                    end

                    local function phase_back_cross()
                        -- 第 3 章章首往前翻：应落到第 2 章最后一页。
                        stray(-1)
                        UIManager:scheduleIn(2.2, function()
                            if not check("back_cross", 2, chapterEnd(2)) then
                                return fail_now("back_cross")
                            end
                            phase_prev_bridge()
                        end)
                    end

                    local function phase_fwd_cross()
                        -- 第 2 章章末继续往后翻：应落到第 3 章第一页（不能停在中间页）。
                        stray(1)
                        UIManager:scheduleIn(2.2, function()
                            if not check("fwd_cross", 3, chapterStart(3)) then
                                return fail_now("fwd_cross")
                            end
                            phase_back_cross()
                        end)
                    end

                    local function phase_jump_end()
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 2, function()
                            UIManager:scheduleIn(2.2, function()
                                local want = chapterEnd(2)
                                if want < 2 then return fail_now("ch2_too_short") end
                                if not check("jump_end2", 2, want) then
                                    return fail_now("jump_end2")
                                end
                                phase_fwd_cross()
                            end)
                        end, "end")
                    end

                    SHARED.services.open_chapter.openAtChapter(self, book, chapters, 1, function()
                        UIManager:scheduleIn(2.2, function()
                            if not check("jump_start1", 1, chapterStart(1)) then
                                return fail_now("jump_start1")
                            end
                            phase_jump_end()
                        end)
                    end, "start")
                end)
                if not ok then
                    autotest_mark("novel_chapter_land_unit error=" .. tostring(err)
                        .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)
        elseif flow == "novel_paging_sweep_unit" then
            -- 0.6.229：小说分页全量验收（离线 8 章夹具，每章 30 段）。
            -- 夹具把 max_chapters 临时压到 1（窗口 = 本批 4 章），好让整本书真的分成
            -- 两个文档：doc1 = 第1~4章，doc2 = 第5~8章 —— 只有这样才能测到「跨文档」。
            -- A 章内+跨章正向全量：第1章第1页 -> doc1 末页，逐页校验页序 +1、正文连续；
            -- B 跨文档正向：末页再翻一次走 EndOfBook，落点必须是下一章第 1 段；
            -- C 章内前后镜像：doc2 落点 -> 前进 3 页 -> 倒回第 1 页，页序必须是正走的镜像；
            -- D 跨文档反向：doc2 第 1 页再往前翻，必须落上一章最后一段；
            -- E 跳章落第一页后前后翻：跳第3章 -> 章首，+1 下一页，-1 回原页，再 -1 -> 第2章末段。
            -- 每页都取正文抽「第N章第M段」记号：页序必须连续，段落号单调、不重不漏
            -- （只允许 1 段因跨页断开而跳一号）—— 这就是正文内容连续性的硬约束。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local NCH, NPARA = 8, 30
                    local orig_mc = SHARED.services.settings_log.getSetting(self, "max_chapters", "3")
                    SHARED.services.settings_log.saveSetting(self, "max_chapters", "1")
                    local book = {
                        name = "小说分页夹具", author = "fixture",
                        bookUrl = "fixture://novel-sweep-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    local chapters = {}
                    for i2 = 1, NCH do
                        chapters[i2] = {
                            title = "第" .. i2 .. "章 分页夹具",
                            url = "fixture://sweep-ch-" .. i2,
                        }
                    end
                    for i2 = 1, NCH do
                        local lines = {}
                        for j2 = 1, NPARA do
                            lines[j2] = string.format("第%d章第%d段。%s", i2, j2,
                                "分页连续性夹具正文，用来把本章撑成多页并保证每段只占一两行。")
                        end
                        self.chapter_cache:put(book, i2, table.concat(lines, "\n"), chapters[i2].url)
                    end

                    local out, fails = {}, {}
                    local function addf(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
                    local function bad(t) fails[#fails + 1] = t end

                    local ui_live = nil
                    local function curUi() return SHARED.runtime:get("ui") or ui_live or (self and self.ui) end
                    local function docOf()
                        local ui = curUi()
                        return ui and ui.document
                    end
                    local function pageNo()
                        local d = docOf()
                        if d and d.getCurrentPage then
                            local n = tonumber(d:getCurrentPage())
                            if n and n > 0 then return n end
                        end
                        local ui = curUi()
                        local pg = ui and (ui.paging or ui.rolling)
                        return tonumber(pg and pg.current_page) or 0
                    end
                    local function docPages()
                        local d = docOf()
                        if d and d.getPageCount then
                            return tonumber(d:getPageCount()) or 0
                        end
                        return 0
                    end
                    local function pageText(pgno)
                        local d = docOf()
                        if not d or not d.getPageXPointer then return "" end
                        local t = ""
                        pcall(function()
                            local xp = d:getPageXPointer(pgno)
                            if not xp then return end
                            local nxt = d:getPageXPointer(pgno + 1)
                            if nxt then
                                t = d:getTextFromXPointers(xp, nxt) or ""
                            else
                                t = d:getTextFromXPointer(xp) or ""
                            end
                        end)
                        return (t or ""):gsub("%s+", "")
                    end
                    local function marks(pgno)
                        local t = pageText(pgno)
                        local list = {}
                        for c, pp in t:gmatch("第(%d+)章第(%d+)段") do
                            local m = { tonumber(c), tonumber(pp) }
                            local lastm = list[#list]
                            if not (lastm and lastm[1] == m[1] and lastm[2] == m[2]) then
                                list[#list + 1] = m
                            end
                        end
                        return list
                    end
                    local function tocStart(i2)
                        local ui = curUi()
                        local toc = ui and ui.toc
                        if toc and not toc.toc and toc.fillToc then
                            pcall(function() toc:fillToc() end)
                        end
                        local t = toc and toc.toc
                        if type(t) ~= "table" then return 0 end
                        local pat = "^第" .. tostring(i2) .. "章"
                        for _, e in ipairs(t) do
                            local title = e and tostring(e.title or "")
                            if title ~= "" and title:match(pat) then
                                return tonumber(e.page) or 0
                            end
                        end
                        return 0
                    end
                    local function turn(d)
                        local ui = curUi()
                        local pg = ui and (ui.paging or ui.rolling)
                        pcall(function() pg:onGotoViewRel(d) end)
                    end
                    local function eob()
                        local ui = curUi()
                        pcall(function() ui:handleEvent(Event:new("EndOfBook")) end)
                    end

                    local function newRec() return { pages = {}, chs = {}, firsts = {}, lasts = {} } end
                    local function waitSettled(wantIdx, cb)
                        local t0 = os.time()
                        local function check()
                            local idx = tonumber(SHARED.session:get("index")) or 0
                            local lock = SHARED.tasks:get("_comic_land_lock")
                            local busy = SHARED.tasks:get("_chapter_turning")
                                or self._open_chapter_inflight or self._chapter_switch_token
                                or (lock and not lock.settled)
                            if (not wantIdx or idx == wantIdx) and not busy then
                                UIManager:scheduleIn(0.4, cb)
                                return
                            end
                            if os.time() - t0 > 30 then
                                addf("wait_timeout idx=%d want=%s", idx, tostring(wantIdx))
                                UIManager:scheduleIn(0.2, cb)
                                return
                            end
                            UIManager:scheduleIn(0.4, check)
                        end
                        check()
                    end
                    local function snap(r)
                        local pgno = pageNo()
                        local ms = marks(pgno)
                        local n = #r.pages + 1
                        r.pages[n] = pgno
                        r.chs[n] = tonumber(SHARED.session:get("index")) or 0
                        r.firsts[n] = ms[1]
                        r.lasts[n] = ms[#ms]
                        return pgno, ms
                    end
                    local function evalSeq(tag, r)
                        local n = #r.pages
                        local okp, okt = true, true
                        for k = 2, n do
                            if r.pages[k] ~= r.pages[k - 1] + 1 then okp = false end
                            if (r.chs[k] or 0) < (r.chs[k - 1] or 0) then okt = false end
                        end
                        local prev
                        for k = 1, n do
                            local f, l = r.firsts[k], r.lasts[k]
                            if f and l then
                                if prev then
                                    local dc = f[1] - prev[1]
                                    if dc == 0 then
                                        local dp = f[2] - prev[2]
                                        if dp < 1 or dp > 2 then okt = false end
                                    elseif dc < 0 then
                                        okt = false
                                    end
                                end
                                prev = l
                            end
                        end
                        addf("%s n=%d p%s..%s c%s..%s okp=%d okt=%d", tag, n,
                            tostring(r.pages[1]), tostring(r.pages[n]),
                            tostring(r.chs[1]), tostring(r.chs[n]),
                            okp and 1 or 0, okt and 1 or 0)
                        if not okp then bad(tag .. ":page_seq") end
                        if not okt then bad(tag .. ":text_break") end
                    end
                    local function revOf(r)
                        local o = newRec()
                        for k = #r.pages, 1, -1 do
                            o.pages[#o.pages + 1] = r.pages[k]
                            o.chs[#o.chs + 1] = r.chs[k]
                            o.firsts[#o.firsts + 1] = r.firsts[k]
                            o.lasts[#o.lasts + 1] = r.lasts[k]
                        end
                        return o
                    end
                    local function samePages(a, b)
                        if #a ~= #b then return false end
                        for k = 1, #a do
                            if a[k] ~= b[k] then return false end
                        end
                        return true
                    end
                    local function emit()
                        pcall(function() SHARED.services.settings_log.saveSetting(self, "max_chapters", tostring(orig_mc)) end)
                        local verdict = (#fails == 0) and "PASS" or "FAIL"
                        if #fails > 0 then
                            out[#out + 1] = "fails=" .. table.concat(fails, ",")
                        end
                        autotest_mark("novel_paging_sweep_unit " .. table.concat(out, " | ")
                            .. " verdict=" .. verdict)
                        UIManager:quit()
                    end
                    local function abortAt(tag)
                        out[#out + 1] = "abort=" .. tostring(tag)
                        emit()
                    end

                    local fwd, back = newRec(), newRec()
                    local lastIdx, nextIdx = 0, 0
                    local phaseA, phaseB, phaseC, phaseD, phaseE

                    -- A：章内 + 跨章正向全量（停在 doc1 末页）
                    phaseA = function()
                        local n = 0
                        local function step()
                            local dp = docPages()
                            if pageNo() >= dp or n >= 80 then
                                addf("A_end p=%d pages=%d steps=%d", pageNo(), dp, n)
                                if n < 2 then return abortAt("A_too_short") end
                                return phaseB()
                            end
                            turn(1)
                            UIManager:scheduleIn(1.0, function()
                                snap(fwd)
                                n = n + 1
                                step()
                            end)
                        end
                        step()
                    end

                    -- B：跨文档正向
                    phaseB = function()
                        evalSeq("A_fwd", fwd)
                        lastIdx = fwd.chs[#fwd.chs] or 0
                        nextIdx = lastIdx + 1
                        if (fwd.chs[1] or 0) == lastIdx then bad("A_no_cross_in_doc") end
                        local lp = fwd.lasts[#fwd.lasts]
                        if not lp or lp[1] ~= lastIdx then bad("A_last_mark") end
                        eob()
                        waitSettled(nextIdx, function()
                            ui_live = self.ui
                            local pgno, ms = snap(back)
                            local f = ms[1]
                            addf("B_cross idx=%d p=%d pages=%d mark=%s", tonumber(SHARED.session:get("index")) or 0,
                                pgno, docPages(), f and string.format("%d:%d", f[1], f[2]) or "-")
                            if (tonumber(SHARED.session:get("index")) or 0) ~= nextIdx then bad("B_cross:chapter") end
                            if not (f and f[1] == nextIdx and f[2] == 1) then bad("B_cross:content") end
                            phaseC()
                        end)
                    end

                    -- C：doc2 前进 3 页再倒回第 1 页（镜像）
                    phaseC = function()
                        local cf, cb = newRec(), newRec()
                        cf.pages[1] = back.pages[#back.pages]
                        cf.chs[1] = back.chs[#back.chs]
                        cf.firsts[1] = back.firsts[#back.firsts]
                        cf.lasts[1] = back.lasts[#back.lasts]
                        local nf = 0
                        local function goBack()
                            local nb = 0
                            local function bstep()
                                snap(cb)
                                nb = nb + 1
                                if pageNo() <= 1 or nb > 20 then
                                    evalSeq("C_fwd", cf)
                                    local rb = revOf(cb)
                                    evalSeq("C_back", rb)
                                    if not samePages(cf.pages, rb.pages) then
                                        bad("C_mirror:pages")
                                    end
                                    return phaseD()
                                end
                                turn(-1)
                                UIManager:scheduleIn(1.0, bstep)
                            end
                            bstep()
                        end
                        local function goFwd()
                            if nf >= 3 then return goBack() end
                            turn(1)
                            UIManager:scheduleIn(1.0, function()
                                snap(cf)
                                nf = nf + 1
                                goFwd()
                            end)
                        end
                        goFwd()
                    end

                    -- D：跨文档反向（doc2 第 1 页再往前翻）
                    phaseD = function()
                        local want = (tonumber(SHARED.session:get("index")) or 0) - 1
                        turn(-1)
                        waitSettled(want, function()
                            ui_live = self.ui
                            local pgno, ms = snap(back)
                            local l = ms[#ms]
                            addf("D_prev_cross idx=%d p=%d mark=%s", tonumber(SHARED.session:get("index")) or 0, pgno,
                                l and string.format("%d:%d", l[1], l[2]) or "-")
                            if (tonumber(SHARED.session:get("index")) or 0) ~= want then bad("D_prev_cross:chapter") end
                            if not (l and l[1] == want and l[2] == NPARA) then
                                bad("D_prev_cross:content")
                            end
                            phaseE()
                        end)
                    end

                    -- E：跳第3章落章首，章内前后翻，再往前跨章
                    phaseE = function()
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 3, function()
                            waitSettled(3, function()
                                ui_live = self.ui
                                local pgno, ms = snap(back)
                                local f = ms[1]
                                addf("E_jump idx=%d p=%d mark=%s toc=%d", tonumber(SHARED.session:get("index")) or 0,
                                    pgno, f and string.format("%d:%d", f[1], f[2]) or "-", tocStart(3))
                                if (tonumber(SHARED.session:get("index")) or 0) ~= 3 then bad("E_jump:chapter") end
                                if not (f and f[1] == 3 and f[2] == 1) then bad("E_jump:content") end
                                turn(1)
                                UIManager:scheduleIn(1.2, function()
                                    local pg2, ms2 = snap(back)
                                    local f2 = ms2[1]
                                    addf("E_fwd idx=%d p=%d mark=%s", tonumber(SHARED.session:get("index")) or 0, pg2,
                                        f2 and string.format("%d:%d", f2[1], f2[2]) or "-")
                                    if pg2 ~= pgno + 1 then bad("E_fwd:page") end
                                    if not (f2 and f2[1] == 3 and f2[2] >= 2) then bad("E_fwd:content") end
                                    turn(-1)
                                    UIManager:scheduleIn(1.2, function()
                                        local pg3, ms3 = snap(back)
                                        local f3 = ms3[1]
                                        addf("E_back idx=%d p=%d mark=%s",
                                            tonumber(SHARED.session:get("index")) or 0, pg3,
                                            f3 and string.format("%d:%d", f3[1], f3[2]) or "-")
                                        if pg3 ~= pgno or (tonumber(SHARED.session:get("index")) or 0) ~= 3 then
                                            bad("E_back:page")
                                        end
                                        if not (f3 and f3[1] == 3) then bad("E_back:content") end
                                        turn(-1)
                                        waitSettled(2, function()
                                            local pg4, ms4 = snap(back)
                                            local l4 = ms4[#ms4]
                                            addf("E_back_cross idx=%d p=%d mark=%s",
                                                tonumber(SHARED.session:get("index")) or 0, pg4,
                                                l4 and string.format("%d:%d", l4[1], l4[2]) or "-")
                                            if (tonumber(SHARED.session:get("index")) or 0) ~= 2 then
                                                bad("E_back_cross:chapter")
                                            end
                                            if not (l4 and l4[1] == 2 and l4[2] == NPARA) then
                                                bad("E_back_cross:content")
                                            end
                                            emit()
                                        end)
                                    end)
                                end)
                            end)
                        end, "start")
                    end

                    SHARED.services.open_chapter.openAtChapter(self, book, chapters, 1, function()
                        UIManager:scheduleIn(3.0, function()
                            ui_live = self.ui
                            local pgno, ms = snap(fwd)
                            local f = ms[1]
                            addf("A_start idx=%d p=%d pages=%d mark=%s toc=%d",
                                tonumber(SHARED.session:get("index")) or 0, pgno, docPages(),
                                f and string.format("%d:%d", f[1], f[2]) or "-", tocStart(1))
                            if (tonumber(SHARED.session:get("index")) or 0) ~= 1 then bad("A_start:chapter") end
                            if not (f and f[1] == 1 and f[2] == 1) then bad("A_start:content") end
                            phaseA()
                        end)
                    end, "start")
                end)
                if not ok then
                    autotest_mark("novel_paging_sweep_unit error=" .. tostring(err)
                        .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)
        elseif flow == "comic_paging_sweep_unit" then
            -- 0.6.229：漫画分页全量验收（三话本地 CBZ，每话 4 页）。
            -- 按「页序 1..4 正向 -> 跨话 -> 每话反向 4..1 -> 跨话回上一话 -> 跳话落第1页前后翻」
            -- 一路走完，每一步都校验（话号, 话内页码, 页脚 n / 4）三者一致：
            -- 页码只能 +1，不许跳页、不许重复，跨话必须正好落在下一话第 1 页 / 上一话第 4 页。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local LocalUtil = require("xread.core.local_util")
                    local DataStorage = require("datastorage")
                    local ComicCache = require("xread.cache.comic_cache")
                    local dir = require("xread.core.paths").bookDir()
                    pcall(function() require("ffi/util").makePath(dir) end)
                    local PER = 4
                    local book = {
                        name = "漫画分页夹具", author = "fixture",
                        bookUrl = "fixture://comic-sweep-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    local chapters = {}
                    for i2 = 1, 3 do
                        chapters[i2] = {
                            title = "第" .. i2 .. "话 分页夹具",
                            url = "fixture://sweep-comic-" .. i2,
                        }
                    end
                    local stem = LocalUtil.bookCacheStem(book)
                    for i2 = 1, 3 do
                        local src = os.getenv("XREAD_SWEEP_CH" .. i2)
                            or ("/tmp/xr_sweep_ch" .. i2 .. ".cbz")
                        local dst = dir .. "/" .. stem .. "_" .. i2 .. ".cbz"
                        os.execute(string.format("cp %q %q", src, dst))
                        ComicCache.writeMan(dst, {
                            book = book.bookUrl, chapter = chapters[i2].url, index = i2,
                            pages = PER, total = PER, complete = true, src = "fixture",
                        })
                        ComicCache.markDone(dst, PER)
                    end
                    pcall(function()
                        require("xread.core.local_util").writeComicMark(book, "fixture")
                    end)

                    local out, fails = {}, {}
                    local function addf(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
                    local function bad(t) fails[#fails + 1] = t end
                    local ui_live = nil
                    local function curUi() return SHARED.runtime:get("ui") or ui_live or (self and self.ui) end
                    local function pageNo()
                        local ui = curUi()
                        local d = ui and ui.document
                        if d and d.getCurrentPage then
                            local n = tonumber(d:getCurrentPage())
                            if n and n > 0 then return n end
                        end
                        local p = ui and (ui.paging or ui.rolling)
                        return tonumber(p and p.current_page) or 0
                    end
                    local function docPages()
                        local ui = curUi()
                        local d = ui and ui.document
                        if d and d.getPageCount then
                            return tonumber(d:getPageCount()) or 0
                        end
                        return 0
                    end
                    local function foot()
                        local key = Trace._diag_page_key
                        if type(key) ~= "string" then return "-" end
                        return key:match("|([^|]+)|") or key
                    end
                    local function turn(d)
                        local ui = curUi()
                        local pg = ui and (ui.paging or ui.rolling)
                        pcall(function() pg:onGotoViewRel(d) end)
                    end
                    local function eob()
                        local ui = curUi()
                        pcall(function() ui:handleEvent(Event:new("EndOfBook")) end)
                    end
                    local function emit()
                        local verdict = (#fails == 0) and "PASS" or "FAIL"
                        if #fails > 0 then
                            out[#out + 1] = "fails=" .. table.concat(fails, ",")
                        end
                        autotest_mark("comic_paging_sweep_unit " .. table.concat(out, " | ")
                            .. " verdict=" .. verdict)
                        UIManager:quit()
                    end

                    local steps = {}
                    local function T(tag, dir2, idx, page, gap)
                        steps[#steps + 1] = { tag = tag, dir = dir2, idx = idx, page = page, gap = gap }
                    end
                    local function E(tag, idx, page)
                        steps[#steps + 1] = { tag = tag, eob = true, idx = idx, page = page, wait = 3.4 }
                    end
                    -- 第1话：章内正向 1..4
                    T("f_1_2", 1, 1, 2)
                    T("f_1_3", 1, 1, 3)
                    T("f_1_4", 1, 1, 4)
                    -- 跨话正向：末页 -> 第2话第1页
                    E("f_cross12", 2, 1)
                    T("f_2_2", 1, 2, 2)
                    T("f_2_3", 1, 2, 3)
                    T("f_2_4", 1, 2, 4)
                    E("f_cross23", 3, 1)
                    T("f_3_2", 1, 3, 2)
                    T("f_3_3", 1, 3, 3)
                    T("f_3_4", 1, 3, 4)
                    -- 第3话：章内反向 4..1
                    T("b_3_3", -1, 3, 3)
                    T("b_3_2", -1, 3, 2)
                    T("b_3_1", -1, 3, 1)
                    -- 跨话反向：第3话首 -> 第2话末页
                    steps[#steps + 1] = { tag = "b_cross32", dir = -1, idx = 2, page = 4, gap = 2.6 }
                    T("b_2_3", -1, 2, 3)
                    T("b_2_2", -1, 2, 2)
                    T("b_2_1", -1, 2, 1)
                    steps[#steps + 1] = { tag = "b_cross21", dir = -1, idx = 1, page = 4, gap = 2.6 }
                    T("b_1_3", -1, 1, 3)
                    T("b_1_2", -1, 1, 2)
                    T("b_1_1", -1, 1, 1)

                    local phase_jump
                    local si = 0
                    local function runSteps()
                        si = si + 1
                        local s = steps[si]
                        if not s then
                            return phase_jump()
                        end
                        if s.eob then
                            eob()
                        else
                            turn(s.dir)
                        end
                        UIManager:scheduleIn(s.wait or 1.7, function()
                            local pg = pageNo()
                            local ix = tonumber(SHARED.session:get("index")) or 0
                            local ft = foot()
                            addf("%s idx=%d p=%d want=%d/%d foot=%s", s.tag, ix, pg, s.idx, s.page, ft)
                            if ix ~= s.idx then bad(s.tag .. ":chapter") end
                            if pg ~= s.page then bad(s.tag .. ":page") end
                            local want_foot = string.format("%d / %d", pg, PER)
                            if ft ~= want_foot then bad(s.tag .. ":footer") end
                            local dp = docPages()
                            if dp ~= PER then bad(s.tag .. ":doc_pages=" .. tostring(dp)) end
                            if s.gap then
                                UIManager:scheduleIn(s.gap, runSteps)
                            else
                                runSteps()
                            end
                        end)
                    end

                    phase_jump = function()
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 2, function()
                            UIManager:scheduleIn(2.8, function()
                                local pg = pageNo()
                                addf("j_start idx=%d p=%d foot=%s", tonumber(SHARED.session:get("index")) or 0, pg, foot())
                                if (tonumber(SHARED.session:get("index")) or 0) ~= 2 or pg ~= 1 then
                                    bad("j_start")
                                end
                                turn(1)
                                UIManager:scheduleIn(1.7, function()
                                    local p2 = pageNo()
                                    addf("j_fwd idx=%d p=%d foot=%s",
                                        tonumber(SHARED.session:get("index")) or 0, p2, foot())
                                    if p2 ~= 2 or (tonumber(SHARED.session:get("index")) or 0) ~= 2 then
                                        bad("j_fwd")
                                    end
                                    turn(-1)
                                    UIManager:scheduleIn(1.7, function()
                                        local p3 = pageNo()
                                        addf("j_back idx=%d p=%d foot=%s",
                                            tonumber(SHARED.session:get("index")) or 0, p3, foot())
                                        if p3 ~= 1 or (tonumber(SHARED.session:get("index")) or 0) ~= 2 then
                                            bad("j_back")
                                        end
                                        turn(-1)
                                        UIManager:scheduleIn(2.8, function()
                                            local p4 = pageNo()
                                            addf("j_back_cross idx=%d p=%d foot=%s",
                                                tonumber(SHARED.session:get("index")) or 0, p4, foot())
                                            if (tonumber(SHARED.session:get("index")) or 0) ~= 1 or p4 ~= PER then
                                                bad("j_back_cross")
                                            end
                                            emit()
                                        end)
                                    end)
                                end)
                            end)
                        end, "start")
                    end

                    SHARED.services.open_chapter.openAtChapter(self, book, chapters, 1, function()
                        UIManager:scheduleIn(2.8, function()
                            ui_live = self.ui
                            local pg = pageNo()
                            addf("start idx=%d p=%d foot=%s", tonumber(SHARED.session:get("index")) or 0, pg, foot())
                            if (tonumber(SHARED.session:get("index")) or 0) ~= 1 or pg ~= 1 then bad("start") end
                            runSteps()
                        end)
                    end, "start")
                end)
                if not ok then
                    autotest_mark("comic_paging_sweep_unit error=" .. tostring(err)
                        .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)
        elseif flow == "comic_pixel_order_unit" then
            -- 0.6.232：漫画「内容级」连续性。
            -- 页码记账正确不等于画面正确：包内页数不变而顺序被错排时，idx/p/foot 全对，
            -- 只有像素能抓到。夹具每页整页涂一种唯一灰阶（30/80/130/180），翻一页截一张图，
            -- 用例端读截图中心像素并归类，按预期色序比对。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local LocalUtil = require("xread.core.local_util")
                    local DataStorage = require("datastorage")
                    local ComicCache = require("xread.cache.comic_cache")
                    local Screen = require("device").screen
                    local dir = require("xread.core.paths").bookDir()
                    pcall(function() require("ffi/util").makePath(dir) end)
                    local PER = 4
                    local book = {
                        name = "漫画像素夹具", author = "fixture",
                        bookUrl = "fixture://comic-px-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    local chapters = { { title = "第1话 像素夹具", url = "fixture://px-1" } }
                    local stem = LocalUtil.bookCacheStem(book)
                    local src = os.getenv("XREAD_PX_CH1") or "/tmp/xr_px_ch1.cbz"
                    local dst = dir .. "/" .. stem .. "_1.cbz"
                    os.execute(string.format("cp %q %q", src, dst))
                    ComicCache.writeMan(dst, {
                        book = book.bookUrl, chapter = chapters[1].url, index = 1,
                        pages = PER, total = PER, complete = true, src = "fixture",
                    })
                    ComicCache.markDone(dst, PER)
                    pcall(function() LocalUtil.writeComicMark(book, "fixture") end)

                    local ui_live = nil
                    local out, fails = {}, {}
                    local function addf(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
                    local function bad(t) fails[#fails + 1] = t end
                    local function curUi() return SHARED.runtime:get("ui") or ui_live or (self and self.ui) end
                    local function pageNo()
                        local ui = curUi()
                        local d = ui and ui.document
                        if d and d.getCurrentPage then
                            local n = tonumber(d:getCurrentPage())
                            if n and n > 0 then return n end
                        end
                        local pg = ui and (ui.paging or ui.rolling)
                        return tonumber(pg and pg.current_page) or 0
                    end
                    local function turn(d)
                        local ui = curUi()
                        local pg = ui and (ui.paging or ui.rolling)
                        pcall(function() pg:onGotoViewRel(d) end)
                    end
                    local function shot(tag)
                        pcall(function() Screen:shot("/tmp/xr_px_" .. tag .. ".png") end)
                    end
                    local emit
                    emit = function()
                        local verdict = (#fails == 0) and "PASS" or "FAIL"
                        if #fails > 0 then
                            out[#out + 1] = "fails=" .. table.concat(fails, ",")
                        end
                        autotest_mark("comic_pixel_order_unit " .. table.concat(out, " | ")
                            .. " verdict=" .. verdict)
                        UIManager:quit()
                    end

                    local seq = {
                        { tag = "px_1", dir = 0, page = 1 },
                        { tag = "px_2", dir = 1, page = 2 },
                        { tag = "px_3", dir = 1, page = 3 },
                        { tag = "px_4", dir = 1, page = 4 },
                        { tag = "px_b3", dir = -1, page = 3 },
                        { tag = "px_b2", dir = -1, page = 2 },
                        { tag = "px_b1", dir = -1, page = 1 },
                    }
                    local si = 0
                    local run
                    run = function()
                        si = si + 1
                        local s = seq[si]
                        if not s then
                            emit()
                            return
                        end
                        if s.dir ~= 0 then turn(s.dir) end
                        UIManager:scheduleIn(1.8, function()
                            local pg = pageNo()
                            addf("%s p=%d want=%d", s.tag, pg, s.page)
                            if pg ~= s.page then bad(s.tag .. ":page") end
                            shot(s.tag)
                            UIManager:scheduleIn(0.9, run)
                        end)
                    end

                    SHARED.services.open_chapter.openAtChapter(self, book, chapters, 1, function()
                        UIManager:scheduleIn(2.8, function()
                            ui_live = self.ui
                            local pg = pageNo()
                            addf("start p=%d", pg)
                            if pg ~= 1 then bad("start") end
                            shot("px_1")
                            si = 1
                            UIManager:scheduleIn(0.9, run)
                        end)
                    end, "start")
                end)
                if not ok then
                    autotest_mark("comic_pixel_order_unit error=" .. tostring(err)
                        .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)

        elseif flow == "doc_span_unit" then
            -- 0.6.237：账本过期 → 校正生效的行为证据（此前只有静态契约 127）
            -- 夹具一：屏上文档实际含 3..8，账本被写旧成 3..3，期望校正成 3..8
            -- 夹具二：TOC 只覆盖 5..6，期望校正成 5..6（不贪多）
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local Context = require("xread.core.context")
                    local XUtil = require("xread.core.local_util")
                    local out = {}
                    local function addf(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
                    local chapters = {}
                    for i = 1, 8 do
                        chapters[i] = { title = string.format("第%d章 夹具%d", i, i),
                            url = "fixture://span-" .. i }
                    end
                    local function tocOf(a, b)
                        local t = {}
                        for i = a, b do
                            t[#t + 1] = { title = string.format("第%d章 夹具%d", i, i),
                                page = (i - a) * 5 + 1 }
                        end
                        return t
                    end
                    local fake = { document = { file = "/tmp/xr_docspan_fixture.txt" },
                        toc = { toc = tocOf(3, 8) } }
                    SHARED.session:set("txt_path", fake.document.file)
                    SHARED.session:set("chapters", chapters)
                    SHARED.session:set("is_comic", false)
SHARED.session:set("doc_first", 3); SHARED.session:set("doc_last", 3)
                    Context.set_ui(fake)
                    addf("stale=%s..%s", tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")))
                    local f0, l0 = XUtil.docSpanFromToc(fake, chapters)
                    addf("derive=%s..%s", tostring(f0), tostring(l0))
                    SHARED.services.reader_footer._syncDocSpanFromToc(self)
                    addf("span_after=%s..%s", tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")))
                    fake.toc.toc = tocOf(5, 6)
SHARED.session:set("doc_first", 2); SHARED.session:set("doc_last", 2)
                    SHARED.services.reader_footer._syncDocSpanFromToc(self)
                    addf("span_partial=%s..%s", tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")))
                    autotest_mark("doc_span_unit " .. table.concat(out, " | ") .. " verdict=PASS")
                    UIManager:quit()
                end)
                if not ok then
                    autotest_mark("doc_span_unit error=" .. tostring(err) .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)

        elseif flow == "comic_plate_unit" then
            -- 0.6.233：漫画「向前跳章 + 目标话无本地包」不得先亮旧话。
            -- 三段：先开第 3 话（像素基线）→ 单独验加载牌整屏近白 → 向前跳到无包第 1 话，
            -- 在发起跳章的同一轮里查牌是否已上屏（后续下载会阻塞 UI 线程，定时采样不可靠）。
            UIManager:scheduleIn(4, function()
                local ok, err = pcall(function()
                    local LocalUtil = require("xread.core.local_util")
                    local DataStorage = require("datastorage")
                    local ComicCache = require("xread.cache.comic_cache")
                    local ComicPlate = require("xread.reader.comic_plate")
                    local Screen = require("device").screen
                    local dir = require("xread.core.paths").bookDir()
                    pcall(function() require("ffi/util").makePath(dir) end)
                    local out = {}
                    local function addf(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
                    local function shot(tag)
                        pcall(function() Screen:shot("/tmp/xr_plate_" .. tag .. ".png") end)
                    end
                    local emit
                    emit = function()
                        autotest_mark("comic_plate_unit " .. table.concat(out, " | ")
                            .. " verdict=PASS")
                        UIManager:quit()
                    end

                    local book = {
                        name = "漫画跳章加载牌夹具", author = "fixture",
                        bookUrl = "fixture://comic-plate-" .. tostring(os.time()),
                        durChapterIndex = 0,
                    }
                    -- 0.6.234：第 1 条故意让「话名」与数组下标不一致（真实目录里话1/话2
                    -- 拆成两条，下标 314 对应第215话1），用来验证等待提示取的是标题不是下标。
                    local chapters = {}
                    for i = 1, 3 do
                        chapters[i] = {
                            title = (i == 1) and "第215话1 天运高原"
                                or (i == 3 and "第336话2 收尾" or ("第" .. i .. "话 加载牌夹具")),
                            url = "fixture://plate-ch-" .. i }
                    end
                    local stem = LocalUtil.bookCacheStem(book)
                    for i = 2, 3 do
                        local src = os.getenv("XREAD_PLATE_CH" .. i)
                            or ("/tmp/xr_plate_ch" .. i .. ".cbz")
                        local dst = dir .. "/" .. stem .. "_" .. i .. ".cbz"
                        os.execute(string.format("cp %q %q", src, dst))
                        ComicCache.writeMan(dst, {
                            book = book.bookUrl, chapter = chapters[i].url, index = i,
                            pages = 3, total = 3, complete = true, src = "fixture",
                        })
                        ComicCache.markDone(dst, 3)
                    end
                    pcall(function() os.remove(dir .. "/" .. stem .. "_1.cbz") end)
                    pcall(function() LocalUtil.writeComicMark(book, "fixture") end)

                    local phase_render, phase_jump, phase_open
                    phase_render = function()
                        ComicPlate.show{ key = "unit", title = "正在加载 第3话 加载牌夹具",
                            sub = "fixture" }
                        UIManager:scheduleIn(0.9, function()
                            addf("unit_active=%s", tostring(ComicPlate.is_active()))
                            shot("unit")
                            ComicPlate.close("unit_done")
                            UIManager:scheduleIn(0.5, phase_jump)
                        end)
                    end

                    phase_jump = function()
                        SHARED.services.catalog.jumpToChapterFromCatalog(self, nil, book, chapters, 1)
                        addf("plate_now=%s", tostring(ComicPlate.is_active()))
                        addf("plate_deferred=%s", tostring(not ComicPlate.is_active()))
                        -- 0.8.153：正常跳章不立即上加载牌；超过 2s 仍在加载才显示。
                        UIManager:scheduleIn(2.4, function()
                            addf("plate_delayed=%s", tostring(ComicPlate.is_active()))
                            shot("jump")
                            emit()
                        end)
                    end

                    phase_open = function()
                        -- 0.6.235：位置格取「标题里的编号」，漫画用话号，取不到才退回下标
                        local CV = require("xread.book.catalog_view")
                        addf("pos_comic=%s", CV.posLabel(chapters, 1, 3, true))
                        addf("pos_text=%s", CV.posLabel(
                            { { title = "第420章 归途" }, { title = "第421章 夜" } }, 2, 2, false))
                        SHARED.services.open_chapter.openAtChapter(self, book, chapters, 3, function()
                            UIManager:scheduleIn(2.4, function()
                                addf("open3 p=1")
                                shot("open3")
                                phase_render()
                            end)
                        end, "start")
                    end

                    phase_open()
                end)
                if not ok then
                    autotest_mark("comic_plate_unit error=" .. tostring(err)
                        .. " verdict=FAIL")
                    UIManager:quit()
                end
            end)

        elseif flow == "comic_slow_unit" then
            -- 0.6.204 用例支撑：漫画开书「三个放大器」的时序回归（TC-42/43/44）。
            -- 靠 tests/lib/comic_slow_src.py 造一个每张图固定延迟的慢图源，把
            -- 「一话 12 张图」拖到 ~12s —— 只有下载窗口超过 8s 开书守卫，才会出现
            -- 「下载中又点一次」的第二个 fork 窗口；图 0.1s 下完时任何时序缺陷都不显形。
            -- XREAD_COMIC_MODE: open（冷开计时）/ reclick（第 9 秒再点一次）/ trunc（截断包计数）
            local src = os.getenv("XREAD_COMIC_SRC") or "http://127.0.0.1:7790"
            local cmode = os.getenv("XREAD_COMIC_MODE") or "open"
            UIManager:scheduleIn(4, function()
                local t0 = os.time()
                Err.safe("misc", "test.comic", nil, function()
                    self.client.address = src
                    self.client.accessToken = nil      -- 夹具不校验登录
                end)
                -- 预算/页数改成确定值：模拟器设置里的 15s/10 页会把 12 张图截断，
                -- 那样测的就变成「截断包」而不是「冷开时长」。
                SHARED.services.settings_log.saveSetting(self, "comic_open_budget", "60")
                SHARED.services.settings_log.saveSetting(self, "comic_pages_limit", cmode == "trunc" and "3" or "0")
                local book = {
                    name = "慢速漫画夹具", author = "fixture",
                    -- 带时间戳的 bookUrl：换一个就是一个没下过的新书，绝不会命中残包
                    bookUrl = "fixture://comic-slow-" .. tostring(os.time()),
                    origin = src, durChapterIndex = 0,
                }
                local chapters = { { title = "第1话 慢速夹具", url = "fixture://ch-1" } }
                Autotest.log(string.format("comic_slow_unit start mode=%s src=%s", cmode, src))
                Err.safe("misc", "test.comic", nil, function() SHARED.services.comic_open.downloadAndOpen(self, book, chapters, 1) end)
                if cmode == "reclick" then
                    -- 冷开下载在途时再点同一话（跳过 openAtChapter 的 0.6s 双击去重）：
                    -- 旧版会起第二个 fork 写同一个 .part → rename 失败 → 整话白下。
                    -- 0.7.25 起图片双路并发约 7s 就下完，固定第 9 秒点会落到「已下完」分支；
                    -- 改为轮询到 _comic_open_fork 在途即点，确保真正覆盖 join_inflight 窗口。
                    local tapped2 = false
                    local function tap2_when_inflight()
                        if tapped2 then return end
                        local f = SHARED.tasks:get("_comic_open_fork")
                        if type(f) == "table" and f.pid then
                            tapped2 = true
                            Autotest.log("comic_slow_unit tap2 t=" .. tostring(os.time() - t0))
                            Err.safe("misc", "test.comic", nil, function()
                                SHARED.services.comic_open.downloadAndOpen(self, book, chapters, 1)
                            end)
                            return
                        end
                        if os.time() - t0 < 8 then
                            UIManager:scheduleIn(0.1, tap2_when_inflight)
                        else
                            Autotest.log("comic_slow_unit tap2 missed inflight t="
                                .. tostring(os.time() - t0))
                        end
                    end
                    UIManager:scheduleIn(0.1, tap2_when_inflight)
                end
                -- 0.6.231 夹具修正：只认夹具自己这本书。启动时若自动打开了上一本漫画，
                -- SHARED.session.is_comic/doc_first 会提前满足，flow 会误判 opened 立刻 quit。
                local function fixture_opened()
                    return SHARED.session:get("is_comic") and tonumber(SHARED.session:get("doc_first")) == 1
                        and type(SHARED.session:get("book")) == "table"
                        and tostring(SHARED.session:get("book").bookUrl) == tostring(book.bookUrl)
                end
                local deadline = t0 + 75
                local function poll()
                    if fixture_opened() then
                        local ahead = 0
                        if cmode == "trunc" then
                            Err.safe("misc", "test.comic", nil, function() ahead = require("xread.core.shared").services.bg_cache.countCachedAhead(self, book, chapters, 1) end)
                        end
                        Autotest.log(string.format(
                            "comic_slow_unit opened wait=%ds cached_ahead=%d verdict=PASS",
                            os.time() - t0, ahead))
                        -- 0.6.223：留 4s 让开书后的页脚补画两拍（1.3s/2.6s）真正执行，
                        -- 否则用例一看到 is_comic 就 quit，测不到页脚像素路径。
                        UIManager:scheduleIn(4, function() UIManager:quit() end)
                        return
                    end
                    if os.time() > deadline then
                        Autotest.log(string.format(
                            "comic_slow_unit opened=false wait=%ds verdict=FAIL", os.time() - t0))
                        UIManager:quit()
                        return
                    end
                    UIManager:scheduleIn(0.5, poll)
                end
                UIManager:scheduleIn(0.5, poll)
            end)
        elseif flow == "comic_prefetch_cut" then
            -- 0.6.223：复现「跳章时后台 worker 正在整话预取，旧逻辑干等 90s」。
            -- 步骤：慢图源开第 1 话 → 后台预取第 2 话（整话较慢）→ 2s 后主动跳第 2 话。
            -- 期望：8s 内取消 worker，quick 异步包（3 页）把第 2 话打开，并留下 prefetch_cut。
            local src = os.getenv("XREAD_COMIC_SRC") or "http://127.0.0.1:7790"
            UIManager:scheduleIn(4, function()
                local t0 = os.time()
                Err.safe("misc", "test.comic", nil, function()
                    self.client.address = src
                    self.client.accessToken = nil
                end)
                SHARED.services.settings_log.saveSetting(self, "comic_open_budget", "60")
                SHARED.services.settings_log.saveSetting(self, "comic_pages_limit", "3")
                local book = {
                    name = "预取跳章夹具", author = "fixture",
                    bookUrl = "fixture://comic-prefetch-" .. tostring(os.time()),
                    origin = src, durChapterIndex = 0,
                }
                local chapters = {
                    { title = "第1话 慢速夹具", url = "fixture://ch-1" },
                    -- 夹具的章节校验只认它自己的第1话；第2/3话完全复用同一章对象，
                    -- 只为验证「切包/取消预取」的时序，不校验不同话的图片内容。
                    { title = "第1话 慢速夹具", url = "fixture://ch-1" },
                    { title = "第1话 慢速夹具", url = "fixture://ch-1" },
                }
                Autotest.log("comic_prefetch_cut start src=" .. src)
                Err.safe("misc", "test.comic", nil, function()
                    SHARED.services.comic_open.downloadAndOpen(self, book, chapters, 1)
                end)
                local jumped = false
                -- 0.6.231 夹具修正：只认夹具自己这本书。启动时若自动打开了上一本漫画，
                -- SHARED.session.is_comic/doc_first 会提前满足，flow 会误判 opened 立刻 quit。
                local function fixture_opened()
                    return SHARED.session:get("is_comic") and tonumber(SHARED.session:get("doc_first")) == 1
                        and type(SHARED.session:get("book")) == "table"
                        and tostring(SHARED.session:get("book").bookUrl) == tostring(book.bookUrl)
                end
                local function poll()
                    if fixture_opened() and not jumped then
                        jumped = true
                        Autotest.logf("comic_prefetch_cut first_open wait=%ds", os.time() - t0)
                        UIManager:scheduleIn(2, function()
                            -- 开书链路可能把 client 地址重置回设置里的真后端；重开前再指回夹具。
                            self.client.address = src
                            self.client.accessToken = nil
                            book.origin = src
                            -- 复现「目标话没有包、后台 worker 正在预取别的话」：
                            -- 删掉刚打开的 1 话包和完成标记，再请求同一话。
                            -- 后台 worker 仍在预取 2 话；旧逻辑会等它整话下完，
                            -- 新逻辑 8s 切断并 quick 重下 3 页把 1 话打开。
                            local p = SHARED.session:get("txt_path")
                            Autotest.logf("comic_prefetch_cut reopen index=1 path=%s", tostring(p))
                            if p then
                                os.remove(p)
                                os.remove(p .. ".done")
                                os.remove(p .. ".man")
                            end
                            Err.safe("misc", "test.comic", nil, function()
                                SHARED.services.comic_open.downloadAndOpen(self, book, chapters, 1)
                            end)
                        end)
                    end
                    if jumped and os.time() > t0 + 32 then
                        Autotest.logf("comic_prefetch_cut ended wait=%ds", os.time() - t0)
                        UIManager:scheduleIn(2, function() UIManager:quit() end)
                        return
                    end
                    if os.time() > t0 + 75 then
                        Autotest.logf("comic_prefetch_cut ended=false wait=%ds", os.time() - t0)
                        UIManager:quit()
                        return
                    end
                    UIManager:scheduleIn(0.5, poll)
                end
                UIManager:scheduleIn(0.5, poll)
            end)
        elseif flow == "open_cycle" then
            -- 0.6.260 长数组（开书/关书循环）：同一进程内反复「开书 → 关书」，
            -- 每轮采 Lua 堆（GC 前/后）与 RSS。用于抓「开关书多了堆/内存不回落」。
            local rounds = tonumber(os.getenv("XREAD_CYCLE_ROUNDS") or "12") or 12
            local book = SHARED.session:get("book")
            local r = 0
            local function rss_kb()
                local kb = 0
                local fh = io.open("/proc/self/status")
                if fh then
                    for line in fh:lines() do
                        local v = line:match("^VmRSS:%s*(%d+)")
                        if v then kb = tonumber(v) end
                    end
                    fh:close()
                end
                return kb
            end
            local function sample(tag)
                local peak = math.floor(collectgarbage("count"))
                collectgarbage("collect")
                local live = math.floor(collectgarbage("count"))
                local stack = UIManager._window_stack or {}
                local shelf_n = #(SHARED.runtime:get("books") or SHARED.runtime:get("books") or {})
                local qn = #(UIManager._task_queue or {})
                local infl = 0
                if type(self._cover_inflight) == "table" then
                    for _ in pairs(self._cover_inflight) do infl = infl + 1 end
                end
                Autotest.logf("cycle %s kind=open round=%d lua_kb=%d lua_after_gc=%d rss_kb=%d stack=%d shelf=%d q=%d inflight=%d",
                    tag, r, peak, live, rss_kb(), #stack, shelf_n, qn, infl)
                Autotest.flush()
            end
            local function step()
                if r >= rounds then
                    sample("end")
                    autotest_mark("flow=open_cycle done rounds=" .. tostring(r))
                    UIManager:quit()
                    return
                end
                r = r + 1
                -- 先回首页垫底，再关阅读器：KOReader 在窗口栈空时会直接退出，
                -- 原来「关书后再开」的写法会把整个进程带走（135 首版就是这么挂的）。
                Err.probe("misc", "cycle.home", function() SHARED.services.home.showHome(self, 1) end)
                -- 不再 onClose：关掉唯一 ReaderUI 会让 KOReader 直接退出（135 两版都栽在这）。
                -- 用「首页垫底 → 再开书」模拟用户真实往返，开书链路（目录/正文/文档拼装/
                -- 阅读器 show/页脚门控）每轮都会真正重走一遍，泄漏该露的照样露。
                -- 分段采样：home 段（回首页后）与 open 段（再开书后）分开记，
                -- 用来判断 160KB/轮 的增长是压在首页重建还是开书路径上。
                UIManager:scheduleIn(2, function()
                    sample("home")
                    local b = (os.getenv("XREAD_CYCLE_SKIP_OPEN") == "1") and nil or (book or SHARED.session:get("book"))
                    if b then Err.probe("misc", "cycle.open", function() SHARED.services.open_book.openBook(self, b) end) end
                    UIManager:scheduleIn(6, function()
                        sample("tick")
                        step()
                    end)
                end)
            end
            UIManager:scheduleIn(3, step)
        elseif flow == "xchapter_cycle" then
            -- 0.6.260 长数组（跨话循环）：反复跳到下一章，走 switchDocument 生产路径，
            -- 每轮采内存。用于抓「跨话几十次后堆不回落 / 句柄泄漏」。
            local rounds = tonumber(os.getenv("XREAD_CYCLE_ROUNDS") or "20") or 20
            local r = 0
            local function rss_kb()
                local kb = 0
                local fh = io.open("/proc/self/status")
                if fh then
                    for line in fh:lines() do
                        local v = line:match("^VmRSS:%s*(%d+)")
                        if v then kb = tonumber(v) end
                    end
                    fh:close()
                end
                return kb
            end
            local function sample(tag)
                local peak = math.floor(collectgarbage("count"))
                collectgarbage("collect")
                local live = math.floor(collectgarbage("count"))
                Autotest.logf("cycle %s kind=xchapter round=%d lua_kb=%d lua_after_gc=%d rss_kb=%d idx=%s",
                    tag, r, peak, live, rss_kb(), tostring(SHARED.session:get("index")))
                Autotest.flush()
            end
            local function step()
                local chapters = SHARED.session:get("chapters") or {}
                if r >= rounds or #chapters == 0 then
                    sample("end")
                    autotest_mark("flow=xchapter_cycle done rounds=" .. tostring(r))
                    UIManager:quit()
                    return
                end
                r = r + 1
                local idx = tonumber(SHARED.session:get("index")) or 1
                local target = idx + 1
                if target > #chapters then target = 1 end
                Err.probe("misc", "cycle.jump", function() SHARED.services.reading_ops.jumpToChapter(self, target) end)
                UIManager:scheduleIn(6, function()
                    sample("tick")
                    step()
                end)
            end
            UIManager:scheduleIn(4, step)
        elseif flow == "open_cycle" then
            -- 0.6.260 长数组（开书/关书循环）：同一进程内反复「开书 → 关书」，
            -- 每轮采 Lua 堆（GC 前/后）与 RSS。用于抓「开关书多了堆/内存不回落」。
            local rounds = tonumber(os.getenv("XREAD_CYCLE_ROUNDS") or "12") or 12
            local book = SHARED.session:get("book")
            local r = 0
            local function rss_kb()
                local kb = 0
                local fh = io.open("/proc/self/status")
                if fh then
                    for line in fh:lines() do
                        local v = line:match("^VmRSS:%s*(%d+)")
                        if v then kb = tonumber(v) end
                    end
                    fh:close()
                end
                return kb
            end
            local function sample(tag)
                local peak = math.floor(collectgarbage("count"))
                collectgarbage("collect")
                local live = math.floor(collectgarbage("count"))
                Autotest.logf("cycle %s kind=open round=%d lua_kb=%d lua_after_gc=%d rss_kb=%d",
                    tag, r, peak, live, rss_kb())
                Autotest.flush()
            end
            local function step()
                if r >= rounds then
                    sample("end")
                    autotest_mark("flow=open_cycle done rounds=" .. tostring(r))
                    UIManager:quit()
                    return
                end
                r = r + 1
                Err.probe("misc", "cycle.close", function()
                    local ui = SHARED.runtime:get("ui") or self.ui
                    if ui and ui.onClose then ui:onClose() end
                end)
                UIManager:scheduleIn(2, function()
                    local b = book or SHARED.session:get("book")
                    if b then Err.probe("misc", "cycle.open", function() SHARED.services.open_book.openBook(self, b) end) end
                    UIManager:scheduleIn(5, function()
                        sample("tick")
                        step()
                    end)
                end)
            end
            UIManager:scheduleIn(3, step)
        elseif flow == "xchapter_cycle" then
            -- 0.6.260 长数组（跨话循环）：反复跳到下一章，走 switchDocument 生产路径，
            -- 每轮采内存。用于抓「跨话几十次后堆不回落 / 句柄泄漏」。
            local rounds = tonumber(os.getenv("XREAD_CYCLE_ROUNDS") or "20") or 20
            local r = 0
            local function rss_kb()
                local kb = 0
                local fh = io.open("/proc/self/status")
                if fh then
                    for line in fh:lines() do
                        local v = line:match("^VmRSS:%s*(%d+)")
                        if v then kb = tonumber(v) end
                    end
                    fh:close()
                end
                return kb
            end
            local function sample(tag)
                local peak = math.floor(collectgarbage("count"))
                collectgarbage("collect")
                local live = math.floor(collectgarbage("count"))
                Autotest.logf("cycle %s kind=xchapter round=%d lua_kb=%d lua_after_gc=%d rss_kb=%d idx=%s",
                    tag, r, peak, live, rss_kb(), tostring(SHARED.session:get("index")))
                Autotest.flush()
            end
            local function step()
                local chapters = SHARED.session:get("chapters") or {}
                if r >= rounds or #chapters == 0 then
                    sample("end")
                    autotest_mark("flow=xchapter_cycle done rounds=" .. tostring(r))
                    UIManager:quit()
                    return
                end
                r = r + 1
                local idx = tonumber(SHARED.session:get("index")) or 1
                local target = idx + 1
                if target > #chapters then target = 1 end
                Err.probe("misc", "cycle.jump", function() SHARED.services.reading_ops.jumpToChapter(self, target) end)
                UIManager:scheduleIn(6, function()
                    sample("tick")
                    step()
                end)
            end
            UIManager:scheduleIn(4, step)
        end
        local exit_after = tonumber(os.getenv("XREAD_TEST_EXIT") or "")
        if exit_after and exit_after > 0 then
            UIManager:scheduleIn(exit_after, function()
                if self.ui.document then
                    logger.info("xread test exit book")
                    self.ui:onClose()
                end
            end)
        end
        return true
end

return M
