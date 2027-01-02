-- xread/quick/local_books.lua —— 本地书架与本地书打开链路（自 feature_quick_actions 拆出）。
local Autotest = require("xread.core.autotest")
local Context = require("xread.core.context")
local Err = require("xread.core.err")
local MessageBox = require("xread.panels.message_box")
local MiuiShelf = require("xread.uikit.full_shelf_view")
local Plog = require("xread.core.plog")
local Repaint = require("xread.uikit.repaint")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local lfs = require("libs/libkoreader-lfs")
local LocalIndex = require("xread.quick.local_index")
local Timer = require("xread.core.timer")
local M = {}
function M.setup(env)
    local XRead = env.XRead; local _whenReaderPainted; local api = {}
    local SHARED = env.SHARED
    local BookExport = env.Ctx and env.Ctx.BookExport
    function api.openLocalBook(self, path, after_open)
        if not path or path == "" then
            if after_open then after_open() end
            return
        end
        -- 连点两本本地书时后一次接管前一次：旧任务的 doOpen / 延迟回调不能再切换文档或关闭新书的书架。
        local open_gen = (self._local_open_gen or 0) + 1
        self._local_open_gen = open_gen
        local function still_current() return self._local_open_gen == open_gen end
        local function deliver_after_open()
            if after_open and still_current() then after_open() end
        end
        -- 关书回调，退出时直接回「我的首页」。
        SHARED.session:set("local_reading", path)
        local ReaderUI = require("apps/reader/readerui")
        local tries = 0
        local function doOpen()
            if not still_current() then return end
            tries = tries + 1
            if Context.current(self) and Context.current(self).document then
                -- 已经在阅读器里：直接换文档，不用重建 ReaderUI
                if Context.current(self).document.file == path then
                    local tf = io.open(path, "a")
                    if tf then tf:close() end
                end
                Context.current(self):switchDocument(path, true)
                -- 换文档分支也要等新文档就绪再关本地书架： switchDocument 之后 document 短暂还是旧文档，立刻 after_open 会
                -- 把书架关掉、露出下面的首页（就是「闪现我的首页」那一帧）。
                if after_open then _whenReaderPainted(self, deliver_after_open, 0, path) end
                return
            end
            if ReaderUI.instance ~= nil and tries < 20 then
                Timer.fire("local_books", 0.15, doOpen, Timer.app_scope())   -- 旧 ReaderUI 还在拆除，等它收完
                return
            end
            if ReaderUI.instance ~= nil and after_open then
                -- 重试耗尽：旧阅读器一直不拆，此时也别把书架永久留在栈里
                Timer.next_tick(deliver_after_open, Timer.app_scope())
            end
            Err.safe("misc", "quick.reader.show", nil, function() ReaderUI:showReader(path, nil, true) end)
            -- showReaderCoroutine 内部先 forceRePaint、再 nextTick 建阅读器； 关本地书架必须等阅读器真的上屏，否则关早了会露出下面的首页一帧
            -- （用户反馈「本地书架打开书籍，闪现我的首页页面」）。
            if after_open then _whenReaderPainted(self, deliver_after_open, 0, path) end
        end
        Timer.next_tick(doOpen, Timer.app_scope())
    end
    -- 等到阅读器真正就绪、并且已经在窗口栈上，再执行回调（关本地书架）。 判定：ReaderUI.instance 有 document 且被 UIManager 显示；带 expected
    -- 时还要求 当前文档已经是目标文件（switchDocument 之后旧文档还会停留一小会儿）。 再多等两拍，确保正文首帧已经落到屏幕上。最多等 ~3s，超时也照常回调，
    -- 绝不把书架永久留在栈里。
    function _whenReaderPainted(self, callback, tries, expected)
        tries = tonumber(tries) or 0
        local ok_ui, ReaderUI = Err.safe("misc", "quick.readerui.load", nil, require, "apps/reader/readerui")
        local inst = ok_ui and ReaderUI and ReaderUI.instance
        local same_doc = (expected == nil) or (inst and inst.document and inst.document.file == expected)
        local ready = inst and inst.document and UIManager:isWidgetShown(inst) and same_doc
        if ready then
            Timer.fire("local_books", 0.25, function()
                Timer.next_tick(function() Err.safe("misc", "quick.callback.next", nil, callback) end, Timer.app_scope())
            end, Timer.app_scope())
            return
        end
        if tries >= 60 then
            Err.safe("misc", "quick.callback", nil, callback)
            return
        end
        Timer.fire("local_books", 0.05, function() _whenReaderPainted(self, callback, tries + 1, expected) end, Timer.app_scope())
    end
    -- 本地书架，用户想直接回首页得再点几层。这里给该阅读器实例挂一个 onClose 前置： 只要这本是从本地书架打开的，就改走 closeBookToHome。
    -- 注意：closeBookToHome 内部会调 ui:onHome / ui:onClose，用 _local_exit_busy 防止递归。
    function api._installLocalExitHome(self)
        local ui = Context.current(self)
        if not ui or ui._xread_local_exit_hooked then return end
        ui._xread_local_exit_hooked = true
        local orig_close = ui.onClose
        ui.onClose = function(ui_self, ...)
            local doc = ui_self and ui_self.document
            local is_local_doc = SHARED.session:get("local_reading") and doc and doc.file == SHARED.session:get("local_reading")
            -- 换文档（switchDocument）内部会先调一次 onClose(false)，那不是用户退出：
            -- 不能拦截，否则会排一个延后的 closeBookToHome，把刚打开的新书立刻关掉。
            if not is_local_doc or SHARED.tasks:get("doc_switching") or SHARED.session:get("reloading")
                or self._local_exit_busy then
                local ret = orig_close(ui_self, ...)
                if self._local_exit_busy then self._local_exit_busy = nil end
                return ret
            end
            SHARED.session:set("local_reading", nil)
            self._local_exit_busy = true
            -- 再等两拍：第一拍让这次 Back/关书事件彻底走完，第二拍再建首页并关书， 避免在同一帧里既拆阅读器又建首页（旧版会闪文件管理器）。
            Timer.next_tick(function()
                Timer.next_tick(function()
                    Err.safe("misc", "quick.close.to_home", nil, function() SHARED.services.reader_close.closeBookToHome(self) end)
                end, Timer.app_scope())
            end, Timer.app_scope())
            return true
        end
        self._local_exit_busy = nil
    end
    -- 本地封面文件：导出目录里和 EPUB 同名的 `<书名>.cover.png`。 导出/补抓成功后就落一份，删书时跟着 EPUB 一起删。
    local LOCAL_COVER_W, LOCAL_COVER_H = 400, 600
    -- 本地书架按扩展名不区分大小写扫描（.epub/.EPUB 都可读），
    -- 封面路径和展示标题也必须用同一口径，否则大写扩展名永远配不到书架封面。
    local function stripEpubExt(path)
        return (tostring(path or ""):gsub("%.[eE][pP][uU][bB]$", ""))
    end
    local function localCoverOf(epub_path)
        local p = stripEpubExt(epub_path) .. ".cover.png"
        return lfs.attributes(p, "mode") == "file" and p or nil
    end
    --- 本地 EPUB 对应的「我的书架」条目（按导出文件名反查，名字规则在 BookExport 里）
    function api.localShelfBook(self, name)
        if not name or name == "" then return nil end
        local ok, books = Err.safe("misc", "quick.shelf.load", nil, function() return self.meta_cache:getShelf() end)
        if not ok or type(books) ~= "table" then return nil end
        for _, b in ipairs(books) do
            local stem
            Err.safe("misc", "quick.export.basename", nil, function() stem = BookExport:baseName(b) end)
            if stem == name then return b end
        end
        return nil
    end
    -- - 把「我的书架」那本书的封面存到本地 EPUB 旁边（有缓存直接拷，没有就异步抓一次）。 存成文件而不是每次都去封面缓存里找：缓存按尺寸命名、还会被清，
    -- 本地书是长期文件，封面得跟着它一起在。
    function api.saveLocalCover(self, book, epub_path, callback)
        local function done(p) if callback then Err.safe("misc", "quick.callback.p", nil, callback, p) end end
        if not book or not epub_path or epub_path == "" then return done(nil) end
        local existing = localCoverOf(epub_path)
        if existing then return done(existing) end
        local dest = stripEpubExt(epub_path) .. ".cover.png"
        local function write(src)
            if not src then return done(nil) end
            local fin = io.open(src, "rb")
            if not fin then return done(nil) end
            local data = fin:read("*a")
            fin:close()
            if not data or #data < 100 then return done(nil) end
            local tmp = dest .. ".tmp." .. tostring({}):match("0x%x+")
            local fout = io.open(tmp, "wb")
            if not fout then return done(nil) end
            local wrote = fout:write(data)
            local closed = fout:close()
            if not wrote or not closed or not os.rename(tmp, dest) then
                Err.safe("misc", "quick.rm.tmp", nil, os.remove, tmp)
                return done(nil)
            end
            done(localCoverOf(epub_path))
        end
        local cached
        Err.safe("misc", "quick.cover.path", nil, function() cached = self.cover_cache:anyPathFor(book) end)
        if cached then return write(cached) end
        if not SHARED.services.cover then return done(nil) end
        local ok = Err.safe("misc", "quick.cover.prepare", nil, function()
            SHARED.services.cover._fetchCoverAsync(self, book, LOCAL_COVER_W, LOCAL_COVER_H, write)
        end)
        if not ok then done(nil) end
    end
    -- 「本地阅读」：本机导出的书（正文「下载」导出的 EPUB）用书架同款网格页展示， 标题就叫「本地阅读」。以前是一个竖排列表弹窗，跟书架风格不统一。
    function api.showLocalBooks(self)
        if type(self.hideKindleStatusBar) == "function" then
            Err.safe("misc", "quick.hide_kindle_bar", nil, self.hideKindleStatusBar, self, false)
        end
        local _dir, files = LocalIndex.listExportedBooks()
        local existing = self._local_view
        if existing and existing._miu_closed then existing = nil; self._local_view = nil end
        if #files == 0 then
            if existing then Err.safe("misc", "quick.view.close", nil, function() UIManager:close(existing) end); self._local_view = nil end
            SHARED.services.feedback.showInfo(self, _("暂无本机导出的书（在正文里按「下载」导出）"))
            return
        end
        local miui_books = {}
        local pending_cover = {}
        for i, f in ipairs(files) do
            local bytes = tonumber(f.size) or 0
            local kb = math.max(1, math.floor(bytes / 1024 + 0.5))
            local title = stripEpubExt(f.name)
            local mbook = {
                title = title,
                author = (bytes >= 1024 * 1024)
                    and T(_("%1 MB"), string.format("%.1f", bytes / (1024 * 1024)))
                    or T(_("%1 KB"), tostring(kb)),
                file = f.path,                 -- 有 file 就画「已下载」角标
                bookId = tostring(f.path),
                _xread_local = f.path,
                cover_path = localCoverOf(f.path),
            }
            miui_books[i] = mbook
            -- 没有随书封面：先借「我的书架」同名的封面；连缓存都没有就排队异步抓
            if not mbook.cover_path then
                local shelf_book = api.localShelfBook(self, title)
                if shelf_book then
                    local cached
                    Err.safe("misc", "quick.cover.path.shelf", nil, function() cached = self.cover_cache:anyPathFor(shelf_book) end)
                    if cached then
                        mbook.cover_path = cached
                    else
                        pending_cover[#pending_cover + 1] = { mbook = mbook, shelf = shelf_book }
                    end
                end
            end
        end
        local view = existing
        if view then view:updateBooks(miui_books) else
        -- opening=true：紧接着就要开阅读器，别再整屏重刷一次首页， 否则关本地书架 → 首页露一帧 → 阅读器才起来，表现为「闪一下首页」。
        local function closeView(opening)
            self._local_view = nil
            if view then Err.safe("misc", "quick.repaint.close", nil, function() Repaint.close(view) end) end
        end
        -- 「返回」= 关掉本地阅读页 + 回到我的首页（不是回退到下面的旧画面）
        self._local_back = function()
            closeView()
            SHARED.services.home.openHome(self)
        end
        view = MiuiShelf.show{
            books = miui_books,
            title = _("本地书架"),
            page = 1,
            layout_mode = SHARED.services.settings_log.shelfLayoutMode(self),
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
                api.openLocalBook(self, path, function()
                    if Autotest.enabled() then
                        Autotest.log("local_open reader_ready close_shelf=1")
                        Autotest.flush()
                    end
                    closeView(true)
                end)
            end,
            -- 长按删本地文件：本地书架以前没有任何删除入口， 只能去 KOReader 文件管理器里自己翻目录。
            on_hold = function(mbook)
                api.confirmDeleteLocalBook(self, mbook and mbook._xread_local)
            end,
            on_back = function()
                local back = self._local_back
                if back then back() end
            end,
            -- 单页/首页再往左、末页再往右都回「我的首页」。原来没传这个回调，
            -- full_shelf_view 判定箭头无目标 → 画成灰色且不挂手势，1/1 时完全点不动。
            on_swipe_back = function()
                local back = self._local_back
                if back then back() end
            end,
            on_close = function() self._local_view = nil end,
        }
        end
        self._local_view = view
        -- 缺封面的后台补：网络段在 fork 里跑完再刷新网格， 顺带把封面存到 EPUB 旁边，下次离线进来也有图。
        if #pending_cover > 0 then
            Timer.fire("local_books", 0.4, function()
                for _i, item in ipairs(pending_cover) do
                    api.saveLocalCover(self, item.shelf, item.mbook._xread_local, function(path)
                        if not path then return end
                        item.mbook.cover_path = path
                        local v = self._local_view
                        if v and not v._miu_closed and type(v.updateItems) == "function" then
                            v:updateItems()
                        end
                    end)
                end
            end, Timer.app_scope())
        end
    end
    --- 删除本地导出的 EPUB（连同随附封面），只动本机文件，不动服务器上的书。
    function api.confirmDeleteLocalBook(self, path)
        path = tostring(path or "")
        if path == "" then return end
        -- UIManager，框一消失就恢复，和「我的书架」删除保持一致。
        local prev = self._local_delete_box
        if prev and UIManager:isWidgetShown(prev) then
            Plog.dlog("delete_local", "dedupe %s", path)
            return
        end
        -- 本地书架直接以文件系统为准：文件已被外部删除/上一轮已删时，旧卡片不弹确认框，
        -- 直接重扫刷新，避免再出现「点删除后报失败」的残留卡片。
        if lfs.attributes(path, "mode") ~= "file" then
            Plog.dlog("delete_local", "absent refresh %s", path)
            self._local_delete_box = nil
            api.showLocalBooks(self)
            return nil
        end
        -- 只显示书名，不展示本机完整路径（/mnt/us/documents/xread/… 又长又没用）。
        local name = path:match("([^/\\]+)%.[eE][pP][uU][bB]$") or path:match("([^/\\]+)$") or _("这本书")
        local box = MessageBox.confirm{
            title = _("删除书籍"),
            msg = T(_("删除本机的「%1」？"), name),
            note = _("服务器上的书和阅读进度不受影响。"),
            ok_text = _("删除"),
            dismissable = false,
            sticky = true,
            callback = function(ok)
                if not ok then return end
                -- os.remove 成功返回 true；pcall 只说明「没抛异常」， 所以要看返回值本身，否则删不掉也会报成功。
                local ok_rm, res = Err.safe("misc", "quick.remove", nil, os.remove, path)
                local removed = ok_rm and res ~= nil and res ~= false
                -- 仅在 EPUB 确认删除成功后再删随书封面；删除失败时书还在，封面必须保留。
                if removed then
                    local cover = localCoverOf(path)
                    if cover then Err.safe("misc", "quick.cover.remove", nil, os.remove, cover) end
                end
                if Autotest.enabled() then
                    Autotest.logf("local_book_deleted path=%s ok=%s",
                        tostring(path), tostring(removed))
                    Autotest.flush()
                end
                local still_exists = lfs.attributes(path, "mode") == "file"
                -- 确认框在回调返回后才真正 close（live 也到那时才释放）；下一拍再重开列表与提示，
                -- 否则 sticky 确认框会把「删除失败」「暂无本机导出的书」提示吞掉。
                Timer.next_tick(function()
                    self._local_delete_box = nil
                    -- 重开列表：删完立刻看到结果，不留一张点不开的空卡片
                    api.showLocalBooks(self)
                    if not removed and still_exists then
                        SHARED.services.feedback.showInfo(self, _("删除失败"))
                    end
                end, Timer.app_scope())
            end,
        }
        self._local_delete_box = box
        return box
    end
    SHARED.services.local_books = api
end
return M
