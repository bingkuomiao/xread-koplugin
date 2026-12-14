-- xread.koplugin/xread/home.lua
-- 自绘首页（视觉层）：最近阅读、操作行、分类页签、我的书架预览、
-- 以及首页自动验收（XREAD_AUTOTEST_FLOW）里的 home_* 流程。
--
-- 从 main.lua 拆出（Batch 2），方法仍挂在同一个 XRead 类上。
local Safe = require("xread.core.err").scope("featurehome")
local Context = require("xread.core.context")
local Plog = require("xread.core.plog")
local MessageBox = require("xread.ui.message_box")
local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local InputDialog = require("ui/widget/inputdialog")
local Event = require("ui/event")
local Screen = require("device").screen
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Layout = require("xread.ui.layout")
local MiuiHome = require("xread.xreadui.home_view")
local Repaint = require("xread.xreadui.repaint")
local ProgressToast = require("xread.ui.progress_toast")
local ActivityStatus = require("xread.core.activity_status")
local Err = require("xread.core.err")
-- 0.6.184：防重入窗口统一走墙钟（os.clock 是 CPU 时间，会把 2s 拉成几分钟）
local WallClock = require("xread.core.wall_clock")
local Night = require("xread.reader.reader_night")

local M = {}

-- 首页重建合并窗口（秒）：0.6.209 把首页 flow 拆出去时，这个常量只留在了
-- autotest_home_flow 的局部作用域里，生产方法 _refreshHomeIfOpen 反而读到 nil，
-- 保存地址/账号后一刷新就 “attempt to compare number with nil”。常量回到唯一使用者。
local HOME_REBUILD_MIN_INTERVAL = 0.6

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED

    -- ---------- 第二步：自绘首页（视觉层，数据来自 xread 书架） ----------

    function XRead:openHome()
        -- 0.6.170（R2）：回首页是阅读状态释放的兜底入口。
        -- 正常关书会在 onCloseDocument 释放；某些返回路径不触发 CloseDocument，
        -- 这里再兜一次，避免 3000 章目录跟着首页常驻。
        if not (Context.current(self) and Context.current(self).document) then
            -- 0.6.193：这里已经确认没有活动文档，必须传 force。
            -- 不带 force 时，只要 SHARED.open_path 还留着（正是「不触发 CloseDocument
            -- 的返回路径」），释放会被拒绝，3000 章目录继续常驻 —— 兜底等于没兜。
            self:releaseReadingState("open_home", true)
        end
        -- 本地已有书架缓存：直接渲染，不为了登录态先卡一次网络。
        -- （首页的封面/进度刷新都会在后台补，登录态仅在写操作时才需要）
        local cached = self.meta_cache:getShelf(nil)
        if cached and #cached > 0 then
            self:showHome()
            return
        end
        -- 首次使用、本地没有缓存：唯一必须联网的情况，先做 2.5s 探活
        self:withBackend(function()
            self:runQuiet(function()
                if self:ensureLogin() then self:showHome() end
            end)
        end)
    end
    -- 首页顶栏信息（昵称等）保存后，若首页正开着就立即重建（实时生效）
    -- 首页上下文的验收 flow。
    -- 阅读器里的 flow 走 XRead:init() 里 Context.current(self).document 那一支；书架/首页/布局
    -- 这几类验收没有已开文档，必须在 XREAD_AUTOTEST=home 之后单独跑。
    -- 0.6.211：首页验收 flow 属开发资产，移入 xread/dev/，生产包不携带。
    -- 只在验收环境显式开启时按需加载；正常启动不 require、不增加包体。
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

    function XRead:_rebuildHomeNow()
        -- 0.7.11：阅读中绝不把首页重新 show 到顶层。真机日志（19:52:53 点封面）
        -- 开书已成功（open_path=show → reader_ready → open_done），但 19:52:54 一次
        -- 后台首页重建（HomePaint gen=2、hero 进度 0%→3%）把首页压在阅读器上面，
        -- 用户看到的是「点封面没进书、hero 卡片却更新了」。首页对象此时仍在栈里且
        -- 未 _miu_closed，所以只看窗口是否关闭不够，必须按阅读态拦。
        -- 守卫口径与同仓 refreshRecentBook / home_ticker / shelf_ui / update 一致。
        -- 显式「从阅读器回首页」走 close_book → clear_session（open_path 已清），不受影响。
        if self._opening_book or SHARED.open_path then return end
        if not (self._home_view and not self._home_view._miu_closed) then return end
        self._home_rebuild_at = precise_now()
        -- 关键：绝不在这里提前关旧首页。
        -- showHome 内部本就有正确收尾（数据就绪后才关旧建新，见其「单实例」段），
        -- 提前关会让「换账号清缓存 → showHome 走异步 withBackend 直接 return」期间
        -- 窗口栈变空 → KOReader 打印 "No dialogs left to show" 并把整个程序退出。
        -- 停心跳/关旧页/建新页全部交给 showHome，异常时旧首页仍在，不会空栈退出。
        Err.safe("misc", "home.show", nil, function() self:showHome(self._home_shelf_page or 1) end)
    end

    function XRead:_refreshHomeIfOpen()
        -- 0.7.11：同上，提前拦住，避免连「稍后重建」的 debounce 都排进队列。
        if self._opening_book or SHARED.open_path then return end
        if not (self._home_view and not self._home_view._miu_closed) then return end
        local now = precise_now()
        local last = tonumber(self._home_rebuild_at) or 0
        local elapsed = now - last
        if elapsed < HOME_REBUILD_MIN_INTERVAL then
            -- 刚重建过：撤销上一个待执行的合并重建，按最新状态再排一次
            Repaint.debounce("home.rebuild", HOME_REBUILD_MIN_INTERVAL - elapsed, function()
                self:_rebuildHomeNow()
            end)
            return
        end
        Repaint.cancel("home.rebuild")
        self:_rebuildHomeNow()
    end
    -- 最近阅读卡片右上角刷新：只更新 hero 一张卡，不重建整页、不打断心跳/封面循环。
    -- 与现有「更新」按钮（整页重建）和 30s 心跳（只刷时间/连接）职责分离；
    -- 为避免和后台封面重试的 getBookshelf/putShelf 竞态，刷新期间停掉封面循环，结束再恢复。
    function XRead:refreshRecentBook()
        if Autotest.enabled() then
            Autotest.log("hero_refresh tapped shown=" .. tostring(MiuiHome.is_shown()))
        end
        if not MiuiHome.is_shown() then return end
        if self._opening_book or SHARED.open_path then return end
        self:runQuiet(function()
            local ok, books = Err.safe("misc", "home.shelf.load", nil, function() return self.client:getBookshelf(true) end)
            if not ok or type(books) ~= "table" then
                -- 真正的网络/解析失败才提示，且用轻量 toast，不弹必须手动关的模态卡。
                UIManager:nextTick(function()
                    MessageBox.toast(_("最近阅读暂时取不到，先看缓存内容。"), 2.5)
                end)
                return
            end
            if #books == 0 then
                -- 书架为空（暂无数据）是正常状态，不是错误：静默返回，不打扰。
                if Autotest.enabled() then
                    Autotest.log("hero_refresh empty books=0 no_notice")
                end
                return
            end
            -- 0.6.192：同样走 mergeShelf，别把首页「刚读的书在最前」的本地顺序冲掉
            Safe.safe(function()
                local local_books = self.meta_cache:getShelf(nil)
                books = self.meta_cache:mergeShelf(books, local_books) or books
                self.meta_cache:putShelf(books)
            end)
            -- 0.6.278：选书规则收口到 MetaCache:pickRecent（与 showHome 同一条实现，别再各写一份）
            local last_url = self._last_open_book_url or self:getSetting("last_book_url", "")
            local hero_book = self.meta_cache:pickRecent(books, last_url) or books[1]
            local layout = Layout.shelf(1)
            local cover_paths = self:prepareCovers({ hero_book }, 1, 1, layout, true)
            -- 本地还没缓存封面时，刷新后异步补一张；否则「刷新」只会把空白封面
            -- 再画一遍，看起来像按钮没生效。
            local hero_src = self.cover_cache:sourceFor(hero_book)
            if cover_paths[hero_book] == nil and hero_src then
                self:_fetchCoverAsync(hero_book, layout.cover_w, layout.cover_h, function(p)
                    if not p or not MiuiHome.is_shown() or self._opening_book then return end
                    local hero2 = self:_makeHeroInfo(hero_book, { [hero_book] = p })
                    hero2.cover_path, hero2.home_cover_path = p, p
                    Err.safe("misc", "home.hero", nil, function() MiuiHome.update_hero(hero2) end)
                end)
            end
            local hero = self:_makeHeroInfo(hero_book, cover_paths)
            local updated = MiuiHome.update_hero(hero)
            if not updated then
                -- 几何变化导致局部刷新失败：退回整页重建兜底
                Err.safe("misc", "home.refresh", nil, function() self:_refreshHomeIfOpen() end)
            end
        end)
    end
    -- 首页点左上角标题：呼出 KOReader 原生菜单，并直接落进「阅读X」这一层
    -- 0.6.141（用户要求）：点标题后的画面 =「先顶出 KOReader 原生菜单工具栏，再点列表里的
    -- 阅读X」——即直接看到插件功能项（我的首页/我的书架/地址管理/账号管理/关于本机），
    -- 而不是工具页那列插件清单。菜单本体仍是 KOReader 原生的（页签、返回、分页都在）。
    -- 做法就是替用户点一下那一行：调 TouchMenu:onMenuSelect，它内部 push item_table_stack
    -- 并 updateItems，和手指点下去走的是同一条路径。
    function XRead:_enterXReadMenuLevel(menu)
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
    function XRead:openReaderMenuFromHome()
        -- 直接调菜单对象的 onShowMenu：以前广播 Event("ShowMenu")，
        -- 但 FileManager/ReaderUI 本身都不处理这个事件（只有菜单模块处理），
        -- 事件走空 → 点标题毫无反应。这里按「菜单对象」逐层找，找到就开。
        --
        -- 只看 pcall 成功是不够的：菜单对象可能挂在一个已经关掉的 ui 上，
        -- onShowMenu 不报错但什么也没画出来。用「窗口栈顶有没有变化」判定，
        -- 比按 widget 类型猜可靠（FM 的菜单栈顶是 CenterContainer 包着 TouchMenu）。
        local function top_widget()
            local stack = UIManager._window_stack or {}
            local last = stack[#stack]
            return last and last.widget or nil
        end
        -- 返回首页后 Context/SHARED.ui 可能仍指着已经关闭的 ReaderUI；此时真正
        -- 还活着的是 KOReader 新建的 FileManager。必须把它也放进候选，否则点
        -- 「阅读X」会一直落到下面的兜底提示。
        local ok_fm, FileManager = Safe.probe(require, "apps/filemanager/filemanager")
        local fm_inst = ok_fm and FileManager and FileManager.instance or nil
        -- 启动目标直接进「我的首页」时，进程里可能从没建过 FileManager，
        -- 也就没有 FileManagerMenu。此时候选只剩已关闭的 ReaderUI，必然弹兜底。
        -- 在点击的同一 tick 内补建 FM，再把首页抬回最上层，既不闪原生书架，
        -- 也给系统菜单一个真实宿主。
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
            -- 已退出窗口栈的 ReaderUI 即使 document 还没释放，它的 ReaderMenu
            -- 也没有可挂载的页面；调用只会静默失败。FileManagerMenu 没有
            -- readermenu，不受这条影响。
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
                -- 已关掉的 ReaderMenu 可能还留着 menu_container；不能把它当成
                -- “菜单已经开着”，否则每次点击都会被这里静默吃掉。
                if menu.menu_container then
                    -- 0.6.265（#14）：残留在栈里的 menu_container 原来让入口永久静默。
                    if Context.in_stack(menu.menu_container) then
                        Plog.dlogw("menu_stale", "close residual container ui=%s",
                            tostring(ui.name))
                        Safe.safe(function() UIManager:close(menu.menu_container) end)
                        Safe.safe(function() Repaint.commit() end)
                    end
                    menu.menu_container = nil
                end
                local before = top_widget()
                Err.safe("misc", "home.menu.show", nil, function() menu:onShowMenu() end)
                local after = top_widget()
                -- 判定「菜单真的画上了」：老版看窗口栈顶有没有变；新版 KOReader 的栈结构
                -- 和时机都不一样（实测栈顶比较恒为相等，于是明明菜单开着却走到失败分支），
                -- 所以以菜单自己建出来的 menu_container 为准，再用栈里有没有它做交叉确认。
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
                    -- 0.6.191：菜单关掉后补一次整屏 full（见 _watchMenuCloseRepaint 说明）。
                    Err.safe("misc", "home.menu.watch", nil, function() self:_watchMenuCloseRepaint(menu) end)
                    -- 菜单画出来之后再进一层，落到「阅读X」的六条功能项上。
                    UIManager:nextTick(function()
                        Err.safe("misc", "home.menu.enter", nil, function() self:_enterXReadMenuLevel(menu) end)
                    end)
                    return
                end
            end
        end
        -- 全部失败时给一条看得见的提示。以前这里兜底再弹一次「更多」面板，
        -- 而调用方往往就是「更多」面板里的「系统管理」：面板关了又开出同一个，
        -- 屏幕上毫无变化 —— 用户看到的就是「点系统管理没反应」。
        if Autotest.enabled() then Autotest.log("header_title fallback notice") end
        MessageBox.toast(_("系统菜单暂时打不开，请稍后再试"), 3)
    end
    --- 0.6.191：KOReader 菜单关掉之后补一次整屏 full，清 e-ink 残影。
    -- 为什么要单补：ReaderMenu / FileManagerMenu 的关闭路径是
    --   UIManager:close(self.menu_container)   -- 没有 refreshtype
    -- 按 KOReader 的 _refresh 语义，这不会排任何刷新，最后落到 _repaint 的兜底
    -- 「no refresh got enqueued. Will do a partial full screen refresh」——整屏
    -- **partial**。partial 不清旧墨：如果菜单下面曾经是本插件的半透明遮罩 + 卡片
    -- （例如「更多 → 插件管理 → KOReader 菜单」这条路径），收起菜单时上一帧就以
    -- 灰影留在屏幕上，看起来像「插件面板又被贴回来了」，且影响后续阅读画面的观感。
    -- 这里只在「从本插件打开的菜单」上挂一个轻量观察：等 menu_container 变成 nil
    -- （菜单真的关了），补一次整屏 full；最多盯 25 秒，菜单一直开着就不动作。
    function XRead:_watchMenuCloseRepaint(menu)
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
                Timer.after("home.menu_close_repaint", 0.4, tick)
                return
            end
            local ok, Repaint = Err.safe("misc", "home.repaint.load", nil, require, "xread.xreadui.repaint")
            -- 0.6.193：这里原来无条件走整屏 full。真机（e-ink）确实需要 full 清残影，
            -- 但在模拟器/普通 LCD 上，整屏 full 会让整块屏白闪一下，鼠标指针在闪的
            -- 那几帧里「看不见指到哪」。所以按屏幕类型分档：e-ink 才整屏 full，
            -- 非 e-ink 用普通 ui 重绘把残帧刷掉即可（不闪、不盖指针）。
            local mode = "full"
            Safe.safe(function()
                local Device = require("device")
                if Device and Device.hasEinkScreen and not Device:hasEinkScreen() then
                    mode = "ui"
                end
            end)
            if mode == "full" then
                if ok and Repaint and Repaint.commit then Repaint.commit() end
            else
                Err.safe("misc", "home.ui.dirty", nil, function() UIManager:setDirty("all", "ui") end)
            end
            if Autotest.enabled() then Autotest.log("menu_close_repaint mode=" .. mode) end
        end
        Timer.after("home.menu_close_repaint", 0.4, tick)
    end
    -- 首页「同步」：把插件本地记录的书籍进度推到后端。
    -- 本地进度来自 meta_cache 的书架缓存（开书/手动同步时 updateShelfProgress 写入），
    -- 只推本地比后端更新的条目，避免用旧进度覆盖服务器。
    -- opts.no_push = true 只比不写（自动验收用：跑完整条链路但不改服务器进度）
    function XRead:syncProgressFromHome(opts)
        -- 0.6.170（重入）：同步按钮连点只跑一次，第二次 2s 内静默丢弃。
        local _sync_now = WallClock.now()
        if (_sync_now - (self._sync_home_at or 0)) < 2.0 then
            Plog.dlog("sync_home", "dedupe")
            return
        end
        self._sync_home_at = _sync_now
        local no_push = type(opts) == "table" and opts.no_push == true
        -- 先探活：地址不通时立刻提示，不让「同步」看起来像没反应
        self:withBackend(function()
        self:runQuiet(function()
            if not self:ensureLogin() then return end
            local local_books = self.meta_cache:getShelf(nil) or {}
            local ok_remote, remote = Err.safe("misc", "home.shelf.remote", nil, function() return self.client:getBookshelf() end)
            if not ok_remote or type(remote) ~= "table" then
                self:showBackendIssue{
                    title = _("同步失败"),
                    msg = _("这次没同步成功"),
                    note = _("缓存书架仍可阅读。"),
                }
                return
            end
            local remote_index = {}
            for _, b in ipairs(remote) do
                remote_index[tostring(b.bookUrl or "")] = {
                    index = tonumber(b.durChapterIndex) or 0,
                    time = tonumber(b.durChapterTime) or 0,
                }
            end
            local failed, pushed, skipped_old = 0, 0, 0
            local n_local = #local_books
            if n_local > 0 then
                -- ack=true：进度卡底部加「知道了」区域，和操作提示卡同款。
                -- 同步不可取消，点它只收起卡片，后台继续跑完。
                Safe.safe(function()
                    ProgressToast.show(T(_("正在同步 %1/%2"), "0", tostring(n_local)),
                        { ack = true })
                end)
            end
            for n, b in ipairs(local_books) do
                -- 每本开始前先刷新进度并让出一帧：同步请求是 UI 线程阻塞调用，
                -- 只每 5 本刷一次会让用户长时间看到「0/54」，以为卡死。
                Safe.safe(function()
                    ProgressToast.update(T(_("正在同步 %1/%2"), tostring(n), tostring(n_local)), 0.03, true)
                end)
                local key = tostring(b.bookUrl or b.name or "")
                local li = tonumber(b.durChapterIndex)
                local lt = tonumber(b.durChapterTime) or 0
                local r = remote_index[key]
                local ri = r and r.index
                local rt = (r and r.time) or 0
                -- 只推「本地确实更新」的条目：章节更靠后，且本地进度时间不比服务器旧。
                -- 原来只比章节号，会把几周前的旧本地进度推上去，覆盖其它设备的新进度。
                local newer = li ~= nil and (ri == nil or li > ri)
                if no_push then newer = false end
                if newer and lt > 0 and rt > 0 and lt < rt then
                    newer = false
                    skipped_old = skipped_old + 1
                end
                if key ~= "" and newer then
                    local ok = Safe.safe(function()
                        return self.client:saveBookProgress(b, li)
                    end)
                    if ok then
                        pushed = pushed + 1
                    else
                        failed = failed + 1
                    end
                end
                -- 进度已在每本开始前刷新，这里不再每 5 本重复一次。
            end
            -- 先收起进度卡，再拉最新书架：收尾 getBookshelf 可能还要等几秒，
            -- 不能让它一直顶着「54/54」不消失。异常路径由 runQuiet 统一兜底 close。
            Err.safe("misc", "home.toast.close", nil, function() ProgressToast.close() end)
            if Autotest.enabled() then Autotest.log("sync_progress_closed=1") end
            -- 同步完拉一次最新书架写回缓存，首页进度与后端一致
            local ok_fresh, fresh = Err.safe("misc", "home.shelf.fresh", nil, function() return self.client:getBookshelf() end)
            if ok_fresh and type(fresh) == "table" and #fresh > 0 then
                -- 0.6.192：这一步也不能用 putShelf 整体覆盖 —— 同步刚把本地较新的进度
                -- 推上去，若此时后端返回的顺序被直接写盘，本地「刚读的书在前」的顺序
                -- 会被打回；用 mergeShelf 兼容（新书插最前、进度取较新）。
                Safe.safe(function()
                    local local_books = self.meta_cache:getShelf(nil)
                    fresh = self.meta_cache:mergeShelf(fresh, local_books) or fresh
                    self.meta_cache:putShelf(fresh)
                end)
            end
            if failed > 0 then
                self:showInfo(T(_("同步失败 %1 本"), tostring(failed)))
            else
                if pushed > 0 then
                    logger.info("xread synced", pushed, "book progress entries")
                end
                if Autotest.enabled() then
                    Autotest.logf("sync_home pushed=%d skipped_old=%d", pushed, skipped_old)
                end
                -- 只在确实推送了进度时给结果提示；「进度已是最新」这类空结果
                -- 不再弹微提示——过程状态已由顶部同步图标承担，无需打扰。
                if pushed > 0 then
                    -- 0.6.95：与正文刷新反馈一致，1.5s→3s，避免一闪而过看不清。
        MessageBox.toast(T(_("已同步 %1 本"), tostring(pushed)), 3)
                end
            end
            Err.safe("misc", "home.refresh2", nil, function() self:_refreshHomeIfOpen() end)
        end)
        end)
    end
    -- 搜书并加入书架：按书名搜启用书源，结果点一下即 saveBook
    function XRead:searchAndAddBook()
        -- 0.6.170（重入）：连点搜索不要叠两个输入框。
        local _search_now = WallClock.now()
        if (_search_now - (self._search_dialog_at or 0)) < 2.0 then
            Plog.dlog("search", "dedupe dialog")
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
                    self:withBackend(function()
                    self:runQuiet(function()
                        if not self:ensureLogin() then return end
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
                                -- 0.6.201：搜索无结果改成带图标的空态页，而不是一闪而过的 toast。
                                local ok_e, Empty = Err.safe("misc", "home.empty.load", nil, require, "xread.xreadui.empty_state")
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
                                    self:showInfo(T(_("没有找到：%1"), tostring(kw)))
                                end
                                return
                            end
                            local items = {}
                            for _ri, r in ipairs(found) do
                                items[#items + 1] = {
                                    label = tostring(r.name or "?") .. "　" .. tostring(r.author or ""),
                                    callback = function()
                                        self:runQuiet(function()
                                            local ok_save = Err.safe("misc", "home.book.save", nil, function() self.client:saveBook(r) end)
                                            Err.safe("misc", "home.shelf.clear", nil, function() self.meta_cache:clearShelf() end)
                                            UIManager:nextTick(function()
                                                if not ok_save then self:showInfo(_("加入书架失败")) end
                                            end)
                                        end)
                                    end,
                                }
                            end
                            self:showMoreListPanel(_("搜索结果"), items,
                                { hint = _("点击条目加入书架；点空白处返回。") })
                        end)
                    end)
                    end)
                end },
            }},
        }
        UIManager:show(d)
        Err.safe("misc", "home.keyboard", nil, function() d:onShowKeyboard() end)
    end
    -- 首页中部功能按钮排（更新/搜索/同步/夜晚/设置）
    function XRead:buildHomeActions()
        return {
            { icon_key = "refresh", label = _("更新"), callback = function()
                -- 拉取最新书架，写回缓存后重建整个首页。
                -- 旧首页保持到 showHome 里「数据就绪、马上建新页」时才关，
                -- 否则取书架这段同步请求期间底层文件管理器会闪出来。
                -- 先探活：地址不对时 2.5s 内提示，不把首页冻住十几秒。
                if Autotest.enabled() then Autotest.log("refresh_tap") end
                -- 顶部同步图标亮「更新中」：探活是异步的（fork + 轮询），这段 UI
                -- 空闲窗口足以让状态栏把状态画出来；任务各出口统一 clear。
                Err.safe("misc", "home.activity.set", nil, function() ActivityStatus.set(_("更新中")) end)
                local function done() Err.safe("misc", "home.activity.clear", nil, function() ActivityStatus.clear() end) end
                -- withBackend 在地址为空/冷却期会直接返回 false 且不走 on_fail，
                -- 这里兜底清状态，避免「更新中」残留在状态栏。
                local started = self:withBackend(function()
                self:runQuiet(function()
                    if not self:ensureLogin() then done() return end
                    local ok, books = Err.safe("misc", "home.shelf.retry", nil, function() return self.client:getBookshelf(true) end)
                    if ok and type(books) == "table" and #books > 0 then
                        -- 0.6.192：「更新」= 拉后端 + 合并（新书插最前、其余保本地顺序、进度取较新）
                        Safe.safe(function()
                            local local_books = self.meta_cache:getShelf(nil)
                            books = self.meta_cache:mergeShelf(books, local_books) or books
                            self.meta_cache:putShelf(books)
                        end)
                        self:showHome(self._home_shelf_page or 1)
                    else
                        -- 后端拉取失败时退回原缓存重建首页，不让用户看到空白
                        self:showHome(self._home_shelf_page or 1)
                        UIManager:nextTick(function()
                            self:showBackendIssue{
                                title = _("更新失败"),
                                msg = _("书架暂时更新不了"),
                                note = _("当前显示缓存内容。"),
                            }
                        end)
                    end
                    done()
                end)
                end, { on_fail = done })
                if not started then done() end
            end },
            { icon_key = "search", label = _("搜索"), callback = function() self:searchAndAddBook() end },
            { icon_key = "sync", label = _("同步"), callback = function() self:syncProgressFromHome() end },
            {
                -- 首页夜晚：月亮=当前日间（点击进夜晚），太阳=当前夜晚（点击回日间）
                icon_key = (function()
                    local ok, Screen = Err.safe("misc", "home.screen.load", nil, function() return require("device").screen end)
                    return (ok and Screen and Screen.night_mode) and "sun" or "night"
                end)(),
                label = _("夜晚"),
                callback = function()
                    -- 立即生效：走 KOReader 官方事件（全局反色+重绘），再重建首页让图标/文案同步切换
                    Night.toggleNightMode(self)
                    -- 0.6.275（#3）：不再先关首页。原来先 close + 置 nil，进 showHome 时已没有首页实例，
                    -- 会掉进「首次进入」骨架分支，切昼夜先闪一页「阅读X 正在恢复书架…」。
                    -- 改由 showHome 自己的单实例收尾：数据准备好后一次换页，
                    -- 旧首页始终留在屏幕上，不再出现骨架页。
                    self._home_skip_skeleton = true
                    local ok_build, err_build = Err.safe("main", "home.night.rebuild", nil,
                        function() self:showHome(self._home_shelf_page or 1) end)
                    self._home_skip_skeleton = nil
                    if not ok_build then
                        logger.warn("xread home rebuild after night toggle failed:", tostring(err_build))
                    end
                end,
            },
            { icon_key = "settings", label = _("设置"), callback = function() self:showSettings() end },
        }
    end

    -- 0.6.209：首页首屏/心跳拆到独立模块
    require("xread.home.home_screen").setup(env)
    require("xread.home.home_ticker").setup(env)
    require("xread.book.bookshelf_view").setup{ XRead = XRead }

end

return M
