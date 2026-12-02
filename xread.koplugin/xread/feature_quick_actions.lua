-- xread.koplugin/xread/quick_actions.lua
-- 快捷面板（屏幕中间呼出）里的各个动作：换章、换书、目录、缓存、夜间、排版等。
--
-- 从 main.lua 拆出（Batch 2），方法仍挂在同一个 XRead 类上。
local Autotest = require("xread.autotest")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local Screen = require("device").screen
local DeviceListener = require("device/devicelistener")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local MiuiShelf = require("xread.miui.full_shelf_view")
local MiuiHome = require("xread.miui.home_view")
local ReaderToolbar = require("xread.miui.reader_toolbar")
local ReadingStats = require("xread.reading_stats")
local BookExport = require("xread.book_export")
local MessageBox = require("xread.message_box")
local Perf = require("xread.perf")
local ProgressToast = require("xread.progress_toast")
local Repaint = require("xread.miui.repaint")
local XUtil = require("xread.util")
-- 0.6.138：漫画包内「第几页 ↔ 第几话」映射（CBZ 无 TOC，落点/页码全靠它）
local ComicLayout = require("xread.comic_layout")

local M = {}

function M.install(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BG = env.BG
    local stopBg = env.stopBg
    local pageChapterIndex = env.pageChapterIndex
    local chapterTitleAgrees = env.chapterTitleAgrees
    local fileSize = env.fileSize
    local disableEndPopup = env.disableEndPopup
    local restoreEndPopup = env.restoreEndPopup
    local hotReload = env.hotReload

    -- ---------- 面板里各快捷动作 ----------
    -- 本机导出的书：正文「下载」会把整本导出成 EPUB，放在「文档目录/xread」。
    -- 这里扫一遍目录，给「本地阅读」面板用（文件名排序按修改时间倒序）。
    function XRead:listExportedBooks()
        local dir
        local ok = pcall(function() dir = BookExport:exportDir() end)
        if not ok or not dir or dir == "" then return "", {} end
        local files = {}
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if ok_lfs and lfs and lfs.dir then
            local ok_dir, iter, dobj = pcall(lfs.dir, dir)
            if ok_dir and iter then
                for name in iter, dobj do
                    if type(name) == "string" and name:lower():match("%.epub$") then
                        local path = dir .. "/" .. name
                        local size, mtime = 0, 0
                        pcall(function()
                            local attr = lfs.attributes(path)
                            if attr then
                                size = tonumber(attr.size) or 0
                                mtime = tonumber(attr.modification) or 0
                            end
                        end)
                        files[#files + 1] = { name = name, path = path, size = size, mtime = mtime }
                    end
                end
            end
        end
        table.sort(files, function(a, b)
            if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) > (b.mtime or 0) end
            return a.name < b.name
        end)
        return dir, files
    end

    -- after_open：阅读器真正显示后调用（用于关掉本地书架）。
    -- 必须在 showReader 之后、用 nextTick 排队，不能在 on_select 里直接关书架：
    -- KOReader 的 showReaderCoroutine 会 forceRePaint 一帧，若那时书架已关，
    -- 画出来的就是下面的首页 —— 用户看到的「先闪一下首页再进正文」。
    function XRead:openLocalBook(path, after_open)
        if not path or path == "" then
            if after_open then after_open() end
            return
        end
        local ReaderUI = require("apps/reader/readerui")
        local tries = 0
        local function doOpen()
            tries = tries + 1
            if self.ui and self.ui.document then
                -- 已经在阅读器里：直接换文档，不用重建 ReaderUI
                if self.ui.document.file == path then
                    local tf = io.open(path, "a")
                    if tf then tf:close() end
                end
                self.ui:switchDocument(path, true)
                if after_open then after_open() end
                return
            end
            if ReaderUI.instance ~= nil and tries < 20 then
                UIManager:scheduleIn(0.15, doOpen)   -- 旧 ReaderUI 还在拆除，等它收完
                return
            end
            if ReaderUI.instance ~= nil and after_open then
                -- 重试耗尽：旧阅读器一直不拆，此时也别把书架永久留在栈里
                UIManager:nextTick(after_open)
            end
            pcall(function() ReaderUI:showReader(path, nil, true) end)
            -- showReaderCoroutine 内部先 forceRePaint、再 nextTick 建阅读器；
            -- 这里排在同批 nextTick 队尾，保证关书架时 reader 已在栈顶。
            if after_open then UIManager:nextTick(after_open) end
        end
        UIManager:nextTick(doOpen)
    end
    -- 本地封面文件：导出目录里和 EPUB 同名的 `<书名>.cover.png`。
    -- 导出/补抓成功后就落一份，删书时跟着 EPUB 一起删。
    local LOCAL_COVER_W, LOCAL_COVER_H = 400, 600
    local function localCoverOf(epub_path)
        local p = tostring(epub_path or ""):gsub("%.epub$", "") .. ".cover.png"
        return lfs.attributes(p, "mode") == "file" and p or nil
    end

    --- 本地 EPUB 对应的「我的书架」条目（按导出文件名反查，名字规则在 BookExport 里）
    function XRead:localShelfBook(name)
        if not name or name == "" then return nil end
        local ok, books = pcall(function() return self.meta_cache:getShelf() end)
        if not ok or type(books) ~= "table" then return nil end
        for _, b in ipairs(books) do
            local stem
            pcall(function() stem = BookExport:baseName(b) end)
            if stem == name then return b end
        end
        return nil
    end

    --- 把「我的书架」那本书的封面存到本地 EPUB 旁边（有缓存直接拷，没有就异步抓一次）。
    -- 存成文件而不是每次都去封面缓存里找：缓存按尺寸命名、还会被清，
    -- 本地书是长期文件，封面得跟着它一起在。
    function XRead:saveLocalCover(book, epub_path, callback)
        local function done(p) if callback then pcall(callback, p) end end
        if not book or not epub_path or epub_path == "" then return done(nil) end
        local existing = localCoverOf(epub_path)
        if existing then return done(existing) end
        local dest = tostring(epub_path):gsub("%.epub$", "") .. ".cover.png"
        local function write(src)
            if not src then return done(nil) end
            local fin = io.open(src, "rb")
            if not fin then return done(nil) end
            local data = fin:read("*a")
            fin:close()
            if not data or #data < 100 then return done(nil) end
            local fout = io.open(dest .. ".tmp", "wb")
            if not fout then return done(nil) end
            fout:write(data)
            fout:close()
            pcall(os.rename, dest .. ".tmp", dest)
            done(localCoverOf(epub_path))
        end
        local cached
        pcall(function() cached = self.cover_cache:anyPathFor(book) end)
        if cached then return write(cached) end
        if type(self._fetchCoverAsync) ~= "function" then return done(nil) end
        local ok = pcall(function()
            self:_fetchCoverAsync(book, LOCAL_COVER_W, LOCAL_COVER_H, write)
        end)
        if not ok then done(nil) end
    end

    -- 「本地阅读」：本机导出的书（正文「下载」导出的 EPUB）用书架同款网格页展示，
    -- 标题就叫「本地阅读」。以前是一个竖排列表弹窗，跟书架风格不统一。
    function XRead:showLocalBooks()
        local _dir, files = self:listExportedBooks()
        if self._local_view then
            pcall(function() UIManager:close(self._local_view) end)
            self._local_view = nil
        end
        if #files == 0 then
            self:showInfo(_("暂无本机导出的书（在正文里按「下载」导出）"))
            return
        end
        local miui_books = {}
        local pending_cover = {}
        for i, f in ipairs(files) do
            local kb = math.max(1, math.floor((tonumber(f.size) or 0) / 1024 + 0.5))
            local title = tostring(f.name):gsub("%.epub$", "")
            local mbook = {
                title = title,
                author = T(_("%1 KB"), tostring(kb)),
                file = f.path,                 -- 有 file 就画「已下载」角标
                bookId = tostring(f.path),
                _xread_local = f.path,
                cover_path = localCoverOf(f.path),
            }
            miui_books[i] = mbook
            -- 没有随书封面：先借「我的书架」同名的封面；连缓存都没有就排队异步抓
            if not mbook.cover_path then
                local shelf_book = self:localShelfBook(title)
                if shelf_book then
                    local cached
                    pcall(function() cached = self.cover_cache:anyPathFor(shelf_book) end)
                    if cached then
                        mbook.cover_path = cached
                    else
                        pending_cover[#pending_cover + 1] = { mbook = mbook, shelf = shelf_book }
                    end
                end
            end
        end
        local view
        -- opening=true：紧接着就要开阅读器，别再整屏重刷一次首页，
        -- 否则关本地书架 → 首页露一帧 → 阅读器才起来，表现为「闪一下首页」。
        local function closeView(opening)
            self._local_view = nil
            if view then pcall(function() Repaint.close(view) end) end
        end
        -- 「返回」= 关掉本地阅读页 + 回到我的首页（不是回退到下面的旧画面）
        self._local_back = function()
            closeView()
            self:openHome()
        end
        view = MiuiShelf.show{
            books = miui_books,
            title = _("本地书架"),
            page = 1,
            show_actions = true,
            -- 本地书架只要封面：去掉「已下载 ✓」角标和等比缩放留下的空白行。
            plain_covers = true,
            -- 统计入口已收进首页仪表盘的数据区，本地书架右上角只留「返回」
            left_action_label = "",
            hide_left_action = true,
            on_left_action = nil,
            right_action_label = _("返回"),
            on_right_action = function()
                local back = self._local_back
                if back then back() end
            end,
            on_select = function(mbook)
                local path = mbook and mbook._xread_local
                -- 不再提前关书架：让它在 forceRePaint 那一帧仍盖着首页。
                -- openLocalBook 在 reader 显示后的 nextTick 里回调 closeView。
                if Autotest.enabled() then
                    Autotest.logf("local_open keep_shelf=%s path=%s",
                        tostring(view and not view._closed), tostring(path))
                    Autotest.flush()
                end
                self:openLocalBook(path, function()
                    if Autotest.enabled() then
                        Autotest.log("local_open reader_ready close_shelf=1")
                        Autotest.flush()
                    end
                    closeView(true)
                end)
            end,
            -- 长按删本地文件：本地书架以前没有任何删除入口，
            -- 只能去 KOReader 文件管理器里自己翻目录。
            on_hold = function(mbook)
                self:confirmDeleteLocalBook(mbook and mbook._xread_local)
            end,
            on_back = function()
                local back = self._local_back
                if back then back() end
            end,
            on_close = function() self._local_view = nil end,
        }
        self._local_view = view
        -- 缺封面的后台补：网络段在 fork 里跑完再刷新网格，
        -- 顺带把封面存到 EPUB 旁边，下次离线进来也有图。
        if #pending_cover > 0 then
            UIManager:scheduleIn(0.4, function()
                for _i, item in ipairs(pending_cover) do
                    self:saveLocalCover(item.shelf, item.mbook._xread_local, function(path)
                        if not path then return end
                        item.mbook.cover_path = path
                        local v = self._local_view
                        if v and not v._miu_closed and type(v.updateItems) == "function" then
                            v:updateItems()
                        end
                    end)
                end
            end)
        end
    end

    --- 删除本地导出的 EPUB（连同随附封面），只动本机文件，不动服务器上的书。
    function XRead:confirmDeleteLocalBook(path)
        path = tostring(path or "")
        if path == "" then return end
        -- 只显示书名，不展示本机完整路径（/mnt/us/documents/xread/… 又长又没用）。
        local name = path:match("([^/\\]+)%.[eE][pP][uU][bB]$")
            or path:match("([^/\\]+)$") or _("这本书")
        MessageBox.confirm{
            title = _("删除书籍"),
            msg = T(_("删除本机的「%1」？"), name),
            note = _("服务器上的书和阅读进度不受影响。"),
            ok_text = _("删除"),
            callback = function(ok)
                if not ok then return end
                -- os.remove 成功返回 true；pcall 只说明「没抛异常」，
                -- 所以要看返回值本身，否则删不掉也会报成功。
                local ok_rm, res = pcall(os.remove, path)
                local removed = ok_rm and res ~= nil and res ~= false
                local cover = localCoverOf(path)
                if cover then pcall(os.remove, cover) end
                if Autotest.enabled() then
                    Autotest.logf("local_book_deleted path=%s ok=%s",
                        tostring(path), tostring(removed))
                    Autotest.flush()
                end
                -- 重开列表：删完立刻看到结果，不留一张点不开的空卡片
                self:showLocalBooks()
                if not removed then self:showInfo(_("删除失败")) end
            end,
        }
    end

    function XRead:showReadingStats()
        local ok, view = pcall(function() return ReadingStats:new{} end)
        if not ok then
            logger.warn("xread reading stats failed:", tostring(view))
            self:showInfo(_("阅读记录打开失败"))
            return
        end
        UIManager:show(view)
        Repaint.commit()
    end
    -- 首页「夜晚」：整屏切换（正文、菜单、弹出页都跟着反色）。
    --
    -- 之前这里广播 SetNightMode(not cur)，cur 用「设置 OR 屏幕」。一旦正文按钮
    -- 让 Screen.night_mode 和 G_reader_settings.night_mode 不一致，DeviceListener
    -- 只按设置值比对，会把「切回日间」当成已经到位而跳过，于是首页按钮连续点
    -- 都没反应。现在直接按屏幕当前视觉状态翻转一次，并在翻转前把设置同步到
    -- 屏幕状态，保证 DeviceListener 的绝对判断和画面始终一致。
    function XRead:_globalNightOn()
        local on = false
        pcall(function() on = (Screen and Screen.night_mode) and true or false end)
        return on
    end
    -- 当前这本书是否处于「视觉夜晚」。没单独设过时跟随全局夜晚，
    -- 一旦正文按钮切换过就按这本书自己的设置走。
    function XRead:_bookNightOn()
        local ui = self.ui
        if not ui then return false end
        local ds = ui.doc_settings
        local v = nil
        if ds then pcall(function() v = ds:readSetting("xread_book_night") end) end
        if type(v) == "boolean" then return v end
        return self:_globalNightOn()
    end
    -- 正文局部夜晚的源色是否需要写成深色：
    -- 全局夜晚靠整屏反色实现。要让正文在反色后仍是用户选的明暗，
    -- 源色必须在「书本地夜晚 ≠ 全局夜晚」时才写成深色。
    function XRead:_bookNightSourceDark()
        return self:_bookNightOn() ~= self:_globalNightOn()
    end

    function XRead:_bookNightCss()
        if not self:_bookNightSourceDark() then return "" end
        return [[
    html, body { background-color: #000000 !important; color: #F2F2F2 !important; }
    body, body * { color: #F2F2F2 !important; border-color: #555555 !important; }
    a, a * { color: #F2F2F2 !important; }
    ]]
    end
    -- 正文局部夜晚：只改文档样式，不动 Screen 反色，所以菜单和弹出页不受影响。
    -- 复用 applyParaIndent 的样式表入口，避免覆盖用户已有的 style tweaks。
    -- 书内「夜晚」只改正文颜色（不整屏反色），而页脚是 ReaderFooter 自己画的
    -- 白色 FrameContainer，于是出现「正文黑、页脚白」这种半截反色。
    -- 这里按「源色」把页脚底色 / 文字色一起翻过来：
    --   书内夜晚 ≠ 全局夜晚 → 页脚写深色（正片是黑底白字）
    --   相等           → 写浅色（正片白底黑字；全局夜晚时由整屏反色负责翻黑）
    ------------------------------------------------------------------
    -- 0.6.129：页尾刷新的统一出口。
    --
    -- 背景（「页尾页码先于正文出现」的机制）：
    --   KOReader 的 footer:updateFooterText(true) 在 force_repaint 分支里做的是
    --     UIManager:widgetRepaint(self.view.footer, 0, 0)
    --     UIManager:setDirty(nil, "ui", self.footer_content.dimen)   -- 只含页尾区域
    --   即「单独重绘页尾 + 立即局部刷」。正文的像素则由 ReaderView 的整屏刷新产生，
    --   两者是两条独立的刷新链，没有共同事务边界。
    --   换章走 switchDocument，新文档在 ReaderUI:init 阶段就已经把 footer.pageno /
    --   pages 更新成新值（ReaderReady → ReaderFooter:onReaderReady / onPageUpdate），
    --   而正文要等 UIManager:show 之后的整屏帧 + settle 补刷才落地。
    --   此时任何一次 force 刷都会把「新页码」单独画到屏上，正文区域因未被刷新
    --   仍保留上一章的像素 —— 表现就是「页码先出现、正文还是上一章」。
    --
    -- 因此所有页尾刷新都走这里：
    --   · 换文档窗口内（SHARED.footer_gate）一律降级为 false：只更新文本与布局，
    --     不单独刷；文本由随后的整屏刷（settle 0.35s / 1.1s）带出来。
    --   · 非换文档窗口按调用方要求 force，行为与 0.6.128 一致。
    -- 返回值：本次是否真的执行了「强制重绘页尾」。
    function XRead:_footerUpdate(force)
        local footer = self.ui and self.ui.view and self.ui.view.footer
        if not footer or not footer.updateFooterText then return false end
        if force and SHARED.footer_gate then force = false end
        local ok = pcall(function() footer:updateFooterText(force) end)
        return ok and force and true or false
    end

    function XRead:_applyReaderChromeNight()
        local ui = self.ui
        if not ui then return end
        local footer = ui.view and ui.view.footer
        if not footer then return end
        local dark = self:_bookNightSourceDark()
        local Blitbuffer = require("ffi/blitbuffer")
        pcall(function()
            -- 页脚容器会被 updateFooterContainer 按白底重建，所以先重建再改色
            if footer.updateFooterContainer then footer:updateFooterContainer() end
            if footer.footer_content then
                footer.footer_content.background =
                    dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
            end
            if footer.footer_text then
                footer.footer_text.fgcolor =
                    dark and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
            end
            if footer.resetLayout then footer:resetLayout(true) end
            self:_footerUpdate(true)   -- 0.6.129：统一出口，换文档窗口内只更新文本
        end)
        if Autotest.enabled() then
            Autotest.log("chrome_night dark=" .. tostring(dark))
        end
    end

    function XRead:_applyBookNightCss()
        local ui = self.ui
        if not (ui and ui.document) then return end
        local dark = self:_bookNightSourceDark()
        pcall(function()
            if ui.document.setBackgroundColor then
                ui.document:setBackgroundColor(dark and "#000000"
                    or (G_reader_settings and G_reader_settings:readSetting("cre_background_color")))
            end
        end)
        pcall(function() self:applyParaIndent() end)
        -- 正文换色后页脚也要跟着换，否则夜里正文黑、页脚一条白
        self:_applyReaderChromeNight()
    end

    function XRead:toggleNightMode()
        local visual = self:_globalNightOn()
        -- 让 DeviceListener 的判断基准与画面一致，避免上面的「点了没反应」。
        pcall(function()
            if G_reader_settings and G_reader_settings:isTrue("night_mode") ~= visual then
                G_reader_settings:saveSetting("night_mode", visual)
            end
        end)
        -- 直接调用一次设备层的翻转，不走 broadcastEvent：
        -- 窗口栈里多个监听者各自翻转会相互抵消。
        pcall(function() DeviceListener:onToggleNightMode() end)
        Repaint.commit()
        -- 全局反色后，正文局部夜晚的源色要跟着重算一次。
        self:_applyBookNightCss()
        if Autotest.enabled() then
            Autotest.log("global_night=" .. tostring(self:_globalNightOn())
                .. " book_night=" .. tostring(self:_bookNightOn()))
        end
    end
    -- 正文菜单/工具栏的「夜晚」：只切当前书籍的明暗，菜单和弹出页保持原样。
    function XRead:toggleBookNightMode()
        local ui = self.ui
        if not (ui and ui.doc_settings) then return end
        local on = not self:_bookNightOn()
        pcall(function()
            ui.doc_settings:saveSetting("xread_book_night", on)
            ui.doc_settings:flush()
        end)
        self:_applyBookNightCss()
        Repaint.commit()
        if Autotest.enabled() then
            Autotest.log("book_night=" .. tostring(on)
                .. " global_night=" .. tostring(self:_globalNightOn()))
        end
    end

    function XRead:changeFontSize(delta)
        local ui = self.ui
        if not ui then return end
        local ok = pcall(function() ui:handleEvent(Event:new("ChangeSize", delta)) end)
        if not ok then pcall(function() ui.font:onChangeSize(delta) end) end
        -- 0.6.139：快捷面板的 ± 也要写进插件字号偏好，否则换个章节就被对齐回旧号数
        pcall(function()
            local v = tonumber(ui.font and ui.font.configurable
                and ui.font.configurable.font_size)
            if v then self:rememberFontSize(v) end
        end)
    end
    -- 行距加减（百分比，100 = 原生行距）。走 crengine 的 setInterlineSpacePercent，
    -- 与 KOReader 原生「行距」设置是同一个值，所以两处显示一致。
    -- 不用 Event:new("SetLineSpace") 是因为它会额外弹一个 Notification，
    -- 连点几下 ± 就会弹一串提示盖住正文。
    function XRead:changeLineSpacing(delta)
        local ui = self.ui
        if not (ui and ui.document) then return end
        local cur = 100
        pcall(function()
            local f = ui.font
            cur = tonumber(f and f.configurable and f.configurable.line_spacing) or 100
        end)
        local target = math.max(50, math.min(200, cur + (tonumber(delta) or 0)))
        if target == cur then return end
        pcall(function()
            if ui.font and ui.font.configurable then
                ui.font.configurable.line_spacing = target
            end
            ui.document:setInterlineSpacePercent(target)
            ui:handleEvent(Event:new("UpdatePos"))
        end)
    end

    function XRead:jumpChapter(delta)
        local chapters = SHARED.chapters
        if not chapters then return end
        -- 0.6.116：跳过 isVolume 卷标题（无正文），按方向找最近的可读章
        local from = SHARED.index or 1
        local target = XUtil.resolveReadableIndex(chapters, from + delta, delta)
        -- 0.6.138 全流程日志：面板「上一章 / 下一章」
        self:dlog("jump_panel", "delta=%d from=%s to=%s", delta, tostring(from), tostring(target))
        if not target then
            self:showInfo(_("已经到头了"))
            return
        end
        self:jumpToChapter(target)
    end

    function XRead:jumpToChapter(target)
        local book, chapters = SHARED.book, SHARED.chapters
        if not book or not chapters or not chapters[target] then return end
        -- 0.6.116：兜底——若目标是卷标题（无正文），往后找最近可读章
        local readable = XUtil.resolveReadableIndex(chapters, target, 1)
        if not readable then return end
        -- 0.6.138 全流程日志：跳章落点（含被卷标题修正后的目标）
        self:dlog("jump_chapter", "target=%d readable=%d from=%s", target, readable,
            tostring(SHARED.index))
        target = readable
        if SHARED.panel then
            local p = SHARED.panel
            SHARED.panel = nil
            -- 0.6.133：面板是整屏压暗层，裸 close 会被兜底成整屏 partial，
            -- 面板行线以灰影留在正文上；换章本身也会整屏重画，这里给 full 不增加刷次。
            Repaint.close(p)
        end
        self:runQuiet(function()
            -- 0.6.149（D11）：跳章不再在 UI 线程同步 getBookContentRaw（最长 15s 卡死）。
            -- 走「子进程预取 + 非阻塞轮询」，正文落盘即打开；落点由 land="start" 保证章首。
            self:_openChapterPrefetched(book, chapters, target, nil, "start")
        end)
    end

    function XRead:reloadCurrent()
        local ui = self.ui
        if not ui or not ui.document then return end
        local path = ui.document.file
        SHARED.txt_size = fileSize(path)
        UIManager:nextTick(function() hotReload(ui, path) end)
    end

    -- 正文菜单里的「刷新」：重载当前章节文件 + 全屏重绘。
    -- 之前这里只 setDirty("all","full")，除了清残影什么都不做，用户点了
    -- 屏幕几乎没变化。xread 的正文是本地 html（后台会追加新章节），
    -- 热重载后能立刻看到追加内容；漫画 cbz / epub 要重新解析整本，
    -- 慢且会丢临时状态，所以只做全屏重绘。
    function XRead:refreshCurrentChapter()
        local path = tostring((self.ui and self.ui.document and self.ui.document.file) or "")
        local is_html = path ~= "" and path:lower():match("%.html?$") ~= nil
        Repaint.commit()
        if is_html then self:reloadCurrent() end
        if Autotest.enabled() then
            Autotest.logf("reader_refresh reload=%d path=%s", is_html and 1 or 0, path)
        end
        -- 轻量反馈：走统一 toast 通道（自动消失、不打断阅读），
        -- 不再各自 new 原生 InfoMessage。
        -- 0.6.95：滞留时间 1.5s→3.5s——正文里点「刷新」后菜单刚收起、屏幕在重绘，
        -- 1.5s 一闪而过根本看不清，延长到能读完再消失。
        self:toast(is_html and _("已刷新当前章节") or _("已重绘当前页"), 3.5)
    end

    function XRead:syncProgress()
        local book, index = SHARED.book, SHARED.index
        if not book or not self.client then return end
        -- 0.6.138 全流程日志：手动「同步进度」
        self:dlog("sync_manual", "chapter=%d book=%s", tonumber(index) or 0, tostring(book.name))
        local ok = pcall(function()
            self.client:saveBookProgress(book, math.max(0, (index or 1) - 1))
        end)
        if not ok then self:showInfo(_("同步失败")) end
    end
    -- 书源切换：每次点击从当前源的下一个开始，按顺序试 5 个启用小说源；
    -- 搜到精确同名书即换到新书源并重开当前章；没找到则记住游标，下次点击接着找。
    function XRead:switchBookSource()
        local book, chapters, index = SHARED.book, SHARED.chapters, SHARED.index
        if not book or not chapters or not self.client then
            self:showInfo(_("从书架打开书后才能切换书源"))
            return
        end
        local cur_title = chapters[index] and (chapters[index].title or chapters[index].name) or nil
        self:runQuiet(function()
            -- 切换最多试 5 个源、每个源 8s 超时：全程可能 40s。
            -- 原来这段毫无反馈，用户只看到菜单收起、屏幕没变化 = 「按钮没作用」。
            local function finish_progress()
                pcall(function() ProgressToast.close() end)
            end
            if not self:ensureLogin() then
                finish_progress()
                return
            end
            local ok, sources = pcall(function() return self.client:getBookSources() end)
            if not ok or type(sources) ~= "table" or #sources == 0 then
                finish_progress()
                self:showInfo(_("获取书源失败"))
                return
            end
            -- 只取启用的文字书源
            local list = {}
            for _, s in ipairs(sources) do
                if s.enabled and (tonumber(s.bookSourceType) or 0) == 0 and s.bookSourceUrl then
                    list[#list + 1] = s
                end
            end
            if #list == 0 then
                finish_progress()
                self:showInfo(_("没有可用书源"))
                return
            end
            -- 起点：优先用记忆的游标，否则从当前源的下一个开始
            SHARED.source_cursor = SHARED.source_cursor or {}
            local start_i = tonumber(SHARED.source_cursor[book.bookUrl])
            if not start_i then
                local cur_origin = tostring(book.origin or ""):match("^([^#]+)") or ""
                start_i = 1
                for i, s in ipairs(list) do
                    if tostring(s.bookSourceUrl or "") == cur_origin then start_i = i + 1 break end
                end
                if start_i > #list then start_i = 1 end
            end
            -- 单源短超时，坏源不拖死整个切换（超时随请求传入，不碰全局 http.TIMEOUT）
            local found_book, found_source, tried = nil, nil, 0
            local total_try = math.min(5, #list)
            pcall(function()
                ProgressToast.show(T(_("正在切换书源 %1/%2"), "1", tostring(total_try)))
            end)
            local pos = start_i
            while tried < 5 do
                local s = list[pos]
                pos = pos % #list + 1
                tried = tried + 1
                if tried > 1 then
                    pcall(function()
                        ProgressToast.update(T(_("正在切换书源 %1/%2"), tostring(tried), tostring(total_try)))
                    end)
                end
                -- 单个源报错（超时/解析失败/后端 5xx）不能中断整个切换：
                -- 包 pcall 后当「这个源没找到」继续试下一个，否则用户只看到一次失败提示，
                -- 剩下几个源根本没试。
                local ok_search, candidates = pcall(function()
                    return self.client:searchBook(book.name, s.bookSourceUrl, 8)
                end)
                if not ok_search or type(candidates) ~= "table" then candidates = {} end
                for _, cand in ipairs(candidates) do
                    if tostring(cand.name or "") == tostring(book.name) and cand.bookUrl then
                        found_book, found_source = cand, s
                        break
                    end
                end
                if found_book then break end
            end
            if not found_book then
                -- 这 5 个源都没有：记住游标，下次点击接着找
                SHARED.source_cursor[book.bookUrl] = pos
                finish_progress()
                self:showInfo(T(_("试了 %1 个源没找到本书，再点一次继续找"), tried))
                return
            end
            -- 新源拿目录，优先按当前章标题对位，对不上就按原章序号
            local ok3, new_chapters = pcall(function() return self.client:getChapterList(found_book) end)
            if not ok3 or type(new_chapters) ~= "table" or #new_chapters == 0 then
                SHARED.source_cursor[book.bookUrl] = pos
                finish_progress()
                self:showInfo(_("新源拿不到目录，再点一次试别的源"))
                return
            end
            local new_index = nil
            if cur_title then
                for i, ch in ipairs(new_chapters) do
                    if tostring(ch.title or ch.name or "") == tostring(cur_title) then new_index = i break end
                end
            end
            if not new_index then new_index = math.min(index, #new_chapters) end
            -- 更新服务器书架里的书源（尽力而为，失败不影响本次阅读）
            pcall(function() self.client:saveBook(found_book) end)
            -- 清旧游标，新书记录下次起点
            SHARED.source_cursor[book.bookUrl] = nil
            SHARED.source_cursor[found_book.bookUrl] = pos
            found_book.durChapterIndex = new_index - 1
            finish_progress()
            if Autotest.enabled() then
                Autotest.logf("switch_source ok=1 from=%s to=%s",
                    tostring(book.origin or ""), tostring(found_source and found_source.bookSourceUrl or ""))
            end
            self:openAtChapter(found_book, new_chapters, new_index)
        end)
    end
    -- 翻页 / 换章监听：ReaderUI:handleEvent 会遍历自身数组里的 widget 调 onXxx，
    -- 往数组里注册一个小模块即可收到 PageUpdate / PosUpdate。
    -- 用于「正常翻到下一章后，菜单里的章节名还是旧的」这个问题。
    ------------------------------------------------------------------
    -- 0.6.132：换章状态统一入口（收敛原来散在两处的开环定时器）。
    --
    -- 「乱」的根源：目录跳章 / 往前翻桥 / 章末续章三条路径里，后面两条各自写了
    -- 一遍 SHARED._chapter_turning = true + 「1.5s 后无条件清 nil」。这是开环控制：
    --   · 文档还没就绪就到了 1.5s -> 守卫提前失效，连点会二次 switchDocument；
    --   · 文档早已就绪但没到 1.5s -> 这段时间内往前翻被守卫吞掉（翻页「失灵」）。
    -- 改为闭环：以 onReaderReady（新文档真正就绪）为唯一解锁点，8s 定时器只在
    -- 网络失败/正文写入失败导致永远等不到 ready 时兜底，且带代次校验。
    ------------------------------------------------------------------
    function XRead:_beginChapterTurn(reason)
        local gen = (SHARED._chapter_turning_gen or 0) + 1
        SHARED._chapter_turning_gen = gen
        SHARED._chapter_turning = true
        SHARED._chapter_turn_reason = reason
        if Autotest.enabled() then
            Autotest.logf("chapter_turn begin reason=%s gen=%s", tostring(reason), tostring(gen))
        end
        UIManager:scheduleIn(8, function()
            if SHARED._chapter_turning_gen == gen then
                SHARED._chapter_turning = nil
                SHARED._chapter_turn_reason = nil
                if Autotest.enabled() then Autotest.log("chapter_turn timeout_unlock") end
            end
        end)
        return gen
    end

    function XRead:_endChapterTurn()
        if not SHARED._chapter_turning then return end
        if Autotest.enabled() then
            Autotest.logf("chapter_turn end reason=%s", tostring(SHARED._chapter_turn_reason))
        end
        SHARED._chapter_turning = nil
        SHARED._chapter_turn_reason = nil
        -- 让 _beginChapterTurn 挂起的 8s 兜底定时器自动失效
        SHARED._chapter_turning_gen = (SHARED._chapter_turning_gen or 0) + 1
    end

    function XRead:_ensureReaderPageWatcher()
        local ui = self.ui
        if not ui or self._page_watcher_ui == ui then return end
        self._page_watcher_ui = ui
        local ok_w, Widget = pcall(require, "ui/widget/widget")
        if not ok_w then return end
        local owner = self
        local Watcher = Widget:extend{
            onPageUpdate = function() owner:_onReaderPageChanged() end,
            onPosUpdate = function() owner:_onReaderPageChanged() end,
        }
        local watcher = Watcher:new{}
        -- always_active=true：即使当前不在前台也收事件
        pcall(function() ui:registerModule("xreadPageWatcher", watcher, true) end)
    end
    -- 同一帧里可能连发多个 PageUpdate（跨章时还有 PosUpdate），0.3s 防抖合并成一次刷新
    function XRead:_onReaderPageChanged()
        -- 0.6.138：漫画话内翻页不做工具栏重建。
        -- 章节名/百分比都按「第几话」算，话内翻页两者都不变（页码由原生页尾自己画），
        -- 每页都刷一次工具栏文本是纯开销 —— 真机上表现为「章内向上翻页卡一下」。
        local cl = SHARED.comic_layout
        if type(cl) == "table" and #cl > 0 then
            local ui = self.ui
            local footer = ui and ui.view and ui.view.footer
            local hit = ComicLayout.at(cl, footer and footer.pageno or 1)
            if hit and hit.chapter == tonumber(SHARED.index) and hit.in_page > 1 then
                return
            end
        end
        if self._page_chrome_task then
            pcall(function() UIManager:unschedule(self._page_chrome_task) end)
            self._page_chrome_task = nil
        end
        local task
        task = function()
            if self._page_chrome_task ~= task then return end
            self._page_chrome_task = nil
            pcall(function() self:_refreshReaderChromeFromPage() end)
        end
        self._page_chrome_task = task
        UIManager:scheduleIn(0.3, task)
    end
    -- 按当前页码重算「第 N / M 章」和章节名，刷新正文工具栏 + 底栏。
    -- 原来只有 onReaderReady（打开/跳章）时刷一次，正常翻页跨章后一直是旧章节名。
    function XRead:_refreshReaderChromeFromPage(retry)
        Perf.begin("page_chrome")
        local ui = self.ui
        if not (ui and SHARED.book) then return end
        local doc = ui.document
        if not (doc and doc.file and SHARED.txt_path == doc.file) then return end
        local footer = ui.view and ui.view.footer
        local total = type(SHARED.chapters) == "table" and #SHARED.chapters or 0
        local idx = pageChapterIndex(ui, footer and footer.pageno, SHARED.chapters,
            SHARED.doc_first, SHARED.doc_last)
        if idx then SHARED.index = idx end
        -- 0.6.137 自校验：换章瞬间原生 TOC 可能还挂着上一份文档，按页码算出来的
        -- 章节就会差一两章（真机：正文实际 264，工具栏/目录 263）。这里拿「当前页的
        -- TOC 标题」和算出来的章标题对一下，不一致就 0.4s 后重算（最多 3 次）：
        -- TOC 重建完自然收敛，比一直显示错章号强。
        retry = tonumber(retry) or 0
        if idx and retry < 3 and chapterTitleAgrees then
            local agree = chapterTitleAgrees(ui, footer and footer.pageno, SHARED.chapters, idx)
            if agree == false then
                if Autotest.enabled() then
                    Autotest.logf("chrome_retry idx=%s retry=%s pageno=%s",
                        tostring(idx), tostring(retry), tostring(footer and footer.pageno))
                end
                UIManager:scheduleIn(0.4, function()
                    pcall(function() self:_refreshReaderChromeFromPage(retry + 1) end)
                end)
            end
        end
        if Autotest.enabled() and idx then
            local first = tonumber(SHARED.doc_first)
            local last = tonumber(SHARED.doc_last)
            if first and last and (idx < first or idx > last) then
                Autotest.log("chapter_index_out_of_range idx=" .. tostring(idx)
                    .. " first=" .. tostring(first) .. " last=" .. tostring(last))
            end
        end
        if os.getenv("XREAD_DIAG") == "1" then
            local toc = ui and ui.toc and ui.toc.toc
            print(string.format("[XREAD_DIAG] refresh pageno=%s toc=%s first=%s last=%s pages=%s idx=%s total=%s",
                tostring(footer and footer.pageno), tostring(toc and #toc), tostring(SHARED.doc_first),
                tostring(SHARED.doc_last), tostring(footer and footer.pages), tostring(idx), tostring(total)))
        end
        local cur = math.max(1, math.min(tonumber(SHARED.index) or 1, math.max(1, total)))
        local ch = (SHARED.chapters and SHARED.chapters[cur]) or {}
        local ch_title = ch.title or ch.name
        if not ch_title or ch_title == "" then
            ch_title = T(_("第 %1 章"), tostring(cur))
        end
        pcall(function()
            ReaderToolbar.refreshHeader({
                title = SHARED.book.name or _("未知书籍"),
                chapter_label = tostring(ch_title),
                location_label = T(_("第 %1 / %2 章"), tostring(cur), tostring(total)),
                progress_label = (total > 0 and tostring(math.floor(cur / total * 100 + 0.5)) or "0") .. "%",
            })
        end)
        -- 0.6.132：翻页时插件不再单独刷页尾，交给 KOReader 原生。
        -- 原生 onPageUpdate / onPosUpdate 都会调 ReaderFooter:onUpdateFooter()
        -- -> updateFooterText(false)，readerfooter.lua 注释明确写了跳过翻页重绘：
        -- 「We skip repaints on page turns/pos update, as that is redundant and slow」。
        -- 文本已更新，由本次翻页的整屏刷新一起带出（章节名来自插件注入的 TOC，
        -- 同样由原生生成器渲染）。0.6.128 在这里 updateFooterText(true) 会额外排
        -- 一次「页尾区域 ui 刷」，因 0.3s 防抖落在翻页刷之后，实测每翻一页
        -- 2 次物理刷新，第 2 次（1072x28）纯冗余。
        -- 0.6.131 想改成「整屏 ui 刷」，但条件 not forced and not footer_gate
        -- 恒为 false（_footerUpdate 返回 true 等价于不在 footer_gate 窗口内），
        -- 是死代码，实测从未执行。这里一并删掉，避免误导。
        -- 换文档窗口内的页尾门控仍由 _footerUpdate + SHARED.footer_gate 负责，
        -- 与正常翻页路径互不干扰。
        Perf.finish("page_chrome")
    end
    -- 每次阅读器加载好文档记一个会话起点，退出时结算到阅读记录
    function XRead:onReaderReady()
        local doc = self.ui and self.ui.document
        -- 0.6.138 全流程日志：文档就绪（开书 / 跳章 / 换书源 / 续章共用这一条）。
        -- 放在最前面：后面会清 doc_switching，晚了就分不清是跳章还是开书。
        pcall(function()
            local footer = self.ui and self.ui.view and self.ui.view.footer
            local path = tostring(doc and doc.file)
            self:dlog("reader_ready", "kind=%s file=%s pages=%s chapter=%s/%s",
                tostring(SHARED.doc_switching and "switch" or "open"),
                path:match("[^/\\]+$") or path,
                tostring(footer and footer.pages), tostring(SHARED.index),
                tostring(SHARED.chapters and #SHARED.chapters))
        end)
        -- 0.6.116：新文档就绪 = 换文档完成，清除 switching 标志
        SHARED.doc_switching = nil
        -- 0.6.132：换章闭环解锁点（替代原来 1.5s 的猜时定时器）
        self:_endChapterTurn()
        -- 跳章（switchDocument）会先关旧文档：onCloseDocument 把 SHARED.txt_path 清成 nil，
        -- 新文档就绪时若 SHARED.book 仍在（说明是从阅读X打开的书），必须把 txt_path 指回当前文件。
        -- 否则 onReaderTapZone 的 doc.file == SHARED.txt_path 判定失败，点正文中央呼不出工具栏。
        if doc and doc.file and not SHARED.txt_path and SHARED.book then
            SHARED.txt_path, SHARED.txt_size = doc.file, fileSize(doc.file)
        end
        -- 0.6.139：字号对齐。每章是独立 html，cre 字号按文档存在各自 sidecar 里，
        -- 改了号数再往前翻回老章节会"变回旧字号"（真机反馈）。这里在新文档就绪、
        -- 还没 show 出去的时候把插件记住的号数应用一次，保证整本书一致。
        -- 只认 xread_books 目录下的文档，用户用 KOReader 直接看本地书不受影响。
        pcall(function()
            local f = doc and doc.file
            if f and (not SHARED.txt_path or SHARED.txt_path == f)
                and f:find("/xread_books/", 1, true) then
                self:applyFontSizePref()
            end
        end)
        -- 0.6.139：漫画状态自愈。
        -- is_comic / comic_layout 原来是「打开漫画时设一次」的运行期变量：只要有一次
        -- onCloseDocument 把它清成 nil（同文件重开、换话窗口里旧文档先关，都会走到），
        -- 后续翻页与章节号逻辑就退回「按文本算」——表现为页码/话数错乱、页尾每翻一页重算。
        -- 现在按「当前文档是不是 xread_books 下的 .cbz」直接复原，不再依赖历史时机。
        pcall(function()
            local f = doc and doc.file
            if f and f:lower():sub(-4) == ".cbz" and f:find("/xread_books/", 1, true) then
                local CL = require("xread.comic_layout")
                SHARED.is_comic = true
                local layout = CL.build(f)
                if layout then
                    SHARED.comic_layout = layout
                    local first, last = CL.chapterRange(layout)
                    if first and last then
                        SHARED.doc_first, SHARED.doc_last = first, last
                        SHARED.file_last = last
                    end
                end
            end
        end)
        -- 0.6.105 起接管翻页边界；0.6.114 重写为「事后检测」，修掉章内翻页被吞的问题。
    -- xread 把书按章拼成一个 HTML 文档，KOReader 原生只在这个文档内翻页：
    --   · 往后翻到文档最后一页：KOReader 原生会发 EndOfBook（readerrolling.lua:919/948），
    --     由 XRead:onEndOfBook 续开下一批（落点=下一章第一页）。这条可靠，桥完全不插手。
    --   · 往前翻到文档第一页：KOReader 什么都不发（源码只在 diff>0 发 EndOfBook），
    --     插件无从感知 —— 这才是唯一需要桥补的场景。
    -- 0.6.113 的根因：用 getVisiblePageNumberCount() 判「到末尾」，但该方法返回的是
    -- 「每屏可见页数(1~2)」而非文档总页数（readerrolling.lua:923 拿它算一次翻几页），
    -- 于是 cur>=pages 几乎恒真 —— 每次往后翻都被当成边界换章，整批 5 章一次跳过，
    -- 章内翻页彻底失效；往前 cur<=1 也恒真，变成一次翻一章。
    -- 0.6.114 正解：完全照 KOReader 自己的判定口径——「翻页前后位置是否真的变了」
    --   （readerrolling.lua:915/919、924/948 记录 old_pos/old_page 再比较）。
    --   · 往后翻：一律交回原生，章内一页页翻；到文档尾由 EndOfBook 续章。
    --   · 往前翻：先让原生翻，位置变了=章内正常翻页放行；位置没变=已到本文档最前，
    --     才主动换全书上一章（落点=上一章最后一页）。
    -- 控制器按 document.info.has_pages 二选一（HTML 走 ui.rolling），每个新 ReaderUI 装一次。
    function XRead:_installChapterTurnBridge()
        local ui = self.ui
        local pager = (ui and ui.paging) or (ui and ui.rolling)
        if not pager or pager._xread_chapter_bridge then return end
        pager._xread_chapter_bridge = true
        local owner = self
        local orig = pager.onGotoViewRel
        if type(orig) ~= "function" then return end
        local is_rolling = (ui and ui.rolling == pager)

        -- 当前位置：scroll 模式用精确像素位置 current_pos，其余用页码 current_page。
        -- 用 tostring 比较避免浮点/整数类型差异造成的误判。
        local function posOf(self_pager)
            local view = self_pager.view
            if is_rolling and view and view.view_mode == "scroll" then
                return tostring(self_pager.current_pos or 0)
            end
            return tostring(self_pager.current_page or 0)
        end

        pager.onGotoViewRel = function(self_pager, diff, no_page_turn, ...)
            local doc = self_pager.ui and self_pager.ui.document
            -- 只接管 xread 书的单个 ±1 翻页；no_page_turn=true 是搜索等探测调用，放行。
            -- 按键翻页第二参是 key table，不是 true，不会被误当探测。
            local probe = (no_page_turn == true)
            local is_xread = doc and doc.file and SHARED.txt_path == doc.file
                and SHARED.book and type(SHARED.chapters) == "table" and #SHARED.chapters > 0
            if probe or type(diff) ~= "number" or (diff ~= 1 and diff ~= -1)
                or not is_xread or SHARED._chapter_turning then
                return orig(self_pager, diff, no_page_turn, ...)
            end

            -- 往后翻：一律交回 KOReader 原生。章内一页页翻；到本批末尾原生发
            -- EndOfBook，由 XRead:onEndOfBook 续开下一批。绝不再预判边界换章——
            -- 那会把章内翻页全吞掉（0.6.113 bug）。
            if diff > 0 then
                return orig(self_pager, diff, no_page_turn, ...)
            end

            -- 往前翻：先让原生翻，再比较位置是否真的变了。
            local before = posOf(self_pager)
            local ret = orig(self_pager, diff, no_page_turn, ...)
            if posOf(self_pager) ~= before then
                return ret   -- 章内正常往前翻了一页，放行
            end

            -- 位置没变 = 已到本文档最前面（KOReader 此时不发任何事件）→ 换全书上一章
            -- 0.6.116：目录里夹着 isVolume 卷标题（无正文），往前必须跳过它，
            -- 否则落到卷节点取空正文 → 弹「没有获取到正文」（序章/第一章边界复现）。
            local first = tonumber(SHARED.doc_first) or 1
            local proposed = first - 1
            if proposed < 1 then
                return ret   -- 已是全书第 1 章，放行（卷节点由下面的 resolveReadableIndex 跳过）
            end
            local target = XUtil.resolveReadableIndex(SHARED.chapters, proposed, -1)
            if not target or target < 1 then
                return ret   -- 前面只剩卷标题，没有可读章，放行
            end

            owner:_beginChapterTurn("prev_bridge")   -- 0.6.132：闭环，onReaderReady 解锁
            if Autotest.enabled() then
                Autotest.logf("chapter_turn bridge prev from=%s to=%s",
                    tostring(first), tostring(target))
            end
            -- 落点：上一章最后一页，接上阅读点（0.6.112）。
            local after_open = function() owner:_landingAtChapterEnd(target) end
            UIManager:nextTick(function()
                owner:runQuiet(function()
                    owner:openAtChapter(SHARED.book, SHARED.chapters, target, after_open, "end")
                end)
            end)
            return true
        end
    end

    -- 0.6.112：换章落点——跳到「index 章」（新文档的第一章）的最后一页。
    -- openAtChapter 拼的 HTML 从 index 章开始，文档中第 1 个章节块就是它；
    -- 若拼进了后续章节，TOC 第 2 条的起始页 -1 即为本章最后一页；只有一章时用总页数。
    -- 在新文档 after_open 回调里调用，必要时延后到下一 tick 让 TOC/布局稳定。
    function XRead:_landingAtChapterEnd(index)
        local function jump()
            -- 0.6.115 关键修复：after_open = function() owner:_landingAtChapterEnd(target) end
            -- 里的 owner 是「触发换章」的旧插件实例，它的 self.ui 仍指向旧 ReaderUI；
            -- switchDocument 新建的 ReaderUI 只记在模块级 SHARED.ui（onReaderReady 里刷新）。
            -- 若用旧 ui 取到旧文档，SHARED.txt_path(新章) ~= doc.file(旧章) 会直接 return，
            -- GotoPage 从未发出 → 落到新文档第一页。这就是「跳章后往前翻落到上一章首页」的根因。
            -- 正常续章不经过桥（上一章已在同一个拼好的文档里，章内往前翻即可），故不复现。
            local ui = SHARED.ui or self.ui
            local doc = ui and ui.document
            if not doc or (SHARED.txt_path and SHARED.txt_path ~= doc.file) then return end
            local target_page = nil
            -- 0.6.138：漫画包优先——目标话在包内的最后一页。
            -- CBZ 没有 TOC，靠布局才能算出「这一话的末页」；一话一包时它就是包的末页，
            -- 历史的多话一包同样适用（别再用整包 pages，那会落到后面几话的末页上）。
            local cl = SHARED.comic_layout
            if type(cl) == "table" and #cl > 0 then
                local _sp, ep = ComicLayout.rangeOf(cl, index)
                if ep then target_page = ep end
            end
            local toc = ui.toc and ui.toc.toc
            if not target_page and type(toc) == "table" and #toc >= 2 then
                -- crengine 会为 <title> 生成一条空标题 TOC 条目（page=1）。_injectTocFromText
                -- 会清理它，但本回调可能早于清理完成；这里按同一口径再过滤一次，
                -- 否则未清理时 toc[2] 实为第 1 章，page-1 会落回第一页。
                local chapters = {}
                for _, e in ipairs(toc) do
                    local t = e and e.title
                    if type(t) == "string" and t:gsub("%s", "") ~= "" then
                        chapters[#chapters + 1] = e
                    end
                end
                -- 第 2 章起始页 - 1 = 第 1 章（目标章）末页
                if #chapters >= 2 then
                    local p2 = tonumber(chapters[2] and chapters[2].page) or 0
                    if p2 > 1 then target_page = p2 - 1 end
                end
            end
            if not target_page then
                local pages = 0
                pcall(function()
                    local footer = ui.view and ui.view.footer
                    pages = tonumber(footer and footer.pages) or 0
                end)
                if pages < 1 then
                    pcall(function() pages = tonumber(doc.getPageCount and doc:getPageCount()) or 0 end)
                end
                if pages > 1 then target_page = pages end
            end
            if target_page and target_page > 0 then
                pcall(function() ui:handleEvent(Event:new("GotoPage", target_page)) end)
            end
        end
        UIManager:nextTick(jump)
    end

    -- 0.6.149：换章落点——保证阅读位置落在「index 章」（新文档的第一章）的页范围内。
    -- 为什么必须有：crengine 会给每个 html 建 sidecar，记住上次读到的页码。
    -- 目录点第 300 章时新文档若是以前读过（或恰好继承了大页码），会落在该文件
    -- 的旧页码上（实测 300 文件落到 58/58），pageChapterIndex 顺着页码算出 304 章，
    -- 表现为「点第 300 章却显示 304 章 / 错章正文」。开书恢复进度同理：后端只记章号，
    -- sidecar 却可能停在本批的后面几章（实测开书应落 421，实际落到 422）。
    -- force=true：显式跳章/续章，一律落章首；force=false：开书恢复，页码在章内就保留，
    -- 越界（落到后面的章）才纠正回章首。
    function XRead:_landingAtChapterStart(index, force)
        local function jump()
            local ui = SHARED.ui or self.ui
            local doc = ui and ui.document
            if not doc or (SHARED.txt_path and SHARED.txt_path ~= doc.file) then return end
            local target_page, range_end = nil, nil
            local cl = SHARED.comic_layout
            if type(cl) == "table" and #cl > 0 then
                local sp, ep = ComicLayout.rangeOf(cl, index)
                target_page, range_end = sp, ep
            else
                local toc = ui.toc and ui.toc.toc
                if type(toc) == "table" then
                    -- 与 _injectTocFromText 同口径：过滤掉 <title> 生成的空标题条目
                    local entries = {}
                    for _, e in ipairs(toc) do
                        local t = e and e.title
                        if type(t) == "string" and t:gsub("%s", "") ~= "" then
                            entries[#entries + 1] = e
                        end
                    end
                    local k = (tonumber(index) or 0) - (tonumber(SHARED.doc_first) or 1) + 1
                    if k < 1 then k = 1 end
                    target_page = tonumber(entries[k] and entries[k].page)
                    local nxt = tonumber(entries[k + 1] and entries[k + 1].page)
                    if nxt and nxt > 1 then range_end = nxt - 1 end
                end
            end
            local f = ui.view and ui.view.footer
            local pageno = tonumber(f and f.pageno) or 1
            if not range_end then range_end = tonumber(f and f.pages) or pageno end
            if not target_page or target_page < 1 then target_page = 1 end
            if force or pageno < target_page or pageno > range_end then
                pcall(function() ui:handleEvent(Event:new("GotoPage", target_page)) end)
                pcall(function() self:_refreshReaderChromeFromPage() end)
            end
        end
        UIManager:nextTick(jump)
        -- TOC 可能比首帧晚一拍建好，1.0s 后再对一次（幂等）
        UIManager:scheduleIn(1.0, function() pcall(jump) end)
    end

    -- 0.6.104 关键修复：跳章（switchDocument）时 onCloseDocument 会把 SHARED.open_path
        -- 清成 nil（旧文档的 open_path 与关闭路径相同），但新文档就绪后 onReaderReady 以前
        -- 只恢复 txt_path、不恢复 open_path。后果：后台补章任务 bgStep 检测 `not SHARED.open_path`
        -- 会停摆 15 轮后被 stopBg("reader never opened") 杀掉——于是跳章后的文档永远只有
        -- 拼接那一刻缓存里已有的章节（真机表现为只有 6 页），读到页尾就误报「已到本书最后一章」，
        -- 向前/向后翻章也没有可翻的新内容。这里在新文档就绪后把 open_path/ui 指回当前文件，
        -- 让后台补章继续接上，翻到页尾能持续热加载后续章节。
        if doc and doc.file and SHARED.book and SHARED.txt_path == doc.file then
            SHARED.open_path = doc.file
            SHARED.ui = self.ui
        end
        if doc and doc.file and SHARED.txt_path == doc.file then
            SHARED.read_start = os.time()
            -- 跳章会先关旧文档（onCloseDocument 恢复了结束动作），新文档就绪后必须重新关掉；
            -- 否则读到本批末尾仍会执行 KOReader 原生结束动作，闪回书架/文件管理器。
            disableEndPopup()
        end
        -- 底部状态栏：左对齐章节名 / 右对齐页码，去掉进度条
        self:_applyReaderFooter()
        -- 正文排版的用户偏好（段落缩进 / 字体粗细 / 本书夜晚）在每次文档就绪后重新套一遍：
        -- crengine 换文档会丢掉 setStyleSheet 追加的覆盖规则
        pcall(function() self:_applyBookNightCss() end)
        pcall(function() self:applyFontBold() end)
        -- 后台扫描正文 "== 章节标题 ==" 注入 TOC，章节名随翻页自动更新
        self:_injectTocFromText()
        -- 跳章/换文档（switchDocument）会重建阅读器触摸分区，插件注册的 xread_tap_* 丢失：
        -- 必须在文档就绪后重新注册，否则跳章后点正文中央无法呼出工具栏、回不了书架。
        -- onReaderReady 在文档加载完成后触发，是补注册的正确时机。
        self:setupCenterTap()
        -- 监听翻页：正常读到下一章时同步菜单里的章节名 / 底栏章节名
        self:_ensureReaderPageWatcher()
        -- 0.6.105：接管翻页边界，让正文能翻到上一章 / 下一章（见方法定义处说明）。
        -- switchDocument 会重建 ReaderUI + paging，所以每个新实例都要装一次。
        self:_installChapterTurnBridge()
        -- 换书/切书源/跳章后，工具栏若还开着，标题仍是上一本书的名字（正文已变）。
        -- 用当前 SHARED.book 原地刷新标题/章节名，不必关掉重建。
        if SHARED.book and SHARED.chapters then
            local total = #SHARED.chapters
            local idx = SHARED.index or 1
            local ch = SHARED.chapters[idx] or {}
            local ch_title = ch.title or ch.name
            if not ch_title or ch_title == "" then
                ch_title = T(_("第 %1 章"), tostring(idx))
            end
            pcall(function()
                ReaderToolbar.refreshHeader({
                    title = SHARED.book.name or _("未知书籍"),
                    chapter_label = tostring(ch_title),
                    location_label = T(_("第 %1 / %2 章"), tostring(idx), tostring(total)),
                    progress_label = (total > 0 and tostring(math.floor(idx / total * 100 + 0.5)) or "0") .. "%",
                })
            end)
        end
        -- 目录跳章：目录一直盖在正文上，等新文档就绪才收起来。
        -- 这样「关目录 → switchDocument 关旧文档」的中间空档不会露出底层书架。
        local overlay = self._switch_overlay
        if overlay then
            self._switch_overlay = nil
            pcall(function() Repaint.close(overlay) end)
        end
        -- 0.6.119 新残留修复：换章/开书时，若工具栏快捷面板还开着（如从目录项
        -- 直接点了章、或面板与目录浮层同时挂在窗口栈里），新文档就绪后它不会随
        -- switchDocument 自动关闭，于是「目录/缓存/下载…那一行面板 + 目录列表」
        -- 一起叠在正文上（真机截图复现）。这里随目录浮层一并收掉，并补一次整屏刷
        -- 清掉局部刷新范围外的旧像素，避免还要再点一下才消失。
        local panel_closed = false
        if SHARED.panel then
            local panel = SHARED.panel
            SHARED.panel = nil
            pcall(function() Repaint.close(panel) end)
            panel_closed = true
        end
        -- 0.6.132：两个覆盖层的 close 已各自排出整屏 full（同 tick 由 KOReader
        -- 合并成一次），不再需要 0.12s 后的 after() 补刷。
        -- 0.6.128：移除 0.6.123 的 1.35s 长延迟，恢复即时刷新。
        -- 此前用「掐空门控 + 多重延迟」控制页码/正文先后，反复出现时序错位。
        -- 现在页尾回归 ReaderFooter 原生绘制；这里只做章节名/进度的常规校正，
        -- 短延迟 0.15s 仅用于等文档就绪，不再人为拖到正文 settle 之后。
        UIManager:scheduleIn(0.15, function()
            pcall(function() self:_refreshReaderChromeFromPage() end)
        end)
    end
    -- 章内页码：覆盖 KOReader footer 的 page_progress 生成器。
    -- 只对「从阅读X打开的书」生效（doc.file == SHARED.txt_path）：
    -- 显示 当前章内第几页 / 本章总页数（如 3/10）；其他书保留 KOReader 原生行为。
    do
        local ok_rf, ReaderFooter = pcall(require, "apps/reader/modules/readerfooter")
        if ok_rf and ReaderFooter and type(ReaderFooter.textGeneratorMap) == "table" then
            ReaderFooter.textGeneratorMap.page_progress = function(footer)
                local is_xread = SHARED.txt_path
                    and footer.ui and footer.ui.document
                    and footer.ui.document.file == SHARED.txt_path
                if is_xread then
                    -- 0.6.128：门控已移除，页码由 ReaderFooter 原生绘制。
                    local pageno = footer.pageno or 1
                    local pages = footer.pages or 1
                    -- 0.6.138：漫画包没有 TOC，显示「本话内第几页 / 本话共几页」，
                    -- 而不是整包页码（一包 5 话时后者会显示成 137/300 这种，对不上任何一话）。
                    local cl = SHARED.comic_layout
                    if type(cl) == "table" and #cl > 0 then
                        local hit = ComicLayout.at(cl, pageno)
                        if hit then
                            return string.format("%d / %d", hit.in_page, hit.in_pages)
                        end
                    end
                    local toc = footer.ui.toc and footer.ui.toc.toc
                    if type(toc) == "table" and #toc > 0 then
                        -- 二分查找「最后一个起始页 <= 当前页」的章节。
                        -- 原来是 1..3000 线性扫描并且每次 footer 重绘都跑一遍，
                        -- 3000 章的目录每翻一页要比较约 3000 次。toc 已按 page 升序。
                        local idx = 0
                        local lo, hi = 1, #toc
                        while lo <= hi do
                            local mid = math.floor((lo + hi) / 2)
                            if (tonumber(toc[mid].page) or 0) <= pageno then
                                idx = mid
                                lo = mid + 1
                            else
                                hi = mid - 1
                            end
                        end
                        -- 兜底修正：目录里若混入 page 缺失/乱序条目，二分可能偏一格，
                        -- 在命中点附近做一次小范围修正（代价恒定）。
                        for i = math.max(1, idx - 2), math.min(#toc, idx + 3) do
                            if (tonumber(toc[i].page) or 0) <= pageno then idx = i end
                        end
                        if idx > 0 then
                            local start_page = tonumber(toc[idx].page) or 1
                            local next_start = (toc[idx + 1] and tonumber(toc[idx + 1].page)) or (pages + 1)
                            local total = next_start - start_page
                            if total < 1 then total = 1 end
                            local in_ch = pageno - start_page + 1
                            if in_ch < 1 then in_ch = 1 end
                            if in_ch > total then in_ch = total end
                            return string.format("%d / %d", in_ch, total)
                        end
                    end
                    return string.format("%d / %d", pageno, pages)
                end
                -- 非 xread 书：保持 KOReader 原生行为
                if footer.ui.pagemap and footer.ui.pagemap:wantsPageLabels() then
                    return ("%s / %s"):format(footer.ui.pagemap:getCurrentPageLabel(true),
                        footer.ui.pagemap:getLastPageLabel(true))
                end
                return ("%d / %d"):format(footer.pageno or 1, footer.pages or 1)
            end
            -- 底栏左侧章节名：跳章 / 换文档后 toc 可能还没重建，
            -- getTocTitleByPage 返回空串 → 底栏只剩右边页码（用户反馈的「只有右边没有左边」）。
            -- xread 的书用章节表兜底，保证左边永远有可读的章节名。
            ReaderFooter.textGeneratorMap.book_chapter = function(footer)
                -- 0.6.128：门控已移除，左侧章节名由 ReaderFooter 原生绘制。
                local title
                local ok_t, t = pcall(function()
                    return footer.ui.toc:getTocTitleByPage(footer.pageno)
                end)
                if ok_t then title = t end
                if not title or title == "" then
                    local is_xread = SHARED.txt_path and footer.ui and footer.ui.document
                        and footer.ui.document.file == SHARED.txt_path
                    if is_xread then
                        local idx = pageChapterIndex(footer.ui, footer.pageno, SHARED.chapters,
                            SHARED.doc_first, SHARED.doc_last) or SHARED.index or 1
                        local ch = (SHARED.chapters and SHARED.chapters[idx]) or {}
                        title = ch.title or ch.name or T(_("第 %1 章"), tostring(idx))
                    end
                end
                if not title or title == "" then title = _("正文") end
                local ok_f, fitted = pcall(function()
                    return footer:getFittedText(title, footer.settings.book_chapter_max_width_pct)
                end)
                return ok_f and fitted or title
            end
        end
    end
    -- 底部状态栏改为：左对齐当前章节名 + 右对齐页码（1/11），不再显示进度条
    -- 浅拷贝：footer.settings 是 G_reader_settings 内部表的引用，直接改字段等于改用户全局配置
    local function shallowCopyTable(t)
        local o = {}
        if type(t) == "table" then
            for k, v in pairs(t) do o[k] = v end
        end
        return o
    end
    --- 恢复被本插件改写的 footer 设置（关闭 xread 书时调用）
    -- 因为不再写 G_reader_settings，恢复只是把实例字段换回原表，
    -- 防止同一 ReaderUI 实例复用（reloadDocument 等）时残留定制样式。
    function XRead:_restoreReaderFooter()
        local orig = self._footer_orig_settings
        if not orig then return end
        self._footer_orig_settings = nil
        local footer = self.ui and self.ui.view and self.ui.view.footer
        if not footer then return end
        pcall(function()
            footer.settings = orig
            if footer.set_mode_index then footer:set_mode_index() end
            -- 与 _applyReaderFooter 对称：settings 变了就要重建 mode_list / 重算 has_no_mode，
            -- 否则恢复后 mode_list 仍是 xread 定制态，原生书的底栏显示/切换会错乱
            footer.mode_list = {}
            for i = 0, #footer.mode_index do
                footer.mode_list[footer.mode_index[i]] = i
            end
            if footer.set_has_no_mode then footer:set_has_no_mode() end
            if footer.updateFooterTextGenerator then footer:updateFooterTextGenerator() end
            -- 还原原来的显示模式（xread 里可能被切成 off / page_progress）
            local orig_mode = self._footer_orig_mode
            self._footer_orig_mode = nil
            if footer.applyFooterMode and orig_mode ~= nil then
                footer:applyFooterMode(orig_mode)
            end
            if footer.updateFooterContainer then footer:updateFooterContainer() end
            -- 退出本书时把书内夜晚改过的页脚颜色还原成默认（白底黑字），
            -- 否则同一 ReaderUI 实例的底栏会留着白字，下本书的白色页脚上看不见
            local Blitbuffer = require("ffi/blitbuffer")
            if footer.footer_content then
                footer.footer_content.background = Blitbuffer.COLOR_WHITE
            end
            if footer.footer_text then
                footer.footer_text.fgcolor = Blitbuffer.COLOR_BLACK
            end
            if footer.resetLayout then footer:resetLayout(true) end
            self:_footerUpdate(true)   -- 0.6.129：统一出口
        end)
    end

    function XRead:_applyReaderFooter()
        local footer = self.ui and self.ui.view and self.ui.view.footer
        if not footer or not footer.settings then
            if Autotest.enabled() then
                Autotest.log("footer apply: no footer")
            end
            return
        end
        local ok, err = pcall(function()
            -- 0.6.133：把页尾门控下沉到 footer 实例本身。
            --
            -- 0.6.129~0.6.132 只在插件自己的 `_footerUpdate` 出口把 force 降级，
            -- 但 readerfooter.lua 内部还有好几条「绕过插件、直接调
            -- updateFooterText / onUpdateFooter」的路径：
            --   · ReaderFooter:onReaderReady -> rescheduleFooterAutoRefreshIfNeeded 的定时器
            --     -> onUpdateFooter(shouldBeRepainted())  ← 首开/换章时返回 true
            --   · refreshFooter() / 任何 UpdateFooterPage 事件
            -- 它们照样走 force_repaint 分支「只重绘页尾 + 立即局部刷」。模拟器时序
            -- （0.6.133 实测）：开章时正文 paintTo 在 t+0.462，而页尾强刷在 t+0.450 ——
            -- 也就是每次开章仍残留 1 次「页码先于正文」。
            --
            -- 包在实例方法上，谁调用都逃不掉门控：窗口内 force 一律降级为 false
            -- （文本照常重算，交给正文那一帧一起画）。KOReader 在 onReaderReady 里会把
            -- updateFooterText 重新赋成 _updateFooterText，所以每次进这里都核对一次
            -- 当前函数是否已被我们包过，被覆盖就重新包。
            if footer.updateFooterText ~= footer._xread_gated then
                local orig_update = footer.updateFooterText
                if type(orig_update) == "function" then
                    local gated = function(self_footer, force, full)
                        -- 两个参数都要降级：force 走「只画页尾 + 局部刷」，full 走
                        -- 「整屏 ui 刷 ReaderUI」，两者都是「页尾抢先落地」的形态。
                        -- 门控窗口内一律只重算文本，等正文那一帧一起画。
                        if SHARED.footer_gate then
                            if force then force = false end
                            if full then full = false end
                        end
                        return orig_update(self_footer, force, full)
                    end
                    footer._xread_gated = gated
                    footer._xread_gated_orig = orig_update
                    footer.updateFooterText = gated
                end
            end
            -- 备份原始设置（只在第一次进入时），再在副本上改。
            -- 原实现直接把 footer.settings（即 G_reader_settings 里的表）改掉并
            -- saveSetting + flush() 落盘：读一本 xread 的书之后，再打开任何原生
            -- EPUB/TXT，底部栏也被改成「章节名+页码」、时间/电量/百分比全部消失，
            -- 且不会自动恢复（用户原配置已被覆盖）。
            if not self._footer_orig_settings then
                self._footer_orig_settings = shallowCopyTable(footer.settings)
                -- 记下原始显示模式：关掉「页尾页码」时会把 mode 切成 off，
                -- 离开本书时必须还原，否则再打开原生 EPUB 底栏就再也出不来
                self._footer_orig_mode = footer.mode
            end
            local s = shallowCopyTable(footer.settings)
            footer.settings = s
            s.disable_progress_bar = true          -- 去掉进度条
            s.all_at_once = true                   -- 默认只显示一项，必须打开才能同显多项
            -- 关掉默认开启的其它元素，只保留：章节名 + 弹性填充 + 页码
            s.time, s.pages_left, s.percentage = false, false, false
            s.book_time_to_read, s.chapter_time_to_read = false, false
            s.battery = false
            -- 打开需要的三个元素；dynamic_filler 用空格撑满中间，实现左右两端对齐
            s.book_chapter = true
            s.dynamic_filler = true
            s.page_progress = true
            s.book_chapter_max_width_pct = 60      -- 长章节名最多占屏宽 60%，超出省略号截断
            s.order = { "book_chapter", "dynamic_filler", "page_progress" }
            footer:set_mode_index()
            -- set_mode_index 只重建 mode_index（模式名数组），不重建 mode_list（name→index 映射），
            -- 也不重算 has_no_mode、不更新 view.footer_visible。这三样正是决定底栏是否显示的关键，
            -- init() 里是依次做的；这里改 settings 后必须同样补齐，否则底栏「消失」、页码不显示。
            footer.mode_list = {}
            for i = 0, #footer.mode_index do
                footer.mode_list[footer.mode_index[i]] = i
            end
            if footer.set_has_no_mode then footer:set_has_no_mode() end
            footer:updateFooterTextGenerator()
            footer:updateFooterContainer()
            -- 强制把底栏置为可见（切到 page_progress 模式），并触发可见性变化通知，
            -- 让 ReaderView 重新为底栏分配显示空间；
            -- 「正文设置 → 页面管理 → 页尾页码」关掉时改切 off 模式（footer_visible=false，
            -- 正文会把这一行的高度收回去）。
            if self:getSetting("reader_footer", "1") == "0" then
                if footer.mode_list and footer.mode_list.off ~= nil then
                    footer:applyFooterMode(footer.mode_list.off)
                elseif footer.applyFooterMode then
                    footer:applyFooterMode(0)
                end
            elseif footer.applyFooterMode and footer.mode_list.page_progress then
                footer:applyFooterMode(footer.mode_list.page_progress)
            end
            -- updateFooterContainer 重建了 positioner（dimen 为空），必须强制重算布局
            footer:resetLayout(true)
            -- 0.6.128：移除了 0.6.123/0.6.124 的 1.3s 延迟兜底刷新与页尾门控。
            -- 页尾文字的刷新回归 KOReader 原生流程（翻页/渲染时自行 updateFooterText），
            -- 不再人为延迟，避免「页码先于正文」或「正文先出、页码后出」的时序错位。
            -- 注意：这里**不再** G_reader_settings:saveSetting("footer", s) + flush()。
            -- 那两行会把定制永久写进用户全局配置，影响之后打开的所有原生书。
        end)
        if Autotest.enabled() then
            Autotest.log("footer apply: " .. tostring(ok) .. " " .. tostring(err))
        end
        -- 底栏刚被按白底重建：书内夜晚时要把底色/文字色再翻一次
        self:_applyReaderChromeNight()
    end
    -- 扫描 TXT 正文里的 "== 章节标题 ==" 行，构建 页码->章节 映射并注入 KOReader TOC。
    -- HTML 正文：crengine 从 h2 自动生成原生 TOC，无需注入；纯 TXT 才走扫描注入。
    function XRead:_injectTocFromText()
        local ui = self.ui
        local doc = ui and ui.document
        if not (doc and ui.toc) then return end
        if not (doc.file and SHARED.txt_path == doc.file) then return end
        -- 0.6.138：漫画包（CBZ）没有文本层，逐页 getTextFromXPointer 只会白跑
        -- （几百页 × 每帧 25 页的扫描会拖慢首屏和翻页），目录直接用 comic_layout。
        if SHARED.is_comic then return end
        -- 原生 TOC 已有内容（HTML h2）：直接用，不注入
        local native = ui.toc.toc
        if type(native) == "table" and #native > 0 then
            -- crengine 会把 <title> 标签也生成一条「空标题」TOC 条目（通常在 page=1）。
            -- footer 的 book_chapter 通过 getTocTitleByPage 命中的是「本页第一条」，
            -- 空标题条目会让正文底部左侧章节名显示为空。这里过滤掉空标题条目（page 映射不变）。
            local cleaned = {}
            for _, e in ipairs(native) do
                local t = e and e.title
                if type(t) == "string" and t:gsub("%s", "") ~= "" then
                    cleaned[#cleaned + 1] = e
                end
            end
            if #cleaned > 0 then
                ui.toc.toc = cleaned
                self:_footerUpdate(true)   -- 0.6.129：ReaderUI:init 阶段不再单独刷页尾
            end
            if Autotest.enabled() then
                Autotest.log("toc injected: native " .. tostring(#native)
                    .. " cleaned " .. tostring(#cleaned))
            end
            return
        end
        if os.getenv("XREAD_NO_TOC_SCAN") == "1" then return end
        local pages = 0
        pcall(function() pages = doc:getPageCount() or 0 end)
        if pages < 1 then return end
        local items = {}
        local scan  -- 分批扫描，每帧 25 页，避免卡住翻页交互
        scan = function(from)
            if not (self.ui and self.ui.document == doc) then return end  -- 已换书/退出
            local to = math.min(pages, from + 24)
            for p = from, to do
                local ok, found = pcall(function()
                    local x0 = doc:getPageXPointer(p)
                    if not x0 then return nil end
                    local x1 = doc:getPageXPointer(p + 1)   -- 超界返回 nil 时退化为单点
                    local text
                    if x1 then
                        text = doc:getTextFromXPointers(x0, x1)
                    else
                        text = doc:getTextFromXPointer(x0)
                    end
                    if not text or text == "" then return nil end
                    local list = {}
                    for line in text:gmatch("[^\n]+") do
                        local t = line:match("^==%s*(.-)%s*==$")
                        if t and t ~= "" then list[#list + 1] = t end
                    end
                    return list
                end)
                if ok and type(found) == "table" then
                    for _, t in ipairs(found) do
                        items[#items + 1] = { page = p, title = t }
                    end
                end
            end
            if to < pages then
                UIManager:scheduleIn(0.05, function() scan(to + 1) end)
            elseif #items > 0 then
                pcall(function()
                    ui.toc.toc = items
                    self:_footerUpdate(true)   -- 0.6.129：统一出口
                    if Autotest.enabled() then
                        Autotest.log("toc injected: " .. tostring(#items))
                    end
                end)
            end
        end
        UIManager:scheduleIn(1.5, function() scan(1) end)
    end
    -- 退出书籍：清掉“正在阅读”标记，后台缓存下一步就会自己停

    function XRead:onCloseDocument()
        -- 热加载（追加新章节后刷新同一个文件）不算退出书籍
        if SHARED.reloading then return end
        -- 结算本次阅读会话（阅读记录），跳章切换文档时也会走这里，之后由 onReaderReady 重新计时
        if SHARED.read_start and SHARED.book then
            local elapsed = os.time() - SHARED.read_start
            SHARED.read_start = nil
            if elapsed > 0 and elapsed < 12 * 3600 then
                pcall(function() ReadingStats.record(SHARED.book.name, elapsed) end)
            end
        end
        if SHARED.panel then
            local panel = SHARED.panel
            SHARED.panel = nil
            Repaint.close(panel)   -- 0.6.133：整屏压暗层，纯关闭需 full
        end
        -- 文档路径：优先当前阅读器的 ui.document，其次插件实例快照的 self.document。
        -- self.document 是插件实例创建时传入的快照，reloadDocument 之后它会指向
        -- 已关闭的旧对象；只认它会让下面的清理（open_path / txt_path / 首页时钟）全部失效。
        local doc = self.ui and self.ui.document
        local path = (doc and doc.file) or (self.document and self.document.file)
        -- 恢复被 _applyReaderFooter 改写的底栏定制（只影响本实例，不动全局设置）
        self:_restoreReaderFooter()
        if not path then return end
        if SHARED.open_path == path then
            SHARED.open_path = nil
        end
        if SHARED.ui and SHARED.ui.document and SHARED.ui.document.file == path then
            SHARED.ui = nil
        end
        if SHARED.txt_path == path then
            -- 0.6.138 全流程日志：关书（跳章也会走这里，用 switching 区分）
            self:dlog("close_book", "file=%s chapter=%s/%s switching=%s read=%ss",
                tostring(path:match("[^/\\]+$") or path), tostring(SHARED.index),
                tostring(SHARED.chapters and #SHARED.chapters),
                tostring(SHARED.doc_switching or false),
                tostring(SHARED.read_start and (os.time() - SHARED.read_start) or 0))
            -- 退出同步：关书时把当前章上传到云端。放在清空 SHARED.index 之前，
            -- 失败静默（后端刚判定不可达时直接跳过，不让关书卡在网络超时上）。
            self:_uploadProgressOnExit()
            -- 0.6.119：退出时把刚读的书置顶书架缓存。openAtChapter 里的 0.5s 定时
            -- 上报可能因换章/快速退出被打断，这里在真正退出（非跳章）时再兜一次，
            -- 保证返回书架/首页时刚打开的书排在第一位。
            if not SHARED.doc_switching and SHARED.book and self.meta_cache then
                local idx = (tonumber(SHARED.index) or 1) - 1
                if idx < 0 then idx = 0 end
                pcall(function()
                    self.meta_cache:updateShelfProgress(
                        SHARED.book.bookUrl or SHARED.book.name, idx, os.time())
                end)
            end
            SHARED.txt_path = nil
            SHARED.txt_size = nil
            -- 0.6.138：退出书籍（非跳章）时清掉漫画标记与页表，
            -- 否则回书架后再开小说，pageChapterIndex 会拿漫画的页表算章节号。
            -- 0.6.139：换章窗口里不清 —— 换话时旧文档先关，而新文档的
            -- onReaderReady 会按 .cbz 后缀自己复原；清掉反而让新话丢掉漫画状态。
            if not SHARED.doc_switching then
                SHARED.is_comic, SHARED.comic_layout = nil, nil
            end
            restoreEndPopup()
            if BG.job and BG.job.path == path then stopBg("closed book") end
            -- 0.6.116：真正退出书籍（非跳章/非热加载）时清除本书本地分片缓存，
            -- 这样目录页不再残留「已缓存」灰底，缓存样式严格跟随当前是否缓存。
            -- 跳章（doc_switching=true）也走 onCloseDocument，必须排除，否则会把刚
            -- 预缓存的章节清掉，导致来回翻章反复联网。
            -- 0.6.142：关书不再整本删缓存。
            -- 原来的做法让「第二次打开秒开」在跨会话时永远不成立：每次开书都要
            -- 重下当前章 + 后续几章 + 上一章。现在只做三件事：
            --   1) 记下本书最近使用时间（额度回收按它排序）；
            --   2) 裁掉「上次读到位置 ±window」以外的旧分片，占用有上限；
            --   3) 排一次空闲额度回收（正在看书就跳过，回书架才跑）。
            -- 目录灰底的语义也随之变成「本机已有这一章」，不再靠删缓存对齐样式。
            if not SHARED.doc_switching and SHARED.book then
                -- 0.6.150（D8）：真正离开这本书（回书架/开别的书）时先停漫画预取队列：
                --   · terminate 正在下包的子进程并 waitpid 回收（原来只 isSubProcessDone
                --     轮询、从不收尾，切话多了就留一堆僵尸）；
                --   · 顺手删掉 .part 残片，避免被下次的 junk 清理当成半成品。
                -- 跳章/换话（doc_switching）不清：同一条队列要继续给新话打前站。
                pcall(function() self:_cancelComicPrefetch("close_book") end)
                local cc = self.chapter_cache
                -- 位置取「正在读的那一章」：index 是当前章，doc_first 是本次
                -- 拼进 TXT 的第一章（两者一般相同，取不到就跳过裁剪，别乱删）。
                local idx = tonumber(SHARED.index) or tonumber(SHARED.doc_first)
                if cc then
                    pcall(function() cc:touch(SHARED.book) end)
                    if idx then
                        pcall(function()
                            cc:trimBook(SHARED.book, idx,
                                tonumber(self:getSetting("chapter_cache_window", 20)) or 20)
                        end)
                    end
                    pcall(function()
                        cc:gcSoon(tonumber(self:getSetting("chapter_cache_mb", 64)) or 64)
                    end)
                    -- 0.6.143：漫画包按「留最近几话 + 总额」回收，只删包不动 _.comic
                    if SHARED.is_comic then
                        pcall(function() self:trimComicCache(SHARED.book, idx) end)
                    end
                end
            end
        end
    end
    -- 读到本批末尾：若磁盘上已经追加了新章节，就热加载让用户接着往下翻
    function XRead:onEndOfBook()
        local doc = self.ui.document
        if not doc or not doc.file then return end
        local path = doc.file
        if SHARED.txt_path ~= path then return end
        -- 读到末尾前再兜一次：任何路径把 end_document_action 恢复成别的值时，
        -- KOReader 会在最后一页执行原生结束动作（打开文件管理器/下一本），
        -- 真机表现就是连续翻页突然闪回书架。
        disableEndPopup()
        local size = fileSize(path)
        logger.dbg("xread EndOfBook", path, "size", tostring(size), "loaded", tostring(SHARED.txt_size))
        if SHARED.txt_size and size > SHARED.txt_size + 512 then
            SHARED.txt_size = size
            -- 0.6.105：这些新章马上会被 hotReload 加载进文档，同步更新 doc_last，
            -- 否则 pageChapterIndex 仍按旧章数换算，翻页/工具栏/目录的章节号会错位，
            -- 且翻页桥算「下一章」会用旧的 last+1 重复打开已有章节。
            if SHARED.file_last and SHARED.file_last > (SHARED.doc_last or 0) then
                SHARED.doc_last = SHARED.file_last
            end
            UIManager:nextTick(function() hotReload(self.ui, path) end)
            return true
        end
        local job = BG.job
        if job and job.path == path and job.next <= job.last then
            job.want_reload = true
            -- 静默等后续章节：补齐后 auto-reload 会自动接上，不弹提示打断阅读
            logger.info("xread end of book, waiting for next chunks")
            return true
        end
        -- 0.6.111 根本性修复：本批（预缓存 N 章）已读完，但全书还有后续章节时，
        -- 直接开下一批继续读，不再误弹「已到本书最后一章」。
        -- 这是「预缓存 5 章就只能在这 5 章里来回翻」的直接原因：
        -- 翻页桥只 patch 了 ui.paging，而 xread 的 HTML 书走 ui.rolling、桥从未安装，
        -- 末尾翻页落到原生 EndOfBook；这里作为可靠兜底继续换章。
        local last_ch = tonumber(SHARED.doc_last) or 0
        local total_ch = type(SHARED.chapters) == "table" and #SHARED.chapters or 0
        -- 0.6.138 全流程日志：读到本批末尾时的判断依据（漫画靠它续话）
        self:dlog("end_of_book", "doc_last=%s total=%s comic=%s size=%s",
            tostring(SHARED.doc_last), tostring(total_ch),
            tostring(SHARED.is_comic or false), tostring(size))
        -- 0.6.116：往后续章也要跳过 isVolume 卷标题（无正文），
        -- 否则序章读完 → 落到「第一卷 紫霞宗」卷节点 → 取空正文弹「没有获取到正文」。
        local next_readable = (total_ch > 0 and last_ch < total_ch)
            and XUtil.resolveReadableIndex(SHARED.chapters, last_ch + 1, 1) or nil
        if next_readable and not SHARED._chapter_turning then
            local target = next_readable
            self:_beginChapterTurn("end_of_book")   -- 0.6.132：闭环，onReaderReady 解锁
            if Autotest.enabled() then
                Autotest.logf("end_of_book continue from=%s to=%s total=%s",
                    tostring(last_ch), tostring(target), tostring(total_ch))
            end
            UIManager:nextTick(function()
                self:runQuiet(function()
                    -- 0.6.149（D11）：本批续章同样走异步预取，不在 UI 线程同步抓正文；
                    -- 落点固定到下一批第一章第一页。
                    self:_openChapterPrefetched(SHARED.book, SHARED.chapters, target, nil, "start")
                end)
            end)
            return true
        end
        -- 真正的全书末章：同样吞掉事件。
        -- 不能让 KOReader 落回自带的「文档结束」动作（可能配置成打开文件管理器/下一本），
        -- 否则正文里连续点下一页会突然闪回书架。退出请走工具栏「书架 / 首页」。
        -- 但完全静默会让人误以为"翻页失灵/卡死"，所以第一次到底给一次轻提示。
        if self._end_notified_path ~= path then
            self._end_notified_path = path
            UIManager:nextTick(function()
                pcall(function()
                    self:showInfo(_("已到本书最后一章"))
                end)
            end)
        end
        logger.info("xread end of book, no more chunks; swallow end action")
        return true
    end
    -- 返回书架：先退出书籍，回到文件管理器，再把书架弹出来

    function XRead:closeBookToShelf()
        -- 验收标记：仅供 tests/ 判定返回书架链路是否执行（生产环境不输出）
        if Autotest.enabled() then
            Autotest.log("close_book_to_shelf done")
        end
        local ui = self.ui
        -- 切换界面的瞬间屏蔽一下触摸，避免这一下的“抬手”被新界面当成点击
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        UIManager:nextTick(function()
            -- 关书与重建书架必须在同一个 UI tick 内完成。
            -- 之前先盖书架 → 延时 0.15s 关书 → 再延时 0.4s 补书架，
            -- 中间两次 repaint 会把 KOReader 文件管理器露出来（闪现 xread_books）。
            -- onHome 会关书并重新拉起文件管理器；只 close 的话整个 UI 会一起退出。
            if ui and ui.document then
                if ui.onHome then
                    ui:onHome()
                else
                    ui:onClose()
                end
            end
            -- 关书后立刻盖书架：同一 tick 内入窗，
            -- UIManager 下一次 repaint 直接画书架，不再经过文件管理器那一帧
            local fm = SHARED.fm
            if fm and fm.openShelf then
                pcall(function() fm:openShelf() end)
            else
                pcall(function() self:openShelf() end)
            end
        end)
    end
    -- 返回我的首页：与 closeBookToShelf 同思路——先把首页盖到最上层，再关书，
    -- 避免关书露出文件管理器闪现。供正文工具栏顶部「首页」按钮使用。
    function XRead:closeBookToHome()
        if Device.input and Device.input.inhibitInputUntil then
            Device.input:inhibitInputUntil(0.8)
        end
        UIManager:nextTick(function()
            local ui = self.ui
            -- 先把遗留首页收干净。HomeView 内部还留着 live_widget 时，
            -- show 会走「原地更新」并返回那个旧实例；旧实例若在文件管理器下面，
            -- 真机就表现为点首页没反应 / 只闪一下别的页面。
            self:_stopHomeTicker()
            if self._home_view and not self._home_view._miu_closed then
                pcall(function() UIManager:close(self._home_view) end)
            end
            pcall(function() MiuiHome.close() end)
            self._home_view = nil
            SHARED.home_view = nil
            -- 先在 ReaderUI 还盖满屏幕时把新首页建好（此刻入栈但看不见），
            -- 再关书：同一 tick 内只会有一次重绘，直接落在新首页上。
            pcall(function() self:showHome(self._home_shelf_page or 1) end)
            if ui and ui.document then
                if ui.onHome then
                    ui:onHome()
                else
                    ui:onClose()
                end
            end
            -- 0.6.111 关键修复：只有在首页确实同步建成时，才关掉 onHome 拉起的文件管理器。
            -- showHome 在本地无书架缓存时会走 withBackend 异步分支直接 return、此刻首页未建；
            -- 若此时仍无条件关 FM，关书 + 关 FM 后窗口栈变空 → KOReader 打印
            -- "No dialogs left to show" 并退出（与 0.6.110 换账号退出同构）。
            -- 保留 FM 兜底：异步首页建成后由 showHome 自己的单实例收尾关旧建新、盖到最上。
            local view = self._home_view
            local home_ready = view and not view._miu_closed and UIManager:isWidgetShown(view)
            if home_ready then
                -- onHome 把文件管理器放到栈顶，盖住了刚建好的首页：关掉它让首页露出
                local FM = nil
                pcall(function() FM = require("apps/filemanager/filemanager") end)
                if FM and FM.instance and UIManager:isWidgetShown(FM.instance) then
                    pcall(function() Repaint.close(FM.instance) end)   -- 0.6.133：整屏面板，需 full
                end
                -- 首页若被意外挤下去（仍存活），重新置顶
                if not UIManager:isWidgetShown(view) then
                    pcall(function() UIManager:show(view) end)
                end
            end
        end)
    end
end

return M
