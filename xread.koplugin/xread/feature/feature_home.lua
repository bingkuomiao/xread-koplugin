-- xread.koplugin/xread/home.lua
local Safe = require("xread.core.err").scope("featurehome")
local Context = require("xread.core.context")
local MessageBox = require("xread.panels.message_box")
local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Screen = require("device").screen
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Layout = require("xread.uikit.layout")
local MiuiHome = require("xread.home.home_view")
local HeroInfo = require("xread.home.hero_info")
local Repaint = require("xread.uikit.repaint")
local ProgressToast = require("xread.panels.progress_toast")
local ActivityStatus = require("xread.core.activity_status")
local Err = require("xread.core.err")
local WallClock = require("xread.core.timer")
local Night = require("xread.reader.reader_night")
local Subproc = require("xread.core.subproc")
local Json = require("xread.core.json")
local M = {}
-- 首页重建合并窗口（秒）
local HOME_REBUILD_MIN_INTERVAL = 0.6
local function norm_time(v)
    v = tonumber(v) or 0
    return (v > 0 and v < 1e12) and v * 1000 or v
end
local function now_ms() return os.time() * 1000 end
local function cloneClientForChild(src)
    if type(src) ~= "table" then return nil end
    local c = {}
    for k, v in pairs(src) do
        if type(v) ~= "function" and k ~= "auth_sink" and k ~= "_reauthorizing" then
            c[k] = v
        end
    end
    c.auth_sink = nil
    local mt = getmetatable(src)
    if mt then setmetatable(c, mt) end
    return c
end
--- 0.7.51：同步时把本地当前书架顺序经 bookshelf/order 推给后端。
local function orderUrls(books)
    local out = {}
    for _i, b in ipairs(books or {}) do
        local u = tostring(type(b) == "table" and (b.bookUrl or "") or "")
        if u ~= "" then out[#out + 1] = u end
    end
    return out
end
local function sameUrls(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end
local scheduleOrderIdle
local function runSilentOrderSync(self)
    if Subproc.in_child or Autotest.enabled() then return end
    local meta, client = self.meta_cache, self.client
    if not (meta and meta:orderDirty()) then self._silent_order_fails = 0 return end
    if self._silent_order_running then self._silent_order_again = true return end
    if not (client and client.accessToken) then return end
    local urls = orderUrls(meta:getShelf(nil))
    if #urls == 0 then meta:clearOrderDirty() return end
    self._silent_order_running = true
    self._silent_order_again = false
    logger.info("xread silent_order start n=" .. tostring(#urls))
    local path = Subproc.tmpPath("order", "json")
    local function finish(ok, data)
        self._scheduleIdle("home.silent_order_apply", function()
        self._silent_order_running = false
        if ok and type(data) == "table" and type(data.books) == "table" and #data.books > 0 then
            self._silent_order_fails = 0
            Safe.safe(function()
                local current = meta:getShelf(nil) or {}
                if sameUrls(orderUrls(current), urls) then meta:clearOrderDirty() end
                meta:putShelf(meta:mergeShelf(data.books, current) or data.books)
            end)
            logger.info("xread silent_order ok dirty=" .. tostring(meta:orderDirty()))
            if meta:orderDirty() then self._silent_order_again = true end
            if self._silent_order_again then
                self._silent_order_again = false
                scheduleOrderIdle(self, 0.4)
            end
            return
        end
        self._silent_order_fails = (self._silent_order_fails or 0) + 1
        logger.warn("xread silent_order fail count=" .. tostring(self._silent_order_fails))
        if self._silent_order_again then
            self._silent_order_again = false
            scheduleOrderIdle(self, 0.4)
        elseif self._silent_order_fails <= 3 then
            scheduleOrderIdle(self, 4 * (2 ^ (self._silent_order_fails - 1)))
        end
        end, { quiet = 1.5, max_wait = 10, step = 0.3, first = 0.1 })
    end
    local pid = Subproc.start{ path = path, log_tag = "home.order", child = function()
        local ok, res = Err.safe("misc", "home.order.run", nil, function() return client:reorderBooks(urls) end)
        local ok_enc, text = Err.safe("misc", "home.order.enc", nil,
            function() return Json.encode({ ok = ok, data = ok and res or nil }) end)
        Subproc.writeAtomic(path, ok_enc and text or '{"ok":false}')
    end }
    if not pid then
        -- fork 不可用时不退回 UI 线程同步排序（会冻结整机），按失败交给退避重试。
        finish(false, "无法启动排序进程")
        return
    end
    Subproc.watch(pid, { path = path, interval = 0.2, first = 0.08, timeout = 18,
        timeout_reason = "连接超时", exit_reason = "请求进程无响应",
        on_result = function(text)
            local okd, res = Err.safe("misc", "home.order.dec", nil, function() return Json.decode(text) end)
            finish(okd and type(res) == "table" and res.ok == true, type(res) == "table" and res.data or nil)
        end,
        on_fail = function() finish(false, nil) end })
end
-- 0.7.59：静默排序的三处重排收口到同一空闲调度入口（quiet=2.0，max_wait=30 防饿死）
scheduleOrderIdle = function(self, first) self._scheduleIdle("home.silent_order", function() runSilentOrderSync(self) end, { quiet = 2.0, max_wait = 30, step = 0.5, first = tonumber(first) or 1.2 }) end
local function scheduleSilentOrderSync(self, delay)
    if Subproc.in_child or Autotest.enabled() or not self.meta_cache then return end
    self._silent_order_fails = 0
    logger.info("xread silent_order schedule delay=" .. tostring(delay or 1.2))
    scheduleOrderIdle(self, delay)
end
local function syncRemoteOrder(client, remote, local_books)
    local remote_order, remote_set = {}, {}
    for _, b in ipairs(remote or {}) do
        local u = tostring(type(b) == "table" and (b.bookUrl or "") or "")
        if u ~= "" and not remote_set[u] then
            remote_set[u] = true
            remote_order[#remote_order + 1] = u
        end
    end
    local local_order, local_seen = {}, {}
    for _, b in ipairs(local_books or {}) do
        local u = tostring(type(b) == "table" and (b.bookUrl or "") or "")
        if remote_set[u] and not local_seen[u] then
            local_seen[u] = true
            local_order[#local_order + 1] = u
        end
    end
    if #local_order == 0 or #local_order ~= #remote_order then return false, nil end
    local same = true
    for i = 1, #remote_order do
        if local_order[i] ~= remote_order[i] then same = false break end
    end
    if same then return false, nil end
    local ok_ord, ord = Err.safe("misc", "home.sync.order", nil,
        function() return client:reorderBooks(local_order) end)
    if ok_ord and type(ord) == "table" and type(ord.books) == "table" and #ord.books > 0 then
        return true, ord.books
    end
    return false, nil
end
function M.setup(env)
    local XRead = env.XRead; local _watchMenuCloseRepaint; local SHARED = env.SHARED; local api = SHARED.services.home or {}; SHARED.services.home = api
    function api.heroInfo(self, hero_book, cover_paths) return HeroInfo.build(self, hero_book, cover_paths, SHARED) end
    SHARED.scheduleSilentOrderSync = function(plugin, delay)
        scheduleSilentOrderSync(plugin, delay)
    end
    api.openHome = function(self)
        SHARED.scheduleSilentOrderSync(self, 0.5)
        if not (Context.current(self) and Context.current(self).document) then
            SHARED.services.reader_close.releaseReadingState(self, "open_home", true)
        end
        -- 本地已有书架缓存直接渲染；首次无缓存才联网（先 2.5s 探活）。
        local cached = self.meta_cache:getShelf(nil)
        if cached and #cached > 0 then
            SHARED.services.home.showHome(self)
            return
        end
        -- 首次使用、本地没有缓存：唯一必须联网的情况，先做 2.5s 探活
        SHARED.services.backend.withBackend(self, function()
            SHARED.services.backend.runQuiet(self, function()
                if SHARED.services.backend.ensureLogin(self) then SHARED.services.home.showHome(self) end
            end)
        end)
    end
    local _auto_env = os.getenv("XREAD_AUTOTEST")
    local _flow_env = os.getenv("XREAD_AUTOTEST_FLOW")
    if (_auto_env and _auto_env ~= "") or (_flow_env and _flow_env ~= "") then
        local ok_dev, dev_home = Err.safe("misc", "autotest.home.load", nil,
            require, "dev.autotest_home_flow")
        if ok_dev and dev_home and dev_home.install then
            dev_home.install(env)
        end
    end
    local function precise_now()
        local ok, socket = Err.safe("misc", "home.socket", nil, require, "socket")
        if ok and socket and socket.gettime then return socket.gettime() end
        return os.time()
    end
    api.rebuildHomeNow = function(self)
        if self._opening_book or SHARED.open_path then return end
        if self._shelf_view and not self._shelf_view._miu_closed then return end
        if not (self._home_view and not self._home_view._miu_closed) then return end
        self._home_rebuild_at = precise_now()
        Err.safe("misc", "home.show", nil, function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
    end
    api.refreshHomeIfOpen = function(self)
        if self._opening_book or SHARED.open_path then return end
        if self._shelf_view and not self._shelf_view._miu_closed then return end
        if not (self._home_view and not self._home_view._miu_closed) then return end
        local now = precise_now()
        local last = tonumber(self._home_rebuild_at) or 0
        local elapsed = now - last
        if elapsed < HOME_REBUILD_MIN_INTERVAL then
            -- 刚重建过：撤销上一个待执行的合并重建，按最新状态再排一次
            Repaint.debounce("home.rebuild", HOME_REBUILD_MIN_INTERVAL - elapsed, function()
                api.rebuildHomeNow(self)
            end)
            return
        end
        Repaint.cancel("home.rebuild")
        api.rebuildHomeNow(self)
    end
    local function loginAsync(plugin, address, username, password, cb)
        local done = false
        local function finish(ok, data)
            if done then return end
            done = true
            Err.safe("misc", "home.login.cb", nil, function() cb(ok, data) end)
        end
        local path = Subproc.tmpPath("login", "json")
        local pid = Subproc.start{ path = path, log_tag = "home.login", child = function()
            local ok, res, err_text = Err.safe("misc", "home.login.run", nil, function()
                local c = cloneClientForChild(plugin and plugin.client)
                if not c then error("客户端未初始化", 0) end
                c.address = tostring(address or "")
                c.username, c.password = username, password
                c.accessToken, c.secureKey, c.userNS = nil, nil, nil
                c:login(username, password)
                return { token = c.accessToken, secureKey = c.secureKey, userNS = c.userNS }
            end)
            local text
            if ok and type(res) == "table" then
                local ok_enc, enc = Err.safe("misc", "home.login.enc", nil,
                    function() return Json.encode({ ok = true, token = res.token,
                        secureKey = res.secureKey, userNS = res.userNS }) end)
                text = ok_enc and enc or '{"ok":false,"err":"encode"}'
            else
                local why = tostring(err_text or res or "登录失败"):gsub("[\r\n]+", " ")
                local ok_enc, enc = Err.safe("misc", "home.login.err", nil,
                    function() return Json.encode({ ok = false, err = why }) end)
                text = ok_enc and enc or '{"ok":false,"err":"login"}'
            end
            Subproc.writeAtomic(path, text)
        end }
        if not pid then
            UIManager:nextTick(function() finish(false, "无法启动登录进程") end)
            return
        end
        Subproc.watch(pid, { path = path, interval = 0.15, first = 0.05, timeout = 13,
            timeout_reason = "连接超时", exit_reason = "请求进程无响应",
            on_result = function(text)
                local okd, res = Err.safe("misc", "home.login.dec", nil,
                    function() return Json.decode(text) end)
                if okd and type(res) == "table" and res.ok then
                    finish(true, { token = res.token, secureKey = res.secureKey, userNS = res.userNS })
                else
                    finish(false, type(res) == "table" and tostring(res.err or "登录失败") or "decode")
                end
            end,
            on_fail = function(reason) finish(false, tostring(reason or "连接超时")) end })
    end
    SHARED.loginAsync = loginAsync
    local function fetchShelfAsync(plugin, cb)
        local client = plugin.client
        local path = Subproc.tmpPath("shelf", "json")
        local function deliver(ok, books)
            Err.safe("misc", "home.shelf.cb", nil, function() cb(ok, books) end)
        end
        local pid = Subproc.start{ path = path, log_tag = "home.shelf", child = function()
            local ok, books = Err.safe("misc", "home.shelf.load", nil, function()
                local c = cloneClientForChild(client)
                if not c then error("客户端未初始化", 0) end
                return c:getBookshelf()
            end)
            local text = '{"ok":false}'
            if ok and type(books) == "table" then
                local ok_enc, enc = Err.safe("misc", "home.shelf.enc", nil,
                    function() return Json.encode({ ok = true, books = books }) end)
                if ok_enc then text = enc end
            end
            Subproc.writeAtomic(path, text)
        end }
        if not pid then
            UIManager:nextTick(function() deliver(false, "无法启动请求进程") end)
            return
        end
        Subproc.watch(pid, { path = path, interval = 0.15, first = 0.05, timeout = 15,
            timeout_reason = "连接超时", exit_reason = "请求进程无响应",
            on_result = function(text)
                local okd, res = Err.safe("misc", "home.shelf.dec", nil,
                    function() return Json.decode(text) end)
                if okd and type(res) == "table" and res.ok then deliver(true, res.books)
                else deliver(false, type(res) == "table" and res.reason or "decode") end
            end,
            on_fail = function(reason) deliver(false, reason) end })
    end
    SHARED.fetchShelfAsync = fetchShelfAsync
    -- 最近阅读卡片右上角刷新：只更新 hero 一张卡；网络请求放子进程，不阻塞首页。
    api.refreshRecentBook = function(self)
        if Autotest.enabled() then
            Autotest.log("hero_refresh tapped shown=" .. tostring(MiuiHome.is_shown()))
        end
        if not MiuiHome.is_shown() or self._opening_book or SHARED.open_path then return end
        if self._hero_refresh_pending then return end
        self._hero_refresh_pending = true
        fetchShelfAsync(self, function(ok, books)
            self._hero_refresh_pending = nil
            if not ok or type(books) ~= "table" then
                UIManager:nextTick(function()
                    MessageBox.toast(_("最近阅读暂时取不到，先看缓存内容。"), 2.5)
                end)
                return
            end
            if #books == 0 then
                if Autotest.enabled() then Autotest.log("hero_refresh empty books=0 no_notice") end
                return
            end
            if self._opening_book or SHARED.open_path or not MiuiHome.is_shown() then return end
            Safe.safe(function()
                local local_books = self.meta_cache:getShelf(nil)
                books = self.meta_cache:mergeShelf(books, local_books) or books
                self.meta_cache:putShelf(books)
            end)
            -- 0.6.278：选书规则收口到 MetaCache:pickRecent（与 showHome 同一条实现，别再各写一份）
            local last_url = self._last_open_book_url or SHARED.services.settings_log.getSetting(self, "last_book_url", "")
            local hero_book = self.meta_cache:pickRecent(books, last_url) or books[1]
            local layout = Layout.shelf(1)
            local cover_paths = SHARED.services.cover.prepareCovers(self, { hero_book }, 1, 1, layout, true)
            -- 本地还没缓存封面时，刷新后异步补一张；否则「刷新」只会把空白封面
            -- 再画一遍，看起来像按钮没生效。
            local hero_src = self.cover_cache:sourceFor(hero_book)
            if cover_paths[hero_book] == nil and hero_src then
                SHARED.services.cover._fetchCoverAsync(self, hero_book, layout.cover_w, layout.cover_h, function(p)
                    if not p or not MiuiHome.is_shown() or self._opening_book then return end
                    local hero2 = api.heroInfo(self, hero_book, { [hero_book] = p })
                    hero2.cover_path, hero2.home_cover_path = p, p
                    Err.safe("misc", "home.hero", nil, function() MiuiHome.update_hero(hero2) end)
                end)
            end
            local hero = api.heroInfo(self, hero_book, cover_paths)
            local updated = MiuiHome.update_hero(hero)
            if not updated then
                -- 几何变化导致局部刷新失败：退回整页重建兜底
                Err.safe("misc", "home.refresh", nil, function() api.refreshHomeIfOpen(self) end)
            end
        end)
    end
    -- 首页点左上角标题：呼出 KOReader 原生菜单，并直接落进「阅读X」这一层
    local function _enterXReadMenuLevel(self, menu)
        local container = menu and menu.menu_container
        local mm = container and container[1]
        if not mm then return false end
        local want_sub, want_text = self._xreadMenuSub, self._xreadMenuText
        local function is_target(item)
            if type(item) ~= "table" then return false end
            local st = item.sub_item_table
            if want_sub and st == want_sub then return true end
            return st ~= nil and #st > 0 and want_text ~= nil
                and tostring(item.text or "") == tostring(want_text)
        end
        local function find_in(tbl)
            for _i, item in ipairs(tbl or {}) do
                if is_target(item) then return item end
            end
            return nil
        end
        -- 当前页签里就有（正常情况：工具页签）——等价于点它一下
        local item = find_in(mm.item_table)
        if item and type(mm.onMenuSelect) == "function" then
            Err.safe("misc", "home.menu.select", nil, function() mm:onMenuSelect(item) end)
            return true
        end
        -- 落在别的页签：先切过去，再点
        for ti, tab in ipairs(mm.tab_item_table or {}) do
            if find_in(tab) then
                if Err.safe("misc", "home.menu.tab", nil, function() mm:switchMenuTab(ti) end) then
                    -- 页签高亮跟着切，否则画面停在旧页签的图标上、内容却是「阅读X」的条目
                    Safe.safe(function()
                        if mm.bar and type(mm.bar.switchToTab) == "function" then
                            mm.bar:switchToTab(ti)
                        end
                    end)
                    local item2 = find_in(mm.item_table)
                    if item2 then
                        Err.safe("misc", "home.menu.select2", nil, function() mm:onMenuSelect(item2) end)
                        return true
                    end
                end
                break
            end
        end
        return false
    end
    api.openReaderMenuFromHome = function(self)
        local function top_widget()
            local stack = UIManager._window_stack or {}
            local last = stack[#stack]
            return last and last.widget or nil
        end
        -- 返回首页后 Context/SHARED.ui 可能仍指着已关闭的 ReaderUI；真正还活着的是 FileManager，必须也进候选。
        local ok_fm, FileManager = Safe.probe(require, "apps/filemanager/filemanager")
        local fm_inst = ok_fm and FileManager and FileManager.instance or nil
        local fm_ready = fm_inst and type(fm_inst.menu) == "table"
            and type(fm_inst.menu.onShowMenu) == "function"
        if ok_fm and FileManager and not fm_ready then
            Safe.safe(function() FileManager:showFiles() end)
            fm_inst = FileManager.instance
            Safe.safe(function() MiuiHome.raise() end)
        end
        local candidates = {}
        local function add_candidate(ui)
            if type(ui) ~= "table" then return end
            local menu = type(ui.menu) == "table" and ui.menu or nil
            -- 已退出窗口栈的 ReaderUI（即使 document 未释放）调 ReaderMenu 只会静默失败；FileManagerMenu 不受影响。
            local reader_menu = menu and tostring(menu.name or ""):lower():find("readermenu", 1, true)
            if reader_menu and not Context.in_stack(ui) then
                logger.dbg("xread menu candidate skip off-stack ReaderUI")
                return
            end
            candidates[#candidates + 1] = ui
        end
        add_candidate(Context.current(self))
        add_candidate(fm_inst)
        add_candidate(fm_inst and fm_inst.ui or nil)
        add_candidate(SHARED.fm and SHARED.fm.ui or nil)
        add_candidate(SHARED.ui)
        add_candidate(SHARED.fm)
        local seen = {}
        for _, ui in ipairs(candidates) do
            local menu = type(ui) == "table" and ui.menu or nil
            if menu and type(menu.onShowMenu) == "function" and not seen[menu] then
                seen[menu] = true
                if Autotest.enabled() then
                    Autotest.log(string.format(
                        "menu.probe ui=%s menu=%s doc=%s in_stack=%s fm=%s shared_fm=%s",
                        tostring(ui.name), tostring(menu.name), tostring(ui.document ~= nil),
                        tostring(Context.in_stack(ui)), tostring(ui == fm_inst),
                        tostring(ui == SHARED.fm)))
                end
                if menu.menu_container then
                    if Context.in_stack(menu.menu_container) then
                        logger.warn("[XRead][menu_stale] close residual container ui=" .. tostring(ui.name))
                        Safe.safe(function() UIManager:close(menu.menu_container) end)
                        Safe.safe(function() Repaint.commit() end)
                    end
                    menu.menu_container = nil
                end
                local before = top_widget()
                Err.safe("misc", "home.menu.show", nil, function() menu:onShowMenu() end)
                local after = top_widget()
                local shown = menu.menu_container ~= nil
                if shown and after == before then
                    local in_stack = false
                    for _j, entry in ipairs(UIManager._window_stack or {}) do
                        if entry and entry.widget == menu.menu_container then in_stack = true break end
                    end
                    shown = in_stack or (#(UIManager._window_stack or {}) == 0)
                end
                if shown then
                    self._last_home_menu = menu
                    if Autotest.enabled() then Autotest.log("header_title menu_ok") end
                    Err.safe("misc", "home.menu.watch", nil, function() _watchMenuCloseRepaint(self, menu) end)
                    -- 菜单画出来之后再进一层，落到「阅读X」的六条功能项上。
                    UIManager:nextTick(function()
                        Err.safe("misc", "home.menu.enter", nil, function() _enterXReadMenuLevel(self, menu) end)
                    end)
                    return
                end
            end
        end
        -- 全部失败时给一条可见提示；不重弹「更多」，否则会像点系统管理没反应。
        if Autotest.enabled() then Autotest.log("header_title fallback notice") end
        MessageBox.toast(_("系统菜单暂时打不开，请稍后再试"), 3)
    end
    function _watchMenuCloseRepaint(self, menu)
        self._menu_watch_gen = (self._menu_watch_gen or 0) + 1
        local gen = self._menu_watch_gen
        local ticks = 0
        local tick
        tick = function()
            if gen ~= self._menu_watch_gen then return end
            ticks = ticks + 1
            if ticks > 62 then return end          -- 0.4s × 62 ≈ 25s
            local still_open = type(menu) == "table" and menu.menu_container ~= nil
            if still_open then
                Repaint.debounce("home.menu_close_repaint", 0.4, tick)
                return
            end
            local home = self._home_view
            if home and home._miu_closed then return end
            local stack = UIManager._window_stack or {}
            local top = stack[#stack] and stack[#stack].widget
            if home and top and top ~= home then
                Repaint.debounce("home.menu_close_repaint", 0.4, tick)
                return
            end
            local ok, Repaint = Err.safe("misc", "home.repaint.load", nil, require, "xread.uikit.repaint")
            local mode = "ui"
            if ok and Repaint and Repaint.transition_mode then
                Safe.safe(function() mode = Repaint.transition_mode() end)
            end
            if mode == "full" and ok and Repaint and Repaint.commit then
                Repaint.commit()
            else
                Err.safe("misc", "home.ui.dirty", nil, function() Repaint.setDirty("all", mode) end)
            end
            if Autotest.enabled() then Autotest.log("menu_close_repaint mode=" .. mode) end
        end
        Repaint.debounce("home.menu_close_repaint", 0.4, tick)
    end
    -- 0.7.46：首页同步整体放子进程执行（远端比对 + 逐本上报），UI 只轮询进度并收结果。
    local function syncProgressAsync(plugin, local_books, no_push, cb)
        local client = plugin.client
        local path = Subproc.tmpPath("sync", "json")
        local ppath = Subproc.tmpPath("syncp", "txt")
        local function compute()
            local ok_remote, remote = Err.safe("misc", "home.shelf.remote", nil,
                function() return client:getBookshelf() end)
            if not ok_remote or type(remote) ~= "table" then return { ok = false, why = "remote" } end
            local order_pushed, reordered_remote = syncRemoteOrder(client, remote, local_books)
            if reordered_remote then remote = reordered_remote end
            local remote_index, remote_by_url = {}, {}
            for _, b in ipairs(remote) do
                local u = tostring(b.bookUrl or "")
                remote_by_url[u] = b
                remote_index[u] = {
                    index = tonumber(b.durChapterIndex) or 0, time = norm_time(b.durChapterTime) }
            end
            local failed, pushed, skipped_old = 0, 0, 0
            local total = #local_books
            for n, b in ipairs(local_books) do
                local fh = io.open(ppath, "a")
                if fh then fh:write(tostring(n), "/", tostring(total), "\n"); fh:close() end
                local key = tostring(b.bookUrl or b.name or "")
                local li = tonumber(b.durChapterIndex)
                local lt = norm_time(b.durChapterTime)
                local r = remote_index[key]
                local ri = r and r.index
                local rt = (r and r.time) or 0
                -- 0.7.49 LWW：时间戳优先；无时间戳的旧数据才回退章节号比较。
                local newer = li ~= nil and (ri == nil or li > ri)
                if li ~= nil and r then
                    if lt > 0 and rt > 0 then
                        newer = (lt > rt) or (lt == rt and li > ri)
                    elseif lt > 0 then
                        newer = true
                    end
                end
                if no_push then newer = false end
                if newer and lt > 0 and rt > 0 and lt < rt then
                    newer = false
                    skipped_old = skipped_old + 1
                end
                if key ~= "" and newer then
                    local ok, res = Err.safe("misc", "home.sync.push", nil,
                        function() return client:saveBookProgress(b, li, { clientUpdatedAt = lt > 0 and lt or now_ms() }) end)
                    local data = ok and type(res) == "table" and res.data or nil
                    if ok and type(data) == "table" and data.accepted == false then
                        -- 服务端进度更新：采用返回快照覆盖本地与本次合并基准，不重试。
                        skipped_old = skipped_old + 1
                        local p = data.progress
                        if type(p) == "table" then
                            if tonumber(p.durChapterIndex) then b.durChapterIndex = tonumber(p.durChapterIndex) end
                            if tonumber(p.durChapterTime) then b.durChapterTime = norm_time(p.durChapterTime) end
                            local rb = remote_by_url[key]
                            if rb then
                                rb.durChapterIndex = tonumber(p.durChapterIndex) or rb.durChapterIndex
                                rb.durChapterPos = tonumber(p.durChapterPos) or rb.durChapterPos
                                rb.durChapterTime = norm_time(p.durChapterTime or rb.durChapterTime)
                                rb.durChapterTitle = p.durChapterTitle or rb.durChapterTitle
                                rb.progressClientId = p.progressClientId or rb.progressClientId
                            end
                        end
                    elseif ok then
                        pushed = pushed + 1
                        if type(data) == "table" and type(data.progress) == "table" then
                            local p = data.progress
                            if tonumber(p.durChapterTime) then b.durChapterTime = norm_time(p.durChapterTime) end
                        elseif lt <= 0 then
                            b.durChapterTime = now_ms()
                        end
                    else
                        failed = failed + 1
                    end
                end
            end
            return { ok = true, remote = remote, pushed = pushed, failed = failed,
                skipped_old = skipped_old, ordered = order_pushed }
        end
        local pid = Subproc.start{ path = path, log_tag = "home.sync", child = function()
            local ok, res = Err.safe("misc", "home.sync.run", nil, compute)
            local ok_enc, text = Err.safe("misc", "home.sync.enc", nil,
                function() return Json.encode(ok and res or { ok = false, why = "run" }) end)
            Subproc.writeAtomic(path, ok_enc and text or '{"ok":false}')
        end }
        local seen_lines, last_shown = 0, nil
        local function flush_progress()
            local cur = Subproc.read(ppath)
            if not cur or cur == "" then return end
            local segs = {}
            for line in cur:gmatch("([^\n]+)\n") do segs[#segs + 1] = line end
            if #segs <= seen_lines then return end
            local first, last = segs[seen_lines + 1], segs[#segs]
            seen_lines = #segs
            local function show(seg)
                if seg == last_shown then return end
                last_shown = seg
                local n, total = seg:match("^(%d+)/(%d+)$")
                if n then Safe.safe(function() ProgressToast.update(T(_("正在同步 %1/%2"), n, total), 0.03, true) end) end
            end
            show(first); show(last)
        end
        local function deliver(res)
            Safe.safe(function() os.remove(ppath) end)
            Err.safe("misc", "home.sync.cb", nil, function() cb(res) end)
        end
        if not pid then
            deliver({ ok = false, why = "无法启动同步进程" })
            return
        end
        Subproc.watch(pid, { path = path, interval = 0.15, first = 0.05, timeout = 90,
            timeout_reason = "连接超时", exit_reason = "请求进程无响应",
            on_poll = function() flush_progress(); return true end,
            on_result = function(text)
                flush_progress()
                local okd, res = Err.safe("misc", "home.sync.dec", nil, function() return Json.decode(text) end)
                deliver(okd and type(res) == "table" and res or { ok = false, why = "decode" })
            end,
            on_fail = function() deliver({ ok = false, why = "net" }) end })
    end
    -- 首页「同步」：把插件本地记录的书籍进度推到后端。
    api.syncProgressFromHome = function(self, opts)
        if self._sync_home_pending then return end
        local _sync_now = WallClock.now()
        if (_sync_now - (self._sync_home_at or 0)) < 2.0 then
            return
        end
        self._sync_home_at = _sync_now
        self._sync_home_pending = true
        local no_push = type(opts) == "table" and opts.no_push == true
        local function finish_sync() self._sync_home_pending = nil end
        local accepted = SHARED.services.backend.withBackend(self, function()
            if not SHARED.services.backend.ensureLogin(self) then finish_sync() return end
            local local_books = self.meta_cache:getShelf(nil) or {}
            local n_local = #local_books
            if n_local > 0 then
                Safe.safe(function()
                    ProgressToast.show(T(_("正在同步 %1/%2"), "0", tostring(n_local)), { ack = true })
                end)
            end
            syncProgressAsync(self, local_books, no_push, function(res)
                Err.safe("misc", "home.sync.finish", nil, function()
                    Err.safe("misc", "home.toast.close", nil, function() ProgressToast.close() end)
                    if Autotest.enabled() then Autotest.log("sync_progress_closed=1") end
                    if type(res) ~= "table" or not res.ok then
                        SHARED.services.backend.showBackendIssue(self, {
                            title = _("同步失败"), msg = _("这次没同步成功"), note = _("缓存书架仍可阅读。"),
                        })
                        return
                    end
                    local remote = res.remote
                    local bumped = res.bumped or {}
                    for _, b in ipairs(local_books) do
                        local nt = bumped[tostring(b.bookUrl or b.name or "")]
                        if nt then b.durChapterTime = nt end
                    end
                    if type(remote) == "table" and #remote > 0 then
                        Safe.safe(function()
                            self.meta_cache:clearOrderDirty()
                            local merged = self.meta_cache:mergeShelf(remote, local_books) or remote
                            self.meta_cache:putShelf(merged)
                        end)
                    end
                    local pushed, failed = tonumber(res.pushed) or 0, tonumber(res.failed) or 0
                    if failed > 0 then
                        SHARED.services.feedback.showInfo(self, T(_("同步失败 %1 本"), tostring(failed)))
                    else
                        if pushed > 0 then logger.info("xread synced", pushed, "book progress entries") end
                        if Autotest.enabled() then
                            Autotest.logf("sync_home pushed=%d skipped_old=%d", pushed, tonumber(res.skipped_old) or 0)
                        end
                        if pushed > 0 then MessageBox.toast(T(_("已同步 %1 本"), tostring(pushed)), 3) end
                    end
                    Repaint.debounce("home.sync.refresh", 0.01, function()
                        Err.safe("misc", "home.refresh2", nil, function() api.refreshHomeIfOpen(self) end); finish_sync() end)
                end)
            end)
        end, { on_fail = finish_sync })
        if not accepted then finish_sync() end
    end
    -- 搜书并加入书架：按书名搜启用书源，结果点一下即 saveBook
    api.searchAndAddBook = function(self)
        local _search_now = WallClock.now()
        if (_search_now - (self._search_dialog_at or 0)) < 2.0 then
            return
        end
        self._search_dialog_at = _search_now
        local InputDialog = require("ui/widget/inputdialog")
        local d
        d = InputDialog:new{
            title = _("搜索书籍"),
            input = "",
            input_type = "string",
            buttons = {{
                { text = _("取消"), callback = function() Repaint.close(d) end },
                { text = _("搜索"), is_enter_default = true, callback = function()
                    local kw = d:getInputValue()
                    Repaint.close(d)
                    if not kw or kw == "" then return end
                    SHARED.services.backend.withBackend(self, function()
                    SHARED.services.backend.runQuiet(self, function()
                        if not SHARED.services.backend.ensureLogin(self) then return end
                        local found = nil
                        local ok_s, sources = Err.safe("misc", "home.sources", nil, function() return self.client:getBookSources() end)
                        if ok_s and type(sources) == "table" then
                            -- 单源短超时，坏源不拖死搜索（超时随请求传入，不碰全局 http.TIMEOUT）
                            for _si, s in ipairs(sources) do
                                if s.enabled and s.bookSourceUrl then
                                    local ok_r, res = Safe.safe(function()
                                        return self.client:searchBook(kw, s.bookSourceUrl, 8)
                                    end)
                                    if ok_r and type(res) == "table" and #res > 0 then
                                        found = res
                                        break
                                    end
                                end
                            end
                        end
                        UIManager:nextTick(function()
                            if not found or #found == 0 then
                                local ok_e, Empty = Err.safe("misc", "home.empty.load", nil, require, "xread.uikit.empty_state")
                                if ok_e and Empty then
                                    local dialog
                                    dialog = Empty.dialog("search", {
                                        title = T(_("没有找到「%1」"), tostring(kw)),
                                        hint = _("换个关键词，或检查书源是否可用"),
                                        on_close = function() UIManager:close(dialog) end,
                                    })
                                    UIManager:show(dialog)
                                    if Autotest.enabled() then
                                        Autotest.log("empty_state kind=search kw=" .. tostring(kw))
                                    end
                                else
                                    SHARED.services.feedback.showInfo(self, T(_("没有找到：%1"), tostring(kw)))
                                end
                                return
                            end
                            local items = {}
                            for _ri, r in ipairs(found) do
                                items[#items + 1] = {
                                    label = tostring(r.name or "?") .. "　" .. tostring(r.author or ""),
                                    callback = function()
                                        SHARED.services.backend.runQuiet(self, function()
                                            local ok_save = Err.safe("misc", "home.book.save", nil, function() self.client:batchBooks({ r }, "upsert") end)
                                            Err.safe("misc", "home.shelf.clear", nil, function() self.meta_cache:clearShelf() end)
                                            UIManager:nextTick(function()
                                                if not ok_save then SHARED.services.feedback.showInfo(self, _("加入书架失败")) end
                                            end)
                                        end)
                                    end,
                                }
                            end
                            SHARED.services.menu_entries.showMoreListPanel(self, _("搜索结果"), items,
                                { hint = _("点击条目加入书架；点右上角 ✕ 或弹窗外区域返回。") })
                        end)
                    end)
                    end)
                end },
            }},
        }
        UIManager:show(d)
        UIManager:nextTick(function()
            Err.safe("misc", "home.keyboard", nil, function() d:onShowKeyboard() end)
        end)
    end
    -- 首页中部功能按钮排（更新/搜索/同步/夜晚/设置）
    api.buildHomeActions = function(self)
        return {
            { icon_key = "refresh", label = _("更新"), callback = function()
                if self._home_update_pending then return end
                self._home_update_pending = true
                if Autotest.enabled() then Autotest.log("refresh_tap") end
                Err.safe("misc", "home.activity.set", nil, function() ActivityStatus.set(_("更新中")) end)
                local function done()
                    self._home_update_pending = nil
                    Err.safe("misc", "home.activity.clear", nil, function() ActivityStatus.clear() end)
                end
                -- withBackend 在地址为空/冷却期会直接返回 false 且不走 on_fail，
                -- 这里兜底清状态，避免「更新中」残留在状态栏。
                local started = SHARED.services.backend.withBackend(self, function()
                    if not SHARED.services.backend.ensureLogin(self) then done() return end
                    fetchShelfAsync(self, function(ok, books)
                        Err.safe("misc", "home.update.cb", nil, function()
                            if ok and type(books) == "table" and #books > 0 then
                                Safe.safe(function()
                                    local local_books = self.meta_cache:getShelf(nil)
                                    books = self.meta_cache:mergeShelf(books, local_books) or books
                                    self.meta_cache:putShelf(books)
                                end)
                                if not self._opening_book and not SHARED.open_path
                                    and not (self._shelf_view and not self._shelf_view._miu_closed) then
                                    SHARED.services.home.showHome(self, self._home_shelf_page or 1)
                                elseif self._home_view and not self._home_view._miu_closed then
                                    api.refreshHomeIfOpen(self)
                                end
                            elseif not self._opening_book and not SHARED.open_path then
                                if not (self._shelf_view and not self._shelf_view._miu_closed) then
                                    SHARED.services.home.showHome(self, self._home_shelf_page or 1)
                                end
                                UIManager:nextTick(function()
                                    SHARED.services.backend.showBackendIssue(self, {
                                        title = _("更新失败"), msg = _("书架暂时更新不了"),
                                        note = _("当前显示缓存内容。"),
                                    })
                                end)
                            end
                        end)
                        done()
                    end)
                end, { on_fail = done })
                if not started then done() end
            end },
            { icon_key = "search", label = _("搜索"), callback = function() api.searchAndAddBook(self) end },
            { icon_key = "sync", label = _("同步"), callback = function() api.syncProgressFromHome(self) end },
            {
                -- 首页夜晚：月亮=当前日间（点击进夜晚），太阳=当前夜晚（点击回日间）
                icon_key = (function()
                    local ok, Screen = Err.safe("misc", "home.screen.load", nil, function() return require("device").screen end)
                    return (ok and Screen and Screen.night_mode) and "sun" or "night"
                end)(),
                label = _("夜晚"),
                callback = function()
                    -- 立即生效：走 KOReader 官方事件（全局反色+重绘），再重建首页让图标/文案同步切换
                    Night.toggleNightMode(self, { defer_commit = true })
                    -- 0.6.275（#3）：不再先关首页。原来先 close + 置 nil，进 showHome 时已没有首页实例，
                    self._home_skip_skeleton = true
                    local ok_build, err_build = Err.safe("main", "home.night.rebuild", nil,
                        function() SHARED.services.home.showHome(self, self._home_shelf_page or 1) end)
                    self._home_skip_skeleton = nil
                    if not ok_build then logger.warn("xread home rebuild after night toggle failed:", tostring(err_build)); Repaint.commit() end
                end,
            },
            { icon_key = "settings", label = _("设置"), callback = function() SHARED.services.menu_entries.showSettings(self) end },
        }
    end
    require("xread.home.home_screen").setup(env)
    require("xread.home.home_ticker").setup(env)
    require("xread.book.bookshelf_view").setup{ XRead = XRead }
end
return M
