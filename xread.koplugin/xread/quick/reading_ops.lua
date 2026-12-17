-- xread/quick/reading_ops.lua —— 字号行距、跳章、换源、进度同步等阅读内操作。

local Autotest = require("xread.core.autotest")
local Context = require("xread.core.context")
local Err = require("xread.core.err")
local Event = require("ui/event")
local MessageBox = require("xread.ui.message_box")
local Plog = require("xread.core.plog")
local ProgressToast = require("xread.ui.progress_toast")
local ReadingStats = require("xread.book.reading_stats")
local Repaint = require("xread.xreadui.repaint")
local Screen = require("device").screen
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local WallClock = require("xread.core.wall_clock")
local XUtil = require("xread.core.util")
local _ = require("gettext")
local logger = require("logger")
local Common = require("xread.quick.common")
local guard = Common.guard
local Turn = require("xread.quick.turn")

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local fileSize = env.fileSize
    local hotReload = env.hotReload
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end


    function XRead:showReadingStats()
        local ok, view = Err.safe("misc", "quick.reading_stats", nil, function() return ReadingStats:new{} end)
        if not ok then
            logger.warn("xread reading stats failed:", tostring(view))
            self:showInfo(_("阅读记录打开失败"))
            return
        end
        UIManager:show(view)
        Repaint.commit()
    end
    -- 正文局部夜晚：只改文档样式，不动 Screen 反色，所以菜单和弹出页不受影响。 复用 applyParaIndent 的样式表入口，避免覆盖用户已有的 style tweaks。
    -- 书内「夜晚」只改正文颜色（不整屏反色），而页脚是 ReaderFooter 自己画的 白色 FrameContainer，于是出现「正文黑、页脚白」这种半截反色。
    -- 这里按「源色」把页脚底色 / 文字色一起翻过来： 书内夜晚 ≠ 全局夜晚 → 页脚写深色（正片是黑底白字） 相等           →
    -- 写浅色（正片白底黑字；全局夜晚时由整屏反色负责翻黑） ----------------------------------------------------------------

    function XRead:changeFontSize(delta)
        local ui = Context.current(self)
        if not ui then return end
        local ok = guard(function() ui:handleEvent(Event:new("ChangeSize", delta)) end)
        if not ok then guard(function() ui.font:onChangeSize(delta) end) end
        -- 0.6.139：快捷面板的 ± 也要写进插件字号偏好，否则换个章节就被对齐回旧号数
        guard(function()
            local v = tonumber(ui.font and ui.font.configurable
                and ui.font.configurable.font_size)
            if v then self:rememberFontSize(v) end
        end)
    end
    -- 行距加减（百分比，100 = 原生行距）。走 crengine 的 setInterlineSpacePercent， 与 KOReader
    -- 原生「行距」设置是同一个值，所以两处显示一致。 不用 Event:new("SetLineSpace") 是因为它会额外弹一个 Notification， 连点几下 ±
    -- 就会弹一串提示盖住正文。
    function XRead:changeLineSpacing(delta)
        local ui = Context.current(self)
        if not (ui and ui.document) then return end
        local cur = 100
        guard(function()
            local f = ui.font
            cur = tonumber(f and f.configurable and f.configurable.line_spacing) or 100
        end)
        local target = math.max(50, math.min(200, cur + (tonumber(delta) or 0)))
        if target == cur then return end
        guard(function()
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
        Plog.dlog("jump_panel", "delta=%d from=%s to=%s", delta, tostring(from), tostring(target))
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
        Plog.dlog("jump_chapter", "target=%d readable=%d from=%s", target, readable,
            tostring(SHARED.index))
        target = readable
        if SHARED.panel then
            local p = SHARED.panel
            SHARED.panel = nil
            -- 0.6.133：面板是整屏压暗层，裸 close 会被兜底成整屏 partial， 面板行线以灰影留在正文上；换章本身也会整屏重画，这里给 full 不增加刷次。
            Repaint.close(p)
        end
        self:runQuiet(function()
            -- 0.6.149（D11）：跳章不再在 UI 线程同步 getBookContentRaw（最长 15s 卡死）。
            -- 走「子进程预取 + 非阻塞轮询」，正文落盘即打开；落点由 land="start" 保证章首。
            self:_openChapterPrefetched(book, chapters, target, nil, "start")
        end)
    end


    function XRead:reloadCurrent()
        local ui = Context.current(self)
        if not ui or not ui.document then return end
        local path = ui.document.file
        SHARED.txt_size = fileSize(path)
        UIManager:nextTick(function() hotReload(ui, path) end)
    end

    -- 正文菜单里的「刷新」：重载当前章节文件 + 全屏重绘。 之前这里只 setDirty("all","full")，除了清残影什么都不做，用户点了 屏幕几乎没变化。xread 的正文是本地
    -- html（后台会追加新章节）， 热重载后能立刻看到追加内容；漫画 cbz / epub 要重新解析整本， 慢且会丢临时状态，所以只做全屏重绘。
    function XRead:refreshCurrentChapter()
        -- 0.6.170（重入）：连点刷新会重复 reload 同一 HTML，先挡 1.5s。
        local _rf_now = WallClock.now()
        if (_rf_now - (self._refresh_chapter_at or 0)) < 1.5 then
            Plog.dlog("refresh", "dedupe chapter")
            return
        end
        self._refresh_chapter_at = _rf_now
        local path = tostring((Context.current(self) and Context.current(self).document and Context.current(self).document.file) or "")
        local is_html = path ~= "" and path:lower():match("%.html?$") ~= nil
        Repaint.commit()
        if is_html then self:reloadCurrent() end
        if Autotest.enabled() then
            Autotest.logf("reader_refresh reload=%d path=%s", is_html and 1 or 0, path)
        end
        -- 轻量反馈：走统一 toast 通道（自动消失、不打断阅读）， 不再各自 new 原生 InfoMessage。 0.6.95：滞留时间
        -- 1.5s→3.5s——正文里点「刷新」后菜单刚收起、屏幕在重绘， 1.5s 一闪而过根本看不清，延长到能读完再消失。
        MessageBox.toast(is_html and _("已刷新当前章节") or _("已重绘当前页"), 3.5)
    end


    function XRead:syncProgress()
        if self._reading_sync_pending then
            MessageBox.toast(_("正在后台同步进度"), 2)
            return
        end
        local book, index = SHARED.book, SHARED.index
        if not book or not self.client then return end
        -- 0.6.138 全流程日志：手动「同步进度」
        Plog.dlog("sync_manual", "chapter=%d book=%s", tonumber(index) or 0, tostring(book.name))
        -- 0.6.196（A4）：手动同步也走子进程，避免弱网/后端慢时把正文冻住。
        local zero = math.max(0, (index or 1) - 1)
        local client = self.client
        guard(function() self.meta_cache:updateShelfProgress(book.bookUrl or book.name, zero, os.time(), SHARED.chapters) end)
        self._reading_sync_pending = true
        local forked = self:_spawnNetTask(function()
            guard(function() client:saveBookProgress(book, zero) end)
        end, function() self._reading_sync_pending = nil end)
        if not forked then
            self._reading_sync_pending = nil
            local ok = guard(function() client:saveBookProgress(book, zero) end)
            if not ok then self:showInfo(_("同步失败")) return end
        end
        MessageBox.toast(_("正在后台同步进度"), 2)
    end
    -- 书源切换：每次点击从当前源的下一个开始，按顺序试 5 个启用小说源； 搜到精确同名书即换到新书源并重开当前章；没找到则记住游标，下次点击接着找。
    function XRead:switchBookSource()
        -- 0.6.170（重入）：切源要试最多 5 个源，连点会叠两条 40s 任务。
        local _sw_now = WallClock.now()
        if (_sw_now - (self._switch_source_at or 0)) < 2.0 then
            Plog.dlog("switch_source", "dedupe")
            return
        end
        self._switch_source_at = _sw_now
        local book, chapters, index = SHARED.book, SHARED.chapters, SHARED.index
        if not book or not chapters or not self.client then
            self:showInfo(_("从书架打开书后才能切换书源"))
            return
        end
        local cur_title = chapters[index] and (chapters[index].title or chapters[index].name) or nil
        self:runQuiet(function()
            -- 切换最多试 5 个源、每个源 8s 超时：全程可能 40s。 原来这段毫无反馈，用户只看到菜单收起、屏幕没变化 = 「按钮没作用」。
            local function finish_progress()
                guard(function() ProgressToast.close() end)
            end
            if not self:ensureLogin() then
                finish_progress()
                return
            end
            local ok, sources = guard(function() return self.client:getBookSources() end)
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
            guard(function()
                ProgressToast.show(T(_("正在切换书源 %1/%2"), "1", tostring(total_try)), {
                    title = _("切换书源"),
                    activity = _("切换中"),
                    -- 0.6.224：切源不可取消；底部统一「知道了」，点击后静默继续。
                    ack = true,
                })
            end)
            local pos = start_i
            while tried < 5 do
                local s = list[pos]
                pos = pos % #list + 1
                tried = tried + 1
                if tried > 1 then
                    guard(function()
                        ProgressToast.update(T(_("正在切换书源 %1/%2"), tostring(tried), tostring(total_try)))
                    end)
                end
                -- 单个源报错（超时/解析失败/后端 5xx）不能中断整个切换： 包 pcall 后当「这个源没找到」继续试下一个，否则用户只看到一次失败提示， 剩下几个源根本没试。
                local ok_search, candidates = guard(function()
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
            local ok3, new_chapters = guard(function() return self.client:getChapterList(found_book) end)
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
            -- 更新服务器书架里的书源：走 setBookSource 原位替换，保留书架位置（尽力而为）
            local old_url = tostring(book.bookUrl or "")
            local new_url = tostring(found_book.bookUrl or "")
            local src_url = tostring((found_source and found_source.bookSourceUrl) or found_book.origin or "")
            local ok_save, replaced = Err.safe("net", "quick.save_book", nil,
                function() return self.client:setBookSource(old_url, new_url, src_url) end)
            if ok_save and self.meta_cache then
                local nb = type(replaced) == "table" and replaced or found_book
                Err.safe("misc", "quick.shelf_replace", nil,
                    function() self.meta_cache:replaceShelfBook(old_url, nb) end)
            elseif not ok_save and Autotest.enabled() then
                Autotest.logf("switch_source save_book_failed err=%s", tostring(replaced))
            end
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
    -- 翻页 / 换章监听：ReaderUI:handleEvent 会遍历自身数组里的 widget 调 onXxx， 往数组里注册一个小模块即可收到 PageUpdate /
    -- PosUpdate。 用于「正常翻到下一章后，菜单里的章节名还是旧的」这个问题。
    -- ----------------------------------------------------------------
    -- 0.6.132：换章状态统一入口（收敛原来散在两处的开环定时器）。
    --
    -- 「乱」的根源：目录跳章 / 往前翻桥 / 章末续章三条路径里，后面两条各自写了 一遍 SHARED._chapter_turning = true + 「1.5s 后无条件清
    -- nil」。这是开环控制： · 文档还没就绪就到了 1.5s -> 守卫提前失效，连点会二次 switchDocument； · 文档早已就绪但没到 1.5s ->
    -- 这段时间内往前翻被守卫吞掉（翻页「失灵」）。 改为闭环：以 onReaderReady（新文档真正就绪）为唯一解锁点，8s 定时器只在 网络失败/正文写入失败导致永远等不到 ready
    -- 时兜底，且带代次校验。 ----------------------------------------------------------------
    -- 0.6.164（P-01）：去重窗口从 45s 收到 12s。 8s 超时解锁后，窗口内重排同一目标章仍会误判；45s 又会让一次真失败把入口 锁死近一分钟。12s = 8s 兜底 +
    -- 一次正常跨章预取（3~4s）的余量。 0.6.187（R7）：12s → 4s，并且只在「确实有一次换章还在跑」时才认排队标记。 12s
    -- 太长：用户翻回上一章再往前读（合法回翻），只要落在窗口内就被当成 「已在排队」，只看到等待提示、实际没有任何任务。4s 仍覆盖 8s 兜底前的正常预取。

end

return M
