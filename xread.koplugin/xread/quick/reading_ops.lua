local Autotest = require("xread.core.autotest")
local Context = require("xread.core.context")
local Err = require("xread.core.err")
local Event = require("ui/event")
local MessageBox = require("xread.panels.message_box")
local Plog = require("xread.core.plog")
local ProgressToast = require("xread.panels.progress_toast")
local Repaint = require("xread.uikit.repaint")
local Screen = require("device").screen
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local WallClock = require("xread.core.timer")
local XUtil = require("xread.core.util")
local _ = require("gettext")
local logger = require("logger")
local Common = require("xread.quick.common")
local guard = Common.guard
local M = {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED; local api = {}
    local fileSize = env.fileSize
    local hotReload = env.hotReload
    local LocalUtil = env.LocalUtil
    local ReadingStats = env.Ctx and env.Ctx.ReadingStats
    function api.showReadingStats(self)
        local existing = self._reading_stats_view
        if existing and not existing._closed and UIManager:isWidgetShown(existing) then
            return
        end
        local ok, view = Err.safe("misc", "quick.reading_stats", nil, function() return ReadingStats:new{} end)
        if not ok then
            logger.warn("xread reading stats failed:", tostring(view))
            SHARED.services.feedback.showInfo(self, _("阅读记录打开失败"))
            return
        end
        self._reading_stats_view = view
        local okDt, DialogTransition = Err.safe("misc", "quick.reading_ops.dt", nil, function()
            return require("xread.uikit.dialog_transition")
        end)
        if okDt and DialogTransition and DialogTransition.cancel_pending then
            DialogTransition.cancel_pending()
        end
        Repaint.cancel_paint("dialog.restore")
        UIManager:show(view, view._xread_refresh_mode or Repaint.panel_mode())
        if Autotest.enabled() then Autotest.log("reading_stats_open=1") end
        return view
    end
    function api.changeFontSize(self, delta)
        local ui = Context.current(self)
        if not ui then return end
        local ok = guard(function() ui:handleEvent(Event:new("ChangeSize", delta)) end)
        if not ok then guard(function() ui.font:onChangeSize(delta) end) end
        guard(function()
            local v = tonumber(ui.font and ui.font.configurable
                and ui.font.configurable.font_size)
            if v then SHARED.services.font.rememberFontSize(self, v) end
        end)
    end
    function api.changeLineSpacing(self, delta)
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
    function api.jumpChapter(self, delta)
        local chapters = SHARED.session:get("chapters")
        if not chapters then return end
        local from = SHARED.session:get("index") or 1
        local target = XUtil.resolveReadableIndex(chapters, from + delta, delta)
        Plog.dlog("jump_panel", "delta=%d from=%s to=%s", delta, tostring(from), tostring(target))
        if not target then
            SHARED.services.feedback.showInfo(self, _("已经到头了"))
            return
        end
        api.jumpToChapter(self, target)
    end
    function api.jumpToChapter(self, target)
        local book, chapters = SHARED.session:get("book"), SHARED.session:get("chapters")
        if not book or not chapters or not chapters[target] then return end
        local readable = XUtil.resolveReadableIndex(chapters, target, 1)
        if not readable then return end
        Plog.dlog("jump_chapter", "target=%d readable=%d from=%s", target, readable,
            tostring(SHARED.session:get("index")))
        target = readable
        if SHARED.runtime:get("panel") then
            local p = SHARED.runtime:get("panel")
            SHARED.runtime:set("panel", nil)
            Repaint.close(p)
        end
        SHARED.services.backend.runQuiet(self, function()
            SHARED.services.prefetch._openChapterPrefetched(self, book, chapters, target, nil, "start")
        end)
    end
    function api.reloadCurrent(self)
        local ui = Context.current(self)
        if not ui or not ui.document then return end
        local path = ui.document.file
        SHARED.session:set("txt_size", fileSize(path))
        WallClock.next_tick(function() hotReload(ui, path) end, WallClock.app_scope())
    end
    function api.refreshCurrentChapter(self)
        local path = tostring((Context.current(self) and Context.current(self).document and Context.current(self).document.file) or "")
        local book = SHARED.session:get("book")
        local book_key = tostring((book and (book.bookUrl or book.name)) or "")
        local refresh_key = book_key .. "#" .. path
        refresh_key = refresh_key .. "#" .. tostring(SHARED.session:get("index") or "")
        if self._refresh_inflight_key == refresh_key then
            Plog.dlog("refresh", "dedupe chapter key=%s", refresh_key)
            return
        end
        self._refresh_inflight_key = refresh_key
        local is_html = path ~= "" and path:lower():match("%.html?$") ~= nil
        Repaint.commit()
        if is_html then api.reloadCurrent(self) end
        WallClock.next_tick(function()
            if self._refresh_inflight_key == refresh_key then self._refresh_inflight_key = nil end
        end, WallClock.app_scope())
        if Autotest.enabled() then
            Autotest.logf("reader_refresh reload=%d path=%s", is_html and 1 or 0, path)
        end
        MessageBox.toast(is_html and _("已刷新当前章节") or _("已重绘当前页"), 3.5)
    end
    function api.syncProgress(self)
        if self._reading_sync_pending then
            MessageBox.toast(_("正在后台同步进度"), 2)
            return
        end
        local book, index = SHARED.session:get("book"), SHARED.session:get("index")
        if not book or not self.client then return end
        Plog.dlog("sync_manual", "chapter=%d book=%s", tonumber(index) or 0, tostring(book.name))
        local zero = math.max(0, (index or 1) - 1)
        guard(function() self.meta_cache:updateShelfProgress(book.bookUrl or book.name, zero, os.time(), SHARED.session:get("chapters")) end)
        local Backend = SHARED.services.backend
        if not (Backend and type(Backend.clientTask) == "function") then
            SHARED.services.feedback.showInfo(self, { title = _("同步失败"), msg = _("当前环境不支持后台同步") })
            return
        end
        self._reading_sync_pending = true
        local function finish(ok, why)
            self._reading_sync_pending = nil
            if ok then
                Plog.dlog("sync_manual", "ok chapter=%d", zero)
                MessageBox.toast(_("进度已同步"), 2)
                return
            end
            local note = tostring(why or "")
            Plog.dlogw("sync_manual", "fail chapter=%d why=%s", zero, note)
            SHARED.services.feedback.showInfo(self, {
                title = _("同步失败"),
                msg = _("进度同步失败"),
                note = note ~= "" and note or nil,
            })
        end
        local task, task_err = Backend.clientTask(self, "reading.sync", function(c)
            local ok, err = Err.safe("net", "reading.sync", nil, function() return c:saveBookProgress(book, zero) end)
            if ok then return { ok = true } end
            return { ok = false, err = tostring(err or "同步失败") }
        end, function(ok_task, data, err)
            if ok_task and type(data) == "table" and data.ok then finish(true) else
                local why = type(data) == "table" and data.err or err
                finish(false, tostring(why or "同步失败"))
            end
        end, { timeout = 15, scope = WallClock.app_scope() })
        if not task then
            finish(false, task_err == "unavailable" and _("当前环境不支持后台同步") or tostring(task_err or _("无法启动后台任务")))
            return
        end
        MessageBox.toast(_("正在后台同步进度"), 2)
    end
    local doSwitchBookSource
    function api.switchBookSource(self)
        local book, chapters, index = SHARED.session:get("book"), SHARED.session:get("chapters"), SHARED.session:get("index")
        if not book or not chapters or not self.client then
            SHARED.services.feedback.showInfo(self, _("从书架打开书后才能切换书源"))
            return
        end
        if LocalUtil and LocalUtil.isLocalBook
            and LocalUtil.isLocalBook(book, SHARED and SHARED.session:get("local_reading")) then
            SHARED.services.feedback.showInfo(self, _("本地书籍不支持切换书源"))
            return
        end
        local origin_name = tostring(book.originName or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if origin_name == "" then origin_name = tostring(book.origin or "") end
        local msg = origin_name ~= "" and T(_("当前书源：%1"), origin_name) or _("当前书源：未知")
        local note = _("最多尝试 5 个启用文字书源查找本书并定位当前章节，未找到则保留当前书源。")
        if Autotest.enabled() then
            Autotest.logf("switch_source_confirm book=%s local=0", tostring(book.name or ""))
        end
        MessageBox.confirm{
            title = _("切换书源"),
            msg = msg,
            note = note,
            ok_text = _("切换"),
            cancel_text = _("忽略"),
            callback = function(ok)
                if not ok then
                    if Autotest.enabled() then Autotest.log("switch_source_confirm action=ignore") end
                    return
                end
                if Autotest.enabled() then Autotest.log("switch_source_confirm action=switch") end
                WallClock.next_tick(function() guard(function() doSwitchBookSource(self) end) end)
            end,
        }
    end
    function doSwitchBookSource(self)
        local book, chapters, index = SHARED.session:get("book"), SHARED.session:get("chapters"), SHARED.session:get("index")
        if not book or not chapters or not self.client then
            SHARED.services.feedback.showInfo(self, _("从书架打开书后才能切换书源"))
            return
        end
        if LocalUtil and LocalUtil.isLocalBook
            and LocalUtil.isLocalBook(book, SHARED and SHARED.session:get("local_reading")) then
            SHARED.services.feedback.showInfo(self, _("本地书籍不支持切换书源"))
            return
        end
        local switch_key = tostring(book.bookUrl or book.name or "")
        if switch_key == "" then return end
        if self._switch_inflight_key == switch_key then
            Plog.dlog("switch_source", "dedupe inflight")
            return
        end
        self._switch_inflight_key = switch_key
        local function release_switch()
            if self._switch_inflight_key == switch_key then self._switch_inflight_key = nil end
        end
        local cur_title = chapters[index] and (chapters[index].title or chapters[index].name) or nil
        local function finish_progress() guard(function() ProgressToast.close() end) end
        SHARED.services.backend.runQuiet(self, function()
            local function run_search(ok_login)
                if not ok_login then finish_progress(); release_switch() return end
                guard(function()
                    ProgressToast.show(_("正在切换书源 1/5"), { title = _("切换书源"), activity = _("切换中"), buttons = true, only_cancel = true, ack = true })
                end)
                local task, finished = nil, false
                local function done_toast() if finished then return end finished = true; finish_progress(); release_switch() end
                local function watch_cancel()
                    if finished then return end
                    if ProgressToast.aborted() then if task then task.cancel() end; done_toast() return end
                    WallClock.fire("switch", 0.15, watch_cancel, WallClock.app_scope())
                end
                watch_cancel()
                local cursor = SHARED.session:get("source_cursor") and SHARED.session:get("source_cursor")[book.bookUrl]
                local book_name, book_url, cur_origin = tostring(book.name or ""), tostring(book.bookUrl or ""), tostring(book.origin or "")
                task = SHARED.services.backend.clientTask(self, "quick.switch", function(c, report)
                    local sources = c:getBookSources()
                    if type(sources) ~= "table" then return nil, "获取书源失败" end
                    local list = {}
                    for _i, s in ipairs(sources) do
                        if s.enabled and (tonumber(s.bookSourceType) or 0) == 0 and s.bookSourceUrl then list[#list + 1] = s end
                    end
                    if #list == 0 then return nil, "没有可用书源" end
                    local start_i = tonumber(cursor)
                    if not start_i then
                        local origin = cur_origin:match("^([^#]+)") or ""
                        start_i = 1
                        for i, s in ipairs(list) do if tostring(s.bookSourceUrl or "") == origin then start_i = i + 1 break end end
                        if start_i > #list then start_i = 1 end
                    end
                    local found_book, found_source = nil, nil
                    local pos, tried = start_i, 0
                    local total_try = math.min(5, #list)
                    while tried < total_try do
                        local s = list[pos]
                        pos = pos % #list + 1
                        tried = tried + 1
                        report(tried, total_try, s.bookSourceUrl or "")
                        local ok_search, candidates = guard(function() return c:searchBook(book_name, s.bookSourceUrl, 8) end)
                        if not ok_search or type(candidates) ~= "table" then candidates = {} end
                        for _, cand in ipairs(candidates) do
                            if tostring(cand.name or "") == book_name and cand.bookUrl then found_book, found_source = cand, s break end
                        end
                        if found_book then break end
                    end
                    if not found_book then return { found = false, pos = pos, tried = tried } end
                    local ok3, new_chapters = guard(function() return c:getChapterList(found_book) end)
                    if not ok3 or type(new_chapters) ~= "table" or #new_chapters == 0 then
                        return { found = true, no_catalog = true, pos = pos, tried = tried }
                    end
                    local new_index = nil
                    if cur_title then
                        for i, ch in ipairs(new_chapters) do
                            if tostring(ch.title or ch.name or "") == tostring(cur_title) then new_index = i break end
                        end
                    end
                    if not new_index then new_index = math.min(tonumber(index) or 1, #new_chapters) end
                    local old_url, new_url = book_url, tostring(found_book.bookUrl or "")
                    local src_url = tostring((found_source and found_source.bookSourceUrl) or found_book.origin or "")
                    local ok_save, replaced = Err.safe("net", "quick.save_book", nil,
                        function() return c:setBookSource(old_url, new_url, src_url) end)
                    return { found = true, pos = pos, tried = tried, found_book = found_book, found_source = found_source,
                        new_chapters = new_chapters, new_index = new_index, ok_save = ok_save, replaced = replaced }
                end, function(ok_s, data, err)
                    if finished then return end
                    done_toast()
                    if not ok_s then
                        if err ~= "已取消" then SHARED.services.feedback.showInfo(self, tostring(err or _("获取书源失败"))) end
                        return
                    end
                    data = type(data) == "table" and data or {}
                    local cursors = SHARED.session:get("source_cursor") or {}
                    SHARED.session:set("source_cursor", cursors)
                    if not data.found then
                        cursors[book.bookUrl] = data.pos
                        SHARED.services.feedback.showInfo(self, T(_("试了 %1 个源没找到本书，再点一次继续找"), tonumber(data.tried) or 0))
                        return
                    end
                    if data.no_catalog then
                        cursors[book.bookUrl] = data.pos
                        SHARED.services.feedback.showInfo(self, _("新源拿不到目录，再点一次试别的源"))
                        return
                    end
                    local found_book, new_chapters, new_index = data.found_book, data.new_chapters, data.new_index
                    local old_url = tostring(book.bookUrl or "")
                    if data.ok_save and self.meta_cache then
                        local nb = type(data.replaced) == "table" and data.replaced or found_book
                        Err.safe("misc", "quick.shelf_replace", nil, function() self.meta_cache:replaceShelfBook(old_url, nb) end)
                    elseif not data.ok_save and Autotest.enabled() then
                        Autotest.logf("switch_source save_book_failed err=%s", tostring(data.replaced))
                    end
                    cursors[old_url] = nil
                    cursors[found_book.bookUrl] = data.pos
                    found_book.durChapterIndex = new_index - 1
                    if Autotest.enabled() then
                        Autotest.logf("switch_source ok=1 from=%s to=%s", tostring(book.origin or ""),
                            tostring(data.found_source and data.found_source.bookSourceUrl or ""))
                    end
                    SHARED.services.open_chapter.openAtChapter(self, found_book, new_chapters, new_index)
                end, { timeout = 70, rollout = "switch", scope = WallClock.app_scope(), on_progress = function(done, total, _label)
                    if not finished then guard(function()
                        ProgressToast.update(T(_("正在切换书源 %1/%2"), tostring(done), tostring(total)))
                    end) end
                end })
                if not task then finish_progress(); release_switch(); SHARED.services.feedback.showInfo(self, _("获取书源失败")) end
            end
            if SHARED.services.backend.ensureLoginAsync then
                SHARED.services.backend.ensureLoginAsync(self, run_search)
            else
                run_search(SHARED.services.backend.ensureLogin(self))
            end
        end)
    end
    SHARED.services.reading_ops = api
end
return M
