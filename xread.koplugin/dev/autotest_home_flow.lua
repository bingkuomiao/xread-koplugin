-- xread.koplugin/xread/autotest_home_flow.lua
-- 首页自动验收 flow（0.6.209 从 feature_home.lua 拆出）。
-- 仅由 XREAD_AUTOTEST=home / XREAD_AUTOTEST_FLOW 使用；方法仍挂在 XRead 上。
local Night = require("xread.reader.reader_night")
local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local InputDialog = require("ui/widget/inputdialog")
local Trapper = require("ui/trapper")
local Event = require("ui/event")
local Screen = require("device").screen
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local BookFilter = require("xread.data.book_filter")
local Layout = require("xread.uikit.layout")
local MiuiShelf = require("xread.uikit.full_shelf_view")
local MiuiHome = require("xread.home.home_view")
local Repaint = require("xread.uikit.repaint")
local UiScale = require("xread.uikit.ui_scale")
local ReadingStats = require("xread.book.reading_stats")
local ProgressToast = require("xread.panels.progress_toast")
local Perf = require("xread.core.perf")
local ActivityStatus = require("xread.core.activity_status")
local WallClock = require("xread.core.timer")

local Trace = require("xread.core.trace")
local M = {}

function M.install(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BackendProbe = env.BackendProbe

    function XRead:_runHomeAutotestFlow(flow)
        flow = tostring(flow or "")
        local function mark(tag) Autotest.log("" .. tag) end
        if flow == "exit_release" then
            -- 0.7.64：模拟 KOReader 菜单「退出」的 Exit 广播。修好后插件自有窗口
            -- （首页/书架页等）应一并关掉，窗口栈清空 → UIManager 自己退出；
            -- 旧版首页兜住窗口栈，进程不退出、屏幕仍停在插件页。
            UIManager:scheduleIn(4, function()
                mark("flow=exit_release broadcast")
                UIManager:broadcastEvent(Event:new("Exit"))
            end)
        elseif flow == "display_size" then
            -- 三档界面字号依次重建首页：验证 compact/standard/large 都不溢出、不崩。
            -- 这是 UiScale 唯一会改变全局几何的开关，改动布局常量时必须跑一遍。
            UIManager:scheduleIn(4, function()
                local UiScale = require("xread.uikit.ui_scale")
                local modes = { "standard", "compact", "large" }
                local i = 0
                local step
                step = function()
                    i = i + 1
                    if i > #modes then
                        UiScale.setDisplayMode("standard")
                        mark("flow=display_size done")
                        return
                    end
                    local mode = modes[i]
                    UiScale.setDisplayMode(mode)
                    pcall(function()
                        if self._home_view then
                            UIManager:close(self._home_view)
                            self._home_view = nil
                        end
                        SHARED.services.home.showHome(self, 1)
                    end)
                    mark("flow=display_size mode=" .. mode
                        .. " sw=" .. tostring(Screen:getWidth())
                        .. " sh=" .. tostring(Screen:getHeight()))
                    UIManager:scheduleIn(4, step)
                end
                step()
            end)
        elseif flow == "rotate" then
            -- 横屏/竖屏各重建一次首页：布局必须按新尺寸重算，封面不能越界。
            UIManager:scheduleIn(6, function()
                local function rebuild()
                    if self._home_view then
                        UIManager:close(self._home_view)
                        self._home_view = nil
                    end
                    pcall(function() SHARED.services.home.showHome(self, 1) end)
                end
                pcall(function() Screen:setRotationMode(1) end)
                UIManager:scheduleIn(3, function()
                    rebuild()
                    UIManager:scheduleIn(4, function()
                        mark("flow=rotate landscape=" .. tostring(Screen:getWidth())
                            .. "x" .. tostring(Screen:getHeight()))
                        pcall(function() Screen:setRotationMode(0) end)
                        UIManager:scheduleIn(3, function()
                            rebuild()
                            UIManager:scheduleIn(4, function()
                                mark("flow=rotate done portrait=" .. tostring(Screen:getWidth())
                                    .. "x" .. tostring(Screen:getHeight()))
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "remove_twice" then
            -- 0.6.179 回归：长按删除确认框 → 关闭（等价点「忽略」）→ 再长按必须还能弹。
            -- 只验证「防重入标记在框关闭后是否解除」，不真的删书。
            UIManager:scheduleIn(8, function()
                local books = self.meta_cache:getShelf(nil) or {}
                local book = books[1]
                if not book then mark("flow=remove_twice no_book") return end
                SHARED.services.cache_ops.removeBookFlow(self, book)
                local box1 = self._remove_confirm_box
                UIManager:scheduleIn(3, function()
                    local box = require("xread.panels.message_box")
                    box.close()   -- 与点「忽略」走同一条关闭路径
                    mark("flow=remove_twice closed1 showing="
                        .. tostring(UIManager:isWidgetShown(box1)))
                    UIManager:scheduleIn(1, function()
                        SHARED.services.cache_ops.removeBookFlow(self, book)
                        UIManager:scheduleIn(2, function()
                            local box2 = self._remove_confirm_box
                            mark("flow=remove_twice done reopened="
                                .. tostring(UIManager:isWidgetShown(box2))
                                .. " newbox=" .. tostring(box2 ~= box1))
                            box.close()
                        end)
                    end)
                end)
            end)
        elseif flow == "about_check_update" then
            -- 0.7.81 回归：关于本机 → 检查更新 → 关闭结果卡；截图比较关闭前后
            -- 卡片区域，防止刷新矩形漏掉左右边框导致关闭后竖线残影。
            UIManager:scheduleIn(6, function()
                local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_about_update.png"
                local function shot(tag)
                    local f = base:gsub("%.png$", "_" .. tag .. ".png")
                    pcall(function() Screen.bb:writePNG(f) end)
                    Autotest.log("shot=" .. f)
                    return f
                end
                shot("base")
                SHARED.services.update.showAboutPanel(self)
                UIManager:scheduleIn(1.5, function()
                    local panel = self._about_panel
                    local row
                    for _, g in ipairs((panel and panel.spec and panel.spec.groups) or {}) do
                        for _, r in ipairs(g.rows or {}) do
                            if r.arrow and type(r.on_tap) == "function" then row = r end
                        end
                    end
                    if not (row and type(row.on_tap) == "function") then
                        Autotest.log("about_check_update tap_missing")
                        UIManager:quit()
                        return
                    end
                    row.on_tap()
                    local tries = 0
                    local function ready_box()
                        local box = self._update_check_box
                        if not (box and not box._closed and UIManager:isWidgetShown(box)) then
                            return nil
                        end
                        if self._update_confirm_box == box
                                or (self._last_notice_text and tostring(self._last_notice_text) ~= "") then
                            return box
                        end
                        return nil
                    end
                    local function wait_card()
                        tries = tries + 1
                        local box = ready_box()
                        if box then
                            UIManager:scheduleIn(0.6, function()
                                local b = ready_box()
                                if not b then
                                    Autotest.log("about_check_update box_gone")
                                    UIManager:quit()
                                    return
                                end
                                shot("card")
                                Autotest.log("about_check_update rect="
                                    .. tostring(b._card_rect and b._card_rect.w) .. "x"
                                    .. tostring(b._card_rect and b._card_rect.h))
                                b:close()
                                UIManager:scheduleIn(0.4, function()
                                    local ap = self._about_panel
                                    if ap and type(ap.close) == "function" then ap:close() end
                                    UIManager:scheduleIn(1.0, function()
                                        shot("after")
                                        Autotest.log("flow=about_check_update done")
                                        UIManager:quit()
                                    end)
                                end)
                            end)
                        elseif tries < 40 then
                            UIManager:scheduleIn(0.5, wait_card)
                        else
                            Autotest.log("about_check_update timeout")
                            UIManager:quit()
                        end
                    end
                    UIManager:scheduleIn(1.0, wait_card)
                end)
            end)
        elseif flow == "about" then
            -- 0.6.179 回归：首页直接开「关于本机」，看后端版本与固件版本行。
            UIManager:scheduleIn(6, function()
                SHARED.services.update.showAboutPanel(self)
                mark("flow=about done")
                if os.getenv("XREAD_SHOT") == "1" then
                    local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                    for i = 1, 3 do
                        local n = i
                        UIManager:scheduleIn(3 + n * 4, function()
                            pcall(function()
                                local f = base:gsub("%.png$", "") .. "_" .. tostring(n) .. ".png"
                                require("device").screen.bb:writePNG(f)
                                Autotest.log("shot=" .. f)
                            end)
                        end)
                    end
                end
            end)
        elseif flow == "about_device_info" then
            UIManager:scheduleIn(6, function()
                SHARED.services.update.showAboutPanel(self)
                UIManager:scheduleIn(3, function()
                    local info = self._about_info or {}
                    local panel = self._about_panel
                    local dialog = panel and panel.dialog
                    Autotest.log("about_device_model=" .. tostring(info.model))
                    Autotest.log("about_device_firmware=" .. tostring(info.kindle_fw))
                    local fw_row = panel and panel:row("device_firmware")
                    local fw_w = fw_row and fw_row.value_widget
                    local fw_shown = fw_w and (type(fw_w.getText) == "function" and fw_w:getText() or fw_w.text)
                    Autotest.log("about_device_firmware_show=" .. tostring(fw_shown))
                    Autotest.log("about_device_res=" .. tostring(info.screen_res))
                    Autotest.log("about_device_rows=" .. tostring(dialog and dialog.info_row_count))
                    local shot = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_about_device_info.png"
                    pcall(function() Screen.bb:writePNG(shot) end)
                    Autotest.log("shot=" .. shot)
                    mark("flow=about_device_info done")
                end)
            end)
        elseif flow == "settings" then
            -- 0.6.184 回归：设置页不再有「滑动操作」区块（手势管理已下线）
            UIManager:scheduleIn(6, function()
                SHARED.services.menu_entries.showSettings(self)
                mark("flow=settings done")
                if os.getenv("XREAD_SHOT") == "1" then
                    local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                    for i = 1, 2 do
                        local n = i
                        UIManager:scheduleIn(2 + n * 2, function()
                            pcall(function()
                                local f = base:gsub("%.png$", "") .. "_" .. tostring(n) .. ".png"
                                require("device").screen.bb:writePNG(f)
                                Autotest.log("shot=" .. f)
                            end)
                        end)
                    end
                end
            end)
        elseif flow == "cache_ttl_unit" then
            -- 0.6.187（R10）单元验收：45 天没碰过的书整本清掉、2 天的留着、
            -- 正在读的那本（keep_dir）即使过期也留着。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local CC = require("xread.cache.chapter_cache")
                    local lfs = require("libs/libkoreader-lfs")
                    local util = require("util")
                    local root = "/tmp/xr_cc_ttl"
                    pcall(function() lfs.rmdir(root) end)
                    util.makePath(root)
                    local now = os.time()
                    local age_log = {}
                    local function mk(name, age_days)
                        local dir = root .. "/" .. name
                        util.makePath(dir)
                        local f = io.open(dir .. "/00001.txt", "w")
                        if f then f:write("x") f:close() end
                        local used = dir .. "/.used"
                        f = io.open(used, "w")
                        if f then f:write("1") f:close() end
                        -- koreader 的 lfs.touch 不吃 atime/mtime 两个参数（返回 nil），
                        -- 用例里直接用 shell 的 touch -d 把 .used 改成 N 天前
                        pcall(os.execute, string.format("touch -d '%d days ago' '%s'", age_days, used))
                        age_log[#age_log + 1] = string.format("%s:age=%s", name,
                            tostring(now - (lfs.attributes(used, "modification") or now)))
                    end
                    mk("bookOld", 45)      -- 期望被清
                    mk("bookKeep", 45)     -- 期望保留（正在读）
                    mk("bookFresh", 2)     -- 期望保留
                    local cc = CC:new(root)
                    local freed, books = cc:gcByAge(30 * 86400, root .. "/bookKeep")
                    local old_left = lfs.attributes(root .. "/bookOld", "mode") and 1 or 0
                    local keep_left = lfs.attributes(root .. "/bookKeep", "mode") and 1 or 0
                    local fresh_left = lfs.attributes(root .. "/bookFresh", "mode") and 1 or 0
                    mark(string.format("cache_ttl_unit freed=%s books=%s old_left=%d keep_left=%d fresh_left=%d",
                        tostring(freed), tostring(books), old_left, keep_left, fresh_left))
                    mark("cache_ttl_unit ages " .. table.concat(age_log, " | "))
                end)
            end)
        elseif flow == "release_state_unit" then
            -- 0.6.188（O4）：releaseReadingState 的两条入口语义要可验收
            --   无 force、open_path 还在 → 必须拒绝（false），否则换章窗口会误清目录
            --   force（onCloseDocument 已确认不是换章）→ 必须放行（true）并清空阅读态
            --   SHARED.runtime.books 是书架数据不是阅读态，必须保留
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local plugin = self
                    local saved = {
                        book = SHARED.session:get("book"), chapters = SHARED.session:get("chapters"), index = SHARED.session:get("index"),
                        doc_first = SHARED.session:get("doc_first"), doc_last = SHARED.session:get("doc_last"),
                        file_last = SHARED.session:get("file_last"), open_path = SHARED.session:get("open_path"),
                        books = SHARED.runtime:get("books"),
                        chrome_idx = SHARED.session:get("_chrome_idx"), chrome_file = SHARED.session:get("_chrome_file"),
                        end_turn_path = SHARED.tasks:get("_end_turn_path"),
                        end_turn_target = SHARED.tasks:get("_end_turn_target"),
                        end_turn_at = SHARED.tasks:get("_end_turn_at"),
                        turning = SHARED.tasks:get("_chapter_turning"),
                        turning_reason = SHARED.tasks:get("_chapter_turn_reason"),
                        turning_gen = SHARED.tasks:get("_chapter_turning_gen"),
                    }
                    local books_ref = SHARED.runtime:get("books") or { { name = "unit_shelf_book", author = "unit" } }
                    SHARED.session:set("book", { name = "unit_book", author = "unit" })
                    SHARED.session:set("chapters", { { title = "第1章" }, { title = "第2章" } })
                    SHARED.session:set("index", 2)
SHARED.session:set("doc_first", 1); SHARED.session:set("doc_last", 2); SHARED.session:set("file_last", 2)
                    SHARED.session:set("open_path", "/tmp/xr_release_unit.html")
                    SHARED.runtime:set("books", books_ref)
                    -- 0.6.193：把 release 会清掉的其余现场字段也铺上，验证「全字段清空」
SHARED.session:set("_chrome_idx", 2); SHARED.session:set("_chrome_file", SHARED.session:get("open_path"))
SHARED.tasks:set("chapter_turn", "_end_turn_path", SHARED.session:get("open_path")); SHARED.tasks:set("chapter_turn", "_end_turn_target", 3); SHARED.tasks:set("chapter_turn", "_end_turn_at", os.time())
SHARED.tasks:set("chapter_turn", "_chapter_turning", true); SHARED.tasks:set("chapter_turn", "_chapter_turn_reason", "end_of_book")
                    SHARED.tasks:set("chapter_turn", "_chapter_turning_gen", 7)

                    local noforce = SHARED.services.reader_close.releaseReadingState(plugin, "unit_noforce")
                    local forced = SHARED.services.reader_close.releaseReadingState(plugin, "unit_force", true)
                    local cleared = (SHARED.session:get("book") == nil and SHARED.session:get("chapters") == nil
                        and SHARED.session:get("index") == nil and SHARED.session:get("doc_last") == nil
                        and SHARED.session:get("file_last") == nil and SHARED.session:get("doc_first") == nil
                        and SHARED.session:get("_chrome_idx") == nil and SHARED.session:get("_chrome_file") == nil
                        and SHARED.tasks:get("_end_turn_path") == nil and SHARED.tasks:get("_end_turn_target") == nil
                        and SHARED.tasks:get("_end_turn_at") == nil
                        and SHARED.tasks:get("_chapter_turning") == nil
                        and SHARED.tasks:get("_chapter_turn_reason") == nil)
                    local gen_bumped = SHARED.tasks:get("_chapter_turning_gen") ~= 7
                    local books_keep = (SHARED.runtime:get("books") == books_ref)

                    -- 现场还原，别把单测状态漏给后面的流程
SHARED.session:set("book", saved.book); SHARED.session:set("chapters", saved.chapters); SHARED.session:set("index", saved.index)
SHARED.session:set("doc_first", saved.doc_first); SHARED.session:set("doc_last", saved.doc_last); SHARED.session:set("file_last", saved.file_last)
SHARED.session:set("open_path", saved.open_path); SHARED.runtime:set("books", saved.books)
SHARED.session:set("_chrome_idx", saved.chrome_idx); SHARED.session:set("_chrome_file", saved.chrome_file)
SHARED.tasks:set("chapter_turn", "_end_turn_path", saved.end_turn_path); SHARED.tasks:set("chapter_turn", "_end_turn_target", saved.end_turn_target); SHARED.tasks:set("chapter_turn", "_end_turn_at", saved.end_turn_at)
SHARED.tasks:set("chapter_turn", "_chapter_turning", saved.turning); SHARED.tasks:set("chapter_turn", "_chapter_turn_reason", saved.turning_reason)
                    SHARED.tasks:set("chapter_turn", "_chapter_turning_gen", saved.turning_gen)

                    local ok = (noforce == false) and (forced == true) and cleared
                        and gen_bumped and books_keep
                    mark(string.format(
                        "release_state_unit noforce=%s force=%s cleared=%s gen_bumped=%s books_keep=%s verdict=%s",
                        tostring(noforce), tostring(forced), tostring(cleared),
                        tostring(gen_bumped), tostring(books_keep), ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "end_tail_unit" then
            -- 0.6.188（R6/O8）：末章追加三级决策的纯函数单测（不起 ReaderUI、不联网）
            UIManager:scheduleIn(3, function()
                pcall(function()
                    -- 0.6.250：XRead:endOfBookTailPlan 委托已删除，改调模块导出的纯函数
                    local TailPlan = require("xread.feature.feature_quick_actions").endOfBookTailPlan
                    local chapters = {}
                    for i = 1, 10 do chapters[i] = { title = "第" .. i .. "章" } end
                    local inc = TailPlan(5, 8, 10, chapters)   -- 目录可寻址 → 增量
                    local rel = TailPlan(5, 8, 5, chapters)     -- 目录不够 → 重载
                    local skp = TailPlan(8, 8, 10, chapters)    -- 账本已对齐 → 跳过
                    local nil_guard = TailPlan(nil, nil, nil, nil)
                    local ok = (inc == "incremental") and (rel == "reload")
                        and (skp == "skip") and (nil_guard == "skip")
                    mark(string.format("end_tail_unit inc=%s reload=%s skip=%s nil=%s verdict=%s",
                        tostring(inc), tostring(rel), tostring(skp), tostring(nil_guard),
                        ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "catalog_3000_unit" then
            -- 0.6.189（R3/O6/O3）：3000 章目录的构建成本与内存基线。
            -- 目录是分页的（每屏 12 行），所以正确实现下「建第 1 页」和「建第 200 页」
            -- 的耗时应当同量级；如果谁退回成「先把 3000 行都建出来」，这里会立刻暴露。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local CatalogView = require("xread.book.catalog_view")
                    local L = CatalogView.computeLayout()
                    local page_size = L and L.page_size or 0
                    local collect = collectgarbage
                    collect("collect")
                    local heap0 = collect("count")
                    local chs = {}
                    for i = 1, 3000 do
                        chs[i] = { title = string.format("第%d章 测试标题%d", i, i), url = "u" .. i }
                    end
                    collect("collect")
                    local heap1 = collect("count")
                    local function build(page)
                        local t0 = os.clock()
                        local v = CatalogView:new{
                            book = { name = "perf_book", author = "perf" },
                            chapters = chs,
                            dur_index = 99,
                            page = page,
                            order = "asc",
                            back_label = "返回",
                            on_select = function() end,
                            on_back = function() end,
                            on_order_toggle = function() end,
                            on_page_changed = function() end,
                        }
                        local ms = (os.clock() - t0) * 1000
                        return v, ms
                    end
                    local v1, ms1 = build(1)
                    local v200, ms200 = build(200)
                    local pages = math.max(1, math.ceil(3000 / math.max(1, page_size)))
                    collect("collect")
                    local heap2 = collect("count")
                    -- 0.6.193：不只拿公式和自己比 —— 直接读视图算出的 page_count，
                    -- 再给内存增量设上限（3000 章只建单页，不该把整份行表常驻）。
                    -- 增量基准是 heap1（只装好章表、还没建视图），不是 heap0，
                    -- 否则会把 3000 章表本身（~535KB）算成「渲染增量」，恒超限。
                    local real_pages = (type(v1) == "table" and tonumber(v1.page_count)) or -1
                    local delta_kb = heap2 - heap1
                    local table_kb = heap1 - heap0
                    local elapsed = ms1 + ms200
                    local ok = (page_size > 0)
                        and (real_pages == pages)
                        and (ms200 <= ms1 * 3 + 30)
                        and (delta_kb <= 512)          -- 单页渲染的常驻增量上限（KB）
                        and (elapsed <= 800)           -- 两页构建的总耗时上限（ms）
                    mark(string.format(
                        "catalog_3000_unit ch=3000 page_size=%d pages=%d real_pages=%d build1_ms=%.1f build200_ms=%.1f table_kb=%.0f after_build_kb=%.0f verdict=%s",
                        page_size, pages, real_pages, ms1, ms200, table_kb, delta_kb,
                        ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "perf_bench_unit" then
            -- 0.6.194：性能基准（纯 Lua，CPU 时间口径，不联网、不动用户数据）。
            -- 覆盖书架缓存命中/未命中、合并、写盘、章节 JSON 解码、3000 章目录分页构建。
            -- 输出：[XREAD_AUTOTEST] bench <name> n=.. ms_avg=.. ms_total=.. mem_kb=..
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local MetaCache = require("xread.cache.meta_cache")
                    local CatalogView = require("xread.book.catalog_view")
                    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
                    local ok_json, json = pcall(require, "json")
                    local mc = MetaCache:new()
                    local books = mc:getShelf(nil) or {}
                    local shelf_path = mc:shelfPath()
                    local function bench(label, n, fn, note)
                        local t0 = os.clock()
                        for i = 1, n do fn(i) end
                        local total = (os.clock() - t0) * 1000
                        Autotest.logf("bench %s n=%d ms_avg=%.2f ms_total=%.1f mem_kb=%.0f %s",
                            label, n, total / n, total, collectgarbage("count"), note or "")
                    end
                    -- ① 书架缓存命中（mtime stat + 内存副本）
                    bench("shelf_hit", 200, function() mc:getShelf(nil) end,
                        "books=" .. tostring(#books))
                    -- ② 书架缓存未命中（读盘 + JSON 解码）
                    if ok_json then
                        bench("shelf_parse", 20, function()
                            local f = io.open(shelf_path, "r")
                            if f then
                                local s = f:read("*a"); f:close()
                                pcall(function() json.decode(s) end)
                            end
                        end, "bytes=" .. tostring(ok_lfs and lfs.attributes(shelf_path, "size") or 0))
                    end
                    -- ③ 合并（本地 55 + 后端 55）
                    bench("shelf_merge", 100, function() mc:mergeShelf(books, books) end,
                        "books=" .. tostring(#books))
                    -- ④ 写盘（55 本）
                    bench("shelf_write", 20, function() mc:putShelf(books) end,
                        "books=" .. tostring(#books))
                    -- ⑤ 章节 JSON 解码（取最大的一份，模拟开书时的目录载入）
                    local big_path, big_kb = nil, 0
                    if ok_lfs then
                        pcall(function()
                            for f in lfs.dir(mc.dir) do
                                if f:match("^chapters_%w+%.json$") then
                                    local p = mc.dir .. "/" .. f
                                    local kb = math.floor((lfs.attributes(p, "size") or 0) / 1024)
                                    if kb > big_kb then big_path, big_kb = p, kb end
                                end
                            end
                        end)
                    end
                    if ok_json and big_path then
                        bench("chapters_parse", 10, function()
                            local f = io.open(big_path, "r")
                            if f then
                                local s = f:read("*a"); f:close()
                                pcall(function() json.decode(s) end)
                            end
                        end, "file_kb=" .. tostring(big_kb))
                    end
                    -- ⑥ 3000 章目录分页构建（第 1 页 / 第 200 页）
                    local L = CatalogView.computeLayout()
                    local page_size = L and L.page_size or 0
                    local chs = {}
                    for i = 1, 3000 do
                        chs[i] = { title = "第" .. i .. "章 测试标题" .. i, url = "u" .. i }
                    end
                    local function build(page)
                        return CatalogView:new{
                            book = { name = "perf_book", author = "perf" },
                            chapters = chs, dur_index = 99, page = page,
                            order = "asc", back_label = "返回",
                            on_select = function() end, on_back = function() end,
                            on_order_toggle = function() end, on_page_changed = function() end,
                        }
                    end
                    bench("catalog_page1", 5, function() build(1) end, "page_size=" .. tostring(page_size))
                    bench("catalog_page200", 5, function() build(200) end, "page_size=" .. tostring(page_size))
                    mark("flow=perf_bench_unit done books=" .. tostring(#books))
                end)
            end)
        elseif flow == "shelf_merge_unit" then
            -- 0.6.190（Q3）/ 0.6.192：刷新书架时「合并不覆盖」的确定性单测。
            -- 构造：本地 [A(进度 300, 刚读), B]；后端 [C(新书), B(进度 3, 旧), A(进度 5, 旧)]
            -- 期望：顺序 C,B,A（严格按后端顺序）；
            --       A 的进度仍是 300（本地较新，不被后端旧值覆盖）。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local MetaCache = require("xread.cache.meta_cache")
                    local root = "/tmp/xr_shelf_merge"
                    pcall(os.execute, "rm -rf " .. root)
                    local mc = MetaCache:new(root)
                    local now = os.time()
                    local A_local = { name = "A书", author = "a", bookUrl = "u://a",
                        durChapterIndex = 300, durChapterTime = now }
                    local B_local = { name = "B书", author = "b", bookUrl = "u://b",
                        durChapterIndex = 9, durChapterTime = now - 100 }
                    mc:putShelf({ A_local, B_local })
                    local B_remote = { name = "B书", author = "b", bookUrl = "u://b",
                        durChapterIndex = 3, durChapterTime = now - 5000 }
                    local C_remote = { name = "C书", author = "c", bookUrl = "u://c",
                        durChapterIndex = 1, durChapterTime = now - 50 }
                    local A_remote = { name = "A书", author = "a", bookUrl = "u://a",
                        durChapterIndex = 5, durChapterTime = now - 9000 }
                    local merged = mc:mergeShelf({ C_remote, B_remote, A_remote }, mc:getShelf(nil))
                    local order = ""
                    if type(merged) == "table" then
                        for _i, b in ipairs(merged) do
                            order = order .. (order == "" and "" or ",") .. tostring(b.name)
                        end
                    end
                    local a_idx = nil
                    for _i, b in ipairs(merged or {}) do
                        if b.bookUrl == "u://a" then a_idx = tonumber(b.durChapterIndex) end
                    end
                    local ok = (order == "C书,B书,A书") and (a_idx == 300)
                    -- 0.6.192：再确认合并结果落盘后读回来顺序不变（刷新/同步都用这条路径写回）
                    local persisted = ""
                    pcall(function()
                        mc:putShelf(merged)
                        for _i, b in ipairs(mc:getShelf(nil) or {}) do
                            persisted = persisted .. (persisted == "" and "" or ",") .. tostring(b.name)
                        end
                    end)
                    ok = ok and (persisted == "C书,B书,A书")
                    mc:putShelf({ B_local, A_local })
                    local mark_ok = mc:markOrderDirty()
                    local merged2 = mc:mergeShelf({ C_remote, A_remote, B_remote }, mc:getShelf(nil))
                    local dirty_order = ""
                    for _i, b in ipairs(merged2 or {}) do
                        dirty_order = dirty_order .. (dirty_order == "" and "" or ",") .. tostring(b.name)
                    end
                    local dirty_flag = false
                    pcall(function()
                        mc:putShelf(merged2)
                        dirty_flag = mc:orderDirty() and true or false
                    end)
                    local clear_flag = true
                    pcall(function()
                        mc:clearOrderDirty()
                        clear_flag = mc:orderDirty() and true or false
                    end)
                    ok = ok and mark_ok ~= nil and (dirty_order == "B书,A书,C书")
                        and dirty_flag and not clear_flag
                    mark(string.format("shelf_merge_unit order=%s a_idx=%s persisted=%s dirty_order=%s dirty_flag=%s clear_flag=%s verdict=%s",
                        order, tostring(a_idx), persisted, dirty_order, tostring(dirty_flag),
                        tostring(clear_flag), ok and "PASS" or "FAIL"))
                    pcall(os.execute, "rm -rf " .. root)
                end)
            end)
        elseif flow == "boot_manage" then
            UIManager:scheduleIn(4, function()
                SHARED.services.boot.showBootManage(self)
                mark("flow=boot_manage done")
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
                mark("flow=boot_manage_light done")
            end)
        elseif flow == "shelf_layout_switch" then
            -- 0.7.82：插件管理书架布局 4x4 / 3x3。切到 3x3 后书架每页 3 行 3 列（9 本），
            -- 切回 4x4 后每页 4 行 4 列（16 本）；页面数按各自每页张数重算。
            UIManager:scheduleIn(6, function()
                local old_mode = SHARED.services.settings_log.shelfLayoutMode(self)
                local books = {}
                for i = 1, 20 do
                    books[i] = {
                        bookUrl = "layout://" .. tostring(i),
                        name = "布局测试" .. tostring(i), title = "布局测试" .. tostring(i),
                        author = "测试", totalChapterNum = 100, durChapterIndex = 10,
                    }
                end
                local BookMap = require("xread.uikit.book_map")
                local miui_books = BookMap.toShelfBooks(books, {})
                local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shelf_layout.png"
                local function shot(tag)
                    local f = base:gsub("%.png$", "_" .. tag .. ".png")
                    pcall(function() Screen.bb:writePNG(f) end)
                    Autotest.log("shot=" .. f)
                end
                local L4 = Layout.miui_shelf(#books, "4x4")
                local L3 = Layout.miui_shelf(#books, "3x3")
                Autotest.logf("shelf_layout_unit 4x4 rows=%d cols=%d page_size=%d card=%dx%d",
                    L4.rows, L4.columns, L4.page_size, L4.card_w, L4.card_h)
                Autotest.logf("shelf_layout_unit 3x3 rows=%d cols=%d page_size=%d card=%dx%d",
                    L3.rows, L3.columns, L3.page_size, L3.card_w, L3.card_h)
                local seen = {}
                local function open_mode(mode, next_fn)
                    SHARED.services.settings_log.saveSetting(self, "shelf_layout", mode)
                    local got = SHARED.services.settings_log.shelfLayoutMode(self)
                    local ok, view = pcall(function()
                        return MiuiShelf.show{
                            books = miui_books, title = _("我的书架"), page = 1,
                            layout_mode = got,
                            on_back = function(v) pcall(function() Repaint.close(v) end) end,
                        }
                    end)
                    if not ok or not view then
                        Autotest.log("shelf_layout_switch open_failed mode=" .. mode)
                        UIManager:quit()
                        return
                    end
                    UIManager:scheduleIn(2.5, function()
                        local per = tonumber(view.perpage) or 0
                        local pages = tonumber(view.pages) or 0
                        seen[mode] = { got = got, perpage = per, pages = pages }
                        Autotest.logf("shelf_layout_view mode=%s got=%s perpage=%d pages=%d",
                            mode, tostring(got), per, pages)
                        shot(mode)
                        pcall(function() UIManager:close(view) end)
                        UIManager:scheduleIn(1.2, function() next_fn() end)
                    end)
                end
                open_mode("3x3", function()
                    open_mode("4x4", function()
                        SHARED.services.settings_log.saveSetting(self, "shelf_layout", old_mode)
                        local s3, s4 = seen["3x3"] or {}, seen["4x4"] or {}
                        local pass = (L3.rows == 3 and L3.columns == 3 and L3.page_size == 9)
                            and (L4.rows == 4 and L4.columns == 4 and L4.page_size == 16)
                            and s3.got == "3x3" and s3.perpage == 9 and s3.pages == 3
                            and s4.got == "4x4" and s4.perpage == 16 and s4.pages == 2
                        Autotest.logf("flow=shelf_layout_switch done 3x3=%s/%s/%s 4x4=%s/%s/%s verdict=%s",
                            tostring(s3.got), tostring(s3.perpage), tostring(s3.pages),
                            tostring(s4.got), tostring(s4.perpage), tostring(s4.pages),
                            pass and "PASS" or "FAIL")
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "home_layout_follow" then
            -- 0.7.84：首页书架预览跟随 4x4 / 3x3 布局（固定两行：4 列=8 本，3 列=6 本）。
            UIManager:scheduleIn(6, function()
                local old_mode = SHARED.services.settings_log.shelfLayoutMode(self)
                local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_home_layout.png"
                local seen = {}
                local mc = self.meta_cache
                local saved_shelf = mc:getShelf(nil)
                local seed_shelf = {}
                for i = 1, 10 do
                    local src = saved_shelf and saved_shelf[((i - 1) % math.max(1, #saved_shelf)) + 1] or {}
                    local b = {}
                    for k, v in pairs(src) do b[k] = v end
                    b.name = "布局夹具书" .. tostring(i)
                    b.bookUrl = "http://mock.local/layout/" .. tostring(i)
                    seed_shelf[i] = b
                end
                pcall(function() mc:putShelf(seed_shelf) end)
                local function shot(tag)
                    local f = base:gsub("%.png$", "_" .. tag .. ".png")
                    pcall(function() Screen.bb:writePNG(f) end)
                    Autotest.log("shot=" .. f)
                end
                local function open_mode(mode, next_fn)
                    SHARED.services.settings_log.saveSetting(self, "shelf_layout", mode)
                    if self._home_view then
                        pcall(function() UIManager:close(self._home_view) end)
                        self._home_view = nil
                    end
                    self._home_skip_skeleton = true
                    pcall(function() SHARED.services.home.showHome(self, 1) end)
                    self._home_skip_skeleton = nil
                    UIManager:scheduleIn(2.2, function()
                        local view = self._home_view
                        local cols = view and view.opts and tonumber(view.opts.shelf_columns) or 0
                        local rows = view and view.opts and tonumber(view.opts.shelf_home_rows) or 0
                        local n = view and view.opts and #(view.opts.shelf_books or {}) or 0
                        seen[mode] = { cols = cols, rows = rows, n = n }
                        Autotest.logf("home_layout_mode mode=%s cols=%d rows=%d books=%d",
                            mode, cols, rows, n)
                        shot(mode)
                        if next_fn then next_fn() end
                    end)
                end
                open_mode("3x3", function()
                    open_mode("4x4", function()
                        SHARED.services.settings_log.saveSetting(self, "shelf_layout", old_mode)
                        pcall(function() mc:putShelf(saved_shelf or {}) end)
                        local m3, m4 = seen["3x3"] or {}, seen["4x4"] or {}
                        local pass = m3.cols == 3 and m3.rows == 1 and m3.n == 3
                            and m4.cols == 4 and m4.rows == 2 and m4.n > 0 and m4.n <= 8
                        Autotest.logf("flow=home_layout_follow done 3x3=%sx%s/%s 4x4=%sx%s/%s verdict=%s",
                            tostring(m3.cols), tostring(m3.rows), tostring(m3.n),
                            tostring(m4.cols), tostring(m4.rows), tostring(m4.n),
                            pass and "PASS" or "FAIL")
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "home_layout_immediate" then
            -- 0.7.86：插件管理切换布局后无需翻页，首页预览立即重建生效。
            UIManager:scheduleIn(6, function()
                local old_mode = SHARED.services.settings_log.shelfLayoutMode(self)
                local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_home_layout_now.png"
                local function shot(tag)
                    local f = base:gsub("%.png$", "_" .. tag .. ".png")
                    pcall(function() Screen.bb:writePNG(f) end)
                    Autotest.log("shot=" .. f)
                end
                local function snap()
                    local v = self._home_view
                    local o = v and v.opts or {}
                    return tonumber(o.shelf_columns) or 0, tonumber(o.shelf_home_rows) or 0,
                        #(o.shelf_books or {})
                end
                SHARED.services.settings_log.saveSetting(self, "shelf_layout", "4x4")
                SHARED.services.boot.refreshHomeForShelfLayout(self)
                UIManager:scheduleIn(1.6, function()
                    local c4, r4, n4 = snap()
                    Autotest.logf("home_layout_immediate mode=4x4 cols=%d rows=%d books=%d", c4, r4, n4)
                    shot("4x4")
                    SHARED.services.settings_log.saveSetting(self, "shelf_layout", "3x3")
                    local refreshed = SHARED.services.boot.refreshHomeForShelfLayout(self)
                    UIManager:scheduleIn(1.6, function()
                        local c3, r3, n3 = snap()
                        Autotest.logf("home_layout_immediate mode=3x3 refreshed=%s cols=%d rows=%d books=%d",
                            tostring(refreshed), c3, r3, n3)
                        shot("3x3")
                        SHARED.services.settings_log.saveSetting(self, "shelf_layout", old_mode)
                        local pass = refreshed and c4 == 4 and r4 == 2 and n4 > 0 and n4 <= 8
                            and c3 == 3 and r3 == 1 and n3 == 3
                        Autotest.logf("flow=home_layout_immediate done verdict=%s",
                            pass and "PASS" or "FAIL")
                        UIManager:quit()
                    end)
                end)
            end)
        elseif flow == "skeleton_view" then
            -- 0.7.84：恢复书架加载页只显示标题与提示，无下方占位竖线。
            UIManager:scheduleIn(4, function()
                local Skeleton = require("xread.uikit.skeleton")
                local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_skeleton.png"
                local skel = Skeleton.show()
                UIManager:scheduleIn(1.2, function()
                    pcall(function() Screen.bb:writePNG(base) end)
                    Autotest.log("shot=" .. base)
                    if skel then pcall(function() skel:close() end) end
                    local pass = type(skel) == "table"
                    Autotest.logf("flow=skeleton_view done verdict=%s", pass and "PASS" or "FAIL")
                    UIManager:quit()
                end)
            end)
        elseif flow == "autosleep_probe" then
            -- 0.7.88：启动后确认休眠控制器已接管（原生 AutoSuspend 或兜底定时器）。
            UIManager:scheduleIn(4, function()
                local AutoSleep = require("xread.menus.autosleep")
                local st = AutoSleep.debug_state()
                Autotest.logf(
                    "flow=autosleep_probe mode=%s native=%s native_enabled=%s timer=%s cover_supported=%s cover_enabled=%s",
                    tostring(st.mode), tostring(st.native_count), tostring(st.native_enabled),
                    tostring(st.timer_armed), tostring(st.cover_supported), tostring(st.cover_enabled))
                local pass = (st.mode == "native" or st.mode == "fallback")
                    and AutoSleep.timeout_seconds("1") == 60
                    and AutoSleep.timeout_seconds("10") == 900
                Autotest.logf("flow=autosleep_probe done verdict=%s", pass and "PASS" or "FAIL")
                UIManager:quit()
            end)
        elseif flow == "battery_icon_levels" then
            -- 0.8.16：顶栏电池图标分 5 档（100%=4条，75%=3条，50%=2条，25%=1条，0%=0条），
            -- 并验证 updateHeader 电量跨档时图标即时切换。
            UIManager:scheduleIn(6, function()
                local orig = ActivityStatus.device_status
                local levels = { "100%", "75%", "50%", "25%", "0%" }
                local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_battery.png"
                local results = {}
                local idx = 0
                local function shot(tag)
                    local f = base:gsub("%.png$", "_" .. tag .. ".png")
                    pcall(function() Screen.bb:writePNG(f) end)
                    Autotest.log("shot=" .. f)
                end
                local function rebuild(pct)
                    ActivityStatus.device_status = function()
                        return { wifi_text = "已连接", wifi_connected = true, battery_text = pct }
                    end
                    if self._home_view then
                        pcall(function() UIManager:close(self._home_view) end)
                        self._home_view = nil
                    end
                    pcall(function() SHARED.services.home.showHome(self, 1) end)
                end
                local function finish()
                    ActivityStatus.device_status = orig
                    local pass = #results == #levels
                    for _, it in ipairs(results) do
                        if it.got ~= it.want then pass = false end
                    end
                    local parts = {}
                    for _, it in ipairs(results) do
                        parts[#parts + 1] = it.pct .. "=" .. tostring(it.got)
                    end
                    Autotest.logf("flow=battery_icon_levels done %s verdict=%s",
                        table.concat(parts, ","), pass and "PASS" or "FAIL")
                    UIManager:quit()
                end
                local step
                step = function()
                    idx = idx + 1
                    local pct = levels[idx]
                    if not pct then finish() return end
                    rebuild(pct)
                    UIManager:scheduleIn(2.2, function()
                        local view = self._home_view
                        local want = require("xread.uikit.icon_registry").batteryKey(pct)
                        local got = view and view._header_battery_icon_key
                        results[#results + 1] = { pct = pct, got = got, want = want }
                        Autotest.logf("battery_icon_level pct=%s got=%s want=%s",
                            pct, tostring(got), tostring(want))
                        shot(pct:gsub("%%", ""))
                        if idx == 1 and view then
                            view:updateHeader{ battery_text = "75%" }
                            UIManager:scheduleIn(0.8, function()
                                local key2 = view and view._header_battery_icon_key
                                Autotest.logf("battery_icon_update from=100%% to=75%% got=%s want=battery-3",
                                    tostring(key2))
                                if key2 ~= "battery-3" then
                                    results[#results + 1] = { pct = "update75", got = key2, want = "battery-3" }
                                end
                                UIManager:scheduleIn(0.6, step)
                            end)
                        else
                            UIManager:scheduleIn(1.2, step)
                        end
                    end)
                end
                step()
            end)
        elseif flow == "more_panel_view" then
            -- 0.7.30：更多面板图标验收截图。
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showMorePanel(self)
                mark("flow=more_panel_view done")
            end)
        elseif flow == "about_edge" then
            UIManager:scheduleIn(4, function()
                SHARED.services.update.showAboutPanel(self, true)
                mark("flow=about_edge done")
            end)
        elseif flow == "cache_manage" then
            -- 0.6.183 回归：缓存管理面板（额度行 / 实际总占用明细不能溢出压字）
            UIManager:scheduleIn(6, function()
                SHARED.services.menu_entries.showCacheManage(self)
                mark("flow=cache_manage done")
                if os.getenv("XREAD_SHOT") == "1" then
                    local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                    for i = 1, 2 do
                        local n = i
                        UIManager:scheduleIn(2 + n * 2, function()
                            pcall(function()
                                local f = base:gsub("%.png$", "") .. "_" .. tostring(n) .. ".png"
                                require("device").screen.bb:writePNG(f)
                                Autotest.log("shot=" .. f)
                            end)
                        end)
                    end
                end
            end)
        elseif flow == "async_http_cancel" then
            -- 0.8.43 真机异常退出回归：取消在途异步 HTTP 子进程，回调不得触发。
            UIManager:scheduleIn(4, function()
                local Async = require("xread.net.async_http")
                local callback_hit = false
                local req = Async.get("http://10.255.255.1:7777/slow", { timeout = 20 }, function()
                    callback_hit = true
                end)
                UIManager:scheduleIn(0.5, function()
                    Async.cancel(req)
                    UIManager:scheduleIn(1.5, function()
                        Autotest.log("async_cancel cancelled=" .. tostring(req.cancelled == true)
                            .. " callback=" .. tostring(callback_hit)
                            .. " active=" .. tostring(Async._active ~= nil))
                        mark("flow=async_http_cancel done")
                    end)
                end)
            end)
        elseif flow == "update_check" then
            -- 0.6.181 回归：手动「检查更新」在没有任何可用包时，弹窗必须是
            -- 「检查更新 / 当前 x 已是最新版本」，不应出现「检查更新失败」。
            UIManager:scheduleIn(8, function()
                SHARED.services.update.checkForUpdateInteractive(self)
                mark("flow=update_check fired")
                if os.getenv("XREAD_SHOT") == "1" then
                    local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_shot.png"
                    for i = 1, 5 do
                        local n = i
                        UIManager:scheduleIn(10 + n * 8, function()
                            pcall(function()
                                local f = base:gsub("%.png$", "") .. "_" .. tostring(n) .. ".png"
                                require("device").screen.bb:writePNG(f)
                                Autotest.log("shot=" .. f)
                            end)
                        end)
                    end
                end
            end)
        elseif flow == "layout_edge" then
            -- 边界数据：超长书名 / 空作者 / 无封面 / 进度 0 / 超过一页，
            -- 直接用假 books 开全屏书架，不依赖后端。
            UIManager:scheduleIn(5, function()
                local books = {}
                for i = 1, 13 do
                    books[i] = {
                        bookUrl = "edge://" .. tostring(i),
                        title = (i == 1) and string.rep("超长书名压测", 10) or ("边界书 " .. tostring(i)),
                        author = (i == 2) and "" or ("作者" .. tostring(i)),
                        progress = (i == 3) and 0 or ((i * 7) % 101),
                    }
                end
                local ok, view = pcall(function()
                    return MiuiShelf.show{
                        books = books,
                        title = _("边界测试"),
                        page = 1,
                        show_actions = true,
                        on_back = function(v) pcall(function() Repaint.close(v) end) end,
                    }
                end)
                self._edge_view = ok and view or nil
                mark("flow=layout_edge done ok=" .. tostring(ok) .. " n=" .. tostring(#books))
            end)
        elseif flow == "shelf_paging" then
            -- 全屏书架翻页：每页重建整棵树，验证旧树被释放后不崩、翻页数正确。
            UIManager:scheduleIn(5, function()
                local books = {}
                for i = 1, 30 do
                    books[i] = {
                        bookUrl = "page://" .. tostring(i),
                        title = "翻页测试 " .. tostring(i),
                        author = "作者",
                        progress = i % 100,
                    }
                end
                local ok, view = pcall(function()
                    return MiuiShelf.show{
                        books = books,
                        title = _("翻页测试"),
                        page = 1,
                        show_actions = true,
                        on_back = function(v) pcall(function() Repaint.close(v) end) end,
                    }
                end)
                self._paging_view = ok and view or nil
                mark("flow=shelf_paging open ok=" .. tostring(ok)
                    .. " pages=" .. tostring(ok and view and view.pages or 0))
                if not ok or not view then return end
                UIManager:scheduleIn(3, function()
                    pcall(function() view:_change_page(1) end)
                    UIManager:scheduleIn(3, function()
                        pcall(function() view:_change_page(1) end)
                        UIManager:scheduleIn(3, function()
                            pcall(function() view:_change_page(-1) end)
                            UIManager:scheduleIn(2, function()
                                mark("flow=shelf_paging done page=" .. tostring(view.page)
                                    .. " pages=" .. tostring(view.pages))
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "shelf_swipe_back_unit" then
            -- 0.6.229：书架第 1 页继续向右滑必须回到首页；非第 1 页仍先翻上一页。
            UIManager:scheduleIn(5, function()
                local books = {}
                for i = 1, 50 do
                    books[i] = { bookUrl = "back://" .. tostring(i), title = "回退测试 " .. tostring(i), author = "作者", progress = 0 }
                end
                local backs = 0
                local ok, view = pcall(function()
                    return MiuiShelf.show{
                        books = books, title = _("回退测试"), page = 1, show_actions = true,
                        on_back = function(v) pcall(function() Repaint.close(v) end) end,
                        on_swipe_back = function() backs = backs + 1 end,
                    }
                end)
                if not ok or not view then
                    mark("flow=shelf_swipe_back_unit done verdict=FAIL reason=no_view")
                    return
                end
                UIManager:scheduleIn(2, function()
                    local pages = view.pages
                    pcall(function() view:onShelfSwipe(nil, { direction = "east" }) end)
                    local p1 = view.page
                    local b1 = backs
                    pcall(function() view:onShelfSwipe(nil, { direction = "west" }) end)
                    local p2 = view.page
                    pcall(function() view:onShelfSwipe(nil, { direction = "east" }) end)
                    local p3 = view.page
                    pcall(function() view:onShelfSwipe(nil, { direction = "east" }) end)
                    local p4 = view.page
                    local b4 = backs
                    -- 0.6.276：末页继续向后滑 / 点右箭头：停在本页，不再环回首页。
                    view.page = pages
                    pcall(function() view:onShelfSwipe(nil, { direction = "west" }) end)
                    local pn = view.page
                    local bn = backs
                    -- 第 1 页点左箭头：回首页（第 0 页）。
                    view.page = 1
                    pcall(function() view:_prev() end)
                    local bp = backs
                    -- 末页点右箭头：不动作，不动 backs。
                    view.page = pages
                    pcall(function() view:_next() end)
                    local bnext = backs
                    local pass = (pages >= 2 and p1 == 1 and b1 == 1 and p2 == 2 and p3 == 1
                        and p4 == 1 and b4 == 2 and pn == pages and bn == 2
                        and bp == 3 and bnext == 3)
                    mark(string.format("flow=shelf_swipe_back_unit done pages=%d p1=%d backs1=%d p2=%d p3=%d p4=%d backs=%d pN=%d backsN=%d backsPrev=%d backsNext=%d verdict=%s",
                        pages, p1, b1, p2, p3, p4, b4, pn, bn, bp, bnext, pass and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "cover_trim_unit" then
            -- 0.6.280：封面缓存按最久未用回收，压到上限以内；受保护的指纹不删。
            UIManager:scheduleIn(5, function()
                local dir = "/tmp/xread_cover_trim_probe"
                os.execute("rm -rf " .. dir)
                require("util").makePath(dir)
                local png = string.char(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
                local function exists(name)
                    local f = io.open(dir .. "/" .. name, "rb")
                    if f then f:close() return true end
                    return false
                end
                local function write(name, kb, mtime)
                    local f = io.open(dir .. "/" .. name, "wb")
                    if not f then return false end
                    f:write(png)
                    f:write(string.rep("0", kb * 1024))
                    f:close()
                    if mtime then os.execute(string.format("touch -d @%d %s/%s", mtime, dir, name)) end
                    return true
                end
                -- 4 张各 1MB（上限 2.5MB，最老的 aaaa 受保护）
                -- 期望：删 bbbb、cccc，留下受保护的 aaaa 和最新的 dddd
                write("aaaaaaa1-1.png", 1024, 1000)
                write("bbbbbbb2-2.png", 1024, 2000)
                write("ccccccc3-3.png", 1024, 3000)
                write("ddddddd4-4.png", 1024, 4000)
                local ok, CoverCache = pcall(require, "xread.cache.cover_cache")
                if not ok then
                    mark("flow=cover_trim_unit done verdict=FAIL reason=no_cover_cache")
                    return
                end
                local cc = CoverCache:new(dir, "", nil)
                local before = cc:stats()
                local rm, freed = cc:trim(2.5, "aaaaaaa1-")
                local after = cc:stats()
                local kept_protected = exists("aaaaaaa1-1.png")
                local kept_newest = exists("ddddddd4-4.png")
                local gone_mid = (not exists("bbbbbbb2-2.png")) and (not exists("ccccccc3-3.png"))
                local pass = (before.files == 4) and (rm == 2) and (after.files == 2)
                    and kept_protected and kept_newest and gone_mid
                mark(string.format(
                    "flow=cover_trim_unit done files=%d->%d rm=%d freed=%d protect=%s newest=%s mid_gone=%s verdict=%s",
                    before.files, after.files, rm, freed, tostring(kept_protected),
                    tostring(kept_newest), tostring(gone_mid), pass and "PASS" or "FAIL"))
                os.execute("rm -rf " .. dir)
            end)
        elseif flow == "recent_pick_unit" then
            -- 0.6.278：最近阅读的唯一选取规则（时间优先 -> 章节号 -> last_url 覆盖 -> only_started 过滤）
            UIManager:scheduleIn(5, function()
                local ok, MetaCache = pcall(require, "xread.cache.meta_cache")
                if not ok then
                    mark("flow=recent_pick_unit done verdict=FAIL reason=no_meta_cache")
                    return
                end
                local mc = MetaCache:new("/tmp/xread_recent_pick_probe")
                local books = {
                    { bookUrl = "u://a", durChapterIndex = 500, durChapterTime = 100 },
                    { bookUrl = "u://b", durChapterIndex = 3,   durChapterTime = 900 },
                    { bookUrl = "u://c", durChapterIndex = 40,  durChapterTime = 900 },
                    { bookUrl = "u://d", durChapterIndex = 0,   durChapterTime = 0 },
                }
                local by_time = mc:pickRecent(books, nil)
                local tie_ok = (by_time == books[3])
                local last_ok = (mc:pickRecent(books, "u://a") == books[1])
                local started_ok = (mc:pickRecent(books, nil, { only_started = true }) == books[3])
                local empty_ok = (mc:pickRecent({}, nil) == nil)
                local alone_ok = false
                local only_started = mc:pickRecent({ books[4] }, nil, { only_started = true })
                alone_ok = (only_started == nil)
                local pass = tie_ok and last_ok and started_ok and empty_ok and alone_ok
                mark(string.format(
                    "flow=recent_pick_unit done time=%s tie=%s last=%s started=%s empty=%s unstarted=%s verdict=%s",
                    tostring(by_time and by_time.bookUrl), tostring(tie_ok), tostring(last_ok),
                    tostring(started_ok), tostring(empty_ok), tostring(alone_ok),
                    pass and "PASS" or "FAIL"))
            end)
        elseif flow == "module_identity_unit" then
            -- 0.6.277：斜杠写法会另开一份模块体（package.loaded 两条键），模块级 local 状态裂成两份。
            -- 判据：启动链走完后，package.loaded 里不许出现任何 "/" 形态的内部模块键；
            -- 点号写法必须命中同一张表（timer 的任务表在模块级 local，裂开就没有跨模块去重）。
            UIManager:scheduleIn(5, function()
                local bad = {}
                for k in pairs(package.loaded) do
                    if type(k) == "string" and k:find("/", 1, true)
                        and (k:sub(1, 5) == "xread" or k:sub(1, 6) == "xread.") then
                        bad[#bad + 1] = k
                    end
                end
                local TimerA = require("xread.core.timer")
                local TimerB = package.loaded["xread/core/timer"]
                local same = (
                    TimerA ~= nil and TimerB == nil
                    and TimerA == require("xread.core.timer")
                )
                local kit = require("xread.uikit.ui_kit")
                local metric_clamp = require("xread.core.metrics").clamp
                local clamp_ok = (kit.clamp == nil) and type(metric_clamp) == "function"
                    and metric_clamp(5, 0, 3) == 3
                local pass = (#bad == 0) and same and clamp_ok
                mark(string.format(
                    "flow=module_identity_unit done slash_keys=%d same=%s kit_clamp=%s verdict=%s",
                    #bad, tostring(same), tostring(clamp_ok), pass and "PASS" or "FAIL"))
                if #bad > 0 then
                    mark("module_identity_unit leaked_keys=" .. table.concat(bad, ","))
                end
            end)
        elseif flow == "home_night_switch_unit" then
            -- 0.6.275（#3）：首页切昼夜不能闪「阅读X 正在恢复书架…」骨架页。
            -- 旧实现先 close 首页 + 置 nil 再 showHome，因为已无首页实例而掉进首次进入的骨架分支。
            -- 对照组：按旧写法必须能重现骨架（证明判据有效）；实际组：新写法一次都不许出现。
            UIManager:scheduleIn(6, function()
                local inst = self
                if not inst then
                    mark("flow=home_night_switch_unit done verdict=FAIL reason=no_plugin")
                    return
                end
                inst._home_skip_skeleton = true
                local ok0, e0 = pcall(function() SHARED.services.home.showHome(inst, 1) end)
                inst._home_skip_skeleton = nil
                mark("home_night_baseline ok=" .. tostring(ok0) .. " err=" .. tostring(e0))
                UIManager:scheduleIn(2, function()
                    local Skeleton = require("xread.uikit.skeleton")
                    local shown = 0
                    local orig = Skeleton.show
                    Skeleton.show = function(...)
                        shown = shown + 1
                        return orig(...)
                    end
                    -- 对照（旧路径）：先关首页再 showHome
                    local v0 = inst._home_view
                    if v0 then pcall(function() UIManager:close(v0) end) end
                    inst._home_view = nil
                    local ok_old = pcall(function() SHARED.services.home.showHome(inst, 1) end)
                    local old_shown = shown
                    UIManager:scheduleIn(2, function()
                        -- 实际（新路径）：不关首页，带 skip 标志直接重建
                        shown = 0
                        inst._home_skip_skeleton = true
                        local ok_new = pcall(function() SHARED.services.home.showHome(inst, 1) end)
                        inst._home_skip_skeleton = nil
                        local new_shown = shown
                        Skeleton.show = orig
                        local view = inst._home_view
                        local alive = (view ~= nil) and (not view._miu_closed)
                        local pass = ok0 and ok_old and ok_new
                            and old_shown > 0 and new_shown == 0 and alive == true
                        mark(string.format("flow=home_night_switch_unit done skeleton_old=%d skeleton_new=%d alive=%s ok=%s/%s/%s verdict=%s",
                            old_shown, new_shown, tostring(alive),
                            tostring(ok0), tostring(ok_old), tostring(ok_new),
                            pass and "PASS" or "FAIL"))
                    end)
                end)
            end)
        elseif flow == "shelf_cover_page_unit" then
            -- 0.6.274（#1）：书架每页 16 张（4 行 × 4 列），外面算「本页哪几本、封面多大」
            -- 必须用同一套几何。旧代码拿 rows=3 的旧书架布局（每页 12 本）切页，
            -- 每页最后一行 4 本永远不进封面队列 —— 用户看到的就是「最后一行封面反复加载 /
            -- 回首页再回来又变占位」。
            UIManager:scheduleIn(5, function()
                local books = {}
                for i = 1, 54 do
                    books[i] = { bookUrl = "page://" .. tostring(i), title = "分页 " .. tostring(i), author = "作者", progress = 0 }
                end
                local ok, view = pcall(function()
                    return MiuiShelf.show{
                        books = books, title = _("分页测试"), page = 1,
                        on_back = function(v) pcall(function() Repaint.close(v) end) end,
                    }
                end)
                if not ok or not view then
                    mark("flow=shelf_cover_page_unit done verdict=FAIL reason=no_view")
                    return
                end
                local Layout = require("xread.uikit.layout")
                local L = Layout.miui_shelf(#books)
                local perpage = tonumber(view.perpage) or 0
                local pages = tonumber(view.pages) or 0
                local want_pages = math.max(1, math.ceil(#books / (perpage > 0 and perpage or 1)))
                local cards = view._cards and #view._cards or 0
                local last_index = math.min(#books, perpage)
                local ok1, r1 = pcall(function() return view:updateItem(1, books[1]) end)
                local ok2, r2 = pcall(function() return view:updateItem(last_index, books[last_index]) end)
                local upd_first = ok1 and r1 == true
                local upd_last = ok2 and r2 == true
                -- 不在本页的第 perpage+1 本：必须拒绝（否则会把别的页的卡片换进本页）
                local upd_off = nil
                pcall(function() upd_off = view:updateItem(perpage + 1, books[perpage + 1]) end)
                local pass = (perpage > 0 and L.page_size == perpage and pages == want_pages
                    and cards == last_index and upd_first and upd_last and upd_off == false)
                mark(string.format("flow=shelf_cover_page_unit done perpage=%d layout=%d pages=%d want=%d cards=%d last=%d upd=%s off=%s verdict=%s",
                    perpage, L.page_size, pages, want_pages, cards, last_index,
                    tostring(upd_first and upd_last), tostring(upd_off), pass and "PASS" or "FAIL"))
            end)
        elseif flow == "catalog_page_inplace_unit" then
            -- 0.7.89：目录翻页/倒序切换必须原地更新右侧列表，不重建整页（不再经 reopen）。
            UIManager:scheduleIn(3, function()
                local CatalogView = require("xread.book.catalog_view")
                local Repaint = require("xread.uikit.repaint")
                local chs = {}
                for i = 1, 30 do chs[i] = { title = "第" .. i .. "章 原地翻页测试", url = "u" .. i } end
                local cache_state = { [1] = "cached" }
                local reopened = false
                local backs = 0
                local v = CatalogView:new{
                    book = { name = "原地翻页书", author = "作者" },
                    chapters = chs, dur_index = 1, page = 1, order = "asc", back_label = "返回",
                    cache_fn = function(i) return cache_state[i] end,
                    on_select = function() end, on_back = function() backs = backs + 1 end,
                    on_order_toggle = function() end,
                    on_page_changed = function() reopened = true end,
                }
                local L = v._layout or {}
                local page_size = v._page_size or L.page_size or 12
                local pages = math.max(1, math.ceil(#chs / page_size))
                local old_grid, old_info, old_order_btn = v._grid, v._page_info_text, v._order_btn
                local list_call, footer_call
                local orig = Repaint.setDirty
                Repaint.setDirty = function(target, mode, region)
                    if type(mode) == "function" then
                        local m, r = mode()
                        if r and r.w == L.right_w and not list_call then list_call = { m = m, r = r } end
                    else
                        local r = region
                        if r and r.w < L.screen_w then footer_call = { m = mode, r = r } end
                    end
                    return orig(target, mode, region)
                end
                local ok_turn = pcall(function() return v:onPageChanged(2) end)
                local first_after_turn = v._chapter_rows and v._chapter_rows[1] and v._chapter_rows[1].chapter_index
                local ok_order = pcall(function() return v:setPage(1, "desc") end)
                local first_after_desc = v._chapter_rows and v._chapter_rows[1] and v._chapter_rows[1].chapter_index
                local sw_north_edge = v:onCatalogSwipe(nil, { direction = "north" })
                local page_after_edge = v.page
                local sw_south = v:onCatalogSwipe(nil, { direction = "south" })
                local page_after_south = v.page
                local sw_north = v:onCatalogSwipe(nil, { direction = "north" })
                local page_after_north = v.page
                local sw_west = v:onCatalogSwipe(nil, { direction = "west" })
                local sw_east = v:onCatalogSwipe(nil, { direction = "east" })
                local sw_bad = v:onCatalogSwipe(nil, { direction = "diag" })
                local sr = v._swipe_region
                local gse = v.ges_events and v.ges_events.CatalogSwipe and v.ges_events.CatalogSwipe[1]
                local swipe_ok = sw_north_edge and page_after_edge == 1
                    and sw_south and page_after_south == 2
                    and sw_north and page_after_north == 1
                    and sw_west and sw_east and backs == 2 and sw_bad == false
                    and sr and sr.x == L.left_w + L.divider and sr.y == L.header_h
                    and sr.w == L.right_w and sr.h == L.body_h
                    and gse and gse.ges == "swipe" and gse.range == sr
                    and not sr:contains({ x = 0, y = 0, w = 1, h = 1 })
                Repaint.setDirty = orig
                local pass = ok_turn and ok_order and not reopened
                    and v._grid == old_grid
                    and old_info == v._page_info_text
                    and old_order_btn == v._order_btn
                    and first_after_turn == page_size + 1
                    and first_after_desc == #chs
                    and v.page == 1 and v.order == "desc"
                    and v._order_btn and v._order_btn.text == "正序"
                    and list_call ~= nil and list_call.m == Repaint.catalog_mode()
                    and list_call.r.x == L.left_w + L.divider
                    and list_call.r.y == v._list_top_y
                    and list_call.r.h == v._list_body_h
                    and v._page_info_text and v._page_buttons and #v._page_buttons == 2
                    and v._page_info_text.text == "1 / " .. tostring(pages)
                    and v._page_buttons[1].state == "disabled"
                    and v._page_buttons[2].state == "normal"
                    and footer_call ~= nil and footer_call.r.x >= L.left_w + L.divider
                    and footer_call.r.w <= L.right_w and footer_call.r.h < L.footer_h
                    and swipe_ok
                mark(string.format(
                    "flow=catalog_page_inplace_unit done reused=%s first=%s desc_first=%s swipe=%s reopened=%s list=%s footer=%s pages=%d verdict=%s",
                    tostring(v._grid == old_grid), tostring(first_after_turn), tostring(first_after_desc),
                    tostring(swipe_ok), tostring(reopened), tostring(list_call ~= nil), tostring(footer_call ~= nil), pages,
                    pass and "PASS" or "FAIL"))
            end)
        elseif flow == "catalog_row_dirty_unit" then
            -- 0.6.274（#2）：目录行三态局部刷新的脏区必须正好盖住变化的那一行。
            -- 旧实现按 (行高 + gap) 递推 y，行号越大偏得越多（第 8 行已经偏 7*gap≈35px），
            -- 重画时只刷到半行，旧底色留在屏幕上 —— 用户看到的「灰块残缺 / 只剩一条灰带」。
            UIManager:scheduleIn(3, function()
                local CatalogView = require("xread.book.catalog_view")
                local Repaint = require("xread.uikit.repaint")
                local chs = {}
                for i = 1, 12 do
                    chs[i] = { title = "第" .. i .. "章 脏区测试", url = "u" .. i }
                end
                local state = {}
                local ok_build, v = pcall(function()
                    return CatalogView:new{
                        book = { name = "脏区书", author = "作者" },
                        chapters = chs, dur_index = 12, page = 1, order = "asc", back_label = "返回",
                        cache_fn = function(i) return state[i] end,
                        on_select = function() end, on_back = function() end,
                        on_order_toggle = function() end, on_page_changed = function() end,
                    }
                end)
                if not ok_build or not v then
                    mark("flow=catalog_row_dirty_unit done verdict=FAIL reason=no_view")
                    return
                end
                local cap_m, cap_r
                local orig = Repaint.setDirty
                Repaint.setDirty = function(target, mode, region)
                    if type(mode) == "function" then
                        local m, r = mode()
                        cap_m, cap_r = m, r
                    end
                    return orig(target, mode, region)
                end
                state[8] = "cached"
                -- 0.7.17 起 _refreshCacheRows 只认快照（nil 也是结论），外部改了状态
                -- 必须像轮询循环那样先重算签名，否则快照全是 nil，永远刷不出脏区。
                -- 0.7.19：pcall 失败必须当场报（吞掉会伪装成「脏区几何不符」），
                -- 且要守住 sig ~= _cache_sig —— 这是 tick 进刷新的前置条件；签名算法
                -- 将来漏算某行时该用例必须 FAIL，不能靠 _refreshCacheRows 刷出脏区蒙混过去。
                local old_sig = v._cache_sig
                local ok_sig, sig = pcall(function() return v:_cacheSignature() end)
                if not ok_sig then
                    Repaint.setDirty = orig
                    mark("flow=catalog_row_dirty_unit done verdict=FAIL reason=no_signature")
                    return
                end
                if sig == old_sig then
                    Repaint.setDirty = orig
                    mark("flow=catalog_row_dirty_unit done verdict=FAIL reason=sig_unchanged")
                    return
                end
                v._cache_sig = sig
                local ok_ref, refreshed = pcall(function() return v:_refreshCacheRows() end)
                Repaint.setDirty = orig
                local L = v._layout or {}
                local want_y = (v._list_top_y or 0) + 7 * (L.row_h or 0) - (L.gap or 0)
                local want_h = (L.row_h or 0) + 2 * (L.gap or 0)
                local got_y = cap_r and cap_r.y or -1
                local got_h = cap_r and cap_r.h or -1
                local got_w = cap_r and cap_r.w or -1
                local pass = ok_ref and refreshed == true and cap_r ~= nil
                    and got_y == want_y and got_h == want_h and got_w == (L.right_w or -2)
                mark(string.format("flow=catalog_row_dirty_unit done y=%d want_y=%d h=%d want_h=%d w=%d right_w=%d verdict=%s",
                    got_y, want_y, got_h, want_h, got_w, L.right_w or -2, pass and "PASS" or "FAIL"))
            end)
        elseif flow == "shelf_remove_keep_page" then
            -- 0.6.215 回归：在书架第 2 页删除书籍后，重建必须还停在第 2 页。
            -- 旧实现 miui 内部翻了页，但插件 _shelf_page 从没同步；
            -- _refreshShelvesAfterRemove 拿它重建时永远是进入书架时的第 1 页。
            UIManager:scheduleIn(5, function()
                local books = {}
                for i = 1, 30 do
                    books[i] = {
                        bookUrl = "page://" .. tostring(i),
                        title = "删书分页测试 " .. tostring(i),
                        author = "作者",
                    }
                end
                self._shelf_books = books
                pcall(function() SHARED.services.shelf.showMiuiShelfGrid(self, books, 1, {}) end)
                UIManager:scheduleIn(2, function()
                    local view = self._shelf_view
                    if not view then
                        mark("flow=shelf_remove_keep_page done verdict=FAIL reason=no_view")
                        return
                    end
                    pcall(function() view:_change_page(1) end)
                    local retained = tonumber(self._shelf_page) or 0
                    -- 第 2 页第一本是 page://13；删掉它后，第 2 页应从 page://14 开始。
                    local victim = books[13]
                    local remaining = {}
                    for i = 1, #books do
                        if i ~= 13 then remaining[#remaining + 1] = books[i] end
                    end
                    local captured_page, same_view = nil, false
                    local shelf_svc = SHARED.services.shelf
                    local orig_refresh = shelf_svc.refreshMiuiShelfGrid
                    shelf_svc.refreshMiuiShelfGrid = function(_, list, page, covers)
                        captured_page = tonumber(page) or 0
                        local ok = orig_refresh(_, list, page, covers)
                        same_view = self._shelf_view == view
                        return ok
                    end
                    pcall(function() SHARED.services.cache_ops._refreshShelvesAfterRemove(self, victim, remaining) end)
                    shelf_svc.refreshMiuiShelfGrid = orig_refresh
                    local expected_page = 2
                    local page_ok = retained == expected_page
                        and captured_page == expected_page and same_view
                    mark(string.format(
                        "flow=shelf_remove_keep_page done view_page=%s retained=%s refresh=%s same_view=%s expected=%s verdict=%s",
                        tostring(view.page), tostring(retained), tostring(captured_page), tostring(same_view),
                        tostring(expected_page), page_ok and "PASS" or "FAIL"))
                    pcall(function() Repaint.close(view) end)
                end)
            end)
        elseif flow == "silent_order_unit" then
            UIManager:scheduleIn(4, function()
                local okp, err = pcall(function()
                    local MetaCache = require("xread.cache.meta_cache")
                    local Json = require("xread.core.json")
                    local dir = "/tmp/xread_silent_order_unit"
                    os.execute("rm -rf " .. dir)
                    require("util").makePath(dir)
                    local mc = MetaCache:new(dir)
                    local function mk(u) return { bookUrl = u, name = u, durChapterIndex = 0, durChapterTime = 0 } end
                    local function raw(order, dirty)
                        local f = io.open(dir .. "/shelf.json", "w")
                        f:write(Json.encode({ time = os.time(), books = order, order_dirty = dirty and true or nil }))
                        f:close()
                        mc._shelf_memo = nil
                    end
                    local hits = 0
                    mc.on_order_dirty = function() hits = hits + 1 end
                    raw({ mk("u:a"), mk("u:b"), mk("u:c") }, false)
                    mc:updateShelfProgress("u:c", 1, os.time(), {})
                    local hits1, dirty1 = hits, mc:orderDirty()
                    local top1 = mc:getShelf(nil)[1].bookUrl
                    -- 子进程已把 C 置顶并标脏，父进程随后只更新进度（不再移动）也必须通知调度
                    raw({ mk("u:c"), mk("u:a"), mk("u:b") }, true)
                    mc:updateShelfProgress("u:c", 2, os.time(), {})
                    local hits2, dirty2 = hits, mc:orderDirty()
                    -- 干净且未移动时不应重复通知
                    mc:clearOrderDirty()
                    mc:updateShelfProgress("u:c", 3, os.time(), {})
                    local hits3, clean = hits, not mc:orderDirty()
                    os.execute("rm -rf " .. dir)
                    local ok = hits1 == 1 and hits2 == 2 and hits3 == 2
                        and dirty1 and dirty2 and clean and top1 == "u:c"
                    mark(string.format(
                        "flow=silent_order_unit done hits1=%d hits2=%d hits3=%d dirty1=%s dirty2=%s clean=%s top=%s verdict=%s",
                        hits1, hits2, hits3, tostring(dirty1), tostring(dirty2), tostring(clean), tostring(top1),
                        ok and "PASS" or "FAIL"))
                end)
                if not okp then
                    mark("flow=silent_order_unit done verdict=FAIL reason=" .. tostring(err))
                end
            end)
        elseif flow == "shelf_page_cache_unit" then
            UIManager:scheduleIn(5, function()
                local books = {}
                for i = 1, 35 do
                    books[i] = { bookUrl = "cache://" .. tostring(i), title = "翻页缓存测试 " .. tostring(i), author = "作者" }
                end
                self._shelf_books = books
                pcall(function() SHARED.services.shelf.showMiuiShelfGrid(self, books, 1, {}) end)
                UIManager:scheduleIn(2, function()
                    local v = self._shelf_view
                    if not v then
                        mark("flow=shelf_page_cache_unit done verdict=FAIL reason=no_view")
                        return
                    end
                    local t0 = os.clock()
                    local ok1, err1 = pcall(function() v:_change_page(1) end)
                    local first_ms = (os.clock() - t0) * 1000
                    local page2, hit1 = v.page, v._last_page_cache_hit
                    local layer2 = v[1]
                    t0 = os.clock()
                    pcall(function() v:_change_page(-1) end)
                    local back_ms = (os.clock() - t0) * 1000
                    local page1, hit2, layer_back = v.page, v._last_page_cache_hit, v[1]
                    t0 = os.clock()
                    pcall(function() v:_change_page(1) end)
                    local again_ms = (os.clock() - t0) * 1000
                    local hit3, layer_again = v._last_page_cache_hit, v[1]
                    local count = 0
                    for _ in pairs(v._page_cache or {}) do count = count + 1 end
                    local limit = v:_page_cache_limit()
                    local ok = ok1 and page2 == 2 and page1 == 1 and hit1 == false and hit2 == true
                        and hit3 == true and layer_back ~= layer2 and layer_again == layer2
                        and count <= limit
                    mark(string.format(
                        "flow=shelf_page_cache_unit done first_ms=%.1f back_ms=%.1f again_ms=%.1f hit1=%s hit2=%s hit3=%s page=%d/%d cache=%d limit=%d err=%s verdict=%s",
                        first_ms, back_ms, again_ms, tostring(hit1), tostring(hit2), tostring(hit3),
                        page1, page2, count, limit, tostring(err1), ok and "PASS" or "FAIL"))
                    pcall(function() Repaint.close(v) end)
                end)
            end)
        elseif flow == "memory_info" then
            -- 内存档位与缓存策略快照（供 XREAD_MEM_TIER=low 的低内存路径验收）
            UIManager:scheduleIn(3, function()
                local Memory = require("xread.uikit.memory")
                Memory.reset()
                mark("flow=memory_info " .. Memory.describe())
            end)
        elseif flow == "context_ui_unit" then
            -- 0.6.198（A2）：会话上下文写入/清空的语义单测（25_context_ui_unit）。
            -- 关键不变量：clear_ui 传错对象必须不能清掉当前登记的 ui
            -- （FileManager 实例晚一步的 cleanup 正是这么误清 ReaderUI 的）。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local Context = require("xread.core.context")
                    local saved_ui = SHARED.runtime:get("ui")
                    local A = { document = { file = "/tmp/xr_unit_a.html" } }
                    local B = { document = { file = "/tmp/xr_unit_b.html" } }
                    Context.set_ui(A, "unit_a")
                    local reg = (Context.ui() == A)
                    local wrong = Context.clear_ui(B)   -- 传错 → false 且不清
                    local keep = (Context.ui() == A)
                    local right = Context.clear_ui(A)   -- 传对 → true 且清
                    local cleared = (Context.ui() == nil)
                    -- reader() 绝不能把「没有 document 或不在窗口栈」的实例当成可复用阅读器
                    local reader_ok = (Context.reader() ~= A) and (Context.reader() ~= B)
                    Context.set_ui(saved_ui, "restore")
                    local ok = reg and (wrong == false) and keep and (right == true)
                        and cleared and reader_ok
                    mark(string.format(
                        "context_ui_unit reg=%s wrong=%s keep=%s right=%s cleared=%s reader_ok=%s verdict=%s",
                        tostring(reg), tostring(wrong), tostring(keep), tostring(right),
                        tostring(cleared), tostring(reader_ok), ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "mem_guard_unit" then
            -- 0.6.198：内存水位线的触发与不触发两条路径（26_mem_guard_unit）。
            -- 先停 GC 造一批不受引用的垃圾，堆必然高过临时阈值；
            -- memGuard 里那次 collect 之后必须明显回落，且 acted=true。
            -- 再传一个极高阈值，必须原样返回、不动作。
            UIManager:scheduleIn(3, function()
                local fields = { acted_low = "?", quiet_high = "?", drop_mb = "0", verdict = "FAIL" }
                pcall(function()
                    collectgarbage("collect")
                    local mb0 = collectgarbage("count") / 1024
                    local mb1, mb2, acted_low, quiet_high
                    collectgarbage("stop")
                    local inner_ok = pcall(function()
                        -- 每个字符串都必须唯一：LuaJIT 会把内容相同的字符串驻留成同一个对象，
                        -- 40 次 string.rep("x", 1MB) 其实只占 1MB，测不出回收。
                        for _i = 1, 40 do
                            local _s = string.rep("x", 1024 * 1024 - 12) .. tostring(_i)
                        end
                        mb1 = collectgarbage("count") / 1024
                        local _, acted = require("xread.core.shared").services.mem_guard.guard(self, "unit_low", 1, 2)
                        acted_low = acted == true
                        mb2 = collectgarbage("count") / 1024
                        local _, acted_h = require("xread.core.shared").services.mem_guard.guard(self, "unit_high", 100000, 100001)
                        quiet_high = acted_h == false     -- 高阈值必须一点活都不干
                    end)
                    collectgarbage("restart")
                    local drop = (mb1 or 0) - (mb2 or 0)
                    local ok = inner_ok and acted_low and quiet_high
                        and drop >= 10 and (mb2 or 999) < (mb1 or 0)
                    fields = {
                        acted_low = tostring(acted_low),
                        quiet_high = tostring(quiet_high),
                        drop_mb = string.format("%.0f", drop),
                        verdict = ok and "PASS" or "FAIL",
                        heap0 = string.format("%.0f", mb0 or 0),
                        heap1 = string.format("%.0f", mb1 or 0),
                        heap2 = string.format("%.0f", mb2 or 0),
                    }
                end)
                mark(string.format("mem_guard_unit acted_low=%s quiet_high=%s drop_mb=%s heap=%s->%s->%s verdict=%s",
                    fields.acted_low, fields.quiet_high, fields.drop_mb,
                    fields.heap0 or "?", fields.heap1 or "?", fields.heap2 or "?", fields.verdict))
            end)
        elseif flow == "trace_unit" then
            -- 0.6.197/0.6.198：日志 schema 与 trace_id（27_trace_schema）。
            -- 不读文件、直接验 _traceLine 的产出：四个节点的 trace= / op= / book= / chap= 必须齐全，
            -- 同一本书同一章内四个 op 必须共用同一个 trace id，且 id 随 traceStart 递增。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local saved = {
                        trace = Trace.open_trace, t0 = Trace.open_trace_t0,
                        book = Trace.open_trace_book, chap = Trace.open_trace_chap,
                        seq = Trace.trace_seq,
                    }
                    local id1 = require("xread.core.shared").hooks:call("traceStart", { name = "unit_book" }, 7, "unit")
                    local l1 = require("xread.core.plog").traceLine("open.request", "reason=unit")
                    local l2 = require("xread.core.plog").traceLine("open.written", "cost_ms=12")
                    local l3 = require("xread.core.plog").traceLine("open.show", "path=switch reuse=true cost_ms=3")
                    local l4 = require("xread.core.plog").traceLine("sync.submit", "zero=0 via=open")
                    local same = true
                    for _i, l in ipairs({ l1, l2, l3, l4 }) do
                        if not l:find("trace=" .. tostring(id1), 1, true) then same = false end
                    end
                    local schema = (l1:find("op=open.request", 1, true) ~= nil)
                        and (l2:find("op=open.written", 1, true) ~= nil)
                        and (l3:find("op=open.show", 1, true) ~= nil)
                        and (l4:find("op=sync.submit", 1, true) ~= nil)
                        and (l1:find("book=unit_book", 1, true) ~= nil)
                        and (l1:find("chap=7", 1, true) ~= nil)
                    local cost = l2:find("cost_ms=12", 1, true) ~= nil
                        and l3:find("cost_ms=3", 1, true) ~= nil
                    local id2 = require("xread.core.shared").hooks:call("traceStart", { name = "unit_book" }, 8, "unit2")
                    local bumped = (id2 ~= id1)
                    Trace.open_trace, Trace.open_trace_t0 = saved.trace, saved.t0
                    Trace.open_trace_book, Trace.open_trace_chap = saved.book, saved.chap
                    Trace.trace_seq = saved.seq
                    local ok = same and schema and cost and bumped
                    mark(string.format(
                        "trace_unit id1=%s id2=%s same=%s schema=%s cost=%s bumped=%s verdict=%s",
                        tostring(id1), tostring(id2), tostring(same), tostring(schema),
                        tostring(cost), tostring(bumped), ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "updater_guard_unit" then
            -- 0.6.198：升级器的版本裁决与装包防线（29_updater_guard）。
            -- 全部在 /tmp 沙箱里跑（XREAD_UPDATER_ROOT），绝不动真插件目录。
            -- 包由用例脚本用 python3 现场造：旧版本包 / 包名与包内版本不符 / 含 .. 穿越条目。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local Updater = require("xread.menus.updater")
                    local lfs = require("libs/libkoreader-lfs")
                    local root = os.getenv("XREAD_UPDATER_ROOT") or "/tmp/xr_updater_root/"
                    local up = Updater:new{ plugin_root = root }
                    local v1 = Updater.versionNewer("0.6.199", "0.6.198")
                    local v2 = Updater.versionNewer("0.6.198", "0.6.199")
                    local v3 = Updater.versionNewer("0.6.10", "0.6.9")
                    local old_zip = os.getenv("XREAD_UPDATER_OLD")
                    local good_zip = os.getenv("XREAD_UPDATER_GOOD")
                    local trav_zip = os.getenv("XREAD_UPDATER_TRAV")
                    local ok_old, err_old = pcall(function()
                        return up:installArchive(old_zip, "0.0.2")
                    end)
                    local old_rej = (ok_old == false)
                        and tostring(err_old):find("不高于本地", 1, true) ~= nil
                    local ok_name, err_name = pcall(function()
                        return up:installArchive(good_zip, "0.6.100")
                    end)
                    local name_rej = (ok_name == false)
                        and tostring(err_name):find("不符", 1, true) ~= nil
                    local ok_trav = pcall(function()
                        return up:installArchive(trav_zip, "0.6.199")
                    end)
                    local escaped = lfs.attributes("/tmp/xr_updater_evil.lua", "mode") ~= nil
                    local ok = v1 and (not v2) and v3 and old_rej and name_rej
                        and ok_trav and (not escaped)
                    mark(string.format(
                        "updater_guard_unit newer1=%s newer2=%s newer3=%s old_rej=%s name_rej=%s trav_ok=%s escaped=%s verdict=%s",
                        tostring(v1), tostring(v2), tostring(v3), tostring(old_rej),
                        tostring(name_rej), tostring(ok_trav), tostring(escaped),
                        ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "channel_unit" then
            -- 0.6.207：stable / beta 双通道裁决（40_channel_unit）
            local Err = require("xread.core.err")
            UIManager:scheduleIn(3, function()
                Err.safe("misc", "test.channel", nil, function()
                    local Updater = require("xread.menus.updater")
                    local stable_ch = Updater.channelOf("0.6.207")
                    local beta_ch = Updater.channelOf("0.6.207-beta1")
                    local st_rej = not Updater.channelAllows("stable", "0.6.207-beta1")
                    local st_ok = Updater.channelAllows("stable", "0.6.207")
                    local be_ok = Updater.channelAllows("beta", "0.6.207-beta1")
                    local be_stable_ok = Updater.channelAllows("beta", "0.6.207")
                    -- 同版本 beta 优先：beta 通道下 0.6.208-beta 可覆盖 0.6.208
                    local same_beta = Updater.isBetaUpgrade("0.6.208-beta1", "0.6.208")
                    local beta_up = Updater.isUpgrade("beta", "0.6.208-beta1", "0.6.208")
                    local stable_no = not Updater.isUpgrade("stable", "0.6.208-beta1", "0.6.208")
                    -- beta 通道同版本挑包优先 beta
                    local upb = Updater:new{ channel = "beta" }
                    local pick = upb:pickLatest{
                        { version = "0.6.208", name = "stable.zip", lastModified = 9 },
                        { version = "0.6.208-beta1", name = "beta.zip", lastModified = 1 },
                    }
                    -- 正式版启动清理 beta 遗留目录
                    local root = "/tmp/xr_beta_clean/"
                    os.execute("rm -rf " .. root)
                    os.execute("mkdir -p " .. root .. "xread.koplugin_v0.6.208-beta1_20261205-1600")
                    os.execute("mkdir -p " .. root .. "beta")
                    local f = io.open(root .. "stable-note.txt", "w")
                    if f then f:write("x"); f:close() end
                    local removed = Updater:new{ plugin_root = root }:cleanBetaLeftovers()
                    local beta_gone = not lfs.attributes(root .. "beta", "mode")
                        and not lfs.attributes(root .. "xread.koplugin_v0.6.208-beta1_20261205-1600", "mode")
                    local stable_kept = lfs.attributes(root .. "stable-note.txt", "mode") ~= nil
                    -- defaultChannel 要能改变 new{} 的默认
                    Updater.defaultChannel = "beta"
                    local up = Updater:new{}
                    local ch = up.channel
                    Updater.defaultChannel = "stable"
                    local ok = stable_ch == "stable" and beta_ch == "beta"
                        and st_rej and st_ok and be_ok and be_stable_ok and ch == "beta"
                        and same_beta and beta_up and stable_no
                        and pick and pick.version == "0.6.208-beta1"
                        and removed == 2 and beta_gone and stable_kept
                    mark(string.format(
                        "channel_unit stable=%s beta=%s st_rej=%s st_ok=%s be_ok=%s be_stable=%s same_beta=%s beta_up=%s stable_no=%s pick=%s removed=%s beta_gone=%s stable_kept=%s default=%s verdict=%s",
                        tostring(stable_ch), tostring(beta_ch), tostring(st_rej),
                        tostring(st_ok), tostring(be_ok), tostring(be_stable_ok),
                        tostring(same_beta), tostring(beta_up), tostring(stable_no),
                        tostring(pick and pick.version), tostring(removed),
                        tostring(beta_gone), tostring(stable_kept),
                        tostring(ch), ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "comic_layout_unit" then
            -- 0.6.198：漫画包的「页码 ↔ 第几话」映射（30_comic_open）。
            -- 用用例脚本现场造的 6 页 CBZ（第1话3页 / 第2话2页 / 第3话1页），
            -- 不依赖后端的漫画书源（妖神记 的目录接口目前返回空，live 路径不可用）。
            UIManager:scheduleIn(3, function()
                pcall(function()
                    local CL = require("xread.reader.comic_layout")
                    local path = os.getenv("XREAD_COMIC_CBZ") or "/tmp/xr_comic_unit.cbz"
                    local layout = CL.build(path)
                    local n = layout and #layout or 0
                    local c1 = layout and layout[1]
                    local c2 = layout and layout[2]
                    local c3 = layout and layout[3]
                    local shape = (n == 3) and c1 and c2 and c3
                        and (c1.chapter == 1) and (c1.pages == 3)
                        and (c1.start_page == 1) and (c1.end_page == 3)
                        and (c2.chapter == 2) and (c2.pages == 2) and (c2.start_page == 4)
                        and (c3.chapter == 3) and (c3.pages == 1) and (c3.start_page == 6)
                    local a4 = CL.at(layout, 4)
                    local a6 = CL.at(layout, 6)
                    local atok = a4 and (a4.chapter == 2) and (a4.in_page == 1) and (a4.in_pages == 2)
                        and a6 and (a6.chapter == 3) and (a6.in_page == 1) and (a6.in_pages == 1)
                    local s2, e2 = CL.rangeOf(layout, 2)
                    local range_ok = (s2 == 4) and (e2 == 5)
                    local r1, r2 = CL.chapterRange(layout)
                    local crange_ok = (r1 == 1) and (r2 == 3)
                    local desc = CL.describe(layout)
                    local desc_ok = (desc == "1(3p),2(2p),3(1p)")
                    local ok = shape and atok and range_ok and crange_ok and desc_ok
                    mark(string.format(
                        "comic_layout_unit n=%s ch1=%s/%s ch2=%s/%s at4=%s/%s at6=%s/%s range=%s-%s desc=%s verdict=%s",
                        tostring(n), tostring(c1 and c1.chapter), tostring(c1 and c1.pages),
                        tostring(c2 and c2.chapter), tostring(c2 and c2.pages),
                        tostring(a4 and a4.chapter), tostring(a4 and a4.in_page),
                        tostring(a6 and a6.chapter), tostring(a6 and a6.in_page),
                        tostring(s2), tostring(e2), tostring(desc),
                        ok and "PASS" or "FAIL"))
                end)
            end)
        elseif flow == "design_tokens_unit" then
            -- 0.6.200：设计 token / 断点 / 交互态 / 空态 / 图标两档（31_design_tokens）。
            UIManager:scheduleIn(3, function()
                local function on_err(err)
                    mark("design_tokens_unit error=" .. tostring(err)
                        .. " | " .. tostring(debug.traceback("", 2)):gsub("\n", " "))
                    return err
                end
                xpcall(function()
                    local Tokens = require("xread.uikit.tokens")
                    local States = require("xread.uikit.states")
                    local Empty = require("xread.uikit.empty_state")
                    local Icons = require("xread.uikit.icon_registry")

                    local f_ok = Tokens.font.caption < Tokens.font.label
                        and Tokens.font.label < Tokens.font.body
                        and Tokens.font.body < Tokens.font.subtitle
                        and Tokens.font.subtitle < Tokens.font.title
                        and Tokens.font.title < Tokens.font.hero
                    local s_ok = Tokens.space.xs < Tokens.space.sm and Tokens.space.sm < Tokens.space.md
                        and Tokens.space.md < Tokens.space.lg and Tokens.space.lg < Tokens.space.xl
                    local r_ok = Tokens.radius.chip < Tokens.radius.sm and Tokens.radius.sm < Tokens.radius.md
                        and Tokens.radius.md < Tokens.radius.lg and Tokens.radius.lg < Tokens.radius.xl
                    local m_ok = Tokens.motion.instant < Tokens.motion.fast
                        and Tokens.motion.fast < Tokens.motion.base
                        and Tokens.motion.base < Tokens.motion.slow

                    local n_name, n_bp = Tokens.breakpoint(600, 800)
                    local w_name, w_bp = Tokens.breakpoint(1072, 1448)
                    local bp_ok = (n_name == "narrow") and (n_bp.cols == 3)
                        and (w_name == "wide") and (w_bp.cols == 4)
                    -- 当前屏幕上实际拿到的列数必须与断点一致
                    local real = Tokens.grid()
                    local grid_ok = (real.cols == 4) and (real.name == "wide")

                    local function lum(hex)
                        local r = math.floor(hex / 0x10000) % 0x100
                        local g = math.floor(hex / 0x100) % 0x100
                        local b = hex % 0x100
                        return (r * 299 + g * 587 + b * 114) / 1000
                    end
                    local eink = Tokens.palette("eink")
                    local contrast_ok = math.abs(lum(eink.text) - lum(eink.bg)) >= 200
                        and (eink.line == eink.text)
                        and (Tokens.palette("dark").text ~= Tokens.palette("light").text)

                    local pressed = States.style("primary", "pressed")
                    local normal = States.style("primary", "normal")
                    local disabled = States.style("secondary", "disabled")
                    local selected = States.style("row", "selected")
                    local states_ok = (pressed.state == "pressed") and (normal.state == "normal")
                        and (disabled.dim == true) and (disabled.interactive == false)
                        and (selected.state == "selected")
                        and (States.spinner(0) ~= States.spinner(3))
                        and (States.row_state({ selected = true, pressed = true }) == "selected")
                        and (States.row_state({ disabled = true, selected = true }) == "disabled")

                    local shelf_spec = Empty.spec("shelf")
                    local search_spec = Empty.spec("search")
                    local empty_ok = (shelf_spec.title ~= search_spec.title)
                        and (shelf_spec.icon == "library") and (search_spec.icon == "search")
                        and (shelf_spec.hint ~= "")

                    local sel_fg = Icons.state_fg("selected", "eink")
                    local icon_ok = (Icons.SIZES.sm == 24) and (Icons.SIZES.md == 32)
                        and (Icons.snap(20) == 24) and (Icons.snap(30) == 32)
                        and (sel_fg and true or false)

                    local ok = f_ok and s_ok and r_ok and m_ok and bp_ok and grid_ok
                        and contrast_ok and states_ok and empty_ok and icon_ok
                    mark(string.format(
                        "design_tokens_unit fonts=%s space=%s radius=%s motion=%s bp=%s grid=%s contrast=%s states=%s empty=%s icons=%s verdict=%s",
                        tostring(f_ok), tostring(s_ok), tostring(r_ok), tostring(m_ok),
                        tostring(bp_ok), tostring(grid_ok), tostring(contrast_ok),
                        tostring(states_ok), tostring(empty_ok), tostring(icon_ok),
                        ok and "PASS" or "FAIL"))
                end, on_err)
            end)
        elseif flow == "empty_state_search" then
            -- 0.6.201：搜索空态页 + 按钮三态（33_empty_state）。
            UIManager:scheduleIn(4, function()
                local function on_err(err)
                    mark("empty_state error=" .. tostring(err))
                    return err
                end
                xpcall(function()
                    local Empty = require("xread.uikit.empty_state")
                    local Prims = require("xread.uikit.ui_primitives")
                    local disabled = Prims.button("›", UiScale.dp(40, 32, 52), UiScale.dp(40, 32, 52), nil, {})
                    local normal = Prims.button("›", UiScale.dp(40, 32, 52), UiScale.dp(40, 32, 52), function() end, {})
                    local loading = Prims.button("›", UiScale.dp(40, 32, 52), UiScale.dp(40, 32, 52), function() end, { state = "loading" })
                    local ok_btn = disabled.state == "disabled" and normal.state == "normal"
                        and loading.state == "loading"
                    local dialog
                    dialog = Empty.dialog("search", {
                        title = _("没有找到「测试关键词」"),
                        hint = _("换个关键词，或检查书源是否可用"),
                        on_close = function() UIManager:close(dialog) end,
                    })
                    UIManager:show(dialog)
                    local bs = dialog.body:getSize()
                    mark(string.format("empty_state kind=search buttons=%s body=%dx%d n=%d",
                        tostring(ok_btn), tostring(bs.w), tostring(bs.h), #dialog.body))
                    UIManager:scheduleIn(7, function()
                        pcall(function() UIManager:close(dialog) end)
                    end)
                end, on_err)
            end)
        elseif flow == "search_panel" then
            -- 搜索加书入口：只验 UI（输入框 + 取消/搜索按钮），不发请求。
            UIManager:scheduleIn(5, function()
                local ok = pcall(function() SHARED.services.home.searchAndAddBook(self) end)
                mark("flow=search_panel done ok=" .. tostring(ok))
                -- 留足时间让测试先截图再关闭（之前 3s 关掉，截图只剩首页）
                UIManager:scheduleIn(14, function()
                    local top = UIManager:getTopmostVisibleWidget()
                    mark("flow=search_panel top=" .. tostring(top and (top.name or top.id or "widget") or "nil")
                        .. " shown=" .. tostring(top ~= nil))
                    pcall(function() if top then UIManager:close(top) end end)
                end)
            end)
        elseif flow == "test_conn" then
            -- 验收：首页顶部「已断开」时点「测试连接」，成功后顶部应立即变「已连接」，
            -- 而不是等下一轮 60s 心跳或手动刷新（见 testConnection 成功分支的 header 回写）。
            UIManager:scheduleIn(5, function()
                self._health_ok = false
                pcall(function()
                    if self._home_view then self._home_view:updateHeader{ sync_text = _("已断开") } end
                end)
                mark("flow=test_conn disconnected")
                UIManager:scheduleIn(2, function()
                    SHARED.services.backend.testConnection(self)
                    UIManager:scheduleIn(6, function()
                        mark("flow=test_conn health_ok=" .. tostring(self._health_ok))
                        mark("flow=test_conn done")
                    end)
                end)
            end)
        elseif flow == "menu_watch_unit" then
            -- 0.6.191 验收：从「更多」路径打开 KOReader 菜单后，菜单关闭要补一次整屏 full。
            -- 这里不点屏幕，用 openReaderMenuFromHome() 开菜单，4s 后调菜单自己的
            -- onCloseFileManagerMenu() 关闭，断言随后出现 menu_close_repaint 标记。
            UIManager:scheduleIn(6, function()
                SHARED.services.home.openReaderMenuFromHome(self)
                mark("flow=menu_watch_unit opened")
                UIManager:scheduleIn(4, function()
                    local ui = (SHARED.runtime:get("fm") and SHARED.runtime:get("fm").ui) or self.ui
                    local menu = ui and ui.menu
                    local ok = pcall(function() menu:onCloseFileManagerMenu() end)
                    mark("flow=menu_watch_unit closed=" .. tostring(ok))
                end)
            end)
        elseif flow == "home_sync" then
            -- 验收（v0.6.72）：首页「同步」跑完必须有可见结果。
            -- 旧实现成功时只写日志，用户点了屏幕毫无变化 = 「按钮没作用」。
            -- no_push=true：走完「探活 → 登录 → 拉远端 → 逐本比较」全链路，
            -- 但不写服务器进度（自动用例不能改用户真实数据）。
            UIManager:scheduleIn(4, function()
                SHARED.services.home.syncProgressFromHome(self, { no_push = true })
                -- 同步在协程里跑网络，给足时间再打完成标记
                UIManager:scheduleIn(14, function()
                    mark("flow=home_sync done")
                end)
                if os.getenv("XREAD_SHOT") == "1" then
                    local base = os.getenv("XREAD_SHOT_PATH") or "/tmp/xr_sync.png"
                    for _i, delay in ipairs({ 5, 7, 9 }) do
                        UIManager:scheduleIn(delay, function()
                            local f = base:gsub("%.png$", "")
                                .. "_" .. tostring(delay) .. ".png"
                            require("device").screen.bb:writePNG(f)
                            mark("sync_shot=" .. f)
                        end)
                    end
                end
            end)
        elseif flow == "more_double" then
            -- 回归：卡顿（事件排队）时「更多」面板可能被连开两次，两层完全重叠，
            -- 点哪一行都只是关掉上面那层、露出下面一模一样的一层 —— 用户看到的就是
            -- 「点系统管理完全没反应」。同一 tick 里连调两次，断言第二次走了复用。
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showMorePanel(self)
                SHARED.services.menu_entries.showMorePanel(self)
                mark("flow=more_double done")
            end)
        elseif flow == "account_panel" then
            -- 0.6.230：账号表单改成共享 FormPanel 骨架后，必须真的建出 3 行字段。
            UIManager:scheduleIn(6, function()
                SHARED.services.menu_entries.showAccountManage(self)
                UIManager:scheduleIn(2, function()
                    local d = self._form_panel_dialog
                    mark("account_panel dialog=" .. tostring(d ~= nil)
                        .. " rows=" .. tostring(d and d.field_count or -1)
                        .. " title=" .. tostring(d and d.panel_title or "?"))
                    mark("flow=account_panel done")
                end)
            end)
        elseif flow == "server_panel" then
            -- 0.6.230：地址管理面板（字段行 + 分段按钮 + 列表）同样走共享骨架。
            UIManager:scheduleIn(6, function()
                SHARED.services.server.showServerManage(self)
                UIManager:scheduleIn(2, function()
                    local d = self._form_panel_dialog
                    mark("server_panel dialog=" .. tostring(d ~= nil)
                        .. " rows=" .. tostring(d and d.field_count or -1))
                    mark("flow=server_panel done")
                end)
            end)
        elseif flow == "test_manage_panel" then
            -- 0.6.226 验收：只打开测试管理面板，不自动关闭，供用例截图量底部留白。
            UIManager:scheduleIn(6, function()
                SHARED.services.menu_entries.showTestManage(self)
                mark("flow=test_manage_panel done")
            end)
        elseif flow == "test_manage_power" then
            -- 验收：测试管理「系统设备管理」行的休眠/重启/退出按钮回调
            UIManager:scheduleIn(6, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1, function()
                    local ui = self._test_manage_ui
                    local n_s, n_r, n_e, n_q = 0, 0, 0, 0
                    local orig_s, orig_r, orig_b, orig_q = UIManager.suspend, UIManager.restartKOReader, UIManager.broadcastEvent, UIManager.quit
                    UIManager.suspend = function() n_s = n_s + 1 end
                    UIManager.restartKOReader = function() n_r = n_r + 1 end
                    UIManager.broadcastEvent = function(_, ev)
                        if ev and ev.handler == "onExit" then n_e = n_e + 1 end
                    end
                    UIManager.quit = function() n_q = n_q + 1 end
                    if ui and ui.sleep_btn and ui.restart_btn and ui.exit_btn then
                        ui.sleep_btn.callback()
                        ui.restart_btn.callback()
                        ui.exit_btn.callback()
                    end
                    UIManager.suspend, UIManager.restartKOReader, UIManager.broadcastEvent, UIManager.quit = orig_s, orig_r, orig_b, orig_q
                    mark(string.format("tm_power has_ui=%s s=%d r=%d e=%d q=%d",
                        tostring(ui ~= nil and ui.sleep_btn ~= nil and ui.restart_btn ~= nil and ui.exit_btn ~= nil), n_s, n_r, n_e, n_q))
                    mark("flow=test_manage_power done")
                    UIManager:quit()
                end)
            end)
        elseif flow == "update_tap" then
            -- 回归（v0.6.44）：首页「更新」走网络守卫，但**不该**再弹「正在连接…」
            -- 过程卡（用户要求这个过程提示只在「测试连接」里出现）。
            -- 用例断言：出现 refresh_tap（按钮真的被按下）+ update_tap done，
            -- 且全程没有 connecting_toast。
            UIManager:scheduleIn(4, function()
                local actions = SHARED.services.home.buildHomeActions(self)
                local cb = actions and actions[1] and actions[1].callback
                if not cb then
                    mark("flow=update_tap no_action")
                    return
                end
                mark("flow=update_tap invoked")
                pcall(cb)
                UIManager:scheduleIn(8, function()
                    mark("flow=update_tap done")
                end)
            end)
        elseif flow == "remove_refresh" then
            -- 回归（v0.6.44）：删除书籍后首页/书架必须立刻少一本。
            -- 旧实现只更新了 shelf.json，屏幕上的图层还是旧的，用户看到「删了书还在」。
            -- 这里把后端删除/书架读接口换成内存桩（不动真实书架），
            -- 只验证「删完之后本地缓存 + 界面」这条链路。
            UIManager:scheduleIn(3, function()
                local shelf = self._shelf_books or {}
                local victim = shelf[1]
                if not victim then
                    mark("flow=remove_refresh no_books")
                    return
                end
                local orig_shelf = self.client.getBookshelf
                -- 注意：桩**必须一直留着到会话结束**。_doRemoveBook 走 Trapper 协程，
                -- 可能几秒后才真正执行 deleteBook；中途还原就等于对真实书架执行删除
                -- （2026-11-28 踩过：把用户的「姻缘宝典」真删了）。
                self.client.deleteBook = function() return true end
                self.client.getBookshelf = function()
                    local out = {}
                    for _i, b in ipairs(shelf) do
                        if tostring(b.bookUrl or "") ~= tostring(victim.bookUrl or "") then
                            out[#out + 1] = b
                        end
                    end
                    return out
                end
                mark("flow=remove_refresh invoked name=" .. tostring(victim.name)
                    .. " total=" .. tostring(#shelf))
                self:_doRemoveBook(victim)
                UIManager:scheduleIn(6, function()
                    -- 只还原本地书架缓存（数据层面），网络桩保持到进程退出，
                    -- 防止协程晚到一步又把真书删掉。
                    pcall(function() self.meta_cache:putShelf(shelf) end)
                    mark("flow=remove_refresh done stash=" .. tostring(orig_shelf ~= nil))
                end)
            end)
        elseif flow == "updater_ensure_dir" then
            -- 回归（v0.6.32）：更新器建目录必须同时支持相对/绝对路径。
            -- 旧实现按绝对路径处理，plugin_root 是相对路径时会去 mkdir "/plugins/..."，
            -- 父目录不存在 → 建目录失败，表现就是「新增子目录里的文件全部『无法写入』」。
            UIManager:scheduleIn(2, function()
                local Updater = require("xread.menus.updater")
                local lfs = require("libs/libkoreader-lfs")
                local function check(tag, path)
                    local ok = false
                    if Updater.ensureDirForTest then ok = Updater.ensureDirForTest(path) end
                    Autotest.logf("ensure_dir %s ok=%s mode=%s path=%s",
                        tag, tostring(ok), tostring(lfs.attributes(path, "mode")), path)
                end
                check("relative", "xread_reltest/a/b")
                check("absolute", "/tmp/xread_abstest/a/b")
                mark("flow=updater_ensure_dir done")
            end)
        elseif flow == "hero_title" then
            -- 回归（v0.6.34）：英雄卡书名要让开右上角刷新图标（整体下移一行），
            -- 并且能用满 text_w —— 原来书名宽度被图标扣掉，8 字书名会折成
            -- 「三国之蜀汉我做」+「主」，第二行只剩一个字。
            UIManager:scheduleIn(6, function()
                local hero = self._hero_ref
                if not hero then
                    mark("flow=hero_title no_hero")
                    return
                end
                hero.title = "三国之蜀汉我做主"
                local ok = pcall(function() MiuiHome.update_hero(hero) end)
                mark("flow=hero_title done ok=" .. tostring(ok)
                    .. " len=" .. tostring(#hero.title))
            end)
        elseif flow == "local_shelf" then
            -- 回归（v0.6.37）：本地书架入口 + 复用「我的书架」的封面。
            -- 造一本和书架第一本**同名**的假 EPUB（故意不带 .cover.png），
            -- 打开本地书架时应显示同一张封面，而不是灰底占位块。
            UIManager:scheduleIn(4, function()
                local BookExport = require("xread.book.book_export")
                local books = self.meta_cache:getShelf() or {}
                -- 优先挑一本已经有缓存封面的：别的用例可能移除/重排过书架，
                -- 写死 books[1] 会挑到占位封面的书，让本用例假失败。
                local first
                for _, b in ipairs(books) do
                    local p
                    if self.cover_cache then
                        pcall(function() p = self.cover_cache:anyPathFor(b) end)
                    end
                    if p then first = b break end
                end
                first = first or books[1]
                if not first then
                    mark("flow=local_shelf no_shelf")
                    return
                end
                local dir = BookExport:exportDir()
                pcall(function() require("util").makePath(dir) end)
                local stem = BookExport:baseName(first)
                local path = dir .. "/" .. stem .. ".epub"
                local f = io.open(path, "wb")
                if f then f:write("dummy epub for local shelf test\n") f:close() end
                local shelf_book = SHARED.services.local_books.localShelfBook(self, stem)
                local cover = false
                if shelf_book and self.cover_cache then
                    local ok_c, p = pcall(function() return self.cover_cache:anyPathFor(shelf_book) end)
                    cover = (ok_c and p) and true or false
                end
                SHARED.services.local_books.showLocalBooks(self)
                local view_books = self._local_view and self._local_view.opts
                    and self._local_view.opts.books or {}
                local shown_cover = (view_books[1] and view_books[1].cover_path) and true or false
                mark("flow=local_shelf done stem=" .. tostring(stem)
                    .. " cache=" .. tostring(cover) .. " shown=" .. tostring(shown_cover))
            end)
        elseif flow == "local_open" then
            -- 回归（v0.6.41）：点本地书架里的书，不能在 reader 打开前露出首页。
            -- 直接触发 on_select 回调，避免依赖点击坐标/假 EPUB 能否被 KOReader 打开。
            UIManager:scheduleIn(4, function()
                local BookExport = require("xread.book.book_export")
                local books = self.meta_cache:getShelf() or {}
                local first = books[1]
                if not first then mark("flow=local_open no_shelf") return end
                local dir = BookExport:exportDir()
                pcall(function() require("util").makePath(dir) end)
                local path = dir .. "/" .. BookExport:baseName(first) .. ".epub"
                local f = io.open(path, "wb")
                if f then f:write("dummy epub for local open test\n") f:close() end
                SHARED.services.local_books.showLocalBooks(self)
                local opts = self._local_view and self._local_view.opts
                if not opts or not opts.on_select then
                    mark("flow=local_open no_view")
                    return
                end
                opts.on_select({ _xread_local = path })
                mark("flow=local_open invoked")
            end)
        elseif flow == "update_install_async" then
            -- 0.7.19：更新安装改子进程；主线程只轮询进度/结果，失败原因是原文不是 E 号。
            local orig_updater = package.loaded["xread.menus.updater"]
            local orig_restart = UIManager.restartKOReader
            local socket = require("socket")
            local child_marker = "/tmp/xr_update_async_child"
            os.remove(child_marker)
            local function install_fake(apply_fn)
                package.loaded["xread.menus.updater"] = {
                    new = function()
                        return { apply = apply_fn, applyLocalPackage = apply_fn }
                    end,
                }
            end
            UIManager.restartKOReader = function() end
            UIManager:scheduleIn(3, function()
                -- ① 失败路径：子进程抛错，卡上必须是原文（不含 E 号）
                install_fake(function()
                    error("模拟写入失败：磁盘已满", 0)
                end)
                local t0 = socket.gettime()
                SHARED.services.update.applyUpdateFlow(self, { package = "fake.zip", version = "9.9.9" })
                local call_dt = socket.gettime() - t0
                package.loaded["xread.menus.updater"] = orig_updater
                local tries = 0
                local function wait_fail()
                    tries = tries + 1
                    local txt = tostring(self._last_notice_text or "")
                    if not self._update_installing and txt:find("模拟写入失败", 1, true) then
                        local has_e = txt:match("E[A-Z]%d%d%d%d") ~= nil
                        mark(string.format("update_install_fail call_dt=%.3f ok=true has_e=%s",
                            call_dt, tostring(has_e)))
                        -- ② 成功路径：子进程跑进度（模拟 4 步）+ 结果回主线程
                        install_fake(function(_, manifest, on_progress)
                            for i = 1, 4 do
                                if on_progress then on_progress(i, 4, "xread/f" .. i .. ".lua") end
                                socket.sleep(0.1)
                            end
                            local f = io.open(child_marker, "w")
                            if f then f:write("child\n") f:close() end
                            return 3, 1
                        end)
                        local t1 = socket.gettime()
                        SHARED.services.update.applyUpdateFlow(self, { package = "fake.zip", version = "9.9.9" })
                        local call_dt2 = socket.gettime() - t1
                        package.loaded["xread.menus.updater"] = orig_updater
                        local running = self._update_installing == true
                        local tries2 = 0
                        local function wait_ok()
                            tries2 = tries2 + 1
                            local t2 = tostring(self._last_notice_text or "")
                            if t2:find("更新完成", 1, true) then
                                local mk = io.open(child_marker, "r")
                                local child_ran = mk ~= nil
                                if mk then mk:close() end
                                UIManager.restartKOReader = orig_restart
                                mark(string.format(
                                    "flow=update_install_async call_dt2=%.3f running=%s child=%s changed=%s done=true",
                                    call_dt2, tostring(running), tostring(child_ran),
                                    tostring(t2:find("变更3个", 1, true) ~= nil)))
                            elseif tries2 < 80 then
                                UIManager:scheduleIn(0.15, wait_ok)
                            else
                                mark("flow=update_install_async done=false reason=timeout")
                            end
                        end
                        UIManager:scheduleIn(0.15, wait_ok)
                    elseif tries < 80 then
                        UIManager:scheduleIn(0.15, wait_fail)
                    else
                        mark("flow=update_install_async done=false reason=fail_timeout")
                    end
                end
                UIManager:scheduleIn(0.15, wait_fail)
            end)
        elseif flow == "cloud_progress_async" then
            -- 0.7.19：开书云同步改子进程异步；0.7.24 P0-b 路线乙：缓存命中先开本地章
            -- （首调 start=1），云端更靠后由首帧前闸门接管到云端章（再调 start=2），
            -- 不再把 1.5s 云端等待排在开书前面。
            UIManager:scheduleIn(3, function()
                local socket = require("socket")
                local book = {
                    name = "异步云同步测试书",
                    bookUrl = "http://mock.local/book/cloud_async",
                    durChapterIndex = 0,
                }
                local chs = {
                    { title = "第1章", url = "http://mock.local/book/cloud_async/1" },
                    { title = "第2章", url = "http://mock.local/book/cloud_async/2" },
                    { title = "第3章", url = "http://mock.local/book/cloud_async/3" },
                }
                self.meta_cache:putChapters(book, chs)
                self.chapter_cache:put(book, 1, string.rep("云同步异步测试正文。", 12), chs[1].url)
                local PrefetchSvc = SHARED.services.prefetch
                local BackendSvc = SHARED.services.backend
                local orig_ensure, orig_open = BackendSvc.ensureLogin, PrefetchSvc._openChapterPrefetched
                local orig_sync = self.syncOnOpenEnabled
                local orig_gs = self.client.getBookshelf
                local orig_token = self.client.accessToken
                local orig_prefetch = PrefetchSvc._prefetchCurrentContent
                local timer_ticked, t0 = false, socket.gettime()
                local calls, restored = {}, false
                local function restore_186()
                    if restored then return end
                    restored = true
                    BackendSvc.ensureLogin = orig_ensure
                    PrefetchSvc._openChapterPrefetched = orig_open
                    self.syncOnOpenEnabled = orig_sync
                    self.client.getBookshelf = orig_gs
                    self.client.accessToken = orig_token
                    PrefetchSvc._prefetchCurrentContent = orig_prefetch
                end
                BackendSvc.ensureLogin = function() return true end
                self.syncOnOpenEnabled = function() return true end
                PrefetchSvc._prefetchCurrentContent = function() return nil end
                PrefetchSvc._openChapterPrefetched = function(plugin, b, c, st)
                    local idx = tonumber(st) or -1
                    calls[#calls + 1] = idx
                    if idx == 2 then
                        plugin._opening_book = false
                        mark(string.format(
                            "flow=cloud_progress_async start=%d dur=%s ticked=%s dt=%.2f first=%d done=true",
                            idx, tostring(b and b.durChapterIndex),
                            tostring(timer_ticked), socket.gettime() - t0,
                            calls[1] or -1))
                        restore_186()
                    end
                end
                self.client.accessToken = "mock-token"
                self.client.getBookshelf = function()
                    socket.sleep(0.45)
                    return { { bookUrl = book.bookUrl, durChapterIndex = 1 } }
                end
                UIManager:scheduleIn(0.15, function() timer_ticked = true end)
                SHARED.services.open_book.openBook(self, book)
                mark(string.format("cloud_progress_async call_dt=%.3f", socket.gettime() - t0))
                UIManager:scheduleIn(3.0, function()
                    if not restored then
                        mark(string.format(
                            "flow=cloud_progress_async start=%d dur=%s ticked=%s dt=%.2f done=false reason=no_takeover",
                            calls[#calls] or -1, tostring(book.durChapterIndex),
                            tostring(timer_ticked), socket.gettime() - t0))
                        restore_186()
                    end
                end)
            end)
        elseif flow == "offline_catalog" then
            -- 0.7.19：离线（地址 127.0.0.1:9）点目录有缓存的书，应打开与阅读器内
            -- 呼出一致的目录页（左下「返回」），点返回回书架，而不是弹「服务异常」。
            UIManager:scheduleIn(4, function()
                local isComic = require("xread.core.local_util").isComic
                local books = self.meta_cache:getShelf(nil) or {}
                local pick, pick_i, n = nil, 0, 0
                for _, b in ipairs(books) do
                    local chs = self.meta_cache:getChapters(b)
                    if chs and #chs > 0 and not isComic(b) then
                        -- 找一个「目录有、正文没缓存」的章：点书才会走联网探活 → 离线兜底。
                        -- 首章已缓存的书直接秒开正文，不会进目录页。
                        for i = 1, #chs do
                            local ch = chs[i]
                            if not self.chapter_cache:get(b, i, ch and ch.url) then
                                pick, pick_i, n = b, i, #chs
                                break
                            end
                        end
                    end
                    if pick then break end
                end
                if not pick then mark("flow=offline_catalog verdict=FAIL reason=no_cached_book") return end
                SHARED.services.open_book.openBook(self, pick, { index = pick_i })
                UIManager:scheduleIn(5, function()
                    local v = self._catalog_view
                    local ok = v and not v._miu_closed
                    mark(string.format("flow=offline_catalog view=%s back=%s chapters=%d",
                        tostring(ok and true or false), tostring(v and v.back_label), n))
                    if ok and v.on_back then
                        v.on_back()
                        UIManager:scheduleIn(1.5, function()
                            local back_ok = self._catalog_view == nil and self._home_view ~= nil
                            mark(string.format("flow=offline_catalog done shelf_back=%s", tostring(back_ok)))
                        end)
                    else
                        mark("flow=offline_catalog done shelf_back=false")
                    end
                end)
            end)
        elseif flow == "prev_chapter_autoload" then
            -- 0.7.19 融合方案补齐：小说与漫画一样，开书无条件预取「在读章的上一章」，
            -- 已缓存才跳过。夹具刻意让 _uiHasOverlay() 恒为真（阅读器里本来就是），
            -- 旧 _scheduleNetJob 会每 1.5s 让路到 60s 上限，这里 10s 内不落盘即判 FAIL。
            UIManager:scheduleIn(3, function()
                local socket = require("socket")
                local book = {
                    name = "上一章自动加载测试书",
                    bookUrl = "http://mock.local/book/prev_autoload",
                    durChapterIndex = 1,
                }
                local chs = {
                    { title = "第1章 上一章", url = "http://mock.local/book/prev_autoload/1" },
                    { title = "第2章 在读", url = "http://mock.local/book/prev_autoload/2" },
                    { title = "第3章 下一章", url = "http://mock.local/book/prev_autoload/3" },
                }
                self.meta_cache:putChapters(book, chs)
                -- 夹具可重跑：上一章必须从「未缓存」开始，否则只会命中已缓存分支
                os.remove(self.chapter_cache:pathFor(book, 1))
                self.chapter_cache:put(book, 2, string.rep("在读章正文。", 30), chs[2].url)
SHARED.session:set("book", book); SHARED.session:set("chapters", chs); SHARED.session:set("index", 2)
                local orig_overlay, orig_raw = SHARED.services.feedback.uiHasOverlay, self.client.getBookContentRaw
                SHARED.services.feedback.uiHasOverlay = function() return true end
                self.client.getBookContentRaw = function()
                    return "<html><body>" .. string.rep("上一章自动加载正文。", 30) .. "</body></html>"
                end
                local t0 = socket.gettime()
                local L = require("xread.core.lifecycle")
                local book_scope = L.current("book") or L.acquire("book", "autotest_prev")
                local chapter_scope = L.open("chapter", "chapter", book_scope)
                SHARED.services.prefetch._precachePrevChapter(self, book, chs, 2)
                local tries = 0
                local function restore()
                    SHARED.services.feedback.uiHasOverlay, self.client.getBookContentRaw = orig_overlay, orig_raw
                    L.close(chapter_scope)
                end
                local function check()
                    tries = tries + 1
                    local ok, has = pcall(function() return self.chapter_cache:has(book, 1, chs[1].url) end)
                    if ok and has then
                        -- 已缓存后再触发一次：应直接跳过，不再入队
                        SHARED.services.prefetch._precachePrevChapter(self, book, chs, 2)
                        UIManager:scheduleIn(0.6, function()
                            restore()
                            mark(string.format(
                                "flow=prev_chapter_autoload cached=true dt=%.2f tries=%d done=true",
                                socket.gettime() - t0, tries))
                        end)
                        return
                    end
                    if tries >= 20 then
                        restore()
                        mark(string.format(
                            "flow=prev_chapter_autoload cached=false dt=%.2f tries=%d done=true",
                            socket.gettime() - t0, tries))
                        return
                    end
                    UIManager:scheduleIn(0.3, check)
                end
                UIManager:scheduleIn(0.3, check)
            end)
        elseif flow == "notice_demo" then
            -- 回归（v0.6.33）：结果类提示不再自动消失。
            -- 用例流程：等 notice_shown → 静置 12s（断言没有同 id 的 notice_closed）
            -- → 按 box_geom 点「知道了」→ 断言同一 id 的 notice_closed 出现。
            UIManager:scheduleIn(6, function()
                -- 首页可能先弹了「后端连不上」的 sticky 卡，会挡住这条提示，先清场
                pcall(function() require("xread.panels.message_box").close() end)
                SHARED.services.feedback.showInfo(self, _("提示框回归：这条提示不会自动消失，请点「知道了」关闭。"))
                mark("flow=notice_demo shown")
            end)
        elseif flow == "modal_darken_unit" then
            -- 0.6.203 回归：模态浮层的半透明遮罩必须「重画即幂等」。
            -- 用户现象（截图 1）：测试管理里连点「测试」，背景一层层压黑。
            -- 量法：取弹窗左上方纯遮罩区（60,70)-(300,190) 的平均字节亮度，
            --       每点一次量一次 —— 遮罩叠遮罩时亮度会一路掉，幂等时应基本不动。
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                local function backdropLum()
                    local ok, res = pcall(function()
                        local Screen = require("device").screen
                        local bb = Screen.bb
                        local w = tonumber(bb.w)
                        local stride = tonumber(bb.stride)
                        if not (w and stride and bb.data) then return -1 end
                        local ffi = require("ffi")
                        local p = ffi.cast("const uint8_t*", bb.data)
                        local bpp_i = math.floor(stride / w)
                        if bpp_i < 1 then bpp_i = 1 end
                        local sum, n = 0, 0
                        local x2 = math.min(300, w - 1)
                        for y = 70, 190, 2 do
                            local row = y * stride
                            local x = 60
                            while x <= x2 do
                                sum = sum + p[row + x * bpp_i]
                                n = n + 1
                                x = x + 2
                            end
                        end
                        if n == 0 then return -1 end
                        return sum / n
                    end)
                    if not ok or not res then return -1 end
                    return res
                end
                UIManager:scheduleIn(2, function()
                    mark(string.format("darken step=0 lum=%.2f", backdropLum()))
                    for i = 1, 5 do
                        UIManager:scheduleIn(2 + i * 1.6, function()
                            local ui = self._test_manage_ui
                            if ui and ui.run_test then pcall(ui.run_test) end
                        end)
                        UIManager:scheduleIn(2 + i * 1.6 + 1.0, function()
                            mark(string.format("darken step=%d lum=%.2f", i, backdropLum()))
                            if i == 5 then
                                mark("flow=modal_darken_unit done")
                                UIManager:quit()
                            end
                        end)
                    end
                end)
            end)
        elseif flow == "cache_usage_unit" then
            -- 0.6.203 回归：缓存管理「清除」后，实际占用那两行数字必须就地刷新。
            -- 做法：先往章节缓存目录塞一个 2MB 假文件（让占用非零），开面板记下数字，
            --       调清除，再比对「屏上数字」与「重新扫盘算出来的数字」。
            UIManager:scheduleIn(6, function()
                pcall(function()
                    local root = self.chapter_cache and self.chapter_cache.root
                    if root then
                        -- stats 只统计 root/<书>/ 下的文件：假缓存必须落到「一本书」的目录里
                        local dir = root .. "/xread_autotest_book"
                        require("util").makePath(dir)
                        local fh = io.open(dir .. "/0001.txt", "w")
                        if fh then
                            local chunk = string.rep("A", 4096)
                            for _ = 1, 512 do fh:write(chunk) end
                            fh:close()
                        end
                    end
                end)
                SHARED.services.menu_entries.showCacheManage(self)
                UIManager:scheduleIn(1.5, function()
                    local ui = self._cache_ui
                    if not ui then
                        mark("cache_usage N UI")
                        UIManager:quit()
                        return
                    end
                    local total0 = ui.usage_total()
                    local detail0 = ui.usage_detail()
                    mark(string.format("cache_usage before total=[%s] detail=[%s]",
                        tostring(total0), tostring(detail0)))
                    local freed = 0
                    -- 按用户真实路径：点「清除」按钮（回调里 refreshUsage + toast）
                    pcall(function() ui.press_clear_chapter() end)
                    pcall(function() ui.confirm_clear_chapter() end)
                    UIManager:scheduleIn(1.2, function()
                        local d_total = ui.usage_total()
                        local d_detail = ui.usage_detail()
                        local n_total, n_detail = ui.usage_now()
                        local fresh = (d_total == n_total) and (d_detail == n_detail)
                        local moved = (d_total ~= total0) or (d_detail ~= detail0)
                        mark(string.format(
                            "cache_usage after total=[%s] fresh=[%s] moved=%s verdict=%s",
                            tostring(d_total), tostring(n_total), tostring(moved),
                            fresh and "PASS" or "FAIL"))
                        mark(string.format("cache_usage after_detail=[%s] fresh_detail=[%s]",
                            tostring(d_detail), tostring(n_detail)))
                        mark(string.format("cache_usage freed=%d", tonumber(freed) or -1))
                        mark("flow=cache_usage_unit done")
                        -- keep the refreshed panel on screen for the screenshot
                        UIManager:scheduleIn(5, function() UIManager:quit() end)
                    end)
                end)
            end)
        elseif flow == "check_update" then
            -- 0.7.19 回归：交互「检查更新」必须异步 + 结果卡留在屏上。
            -- 旧实现主线程同步列目录（后端不通冻 7~15s），结果卡弹出又被排队点击瞬间关掉。
            UIManager:scheduleIn(5, function()
                local socket = require("socket")
                local t0 = socket.gettime()
                SHARED.services.update.checkForUpdateInteractive(self)
                mark("flow=check_update started")
                UIManager:scheduleIn(0.3, function()
                    -- 0.3s 后定时器能跑 = 调用没有阻塞 UI 线程
                    local dt = socket.gettime() - t0
                    mark(string.format("check_update ui_ok=%s dt=%.2f", tostring(dt < 1.0), dt))
                end)
                UIManager:scheduleIn(3.5, function()
                    local Overlay = require("xread.uikit.overlay")
                    local live = Overlay.live("message")
                    mark("check_update live=" .. tostring(live ~= nil)
                        .. " text=" .. tostring(self._last_notice_text or ""))
                    mark("flow=check_update done")
                    UIManager:quit()
                end)
            end)
        elseif flow == "dialog_btn_polish" then
            -- 0.7.48 回归：
            -- 1) 同一张卡 setContent 从「正在检查」原地切到单按钮结果（不新建卡）；
            -- 2) 单按钮宽 = 卡片内宽（左右边框之间），按下整块第三段；文字垂直居中；
            -- 3) 检查更新确认卡复用同一张卡原地切换出「忽略/升级」双按钮同样铺满半区。
            UIManager:scheduleIn(3, function()
                local MessageBox = require("xread.panels.message_box")
                local Overlay = require("xread.uikit.overlay")
                local box1 = MessageBox.show{
                    title = "检查更新",
                    msg = "正在检查更新…",
                    dismissable = true,
                }
                UIManager:scheduleIn(0.5, function()
                    box1:setContent{
                        msg = "当前 0.7.48 已是最新版本",
                        buttons = { { text = "知道了", bold = true } },
                    }
                    UIManager:scheduleIn(0.5, function()
                        local live = Overlay.live("message")
                        local b = box1._btn_widgets and box1._btn_widgets[1]
                        local f = box1._card_frame
                        local border = box1._m.border
                        local center_diff, bottom_inner_gap, top_gap, text_dy = -1, -1, -1, -1
                        if b and f and f.dimen and b._abs_x and b._abs_y then
                            local bw_abs, bh_abs = b.width or 0, b.height or 0
                            center_diff = math.abs((b._abs_x + bw_abs / 2) - Screen:getWidth() / 2)
                            bottom_inner_gap = (f.dimen.y + f.dimen.h) - (b._abs_y + bh_abs) - border
                            local divider_bottom = f.dimen.y + border
                                + (box1._action_top or (box1.pad + box1._content_h)) + box1.div_h
                            top_gap = b._abs_y - divider_bottom
                            local tw_h = b._tw and b._tw:getSize().h or 0
                            local center_box = b._bg and b._bg[1]
                            if center_box and center_box.dimen
                                and center_box.dimen.h == bh_abs and tw_h <= bh_abs then
                                text_dy = math.abs((bh_abs - tw_h) / 2 + tw_h / 2 - bh_abs / 2)
                            end
                        end
                        mark(string.format(
                            "dialog_polish single reuse=%s inner_w=%d card_w=%d btn_w=%d row_x=%d gap=%d pad=%d base_h=%d btn_h=%d action_h=%d center_diff=%d top_gap=%d bottom_gap=%d text_dy=%d",
                            tostring(live == box1), box1.inner_w or -1, box1.card_w or -1,
                            (box1._btn_widths and box1._btn_widths[1]) or -1,
                            box1._btn_row_x or -1, box1._action_gap or -1,
                            box1.pad or -1, box1.btn_h or -1, (b and b.dimen and b.dimen.h) or -1,
                            box1._action_h or -1, center_diff, top_gap, bottom_inner_gap, text_dy))
                        box1:close()
                        UIManager:scheduleIn(0.6, function()
                            local box2 = MessageBox.show{
                                title = "缓存书籍",
                                msg = "正在缓存 0/10",
                                dismissable = true,
                                buttons = {
                                    { text = "取消" },
                                    { text = "缓存", bold = true },
                                },
                            }
                            UIManager:scheduleIn(0.5, function()
                                local b2 = box2._btn_widgets and box2._btn_widgets[2]
                                local f2 = box2._card_frame
                                local border2 = box2._m.border
                                local bottom2, top2, center2 = -1, -1, -1
                                if b2 and f2 and f2.dimen and b2._abs_x and b2._abs_y then
                                    local bw2 = b2.width or 0
                                    bottom2 = (f2.dimen.y + f2.dimen.h)
                                        - (b2._abs_y + (b2.height or 0)) - border2
                                    top2 = b2._abs_y - (f2.dimen.y + border2
                                        + (box2._action_top or (box2.pad + box2._content_h)) + box2.div_h)
                                    center2 = math.abs((b2._abs_x + bw2 / 2)
                                        - (f2.dimen.x + border2 + box2.card_w * 0.75))
                                end
                                mark(string.format(
                                    "dialog_polish double inner_w=%d card_w=%d w1=%d w2=%d row_x=%d gap=%d pad=%d top_gap=%d bottom_gap=%d half_center_diff=%d",
                                    box2.inner_w or -1, box2.card_w or -1,
                                    (box2._btn_widths and box2._btn_widths[1]) or -1,
                                    (box2._btn_widths and box2._btn_widths[2]) or -1,
                                    box2._btn_row_x or -1, box2._action_gap or -1,
                                    box2.pad or -1, top2, bottom2, center2))
                                -- 模拟检查更新发现新版本：确认卡复用同一张 box2 原地切换
                                self._update_manifest = {}
                                self._update_info = { newer = true, remote_version = "0.7.40" }
                                SHARED.services.update.confirmUpdate(self, box2)
                                UIManager:scheduleIn(0.5, function()
                                    local live2 = Overlay.live("message")
                                    local txt = box2.buttons and (#box2.buttons .. ":"
                                        .. tostring(box2.buttons[1] and box2.buttons[1].text or "")
                                        .. "|" .. tostring(box2.buttons[2] and box2.buttons[2].text or ""))
                                        or "N"
                                    mark(string.format(
                                        "dialog_polish confirm reuse=%s btns=%s",
                                        tostring(live2 == box2), txt))
                                    self._update_manifest = nil
                                    self._update_info = nil
                                    self._update_confirm_box = nil
                                    self._update_check_box = nil
                                    box2:close()
                                    mark("flow=dialog_btn_polish done")
                                    UIManager:quit()
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "update_dialog_fixed" then
            -- 0.7.95：检查更新三阶段（检查中/最新结果/新版本确认）共用同一张固定尺寸卡片。
            UIManager:scheduleIn(3.5, function()
                local MessageBox = require("xread.panels.message_box")
                local Overlay = require("xread.uikit.overlay")
                MessageBox.close()
                UIManager:scheduleIn(0.5, function()
                local box = MessageBox.show{
                    title = "检查更新",
                    msg = "正在检查更新…",
                    note = "正在连接更新服务，请稍候。",
                    reserve_note = true,
                    dismissable = true,
                    buttons = { { text = "取消" } },
                }
                if not box then
                    mark("update_fixed box_nil=1")
                    mark("flow=update_dialog_fixed done")
                    UIManager:quit()
                    return
                end
                local h1, y1 = box._card_h, box._card_rect and box._card_rect.y
                local w1 = box._card_w
                UIManager:scheduleIn(0.5, function()
                    box:setContent{
                        title = "检查更新",
                        msg = "当前 0.7.94 已是最新版本",
                        note = nil,
                        buttons = { { text = "知道了", bold = true } },
                    }
                    UIManager:scheduleIn(0.5, function()
                        local live1 = Overlay.live("message")
                        local h2, y2, w2 = box._card_h, box._card_rect and box._card_rect.y, box._card_w
                        self._update_manifest = {}
                        self._update_info = { newer = true, remote_version = "0.7.96" }
                        SHARED.services.update.confirmUpdate(self, box)
                        UIManager:scheduleIn(0.5, function()
                            local live2 = Overlay.live("message")
                            local h3, y3, w3 = box._card_h, box._card_rect and box._card_rect.y, box._card_w
                            mark(string.format(
                                "update_fixed loading=%d result=%d confirm=%d w=%d/%d/%d y=%s/%s/%s reuse=%s/%s",
                                h1 or -1, h2 or -1, h3 or -1, w1 or -1, w2 or -1, w3 or -1,
                                tostring(y1), tostring(y2), tostring(y3),
                                tostring(live1 == box), tostring(live2 == box)))
                            self._update_manifest = nil
                            self._update_info = nil
                            self._update_confirm_box = nil
                            self._update_check_box = nil
                            box:close()
                            mark("flow=update_dialog_fixed done")
                            UIManager:quit()
                        end)
                    end)
                end)
                end)
            end)
        elseif flow == "dialog_unified_feedback" then
            -- 0.8.115：所有三段式弹窗尺寸一致、中间内容垂直居中，setContent 原地只换正文/按钮槽位。
            UIManager:scheduleIn(4.5, function()
                local MessageBox = require("xread.panels.message_box")
                MessageBox.close()
                UIManager:scheduleIn(0.5, function()
                local function centerDiff(box)
                    local holder, body = box._body_holder, box._body
                    if not (holder and body and holder.dimen) then return -1 end
                    local hh = holder.dimen.h or 0
                    local ok, bs = pcall(function() return body:getSize() end)
                    if not ok or not bs then return -1 end
                    local bh = bs.h or 0
                    if hh <= 0 or bh <= 0 or bh > hh then return 999 end
                    -- CenterContainer 将正文画在槽位内 (hh - bh)/2 处，左右余量差即垂直居中偏差。
                    local top_gap = math.floor((hh - bh) / 2)
                    local bottom_gap = hh - bh - top_gap
                    return math.abs(top_gap - bottom_gap)
                end
                local box1 = MessageBox.show{
                    title = "检查更新",
                    msg = "正在检查更新…",
                    note = "正在连接更新服务，请稍候。",
                    reserve_note = true,
                    dismissable = true,
                    buttons = { { text = "取消" } },
                }
                if not box1 then
                    mark("dialog_unified box1_nil=1")
                    mark("flow=dialog_unified_feedback done")
                    UIManager:quit()
                    return
                end
                UIManager:scheduleIn(0.45, function()
                    local frame1, holder1 = box1._card_frame, box1._body_holder
                    local w1, h1 = box1._card_w, box1._card_h
                    local y1 = box1._card_rect and box1._card_rect.y
                    local cd1 = centerDiff(box1)
                    box1:setContent{
                        title = "检查更新",
                        msg = "当前 0.8.115 已是最新版本",
                        note = nil,
                        buttons = { { text = "知道了", bold = true } },
                    }
                    UIManager:scheduleIn(0.45, function()
                        local same_frame = box1._card_frame == frame1
                        local same_holder = box1._body_holder == holder1
                        local w2, h2 = box1._card_w, box1._card_h
                        local y2 = box1._card_rect and box1._card_rect.y
                        local cd2 = centerDiff(box1)
                        box1:close()
                        UIManager:scheduleIn(0.45, function()
                            local box2 = MessageBox.show{
                                title = "缓存书籍",
                                msg = "让服务器缓存《三国之蜀汉我做主》？",
                                note = "缓存后阅读秒开，失败会提示。",
                                dismissable = true,
                                buttons = { { text = "取消" }, { text = "缓存", bold = true } },
                            }
                            UIManager:scheduleIn(0.45, function()
                                local w3, h3 = box2._card_w, box2._card_h
                                local y3 = box2._card_rect and box2._card_rect.y
                                local cd3 = centerDiff(box2)
                                mark(string.format(
                                    "dialog_unified h=%d/%d/%d w=%d/%d/%d y=%s/%s/%s frame_reuse=%s holder_reuse=%s center=%d/%d/%d",
                                    h1 or -1, h2 or -1, h3 or -1, w1 or -1, w2 or -1, w3 or -1,
                                    tostring(y1), tostring(y2), tostring(y3),
                                    tostring(same_frame), tostring(same_holder), cd1, cd2, cd3))
                                box2:close()
                                mark("flow=dialog_unified_feedback done")
                                UIManager:quit()
                            end)
                        end)
                    end)
                end)
                end)
            end)
        elseif flow == "shelf_sync_live" then
            -- 0.7.49 手工连真实后端验收：revision 条件写/409 重试、进度 LWW stale 回写、批量进度。
            UIManager:scheduleIn(3, function()
                local Err = require("xread.core.err")
                local c = self.client
                local u = "https://example.invalid/xread-live-" .. tostring(os.time()) .. "-" .. tostring(math.random(1000, 9999))
                local book
                local ok_login = SHARED.services.backend.ensureLogin(self)
                local ok, res = Err.safe("misc", "autotest.shelf_sync_live", nil, function()
                    assert(ok_login, "need_login")
                    local shelf = c:getBookshelf()
                    local r0 = c.bookshelf_revision
                    assert(r0 and r0 > 0, "no_initial_revision")
                    local src = nil
                    for _, b in ipairs(shelf) do
                        if b.origin and b.origin ~= "" and not tostring(b.origin):find("example.invalid", 1, true) then
                            src = b.origin; break
                        end
                    end
                    assert(src, "no_existing_source")
                    book = { name = "XREAD_LIVE_TEST", author = "tester", bookUrl = u,
                        origin = src, tocUrl = u, coverUrl = "", intro = "", kind = "text", wordCount = "1" }
                    c:batchBooks({ book }, "upsert")
                    local r1 = c.bookshelf_revision
                    assert(r1 >= r0 + 1, "batch_no_revision")
                    -- 故意用旧版本触发 409，客户端应吸收冲突体 revision 并重试成功。
                    c.bookshelf_revision = r0
                    c:batchBooks({ book }, "upsert")
                    local r2 = c.bookshelf_revision
                    assert(r2 >= r1 + 1, "conflict_retry_failed")
                    local now = os.time() * 1000
                    local prog1 = c:saveBookProgress(book, 7, { clientUpdatedAt = now - 600000, clientId = "live-a" })
                    assert(prog1.data and prog1.data.accepted == true, "progress_first_not_accepted")
                    local stale = c:saveBookProgress(book, 1, { clientUpdatedAt = now - 700000, clientId = "live-b" })
                    assert(stale.data and stale.data.accepted == false, "stale_not_rejected")
                    assert(tonumber(book.durChapterIndex) == 7, "stale_not_written_back")
                    local batch = c:saveProgressBatch({
                        { bookUrl = u, index = 8, position = 2, clientUpdatedAt = now - 500000 },
                    }, { clientId = "live-c" })
                    local br = batch.results and batch.results[1]
                    assert(br and br.accepted == true and br.progress.durChapterIndex == 8, "batch_progress_failed")
                    return string.format("rev0=%s rev1=%s rev2=%s stale=%s batch_idx=%s",
                        tostring(r0), tostring(r1), tostring(r2), tostring(stale.data.accepted),
                        tostring(br.progress.durChapterIndex))
                end)
                Err.safe("misc", "autotest.shelf_sync_cleanup", nil, function() c:deleteBooks({ book }) end)
                mark("shelf_sync_live " .. (ok and tostring(res) or ("ERR " .. tostring(res))))
                mark("flow=shelf_sync_live done")
                UIManager:quit()
            end)
        elseif flow == "test_conn_panel" then
            -- 0.7.19 回归：测试管理「测试」按钮的结论必须是具体原因（连接超时/被拒绝…），
            -- 不能只有错误码（EX0004）。异步探活结束后读状态行文案。
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1.5, function()
                    local ui = self._test_manage_ui
                    if not ui or not ui.run_test or not ui.status then
                        mark("test_conn_panel N UI")
                        mark("flow=test_conn_panel done")
                        UIManager:quit()
                        return
                    end
                    ui.run_test()
                    local tries = 0
                    local function wait_done()
                        local txt = tostring(ui.status.text or "")
                        if (txt ~= "" and not txt:find("正在检测", 1, true)) or tries > 60 then
                            mark("test_conn_panel status=" .. txt)
                            mark("flow=test_conn_panel done")
                            UIManager:quit()
                            return
                        end
                        tries = tries + 1
                        UIManager:scheduleIn(0.25, wait_done)
                    end
                    wait_done()
                end)
            end)
        elseif flow == "diag_export_async" then
            -- 0.7.19 回归：点「导出」后 UI 线程不能被打包/上传阻塞（旧版同步跑，整机卡顿）
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1.5, function()
                    local ui = self._test_manage_ui
                    if not ui or not ui.export_diag then
                        mark("diag_export_async N UI")
                        mark("flow=diag_export_async done")
                        UIManager:quit()
                        return
                    end
                    local socket = require("socket")
                    local t0 = socket.gettime()
                    ui.export_diag()
                    local dt = socket.gettime() - t0
                    mark(string.format("diag_export_async call_dt=%.3f ui_ok=%s",
                        dt, tostring(dt < 0.8)))
                    local tries = 0
                    local function wait_result()
                        if self._diag_export_result or tries > 240 then
                            local r = self._diag_export_result or {}
                            mark("diag_export_async done ok=" .. tostring(r.ok)
                                .. " uploaded=" .. tostring(r.uploaded)
                                .. " msg=" .. tostring(r.msg or ""))
                            mark("flow=diag_export_async done")
                            UIManager:quit()
                            return
                        end
                        tries = tries + 1
                        UIManager:scheduleIn(0.25, wait_result)
                    end
                    wait_result()
                end)
            end)
        elseif flow == "diag_export_repeat_inplace" then
            -- 0.7.97 回归：面板里已经显示旧「后端日志文件」时再次导出，只原地更新该行，
            -- 不允许 close + showTestManage 重开整张面板（真机墨水屏会闪屏/黑块叠影）。
            UIManager:scheduleIn(4, function()
                self._test_status = _("已打包并上传成功")
                self._test_backend_url = "http://192.168.31.51:7777/reader3/webdav/diag/xread-diag-20261220-000000.zip"
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1.0, function()
                    local ui = self._test_manage_ui
                    if not ui or not ui.export_diag or not ui.dialog then
                        mark("diag_export_repeat N UI")
                        mark("diag_export_repeat verdict=false")
                        mark("flow=diag_export_repeat done")
                        UIManager:quit()
                        return
                    end
                    local first_dialog = ui.dialog
                    local first_txt = ui.backend and tostring(ui.backend.text or "") or ""
                    ui.export_diag()
                    local tries = 0
                    local function wait_result()
                        if self._diag_export_result or tries > 240 then
                            -- finish() 在置 _diag_export_result 之后紧接着更新 UI，下一拍再读
                            UIManager:scheduleIn(0.3, function()
                                local ui2 = self._test_manage_ui
                                local same = ui2 == ui and ui2.dialog == first_dialog
                                local shown = false
                                local ok_show, v = pcall(function()
                                    if type(UIManager.isWidgetShown) == "function" then
                                        return UIManager:isWidgetShown(first_dialog)
                                    end
                                    return first_dialog and not first_dialog._closed
                                end)
                                if ok_show then shown = v and true or false end
                                local txt = ui2 and ui2.backend and tostring(ui2.backend.text or "") or ""
                                local clean = txt:gsub("\n", "")
                                local changed = txt ~= "" and txt ~= first_txt
                                local has_zip = clean:find("xread-diag", 1, true) ~= nil
                                local ok = same and shown and changed and has_zip
                                mark(string.format("diag_export_repeat same_dialog=%s old_shown=%s text_changed=%s has_zip=%s verdict=%s",
                                    tostring(same), tostring(shown), tostring(changed), tostring(has_zip), tostring(ok)))
                                mark("diag_export_repeat backend=" .. clean)
                                mark("diag_export_repeat url=" .. tostring(self._test_backend_url or ""))
                                mark("flow=diag_export_repeat done")
                                UIManager:quit()
                            end)
                            return
                        end
                        tries = tries + 1
                        UIManager:scheduleIn(0.25, wait_result)
                    end
                    wait_result()
                end)
            end)
        elseif flow == "diag_export" then
            -- 验收：一键诊断包（0.6.205 日志-4；0.7.19 起打包+上传在子进程异步执行）
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1.5, function()
                    local ui = self._test_manage_ui
                    if not ui or not ui.export_diag then
                        mark("diag_export N UI")
                        mark("flow=diag_export done")
                        UIManager:quit()
                        return
                    end
                    ui.export_diag()
                    local lfs = require("libs/libkoreader-lfs")
                    local dir = require("xread.core.paths").diagDir()
                    local tries = 0
                    local function scan()
                        local newest, newest_t = "NONE", -1
                        for name in lfs.dir(dir) do
                            if name:match("^xread%-diag%-.+%.zip$") then
                                local p = dir .. "/" .. name
                                local t = lfs.attributes(p, "modification") or 0
                                if t > newest_t then newest, newest_t = p, t end
                            end
                        end
                        mark("diag_export path=" .. tostring(newest)
                            .. " size=" .. tostring(newest ~= "NONE" and lfs.attributes(newest, "size") or 0))
                        mark("flow=diag_export done")
                        UIManager:quit()
                    end
                    local function wait_result()
                        -- 异步导出：等结果表落定再扫目录（最多等 60s，留足上传超时）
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
        elseif flow == "font_default_unit" then
            -- 验收：全新安装没有 font_size 设置时，正文字号默认必须是 25。
            UIManager:scheduleIn(3, function()
                local FF = require("xread.feature.feature_font")
                local fake = {}
                function fake:getSetting(_key, default) return default end
                function fake:saveSetting() end
                function fake:dlog() end
                FF.setup({ XRead = fake })   -- 0.6.242 起装配动词统一为 setup
                local ok, v = true, require("xread.core.shared").services.font.fontSizePref(fake)
                mark("font_default ok=" .. tostring(ok)
                    .. " value=" .. tostring(v))
                mark("flow=font_default_unit done")
            end)
        elseif flow == "local_delete_confirm" then
            -- 0.6.229 回归：本地书架长按删除框必须 sticky，长按抬手产生的 tap
            -- 不能把框点没了；按钮顺序为「忽略在左、删除在右」；关掉后能立刻重开。
            UIManager:scheduleIn(4, function()
                local path = os.tmpname() .. ".epub"
                local box = SHARED.services.local_books.confirmDeleteLocalBook(self, path)
                mark("local_delete_show=" .. tostring(UIManager:isWidgetShown(box)))
                local btns = box and box._btn_widgets
                mark("local_delete_order="
                    .. tostring(btns and btns[1] and btns[1].text or "")
                    .. "|" .. tostring(btns and btns[2] and btns[2].text or ""))
                UIManager:scheduleIn(1, function()
                    if box then box:_tapAt({ pos = { x = 0, y = 0 } }) end
                    UIManager:scheduleIn(1, function()
                        mark("local_delete_stays="
                            .. tostring(UIManager:isWidgetShown(box)))
                        if btns and btns[1] then pcall(function() btns[1]:onTap() end) end
                        UIManager:scheduleIn(1, function()
                            mark("local_delete_ignore_closed="
                                .. tostring(not UIManager:isWidgetShown(box)))
                            local again = SHARED.services.local_books.confirmDeleteLocalBook(self, path)
                            mark("local_delete_reopen="
                                .. tostring(UIManager:isWidgetShown(again)))
                            if again then pcall(function() again:close() end) end
                            mark("flow=local_delete_confirm done")
                        end)
                    end)
                end)
            end)
        elseif flow == "cache_confirm_close" then
            -- 回归：缓存按钮确认框（MessageBox.confirm）点「忽略」/「缓存」都必须下屏。
            -- 0.6.210 旧包因 Overlay 把新卡自己 close 掉，出现 _closed=true 仍在屏，
            -- 两个按钮和 ✕ 全部失效。
            UIManager:scheduleIn(4, function()
                local MB = require("xread.panels.message_box")
                local clicked = nil
                local first = MB.confirm{
                    title = _("缓存书籍"),
                    msg = _("让服务器缓存「测试书」的 50 章？"),
                    note = _("缓存后阅读秒开，失败会提示。"),
                    ok_text = _("缓存"), cancel_text = _("忽略"),
                    callback = function(ok) clicked = ok end,
                }
                mark("cache_confirm_show=" .. tostring(UIManager:isWidgetShown(first)))
                local btns = first and first._btn_widgets
                mark("cache_confirm_order="
                    .. tostring(btns and btns[1] and btns[1].text or "")
                    .. "|" .. tostring(btns and btns[2] and btns[2].text or ""))
                UIManager:scheduleIn(2, function()
                    if btns and btns[1] then btns[1]:onTap() end
                    UIManager:scheduleIn(1, function()
                        mark("cache_confirm_cancel_closed="
                            .. tostring(not UIManager:isWidgetShown(first)))
                        mark("cache_confirm_cancel_cb=" .. tostring(clicked))
                        local second = MB.confirm{
                            title = _("缓存书籍"), msg = _("第二张确认框"),
                            ok_text = _("缓存"), cancel_text = _("忽略"),
                         }
                        UIManager:scheduleIn(2, function()
                            local btns2 = second and second._btn_widgets
                            if btns2 and btns2[2] then btns2[2]:onTap() end
                            UIManager:scheduleIn(1, function()
                                mark("cache_confirm_ok_closed="
                                    .. tostring(not UIManager:isWidgetShown(second)))
                                mark("flow=cache_confirm_close done")
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "diag_upload_409_unit" then
            -- 回归：后端没有 diag/ 目录时 WebDAV PUT 返回 409。
            -- 上传必须先 MKCOL 建目录再重试 PUT，不能把 409 直接抛给用户。
            UIManager:scheduleIn(3, function()
                local path = os.tmpname()
                local f = io.open(path, "wb")
                if f then f:write("diag-unit") f:close() end
                local old_http = package.loaded["xread.net.http_client"]
                local old_err = package.loaded["xread.core.err"]
                local calls, put_n = {}, 0
                package.loaded["xread.net.http_client"] = {
                    request = function(req)
                        calls[#calls + 1] = tostring(req.method) .. " " .. tostring(req.url)
                        if req.method == "PUT" then
                            put_n = put_n + 1
                            if put_n == 1 then return true, 409 end
                            return true, 201
                        elseif req.method == "MKCOL" then
                            return true, 201
                        end
                        return true, 200
                    end,
                }
                local function stub_safe(fn)
                    local ok, r = pcall(fn)
                    if ok then return true, r end
                    return false, nil
                end
                package.loaded["xread.core.err"] = {
                    safe = function(_, _, _, fn) return stub_safe(fn) end,
                    probe = function(_, _, fn) return pcall(fn) end,
                    -- 0.6.259：diag 起用 Err.scope("diag") 绑前缀，桩件必须给 scope
                    scope = function()
                        return { safe = stub_safe, probe = function(fn) return pcall(fn) end }
                    end,
                }
                local fake_settings = {
                    address = "http://127.0.0.1:7777",
                    username = "u",
                    password = "p",
                    diag_upload_url = "http://127.0.0.1:7777/reader3/webdav/diag/",
                }
                local plugin = {
                    settings = {
                        readSetting = function(_, key) return fake_settings[key] end,
                        saveSetting = function() end,
                        flush = function() end,
                    },
                    getSetting = function(_, key, default)
                        local v = fake_settings[key]
                        if v == nil then return default end
                        return v
                    end,
                }
                local ok_run, ok_up, msg = pcall(function()
                    local D = require("xread.core.diag")
                    return D.upload(path, plugin, require("xread.net.api").request)
                end)
                package.loaded["xread.net.http_client"] = old_http
                package.loaded["xread.core.err"] = old_err
                pcall(function() os.remove(path) end)
                mark("diag409_run=" .. tostring(ok_run)
                    .. " ok=" .. tostring(ok_up) .. " msg=" .. tostring(msg))
                mark("diag409_calls=" .. tostring(#calls) .. " " .. table.concat(calls, " | "))
                local pass = (ok_run == true and ok_up == true and #calls == 3
                    and calls[1]:find("PUT", 1, true) ~= nil
                    and calls[2]:find("MKCOL", 1, true) ~= nil
                    and calls[3]:find("PUT", 1, true) ~= nil)
                mark("diag409_verdict=" .. tostring(pass))
                mark("flow=diag_upload_409_unit done")
            end)
        elseif flow == "msgbox_close" then
            -- 回归（0.6.210）：Overlay.show 的 dismissAll 曾在新卡 init 已入册后执行，
            -- 把新卡自己也 close 掉；随后 UIManager 仍 show 这张 _closed 卡，
            -- 按钮/✕ 再 close 会被 _closed 直接 return —— 检查更新弹窗永久卡在屏上。
            -- 断言：第一张点「知道了」后真正下屏；第二张 timeout 后也下屏。
            UIManager:scheduleIn(4, function()
                local MB = require("xread.panels.message_box")
                local first = MB.show{
                    title = _("检查更新"),
                    msg = _("当前 0.6.210 已是最新版本"),
                    buttons = { { text = _("知道了"), bold = true } },
                }
                mark("msgbox_first_show=" .. tostring(UIManager:isWidgetShown(first)))
                UIManager:scheduleIn(2, function()
                    local btns = first and first._btn_widgets
                    if btns and btns[1] then pcall(function() btns[1]:onTap() end) end
                    UIManager:scheduleIn(1, function()
                        mark("msgbox_first_closed=" .. tostring(not UIManager:isWidgetShown(first)))
                        local second = MB.show{
                            title = _("检查更新"), msg = _("第二张测试卡"),
                            timeout = 1,
                        }
                        mark("msgbox_second_show=" .. tostring(UIManager:isWidgetShown(second)))
                        UIManager:scheduleIn(3, function()
                            mark("msgbox_second_timeout="
                                .. tostring(not UIManager:isWidgetShown(second)))
                            mark("flow=msgbox_close done")
                        end)
                    end)
                end)
            end)
        elseif flow == "modal_close_unit" then
            -- TC-68：所有模态面板必须能通过点空白/返回键下屏。
            -- 即使调用方没传 on_close（历史/新面板漏写），工厂也要兜底摘栈。
            UIManager:scheduleIn(3, function()
                local FrameContainer = require("ui/widget/container/framecontainer")
                local TextWidget = require("ui/widget/textwidget")
                local Font = require("ui/font")
                local InputContainer = require("ui/widget/container/inputcontainer")
                local GestureRange = require("ui/gesturerange")
                local VerticalGroup = require("ui/widget/verticalgroup")
                local Event = require("ui/event")
                local Modal = require("xread.uikit.modal")
                local face = Font:getFace("cfont", 16)
                local trap_calls = 0
                local Trap = InputContainer:extend{ width = 120, height = 40 }
                function Trap:init()
                    self.dimen = require("ui/geometry"):new{ w = self.width, h = self.height }
                    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
                    self[1] = TextWidget:new{ text = "trap", face = face }
                end
                function Trap:onTap()
                    trap_calls = trap_calls + 1
                    return true
                end
                local function send_tap(pos)
                    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = pos }))
                end
                local function make_frame(text)
                    return FrameContainer:new{
                        bordersize = 1, padding = 8,
                        VerticalGroup:new{ align = "left",
                            Trap:new{},
                            TextWidget:new{ text = text, face = face },
                        },
                    }
                end
                local first = Modal.show{ frame = make_frame("modal-no-close") }
                mark("modal_no_close_show=" .. tostring(UIManager:isWidgetShown(first)))
                UIManager:scheduleIn(1, function()
                    -- 0.7.92：面板内空白点击只吞掉不关闭，面板外点击才关闭。
                    local Geom = require("ui/geometry")
                    local rect = first._xread_panel_rect
                    local inside = Geom:new{
                        x = rect.x + math.floor(rect.w / 2),
                        y = rect.y + math.floor(rect.h / 2),
                    }
                    send_tap(inside)
                    UIManager:scheduleIn(1, function()
                        mark("modal_no_close_inside_tap_kept="
                            .. tostring(UIManager:isWidgetShown(first)))
                        mark("modal_no_close_inside_trap_calls=" .. tostring(trap_calls))
                        local outside = Geom:new{ x = 1, y = 1 }
                        -- 优先取面板下方/右侧之外的坐标，避免面板贴边时 1,1 落在面板内。
                        if rect.x <= 1 and rect.y <= 1 then
                            outside = Geom:new{
                                x = math.min(Screen:getWidth() - 1, rect.x + rect.w + 2),
                                y = math.min(Screen:getHeight() - 1, rect.y + rect.h + 2),
                            }
                        end
                        send_tap(outside)
                        UIManager:scheduleIn(1, function()
                            mark("modal_no_close_tap_closed="
                                .. tostring(not UIManager:isWidgetShown(first)))
                            mark("modal_no_close_outside_trap_calls=" .. tostring(trap_calls))
                            local second = Modal.show{
                                frame = make_frame("modal-empty-close"),
                                on_close = function() end,
                            }
                            mark("modal_empty_close_show="
                                .. tostring(UIManager:isWidgetShown(second)))
                            UIManager:scheduleIn(1, function()
                                second:onClose()
                                UIManager:scheduleIn(1, function()
                                    mark("modal_empty_close_back_closed="
                                        .. tostring(not UIManager:isWidgetShown(second)))
                                    -- 0.7.93：实测更多面板与插件管理页的真实 Gesture 派发。
                                    SHARED.services.menu_entries.showMorePanel(self)
                                    UIManager:scheduleIn(1, function()
                                        local function top_panel()
                                            for i = #UIManager._window_stack, 1, -1 do
                                                local w = UIManager._window_stack[i].widget
                                                if w and w._xread_panel_rect then return w end
                                            end
                                        end
                                        local mp = top_panel()
                                        mark("more_blank_shown=" .. tostring(mp ~= nil))
                                        if not mp then
                                            mark("flow=modal_close_unit done")
                                            return
                                        end
                                        local r = mp._xread_panel_rect
                                        send_tap(Geom:new{ x = r.x + math.floor(r.w / 2), y = r.y + r.h - 6, w = 0, h = 0 })
                                        UIManager:scheduleIn(1, function()
                                            mark("more_blank_inside_kept=" .. tostring(UIManager:isWidgetShown(mp)))
                                            local oy = math.min(Screen:getHeight() - 2, r.y + r.h + 20)
                                            send_tap(Geom:new{ x = math.floor(Screen:getWidth() / 2), y = oy, w = 0, h = 0 })
                                            UIManager:scheduleIn(1, function()
                                                mark("more_blank_outside_closed=" .. tostring(not UIManager:isWidgetShown(mp)))
                                                local boot_before = require("xread.core.shared").services.boot.bootTarget(self)
                                                SHARED.services.boot.showBootManage(self)
                                                UIManager:scheduleIn(1, function()
                                                    local bp = top_panel()
                                                    mark("boot_blank_shown=" .. tostring(bp ~= nil))
                                                    if not bp then
                                                        mark("flow=modal_close_unit done")
                                                        return
                                                    end
                                                    local br = bp._xread_panel_rect
                                                    send_tap(Geom:new{ x = br.x + math.floor(br.w / 2), y = br.y + br.h - 6, w = 0, h = 0 })
                                                    UIManager:scheduleIn(1, function()
                                                        mark("boot_blank_inside_kept=" .. tostring(UIManager:isWidgetShown(bp)))
                                                        mark("boot_blank_row_not_triggered=" .. tostring(require("xread.core.shared").services.boot.bootTarget(self) == boot_before))
                                                        local boy = math.min(Screen:getHeight() - 2, br.y + br.h + 20)
                                                        send_tap(Geom:new{ x = math.floor(Screen:getWidth() / 2), y = boy, w = 0, h = 0 })
                                                        UIManager:scheduleIn(1, function()
                                                            mark("boot_blank_outside_closed=" .. tostring(not UIManager:isWidgetShown(bp)))
                                                            mark("flow=modal_close_unit done")
                                                        end)
                                                    end)
                                                end)
                                            end)
                                        end)
                                    end)
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "stats_close_unit" then
            -- 0.7.92：整屏弹出页（阅读记录）例外——点页面空白区域必须关闭。
            UIManager:scheduleIn(3, function()
                local Geom = require("ui/geometry")
                local stats = ReadingStats:new{}
                UIManager:show(stats, "ui")
                mark("stats_close_show=" .. tostring(UIManager:isWidgetShown(stats)))
                UIManager:scheduleIn(1, function()
                    local pos = Geom:new{ x = 12, y = Screen:getHeight() - 12, w = 0, h = 0 }
                    local Event = require("ui/event")
                    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = pos }))
                    UIManager:scheduleIn(1, function()
                        mark("stats_close_blank_closed="
                            .. tostring(not UIManager:isWidgetShown(stats)))
                        mark("flow=stats_close_unit done")
                    end)
                end)
            end)
        elseif flow == "crash_guard_unit" then
            -- 0.7.94：UIManager 非法延时任务护栏 + GestureBridge 真回调路径。
            UIManager:scheduleIn(3, function()
                local queue = UIManager._task_queue or {}
                local before = #queue
                local ok_call = pcall(function()
                    UIManager:scheduleIn(0, nil)
                end)
                mark("queue_guard_drop=" .. tostring(ok_call and #queue == before))
                UIManager:scheduleIn(0.2, function()
                    mark("queue_guard_valid=1")
                    local GestureBridge = require("xread.home.gesture_bridge")
                    local ReaderUI = require("apps/reader/readerui")
                    local FileManager = require("apps/filemanager/filemanager")
                    local old_reader, old_fm = ReaderUI.instance, FileManager.instance
                    local fired = 0
                    local fake = {
                        gestures = { gestures = { probe_tap = true }, multiswipe_directions = "" },
                        _ordered_touch_zones = { {
                            def = { id = "probe_tap" },
                            gs_range = { match = function() return true end },
                            handler = function() fired = fired + 1 return true end,
                        } },
                        handleEvent = function() return false end,
                    }
                    ReaderUI.instance, FileManager.instance = nil, fake
                    local ok_dispatch, consumed = pcall(GestureBridge.dispatch,
                        { ges = "tap", direction = "tap" })
                    local widget = { stop_events_propagation = true }
                    local ok_handle, handled = pcall(GestureBridge.handle, fake, widget,
                        { handler = "onGesture", args = { { ges = "tap" } } })
                    ReaderUI.instance, FileManager.instance = old_reader, old_fm
                    mark("gesture_bridge_dispatch="
                        .. tostring(ok_dispatch and consumed == true and fired >= 1))
                    mark("gesture_bridge_handle="
                        .. tostring(ok_handle and handled == true and fired >= 2
                            and widget.stop_events_propagation == true))
                    mark("flow=crash_guard_unit done")
                end)
            end)
        elseif flow == "progress_first_paint_unit" then
            -- TC-69：进度卡第一次 setText 必须强制上屏，不能停在 show 时的 0。
            UIManager:scheduleIn(3, function()
                local PT = require("xread.panels.progress_toast")
                local toast = PT.show(_("正在缓存到服务器：已处理 0 章"))
                mark("progress_first_show=" .. tostring(UIManager:isWidgetShown(toast and toast.card)))
                UIManager:scheduleIn(1, function()
                    PT.update(_("正在缓存到服务器：已处理 1 章"))  -- 不传 force，靠首帧自动刷
                    UIManager:scheduleIn(1, function()
                        mark("progress_first_text="
                            .. tostring(toast and toast.card and toast.card.msg))
                        PT.close()
                        UIManager:scheduleIn(1, function()
                            mark("progress_first_closed="
                                .. tostring(not UIManager:isWidgetShown(toast and toast.card)))
                            mark("flow=progress_first_paint_unit done")
                        end)
                    end)
                end)
            end)
        elseif flow == "overlay_reuse_unit" then
            -- TC-70：同一个 Card 被 close 后复用重开，_closed 必须复位，
            -- 否则按钮/✕ 再 close 会被 _closed 直接 return，弹窗永久留在屏上。
            UIManager:scheduleIn(3, function()
                local Card = require("xread.uikit.dialog_card").Card
                local Overlay = require("xread.uikit.overlay")
                local card = Card:new{ title = _("复用测试"), msg = _("第一帧") }
                Overlay.show(card, { channel = "reuse", dismiss_cards = true })
                mark("overlay_reuse_show=" .. tostring(UIManager:isWidgetShown(card)))
                UIManager:scheduleIn(1, function()
                    Overlay.close(card, { channel = "reuse" })
                    mark("overlay_reuse_closed=" .. tostring(not UIManager:isWidgetShown(card)))
                    Overlay.show(card, { channel = "reuse", dismiss_cards = true })
                    mark("overlay_reuse_reopen=" .. tostring(UIManager:isWidgetShown(card))
                        .. " closed_flag=" .. tostring(card._closed))
                    UIManager:scheduleIn(1, function()
                        card:close()
                        UIManager:scheduleIn(1, function()
                            mark("overlay_reuse_reclose="
                                .. tostring(not UIManager:isWidgetShown(card)))
                            mark("flow=overlay_reuse_unit done")
                        end)
                    end)
                end)
            end)
        elseif flow == "dialog_matrix_unit" then
            -- TC-73：确认框关闭矩阵。
            -- 普通确认框：点弹窗外 = 取消并下屏；
            -- sticky 确认框（删除书籍/连不上服务器）：点外不能消失，必须点按钮。
            UIManager:scheduleIn(3, function()
                local MB = require("xread.panels.message_box")
                local got1
                local first = MB.confirm{
                    title = _("缓存书籍"), msg = _("普通确认框"),
                    ok_text = _("缓存"), cancel_text = _("忽略"),
                    callback = function(ok) got1 = ok end,
                }
                mark("dialog_matrix_normal_show=" .. tostring(UIManager:isWidgetShown(first)))
                UIManager:scheduleIn(1, function()
                    first:_tapAt({ pos = { x = 0, y = 0 } })
                    UIManager:scheduleIn(1, function()
                        mark("dialog_matrix_normal_outside_closed="
                            .. tostring(not UIManager:isWidgetShown(first)))
                        mark("dialog_matrix_normal_cb=" .. tostring(got1))
                        local got2
                        local second = MB.confirm{
                            title = _("删除书籍"), msg = _("sticky 确认框"),
                            ok_text = _("删除"), sticky = true,
                            callback = function(ok) got2 = ok end,
                        }
                        mark("dialog_matrix_sticky_show="
                            .. tostring(UIManager:isWidgetShown(second)))
                        local btns = second and second._btn_widgets
                        mark("dialog_matrix_sticky_order="
                            .. tostring(btns and btns[1] and btns[1].text or "")
                            .. "|" .. tostring(btns and btns[2] and btns[2].text or ""))
                        UIManager:scheduleIn(1, function()
                            second:_tapAt({ pos = { x = 0, y = 0 } })
                            UIManager:scheduleIn(1, function()
                                mark("dialog_matrix_sticky_stays="
                                    .. tostring(UIManager:isWidgetShown(second)))
                                if btns and btns[2] then pcall(function() btns[2]:onTap() end) end
                                UIManager:scheduleIn(1, function()
                                    mark("dialog_matrix_sticky_btn_closed="
                                        .. tostring(not UIManager:isWidgetShown(second)))
                                    mark("dialog_matrix_sticky_cb=" .. tostring(got2))
                                    mark("flow=dialog_matrix_unit done")
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        elseif flow == "clear_log" then
            -- 验收：清除诊断日志（0.6.205）
            UIManager:scheduleIn(4, function()
                SHARED.services.menu_entries.showTestManage(self)
                UIManager:scheduleIn(1.5, function()
                    local ui = self._test_manage_ui
                    if not ui or not ui.clear_log then
                        mark("clear_log N UI")
                        mark("flow=clear_log done")
                        UIManager:quit()
                        return
                    end
                    local path = require("xread.core.paths").debugLogPath()
                    local lfs = require("libs/libkoreader-lfs")
                    local before = lfs.attributes(path, "size") or 0
                    local freed = require("xread.core.shared").services.settings_log.clearDebugLog() or 0
                    local after = lfs.attributes(path, "mode") ~= nil
                    mark(string.format("clear_log before=%d freed=%d still_exists=%s verdict=%s",
                        before, freed, tostring(after), (not after and freed >= 0) and "PASS" or "FAIL"))
                    mark("flow=clear_log done")
                    UIManager:quit()
                end)
            end)
        elseif flow == "comic_open_slow_home" then
            -- 0.6.272（#2）：从首页冷开慢速漫画。加载牌盖屏期间，首页心跳如果正好
            -- 到点（整分钟/探活结果），会把头部和时钟重画到白牌上 —— 真机看到的
            -- 「首页最上面一行残留」就是这个。flow 在牌上屏后主动模拟一次心跳，
            -- 让用例能用像素判定「牌上不许出现首页文字」。
            local src = os.getenv("XREAD_COMIC_SRC") or "http://127.0.0.1:7791"
            UIManager:scheduleIn(3, function()
                self.client.address = src
                self.client.accessToken = nil
                SHARED.services.settings_log.saveSetting(self, "comic_open_budget", "60")
                SHARED.services.settings_log.saveSetting(self, "comic_pages_limit", "0")
                local book = {
                    name = "慢速漫画夹具", author = "fixture",
                    bookUrl = "fixture://comic-home-" .. tostring(os.time()),
                    origin = src, durChapterIndex = 0,
                }
                local chapters = { { title = "第1话 慢速夹具", url = "fixture://ch-1" } }
                Autotest.log("comic_home_slow start")
                SHARED.services.comic_open.downloadAndOpen(self, book, chapters, 1)
                -- 牌已经上屏后再模拟心跳：这正是真机上「残留一小会」的时刻
                UIManager:scheduleIn(4, function()
                    local v = self._home_view
                    if v and not v._miu_closed then
                        v:updateHeader{ time_text = "08:08" }
                        v:updateDashboard{ clock_text = "08:08" }
                        -- 探针：真机上「残留」是整块首页被重建时漏出来的，这里复现最坏路径
                        if os.getenv("XREAD_T139_REBUILD") == "1" then
                            v:update(v.opts, "page")
                        end
                        Autotest.log("comic_home_slow tick injected")
                    else
                        Autotest.log("comic_home_slow no_home_view")
                    end
                end)
            end)
        elseif flow == "offline_buttons" then
            -- 0.6.290 可靠性：无网 / 弱网下把按钮逐个点一遍，量「按下到处理返回」的耗时。
            -- 后端被指到不可达端口（dead）或只接连接不回包的吊死端口（slow），
            -- 判据：每个动作都不抛错、单次同步耗时 < 400ms、全程无 ERR。
            local mode = os.getenv("XREAD_OFFLINE_MODE") or "dead"
            local port = tonumber(os.getenv("XREAD_OFFLINE_PORT") or "1") or 1
            local results, max_ms, fails = {}, 0, 0
            local function now_ms() return os.clock() * 1000 end
            local function rec(name, ms, ok, err)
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
                rec(name, now_ms() - t0, ok, err)
            end
            local function finish()
                close_overlays()
                Autotest.log(string.format("offline_buttons mode=%s port=%d n=%d max_ms=%d fails=%d",
                    mode, port, #results, math.floor(max_ms + 0.5), fails))
                mark(string.format("flow=offline_buttons mode=%s n=%d max_ms=%d fails=%d",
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
        elseif flow == "pinlock_ui" then
            -- 0.7.98：PIN 锁屏端到端：休眠锁定 -> 唤醒全屏锁屏 -> 拦截弹窗/按键 ->
            -- 错码提示 -> 正确解锁回原页 -> 修改密码 -> 验证后关闭。
            UIManager:scheduleIn(3, function()
                local PinLock = require("xread.menus.pinlock")
                local ok_flow, err_flow = pcall(function()
                    local results = {}
                    local function check(name, cond)
                        results[#results + 1] = { name = name, ok = cond == true }
                        if not cond then Autotest.log("pinlock_check_fail name=" .. tostring(name)) end
                    end
                    SHARED.services.settings_log.saveSetting(self, "pinlock_enabled", false)
                    SHARED.services.settings_log.saveSetting(self, "pinlock_hash", "")
                    SHARED.services.settings_log.saveSetting(self, "pinlock_salt", "")
                    SHARED.services.settings_log.saveSetting(self, "pinlock_locked", false)
                    SHARED.services.settings_log.saveSetting(self, "pinlock_fail_count", 0)
                    SHARED.services.settings_log.saveSetting(self, "pinlock_cooldown_until", 0)
                    PinLock.reload(self)
                    check("saver_guard_installed", PinLock.debug_state().saver_guard == true)
                    check("set_pin", PinLock.set_pin(self, "2468"))
                    check("salted_verify", PinLock.verify_pin("2468") and not PinLock.verify_pin("2469"))
                    local stored_hash = tostring(SHARED.services.settings_log.getSetting(self, "pinlock_hash", ""))
                    local stored_salt = tostring(SHARED.services.settings_log.getSetting(self, "pinlock_salt", ""))
                    check("no_plaintext", stored_hash ~= "2468" and #stored_hash >= 32
                        and stored_salt ~= "" and stored_salt ~= "2468")

                    self.onSuspend()
                    check("suspend_marked", PinLock.debug_state().locked == true
                        and SHARED.services.settings_log.getSetting(self, "pinlock_locked", false) == true)
                    self.onResume()
                    local top = UIManager._window_stack[#UIManager._window_stack].widget
                    check("resume_shows_lock", top and top.name == "xread_pinlock"
                        and PinLock.debug_state().lock_shown == true)
                    check("input_intercepted", top and top:onKeyPress({}) == true
                        and top:onGesture({ ges = "tap" }) == true)
                    check("bg_snapshot", top and top.bg_bb ~= nil and top.wallpaper_bg ~= nil)
                    check("minimal_layout", top and top.title == "输入密码"
                        and top.input_placeholder == true and top.backspace_btn ~= nil
                        and top.enter_btn ~= nil and top.cancel_btn == nil)
                    local kb = top and top.backspace_btn
                    local WHITE = require("ffi/blitbuffer").COLOR_WHITE
                    if kb then kb:_set_pressed(true) end
                    check("key_highlight", kb and kb._pressed == true and kb.content.color == WHITE)
                    if kb then kb:_set_pressed(false) end
                    local ProbeWidget = require("ui/widget/widget")
                    local probe = ProbeWidget:new{ name = "pinlock_probe_popup" }
                    UIManager:show(probe)
                    check("popup_blocked", not UIManager:isWidgetShown(probe))
                    local Event = require("ui/event")
                    local Geom = require("ui/geometry")
                    UIManager:_repaint()
                    local kb_hit = top and top.backspace_btn
                    check("key_dimen_positioned", kb_hit and (kb_hit.dimen.x or 0) > 0
                        and (kb_hit.dimen.y or 0) > 0)
                    top.on_key("1")
                    local kd = kb_hit and kb_hit.dimen
                    if kd and kd.w and kd.w > 0 then
                        UIManager:sendEvent(Event:new("Gesture", { ges = "tap",
                            pos = Geom:new{ x = kd.x + math.floor(kd.w / 2),
                                y = kd.y + math.floor(kd.h / 2) } }))
                    end
                    check("tap_hits_key", kb_hit and kb_hit._pressed == true)
                    if kb_hit and top then
                        top:cancel_release(kb_hit)
                        kb_hit:_finish_press()
                    end
                    check("tap_runs_callback", top and top.input_placeholder == true)
                    top.on_key("1")
                    self.onSuspend()
                    check("sleep_closes_lock", not UIManager:isWidgetShown(top)
                        and PinLock.debug_state().lock_shown == false)
                    self.onResume()
                    local top2 = UIManager._window_stack[#UIManager._window_stack].widget
                    check("sleep_wake_rebuilds_lock", top2 and top2 ~= top
                        and top2.name == "xread_pinlock" and top2.bg_bb ~= nil
                        and PinLock.debug_state().lock_shown == true)
                    top = top2
                    local shot = os.getenv("XREAD_SHOT_PATH")
                    if shot and shot ~= "" then
                        pcall(function()
                            UIManager:_repaint()
                            require("device").screen.bb:writePNG(shot)
                        end)
                    end

                    local orig_setdirty = UIManager.setDirty
                    local full_refresh_calls, input_regions = 0, {}
                    UIManager.setDirty = function(ui, widget, mode, region, ...)
                        if widget == top and mode ~= nil and region == nil then
                            full_refresh_calls = full_refresh_calls + 1
                        end
                        if widget == top and region ~= nil then
                            input_regions[#input_regions + 1] = region
                        end
                        return orig_setdirty(ui, widget, mode, region, ...)
                    end
                    for _i = 1, 4 do top.on_key("0") end
                    UIManager.setDirty = orig_setdirty
                    check("input_local_refresh", full_refresh_calls == 0)
                    local narrow_ok = #input_regions == 4
                    for i = 2, 4 do
                        local r, rp = input_regions[i], input_regions[i - 1]
                        narrow_ok = narrow_ok and r ~= nil and r.w < math.floor(top.input_line.dimen.w / 3)
                            and (i < 3 or r.x > rp.x)
                    end
                    check("input_dot_only_region", narrow_ok)
                    local last_r, line = input_regions[#input_regions], top.input_line
                    local ul_top = line.dimen.y + line.height - (line.line_size or 2)
                    check("input_region_excludes_underline", last_r ~= nil
                        and last_r.y + last_r.h <= ul_top)
                    top.on_confirm()
                    local status = tostring(top.status_text or "")
                    check("wrong_hint", PinLock.debug_state().locked == true
                        and tostring(status):find("密码错误", 1, true) ~= nil)
                    for i = 1, 4 do top.on_key(("2468"):sub(i, i)) end
                    top.on_confirm()
                    check("unlocked_back", PinLock.debug_state().locked == false
                        and not UIManager:isWidgetShown(top))
                    local p2 = ProbeWidget:new{ name = "pinlock_probe_after" }
                    UIManager:show(p2)
                    check("popup_allowed_after", UIManager:isWidgetShown(p2))
                    UIManager:close(p2)

                    local done_ok, done_action = false, nil
                    PinLock.open_setup(self, {
                        after_verify = "set",
                        on_done = function(ok, action) done_ok = ok == true; done_action = action end,
                    })
                    local function top_pin()
                        return UIManager._window_stack[#UIManager._window_stack].widget
                    end
                    local function feed(w, pin)
                        for i = 1, #pin do w.on_key(pin:sub(i, i)) end
                        w.on_confirm()
                    end
                    local cs = top_pin()
                    check("change_old_stage", cs and cs.name == "xread_pinlock"
                        and PinLock.debug_state().flow_stage == "old")
                    feed(cs, "2468")
                    check("change_new_stage", PinLock.debug_state().flow_stage == "new")
                    local cs2 = top_pin()
                    feed(cs2, "1357")
                    check("change_confirm_stage", PinLock.debug_state().flow_stage == "confirm")
                    local cs3 = top_pin()
                    feed(cs3, "1357")
                    check("changed_pin", done_ok == true and done_action == "set"
                        and PinLock.verify_pin("1357") and not PinLock.verify_pin("2468"))
                    check("change_closed", not UIManager:isWidgetShown(cs3))

                    -- 0.8.90：唤醒时保留屏保 widget 并走 transition/局部刷新，不再整屏 full 反相闪；解锁时再释放并重绘。
                    local Device = require("device")
                    local Screensaver = require("ui/screensaver")
                    local orig_saver_widget = Screensaver.screensaver_widget
                    local orig_saver_delay = G_reader_settings:readSetting("screensaver_delay")
                    G_reader_settings:saveSetting("screensaver_delay", "disable")
                    self.onSuspend()
                    local fake_saver = ProbeWidget:new{
                        name = "pinlock_fake_saver", covers_fullscreen = true,
                        modal = true, dithered = true,
                    }
                    UIManager:show(fake_saver)
                    Screensaver.screensaver_widget = fake_saver
                    Device.screen_saver_mode = true
                    local saver_close_ret = Screensaver:close()
                    check("saver_held_on_wake", saver_close_ret == false
                        and UIManager:isWidgetShown(fake_saver)
                        and PinLock.debug_state().saver_held == true)
                    local orig_setdirty2 = UIManager.setDirty
                    local wake_seen, wake_region, wake_mode = false, nil, nil
                    UIManager.setDirty = function(ui, widget, mode, region, ...)
                        if widget and widget.name == "xread_pinlock" then
                            wake_seen, wake_region, wake_mode = true, region, mode
                        end
                        return orig_setdirty2(ui, widget, mode, region, ...)
                    end
                    self.onResume()
                    local top3 = UIManager._window_stack[#UIManager._window_stack].widget
                    check("wake_fullscreen_repaint", top3 and top3.name == "xread_pinlock"
                        and wake_seen and wake_mode ~= "full" and top3.bg_bb ~= nil)
                    -- 0.7.105：PIN 页显示中再次休眠/唤醒（连续按电源键）保留壁纸底图并整屏重绘。
                    self.onSuspend()
                    check("resuspend_keeps_wallpaper", PinLock.debug_state().locked == true
                        and PinLock.debug_state().has_bg == true)
                    wake_seen, wake_region, wake_mode = false, nil, nil
                    self.onResume()
                    UIManager.setDirty = orig_setdirty2
                    local top4 = UIManager._window_stack[#UIManager._window_stack].widget
                    check("rewake_fullscreen_wallpaper", top4 and top4.name == "xread_pinlock"
                        and wake_seen and wake_mode ~= "full" and top4.bg_bb ~= nil
                        and UIManager:isWidgetShown(top4))
                    if top4 and top4.on_key then
                        for i = 1, 4 do top4.on_key(("1357"):sub(i, i)) end
                        top4.on_confirm()
                    end
                    check("wake_unlock_releases_saver", PinLock.debug_state().locked == false
                        and not UIManager:isWidgetShown(fake_saver)
                        and Screensaver.screensaver_widget == nil
                        and PinLock.debug_state().saver_held == false)
                    G_reader_settings:saveSetting("screensaver_delay", orig_saver_delay)
                    Screensaver.screensaver_widget = orig_saver_widget

                    local disabled_ok = false
                    PinLock.open_setup(self, {
                        after_verify = "disable",
                        on_done = function(ok, action)
                            disabled_ok = (ok == true and action == "disable")
                        end,
                    })
                    local ds = top_pin()
                    feed(ds, "1357")
                    check("disable_after_verify", disabled_ok and not PinLock.is_enabled()
                        and PinLock.debug_state().locked == false)
                    SHARED.services.settings_log.saveSetting(self, "pinlock_enabled", false)
                    PinLock.reload(self)
                    local passed = 0
                    for _i, r in ipairs(results) do if r.ok then passed = passed + 1 end end
                    Autotest.logf("pinlock_ui checks=%d passed=%d verdict=%s",
                        #results, passed, tostring(passed == #results))
                    mark("flow=pinlock_ui done verdict=" .. (passed == #results and "PASS" or "FAIL"))
                end)
                if not ok_flow then
                    Autotest.log("pinlock_ui error=" .. tostring(err_flow))
                    mark("flow=pinlock_ui done verdict=FAIL")
                end
            end)
        else
            mark("flow=unknown name=" .. flow)
        end
    end

    -- 首页整页重建的最小间隔。
    -- 保存设置/切账号/同步进度这几条路径都会调 _refreshHomeIfOpen，用户很快
    -- 连做两步时（改地址→保存，再改昵称→保存）原来会连续重建两次整页：
    -- 每次都要关掉旧首页、重新 prepareCovers、重新排整棵树，PW3 上肉眼可见地
    -- 顿一下并黑闪。间隔内的请求合并成一次延迟重建，用户看到的是「保存后一次刷新」。
    local HOME_REBUILD_MIN_INTERVAL = 0.6


end

return M
