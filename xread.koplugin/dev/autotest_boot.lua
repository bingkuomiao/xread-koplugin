-- dev/autotest_boot.lua —— 从 main.lua:init 外移的「启动即自动进入」验收分发块（0.6.285）。
-- 原样搬移 main.lua 242–611 行（370 行）；仅 XREAD_AUTOTEST 非空时被 main 按需 require，
-- 生产包不含 dev/（tools/build_release.py --exclude_dev），缺文件也不影响正常启动。
-- 依赖尽量在本文件内 require，只有两个宿主级对象经 ctx 传入：
--   ctx.self          —— 当前 XRead 实例（要调 openHome/showBookshelf/openBook 等方法）
--   ctx.SETTINGS_FILE —— 设置文件路径常量（main 里由 DataStorage 拼出）
local M = {}
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local Safe = Err.scope("dev.autotest_boot")
local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")
local LuaSettings = require("luasettings")
local Client = require("xread.net.client"); local Net = require("xread.net.api")
local Repaint = require("xread.uikit.repaint")
local BookFilter = require("xread.data.book_filter")
local SHARED = require("xread.core.shared")
local EngineProgress = require("xread.uikit.engine_progress")
local Screen = require("device").screen
local lfs = require("libs/libkoreader-lfs")
local LocalUtil = require("xread.core.local_util")

local autotest_now = LocalUtil.autotest_now

local function guard(fn, ...)
    return Err.safe("dev.autotest_boot", "autotest.boot.guard", nil, fn, ...)
end

function M.run(ctx)
    local self = ctx.self
    local SETTINGS_FILE = ctx.SETTINGS_FILE

    -- 仅开发验收用：XREAD_AUTOTEST=shelf|open 自动打开书架/第一本书
    -- 注意这里必须取**字符串**（"home"/"shelf"/"open"/"opentime"）：下面全是
    -- `autotest == "home"` 这类比较，而 Autotest.enabled() 只返回 boolean，
    -- 用它会让所有分支静默失配，自动用例停在原生文件管理器直到超时。
    local autotest = os.getenv("XREAD_AUTOTEST")
    if autotest == "" then autotest = nil end
    if os.getenv("XREAD_AUTOTEST_ONCE") == "1" then
        -- 只跑一次（返回书架会重建 FileManager，避免又自动开书）
        local flag = "/tmp/xread_autotest_once"
        if lfs.attributes(flag, "mode") == "file" then autotest = nil end
        local f = io.open(flag, "w"); if f then f:write("1"); f:close() end
    end
    -- 验收脚本可延后几秒再自动进入：启动瞬间进入会被 FileManager 的首帧盖住
    local autotest_delay = tonumber(os.getenv("XREAD_AUTOTEST_DELAY") or "0") or 0

    local function autotest_go(fn)
        if autotest_delay > 0 then
            UIManager:scheduleIn(autotest_delay, fn)
        else
            UIManager:nextTick(fn)
        end
    end
    -- 自动验收统一取书架：后端不可用（离线/换源挂掉/返回非 JSON）时退回本地
    -- 书架缓存。以前这里直呼 getBookshelf()，一条网络错误就把整条验收流程打死，
    -- 128 这类「只关心本地开书行为」的用例会假失败。
    local function autotest_books(xr)
        local ok, books = guard(function() return xr.client:getBookshelf() end)
        if ok and type(books) == "table" and #books > 0 then return books end
        local cached = xr.meta_cache and xr.meta_cache:getShelf(nil) or nil
        Autotest.logf("shelf_fallback net_ok=%s net_n=%s cache_n=%s",
            tostring(ok), tostring(type(books) == "table" and #books or -1),
            tostring(cached and #cached or -1))
        return cached
    end
    if autotest == "home" then
        autotest_go(function()
            SHARED.services.home.openHome(self)
            Autotest.log("mode=home done")
            -- Batch 4 诊断：合并器计数与内存档位直接进日志，自动用例和真机
            -- 都能据此确认「去抖/额度」是否真的生效（e-ink 耗时在 WSL 测不出）
            Autotest.log("perf " .. Repaint.stats_line())
            Autotest.log("memory " .. require("xread.uikit.memory").describe())
            -- 首页上下文的验收 flow（书架/布局/旋转/搜索），不依赖已开书
            local home_flow = os.getenv("XREAD_AUTOTEST_FLOW")
            if home_flow and home_flow ~= "" then
                self:_runHomeAutotestFlow(home_flow)
            end
        end)
    elseif autotest == "update" then
        -- 在线热更新全流程验收：依赖 XREAD_UPDATER_URL 指向测试更新服务
        -- （列目录挑最新 zip -> 下载 -> 解压增量替换 -> 校验本地版本 -> 退出）
        autotest_go(function()
            Trapper:wrap(function()
                local ok, updater = guard(function()
                    -- webdav 模式需要真实 address + 登录 token；raw 模式（XREAD_UPDATER_URL）不需要
                    local st = LuaSettings:open(SETTINGS_FILE)
                    local addr = tostring(st:readSetting("address") or "http://192.168.31.51:7777")
                    local c = Client:new(addr)
                    guard(function()
                        c:login(tostring(st:readSetting("username") or ""),
                            tostring(st:readSetting("password") or ""))
                    end)
                    return require("xread.menus.updater"):new{ client = c, net = Net }
                end)
                if not ok then
                    Autotest.log("update init failed: " .. tostring(updater))
                    UIManager:quit()
                    return
                end
                local ok_check, manifest, info = guard(function() return updater:check() end)
                if not ok_check then
                    Autotest.log("update check failed: " .. tostring(manifest))
                    UIManager:quit()
                    return
                end
                Autotest.log("update check: local=" .. tostring(info.local_version)
                    .. " remote=" .. tostring(info.remote_version)
                    .. " newer=" .. tostring(info.newer)
                    .. " total=" .. tostring(info.total)
                    .. " skipped=" .. tostring(info.skipped)
                    .. " via=" .. tostring(info.via))
                local changed, skipped = 0, info.skipped
                if info.newer then
                    local ok_apply, c, s = guard(function()
                        return updater:apply(manifest, function(done, total, path)
                            Autotest.log("update file " .. tostring(done)
                                .. "/" .. tostring(total) .. " " .. tostring(path))
                        end)
                    end)
                    if not ok_apply then
                        Autotest.log("update apply failed: " .. tostring(c))
                        UIManager:quit()
                        return
                    end
                    changed, skipped = c, s
                end
                Autotest.log("update applied: changed=" .. tostring(changed)
                    .. " skipped=" .. tostring(skipped)
                    .. " local_version_now=" .. tostring(updater:getLocalVersion()))
                Autotest.log("mode=update done")
                UIManager:quit()
            end)
        end)
    elseif autotest == "localupdate" then
        -- 本地包热更新验收：把规范命名的 zip/tar.gz/tgz 放到插件目录内，
        -- checkLocal 自动发现并安装（不联网）
        autotest_go(function()
            SHARED.services.backend.runQuiet(self, function()
                local updater = require("xread.menus.updater"):new{ client = self.client, net = Net }
                local manifest, info = updater:checkLocal()
                if not manifest then
                    Autotest.log("localupdate: no newer local package")
                    UIManager:quit()
                    return
                end
                Autotest.log("localupdate check: local=" .. tostring(info.local_version)
                    .. " remote=" .. tostring(info.remote_version)
                    .. " newer=" .. tostring(info.newer)
                    .. " via=" .. tostring(info.via))
                local ok_apply, changed, skipped = guard(function()
                    return updater:applyLocalPackage(manifest, function() end)
                end)
                if not ok_apply then
                    Autotest.log("localupdate apply failed: " .. tostring(changed))
                    UIManager:quit()
                    return
                end
                Autotest.log("localupdate applied: changed=" .. tostring(changed)
                    .. " skipped=" .. tostring(skipped)
                    .. " local_version_now=" .. tostring(updater:getLocalVersion()))
                Autotest.log("mode=localupdate done")
                UIManager:quit()
            end)
        end)
    elseif autotest == "updateui" then
        -- UI 链路验收：检查更新 → 唯一确认框（更新并重启）→ 安装进度 → 自动重启
        -- 前置：插件目录内放一个更高版本的本地包；确认框由测试脚本点击
        autotest_go(function()
            Autotest.log("mode=updateui start")
            SHARED.services.update.checkForUpdateInteractive(self)
        end)
    elseif autotest == "healthui" then
        -- UI 验收：测试连接的成功/失败回执长什么样
        autotest_go(function()
            Autotest.log("mode=healthui start")
            SHARED.services.backend.testConnection(self)
        end)
    elseif autotest == "shelfback" then
        -- 验收：首页 → 书架 → 点返回，是否真的回到首页（且首页只有一份）
        autotest_go(function()
            SHARED.services.backend.runQuiet(self, function()
                if not SHARED.services.backend.ensureLogin(self) then return end
                local books = autotest_books(self)
                if not books or #books == 0 then return end
                SHARED.services.home.showHome(self, 1)
                UIManager:scheduleIn(3, function()
                    SHARED.services.shelf.openShelf(self)
                    UIManager:scheduleIn(4, function()
                        local shelf = SHARED.runtime:get("shelf_view")
                        Autotest.log("shelfback: shelf_open="
                            .. tostring(shelf ~= nil and not shelf._miu_closed))
                        if shelf then guard(function() shelf:_back() end) end
                        UIManager:scheduleIn(3, function()
                            local home = self._home_view
                            Autotest.log("shelfback: home_alive="
                                .. tostring(home ~= nil and not home._miu_closed)
                                .. " shelf_closed=" .. tostring(SHARED.runtime:get("shelf_view") == nil))
                            Autotest.log("mode=shelfback done")
                        end)
                    end)
                end)
            end)
        end)
    elseif autotest == "opentime" then
        -- 验收：开书耗时（XREAD_AUTOTEST_ENTRY=home|shelf），用于对比两个入口
        autotest_go(function()
            SHARED.services.backend.runQuiet(self, function()
                if not SHARED.services.backend.ensureLogin(self) then return end
                local books = autotest_books(self)
                if not books or #books == 0 then return end
                books = BookFilter.filterReadable(books)
                local want = os.getenv("XREAD_AUTOTEST_BOOK")
                local pick = books[1]
                for _i, b in ipairs(books) do
                    if want and want ~= "" and tostring(b.name or ""):find(want, 1, true) then
                        pick = b
                        break
                    end
                end
                local entry = os.getenv("XREAD_AUTOTEST_ENTRY") or "shelf"
                if entry == "home" then
                    SHARED.services.home.showHome(self, 1)
                else
                    SHARED.services.shelf.showBookshelf(self, 1, books)
                end
                UIManager:scheduleIn(4, function()
                    Autotest.log("opentime: entry=" .. entry
                        .. " book=" .. tostring(pick.name) .. " t0=" .. autotest_now())
                    SHARED.services.open_book.openBook(self, pick)
                end)
            end)
        end)
    elseif autotest == "shelf" or autotest == "open" then
        autotest_go(function()
            SHARED.services.backend.runQuiet(self, function()
                if not SHARED.services.backend.ensureLogin(self) then return end
                local books = autotest_books(self)
                if not books or #books == 0 then return end
                -- 「这本是不是漫画」：漫画章节最常见的写法是「第N话」，
                -- 打开的是 .cbz 而不是 .html。没有章节名的（None）按小说算。
                local function looks_comic(b)
                    local t = tostring(b and b.latestChapterTitle or "")
                    return t:find("话", 1, true) ~= nil or t:find("話", 1, true) ~= nil
                end
                if autotest == "shelf" then
                    -- 验收用：把 XREAD_AUTOTEST_BOOK 指定的书排到第一格。
                    -- 触点固定是 (110,300)，书架一换顺序就撞上书源挂掉的书，
                    -- 三次重试全耗在「目录超时」上，最后被 240s 上限杀掉（用例假失败）。
                    local want_shelf = os.getenv("XREAD_AUTOTEST_BOOK")
                    local pick_shelf
                    if want_shelf and want_shelf ~= "" then
                        for bi = 1, #books do
                            if books[bi].name and tostring(books[bi].name):find(want_shelf, 1, true) then
                                pick_shelf = bi
                                break
                            end
                        end
                    end
                    -- 指定的书可能已被移出书架（用例会因此撞上书源挂掉的书，
                    -- 三次重试全耗在「目录超时」上，最后被 240s 上限杀掉）。
                    -- 退化策略：取前几本里第一本目录能取到的，**优先小说**——
                    -- 漫画打开的是 .cbz，14_full_flow_touch 这类按 .html 断言正文的
                    -- 用例会假失败；「第N话」是漫画章节最常见的写法。
                    if not pick_shelf then
                        local passes = { true, false }   -- 先只挑小说，实在没有再看漫画
                        for _p, novel_only in ipairs(passes) do
                            if pick_shelf then break end
                            for bi = 1, math.min(#books, 4) do
                                if not (novel_only and looks_comic(books[bi])) then
                                    local ok_ch, ch = guard(function() return self.client:getChapterList(books[bi]) end)
                                    if ok_ch and type(ch) == "table" and #ch > 0 then
                                        pick_shelf = bi
                                        break
                                    end
                                end
                            end
                        end
                    end
                    if pick_shelf and pick_shelf ~= 1 then
                        books[1], books[pick_shelf] = books[pick_shelf], books[1]
                    end
                    Autotest.log("shelf_pick first=" .. tostring(books[1].name))
                    SHARED.services.shelf.showBookshelf(self, 1, books)
                    Autotest.log("mode=shelf done")
                else
                    -- 可用 XREAD_AUTOTEST_BOOK 指定书名子串，避免测试撞上坏书/漫画
                    local want = os.getenv("XREAD_AUTOTEST_BOOK")
                    local pick = tonumber(os.getenv("XREAD_AUTOTEST_BOOK_IDX") or "0") or 0
                    -- XREAD_AUTOTEST_KIND=comic|novel：不指定书名时决定优先挑哪一类。
                    -- 漫画用例（44）书架里不一定还有那本漫画，硬写书名会退化到小说、
                    -- 拿不到 comic_chapter 日志 → 用例假失败。
                    local kind = tostring(os.getenv("XREAD_AUTOTEST_KIND") or ""):lower()
                    if Autotest.enabled() then
                        Autotest.logf("open_want=%s books=%d first=%s kind=%s",
                            tostring(want), #books, tostring(books[1] and books[1].name),
                            kind ~= "" and kind or "-")
                    end
                    if want and want ~= "" then
                        for bi = 1, #books do
                            if books[bi].name and tostring(books[bi].name):find(want, 1, true) then
                                pick = bi
                                break
                            end
                        end
                    end
                    local order = {}
                    if pick > 0 then
                        order[1] = pick
                        for bi = 1, math.min(#books, 8) do
                            if bi ~= pick then order[#order + 1] = bi end
                        end
                    else
                        -- 没指定书，或指定的书已经被移出书架：**默认优先小说**。
                        -- 书架上第一本常常是漫画（打开的是 .cbz），按 .html 断言正文的
                        -- 用例（02/14/22…）会因此假失败；「第N话」判断漫画。
                        -- XREAD_AUTOTEST_KIND=comic 时反过来：漫画用例必须有漫画。
                        local novels, comics = {}, {}
                        for bi = 1, math.min(#books, 8) do
                            if looks_comic(books[bi]) then
                                comics[#comics + 1] = bi
                            else
                                novels[#novels + 1] = bi
                            end
                        end
                        local first_group, second_group = novels, comics
                        if kind == "comic" then
                            first_group, second_group = comics, novels
                        end
                        for _i, bi in ipairs(first_group) do order[#order + 1] = bi end
                        for _i, bi in ipairs(second_group) do order[#order + 1] = bi end
                        if Autotest.enabled() then
                            Autotest.logf("open_order novels=%d comics=%d kind=%s",
                                #novels, #comics, kind ~= "" and kind or "-")
                        end
                    end
                    for _, bi in ipairs(order) do
                        local ok, chapters = guard(function()
                            return self.client:getChapterList(books[bi])
                        end)
                        if Autotest.enabled() then
                            Autotest.logf("open_try idx=%d name=%s comic=%d ok=%s n=%s",
                                bi, tostring(books[bi].name), looks_comic(books[bi]) and 1 or 0,
                                tostring(ok),
                                tostring(ok and type(chapters) == "table" and #chapters or -1))
                        end
                        if ok and chapters and #chapters > 0 then
                            SHARED.services.open_chapter.openAtChapter(self, books[bi], chapters,
                                math.max(1, math.min((tonumber(books[bi].durChapterIndex) or 0) + 1, #chapters)))
                            Autotest.log("mode=open done")
                            return
                        end
                    end
                end
            end)
        end)
    elseif autotest == "progressbar" then
        -- 验收：开书进度条落点（不依赖后端与真实开书，直接驱动
        -- ReaderRolling.showEngineProgress）。依次在 4 个百分比上画一次，
        -- 再由导帧插桩导出屏幕缓冲，最后切 hide 验证「一点也不画」。
        autotest_go(function()
            local ok, rolling = Safe.probe(require, "apps/reader/modules/readerrolling")
            if not ok or type(rolling) ~= "table" then
                Autotest.log("progressbar: readerrolling missing")
                UIManager:quit()
                return
            end
            local function geom_str(g)
                if not g then return "nil" end
                return string.format("x=%d y=%d w=%d h=%d label_h=%d mode=%s",
                    g.x, g.y, g.w, g.h, g.label_h, tostring(g.mode))
            end
            EngineProgress.set_mode("center")
            EngineProgress.initial_delay = 0
            EngineProgress.update_delay = 0
            Autotest.log("progressbar installed=" .. tostring(EngineProgress.installed()))
            local steps = { .15, .45, .75, 1 }
            for i, p in ipairs(steps) do
                UIManager:scheduleIn(.7 * (i - 1), function()
                    guard(function() rolling.showEngineProgress({}, p) end)
                    Autotest.logf("progress_center p=%.2f screen=%dx%d geom=%s", p,
                        Screen:getWidth(), Screen:getHeight(),
                        geom_str(EngineProgress.debug_geom()))
                end)
            end
            local wait_s = .7 * #steps + .4
            UIManager:scheduleIn(wait_s, function()
                -- 对照：走核心原实现（左上角）。同一个 fake self 连续调用会被
                -- 核心自己的 2s 首次延迟挡住，这里把节流时间点预置成 0 直接画。
                EngineProgress.set_mode("native")
                guard(function()
                    rolling.showEngineProgress(
                        { ui = { document = {} }, engine_progress_update_not_before = 0 }, .45)
                end)
                Autotest.logf("progress_native screen=%dx%d", Screen:getWidth(), Screen:getHeight())
            end)
            UIManager:scheduleIn(wait_s + .6, function()
                EngineProgress.set_mode("hide")
                guard(function() rolling.showEngineProgress({}, .5) end)
                Autotest.log("progress_hide geom=" .. geom_str(EngineProgress.debug_geom()))
                Autotest.log("mode=progressbar done")
                UIManager:quit()
            end)
        end)
    end
end

return M
