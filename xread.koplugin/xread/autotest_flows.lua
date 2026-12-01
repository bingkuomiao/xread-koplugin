-- autotest_flows.lua —— 从 main.lua:init 外移的「阅读器内自动演验收注入」块。
-- 原样搬移 365 行；仅 XREAD_AUTOTEST_* 环境变量存在时产生动作，生产环境零副作用。
-- 依赖通过 ctx 显式传入；返回 true 表示调用方应立即 return（与原块末尾 return 等价）。
local M = {}

function M.run(ctx)
    local Autotest = ctx.Autotest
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
        if flow == "panel" then
            UIManager:scheduleIn(4, function()
                self:showQuickPanel()
                autotest_mark("flow=panel done")
            end)
        elseif flow == "catalog" then
            UIManager:scheduleIn(4, function()
                self:showReaderCatalog()
                autotest_mark("flow=catalog done")
            end)
        elseif flow == "settings" then
            UIManager:scheduleIn(4, function()
                self:showSettings()
                autotest_mark("flow=settings done")
            end)
        elseif flow == "cache_none" then
            -- 缓存章节数全部取消（none）时，点「缓存」应先提示去首页设置
            UIManager:scheduleIn(4, function()
                local old = self:getSetting("cache_depth", "50")
                self:saveSetting("cache_depth", "none")
                self:doCacheBook(SHARED.book)
                autotest_mark("flow=cache_none done")
                UIManager:scheduleIn(10, function()
                    self:saveSetting("cache_depth", tostring(old or "50"))
                end)
            end)
        elseif flow == "download_confirm" then
            -- 本地已导出过同一本书：确认框按钮应为「覆盖」
            UIManager:scheduleIn(4, function()
                local p
                pcall(function() p = BookExport:exportPath(SHARED.book) end)
                if p then
                    pcall(function() util.makePath(p:match("^(.*)/[^/]+$") or ".") end)
                    local f = io.open(p, "w")
                    if f then f:write("x") f:close() end
                end
                autotest_mark("flow=download_confirm path=" .. tostring(p))
                self:downloadBookToDevice(SHARED.book)
            end)
        elseif flow == "chapter_sync" then
            -- 正常翻到最后一页（跨章），菜单/底栏章节名应随之更新
            UIManager:scheduleIn(5, function()
                local footer = self.ui and self.ui.view and self.ui.view.footer
                local pages = tonumber(footer and footer.pages) or 1
                pcall(function() self.ui:handleEvent(Event:new("GotoPage", pages)) end)
                UIManager:scheduleIn(2.5, function()
                    local ch = (SHARED.chapters or {})[SHARED.index or 1] or {}
                    autotest_mark("flow=chapter_sync idx=" .. tostring(SHARED.index)
                        .. " last=" .. tostring(SHARED.doc_last)
                        .. " title=" .. tostring(ch.title))
                end)
            end)
        elseif flow == "shelf" then
            UIManager:scheduleIn(6, function()
                self:closeBookToShelf()
                autotest_mark("flow=shelf done")
            end)
        elseif flow == "home" then
            UIManager:scheduleIn(6, function()
                self.ui:onHome()
                autotest_mark("flow=home done")
            end)
        elseif flow == "cache" then
            UIManager:scheduleIn(4, function()
                self:showQuickPanel()
                if SHARED.panel then self:startCacheMore(10) end
                autotest_mark("flow=cache done")
            end)
        elseif flow == "stats" then
            UIManager:scheduleIn(4, function()
                self:showReadingStats()
                autotest_mark("flow=stats done")
            end)
        elseif flow == "more" then
            UIManager:scheduleIn(4, function()
                self:showMorePanel()
                autotest_mark("flow=more done")
            end)
        elseif flow == "more_server" then
            UIManager:scheduleIn(4, function()
                self:showServerManage()
                autotest_mark("flow=more_server done")
            end)
        elseif flow == "more_account" then
            UIManager:scheduleIn(4, function()
                self:showAccountManage()
                autotest_mark("flow=more_account done")
            end)
        elseif flow == "more_shelf" then
            UIManager:scheduleIn(4, function()
                self:showShelfManage()
                autotest_mark("flow=more_shelf done")
            end)
        elseif flow == "more_page" then
            UIManager:scheduleIn(4, function()
                self:showPageManage()
                autotest_mark("flow=more_page done")
            end)
        elseif flow == "more_update" then
            -- 升级管理/周期设置已删除，检查更新统一走「关于本机」
            UIManager:scheduleIn(4, function()
                self:showAboutPanel()
                autotest_mark("flow=more_update done")
            end)
        elseif flow == "more_about" then
            UIManager:scheduleIn(4, function()
                self:showAboutPanel()
                autotest_mark("flow=more_about done")
            end)
        elseif flow == "book_settings" then
            UIManager:scheduleIn(4, function()
                self:showBookSettingsPanel()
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
        elseif flow == "boot_manage" then
            UIManager:scheduleIn(4, function()
                self:showBootManage()
                autotest_mark("flow=boot_manage done")
            end)
        elseif flow == "test_manage" then
            -- 验收：测试管理弹窗（0.6.136 起含「打开进度条」一行）
            UIManager:scheduleIn(4, function()
                self:showTestManage()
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
                            local EP = require("xread.engine_progress")
                            autotest_mark(string.format("tm_switch mode=%s saved=%s",
                                tostring(EP.get_mode()),
                                tostring(self:getSetting("open_progress", ""))))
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
                self:dlog("logcheck", "LCK-normal")
                self:dlogw("logcheck", "LCK-dwarn")
                self:dlogd("logcheck", "LCK-ddebug")
                UIManager:scheduleIn(1, function()
                    local hits = {}
                    local f = io.open(self:debugLogPath(), "r")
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
                        .. " level=" .. tostring(self:debugLogLevel()))
                    UIManager:quit()
                end)
            end)
        elseif flow == "log_switch" then
            -- 验收：在「测试管理」里点级别 → 立刻生效（不重启），且新级别真的按新规则过滤
            UIManager:scheduleIn(4, function()
                self:showTestManage()
                UIManager:scheduleIn(1, function()
                    local ui = self._test_manage_ui
                    local before = tostring(self:debugLogLevel())
                    if not ui then
                        autotest_mark("logswitch N UI")
                        UIManager:quit()
                        return
                    end
                    ui.set_level("debug")          -- 等价于点一下「调试」
                    local after = tostring(self:debugLogLevel())
                    logger.dbg("xread LCK-switch-dbg")   -- 只有 debug 级别才写
                    self:dlogd("logcheck", "LCK-switch-ddebug")
                    UIManager:scheduleIn(1, function()
                        local hit_dbg, hit_dd = 0, 0
                        local f = io.open(self:debugLogPath(), "r")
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
                            tostring(self:getSetting("log_level", ""))))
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
                self:notifyUpdateAvailable()
                autotest_mark("flow=update_notice done")
            end)
        elseif flow == "night_seq" then
            -- 验收：正文夜晚 → 首页夜晚连续切换（首页必须每次都能翻转）
            UIManager:scheduleIn(4, function()
                autotest_mark("flow=night_seq book start")
                self:toggleBookNightMode()
                autotest_mark("flow=night_seq book done")
                UIManager:scheduleIn(2, function()
                    self.ui:onHome()
                    UIManager:scheduleIn(2, function()
                        local home_night = nil
                        for idx, entry in ipairs(self:buildHomeActions()) do
                            if tostring(entry.label) == tostring(_("夜晚")) then
                                home_night = entry.callback
                                break
                            end
                        end
                        if home_night then home_night() end
                        autotest_mark("flow=night_seq home1 done")
                        UIManager:scheduleIn(2, function()
                            local home_night2 = nil
                            for idx2, entry in ipairs(self:buildHomeActions()) do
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
            UIManager:scheduleIn(5, function()
                self:toggleBookNightMode()
                autotest_mark("flow=book_night done")
            end)
        elseif flow == "msgbox" then
            -- 验收：统一提示框样式（白底 + 2px 黑边 + 居中文字）
            UIManager:scheduleIn(4, function()
                self:showBackendIssue{
                    title = _("首页加载失败"),
                    msg = _("暂时取不到书架"),
                    note = _("可以先看本地缓存。"),
                }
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
                self:showLocalBooks()
                autotest_mark("flow=local_books done")
            end)
        elseif flow == "local_back" then
            -- 验收：本地阅读页点「返回」→ 我的首页（而不是露出下面的旧画面）
            UIManager:scheduleIn(4, function()
                self:showLocalBooks()
            end)
            UIManager:scheduleIn(12, function()
                if self._local_back then self._local_back() end
                autotest_mark("flow=local_back done")
            end)
        elseif flow == "soft_down" then
            -- 验收：有缓存首页 + 后端不可达 → 首页照常渲染，居中卡片提示只发一次。
            -- 只在本次进程里覆盖 backendAddress（不写盘、不污染后续用例），
            -- 指向本机 1 端口必然 TCP 失败。
            UIManager:scheduleIn(4, function()
                self.backendAddress = function() return "http://127.0.0.1:1" end
                self._backend_down = nil
                self._home_soft_down_notified = nil
                self._health_ok = nil
                self:closeBookToHome()
                UIManager:scheduleIn(8, function()
                    -- 再调一次：一次性标记应挡住，日志里 soft_backend_down 只应出现一次
                    self:notifyBackendSoftDownOnce()
                    autotest_mark("flow=soft_down done")
                end)
            end)
        elseif flow == "home_btn" then
            -- 验收：正文工具栏「首页」按钮（closeBookToHome），而不是原生文件管理器
            UIManager:scheduleIn(16, function()
                self:closeBookToHome()
                autotest_mark("flow=home_btn done")
            end)
        elseif flow == "update_spam" then
            -- 验收：连点「检查更新」不应叠出多个确认框
            UIManager:scheduleIn(4, function()
                self:showAboutPanel()
                UIManager:scheduleIn(3, function()
                    for k = 1, 4 do
                        UIManager:scheduleIn(k * 0.3, function()
                            self:checkForUpdateInteractive()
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
                hotReload(self.ui, SHARED.txt_path)
                autotest_mark("flow=reload done")
            end)
        elseif flow == "catalog_jump" then
            -- 验收：目录点章节（目录保持到新文档就绪）
            UIManager:scheduleIn(4, function()
                self:showReaderCatalog()
                UIManager:scheduleIn(2, function()
                    local book, chapters = SHARED.book, SHARED.chapters
                    local idx = math.min((SHARED.index or 1) + 1,
                        chapters and #chapters or 1)
                    -- XREAD_JUMP_TO=章号：跳到指定章（验证漫画远跳只下这一话）
                    local force = tonumber(os.getenv("XREAD_JUMP_TO") or "")
                    if force and force > 0 then idx = force end
                    -- XREAD_JUMP_SAME=1：重跳当前章（验证「同一份文档内只定位不重载」）
                    if os.getenv("XREAD_JUMP_SAME") == "1" then idx = SHARED.index or 1 end
                    if self._catalog_view then
                        self:jumpToChapterFromCatalog(self._catalog_view, book, chapters, idx)
                    end
                    autotest_mark("flow=catalog_jump done idx=" .. tostring(idx))
                end)
            end)
        elseif flow == "diag_chapter" then
            -- 诊断：开书位置 / 目录跳章后的章节号、文档范围、TOC 条目数是否一致
            UIManager:scheduleIn(4, function()
                local function dump(tag)
                    local ui = self.ui
                    local footer = ui and ui.view and ui.view.footer
                    local toc = ui and ui.toc and ui.toc.toc
                    local chapters = SHARED.chapters or {}
                    local cur = tonumber(SHARED.index) or 1
                    local ch = chapters[cur] or {}
                    print(string.format(
                        "[XREAD_DIAG] %s index=%s first=%s last=%s toc=%s page=%s pages=%s total=%s title=%s next=%s",
                        tag, tostring(SHARED.index), tostring(SHARED.doc_first), tostring(SHARED.doc_last),
                        tostring(toc and #toc), tostring(footer and footer.pageno),
                        tostring(footer and footer.pages), tostring(#chapters),
                        tostring(ch.title), tostring((chapters[cur + 1] or {}).title)))
                end
                dump("at_open")
                if os.getenv("XREAD_DIAG") == "1" then
                    local cps = SHARED.chapters or {}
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
                    dumpEntry("cur", tonumber(SHARED.index) or 1)
                end
                local nchap = #(SHARED.chapters or {})
                local target = tonumber(os.getenv("XREAD_DIAG_JUMP") or "")
                    or math.min(nchap, (tonumber(SHARED.index) or 1) + 100)
                if nchap > 0 then target = math.max(1, math.min(nchap, target)) end
                local book, chapters = SHARED.book, SHARED.chapters
                if book and chapters then
                    self:openAtChapter(book, chapters, target)
                    UIManager:scheduleIn(8, function()
                        dump("after_jump_" .. tostring(target))
                        autotest_mark("flow=diag_chapter done")
                    end)
                else
                    autotest_mark("flow=diag_chapter done")
                end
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
                    local chapters = SHARED.chapters or {}
                    local cur = tonumber(SHARED.index) or 1
                    local mine = tostring((chapters[cur] or {}).title or "")
                    print(string.format(
                        "[XREAD_DIAG] %s page=%s pages=%s toc=%s first=%s last=%s index=%s mine=%s native=%s",
                        tag, tostring(footer and footer.pageno), tostring(footer and footer.pages),
                        tostring(toc and #toc), tostring(SHARED.doc_first),
                        tostring(SHARED.doc_last), tostring(SHARED.index),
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
                self:closeBookToHome()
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
                            tostring(SHARED.open_path)))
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
                    -- 必须用 SHARED.ui（onReaderReady 里刷新的当前实例）才看得到新文档。
                    local ui = SHARED.ui or self.ui
                    local footer = ui and ui.view and ui.view.footer
                    local chapters = SHARED.chapters or {}
                    local idx = tonumber(SHARED.index) or 0
                    local mine = tostring((chapters[idx] or {}).title or "")
                    local docfile = tostring(ui and ui.document and ui.document.file)
                    local lay = SHARED.comic_layout
                    local hit
                    pcall(function()
                        local CL = require("xread.comic_layout")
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
                        tostring(SHARED.doc_first), tostring(SHARED.doc_last), tostring(SHARED.index),
                        tostring(hit and hit.in_page), tostring(hit and hit.in_pages),
                        tostring(footer_pp),
                        mine,
                        tostring(SHARED.comic_layout and require("xread.comic_layout").describe(SHARED.comic_layout) or "nil"),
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
                                -- 用 SHARED.ui 派发 Event：跳章后 self 可能是旧实例，
                                -- 直接调 self:onEndOfBook() 会因旧 ui 的 document 不匹配而提前返回。
                                local live = SHARED.ui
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
                local book = SHARED.book
                local idx = tonumber(SHARED.index) or 1
                local doc0 = tostring(SHARED.ui and SHARED.ui.document and SHARED.ui.document.file)
                local path = self.chapter_cache:pathFor(book, idx)
                local dir = path:match("^(.*)/[^/]+$")
                if dir then pcall(function() util.makePath(dir) end) end
                local f = io.open(path, "w")
                if f then f:write("[图 1]\n[图 2]\n[图 3]\n"); f:close() end
                Autotest.logf("comic_reopen t0 doc=%s is_comic=%s poison=%s has=%s",
                    (doc0:match("[^/\\]+$") or doc0), tostring(SHARED.is_comic),
                    path, tostring(self.chapter_cache:has(book, idx)))
                SHARED.is_comic, SHARED.comic_layout = nil, nil   -- 模拟重启进程
                pcall(function() self:openAtChapter(book, SHARED.chapters, idx, nil) end)
                UIManager:scheduleIn(10, function()
                    local ui = SHARED.ui or self.ui
                    local doc = tostring(ui and ui.document and ui.document.file)
                    local rec = self.chapter_cache:get(book, idx)   -- 新版命中坏缓存会顺手删
                    Autotest.logf("comic_reopen t1 doc=%s is_comic=%s poison_file=%s body_len=%s",
                        (doc:match("[^/\\]+$") or doc), tostring(SHARED.is_comic),
                        tostring(lfs.attributes(path, "mode")), tostring(rec and #rec))
                    Autotest.log("comic_reopen done")
                    UIManager:quit()
                end)
            end)
        elseif flow == "font_pref" then
            -- 回归 0.6.139「改字号后往前翻回老章节字还是原来的」：
            -- 选 26 号 → 跳到下一章（新文档）→ 再跳回来（已开过的文档），两处都应是 26。
            UIManager:scheduleIn(6, function()
                local Screen = require("device").screen
                local function fs()
                    local ui = SHARED.ui or self.ui
                    local v
                    pcall(function()
                        v = ui and ui.font and ui.font.configurable and ui.font.configurable.font_size
                    end)
                    local doc = tostring(ui and ui.document and ui.document.file)
                    return tostring(v), (doc:match("[^/\\]+$") or doc)
                end
                local function pref()
                    return self.fontSizePref and tostring(self:fontSizePref()) or "n/a"
                end
                local idx = tonumber(SHARED.index) or 1
                local v0, d0 = fs()
                Autotest.logf("font t0 size=%s pref=%s file=%s", v0, pref(), d0)
                -- 等价于「正文设置 → 字号」里选 26
                pcall(function()
                    local ui = SHARED.ui or self.ui
                    ui.font.configurable.font_size = 26
                    ui.document:setFontSize(Screen:scaleBySize(26))
                    if self.rememberFontSize then self:rememberFontSize(26) end
                end)
                Autotest.logf("font t1 size=%s pref=%s", (fs()), pref())
                pcall(function() self:jumpToChapter(idx + 1) end)
                UIManager:scheduleIn(9, function()
                    local v2, d2 = fs()
                    Autotest.logf("font t2_next size=%s pref=%s file=%s", v2, pref(), d2)
                    pcall(function() self:jumpToChapter(idx) end)
                    UIManager:scheduleIn(9, function()
                        local v3, d3 = fs()
                        Autotest.logf("font t3_back size=%s pref=%s file=%s", v3, pref(), d3)
                        Autotest.log("font_pref done")
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "account_badpw" then
            -- 回归 0.6.139：账号管理里改错密码/账号都必须有且只有一条简明提示。
            -- XREAD_BADPW_MODE=password|user 决定改错哪一项。
            UIManager:scheduleIn(5, function()
                local old_u = self:getSetting("username", "")
                local old_p = self:getSetting("password", "")
                local old_a = self:getSetting("address", "")
                local mode = os.getenv("XREAD_BADPW_MODE") or "password"
                local stamp = tostring(os.time())
                if mode == "user" then
                    self:saveSetting("username", "no-such-user-" .. stamp)
                else
                    self:saveSetting("password", "wrong-pass-" .. stamp)
                end
                local before = self._notice_seq or 0
                self:_syncCredentials(old_u, old_p, old_a, false)
                local last
                pcall(function() last = self._last_notice_text end)
                UIManager:scheduleIn(2.5, function()
                    Autotest.logf("badpw mode=%s notices=%d switching=%s last=%s", mode,
                        (self._notice_seq or 0) - before, tostring(self._auth_switching),
                        tostring(last))
                    -- 还原凭据，别把模拟器留在错误账号上
                    self:saveSetting("username", old_u)
                    self:saveSetting("password", old_p)
                    self.client.username, self.client.password = old_u, old_p
                    UIManager:scheduleIn(0.5, function()
                        Autotest.log("account_badpw done")
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "panel_stats" then
            UIManager:scheduleIn(4, function()
                self:showQuickPanel()
                UIManager:scheduleIn(2, function()
                    if SHARED.panel then
                        UIManager:close(SHARED.panel)
                        SHARED.panel = nil
                        self:showReadingStats()
                    end
                    autotest_mark("flow=panel_stats done")
                end)
            end)
        end
        -- 仅验收用：XREAD_TEST_EXIT=秒数，到点自动退出书籍，验证后台缓存是否中断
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
