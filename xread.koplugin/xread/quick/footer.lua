local Autotest = require("xread.core.autotest")
local Context = require("xread.core.context")
local Err = require("xread.core.err")
local Event = require("ui/event")
local Footer = require("xread.reader.reader_footer")
local LocalUtil = require("xread.core.local_util")
local Night = require("xread.reader.reader_night")
local Plog = require("xread.core.plog")
local Screen = require("device").screen
local Timer = require("xread.core.timer")
local _ = require("gettext")
local Common = require("xread.quick.common")
local guard = Common.guard
local xlog = Common.xlog
local Turn = require("xread.quick.turn")
local M = {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED; local api = {}
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end
    local function shallowCopyTable(t)
        local o = {}
        if type(t) == "table" then
            for k, v in pairs(t) do o[k] = v end
        end
        return o
    end
    function api._restoreReaderFooter(self)
        local orig = self._footer_orig_settings
        if not orig then return end
        self._footer_orig_settings = nil
        local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
        if not footer then return end
        guard(function()
            footer.settings = orig
            footer.reclaim_height = orig.reclaim_height == true
            if footer.set_mode_index then footer:set_mode_index() end
            footer.mode_list = {}
            for i = 0, #footer.mode_index do
                footer.mode_list[footer.mode_index[i]] = i
            end
            if footer.set_has_no_mode then footer:set_has_no_mode() end
            if footer.updateFooterTextGenerator then footer:updateFooterTextGenerator() end
            local toc = footer.ui and footer.ui.toc
            if toc and toc._xread_zh_title then
                toc.getTocTitleByPage = toc._xread_zh_title_orig
                toc._xread_zh_title, toc._xread_zh_title_orig = nil, nil
            end
            local orig_mode = self._footer_orig_mode
            self._footer_orig_mode = nil
            if footer.applyFooterMode and orig_mode ~= nil then
                footer:applyFooterMode(orig_mode)
            end
            if footer.updateFooterContainer then footer:updateFooterContainer() end
            local Blitbuffer = require("ffi/blitbuffer")
            if footer.footer_content then
                footer.footer_content.background = Blitbuffer.COLOR_WHITE
            end
            if footer.footer_text then
                footer.footer_text.fgcolor = Blitbuffer.COLOR_BLACK
            end
            if footer.resetLayout then footer:resetLayout(true) end
            Footer.footerUpdate(self, true)   -- 0.6.129：统一出口
        end)
    end
    function api._applyReaderFooter(self)
        local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
        if not footer or not footer.settings then
            if Autotest.enabled() then
                Autotest.log("footer apply: no footer")
            end
            return
        end
        local ok, err = guard(function()
            local toc = footer.ui and footer.ui.toc
            if toc and type(toc.getTocTitleByPage) == "function"
                and toc.getTocTitleByPage ~= toc._xread_zh_title then
                local orig_title = toc.getTocTitleByPage
                local wrapped_title = function(toc_self, page)
                    local text = orig_title(toc_self, page)
                    local mode = SHARED.runtime:get("zh_mode")
                    local zh = LocalUtil.zhText
                    if text == nil or (mode ~= "s" and mode ~= "t")
                        or type(zh) ~= "function" then
                        return text
                    end
                    local ok, out = Err.safe("misc", "footer.zh.title", nil, zh, text)
                    if ok and out then return out end
                    return text
                end
                toc._xread_zh_title = wrapped_title
                toc._xread_zh_title_orig = orig_title
                toc.getTocTitleByPage = wrapped_title
            end
            if footer.updateFooterText ~= footer._xread_gated then
                local orig_update = footer.updateFooterText
                if type(orig_update) == "function" then
                    local function split_footer_text(text)
                        local i = tostring(text or ""):find("    ", 1, true)
                        if not i then return nil end
                        local s = tostring(text or "")
                        local prefix, tail = s:sub(1, i - 1), s:sub(i):gsub("^ +", "")
                        if prefix == "" or tail == "" then return nil end
                        return prefix, tail
                    end
                    local gated = function(self_footer, force, full)
                        if SHARED.tasks:get("footer_gate") then
                            if force then force = false end
                            if full then full = false end
                            self_footer._xread_last_footer_region = nil
                            return orig_update(self_footer, force, full)
                        end
                        if force and not full and self_footer.view and self_footer.view.footer_visible
                                and not self_footer.visibility_change
                                and self_footer.footer_text and type(self_footer.genFooterText) == "function" then
                            local prev_text = tostring(self_footer._xread_wrapper_painted or "")
                            local ok_call = guard(function() orig_update(self_footer, false, false) end)
                            if ok_call then
                                local new_text = tostring(self_footer.footer_text.text or "")
                                local pp, pt = split_footer_text(prev_text)
                                local np, nt = split_footer_text(new_text)
                                local region
                                if pp and np and pp == np and pt ~= nt then
                                    region = Footer.footerPartialRegion(self_footer, pt, nt)
                                end
                                self_footer._xread_wrapper_painted = new_text
                                self_footer._xread_last_footer_region = region
                                if Footer.repaintFooter(self_footer, region) then
                                    if region then
                                        Plog.dlogd("footer_partial",
                                            "region=%sx%s+%s+%s page=%s",
                                            tostring(region.w), tostring(region.h),
                                            tostring(region.x), tostring(region.y),
                                            tostring(nt))
                                    end
                                    return
                                end
                                self_footer._xread_last_footer_region = nil
                            end
                        end
                        self_footer._xread_last_footer_region = nil
                        return orig_update(self_footer, force, full)
                    end
                    footer._xread_gated = gated
                    footer._xread_gated_orig = orig_update
                    footer.updateFooterText = gated
                end
            end
            if not self._footer_orig_settings then
                self._footer_orig_settings = shallowCopyTable(footer.settings)
                self._footer_orig_mode = footer.mode
            end
            local s = shallowCopyTable(footer.settings)
            footer.settings = s
            local before_ch = tonumber(s.container_height)
            local compact_ch = math.min(20, tonumber(before_ch) or 20)
            local FOOTER_BOTTOM_PAD = 8
            s.container_height = compact_ch
            s.container_bottom_padding = FOOTER_BOTTOM_PAD
            footer.bottom_padding = Screen:scaleBySize(FOOTER_BOTTOM_PAD)
            footer.height = Screen:scaleBySize(compact_ch)
            if footer.text_container and footer.text_container.dimen then
                footer.text_container.dimen.h = footer.height
            end
            xlog("info", "footer_geom",
                "container_height=%s->%s footer_height=%s frame_h=%s bottom_pad=%s",
                tostring(before_ch), tostring(compact_ch), tostring(footer.height),
                tostring(footer.footer_content and footer.footer_content:getSize().h),
                tostring(footer.bottom_padding))
            s.disable_progress_bar = true          -- 去掉进度条
            s.all_at_once = true                   -- 默认只显示一项，必须打开才能同显多项
            s.time, s.pages_left, s.percentage = false, false, false
            s.book_time_to_read, s.chapter_time_to_read = false, false
            s.battery = false
            s.book_chapter = true
            s.dynamic_filler = true
            s.page_progress = true
            s.book_chapter_max_width_pct = 60      -- 长章节名最多占屏宽 60%，超出省略号截断
            s.order = { "book_chapter", "dynamic_filler", "page_progress" }
            footer:set_mode_index()
            footer.mode_list = {}
            for i = 0, #footer.mode_index do
                footer.mode_list[footer.mode_index[i]] = i
            end
            if footer.set_has_no_mode then footer:set_has_no_mode() end
            footer:updateFooterTextGenerator()
            footer:updateFooterContainer()
            local footer_visible = SHARED.services.settings_log.getSetting(self, "reader_footer", "1") ~= "0"
            footer.settings.reclaim_height = not footer_visible
            footer.reclaim_height = not footer_visible
            if not footer_visible then
                if footer.mode_list and footer.mode_list.off ~= nil then
                    footer:applyFooterMode(footer.mode_list.off)
                elseif footer.applyFooterMode then
                    footer:applyFooterMode(0)
                end
            elseif footer.applyFooterMode and footer.mode_list.page_progress then
                footer:applyFooterMode(footer.mode_list.page_progress)
            end
            footer:resetLayout(true)
            xlog("info", "footer_geom_after",
                "frame_h=%s text_container_h=%s footer_h=%s view_visible_h=%s",
                tostring(footer.footer_content and footer.footer_content:getSize().h),
                tostring(footer.text_container and footer.text_container:getSize().h),
                tostring(footer:getHeight()),
                tostring(Context.current(self) and Context.current(self).view
                    and Context.current(self).view.visible_area
                    and Context.current(self).view.visible_area.h))
            local ui = Context.current(self)
            local doc = ui and ui.document
            if doc and doc.configurable then
                local c = doc.configurable
                local b = tonumber(c.b_page_margin)
                local want_b = footer_visible and 2 or 5
                xlog("info", "footer_margin_geom",
                    "b_page_margin=%s top=%s h=%s/%s footer_h=%s",
                    tostring(b), tostring(c.t_page_margin),
                    tostring(c.h_page_margins and c.h_page_margins[1]),
                    tostring(c.h_page_margins and c.h_page_margins[2]),
                    tostring(footer:getHeight()))
                local margins = {
                    c.h_page_margins and c.h_page_margins[1] or 28,
                    c.t_page_margin or 28,
                    c.h_page_margins and c.h_page_margins[2] or 28,
                    want_b,
                }
                local mkey = tostring(doc.file or "") .. "|" .. tostring(doc) .. "|"
                    .. tostring(footer_visible and 1 or 0) .. "|" .. tostring(want_b)
                    .. "|" .. tostring(margins[1]) .. ":" .. tostring(margins[2]) .. ":" .. tostring(margins[3])
                if self._xread_margin_key ~= mkey then
                    self._xread_margin_key = mkey
                    local old_b = b
                    c.b_page_margin = want_b
                    local ok_margin, err_margin = guard(function()
                        ui:handleEvent(Event:new("SetPageMargins", margins))
                    end)
                    xlog("info", "footer_margin",
                        "b_page_margin=%s->%s visible=%s ok=%s err=%s",
                        tostring(old_b), tostring(want_b), tostring(footer_visible),
                        tostring(ok_margin), tostring(err_margin))
                end
            end
        end)
        if Autotest.enabled() then
            Autotest.log("footer apply: " .. tostring(ok) .. " " .. tostring(err))
        end
        Night.applyReaderChromeNight(self)
    end
    local function _footerModeDrifted(self)
        local view = Context.current(self) and Context.current(self).view
        local footer = view and view.footer
        if not footer then return false end
        if view.footer_visible == false then return true end
        local off_idx = footer.mode_list and footer.mode_list.off
        if off_idx ~= nil and footer.mode == off_idx then return true end
        local want = footer.mode_list and footer.mode_list.page_progress
        if want ~= nil and footer.mode ~= want then return true end
        return false
    end
    function api.ensureReaderFooterVisible(self)
        if not (Context.current(self) and Context.current(self).document) then return false end
        if SHARED.services.settings_log.getSetting(self, "reader_footer", "1") == "0" then return false end
        if not _footerModeDrifted(self) then return false end
        local before
        guard(function()
            before = tostring(Context.current(self).view.footer and Context.current(self).view.footer.mode)
        end)
        guard(function() api._applyReaderFooter(self) end)
        Plog.dlog("footer_guard", "restore footer mode_before=%s", tostring(before))
        return true
    end
    function api._startFooterGuard(self)
        local guard_off = os.getenv("XREAD_FOOTER_GUARD") == "0"
        if Autotest.enabled() then Autotest.log("footer_guard " .. (guard_off and "disabled" or "start")) end
        if guard_off then return end
        guard(function()
            local ui = Context.current(self)
            local footer = ui and ui.view and ui.view.footer
            if not footer or type(footer.applyFooterMode) ~= "function" then return end
            if footer.applyFooterMode == footer._xread_mode_guard then return end
            local orig = footer.applyFooterMode
            local function guarded(f, mode)
                local cur = Context.current(self)
                if self._footer_orig_settings and cur and cur.view and cur.view.footer == f then
                    local ml = f.mode_list or {}
                    local want = SHARED.services.settings_log.getSetting(self, "reader_footer", "1") ~= "0" and ml.page_progress or ml.off
                    if want ~= nil and mode ~= want then
                        Plog.dlog("footer_guard", "restore footer mode_before=%s", tostring(mode))
                        mode = want
                    end
                end
                return orig(f, mode)
            end
            footer._xread_mode_guard = guarded
            footer.applyFooterMode = guarded
        end)
    end
    function api._syncDocSpanFromToc(self)
        local ui = Context.current(self)
        local doc = ui and ui.document
        if not (doc and doc.file and SHARED.session:get("txt_path") == doc.file) or SHARED.session:get("is_comic") then return end
        if type(SHARED.session:get("chapters")) ~= "table" then return end
        local ok, f, l = guard(function() return LocalUtil.docSpanFromToc(ui, SHARED.session:get("chapters")) end)
        if not ok or not f or not l then return end
        if tonumber(SHARED.session:get("doc_first")) == f and tonumber(SHARED.session:get("doc_last")) == l then return end
SHARED.session:set("doc_first", f); SHARED.session:set("doc_last", l)
        Plog.dlog("doc_span", "first=%d last=%d file=%s", f, l,
            tostring(doc.file:match("[^/\\]+$")))
    end
    function api._injectTocFromText(self)
        local ui = Context.current(self)
        local doc = ui and ui.document
        if not (doc and ui.toc) then return end
        if not (doc.file and SHARED.session:get("txt_path") == doc.file) then return end
        if SHARED.session:get("is_comic") then return end
        local native = ui.toc.toc
        if type(native) == "table" and #native > 0 then
            local cleaned = {}
            for _, e in ipairs(native) do
                local t = e and e.title
                if type(t) == "string" and t:gsub("%s", "") ~= "" then
                    cleaned[#cleaned + 1] = e
                end
            end
            if #cleaned > 0 then
                ui.toc.toc = cleaned
                api._syncDocSpanFromToc(self)
                Footer.footerUpdate(self, true)   -- 0.6.129：ReaderUI:init 阶段不再单独刷页尾
            end
            if Autotest.enabled() then
                Autotest.log("toc injected: native " .. tostring(#native)
                    .. " cleaned " .. tostring(#cleaned))
            end
            return
        end
        if os.getenv("XREAD_NO_TOC_SCAN") == "1" then return end
        local pages = 0
        guard(function() pages = doc:getPageCount() or 0 end)
        if pages < 1 then return end
        local items = {}
        local scan  -- 分批扫描，每帧 25 页，避免卡住翻页交互
        scan = function(from)
            if not (Context.current(self) and Context.current(self).document == doc) then return end  -- 已换书/退出
            local to = math.min(pages, from + 24)
            for p = from, to do
                local ok, found = guard(function()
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
                Timer.after("quick.toc_scan", 0.05, function() scan(to + 1) end, Timer.book_scope())
            elseif #items > 0 then
                guard(function()
                    ui.toc.toc = items
                    api._syncDocSpanFromToc(self)
                    Footer.footerUpdate(self, true)   -- 0.6.129：统一出口
                    if Autotest.enabled() then
                        Autotest.log("toc injected: " .. tostring(#items))
                    end
                end)
            end
        end
        Timer.after("quick.toc_scan", 1.5, function() scan(1) end, Timer.book_scope())
    end
    SHARED.services.reader_footer = api
end
return M
