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
        elseif flow == "shelf_reenter" then
            -- 连续两次进书架（数据不变）：验证书架 view 复用快路径
            UIManager:scheduleIn(4, function()
                self:showHome(1)
                UIManager:scheduleIn(0.5, function()
                    local books = self._shelf_books
                    if books and #books > 0 then
                        self:showMiuiShelfGrid(books, 1, {})
                        self:showMiuiShelfGrid(books, 1, {})
                    end
                    autotest_mark("flow=shelf_reenter done")
                end)
            end)
        elseif flow == "home_reenter" then
            -- 连续两次进首页（中间不改书架数据）：验证 view 复用快路径
            UIManager:scheduleIn(4, function()
                self:showHome(1)
                UIManager:scheduleIn(0.35, function()
                    self:showHome(1)
                    autotest_mark("flow=home_reenter done")
                end)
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
            UIManager:scheduleIn(4, function()
                self:showUpdateManage()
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
                autotest_mark("flow=book_settings done")
            end)
        elseif flow == "boot_manage" then
            UIManager:scheduleIn(4, function()
                self:showBootManage()
                autotest_mark("flow=boot_manage done")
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
                    if self._catalog_view then
                        self:jumpToChapterFromCatalog(self._catalog_view, book, chapters, idx)
                    end
                    autotest_mark("flow=catalog_jump done")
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
